package server

import (
	"context"
	"crypto/hmac"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"sort"
	"strconv"
	"time"
)

func (s *Server) financeMonitorRoutes() {
	for _, route := range []struct {
		pattern string
		handler http.HandlerFunc
	}{
		{"GET /api/v1/finance-monitor/state", s.financeState},
		{"POST /api/v1/finance-monitor/rules", s.financeSaveRule},
		{"PUT /api/v1/finance-monitor/rules/{id}", s.financeSaveRule},
		{"DELETE /api/v1/finance-monitor/rules/{id}", s.financeDeleteRule},
		{"GET /api/v1/finance-monitor/notifications", s.financeEvents},
		{"GET /api/v1/finance-monitor/notifications/{id}", s.financeEvent},
		{"POST /api/v1/finance-monitor/notifications/read", s.financeRead},
		{"POST /api/v1/finance-monitor/checks/{id}/retry", s.financeRetryCheck},
		{"POST /api/v1/finance-monitor/deliveries/{id}/retry", s.financeRetryDelivery},
	} {
		s.mux.HandleFunc(route.pattern, s.consoleApplications(route.handler))
	}
	s.mux.HandleFunc("POST /api/v1/finance-monitor/worker/checks/claim", s.financeClaim)
	s.mux.HandleFunc("POST /api/v1/finance-monitor/worker/checks/{id}/result", s.financeResult)
	s.mux.HandleFunc("POST /api/v1/finance-monitor/worker/deliveries/claim", s.financeClaimBark)
	s.mux.HandleFunc("POST /api/v1/finance-monitor/worker/deliveries/{id}/result", s.financeBarkResult)
}
func (s *Server) financeWorker(w http.ResponseWriter, r *http.Request) (AuthClientConfig, bool) {
	c, ok := s.appClient(w, r)
	if !ok {
		return c, false
	}
	if !c.FinanceMonitorEnabled {
		reject(w, 403, "finance_monitor_permission_required")
		return c, false
	}
	if !s.allow("finance-worker:"+c.ID, 240, time.Minute) {
		reject(w, 429, "rate_limited")
		return c, false
	}
	return c, true
}
func (s *Server) financeCalendars(ctx context.Context) ([]tradingCalendar, error) {
	tx, err := s.investment.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	return readTradingCalendars(ctx, tx)
}
func (s *Server) financeState(w http.ResponseWriter, r *http.Request) {
	f := s.finance
	tx, err := f.db.BeginTx(r.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	rules, err := f.rules(tx)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	checks := []financeCheck{}
	rows, err := tx.Query(`SELECT id,status,attempt,payload FROM finance_monitor_checks ORDER BY claimed_at DESC,id LIMIT 100`)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for rows.Next() {
		var id, status string
		var attempt int
		var data []byte
		var c financeCheck
		if err = rows.Scan(&id, &status, &attempt, &data); err == nil {
			err = f.open(id, data, &c)
		}
		if err != nil {
			break
		}
		c.Status = status
		c.Attempt = attempt
		if (status == "claimed" || status == "pending") && f.now().UnixMilli() >= c.ExpiresAt {
			c.Status = "uncertain"
		}
		c.ClaimToken = ""
		checks = append(checks, c)
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil || rowErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	workers := []map[string]any{}
	rows, err = tx.Query(`SELECT id,last_seen,version FROM finance_monitor_workers ORDER BY last_seen DESC`)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for rows.Next() {
		var id, version string
		var seen int64
		if err = rows.Scan(&id, &seen, &version); err != nil {
			break
		}
		workers = append(workers, map[string]any{"id": id, "lastSeen": seen, "version": version})
	}
	rowErr = rows.Err()
	rows.Close()
	if err != nil || rowErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	events, next, unread, err := f.events(tx, "")
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	tx.Rollback()
	calendars, err := s.financeCalendars(r.Context())
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	calendarRequests := []calendarRequest{}
	seenMarkets := map[string]bool{}
	for _, rule := range rules {
		market := rule.Instrument.Market
		if !rule.Enabled || rule.CompletedAt != 0 || seenMarkets[market] {
			continue
		}
		seenMarkets[market] = true
		local := time.Now().In(calendarLocation(market))
		if _, known := calendarSessions(calendars, market, local); !known {
			calendarRequests = append(calendarRequests, calendarRequest{market, local.Year()})
		}
	}
	configured, registered := false, false
	applications := []map[string]any{}
	s.store.inspect(func(st state) {
		for _, app := range st.AuthClients {
			applications = append(applications, map[string]any{"id": app.ID, "name": app.Name, "enabled": app.Enabled, "financeMonitorEnabled": app.FinanceMonitorEnabled})
		}
	})
	sort.Slice(applications, func(i, j int) bool { return applications[i]["id"].(string) < applications[j]["id"].(string) })
	if s.notifications != nil {
		configured, registered = s.notifications.WorkshopReadiness(s.notifications.WorkshopConsole())
	}
	respond(w, 200, map[string]any{"protocolVersion": 2, "rules": rules, "checks": checks, "notifications": events, "nextCursor": next, "unreadCount": unread, "workers": workers, "applications": applications, "calendarRequests": calendarRequests, "apnsConfigured": configured, "deviceRegistered": registered, "serverTime": time.Now().UnixMilli()})
}
func (s *Server) financeSaveRule(w http.ResponseWriter, r *http.Request) {
	var input financeRule
	if !decode(w, r, &input) {
		return
	}
	threshold, valid := financePrice(input.Price)
	if !valid || !input.Instrument.valid() || (input.Condition != "lt" && input.Condition != "gt" && input.Condition != "rise" && input.Condition != "fall") || (input.Condition == "fall" && threshold >= 100_000_000) || (input.Importance != "normal" && input.Importance != "critical") || (input.Frequency != "daily" && input.Frequency != "once") || len(input.Note) > 2000 {
		reject(w, 400, "invalid_finance_monitor_rule")
		return
	}
	if r.Method == http.MethodPost {
		if !identifier.MatchString(input.ID) {
			reject(w, 400, "invalid_finance_monitor_rule")
			return
		}
	} else if input.ID != r.PathValue("id") {
		reject(w, 400, "invalid_finance_monitor_rule")
		return
	}
	input.Instrument.ID = financeInstrumentID(input.Instrument)
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	tx, err := f.db.BeginTx(r.Context(), nil)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	var old financeRule
	var blob []byte
	var deleted int64
	err = tx.QueryRow(`SELECT payload,deleted_at FROM finance_monitor_rules WHERE id=?`, input.ID).Scan(&blob, &deleted)
	if err == nil {
		if f.open(input.ID, blob, &old) != nil {
			reject(w, 503, "finance_storage_unavailable")
			return
		}
		if r.Method == http.MethodPost {
			if deleted == 0 && old.Instrument.ID == input.Instrument.ID && old.Condition == input.Condition && old.Price == input.Price && old.Importance == input.Importance && old.Frequency == input.Frequency && old.Note == input.Note && old.Enabled == input.Enabled {
				respond(w, 200, map[string]any{"rule": old})
				return
			}
			reject(w, 409, "finance_rule_conflict")
			return
		}
		if deleted != 0 || old.Revision != input.Revision || old.Instrument.ID != input.Instrument.ID {
			reject(w, 409, "finance_rule_conflict")
			return
		}
	} else if !errors.Is(err, sql.ErrNoRows) {
		reject(w, 503, "finance_storage_unavailable")
		return
	} else if r.Method != http.MethodPost {
		reject(w, 404, "finance_rule_not_found")
		return
	}
	data, err := f.seal(input.Instrument.ID, input.Instrument)
	if err == nil {
		_, err = tx.Exec(`INSERT INTO finance_monitor_instruments(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload`, input.Instrument.ID, data)
	}
	input.EffectiveFrom = f.now().In(calendarLocation(input.Instrument.Market)).Format(time.DateOnly)
	input.Revision = old.Revision + 1
	input.CompletedAt = 0
	if err == nil {
		err = f.putRule(tx, input)
	}
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		reject(w, 409, financeStoreError(err))
		return
	}
	respond(w, 200, map[string]any{"rule": input})
}
func (s *Server) financeDeleteRule(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Revision int64 `json:"revision"`
	}
	if !decode(w, r, &input) {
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
	var data []byte
	var rule financeRule
	err = tx.QueryRow(`SELECT payload FROM finance_monitor_rules WHERE id=? AND deleted_at=0`, r.PathValue("id")).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		respond(w, 200, map[string]bool{"ok": true})
		return
	}
	if err == nil {
		err = f.open(r.PathValue("id"), data, &rule)
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	if rule.Revision != input.Revision {
		reject(w, 409, "finance_rule_conflict")
		return
	}
	_, err = tx.Exec(`UPDATE finance_monitor_rules SET deleted_at=?,enabled=0 WHERE id=?`, time.Now().UnixMilli(), rule.ID)
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}

func (s *Server) financeClaim(w http.ResponseWriter, r *http.Request) {
	c, ok := s.financeWorker(w, r)
	if !ok {
		return
	}
	var input struct {
		Version         string   `json:"version"`
		ProtocolVersion int      `json:"protocolVersion"`
		QuoteKinds      []string `json:"quoteKinds"`
		MaxChecks       int      `json:"maxChecks"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.ProtocolVersion != 2 {
		reject(w, 409, "finance_worker_upgrade_required")
		return
	}
	if len(input.Version) > 40 || input.MaxChecks < 0 || input.MaxChecks > 20 {
		reject(w, 400, "invalid_worker_version")
		return
	}
	if input.MaxChecks == 0 {
		input.MaxChecks = 6
	}
	calendars, err := s.financeCalendars(r.Context())
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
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
	rules, err := f.rules(tx)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	now := f.now()
	_, err = tx.Exec(`UPDATE finance_monitor_checks SET status='uncertain' WHERE status IN ('claimed','pending') AND expires_at<=?`, now.UnixMilli())
	if err == nil {
		_, err = tx.Exec(`INSERT INTO finance_monitor_workers(id,last_seen,version) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET last_seen=excluded.last_seen,version=excluded.version`, c.ID, now.UnixMilli(), input.Version)
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	groups := map[string][]financeRule{}
	missing := map[string]calendarRequest{}
	for _, rule := range rules {
		if rule.Enabled && rule.CompletedAt == 0 {
			groups[rule.Instrument.ID] = append(groups[rule.Instrument.ID], rule)
		}
	}
	pendingRows, err := tx.Query(`SELECT id,payload FROM finance_monitor_checks WHERE status='pending' AND expires_at>?`, now.UnixMilli())
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for pendingRows.Next() {
		var id string
		var data []byte
		var previous financeCheck
		if err = pendingRows.Scan(&id, &data); err == nil {
			err = f.open(id, data, &previous)
		}
		if err != nil {
			break
		}
		if len(previous.Rules) > 0 {
			groups[previous.Instrument.ID] = previous.Rules
		}
	}
	rowErr := pendingRows.Err()
	pendingRows.Close()
	if err != nil || rowErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	// Give never-checked and least-recently-checked stocks priority when a
	// provider's credit budget cannot accommodate the entire list in one run.
	last := map[string]int64{}
	rows, err := tx.Query(`SELECT instrument_id,max(claimed_at) FROM finance_monitor_checks GROUP BY instrument_id`)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	for rows.Next() {
		var id string
		var date int64
		if err = rows.Scan(&id, &date); err != nil {
			break
		}
		last[id] = date
	}
	rowErr = rows.Err()
	rows.Close()
	if err != nil || rowErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	ids := []string{}
	for id := range groups {
		ids = append(ids, id)
	}
	sort.Slice(ids, func(i, j int) bool {
		if last[ids[i]] == last[ids[j]] {
			return ids[i] < ids[j]
		}
		return last[ids[i]] < last[ids[j]]
	})
	jobs := []financeCheck{}
	for _, id := range ids {
		if err != nil || len(jobs) >= input.MaxChecks {
			break
		}
		rs := groups[id]
		instrument := rs[0].Instrument
		local := now.In(calendarLocation(instrument.Market))
		date := local.Format(time.DateOnly)
		schedule, expires, known := financeCheckWindow(calendars, instrument.Market, now)
		quoteKind := "price"
		if financeClosingOnly(instrument) {
			if !slices.Contains(input.QuoteKinds, "close") {
				continue
			}
			schedule, expires, known = financeClosingWindow(calendars, now)
			quoteKind = "close"
		}
		if !known {
			missing[instrument.Market+strconv.Itoa(local.Year())] = calendarRequest{instrument.Market, local.Year()}
			continue
		}
		if schedule.IsZero() {
			continue
		}
		active := []financeRule{}
		for _, rule := range rs {
			if rule.EffectiveFrom <= date {
				active = append(active, rule)
			}
		}
		if len(active) == 0 {
			continue
		}
		var existingID, status string
		var attempt int
		e := tx.QueryRow(`SELECT id,status,attempt FROM finance_monitor_checks WHERE instrument_id=? AND trade_date=? AND slot_at=?`, id, date, schedule.UnixMilli()).Scan(&existingID, &status, &attempt)
		if e != nil && !errors.Is(e, sql.ErrNoRows) {
			err = e
			break
		}
		if e == nil && status != "pending" {
			continue
		}
		token := randomToken()
		job := financeCheck{ID: existingID, Instrument: instrument, TradeDate: date, ScheduledAt: schedule.UnixMilli(), ExpiresAt: expires.UnixMilli(), ClaimedAt: now.UnixMilli(), Status: "claimed", QuoteKind: quoteKind, Rules: active, Attempt: attempt + 1}
		if job.ID == "" {
			job.ID = "fc_" + randomToken()[:24]
		}
		data, e := f.seal(job.ID, job)
		if e != nil {
			err = e
			break
		}
		_, err = tx.Exec(`INSERT INTO finance_monitor_checks(id,instrument_id,trade_date,slot_at,expires_at,status,worker_id,claim_hash,claimed_at,attempt,payload) VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id,trade_date,slot_at) DO UPDATE SET status=excluded.status,worker_id=excluded.worker_id,claim_hash=excluded.claim_hash,claimed_at=excluded.claimed_at,attempt=excluded.attempt,payload=excluded.payload WHERE finance_monitor_checks.status='pending'`, job.ID, id, date, job.ScheduledAt, job.ExpiresAt, "claimed", c.ID, digest(token), now.UnixMilli(), job.Attempt, data)
		job.ClaimToken = token
		jobs = append(jobs, job)
	}
	if err == nil {
		err = tx.Commit()
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	requests := []calendarRequest{}
	for _, value := range missing {
		requests = append(requests, value)
	}
	sort.Slice(requests, func(i, j int) bool { return requests[i].Market < requests[j].Market })
	respond(w, 200, map[string]any{"checks": jobs, "calendarRequests": requests, "pollAfterSeconds": 60})
}

var financeResultErrors = map[string]bool{"provider_permission": true, "provider_unavailable": true, "date_unconfirmed": true, "no_data": true, "invalid_price": true, "stale_quote": true, "slot_expired": true, "credentials_missing": true}

func (s *Server) financeResult(w http.ResponseWriter, r *http.Request) {
	c, ok := s.financeWorker(w, r)
	if !ok {
		return
	}
	var input struct {
		ClaimToken    string `json:"claimToken"`
		Status        string `json:"status"`
		TradeDate     string `json:"tradeDate"`
		Price         string `json:"price"`
		PreviousClose string `json:"previousClose"`
		Source        string `json:"source"`
		SourceTime    string `json:"sourceTime"`
		Error         string `json:"error"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.Status != "completed" && input.Status != "no_data" && input.Status != "failed" {
		reject(w, 400, "invalid_finance_result")
		return
	}
	if input.Status != "completed" && !financeResultErrors[input.Error] {
		reject(w, 400, "invalid_finance_result")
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
	var data []byte
	var owner, hash, status string
	var check financeCheck
	err = tx.QueryRow(`SELECT worker_id,claim_hash,status,payload FROM finance_monitor_checks WHERE id=?`, r.PathValue("id")).Scan(&owner, &hash, &status, &data)
	if err != nil || owner != c.ID || !hmac.Equal([]byte(hash), []byte(digest(input.ClaimToken))) {
		reject(w, 409, "finance_claim_invalid")
		return
	}
	if f.open(r.PathValue("id"), data, &check) != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	if input.Status != "completed" {
		input.TradeDate = check.TradeDate
		input.Price, input.PreviousClose, input.Source, input.SourceTime = "", "", "", ""
	} else {
		if input.Error != "" {
			reject(w, 400, "invalid_finance_result")
			return
		}
		if input.PreviousClose == "" {
			for _, rule := range check.Rules {
				if rule.Condition == "rise" || rule.Condition == "fall" {
					input.Error = "previous_close_missing"
					break
				}
			}
		}
	}
	if status != "claimed" {
		if check.Status == input.Status && check.Price == input.Price && check.PreviousClose == input.PreviousClose && check.TradeDate == input.TradeDate && check.Source == input.Source && check.SourceTime == input.SourceTime && check.Error == input.Error {
			respond(w, 200, map[string]bool{"ok": true})
			return
		}
		reject(w, 409, "finance_result_conflict")
		return
	}
	value, valid := financePrice(input.Price)
	previous, previousValid := financePrice(input.PreviousClose)
	now := f.now()
	if !now.Before(time.UnixMilli(check.ExpiresAt)) {
		reject(w, 409, "finance_check_expired")
		return
	}
	if input.Status == "completed" {
		observed, e := time.Parse(time.RFC3339, input.SourceTime)
		correctTime := e == nil && !observed.After(now.Add(2*time.Minute)) && observed.In(calendarLocation(check.Instrument.Market)).Format(time.DateOnly) == check.TradeDate
		if financeClosingOnly(check.Instrument) {
			correctTime = correctTime && check.QuoteKind == "close" && observed.Equal(time.UnixMilli(check.ScheduledAt).Add(-time.Hour))
		} else {
			correctTime = correctTime && !observed.Before(time.UnixMilli(check.ScheduledAt).Add(-5*time.Minute)) && now.Sub(observed) <= 5*time.Minute
		}
		if !valid || input.TradeDate != check.TradeDate || (input.Source != "tushare" && input.Source != "twelve") || !correctTime || (input.PreviousClose != "" && !previousValid) {
			reject(w, 400, "finance_quote_date_unconfirmed")
			return
		}
	} else {
		input.Price = ""
		input.PreviousClose = ""
		input.SourceTime = ""
		input.Source = ""
	}
	check.Status = input.Status
	check.Price = input.Price
	check.PreviousClose = input.PreviousClose
	check.ChangePercent = financeChangePercent(value, previous)
	if financeClosingOnly(check.Instrument) {
		check.QuoteKind = "close"
	} else {
		check.QuoteKind = "price"
	}
	check.Source = input.Source
	check.SourceTime = input.SourceTime
	check.Error = input.Error
	check.FinishedAt = now.UnixMilli()
	check.ClaimToken = ""
	if input.Status == "completed" {
		hits, hitErr := f.freshHits(tx, check, value, previous)
		if hitErr != nil {
			reject(w, 503, "finance_storage_unavailable")
			return
		}
		if len(hits) > 0 {
			title, body, importance := financeMessage(check.Instrument, check.TradeDate, check.Price, check.ChangePercent, hits)
			event := financeEvent{ID: "fe_" + randomToken()[:24], CheckID: check.ID, Instrument: check.Instrument, TradeDate: check.TradeDate, Price: check.Price, PreviousClose: check.PreviousClose, ChangePercent: check.ChangePercent, QuoteKind: check.QuoteKind, SourceTime: check.SourceTime, Title: title, Body: body, Importance: importance, CreatedAt: check.FinishedAt, Hits: hits, Deliveries: []financeDelivery{}}
			blob, e := f.seal(event.ID, event)
			if e != nil {
				err = e
			} else {
				_, err = tx.Exec(`INSERT INTO finance_monitor_events(id,check_id,created_at,payload) VALUES(?,?,?,?)`, event.ID, check.ID, event.CreatedAt, blob)
			}
			channels := []string{"hako"}
			for _, hit := range hits {
				for _, rule := range append([]financeRule{hit.Rule}, hit.Covered...) {
					if err != nil {
						break
					}
					coveredBy := ""
					if rule.ID != hit.Rule.ID {
						coveredBy = hit.Rule.ID
					}
					snapshot, sealErr := f.seal(event.ID+"/"+rule.ID, rule)
					if sealErr != nil {
						err = sealErr
						break
					}
					_, err = tx.Exec(`INSERT INTO finance_monitor_event_rules(event_id,rule_id,revision,covered_by_rule_id,payload) VALUES(?,?,?,?,?)`, event.ID, rule.ID, rule.Revision, coveredBy, snapshot)
					if err == nil {
						threshold, _ := financePrice(rule.Price)
						_, err = tx.Exec(`INSERT INTO finance_monitor_thresholds(instrument_id,trade_date,condition,threshold,event_id) VALUES(?,?,?,?,?)`, check.Instrument.ID, check.TradeDate, rule.Condition, threshold, event.ID)
					}
				}
			}
			if importance == "critical" {
				channels = append(channels, "bark")
			}
			for _, channel := range channels {
				if err != nil {
					break
				}
				d := financeDelivery{ID: event.ID + "_" + channel, EventID: event.ID, Channel: channel, Status: "queued", UpdatedAt: check.FinishedAt}
				blob, e = f.seal(d.ID, d)
				if e != nil {
					err = e
					break
				}
				_, err = tx.Exec(`INSERT INTO finance_notification_deliveries(id,event_id,channel,status,payload) VALUES(?,?,?,?,?)`, d.ID, d.EventID, d.Channel, d.Status, blob)
			}
			// Complete selected and covered one-shot rules only when their frozen revision still matches.
			for _, h := range hits {
				for _, rule := range append([]financeRule{h.Rule}, h.Covered...) {
					if err != nil || rule.Frequency != "once" {
						continue
					}
					var currentData []byte
					e = tx.QueryRow(`SELECT payload FROM finance_monitor_rules WHERE id=? AND deleted_at=0`, rule.ID).Scan(&currentData)
					if errors.Is(e, sql.ErrNoRows) {
						continue
					}
					var current financeRule
					if e == nil {
						e = f.open(rule.ID, currentData, &current)
					}
					if e != nil {
						err = e
						break
					}
					if current.Revision == rule.Revision {
						current.CompletedAt = check.FinishedAt
						current.Enabled = false
						current.Revision++
						err = f.putRule(tx, current)
					}
				}
			}
		}
	}
	if err == nil {
		data, err = f.seal(check.ID, check)
	}
	if err == nil {
		_, err = tx.Exec(`UPDATE finance_monitor_checks SET status=?,payload=? WHERE id=?`, check.Status, data, check.ID)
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
func (s *Server) financeRetryCheck(w http.ResponseWriter, r *http.Request) {
	calendars, calendarErr := s.financeCalendars(r.Context())
	if calendarErr != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	f := s.finance
	f.mu.Lock()
	defer f.mu.Unlock()
	var status string
	var claimed int64
	var data []byte
	err := f.db.QueryRow(`SELECT status,claimed_at,payload FROM finance_monitor_checks WHERE id=?`, r.PathValue("id")).Scan(&status, &claimed, &data)
	if err != nil {
		reject(w, 404, "finance_check_not_found")
		return
	}
	var check financeCheck
	if f.open(r.PathValue("id"), data, &check) != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	now := f.now()
	schedule, _, known := financeCheckWindow(calendars, check.Instrument.Market, now)
	if !known || schedule.IsZero() || schedule.UnixMilli() != check.ScheduledAt || now.UnixMilli() >= check.ExpiresAt {
		reject(w, 409, "finance_check_not_retryable")
		return
	}
	if status == "completed" || status == "pending" || (status == "claimed" && f.now().UnixMilli()-claimed < 2*60_000) {
		reject(w, 409, "finance_check_not_retryable")
		return
	}
	_, err = f.db.Exec(`UPDATE finance_monitor_checks SET status='pending',claim_hash='' WHERE id=?`, r.PathValue("id"))
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}

func (f *financeMonitorStore) events(tx *sql.Tx, cursor string) ([]financeEvent, string, int, error) {
	query := `SELECT id,created_at,read_at,payload FROM finance_monitor_events `
	args := []any{}
	if cursor != "" {
		query += `WHERE created_at < (SELECT created_at FROM finance_monitor_events WHERE id=?) OR (created_at=(SELECT created_at FROM finance_monitor_events WHERE id=?) AND id<?) `
		args = []any{cursor, cursor, cursor}
	}
	query += `ORDER BY created_at DESC,id DESC LIMIT 51`
	rows, err := tx.Query(query, args...)
	if err != nil {
		return nil, "", 0, err
	}
	events := []financeEvent{}
	for rows.Next() {
		var id string
		var created, read int64
		var data []byte
		var e financeEvent
		if err = rows.Scan(&id, &created, &read, &data); err == nil {
			err = f.open(id, data, &e)
		}
		if err != nil {
			break
		}
		e.ReadAt = read
		events = append(events, e)
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil {
		return nil, "", 0, err
	}
	if rowErr != nil {
		return nil, "", 0, rowErr
	}
	next := ""
	if len(events) > 50 {
		events = events[:50]
		next = events[49].ID
	}
	for i := range events {
		deliveries := []financeDelivery{}
		rows, err = tx.Query(`SELECT id,status,attempt,payload FROM finance_notification_deliveries WHERE event_id=? ORDER BY channel`, events[i].ID)
		if err != nil {
			return nil, "", 0, err
		}
		for rows.Next() {
			var id, status string
			var attempt int
			var data []byte
			var d financeDelivery
			if err = rows.Scan(&id, &status, &attempt, &data); err == nil {
				err = f.open(id, data, &d)
			}
			if err != nil {
				break
			}
			d.Status = status
			d.Attempt = attempt
			d.ClaimToken = ""
			d.Event = nil
			deliveries = append(deliveries, d)
		}
		rowErr = rows.Err()
		rows.Close()
		if err != nil {
			return nil, "", 0, err
		}
		if rowErr != nil {
			return nil, "", 0, rowErr
		}
		events[i].Deliveries = deliveries
	}
	var unread int
	err = tx.QueryRow(`SELECT count(*) FROM finance_monitor_events WHERE read_at=0`).Scan(&unread)
	return events, next, unread, err
}
func (s *Server) financeEvents(w http.ResponseWriter, r *http.Request) {
	cursor := r.URL.Query().Get("cursor")
	if cursor != "" && !identifier.MatchString(cursor) {
		reject(w, 400, "invalid_cursor")
		return
	}
	tx, err := s.finance.db.BeginTx(r.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	events, next, unread, err := s.finance.events(tx, cursor)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	respond(w, 200, map[string]any{"notifications": events, "nextCursor": next, "unreadCount": unread})
}
func (s *Server) financeRead(w http.ResponseWriter, r *http.Request) {
	var input struct {
		IDs     []string `json:"ids"`
		Through int64    `json:"through"`
	}
	if !decode(w, r, &input) {
		return
	}
	if len(input.IDs) > 100 || input.Through > time.Now().UnixMilli() || input.Through < 0 {
		reject(w, 400, "invalid_read_boundary")
		return
	}
	tx, err := s.finance.db.BeginTx(r.Context(), nil)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	defer tx.Rollback()
	if input.Through > 0 {
		_, err = tx.Exec(`UPDATE finance_monitor_events SET read_at=? WHERE read_at=0 AND created_at<=?`, time.Now().UnixMilli(), input.Through)
	} else {
		for _, id := range input.IDs {
			if !identifier.MatchString(id) {
				reject(w, 400, "invalid_notification_id")
				return
			}
			if _, err = tx.Exec(`UPDATE finance_monitor_events SET read_at=? WHERE id=? AND read_at=0`, time.Now().UnixMilli(), id); err != nil {
				break
			}
		}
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
