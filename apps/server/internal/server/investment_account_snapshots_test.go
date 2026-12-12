package server

import (
	"context"
	"reflect"
	"testing"
)

func TestInvestmentAccountSnapshotScopeAndCheckpoints(t *testing.T) {
	f := newFixture(t, true)
	ctx := context.Background()
	instrument := "FUND:CN:017302.OF:CNY"
	initial, err := f.s.persistInvestment(ctx, "owner", investmentWrite{Tables: investmentRows{
		"market_instruments":  {{"id": instrument, "asset_type": "fund", "symbol": "017302.OF", "exchange": "OF", "name": "Fund", "quote_currency": "CNY", "price_type": "nav"}},
		"investment_accounts": {{"id": "fund", "name": "Fund", "account_type": "fund_wealth", "currency": "CNY", "sort_order": "0"}, {"id": "cash", "name": "Cash", "account_type": "deposits", "currency": "USD", "sort_order": "1"}},
		"investment_assets":   {{"id": "asset", "instrument_id": instrument, "name": "Fund", "asset_type": "fund", "quote_currency": "CNY", "settlement_unit": "CNY"}},
		"investment_events":   {{"id": "buy", "account_id": "fund", "asset_id": "asset", "event_type": "opening", "effective_date": "2026-12-08", "sequence": "0", "quantity": "100", "unit_price": "1"}, {"id": "deposit", "account_id": "cash", "event_type": "deposit", "effective_date": "2026-12-08", "sequence": "0", "amount": "100"}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = f.s.investment.Exec("UPDATE investment_books SET snapshot_dirty_from=NULL,snapshot_account_dirty_from='{}'"); err != nil {
		t.Fatal(err)
	}
	day := "2026-12-09"
	quote := investmentRow{"instrument_id": instrument, "session_date": day, "valuation_date": day, "price_type": "nav", "price": "1.1754", "is_final": "1"}
	later := investmentRow{"instrument_id": instrument, "session_date": "2026-12-10", "valuation_date": "2026-12-10", "price_type": "nav", "price": "1.18", "is_final": "1"}
	changed, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: initial.Generation, Revision: initial.Revision, Changes: investmentChanges{"market_daily_prices": {Upserts: []investmentRow{later, quote}}}})
	if err != nil || !reflect.DeepEqual(changed.AccountDirtyFrom, map[string]string{"fund": day}) {
		t.Fatal("late NAV must invalidate only dependent account", changed, err)
	}
	total := &investmentSnapshotCommit{From: day, Through: day}
	_, err = f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: changed.Generation, Revision: changed.Revision, Through: &day, SnapshotBatch: total})
	if err != errInvestmentConflict {
		t.Fatal("total cannot finish before affected account", err)
	}
	id := "fund"
	row := investmentRow{"account_id": id, "snapshot_date": day, "cash_native": "0", "holdings_native": "117.54", "gain_native": "17.54", "cash_native_raw": "0", "holdings_native_raw": "117.540012345678901234", "gain_native_raw": "17.540012345678901234", "status": "complete"}
	account, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: changed.Generation, Revision: changed.Revision, DirtyFrom: &day, SnapshotBatch: &investmentSnapshotCommit{AccountID: &id, From: day, Through: day}, Changes: investmentChanges{"investment_account_daily_snapshots": {Upserts: []investmentRow{row}}}})
	if err != nil || account.AccountDirtyFrom[id] != "2026-12-10" {
		t.Fatal("account checkpoint did not advance", account, err)
	}
	var exact string
	if err = f.s.investment.QueryRow("SELECT gain_native_raw FROM investment_account_daily_snapshots WHERE account_id=?", id).Scan(&exact); err != nil || exact != row["gain_native_raw"] {
		t.Fatal("raw account precision changed", exact, err)
	}
	tx, err := f.s.investment.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	resumed, err := readInvestmentState(ctx, tx, "owner", nil)
	tx.Rollback()
	if err != nil || !reflect.DeepEqual(resumed.AccountDirtyFrom, account.AccountDirtyFrom) {
		t.Fatal("scope was not persisted", resumed, err)
	}
	complete, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: account.Generation, Revision: account.Revision, Through: &day, SnapshotBatch: total})
	if err != nil || complete.DirtyFrom != nil || len(complete.AccountDirtyFrom) != 0 {
		t.Fatal("completed total must clear acknowledged scope", complete, err)
	}
	// A currency conversion update reaggregates totals without replaying native USD cash.
	fx, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: complete.Generation, Revision: complete.Revision, Through: &day, Changes: investmentChanges{"market_daily_fx": {Upserts: []investmentRow{{"rate_date": day, "base_currency": "USD", "quote_currency": "CNY", "rate": "7.1", "is_final": "1"}}}}})
	if err != nil || fx.DirtyFrom == nil || len(fx.AccountDirtyFrom) != 0 {
		t.Fatal("ordinary FX must not invalidate native accounts", fx, err)
	}
}

