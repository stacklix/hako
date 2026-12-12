package server

import (
	"encoding/json"
	"testing"
	"time"
)

func TestFinanceExplicitRetryKeepsFrozenRuleVersions(t *testing.T) {
	f, c, secret := setupFinanceFixture(t)
	rule := financeRule{ID: "retry-rule", Instrument: financeInstrument{Market: "CN_A", Symbol: "600036.SH", Exchange: "SH", Name: "招商银行", Currency: "CNY", AssetType: "stock"}, Condition: "lt", Price: "35", Importance: "normal", Frequency: "daily", Enabled: true}
	status, data := consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/rules", rule, f.tokens.AccessToken)
	if status != 200 {
		t.Fatal(status, string(data))
	}
	var saved struct {
		Rule financeRule `json:"rule"`
	}
	if err := json.Unmarshal(data, &saved); err != nil {
		t.Fatal(err)
	}
	claim := func() financeCheck {
		t.Helper()
		w := marketCall(f, c, secret, "POST", "/api/v1/finance-monitor/worker/checks/claim", map[string]any{"version": "test", "protocolVersion": 2})
		var result struct {
			Checks []financeCheck `json:"checks"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || len(result.Checks) != 1 {
			t.Fatal("claim", w.Code, w.Body.String())
		}
		return result.Checks[0]
	}
	job := claim()
	path := "/api/v1/finance-monitor/worker/checks/" + job.ID + "/result"
	if w := marketCall(f, c, secret, "POST", path, map[string]string{"claimToken": job.ClaimToken, "status": "failed", "error": "provider_unavailable"}); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	changed := saved.Rule
	changed.Price = "30"
	changed.Enabled = false
	status, data = consoleApplicationCall(f, "PUT", "/api/v1/finance-monitor/rules/"+changed.ID, changed, f.tokens.AccessToken)
	if status != 200 {
		t.Fatal(status, string(data))
	}
	status, data = consoleApplicationCall(f, "POST", "/api/v1/finance-monitor/checks/"+job.ID+"/retry", map[string]any{}, f.tokens.AccessToken)
	if status != 200 {
		t.Fatal(status, string(data))
	}
	retry := claim()
	if retry.ID != job.ID || retry.Attempt != 2 || len(retry.Rules) != 1 || retry.Rules[0].Price != "35" {
		t.Fatal("retry lost its frozen rule", retry)
	}
	w := marketCall(f, c, secret, "POST", path, map[string]string{"claimToken": retry.ClaimToken, "status": "completed", "tradeDate": retry.TradeDate, "price": "34", "previousClose": "40", "source": "tushare", "sourceTime": f.s.finance.now().UTC().Format(time.RFC3339)})
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var count int
	if err := f.s.finance.db.QueryRow(`SELECT count(*) FROM finance_monitor_events`).Scan(&count); err != nil || count != 1 {
		t.Fatal("frozen threshold not applied", count, err)
	}
}
