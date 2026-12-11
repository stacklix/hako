package server

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"database/sql"
	"path/filepath"
	"reflect"
	"testing"

	"hako/server/internal/dbschema"
)

// Frozen deployed schema, deliberately independent of the current initializer.
const financeOpeningSchemaFixture = `
CREATE TABLE finance_monitor_instruments(id TEXT PRIMARY KEY, payload BLOB NOT NULL);
CREATE TABLE finance_monitor_rules(id TEXT PRIMARY KEY, instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id), enabled INTEGER NOT NULL, condition TEXT NOT NULL, threshold INTEGER NOT NULL, deleted_at INTEGER NOT NULL DEFAULT 0, payload BLOB NOT NULL);
CREATE UNIQUE INDEX finance_monitor_rule_price ON finance_monitor_rules(instrument_id,condition,threshold) WHERE deleted_at=0;
CREATE TABLE finance_monitor_checks(id TEXT PRIMARY KEY, instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id), trade_date TEXT NOT NULL, status TEXT NOT NULL, worker_id TEXT NOT NULL, claim_hash TEXT NOT NULL, claimed_at INTEGER NOT NULL, attempt INTEGER NOT NULL DEFAULT 1, payload BLOB NOT NULL, UNIQUE(instrument_id,trade_date));
CREATE TABLE finance_monitor_events(id TEXT PRIMARY KEY, check_id TEXT NOT NULL UNIQUE REFERENCES finance_monitor_checks(id), created_at INTEGER NOT NULL, read_at INTEGER NOT NULL DEFAULT 0, payload BLOB NOT NULL);
CREATE TABLE finance_monitor_event_rules(event_id TEXT NOT NULL REFERENCES finance_monitor_events(id), rule_id TEXT NOT NULL, revision INTEGER NOT NULL, covered_by_rule_id TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, PRIMARY KEY(event_id,rule_id));
CREATE TABLE finance_notification_deliveries(id TEXT PRIMARY KEY, event_id TEXT NOT NULL REFERENCES finance_monitor_events(id), channel TEXT NOT NULL, status TEXT NOT NULL, attempt INTEGER NOT NULL DEFAULT 0, next_attempt INTEGER NOT NULL DEFAULT 0, lease_at INTEGER NOT NULL DEFAULT 0, worker_id TEXT NOT NULL DEFAULT '', claim_hash TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, UNIQUE(event_id,channel));
CREATE TABLE finance_monitor_workers(id TEXT PRIMARY KEY, last_seen INTEGER NOT NULL, version TEXT NOT NULL);
CREATE INDEX finance_monitor_events_date ON finance_monitor_events(created_at DESC,id);
CREATE INDEX finance_monitor_delivery_pending ON finance_notification_deliveries(channel,status,next_attempt);
`

