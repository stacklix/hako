package server

import (
	"context"
	"encoding/json"
	"path/filepath"
	"testing"
)

func TestExpenseHexColor(t *testing.T) {
	for _, color := range []string{"", "0", "FF9500", "#abc", "#123456ff", "#00000g", "#123456\n", "#123456\x00"} {
		if (expenseLabel{ID: "t", Name: "标签", Icon: "tag", Color: color}).valid(false) {
			t.Errorf("accepted invalid color %q", color)
		}
	}
}

func TestExpensePreviewBatch(t *testing.T) {
	f := newFixture(t, true)
	call := func(month string, body any, want int) expenseMonth {
		t.Helper()
		method := "POST"
		if body == nil {
			method = "GET"
		}
		status, data := consoleApplicationCall(f, method, "/api/v1/investment/expenses/"+month, body, f.tokens.AccessToken)
		var m expenseMonth
		if status != want || (want == 200 && json.Unmarshal(data, &m) != nil) {
			t.Fatalf("got %d, want %d: %s", status, want, data)
		}
		return m
	}
	rev := int64(0)
	a := expenseEntry{ID: "a", Day: "2025-01-31", Clock: "08:10:00", Cents: 320, TagIDs: []string{"ride"}}
	b := expenseEntry{ID: "b", Day: "2025-02-01", Clock: "12:00:00", Cents: 2100, TagIDs: []string{"unknown"}}
	batch := expenseMutation{Action: "applyEntries", Revision: &rev,
		CreateTags: []expenseLabel{{ID: "ride", Name: "地铁", Icon: "tag", Color: "#123ABC"}},
		Changes:    []expenseEntryChange{{"add", a.ID, &a}, {"add", b.ID, &b}}}
	call("2025-01", batch, 400)
	if m := call("2025-01", nil, 200); m.Revision != 0 || len(m.Tags) != 0 || len(m.Entries) != 0 {
		t.Fatal("partial write", m)
	}
	b.TagIDs = []string{}
	if m := call("2025-01", batch, 200); m.Revision != 1 || len(m.Tags) != 1 || len(m.Entries) != 1 {
		t.Fatal(m)
	}
	call("2025-01", batch, 409)
	rev = 1
	batch.CreateTags = nil
	call("2025-01", batch, 400)
	batch.Changes = []expenseEntryChange{{"delete", a.ID, nil}, {"delete", a.ID, nil}}
	call("2025-01", batch, 400)
	b.Day, b.Cents = a.Day, 2500
	batch.Changes = []expenseEntryChange{{"edit", b.ID, &b}, {"delete", a.ID, nil}}
	if m := call("2025-01", batch, 200); m.Revision != 2 || len(m.Entries) != 1 || m.Entries[0].Cents != 2500 || m.Tags[0].Count != 0 {
		t.Fatal(m)
	}
	if m := call("2025-02", nil, 200); len(m.Entries) != 0 {
		t.Fatal(m)
	}
}

