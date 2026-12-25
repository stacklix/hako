package server

import (
	"context"
	"encoding/json"
	"path/filepath"
	"testing"
	"time"
)

func TestExpenseBudgetAPI(t *testing.T) {
	f := newFixture(t, true)
	now := time.Now().UTC().Add(8 * time.Hour)
	first := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, time.UTC)
	month := func(delta int) string { return first.AddDate(0, delta, 0).Format("2006-01") }
	call := func(delta int, body any, want int) expenseMonth {
		t.Helper()
		method := "GET"
		if body != nil {
			method = "POST"
		}
		status, data := consoleApplicationCall(f, method, "/api/v1/investment/expenses/"+month(delta), body, f.tokens.AccessToken)
		var out expenseMonth
		if status != want || (want == 200 && json.Unmarshal(data, &out) != nil) {
			t.Fatalf("%d want %d: %s", status, want, data)
		}
		return out
	}
	call(0, map[string]any{"revision": 0, "action": "saveCategory", "label": expenseLabel{ID: "meal", Name: "餐饮", Icon: "meal", Color: "#abcdef"}}, 200)
	call(0, map[string]any{"revision": 1, "action": "saveTag", "label": expenseLabel{ID: "t", Name: "标签", Icon: "tag", Color: "#abc123"}}, 200)
	payload := func(rev int, n int, repeat bool, cats map[string]int) map[string]any {
		return map[string]any{"revision": rev, "action": "saveBudget", "budget": map[string]any{"total": n, "categories": cats, "autoRepeat": repeat}}
	}
	call(0, map[string]any{"action": "saveBudget", "revision": 2}, 400)
	call(0, map[string]any{"action": "saveBudget", "revision": 2, "budget": map[string]any{}}, 400)
	for _, bad := range []map[string]int{nil, {"t": 3}, {"missing": 1}, {"meal": 0}, {"meal": -2}, {"meal": 1000000000}, {"": 10}} {
		call(0, payload(2, 100, true, bad), 400)
	}
	empty := map[string]int{}
	call(0, payload(2, -1, true, empty), 400)
	call(2, payload(2, 500, true, empty), 400)
	plan := payload(2, 500000, true, map[string]int{"meal": 10000})
	got := call(0, plan, 200)
	if got.Revision != 3 || got.Budget.Total != 500000 || got.Budget.Categories["meal"] != 10000 || !got.Budget.AutoRepeat {
		t.Fatal(got)
	}
	call(0, plan, 409)
	if next := call(1, nil, 200); next.BudgetSource != month(0) || next.Budget.Total != 500000 || next.Revision != 3 {
		t.Fatal(next)
	}
	if old := call(-1, nil, 200); old.Budget.Total != 0 {
		t.Fatal(old)
	}
	call(1, payload(3, 100, true, empty), 200)
	call(0, payload(4, 0, false, map[string]int{"meal": 20000}), 200)
	if next := call(1, nil, 200); next.Budget.Total != 100 {
		t.Fatal(next)
	}
	call(0, map[string]any{"action": "deleteCategory", "revision": 5, "id": "meal"}, 200)
	if cur := call(0, nil, 200); len(cur.Budget.Categories) != 0 || cur.Revision != 6 {
		t.Fatal(cur)
	}
	call(1, payload(6, 0, false, empty), 200)
	if next := call(1, nil, 200); next.Budget.Total != 0 || next.Budget.AutoRepeat {
		t.Fatal(next)
	}
}

func TestBudgetHistoryAndOwnerIsolation(t *testing.T) {
	db, err := openInvestmentDB(filepath.Join(t.TempDir(), "main.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	ctx := context.Background()
	check := func(owner, month string, n int64) {
		t.Helper()
		b, _, err := readExpenseBudget(ctx, tx, owner, month)
		if err != nil || b.Total != n {
			t.Fatal(month, b, err)
		}
	}
	save := func(month, date string, n int64, repeat bool) {
		t.Helper()
		now, _ := time.Parse(time.DateOnly, date)
		in := expenseBudgetInput{Total: &n, AutoRepeat: &repeat, Categories: map[string]int64{}}
		if err := in.save(tx, "a", month, nil, now); err != nil {
			t.Fatal(err)
		}
	}
	save("2025-11", "2025-11-01", 240, true)
	check("a", "2026-03", 240)
	check("b", "2026-03", 0)
	save("2025-12", "2026-03-01", 560, false)
	check("a", "2025-11", 240)
	check("a", "2025-12", 560)
	check("a", "2026-01", 240)
	check("a", "2026-03", 240)
	save("2026-03", "2026-03-01", 700, false)
	check("a", "2026-04", 0)
	save("2026-03", "2026-03-01", 0, false)
	check("a", "2026-04", 0)
	check("a", "2026-02", 240)
}
