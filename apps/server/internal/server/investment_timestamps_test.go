package server

import (
	"context"
	"database/sql"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func insertAuditTestRow(t *testing.T, db *sql.DB, table investmentTable) {
	t.Helper()
	columns := table.auditKeys()
	values := make([]any, len(columns))
	for i := range values {
		values[i] = "test"
	}
	switch table.name {
	case "investment_expense_budgets":
		columns = append(columns, "cents", "auto_repeat")
		values = append(values, 1000, 0)
	case "investment_expense_state":
		columns = append(columns, "revision")
		values = append(values, 0)
	case "investment_expense_labels":
		columns = append(columns, "kind", "name", "icon", "color")
		values = append(values, "tag", "周末", "tag", "#A2845E")
	case "investment_expenses":
		columns = append(columns, "day", "clock", "cents", "category", "note")
		values = append(values, "2025-01-01", "08:30:00", 100, "meal", "早餐")
	case "market_trading_calendars":
		columns = strings.Fields("market year trading_days source updated_at updated_by revision")
		values = []any{"CN_A", 2026, strings.Repeat("1", 365), "test", "2026-01-01T00:00:00Z", "test", 1}
	case "investment_books":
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

func TestInvestmentAuditTimestampsReopenPreservesTimes(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	db, err := openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	type times struct{ created, updated sql.NullString }
	before := map[string]times{}
	for _, table := range investmentAuditTables() {
		insertAuditTestRow(t, db, table)
		c, u := auditTimes(t, db, table.name)
		before[table.name] = times{c, u}
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for _, table := range investmentAuditTables() {
		c, u := auditTimes(t, db, table.name)
		if before[table.name] != (times{c, u}) {
			t.Fatal("reopening changed database times", table.name, c, u)
		}
	}
	// Previously migrated rows may legitimately have unknown creation times.
	if _, err := db.Exec("UPDATE market_daily_prices SET db_created_at=NULL,db_updated_at=NULL"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("UPDATE market_daily_prices SET price='100'"); err != nil {
		t.Fatal(err)
	}
	c, u := auditTimes(t, db, "market_daily_prices")
	if c.Valid || !u.Valid {
		t.Fatal("update must record its own time and preserve unknown creation time", c, u)
	}
}