func financeOpeningFixture(t *testing.T) (*financeMonitorStore, string, []financeRule) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "hako.db")
	db, err := sql.Open("sqlite", path+".finance.sqlite")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	db.SetMaxOpenConns(1)
	if _, err = db.Exec(`PRAGMA foreign_keys=ON`); err != nil {
		t.Fatal(err)
	}
	if err = dbschema.InitializeVersion(db, 2, func(tx *sql.Tx) error { _, e := tx.Exec(financeOpeningSchemaFixture); return e }); err != nil {
		t.Fatal(err)
	}
	block, err := aes.NewCipher(make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		t.Fatal(err)
	}
	f := &financeMonitorStore{db: db, aead: aead}
	instrument := financeInstrument{Market: "CN_A", Symbol: "600036.SH", Exchange: "SH", Name: "招商银行", Currency: "CNY", AssetType: "stock"}
	instrument.ID = financeInstrumentID(instrument)
	seal := func(id string, value any) []byte {
		t.Helper()
		data, e := f.seal(id, value)
		if e != nil {
			t.Fatal(e)
		}
		return data
	}
	exec := func(query string, args ...any) {
		t.Helper()
		if _, e := db.Exec(query, args...); e != nil {
			t.Fatal(e)
		}
	}
	exec(`INSERT INTO finance_monitor_instruments VALUES(?,?)`, instrument.ID, seal(instrument.ID, instrument))
	rules := []financeRule{
		{ID: "old38", Instrument: instrument, Condition: "lt", Price: "38", Importance: "critical", Frequency: "daily", Enabled: true, Revision: 7, EffectiveFrom: "2026-12-11", Note: "保留备注"},
		{ID: "old35", Instrument: instrument, Condition: "lt", Price: "35", Importance: "normal", Frequency: "daily", Enabled: true, Revision: 2, EffectiveFrom: "2026-12-11"},
		{ID: "old-once", Instrument: instrument, Condition: "gt", Price: "40", Importance: "normal", Frequency: "once", Enabled: false, Revision: 3, EffectiveFrom: "2026-12-10", CompletedAt: 123},
	}
	for _, rule := range rules {
		threshold, _ := financePrice(rule.Price)
		exec(`INSERT INTO finance_monitor_rules(id,instrument_id,enabled,condition,threshold,payload) VALUES(?,?,?,?,?,?)`, rule.ID, instrument.ID, rule.Enabled, rule.Condition, threshold, seal(rule.ID, rule))
	}
	for _, row := range []struct{ id, date, status, open string }{
		{"old-check", "2026-12-11", "completed", "34"},
		{"old-pending", "2026-12-10", "pending", ""},
		{"old-claimed", "2026-12-09", "claimed", ""},
	} {
		payload := map[string]any{"id": row.id, "instrument": instrument, "tradeDate": row.date, "scheduledAt": 100, "claimedAt": 101, "finishedAt": 102, "status": row.status, "open": row.open, "source": "tushare", "sourceTime": "2026-12-11T01:30:00Z", "error": "", "rules": rules, "attempt": 1}
		exec(`INSERT INTO finance_monitor_checks VALUES(?,?,?,?,?,?,?,?,?)`, row.id, instrument.ID, row.date, row.status, "old-worker", "old-claim-hash", 101, 2, seal(row.id, payload))
	}
	hits := []financeHit{{Rule: rules[1], Covered: []financeRule{rules[0]}}}
	event := map[string]any{"id": "old-event", "checkId": "old-check", "instrument": instrument, "tradeDate": "2026-12-11", "open": "34", "importance": "normal", "title": "开盘价提醒", "body": "原通知正文", "createdAt": 102, "readAt": 0, "hits": hits, "deliveries": []any{}}
	exec(`INSERT INTO finance_monitor_events VALUES(?,?,?,?,?)`, "old-event", "old-check", 102, 103, seal("old-event", event))
	for _, rule := range rules[:2] {
		coveredBy := ""
		if rule.ID == "old38" {
			coveredBy = "old35"
		}
		exec(`INSERT INTO finance_monitor_event_rules VALUES(?,?,?,?,?)`, "old-event", rule.ID, rule.Revision, coveredBy, seal("old-event/"+rule.ID, rule))
	}
	delivery := map[string]any{"id": "old-delivery", "eventId": "old-event", "channel": "bark", "status": "accepted", "attempt": 2, "updatedAt": 105, "error": "", "event": event}
	exec(`INSERT INTO finance_notification_deliveries VALUES(?,?,?,?,?,?,?,?,?,?)`, "old-delivery", "old-event", "bark", "accepted", 2, 106, 107, "old-worker", "delivery-hash", seal("old-delivery", delivery))
	exec(`INSERT INTO finance_monitor_workers VALUES(?,?,?)`, "old-worker", 108, "1.0.0")
	return f, path, rules
}

