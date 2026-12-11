package server

import (
	"context"
	"strings"
	"testing"
)

func TestInvestmentNotesUpdateRefreshesAuditTime(t *testing.T) {
	db, err := openInvestmentDB(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`INSERT INTO investment_events(book_id,id,event_type,effective_date,amount)
		VALUES('book','event','deposit','2026-12-11','100');
		UPDATE investment_events SET db_updated_at='old' WHERE id='event';
		UPDATE investment_events SET note='定投备注' WHERE id='event'`); err != nil {
		t.Fatal(err)
	}
	var actual string
	if err = db.QueryRow("SELECT db_updated_at FROM investment_events WHERE id='event'").Scan(&actual); err != nil || actual == "old" {
		t.Fatal("note-only update did not update its audit time", err)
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
