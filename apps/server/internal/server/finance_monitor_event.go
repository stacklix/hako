package server

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
)

func (s *Server) financeEvent(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !identifier.MatchString(id) {
		reject(w, 400, "invalid_notification_id")
		return
	}
	f := s.finance
	tx, err := f.db.BeginTx(r.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	var data []byte
	var read int64
	var event financeEvent
	err = tx.QueryRow(`SELECT payload,read_at FROM finance_monitor_events WHERE id=?`, id).Scan(&data, &read)
	if errors.Is(err, sql.ErrNoRows) {
		reject(w, 404, "finance_notification_not_found")
		return
	}
	if err == nil {
		err = json.Unmarshal(data, &event)
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	event.ReadAt = read
	event.Deliveries = []financeDelivery{}
	rows, err := tx.Query(`SELECT id,status,attempt,payload FROM finance_notification_deliveries WHERE event_id=? ORDER BY channel`, id)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for rows.Next() {
		var deliveryID, status string
		var attempt int
		var d financeDelivery
		if err = rows.Scan(&deliveryID, &status, &attempt, &data); err == nil {
			err = json.Unmarshal(data, &d)
		}
		if err != nil {
			break
		}
		d.Status = status
		d.Attempt = attempt
		d.ClaimToken = ""
		d.Event = nil
		event.Deliveries = append(event.Deliveries, d)
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil || rowErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]any{"notification": event})
}
