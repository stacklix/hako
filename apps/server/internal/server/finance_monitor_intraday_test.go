package server

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestFinanceIntradayCalendarSlots(t *testing.T) {
	calendars := []tradingCalendar{}
	for _, market := range []string{"CN_A", "HK", "US"} {
		calendars = append(calendars, tradingCalendar{Market: market, Year: 2026, TradingDays: strings.Repeat("1", 365), SessionOverrides: map[string][]marketSession{}})
	}
	calendars[2].SessionOverrides["2026-11-27"] = []marketSession{{Open: "09:30", Close: "13:00"}}
	for _, test := range []struct{ market, date, slot string }{
		{"CN_A", "2026-12-11T09:34:59+08:00", ""},
		{"CN_A", "2026-12-11T09:35:00+08:00", "09:35"},
		{"CN_A", "2026-12-11T09:39:59+08:00", "09:35"},
		{"CN_A", "2026-12-11T11:30:00+08:00", ""},
		{"CN_A", "2026-12-11T12:30:00+08:00", ""},
		{"CN_A", "2026-12-11T13:05:00+08:00", "13:05"},
		{"HK", "2026-12-11T12:30:00+08:00", ""},
		{"US", "2026-06-10T13:36:00Z", "09:35"},
		{"US", "2026-12-11T14:36:00Z", "09:35"},
		{"US", "2026-11-27T18:00:00Z", ""},
	} {
		now, _ := time.Parse(time.RFC3339, test.date)
		slot, expires, known := financeCheckWindow(calendars, test.market, now)
		if !known || (test.slot == "" && !slot.IsZero()) || (test.slot != "" && slot.In(calendarLocation(test.market)).Format("15:04") != test.slot) {
			t.Fatalf("%+v: %v %v", test, slot, known)
		}
		if !slot.IsZero() && expires.Sub(slot) > 5*time.Minute {
			t.Fatal("invalid slot expiry")
		}
	}
	if _, _, known := financeCheckWindow(nil, "US", time.Now()); known {
		t.Fatal("missing calendar guessed as trading day")
	}
}

func TestFinanceIntradayExactPercentComparisons(t *testing.T) {
	price, _ := financePrice("38")
	previous, _ := financePrice("40")
	five, _ := financePrice("5")
	if financeMatches("fall", price, previous, five) {
		t.Fatal("equality must not trigger")
	}
	price, _ = financePrice("37.999999")
	if !financeMatches("fall", price, previous, five) {
		t.Fatal("exact boundary lost to rounding")
	}
	price, _ = financePrice("999999999.999999")
	previous, _ = financePrice("999999999")
	if financeMatches("rise", price, previous, five) {
		t.Fatal("large prices overflowed")
	}
	if financeChangePercent(38_000000, 40_000000) != "-5" || financeChangePercent(40_000000, 40_000000) != "0" {
		t.Fatal("invalid displayed percentage")
	}
}