func TestExpenseCRUD(t *testing.T) {
	f := newFixture(t, true)
	const route = "/api/v1/investment/expenses/2025-01"
	if code, _ := consoleApplicationCall(f, "GET", route, nil, ""); code != 401 {
		t.Fatal(code)
	}
	call := func(path string, body any, status int) expenseMonth {
		t.Helper()
		method := "POST"
		if body == nil {
			method = "GET"
		}
		code, data := consoleApplicationCall(f, method, path, body, f.tokens.AccessToken)
		if code != status {
			t.Fatalf("got %d want %d: %s", code, status, data)
		}
		var m expenseMonth
		if status == 200 && (json.Unmarshal(data, &m) != nil || m.Entries == nil || m.Tags == nil || m.Categories == nil) {
			t.Fatal("bad response")
		}
		return m
	}
	m := call(route, nil, 200)
	if m.Revision != 0 || len(m.Categories) != 0 || len(m.Entries) != 0 {
		t.Fatal(m)
	}
	change := func(action string, payload any) expenseMutation {
		rev := m.Revision
		v := expenseMutation{Action: action, Revision: &rev}
		switch x := payload.(type) {
		case expenseLabel:
			v.Label = &x
		case expenseEntry:
			v.Entry = &x
		case string:
			v.ID = x
		}
		return v
	}
	call(route, map[string]any{"action": "deleteCategory", "id": "meal"}, 400)
	var states int
	if err := f.s.investment.QueryRow("SELECT count(*) FROM investment_expense_state").Scan(&states); err != nil || states != 0 {
		t.Fatal("initialization or GET created expense state", states, err)
	}
	meal := expenseLabel{ID: "meal", Name: "用餐", Icon: "meal", Color: "#123ABC"}
	car := expenseLabel{ID: "ride", Name: "出行", Icon: "vehicle", Color: "#123ABC"}
	batch := change("addCategories", nil)
	batch.Categories = []expenseLabel{meal, {ID: "bad", Name: "错误", Icon: "tag", Color: "#123ABC"}}
	call(route, batch, 400)
	if got := call(route, nil, 200); got.Revision != 0 || len(got.Categories) != 0 {
		t.Fatal("partial category batch", got)
	}
	batch.Categories = []expenseLabel{meal, car}
	m = call(route, batch, 200)
	if m.Revision != 1 || len(m.Categories) != 2 || m.Categories[0] != meal || m.Categories[1] != car {
		t.Fatal(m)
	}
	call(route, batch, 409)
	duplicate := change("addCategories", nil)
	duplicate.Categories = []expenseLabel{{ID: "new", Name: meal.Name, Icon: "sport", Color: "#123ABC"}}
	call(route, duplicate, 400)
	duplicate.Categories = []expenseLabel{{ID: meal.ID, Name: "覆盖", Icon: "study", Color: "#123ABC"}}
	call(route, duplicate, 400)
	if got := call(route, nil, 200); got.Revision != 1 || len(got.Categories) != 2 || got.Categories[0] != meal {
		t.Fatal("overwritten category", got)
	}
	tag := expenseLabel{ID: "T", Name: "朋友", Icon: "tag", Color: "#FFF"}
	call(route, change("saveTag", tag), 400)
	tag.Color = "#f0a2BC"
	add := change("saveTag", tag)
	m = call(route, add, 200)
	call(route, add, 409)
	other := tag
	other.ID = "U"
	call(route, change("saveTag", other), 400)
	other.Name = "周末"
	m = call(route, change("saveTag", other), 200)
	cat := expenseLabel{ID: "C", Name: "读书", Icon: "study", Color: "#00ZX77"}
	call(route, change("saveCategory", cat), 400)
	cat.Color = "#A7B2C3"
	m = call(route, change("saveCategory", cat), 200)
	if got := call(route, nil, 200); got.Tags[0] != tag || got.Categories[2] != cat {
		t.Fatal("expense colors did not round-trip", got)
	}
	e := expenseEntry{ID: "A", Day: "2025-01-20", Clock: "13:46:00", Cents: 1860, CategoryID: "C", TagIDs: []string{"T", "U"}, Note: "新书"}
	m = call(route, change("saveEntry", e), 200)
	if m.Tags[0].Count != 1 || m.Categories[2].Count != 1 || len(m.Entries) != 1 || len(m.Entries[0].TagIDs) != 2 {
		t.Fatal(m)
	}
	bad := e
	bad.Cents = -1
	call(route, change("saveEntry", bad), 400)
	bad = e
	bad.CategoryID = "T"
	call(route, change("saveEntry", bad), 400)
	bad = e
	bad.Cents = 1
	bad.TagIDs = []string{"T", "missing"}
	call(route, change("saveEntry", bad), 400)
	bad.TagIDs = []string{"T", "T"}
	call(route, change("saveEntry", bad), 400)
	if check := call(route, nil, 200); check.Revision != m.Revision || check.Entries[0].Cents != 1860 || len(check.Entries[0].TagIDs) != 2 {
		t.Fatal("partial update")
	}
	tag.Name = "朋友聚餐"
	m = call(route, change("saveTag", tag), 200)
	cat.Name = "学习"
	m = call(route, change("saveCategory", cat), 200)
	if m.Categories[2].Name != cat.Name || m.Tags[0].Name != tag.Name {
		t.Fatal(m)
	}
	e.Day = "2025-02-01"
	e.Cents = 1280
	const feb = "/api/v1/investment/expenses/2025-02"
	m = call(feb, change("saveEntry", e), 200)
	if len(call(route, nil, 200).Entries) != 0 {
		t.Fatal("not moved")
	}
	del := change("deleteCategory", "C")
	del.Target = "T"
	call(route, del, 400)
	del.Target = "meal"
	m = call(route, del, 200)
	m = call(route, change("deleteTag", "T"), 200)
	m = call(feb, nil, 200)
	if len(m.Entries) != 1 || m.Entries[0].CategoryID != "meal" || len(m.Entries[0].TagIDs) != 1 || m.Entries[0].TagIDs[0] != "U" || m.Entries[0].Cents != 1280 {
		t.Fatal(m)
	}
	m = call(feb, change("deleteCategory", "meal"), 200)
	if m.Entries[0].CategoryID != "" {
		t.Fatal(m)
	}
	m = call(feb, change("deleteEntry", "A"), 200)
	if len(m.Entries) != 0 || m.Tags[0].Count != 0 {
		t.Fatal(m)
	}
}