func TestFinanceOpeningMigrationPreservesHistoryAndDailyDedup(t *testing.T) {
	old, path, rules := financeOpeningFixture(t)
	var deliveryBefore, ruleBefore []byte
	if err := old.db.QueryRow(`SELECT payload FROM finance_notification_deliveries WHERE id='old-delivery'`).Scan(&deliveryBefore); err != nil {
		t.Fatal(err)
	}
	if err := old.db.QueryRow(`SELECT payload FROM finance_monitor_rules WHERE id='old38'`).Scan(&ruleBefore); err != nil {
		t.Fatal(err)
	}
	if err := old.db.Close(); err != nil {
		t.Fatal(err)
	}
	f, err := openFinanceMonitor(path, old.aead)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.db.Close() })
	var version, foreignKeys int
	if err = f.db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version != 3 {
		t.Fatal(version, err)
	}
	if err = f.db.QueryRow(`PRAGMA foreign_keys`).Scan(&foreignKeys); err != nil || foreignKeys != 1 {
		t.Fatal(foreignKeys, err)
	}
	var data []byte
	if err = f.db.QueryRow(`SELECT payload FROM finance_notification_deliveries WHERE id='old-delivery'`).Scan(&data); err != nil || !bytes.Equal(data, deliveryBefore) {
		t.Fatal("delivery payload changed", err)
	}
	if err = f.db.QueryRow(`SELECT payload FROM finance_monitor_rules WHERE id='old38'`).Scan(&data); err != nil || !bytes.Equal(data, ruleBefore) {
		t.Fatal("rule payload changed", err)
	}
	var check financeCheck
	if err = f.db.QueryRow(`SELECT payload FROM finance_monitor_checks WHERE id='old-check'`).Scan(&data); err != nil {
		t.Fatal(err)
	}
	if err = f.open("old-check", data, &check); err != nil || check.Price != "34" || check.QuoteKind != "open" || check.ExpiresAt != 0 || check.Attempt != 2 {
		t.Fatal(check, err)
	}
	for _, id := range []string{"old-pending", "old-claimed"} {
		var status, hash string
		var slot, expires int64
		if err = f.db.QueryRow(`SELECT status,claim_hash,slot_at,expires_at FROM finance_monitor_checks WHERE id=?`, id).Scan(&status, &hash, &slot, &expires); err != nil || status != "uncertain" || hash != "" || slot != 0 || expires != 0 {
			t.Fatal(id, status, hash, err)
		}
	}
	tx, err := f.db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	loaded, err := f.rules(tx)
	if err != nil || len(loaded) != len(rules) {
		t.Fatal("rules changed", loaded, err)
	}
	for _, want := range rules {
		found := false
		for _, got := range loaded {
			if reflect.DeepEqual(got, want) {
				found = true
			}
		}
		if !found {
			t.Fatal("rule changed", want, loaded)
		}
	}
	events, _, unread, err := f.events(tx, "")
	if err != nil || len(events) != 1 || unread != 0 {
		t.Fatal(events, unread, err)
	}
	event := events[0]
	if event.ReadAt != 103 || event.Price != "34" || event.QuoteKind != "open" || event.Title != "开盘价提醒" || event.SourceTime != check.SourceTime || len(event.Deliveries) != 1 || event.Deliveries[0].Status != "accepted" || event.Deliveries[0].Attempt != 2 {
		t.Fatal(event)
	}
	price, _ := financePrice("34")
	if hits, e := f.freshHits(tx, check, price, 0); e != nil || len(hits) != 0 {
		t.Fatal("upgrade repeated today's opening-price thresholds", hits, e)
	}
	check.TradeDate = "2026-12-12"
	if hits, e := f.freshHits(tx, check, price, 0); e != nil || len(hits) != 1 {
		t.Fatal("next trading day suppressed", hits, e)
	}
	tx.Rollback()
	var count int
	if err = f.db.QueryRow(`SELECT count(*) FROM finance_monitor_thresholds`).Scan(&count); err != nil || count != 2 {
		t.Fatal("covered threshold not seeded", count, err)
	}
	if err = f.db.QueryRow(`SELECT payload FROM finance_monitor_checks WHERE id='old-check'`).Scan(&data); err != nil {
		t.Fatal(err)
	}
	afterFirst := append([]byte(nil), data...)
	f.db.Close()
	f, err = openFinanceMonitor(path, old.aead)
	if err != nil {
		t.Fatal(err)
	}
	if err = f.db.QueryRow(`SELECT payload FROM finance_monitor_checks WHERE id='old-check'`).Scan(&data); err != nil || !bytes.Equal(data, afterFirst) {
		t.Fatal("migration repeated on restart", err)
	}
	if _, err = f.db.Exec(`INSERT INTO finance_monitor_events(id,check_id,created_at,payload) VALUES('orphan','missing',1,x'00')`); err == nil {
		t.Fatal("foreign key enforcement lost after migration")
	}
}

func TestFinanceOpeningMigrationRollsBackOnEncryptedPayloadFailure(t *testing.T) {
	f, _, _ := financeOpeningFixture(t)
	var before []byte
	if err := f.db.QueryRow(`SELECT payload FROM finance_monitor_checks WHERE id='old-check'`).Scan(&before); err != nil {
		t.Fatal(err)
	}
	if _, err := f.db.Exec(`UPDATE finance_monitor_events SET payload=x'00' WHERE id='old-event'`); err != nil {
		t.Fatal(err)
	}
	if err := f.migrateOpeningChecks(); err == nil {
		t.Fatal("corrupt event accepted")
	}
	var version, foreignKeys, addedTables int
	if err := f.db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version != 2 {
		t.Fatal(version, err)
	}
	if err := f.db.QueryRow(`PRAGMA foreign_keys`).Scan(&foreignKeys); err != nil || foreignKeys != 1 {
		t.Fatal(foreignKeys, err)
	}
	if err := f.db.QueryRow(`SELECT count(*) FROM sqlite_schema WHERE name IN ('finance_monitor_checks_v3','finance_monitor_thresholds')`).Scan(&addedTables); err != nil || addedTables != 0 {
		t.Fatal(addedTables, err)
	}
	var after []byte
	if err := f.db.QueryRow(`SELECT payload FROM finance_monitor_checks WHERE id='old-check'`).Scan(&after); err != nil || !bytes.Equal(before, after) {
		t.Fatal("failed migration changed original check", err)
	}
}