func TestFinanceIntradayDeeperThresholdsDeduplicateAcrossSlotsAndRestart(t *testing.T) {
	f, client, secret := setupFinanceFixture(t)
	local := time.Now().In(calendarLocation("CN_A"))
	now := time.Date(local.Year(), local.Month(), local.Day(), 10, 36, 0, 0, local.Location())
	f.s.finance.now = func() time.Time { return now }
	instrument := financeInstrument{Market: "CN_A", Symbol: "600036.SH", Exchange: "SH", Name: "招商银行", Currency: "CNY", AssetType: "stock"}
	for _, rule := range []financeRule{
		{ID: "price38", Instrument: instrument, Condition: "lt", Price: "38", Importance: "normal", Frequency: "daily", Enabled: true},
		{ID: "price35", Instrument: instrument, Condition: "lt", Price: "35", Importance: "critical", Frequency: "daily", Enabled: true},
		{ID: "fall2", Instrument: instrument, Condition: "fall", Price: "2", Importance: "normal", Frequency: "daily", Enabled: true},
		{ID: "fall5", Instrument: instrument, Condition: "fall", Price: "5", Importance: "critical", Frequency: "daily", Enabled: true},
	} {
		status, body := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken)
		if status != 200 {
			t.Fatal(status, string(body))
		}
	}
	claim := func() financeCheck {
		t.Helper()
		w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "2.0.0", "protocolVersion": 2})
		var result struct {
			Checks []financeCheck `json:"checks"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || len(result.Checks) != 1 {
			t.Fatal(w.Code, w.Body.String())
		}
		return result.Checks[0]
	}
	count := func() int {
		t.Helper()
		var n int
		if err := f.s.finance.db.QueryRow(`SELECT count(*) FROM finance_monitor_events`).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	for _, test := range []struct {
		price  string
		events int
	}{{"38.8", 1}, {"37.6", 2}, {"37.6", 2}, {"34.5", 3}, {"39", 3}, {"37.6", 3}} {
		job := claim()
		if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "2.0.0", "protocolVersion": 2}); strings.Contains(w.Body.String(), job.ID) {
			t.Fatal("same slot claimed twice")
		}
		body := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": test.price, "previousClose": "40", "source": "tushare", "sourceTime": now.UTC().Format(time.RFC3339)}
		for range 2 {
			if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/"+job.ID+"/result", body); w.Code != 200 {
				t.Fatal(w.Code, w.Body.String())
			}
		}
		if count() != test.events {
			t.Fatalf("price %s got %d events want %d", test.price, count(), test.events)
		}
		now = now.Add(5 * time.Minute)
	}
	status, data := consoleApplicationCall(f, "GET", "/api/v1/finance-monitor/state", nil, f.tokens.AccessToken)
	var snapshot struct {
		Rules []financeRule `json:"rules"`
	}
	if status != 200 || json.Unmarshal(data, &snapshot) != nil {
		t.Fatal(status, string(data))
	}
	for _, rule := range snapshot.Rules {
		if rule.ID == "price35" {
			status, data = consoleApplicationCall(f, "DELETE", "/api/v1/finance-monitor/rules/"+rule.ID, map[string]any{"revision": rule.Revision}, f.tokens.AccessToken)
			if status != 200 {
				t.Fatal(status, string(data))
			}
			rule.ID = "recreated-price35"
			rule.Revision = 0
			status, data = consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken)
			if status != 200 {
				t.Fatal(status, string(data))
			}
		}
	}
	if err := f.s.finance.close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := openFinanceMonitor(f.s.config.Database, f.s.store.aead)
	if err != nil {
		t.Fatal(err)
	}
	f.s.finance = reopened
	f.s.finance.now = func() time.Time { return now }
	f.s.startFinanceOutbox()
	job := claim()
	body := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": "34", "previousClose": "40", "source": "tushare", "sourceTime": now.UTC().Format(time.RFC3339)}
	if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/"+job.ID+"/result", body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	if count() != 3 {
		t.Fatal("restart reset daily threshold state")
	}
	now = now.AddDate(0, 0, 1)
	job = claim()
	body["claimToken"] = job.ClaimToken
	body["tradeDate"] = job.TradeDate
	body["sourceTime"] = now.UTC().Format(time.RFC3339)
	if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/"+job.ID+"/result", body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	if count() != 4 {
		t.Fatal("new trading date did not reset daily eligibility")
	}
}

func TestFinanceIntradayRejectsStaleQuotesAndUsesPriceWithoutPreviousClose(t *testing.T) {
	f, client, secret := setupFinanceFixture(t)
	local := time.Now().In(calendarLocation("CN_A"))
	now := time.Date(local.Year(), local.Month(), local.Day(), 10, 36, 0, 0, local.Location())
	f.s.finance.now = func() time.Time { return now }
	if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "1.0.0"}); w.Code != 409 {
		t.Fatal("old opening-price worker received intraday work", w.Code)
	}
	instrument := financeInstrument{Market: "CN_A", Symbol: "600036.SH", Exchange: "SH", Name: "招商银行", Currency: "CNY", AssetType: "stock"}
	for _, rule := range []financeRule{
		{ID: "price", Instrument: instrument, Condition: "lt", Price: "38", Importance: "normal", Frequency: "daily", Enabled: true},
		{ID: "fall", Instrument: instrument, Condition: "fall", Price: "5", Importance: "critical", Frequency: "daily", Enabled: true},
	} {
		status, body := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken)
		if status != 200 {
			t.Fatal(status, string(body))
		}
	}
	claim := func() financeCheck {
		t.Helper()
		w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "2.0.0", "protocolVersion": 2})
		var result struct {
			Checks []financeCheck `json:"checks"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || len(result.Checks) != 1 {
			t.Fatal(w.Code, w.Body.String())
		}
		return result.Checks[0]
	}
	job := claim()
	body := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": "34", "previousClose": "", "source": "tushare", "sourceTime": now.Add(-6 * time.Minute).Format(time.RFC3339)}
	path := "/api/v1/finance-monitor/worker/checks/" + job.ID + "/result"
	if w := marketCall(f, client, secret, "POST", path, body); w.Code != 400 {
		t.Fatal("stale quote accepted", w.Code)
	}
	body["sourceTime"] = now.Format(time.RFC3339)
	for range 2 {
		if w := marketCall(f, client, secret, "POST", path, body); w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	status, data := consoleApplicationCall(f, "GET", "/api/v1/finance-monitor/state", nil, f.tokens.AccessToken)
	var snapshot struct {
		Checks []financeCheck `json:"checks"`
		Events []financeEvent `json:"notifications"`
	}
	if status != 200 || json.Unmarshal(data, &snapshot) != nil || len(snapshot.Events) != 1 || len(snapshot.Checks) != 1 {
		t.Fatal(status, string(data))
	}
	event := snapshot.Events[0]
	if len(event.Hits) != 1 || event.Hits[0].Rule.Condition != "lt" || event.Importance != "normal" || event.SourceTime != body["sourceTime"] || snapshot.Checks[0].Error != "previous_close_missing" {
		t.Fatal("missing previous close produced a percentage alert or lost its explanation", snapshot)
	}
	now = now.Add(5 * time.Minute)
	job = claim()
	body["claimToken"] = job.ClaimToken
	body["sourceTime"] = now.Format(time.RFC3339)
	now = time.UnixMilli(job.ExpiresAt)
	if w := marketCall(f, client, secret, "POST", "/api/v1/finance-monitor/worker/checks/"+job.ID+"/result", body); w.Code != 409 {
		t.Fatal("expired slot accepted", w.Code)
	}
	var events int
	if err := f.s.finance.db.QueryRow(`SELECT count(*) FROM finance_monitor_events`).Scan(&events); err != nil || events != 1 {
		t.Fatal(events, err)
	}
}
