package server

import (
	"bytes"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestFinanceWatchlistConsole(t *testing.T) {
	f := newFixture(t, true)
	if status, _ := consoleApplicationCall(f, "GET", financeWatchlistPath, nil, ""); status != 401 {
		t.Fatal(status)
	}
	call := func(method string, body any, expected int) watchlistSnapshot {
		t.Helper()
		code, data := consoleApplicationCall(f, method, financeWatchlistPath, body, f.tokens.AccessToken)
		if code != expected {
			t.Fatalf("status %d, expected %d: %s", code, expected, data)
		}
		var result watchlistSnapshot
		if expected == 200 && (json.Unmarshal(data, &result) != nil || result.Items == nil) {
			t.Fatal("invalid list")
		}
		return result
	}
	list := call("GET", nil, 200)
	if list.Revision != 0 || len(list.Items) != 0 {
		t.Fatal("non-empty initial list")
	}
	a := financeWatch{ID: "5d02c40e-80ee-458e-8800-29d761535c91", Market: "US-ETF", Symbol: "TEST", Name: "Test", Exchange: "XNAS", Note: "private observation", Target: "3.42"}
	b := financeWatch{ID: "44f9c5f5-584f-46ac-8c8b-f3213e6b0395", Market: "A", Symbol: "600000.SH", Name: "测试"}
	list.Items = []financeWatch{a, b}
	saved := call("PUT", list, 200)
	call("PUT", list, 409)
	if saved.Revision != 1 || !reflect.DeepEqual(saved.Items, list.Items) || !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("lost order or metadata")
	}
	var data []byte
	if err := f.s.finance.db.QueryRow("SELECT items FROM finance_watchlists").Scan(&data); err != nil || !bytes.Contains(data, []byte(a.Note)) {
		t.Fatal("expected readable watchlist JSON")
	}
	duplicate := b
	duplicate.Market = "US"
	duplicate.Symbol = a.Symbol
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}}, 400)
	duplicate = b
	duplicate.ID = a.ID
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}}, 400)
	b.Target = "NaN"
	call("PUT", watchlistSnapshot{1, []financeWatch{b}}, 400)
	call("PUT", map[string]any{"revision": 1}, 400)
	call("PUT", map[string]any{"items": []financeWatch{}}, 400)
	if !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("invalid request changed list")
	}
	empty := call("PUT", watchlistSnapshot{1, []financeWatch{}}, 200)
	call("PUT", saved, 409)
	if empty.Revision != 2 || !reflect.DeepEqual(empty, call("GET", nil, 200)) {
		t.Fatal("stale write restored removed items")
	}
}

func TestFinanceV3WatchlistUpgrade(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	db, err := sql.Open("sqlite", path+".finance.sqlite")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	cipher := financeSchemaTestCipher(t)
	seal := func(id string) []byte {
		nonce := make([]byte, cipher.NonceSize())
		if _, err := rand.Read(nonce); err != nil {
			t.Fatal(err)
		}
		return cipher.Seal(nonce, nonce, []byte(`{"id":"`+id+`","note":"保留","extension":1}`), []byte("finance-monitor/v1/"+id))
	}
	old := strings.ReplaceAll(financeMonitorSchema, "payload TEXT NOT NULL DEFAULT '{}'", "payload BLOB NOT NULL")
	original := seal("stock")
	if _, err = db.Exec(old + "PRAGMA user_version=3"); err != nil {
		t.Fatal(err)
	}
	for _, row := range []struct {
		query string
		value []byte
	}{
		{`INSERT INTO finance_monitor_instruments VALUES ('stock',?)`, original},
		{`INSERT INTO finance_monitor_rules VALUES ('rule','stock',1,'lt',1,0,?)`, seal("rule")},
		{`INSERT INTO finance_monitor_checks VALUES ('check','stock','2026-12-11',1,2,'completed','worker','',1,1,?)`, seal("check")},
		{`INSERT INTO finance_monitor_events VALUES ('event','check',1,2,?)`, seal("event")},
		{`INSERT INTO finance_monitor_event_rules VALUES ('event','rule',2,'',?)`, seal("event/rule")},
		{`INSERT INTO finance_notification_deliveries VALUES ('delivery','event','hako','accepted',1,0,0,'','',?)`, seal("wrong")},
	} {
		if _, err = db.Exec(row.query, row.value); err != nil {
			t.Fatal(err)
		}
	}
	if err = initializeFinanceSchema(db, cipher); err == nil || !strings.Contains(err.Error(), "finance_notification_deliveries") {
		t.Fatalf("expected rollback on final table: %v", err)
	}
	var version int
	var data []byte
	if err = db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 3 {
		t.Fatal("partial version upgrade")
	}
	if err = db.QueryRow("SELECT payload FROM finance_monitor_instruments").Scan(&data); err != nil || !bytes.Equal(data, original) {
		t.Fatal("partial conversion")
	}
	if _, err = db.Exec("UPDATE finance_notification_deliveries SET payload=?", seal("delivery")); err != nil {
		t.Fatal(err)
	}
	if err = initializeFinanceSchema(db, cipher); err != nil {
		t.Fatal(err)
	}
	if err = initializeFinanceSchema(db, cipher); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 4 {
		t.Fatal(version, err)
	}
	var count int
	if err = db.QueryRow("SELECT count(*) FROM finance_watchlists").Scan(&count); err != nil || count != 0 {
		t.Fatal(count, err)
	}
	for _, table := range []string{"finance_monitor_instruments", "finance_monitor_rules", "finance_monitor_checks", "finance_monitor_events", "finance_monitor_event_rules", "finance_notification_deliveries"} {
		if err = db.QueryRow("SELECT count(*) FROM " + table + " WHERE typeof(payload)='text' AND json_extract(payload,'$.note')='保留' AND json_extract(payload,'$.extension')=1").Scan(&count); err != nil || count != 1 {
			t.Fatal(table, err)
		}
	}
	if err = db.QueryRow("SELECT count(*) FROM finance_monitor_events WHERE read_at=2").Scan(&count); err != nil || count != 1 {
		t.Fatal("lost read status", err)
	}
}
