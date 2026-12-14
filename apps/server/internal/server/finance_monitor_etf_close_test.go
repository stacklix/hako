package server

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestMainlandETFClosingMonitorDoesNotChangeUS(t *testing.T) {
	if !financeClosingOnly(financeInstrument{Market: "CN_A", AssetType: "etf"}) || financeClosingOnly(financeInstrument{Market: "US", AssetType: "etf"}) || financeClosingOnly(financeInstrument{Market: "CN_A", AssetType: "stock"}) {
		t.Fatal("incorrect close-only scope")
	}
	calendars := []tradingCalendar{{Market: "CN_A", Year: 2026, TradingDays: strings.Repeat("1", 365), SessionOverrides: map[string][]marketSession{}}}
	for _, clock := range []string{"10:00", "15:59", "16:00", "23:00"} {
		now, _ := time.Parse(time.RFC3339, "2026-12-11T"+clock+":00+08:00")
		slot, expires, known := financeClosingWindow(calendars, now)
		if !known || ((clock == "10:00" || clock == "15:59") != slot.IsZero()) {
			t.Fatal(clock, slot)
		}
		if !slot.IsZero() && (slot.Format("15:04") != "16:00" || expires.Sub(slot) != 8*time.Hour) {
			t.Fatal(slot, expires)
		}
	}
	f, c, secret := setupFinanceFixture(t)
	local := time.Now().In(calendarLocation("CN_A"))
	now := time.Date(local.Year(), local.Month(), local.Day(), 10, 0, 0, 0, local.Location())
	f.s.finance.now = func() time.Time { return now }
	if _, err := f.s.investment.Exec("UPDATE market_trading_calendars SET session_overrides='{}' WHERE market='CN_A'"); err != nil {
		t.Fatal(err)
	}
	rule := financeRule{ID: "etf-close", Instrument: financeInstrument{Market: "CN_A", Symbol: "510300.SH", Exchange: "SH", Name: "ETF", Currency: "CNY", AssetType: "etf"}, Condition: "lt", Price: "5", Frequency: "daily", Enabled: true, Importance: "normal"}
	if status, data := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken); status != 200 {
		t.Fatal(status, string(data))
	}
	claim := func(close bool) []financeCheck {
		t.Helper()
		body := map[string]any{"version": "2.0.2", "protocolVersion": 2}
		if close {
			body["quoteKinds"] = []string{"price", "close"}
		}
		w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", body)
		var result struct {
			Checks []financeCheck `json:"checks"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil {
			t.Fatal(w.Code, w.Body.String())
		}
		return result.Checks
	}
	if len(claim(true)) != 0 {
		t.Fatal("ETF received intraday work")
	}
	now = now.Add(6*time.Hour + time.Minute)
	if len(claim(false)) != 0 {
		t.Fatal("A worker without closing-price capability received an ETF job")
	}
	jobs := claim(true)
	if len(jobs) != 1 || jobs[0].QuoteKind != "close" {
		t.Fatal(jobs)
	}
	job := jobs[0]
	body := map[string]any{"claimToken": job.ClaimToken, "status": "completed", "tradeDate": job.TradeDate, "price": "4", "previousClose": "4.1", "source": "tushare", "sourceTime": now.UTC().Format(time.RFC3339)}
	path := "/api/v1/finance-monitor/worker/checks/" + job.ID + "/result"
	if w := marketCall(f, c, secret, "POST", path, body); w.Code != 400 {
		t.Fatal("realtime ETF quote accepted", w.Code, w.Body.String())
	}
	body["sourceTime"] = time.UnixMilli(job.ScheduledAt).Add(-time.Hour).UTC().Format(time.RFC3339)
	if w := marketCall(f, c, secret, "POST", path, body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	now = now.Add(time.Hour)
	if len(claim(true)) != 0 {
		t.Fatal("ETF close was checked repeatedly on the same day")
	}
}