func TestExpensesReopenWithInvestmentAndIsolation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "app.sqlite")
	db, err := openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO investment_expense_state(owner_id,revision) VALUES ('a',1),('empty',0)`); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	add := expenseMutation{Action: "addCategories", Categories: []expenseLabel{
		{ID: "meal", Name: "用餐", Icon: "meal", Color: "#123ABC"}, {ID: "transit", Name: "通勤", Icon: "transit", Color: "#123ABC"},
	}}
	if err := add.apply(tx, "a", "2025-01"); err != nil {
		t.Fatal(err)
	}
	in := expenseMutation{Action: "saveEntry", Entry: &expenseEntry{ID: "sample", Day: "2025-01-02", Clock: "05:23:00", Cents: 1, CategoryID: "meal", TagIDs: []string{}}}
	if err = in.apply(tx, "a", "2025-01"); err != nil {
		t.Fatal(err)
	}
	remove := expenseMutation{Action: "deleteCategory", ID: "transit"}
	if err = remove.apply(tx, "a", "2025-01"); err != nil {
		t.Fatal(err)
	}
	if err = writeExpenseBudget(tx, "a", "2025-01", expenseBudget{Total: 2000, Categories: map[string]int64{"meal": 1500}, AutoRepeat: true}); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	db.Close()
	files, err := filepath.Glob(filepath.Join(filepath.Dir(path), "*.sqlite"))
	if err != nil || len(files) != 1 || filepath.Base(files[0]) != "ledger.sqlite" {
		t.Fatalf("unexpected database files: %v %v", files, err)
	}
	db, err = openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err = db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	budget, source, err := readExpenseBudget(context.Background(), tx, "a", "2025-01")
	if err != nil || source != "2025-01" || budget.Total != 2000 || budget.Categories["meal"] != 1500 || !budget.AutoRepeat {
		t.Fatalf("reopened budget = %+v from %q (%v)", budget, source, err)
	}
	for _, want := range []struct {
		owner               string
		entries, categories int
	}{{"a", 1, 1}, {"b", 0, 0}, {"empty", 0, 0}} {
		m, err := readExpenses(context.Background(), tx, want.owner, "2025-01")
		if err != nil || len(m.Entries) != want.entries || len(m.Categories) != want.categories ||
			(len(m.Categories) > 0 && (m.Categories[0].Count != want.entries || m.Categories[0].Color != "#123ABC")) {
			t.Fatal(m, err)
		}
	}
}

func TestExpenseAndInvestmentWritesAreIndependent(t *testing.T) {
	f := newFixture(t, true)
	owner := f.s.investmentSubject()
	ctx := context.Background()
	state, err := f.s.persistInvestment(ctx, owner, investmentWrite{Tables: investmentRows{
		"investment_accounts": {{"id": "cash", "name": "账户", "account_type": "securities", "currency": "CNY", "sort_order": "0"}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	var revision int64
	const path = "/api/v1/investment/expenses/2025-01"
	change := expenseMutation{Action: "saveEntry", Revision: &revision, Entry: &expenseEntry{
		ID: "sample", Day: "2025-01-02", Clock: "09:00:00", Cents: 2000, CategoryID: "", TagIDs: []string{},
	}}
	if code, body := consoleApplicationCall(f, "POST", path, change, f.tokens.AccessToken); code != 200 {
		t.Fatal(code, string(body))
	}
	var generation, rev int64
	if err = f.s.investment.QueryRow("SELECT generation,revision FROM investment_books WHERE owner_id=?", owner).Scan(&generation, &rev); err != nil ||
		generation != state.Generation || rev != state.Revision {
		t.Fatal("expense write changed investment version", err)
	}
	if _, err = f.s.persistInvestment(ctx, owner, investmentWrite{Generation: state.Generation, Tables: investmentRows{"investment_accounts": {}}}); err != nil {
		t.Fatal(err)
	}
	code, body := consoleApplicationCall(f, "GET", path, nil, f.tokens.AccessToken)
	var m expenseMonth
	if code != 200 || json.Unmarshal(body, &m) != nil || m.Revision != 1 || len(m.Entries) != 1 || m.Entries[0].Cents != 2000 {
		t.Fatal("investment write changed expenses", code, string(body))
	}
}
