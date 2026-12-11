package server

import (
	"context"
	"database/sql"
	"path/filepath"
	"strings"
	"testing"
)

func TestInvestmentNotesMigrationPreservesLedgerAndIsIdempotent(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	db, err := openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if db != nil {
			db.Close()
		}
	}()
	if _, err = db.Exec(`INSERT INTO investment_books(owner_id,id,generation,revision,snapshot_through)
		VALUES('owner','book',7,3,'2026-12-10');
		INSERT INTO investment_events(book_id,id,account_id,event_type,effective_date,amount,quantity,db_created_at,db_updated_at)
		VALUES('book','event','account','deposit','2026-12-10','123456789012.34','0',NULL,NULL);
		DROP TRIGGER investment_events_audit_insert;
		DROP TRIGGER investment_events_audit_update;
		ALTER TABLE investment_events DROP COLUMN note;
		PRAGMA user_version=11;`); err != nil {
		t.Fatal(err)
	}
	for _, table := range investmentTables {
		if table.name == "investment_events" {
			table.fields = strings.ReplaceAll(table.fields, " note", "")
			if _, err = db.Exec(investmentAuditTriggers(table)); err != nil {
				t.Fatal(err)
			}
		}
	}
	var amount, created, updated string
	if err = db.QueryRow("SELECT amount,db_created_at,db_updated_at FROM investment_events WHERE id='event'").Scan(&amount, &created, &updated); err != nil {
		t.Fatal(err)
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	db = nil
	for i := 0; i < 2; i++ {
		db, err = openInvestmentDB(path)
		if err != nil {
			t.Fatal(err)
		}
		var version, generation, revision int
		var actualAmount, actualCreated, actualUpdated, through string
		var note sql.NullString
		if err = db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 12 {
			t.Fatalf("schema %d: %v", version, err)
		}
		if err = db.QueryRow("SELECT amount,note,db_created_at,db_updated_at FROM investment_events WHERE id='event'").Scan(&actualAmount, &note, &actualCreated, &actualUpdated); err != nil {
			t.Fatal(err)
		}
		if actualAmount != amount || note.Valid || actualCreated != created || actualUpdated != updated {
			t.Fatal("migration changed an original transaction or audit timestamp")
		}
		if err = db.QueryRow("SELECT generation,revision,snapshot_through FROM investment_books WHERE id='book'").Scan(&generation, &revision, &through); err != nil || generation != 7 || revision != 3 || through != "2026-12-10" {
			t.Fatal("migration changed book metadata", err)
		}
		if err = db.Close(); err != nil {
			t.Fatal(err)
		}
		db = nil
	}
	db, err = openInvestmentDB(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec("UPDATE investment_events SET db_updated_at='old' WHERE id='event'; UPDATE investment_events SET note='定投备注' WHERE id='event'"); err != nil {
		t.Fatal(err)
	}
	var actual string
	if err = db.QueryRow("SELECT db_updated_at FROM investment_events WHERE id='event'").Scan(&actual); err != nil || actual == "old" {
		t.Fatal("note-only update did not update its audit time", err)
	}
}

func TestInvestmentNotesMigrationRollsBackOnFailure(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	db, err := sql.Open("sqlite", filepath.Join(filepath.Dir(path), "investment.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	// An invalid v11 database must not be marked as successfully migrated.
	if _, err = db.Exec("CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES('keep'); CREATE TABLE investment_events(id TEXT); PRAGMA user_version=11"); err != nil {
		t.Fatal(err)
	}
	opened, err := openInvestmentDB(path)
	if opened != nil {
		opened.Close()
		t.Fatal("invalid database opened")
	}
	if err == nil {
		t.Fatal("missing transaction table must fail migration")
	}
	var version int
	if err = db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 11 {
		t.Fatal("failed migration changed version", err)
	}
	var value string
	if err = db.QueryRow("SELECT value FROM sentinel").Scan(&value); err != nil || value != "keep" {
		t.Fatal("failed migration changed data", err)
	}
	var columns int
	if err = db.QueryRow("SELECT COUNT(*) FROM pragma_table_info('investment_events') WHERE name='note'").Scan(&columns); err != nil || columns != 0 {
		t.Fatal("failed migration left a partially added column", err)
	}
}

func TestInvestmentNotesRoundTripUpdateOmissionAndClear(t *testing.T) {
	f := newFixture(t, true)
	ctx := context.Background()
	input := investmentWrite{Tables: investmentRows{
		"investment_accounts": {{"id": "account", "name": "账户", "account_type": "securities", "currency": "CNY", "sort_order": "0"}},
		"investment_events":   {{"id": "event", "account_id": "account", "event_type": "deposit", "effective_date": "2026-12-11", "sequence": "0", "amount": "100", "note": "定投 <script>仅作为文字</script>\n第二行"}},
	}}
	state, err := f.s.persistInvestment(ctx, "owner", input)
	if err != nil {
		t.Fatal(err)
	}
	note := state.Tables["investment_events"][0]["note"]
	if note != input.Tables["investment_events"][0]["note"] {
		t.Fatal("note was altered")
	}
	row := investmentRow{"id": "event", "account_id": "account", "event_type": "deposit", "effective_date": "2026-12-11", "sequence": "0", "amount": "101"}
	changed, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: state.Generation, Changes: investmentChanges{"investment_events": {Upserts: []investmentRow{row}}}})
	if err != nil {
		t.Fatal(err)
	}
	if changed.Changes["investment_events"].Upserts[0]["note"] != note {
		t.Fatal("omitting note erased its stored annotation")
	}
	row["note"] = ""
	_, err = f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: changed.Generation, Changes: investmentChanges{"investment_events": {Upserts: []investmentRow{row}}}})
	if err != nil {
		t.Fatal(err)
	}
	var stored string
	if err = f.s.investment.QueryRow("SELECT note FROM investment_events WHERE id='event'").Scan(&stored); err != nil || stored != "" {
		t.Fatal("explicit clearing did not persist", err)
	}
	row["note"] = strings.Repeat("字", 6000)
	if err = investmentTables[4].prepareRow(row); err == nil {
		t.Fatal("oversized UTF-8 note accepted")
	}
}
