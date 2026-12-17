package server

import (
	"crypto/hmac"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"hako/server/internal/notify"
)

func (s *Server) startFinanceOutbox() {
	notifications := s.notifications
	go func() {
		defer close(s.finance.done)
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			s.flushFinanceAPNs(notifications)
			select {
			case <-s.finance.stop:
				return
			case <-ticker.C:
			}
		}
	}()
}
func (s *Server) flushFinanceAPNs(notifications *notify.Service) {
	if s.finance == nil {
		return
	}
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	if _, err := f.db.Exec(`UPDATE finance_notification_deliveries SET status='unknown' WHERE channel='bark' AND status='processing' AND lease_at<?`, time.Now().UnixMilli()-10*60_000); err != nil {
		return
	}
	if notifications == nil {
		return
	}
	rows, err := f.db.Query(`SELECT d.id,e.id,e.payload FROM finance_notification_deliveries d JOIN finance_monitor_events e ON e.id=d.event_id WHERE d.channel='hako' AND d.status IN ('queued','processing') LIMIT 50`)
	if err != nil {
		return
	}
	type pending struct {
		id    string
		event financeEvent
	}
	items := []pending{}
	for rows.Next() {
		var id, eventID string
		var data []byte
		var event financeEvent
		if rows.Scan(&id, &eventID, &data) != nil || json.Unmarshal(data, &event) != nil {
			rows.Close()
			return
		}
		items = append(items, pending{id, event})
	}
	rowErr := rows.Err()
	rows.Close()
	if rowErr != nil {
		return
	}
	for _, item := range items {
		status, e := notifications.EnqueueFinance(item.event.ID, item.event.Instrument.ID, item.event.Title, item.event.Body, item.event.CreatedAt)
		if e != nil {
			continue
		}
		_, detail, e := notifications.FinancePushStatus(item.event.ID)
		if e != nil {
			continue
		}
		if status == "provider_accepted" {
			status = "accepted"
		}
		if status == "suppressed" {
			status = "expired"
		}
		if status == "queued" || status == "sending" {
			status = "processing"
		}
		d := financeDelivery{ID: item.id, EventID: item.event.ID, Channel: "hako", Status: status, UpdatedAt: time.Now().UnixMilli(), Error: detail}
		data, e := financeJSON(d)
		if e == nil {
			_, _ = f.db.Exec(`UPDATE finance_notification_deliveries SET status=?,payload=? WHERE id=?`, d.Status, data, d.ID)
		}
	}
}
func (s *Server) financeClaimBark(w http.ResponseWriter, r *http.Request) {
	c, ok := s.financeWorker(w, r)
	if !ok {
		return
	}
	var input struct {
		Ready bool `json:"ready"`
	}
	if !decode(w, r, &input) {
		return
	}
	jobs := []financeDelivery{}
	if !input.Ready {
		respond(w, 200, map[string]any{"deliveries": jobs})
		return
	}
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	tx, err := f.db.BeginTx(r.Context(), nil)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	// A lease that lost its receipt is unknown, never automatically sent again.
	now := time.Now().UnixMilli()
	_, err = tx.Exec(`UPDATE finance_notification_deliveries SET status='unknown' WHERE channel='bark' AND status='processing' AND lease_at<?`, now-10*60_000)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	rows, err := tx.Query(`SELECT d.id,d.attempt,d.payload,e.id,e.payload FROM finance_notification_deliveries d JOIN finance_monitor_events e ON e.id=d.event_id WHERE d.channel='bark' AND (d.status='queued' OR (d.status='failed' AND d.attempt<3)) AND d.next_attempt<=? ORDER BY e.created_at LIMIT 20`, now)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for rows.Next() {
		var id, eventID string
		var attempt int
		var data, eventData []byte
		var d financeDelivery
		var event financeEvent
		if err = rows.Scan(&id, &attempt, &data, &eventID, &eventData); err == nil {
			err = json.Unmarshal(data, &d)
		}
		if err == nil {
			err = json.Unmarshal(eventData, &event)
		}
		if err != nil {
			break
		}
		d.Event = &event
		d.Attempt = attempt + 1
		d.ClaimToken = randomToken()
		d.Status = "processing"
		d.UpdatedAt = now
		jobs = append(jobs, d)
	}
	rowErr := rows.Err()
	rows.Close()
	if err == nil {
		err = rowErr
	}
	for j := range jobs {
		if err != nil {
			break
		}
		d := jobs[j]
		if d.Event.CreatedAt < now-15*60_000 {
			_, err = tx.Exec(`UPDATE finance_notification_deliveries SET status='expired' WHERE id=?`, d.ID)
			jobs[j].Status = "expired"
			continue
		}
		_, err = tx.Exec(`UPDATE finance_notification_deliveries SET status='processing',attempt=?,lease_at=?,worker_id=?,claim_hash=? WHERE id=?`, d.Attempt, now, c.ID, digest(d.ClaimToken), d.ID)
	}
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	filtered := []financeDelivery{}
	for _, d := range jobs {
		if d.Status == "processing" {
			filtered = append(filtered, d)
		}
	}
	respond(w, 200, map[string]any{"deliveries": filtered})
}
func (s *Server) financeBarkResult(w http.ResponseWriter, r *http.Request) {
	c, ok := s.financeWorker(w, r)
	if !ok {
		return
	}
	var input struct {
		ClaimToken string `json:"claimToken"`
		Status     string `json:"status"`
		Error      string `json:"error"`
	}
	if !decode(w, r, &input) {
		return
	}
	if (input.Status != "accepted" && input.Status != "failed" && input.Status != "unknown") || (input.Error != "" && input.Error != "bark_rejected" && input.Error != "bark_unavailable" && input.Error != "receipt_unconfirmed") {
		reject(w, 400, "invalid_delivery_result")
		return
	}
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	tx, err := f.db.BeginTx(r.Context(), nil)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	var owner, hash, status string
	var data []byte
	var attempt int
	var d financeDelivery
	err = tx.QueryRow(`SELECT worker_id,claim_hash,status,attempt,payload FROM finance_notification_deliveries WHERE id=? AND channel='bark'`, r.PathValue("id")).Scan(&owner, &hash, &status, &attempt, &data)
	if err != nil || owner != c.ID || !hmac.Equal([]byte(hash), []byte(digest(input.ClaimToken))) {
		reject(w, 409, "finance_claim_invalid")
		return
	}
	if json.Unmarshal(data, &d) != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	if status != "processing" && status != "unknown" {
		if status == input.Status && d.Error == input.Error {
			respond(w, 200, map[string]bool{"ok": true})
			return
		}
		reject(w, 409, "finance_result_conflict")
		return
	}
	d.Status = input.Status
	d.Error = input.Error
	d.Attempt = attempt
	d.UpdatedAt = time.Now().UnixMilli()
	content, err := financeJSON(d)
	if err == nil {
		_, err = tx.Exec(`UPDATE finance_notification_deliveries SET status=?,next_attempt=?,payload=? WHERE id=?`, d.Status, d.UpdatedAt+5*60_000, content, d.ID)
	}
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}
func (s *Server) financeRetryDelivery(w http.ResponseWriter, r *http.Request) {
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	var channel, status string
	err := f.db.QueryRow(`SELECT channel,status FROM finance_notification_deliveries WHERE id=?`, r.PathValue("id")).Scan(&channel, &status)
	if errors.Is(err, sql.ErrNoRows) {
		reject(w, 404, "finance_delivery_not_found")
		return
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	if channel != "bark" || (status != "failed" && status != "unknown") {
		reject(w, 409, "finance_delivery_not_retryable")
		return
	}
	_, err = f.db.Exec(`UPDATE finance_notification_deliveries SET status='queued',attempt=0,next_attempt=0,claim_hash='' WHERE id=?`, r.PathValue("id"))
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}
