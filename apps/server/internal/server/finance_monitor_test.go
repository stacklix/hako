package server

import (
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestFinanceThresholdsSelectDeepestAndItsImportance(t *testing.T) {
	rules := []financeRule{{ID: "38", Condition: "lt", Price: "38", Importance: "critical", Enabled: true}, {ID: "35", Condition: "lt", Price: "35", Importance: "normal", Enabled: true}, {ID: "40", Condition: "gt", Price: "40", Enabled: true}, {ID: "45", Condition: "gt", Price: "45", Enabled: true}}
	for _, test := range []struct {
		price string
		want  string
	}{{"34", "35"}, {"36", "38"}, {"35", "38"}, {"38", ""}, {"45", "40"}, {"46", "45"}} {
		price, _ := financePrice(test.price)
		hits := financeSelect(rules, price, 0)
		if test.want == "" {
			if len(hits) != 0 {
				t.Fatal(hits)
			}
			continue
		}
		if len(hits) != 1 || hits[0].Rule.ID != test.want {
			t.Fatalf("%s: %+v", test.price, hits)
		}
	}
	p, _ := financePrice("34")
	hits := financeSelect(rules, p, 0)
	_, _, importance := financeMessage(financeInstrument{}, "", "", "", hits)
	if importance != "normal" || len(hits[0].Covered) != 1 {
		t.Fatal("covered critical threshold escalated notification")
	}
	for _, text := range []string{"0", "-1", "NaN", "1e2", "1.0000001", "1000000000"} {
		if _, ok := financePrice(text); ok {
			t.Fatal("invalid price accepted", text)
		}
	}
}
func setupFinanceFixture(t *testing.T) (*fixture, AuthClientConfig, string) {
	f := newFixture(t, true)
	secret := randomToken()
	c := AuthClientConfig{ID: "finance-worker", Name: "Qinglong", Origin: f.s.config.PublicURL, Enabled: true, SecretHash: digest(secret), FinanceMonitorEnabled: true, CalendarWriteEnabled: true}
	if err := f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil }); err != nil {
		t.Fatal(err)
	}
	now := time.Now().In(calendarLocation("CN_A"))
	// Keep claims inside the test session, including runs just after midnight
	// or in its final minute. Delivery leases still use the wall clock, so keep
	// this clock within a few minutes of it rather than choosing an old date.
	first := time.Date(now.Year(), now.Month(), now.Day(), 0, 6, 0, 0, now.Location())
	last := time.Date(now.Year(), now.Month(), now.Day(), 23, 58, 0, 0, now.Location())
	if now.Before(first) {
		now = first
	} else if now.After(last) {
		now = last
	}
	f.s.finance.now = func() time.Time { return now }
	year := now.Year()
	days := 365
	if time.Date(year, 12, 31, 0, 0, 0, 0, time.UTC).YearDay() == 366 {
		days = 366
	}
	overrides, _ := json.Marshal(map[string][]marketSession{now.Format(time.DateOnly): {{"00:00", "23:59"}}})
	_, err := f.s.investment.Exec(`INSERT INTO market_trading_calendars(market,year,trading_days,session_overrides,source,updated_at,updated_by,revision) VALUES('CN_A',?,?,?,?,?,?,1)`, year, strings.Repeat("1", days), string(overrides), "test", time.Now().UTC().Format(time.RFC3339), c.ID)
	if err != nil {
		t.Fatal(err)
	}
	return f, c, secret
}
func TestFinanceClaimsAndReceiptsAreAtomicAndIdempotent(t *testing.T) {
	f, c, secret := setupFinanceFixture(t)
	instrument := financeInstrument{Market: "CN_A", Symbol: "600036.SH", Exchange: "SH", Name: "招商银行", Currency: "CNY", AssetType: "stock"}
	for _, rule := range []financeRule{{ID: "rule38", Instrument: instrument, Condition: "lt", Price: "38", Importance: "normal", Frequency: "once", Enabled: true}, {ID: "rule35", Instrument: instrument, Condition: "lt", Price: "35", Importance: "critical", Frequency: "once", Enabled: true}} {
		status, data := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken)
		if status != 200 {
			t.Fatalf("save %d %s", status, data)
		}
	}
	c.FinanceMonitorEnabled = false
	c.MarketWriteEnabled = true
	_ = f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil })
	if w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "test", "protocolVersion": 2}); w.Code != 403 {
		t.Fatal("market permission grants monitor access", w.Code)
	}
	c.FinanceMonitorEnabled = true
	_ = f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil })
	var lock sync.Mutex
	var jobs []financeCheck
	var wg sync.WaitGroup
	for range 6 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "test", "protocolVersion": 2})
			if w.Code != 200 {
				t.Errorf("claim %d %s", w.Code, w.Body.String())
				return
			}
			var result struct {
				Checks []financeCheck `json:"checks"`
			}
			if json.Unmarshal(w.Body.Bytes(), &result) != nil {
				t.Error("invalid response")
			}
			lock.Lock()
			jobs = append(jobs, result.Checks...)
			lock.Unlock()
		}()
	}
	wg.Wait()
	if len(jobs) != 1 {
		t.Fatalf("got %d market fetch claims, want 1", len(jobs))
	}
	job := jobs[0]
	result := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": "34.8", "previousClose": "40", "source": "tushare", "sourceTime": f.s.finance.now().UTC().Format(time.RFC3339)}
	path := "/api/v1/finance-monitor/worker/checks/" + job.ID + "/result"
	result["tradeDate"] = "2000-01-01"
	if w := marketCall(f, c, secret, "POST", path, result); w.Code != 400 {
		t.Fatal("accepted stale date", w.Code)
	}
	result["tradeDate"] = job.TradeDate
	for range 2 {
		if w := marketCall(f, c, secret, "POST", path, result); w.Code != 200 {
			t.Fatalf("report %d %s", w.Code, w.Body.String())
		}
	}
	var count int
	if err := f.s.finance.db.QueryRow(`SELECT count(*) FROM finance_monitor_events`).Scan(&count); err != nil || count != 1 {
		t.Fatal("duplicate events", count, err)
	}
	if err := f.s.finance.db.QueryRow(`SELECT count(*) FROM finance_notification_deliveries`).Scan(&count); err != nil || count != 2 {
		t.Fatal("missing channels", count, err)
	}
	status, data := consoleApplicationCall(f, "GET", "/api/v1/finance-monitor/state", nil, f.tokens.AccessToken)
	if status != 200 {
		t.Fatalf("state %d %s", status, data)
	}
	if strings.Contains(string(data), secret) || strings.Contains(string(data), c.SecretHash) {
		t.Fatal("finance state exposed application credentials")
	}
	var state struct {
		Rules         []financeRule  `json:"rules"`
		Notifications []financeEvent `json:"notifications"`
		Unread        int            `json:"unreadCount"`
	}
	if json.Unmarshal(data, &state) != nil || len(state.Notifications) != 1 || state.Unread != 1 {
		t.Fatal("invalid notification snapshot")
	}
	event := state.Notifications[0]
	if len(event.Hits) != 1 || event.Hits[0].Rule.Price != "35" || len(event.Hits[0].Covered) != 1 {
		t.Fatal("wrong threshold coverage", event)
	}
	for _, rule := range state.Rules {
		if rule.Enabled || rule.CompletedAt == 0 {
			t.Fatal("one-shot covered rule left enabled")
		}
	}
	for range 2 {
		status, _ = consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/notifications/read", map[string]any{"ids": []string{event.ID}}, f.tokens.AccessToken)
		if status != 200 {
			t.Fatal("read failed")
		}
	}
	w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/deliveries/claim", map[string]bool{"ready": true})
	var deliveries struct {
		Deliveries []financeDelivery `json:"deliveries"`
	}
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &deliveries) != nil || len(deliveries.Deliveries) != 1 {
		t.Fatal("Bark claim", w.Code, w.Body.String())
	}
	d := deliveries.Deliveries[0]
	if w = marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/deliveries/claim", map[string]bool{"ready": true}); strings.Contains(w.Body.String(), d.ID) {
		t.Fatal("Bark lease duplicated")
	}
	_, err := f.s.finance.db.Exec(`UPDATE finance_notification_deliveries SET lease_at=? WHERE id=?`, time.Now().Add(-11*time.Minute).UnixMilli(), d.ID)
	if err != nil {
		t.Fatal(err)
	}
	f.s.flushFinanceAPNs(nil)
	if w = marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/deliveries/claim", map[string]bool{"ready": true}); strings.Contains(w.Body.String(), d.ID) {
		t.Fatal("unknown Bark outcome was automatically retried")
	}
	for range 2 {
		w = marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/deliveries/"+d.ID+"/result", map[string]string{"claimToken": d.ClaimToken, "status": "accepted"})
		if w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	status, _ = consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/checks/"+job.ID+"/retry", map[string]any{}, f.tokens.AccessToken)
	if status != 409 {
		t.Fatal("completed check was retryable")
	}
	var payload string
	if err = f.s.finance.db.QueryRow(`SELECT payload FROM finance_monitor_events WHERE typeof(payload)='text' LIMIT 1`).Scan(&payload); err != nil ||
		!json.Valid([]byte(payload)) || !strings.Contains(payload, "招商银行") || strings.Contains(payload, "claimToken") {
		t.Fatalf("expected readable event JSON without worker credentials: %v", err)
	}
	if err = f.s.finance.close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := openFinanceMonitor(f.s.config.Database, f.s.store.aead)
	if err != nil {
		t.Fatal(err)
	}
	f.s.finance = reopened
	f.s.startFinanceOutbox()
	w = marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "after-restart", "protocolVersion": 2})
	if w.Code != 200 || strings.Contains(w.Body.String(), job.ID) {
		t.Fatal("restart repeated a completed check", w.Code, w.Body.String())
	}
	status, data = consoleApplicationCall(f, "GET", "/api/v1/finance-monitor/notifications/"+event.ID, nil, f.tokens.AccessToken)
	if status != 200 || !strings.Contains(string(data), event.ID) {
		t.Fatal("notification history did not survive restart", status)
	}
}