func TestInvestmentAccountSnapshotTransfersAndAnnotations(t *testing.T) {
	f := newFixture(t, true)
	ctx := context.Background()
	outgoing := investmentRow{"id": "out", "account_id": "a", "event_type": "transfer_out", "effective_date": "2026-12-09", "sequence": "0", "amount": "20", "transfer_id": "pair", "transfer_account_id": "b"}
	incoming := investmentRow{"id": "in", "account_id": "b", "event_type": "transfer_in", "effective_date": "2026-12-09", "sequence": "0", "amount": "20", "transfer_id": "pair", "transfer_account_id": "a"}
	initial, err := f.s.persistInvestment(ctx, "owner", investmentWrite{Tables: investmentRows{
		"investment_accounts": {{"id": "a", "name": "A", "account_type": "deposits", "currency": "CNY", "sort_order": "0"}, {"id": "b", "name": "B", "account_type": "deposits", "currency": "CNY", "sort_order": "1"}},
		"investment_events":   {outgoing, incoming},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = f.s.investment.Exec("UPDATE investment_books SET snapshot_dirty_from=NULL,snapshot_account_dirty_from='{}'"); err != nil {
		t.Fatal(err)
	}
	outgoing["note"] = "annotation only"
	note, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: initial.Generation, Revision: initial.Revision, Changes: investmentChanges{"investment_events": {Upserts: []investmentRow{outgoing}}}})
	if err != nil || len(note.AccountDirtyFrom) != 0 || note.DirtyFrom != nil {
		t.Fatal("notes must not invalidate account snapshots", note, err)
	}
	deleted, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: note.Generation, Revision: note.Revision, Changes: investmentChanges{"investment_events": {Deletes: []investmentRow{{"id": "out"}, {"id": "in"}}}}})
	if err != nil || !reflect.DeepEqual(deleted.AccountDirtyFrom, map[string]string{"a": "2026-12-09", "b": "2026-12-09"}) {
		t.Fatal("deleting a transfer must invalidate both original accounts", deleted, err)
	}
}

func TestInvestmentAccountSnapshotHKConnectFXScope(t *testing.T) {
	f := newFixture(t, true)
	ctx := context.Background()
	instrument := "STOCK:HK:00700.HK:HKD"
	initial, err := f.s.persistInvestment(ctx, "owner", investmentWrite{Tables: investmentRows{
		"market_instruments":  {{"id": instrument, "asset_type": "stock", "symbol": "00700.HK", "exchange": "XHKG", "name": "HK", "quote_currency": "HKD", "price_type": "close"}},
		"investment_accounts": {{"id": "connect", "name": "Connect", "account_type": "securities", "currency": "CNY", "sort_order": "0"}, {"id": "ordinary", "name": "USD", "account_type": "deposits", "currency": "USD", "sort_order": "1"}},
		"investment_assets":   {{"id": "hk", "instrument_id": instrument, "name": "HK", "asset_type": "stock", "quote_currency": "HKD", "settlement_unit": "CNY", "exchange": "HK_CONNECT"}},
		"investment_events":   {{"id": "holding", "account_id": "connect", "asset_id": "hk", "event_type": "opening", "effective_date": "2026-12-08", "sequence": "0", "quantity": "100", "unit_price": "1"}, {"id": "cash", "account_id": "ordinary", "event_type": "deposit", "effective_date": "2026-12-08", "sequence": "0", "amount": "100"}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = f.s.investment.Exec("UPDATE investment_books SET snapshot_dirty_from=NULL,snapshot_account_dirty_from='{}'"); err != nil {
		t.Fatal(err)
	}
	changed, err := f.s.persistInvestmentChanges(ctx, "owner", investmentChangeWrite{Generation: initial.Generation, Revision: initial.Revision, Changes: investmentChanges{"market_daily_fx": {Upserts: []investmentRow{{"rate_date": "2026-12-09", "base_currency": "HKD", "quote_currency": "CNY", "rate": "0.9", "is_final": "1"}}}}})
	if err != nil || !reflect.DeepEqual(changed.AccountDirtyFrom, map[string]string{"connect": "2026-12-09"}) {
		t.Fatal("HKD FX must invalidate only native HK Connect valuation", changed, err)
	}
}
