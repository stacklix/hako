package server

import (
	"encoding/json"
	"testing"
	"time"
)

func TestFinanceMainlandETFIntraday(t *testing.T) {
	f, c, secret := setupFinanceFixture(t)
	local := time.Now().In(calendarLocation("CN_A"))
	now := time.Date(local.Year(), local.Month(), local.Day(), 10, 0, 0, 0, local.Location())
	f.s.finance.now = func() time.Time { return now }
	if _, err := f.s.investment.Exec("UPDATE market_trading_calendars SET session_overrides='{}' WHERE market='CN_A'"); err != nil {
		t.Fatal(err)
	}
	rule := financeRule{ID: "etf-price", Instrument: financeInstrument{Market: "CN_A", Symbol: "510300.SH", Exchange: "SH", Name: "ETF", Currency: "CNY", AssetType: "etf"}, Condition: "lt", Price: "5", Frequency: "daily", Enabled: true, Importance: "normal"}
	if status, data := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken); status != 200 {
		t.Fatal(status, string(data))
	}
	claim := func() []financeCheck {
		t.Helper()
		body := map[string]any{"version": "2.1.0", "protocolVersion": 2, "quoteKinds": []string{"price"}}
		w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", body)
		var result struct {
			Checks []financeCheck `json:"checks"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil {
			t.Fatal(w.Code, w.Body.String())
		}
		return result.Checks
	}
	jobs := claim()
	if len(jobs) != 1 || jobs[0].QuoteKind != "price" || jobs[0].ExpiresAt-jobs[0].ScheduledAt != financeCheckInterval.Milliseconds() {
		t.Fatal(jobs)
	}
	job := jobs[0]
	body := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": "4", "previousClose": "4.1", "source": "longbridge", "sourceTime": now.Add(-6 * time.Minute).UTC().Format(time.RFC3339)}
	path := "/api/v1/finance-monitor/worker/checks/" + job.ID + "/result"
	if w := marketCall(f, c, secret, "POST", path, body); w.Code != 400 {
		t.Fatal("stale ETF quote accepted", w.Code, w.Body.String())
	}
	body["sourceTime"] = now.UTC().Format(time.RFC3339)
	if w := marketCall(f, c, secret, "POST", path, body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	now = now.Add(4 * time.Minute)
	if len(claim()) != 0 {
		t.Fatal("duplicate ETF job in a five-minute slot")
	}
	now = now.Add(time.Minute)
	if next := claim(); len(next) != 1 || next[0].ScheduledAt != now.UnixMilli() {
		t.Fatal("missing next ETF slot", next)
	}
	for _, hour := range []int{12, 15, 16} {
		now = time.Date(local.Year(), local.Month(), local.Day(), hour, 0, 0, 0, local.Location())
		if len(claim()) != 0 {
			t.Fatal("ETF job outside regular session", hour)
		}
	}
}
