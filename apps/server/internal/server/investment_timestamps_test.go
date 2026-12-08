package server

import (
	"context"
	"database/sql"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func insertAuditTestRow(t *testing.T, db *sql.DB, table investmentTable) {
	t.Helper()
	columns := table.storageKeys()
	if table.name == "investment_books" || table.name == "market_trading_calendars" {
		columns = strings.Fields(table.keys)
	}
	values := make([]any, len(columns))
	for i := range values {
		values[i] = "test"
	}
	if table.name == "market_trading_calendars" {
		columns = strings.Fields("market year trading_days source updated_at updated_by revision")
		values = []any{"CN_A", 2026, strings.Repeat("1", 365), "test", "2026-01-01T00:00:00Z", "test", 1}
	} else if table.name == "investment_books" {
		columns = append(columns, "id")
		values = append(values, "book")
	}
	// Database-generated creation times must not trust supplied audit values.
	columns = append(columns, "db_created_at", "db_updated_at")
	values = append(values, "1900-01-01T00:00:00Z", "1900-01-01T00:00:00Z")
	query := "INSERT INTO " + table.name + "(" + strings.Join(columns, ",") + ") VALUES (?" + strings.Repeat(",?", len(columns)-1) + ")"
	if _, err := db.Exec(query, values...); err != nil {
		t.Fatal(table.name, err)
	}
}

func auditTimes(t *testing.T, db *sql.DB, table string) (sql.NullString, sql.NullString) {
	t.Helper()
	var created, updated sql.NullString
	if err := db.QueryRow("SELECT db_created_at,db_updated_at FROM "+table).Scan(&created, &updated); err != nil {
		t.Fatal(err)
	}
	return created, updated
}

func TestInvestmentAuditTimestampsEveryTableAndEverySQLUpdate(t *testing.T) {
	db, err := openInvestmentDB(filepath.Join(t.TempDir(), "main.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("PRAGMA recursive_triggers=ON"); err != nil {
		t.Fatal(err)
	}
	for _, table := range investmentAuditTables() {
		t.Run(table.name, func(t *testing.T) {
			insertAuditTestRow(t, db, table)
			created, updated := auditTimes(t, db, table.name)
			parsed, err := time.Parse(time.RFC3339Nano, created.String)
			if err != nil || !created.Valid || created != updated || time.Since(parsed) < 0 || time.Since(parsed) > time.Minute {
				t.Fatalf("invalid initial database times: %v %v (%v)", created, updated, err)
			}
			// Even an UPDATE assigning the same business value refreshes updated_at.
			// No sleep or wall-clock precision assumptions are needed.
			for i := 0; i < 2; i++ {
				if _, err := db.Exec("UPDATE " + table.name + " SET db_updated_at='2000-01-01T00:00:00Z'"); err != nil {
					t.Fatal(err)
				}
				key := strings.Fields(table.keys)[0]
				if _, err := db.Exec("UPDATE " + table.name + " SET " + key + "=" + key); err != nil {
					t.Fatal(err)
				}
				afterCreated, afterUpdated := auditTimes(t, db, table.name)
				if afterCreated != created || !afterUpdated.Valid || afterUpdated.String == "2000-01-01T00:00:00Z" {
					t.Fatal("update failed to refresh time or changed creation time", afterCreated, afterUpdated)
				}
			}
		})
	}
}

func TestInvestmentAuditTimestampsPreserveCreationAcrossFullAndIncrementalWrites(t *testing.T) {
	f := newFixture(t, true)
	ctx, owner := context.Background(), f.s.investmentSubject()
	row := investmentRow{"id": "account", "name": "original", "account_type": "securities", "currency": "CNY", "sort_order": "0"}
	state, err := f.s.persistInvestment(ctx, owner, investmentWrite{Tables: investmentRows{"investment_accounts": {row,
		{"id": "removed", "name": "removed", "account_type": "securities", "currency": "CNY", "sort_order": "1"}}}})
	if err != nil {
		t.Fatal(err)
	}
	const created = "2000-01-01T00:00:00Z"
	if _, err := f.s.investment.Exec("UPDATE investment_accounts SET db_created_at=?,db_updated_at=?", created, created); err != nil {
		t.Fatal(err)
	}
	row["name"] = "full replacement"
	state, err = f.s.persistInvestment(ctx, owner, investmentWrite{Generation: state.Generation, Tables: investmentRows{"investment_accounts": {row}}})
	if err != nil {
		t.Fatal(err)
	}
	c, u := auditTimes(t, f.s.investment, "investment_accounts")
	if c.String != created || u.String == created {
		t.Fatal("replacement recreated the retained row", c, u)
	}
	var count int
	if err := f.s.investment.QueryRow("SELECT count(*) FROM investment_accounts").Scan(&count); err != nil || count != 1 {
		t.Fatal("replacement did not remove omitted records", count, err)
	}
	row["name"] = "incremental update"
	_, err = f.s.persistInvestmentChanges(ctx, owner, investmentChangeWrite{Generation: state.Generation, Revision: state.Revision,
		Changes: investmentChanges{"investment_accounts": {Upserts: []investmentRow{row}}}})
	if err != nil {
		t.Fatal(err)
	}
	c, _ = auditTimes(t, f.s.investment, "investment_accounts")
	if c.String != created {
		t.Fatal("incremental update changed creation time", c)
	}
	if row["db_created_at"] != "" || row["db_updated_at"] != "" {
		t.Fatal("audit fields leaked into client write state", row)
	}
	row["db_updated_at"] = "1900-01-01T00:00:00Z"
	for _, table := range investmentTables {
		if table.name == "investment_accounts" && table.prepareRow(row) == nil {
			t.Fatal("client was allowed to set database audit time")
		}
	}
}

func TestInvestmentAuditTimestampUnchangedUpsertDoesNotPretendToWrite(t *testing.T) {
	f := newFixture(t, true)
	state := setupMarketBook(t, f)
	row := investmentRow{"instrument_id": "CRYPTO:CRYPTO:BTC:USD", "session_date": "2026-12-03", "price_type": "close", "price": "100", "is_final": "1"}
	write := investmentChangeWrite{Generation: state.Generation, Revision: state.Revision,
		Changes: investmentChanges{"market_daily_prices": {Upserts: []investmentRow{row}}}}
	if _, err := f.s.persistInvestmentChanges(context.Background(), f.s.investmentSubject(), write); err != nil {
		t.Fatal(err)
	}
	const old = "2000-01-01T00:00:00Z"
	if _, err := f.s.investment.Exec("UPDATE market_daily_prices SET db_updated_at=?", old); err != nil {
		t.Fatal(err)
	}
	if _, err := f.s.persistInvestmentChanges(context.Background(), f.s.investmentSubject(), write); err != nil {
		t.Fatal(err)
	}
	_, updated := auditTimes(t, f.s.investment, "market_daily_prices")
	if updated.String != old {
		t.Fatal("unchanged input advanced audit timestamp without a database update", updated)
	}
}

func TestInvestmentAuditTimestampTransactionRollbackAndBusinessTimes(t *testing.T) {
	f := newFixture(t, true)
	db := f.s.investment
	if _, err := db.Exec(`INSERT INTO investment_events(book_id,id,created_at,updated_at) VALUES('book','event','2025-01-01','2025-01-02')`); err != nil {
		t.Fatal(err)
	}
	c, u := auditTimes(t, db, "investment_events")
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(`UPDATE investment_events SET created_at='changed',db_updated_at='1900-01-01'`); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	if err := tx.Rollback(); err != nil {
		t.Fatal(err)
	}
	ac, au := auditTimes(t, db, "investment_events")
	var businessCreated, businessUpdated string
	if err := db.QueryRow("SELECT created_at,updated_at FROM investment_events").Scan(&businessCreated, &businessUpdated); err != nil ||
		ac != c || au != u || businessCreated != "2025-01-01" || businessUpdated != "2025-01-02" {
		t.Fatal("rollback or business timestamps changed", ac, au, businessCreated, businessUpdated, err)
	}
}

func makeInvestmentSchema10(t *testing.T, path string) {
	t.Helper()
	db, err := openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for _, table := range investmentAuditTables() {
		insertAuditTestRow(t, db, table)
		for _, suffix := range []string{"_audit_insert", "_audit_update"} {
			if _, err := db.Exec("DROP TRIGGER " + table.name + suffix); err != nil {
				t.Fatal(err)
			}
		}
		for _, column := range strings.Fields(investmentAuditColumns) {
			if _, err := db.Exec("ALTER TABLE " + table.name + " DROP COLUMN " + column); err != nil {
				t.Fatal(err)
			}
		}
	}
	if _, err := db.Exec("PRAGMA user_version=10"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE market_daily_prices SET price='123.4567',revision=7,is_final=1;
		UPDATE investment_events SET amount='12.34',created_at='2024-01-02',updated_at='2024-01-03';
		UPDATE investment_daily_snapshots SET status='complete',computed_revision=105`); err != nil {
		t.Fatal(err)
	}
}

func TestInvestmentAuditTimestampUpgradePreservesOldRowsAndDoesNotInventTimes(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	makeInvestmentSchema10(t, path)
	db, err := openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for _, table := range investmentAuditTables() {
		c, u := auditTimes(t, db, table.name)
		if c.Valid || u.Valid {
			t.Fatal("upgrade fabricated historical times", table.name, c, u)
		}
	}
	var price, businessCreated, businessUpdated, status string
	var rowRevision, computedRevision int
	if err := db.QueryRow("SELECT price,revision FROM market_daily_prices").Scan(&price, &rowRevision); err != nil || price != "123.4567" || rowRevision != 7 {
		t.Fatal("upgrade changed an existing quote", price, rowRevision, err)
	}
	if err := db.QueryRow("SELECT created_at,updated_at FROM investment_events").Scan(&businessCreated, &businessUpdated); err != nil || businessCreated != "2024-01-02" || businessUpdated != "2024-01-03" {
		t.Fatal("upgrade changed existing event times", businessCreated, businessUpdated, err)
	}
	if err := db.QueryRow("SELECT status,computed_revision FROM investment_daily_snapshots").Scan(&status, &computedRevision); err != nil || status != "complete" || computedRevision != 105 {
		t.Fatal("upgrade changed an existing snapshot", status, computedRevision, err)
	}
	if _, err := db.Exec("UPDATE market_daily_prices SET price='100'"); err != nil {
		t.Fatal(err)
	}
	c, u := auditTimes(t, db, "market_daily_prices")
	if c.Valid || !u.Valid {
		t.Fatal("old creation time must stay unknown, update must be recorded", c, u)
	}
	var generation, revision int
	var dirty, through sql.NullString
	if err := db.QueryRow("SELECT generation,revision,snapshot_dirty_from,snapshot_through FROM investment_books").Scan(&generation, &revision, &dirty, &through); err != nil ||
		generation != 0 || revision != 0 || dirty.Valid || through.Valid {
		t.Fatal("upgrade invalidated ledger or snapshots", generation, revision, dirty, through, err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	ac, au := auditTimes(t, db, "market_daily_prices")
	if ac != c || au != u {
		t.Fatal("reopening changed audit times", ac, au)
	}
}

func TestInvestmentAuditTimestampUpgradeRollsBackOnFailure(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	makeInvestmentSchema10(t, path)
	db, err := sql.Open("sqlite", filepath.Join(filepath.Dir(path), "investment.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("DROP TABLE market_trading_calendars"); err != nil {
		t.Fatal(err)
	}
	if opened, err := openInvestmentDB(path); err == nil {
		opened.Close()
		t.Fatal("incomplete schema was upgraded")
	}
	var version, auditColumns int
	if err := db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 10 {
		t.Fatal(version, err)
	}
	for _, table := range investmentTables {
		if err := db.QueryRow(fmt.Sprintf("SELECT count(*) FROM pragma_table_info('%s') WHERE name LIKE 'db_%%_at'", table.name)).Scan(&auditColumns); err != nil || auditColumns != 0 {
			t.Fatal("failed migration left partial columns", table.name, auditColumns, err)
		}
	}
}
