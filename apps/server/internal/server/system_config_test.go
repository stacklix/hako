package server

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"hako/server/internal/dbschema"
)

func TestAdminDatabaseSchemas(t *testing.T) {
	f := newFixture(t, true)
	f.s.config.NotificationDataDir = t.TempDir()
	if err := f.s.startNotifications(); err != nil {
		t.Fatal(err)
	}
	logs, err := sql.Open("sqlite", f.s.config.Database+".access.db")
	if err != nil {
		t.Fatal(err)
	}
	_, err = logs.Exec(`CREATE TABLE access_counts (id INTEGER PRIMARY KEY, count INTEGER);
		CREATE INDEX access_total ON access_counts(count);
		INSERT INTO access_counts VALUES (1,123456789);
		PRAGMA user_version = 2;`)
	logs.Close()
	if err != nil {
		t.Fatal(err)
	}

	guest := &adminClient{f: f}
	if code, _, _ := guest.request("GET", "/consilium/api/system/databases", nil, "", ""); code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated schema request: %d", code)
	}
	admin := loginAdmin(f)
	body := admin.call("GET", "system/databases", nil, 200)
	if strings.Contains(string(body), "123456789") {
		t.Fatal("schema response included application row data")
	}
	var result struct {
		Databases []databaseInfo
	}
	if err := json.Unmarshal(body, &result); err != nil {
		t.Fatal(err)
	}
	if len(result.Databases) != 4 {
		t.Fatalf("unexpected schema inventory: %s", body)
	}
	for i, want := range []string{"state", "notification_deliveries", "investment_daily_snapshots", "finance_monitor_rules"} {
		db := result.Databases[i]
		expected := dbschema.CurrentVersion
		if want == "investment_daily_snapshots" {
			expected = investmentSchemaVersion
			if db.ID != "ledger" || db.Name != "个人账本" || db.File != "ledger.sqlite" {
				t.Fatalf("unexpected ledger metadata: %+v", db)
			}
		}
		if want == "finance_monitor_rules" {
			expected = financeMonitorSchemaVersion
		}
		if db.Schema == nil || db.Schema.Version != expected || db.ExpectedVersion != expected || db.Status != "available" {
			t.Fatalf("%s schema is unavailable: %+v", db.Name, db)
		}
		found := false
		for _, table := range db.Schema.Tables {
			if table.Name == want {
				found = strings.Contains(table.SQL, "CREATE TABLE")
			}
		}
		if !found {
			t.Fatalf("missing %s table definition", want)
		}
	}
}

func TestAdminDatabaseQuery(t *testing.T) {
	f := newFixture(t, true)
	_, err := f.s.store.db.Exec(`CREATE TABLE preview(id INTEGER PRIMARY KEY, value TEXT); INSERT INTO preview VALUES (1,'<script>text</script>'),(2,NULL);`)
	if err != nil {
		t.Fatal(err)
	}
	guest := &adminClient{f: f}
	path := "/consilium/api/system/databases/main/query"
	body := map[string]any{"sql": "SELECT * FROM preview ORDER BY id", "limit": 1}
	if code, _, _ := guest.request("POST", path, body, f.s.config.PublicURL, ""); code != 401 {
		t.Fatalf("guest query: %d", code)
	}
	admin := loginAdmin(f)
	if code, _, _ := admin.request("POST", path, body, f.s.config.PublicURL, "wrong"); code != 403 {
		t.Fatalf("missing CSRF protection: %d", code)
	}
	if code, _, _ := admin.request("POST", path, body, "https://other.example", admin.csrf); code != 403 {
		t.Fatalf("missing origin protection: %d", code)
	}
	data := admin.call("POST", "system/databases/main/query", body, 200)
	var result dbschema.QueryResult
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	if len(result.Columns) != 2 || len(result.Rows) != 1 || !result.HasMore {
		t.Fatalf("bad result: %s", data)
	}
	admin.call("POST", "system/databases/main/query", map[string]any{"sql": "DELETE FROM preview"}, 400)
	admin.call("POST", "system/databases/main/query", map[string]any{"sql": "SELECT 1; DROP TABLE preview"}, 400)
	admin.call("POST", "system/databases/missing/query", body, 404)
	admin.call("POST", "system/databases/notifications/query", body, 409)
	admin.call("POST", "system/databases/access/query", body, 404)
	admin.call("POST", "system/databases/investment/query", body, 404)
	admin.call("POST", "system/databases/ledger/query", map[string]any{"sql": "SELECT * FROM preview"}, 400)
	admin.call("POST", "system/databases/ledger/query", map[string]any{"sql": "SELECT * FROM investment_accounts"}, 200)
	admin.call("POST", "system/databases/ledger/query", map[string]any{"sql": "SELECT * FROM investment_expenses"}, 200)
	item, err := financeJSON(map[string]string{"symbol": "private-symbol"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = f.s.finance.db.Exec("INSERT INTO finance_monitor_instruments(id,payload) VALUES (?,?)", "fixture", item); err != nil {
		t.Fatal(err)
	}
	financeData := admin.call("POST", "system/databases/finance/query", map[string]any{"sql": "SELECT id,payload FROM finance_monitor_instruments"}, 200)
	if err = json.Unmarshal(financeData, &result); err != nil || len(result.Rows) != 1 || result.Rows[0][0] != "fixture" || !strings.Contains(string(financeData), "private-symbol") {
		t.Fatalf("finance query did not return readable JSON: %s, %v", financeData, err)
	}
	for _, query := range []string{"DELETE FROM finance_monitor_instruments", "PRAGMA user_version", "ATTACH DATABASE ':memory:' AS extra", "SELECT 1; DROP TABLE finance_monitor_rules", "SELECT * FROM investment_accounts"} {
		admin.call("POST", "system/databases/finance/query", map[string]any{"sql": query}, 400)
	}
	f.s.config.NotificationDataDir = t.TempDir()
	if err := f.s.startNotifications(); err != nil {
		t.Fatal(err)
	}
	admin.call("POST", "system/databases/notifications/query", map[string]any{"sql": "SELECT * FROM notification_deliveries"}, 200)
	logs, err := sql.Open("sqlite", f.s.config.Database+".access.db")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := logs.Exec("CREATE TABLE test_counts(count INTEGER); INSERT INTO test_counts VALUES (42)"); err != nil {
		t.Fatal(err)
	}
	logs.Close()
	admin.call("POST", "system/databases/access/query", map[string]any{"sql": "SELECT * FROM test_counts"}, 404)
}

func TestAdminFinanceDatabaseUnavailable(t *testing.T) {
	f := newFixture(t, true)
	finance := f.s.finance
	if err := finance.close(); err != nil {
		t.Fatal(err)
	}
	f.s.finance = nil
	t.Cleanup(func() { f.s.finance = finance })
	a := loginAdmin(f)
	a.call("POST", "system/databases/finance/query", map[string]any{"sql": "SELECT 1"}, 409)
	var result struct{ Databases []databaseInfo }
	if err := json.Unmarshal(a.call("GET", "system/databases", nil, 200), &result); err != nil {
		t.Fatal(err)
	}
	for _, database := range result.Databases {
		if database.ID == "finance" && database.Status == "disabled" && database.Schema == nil {
			return
		}
	}
	t.Fatal("unavailable finance database was not included in the inventory")
}
