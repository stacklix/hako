package server

import (
	"context"
	"testing"
)

func TestSnapshotInvalidationUsesOnlyChangedMarketRows(t *testing.T) {
	for _, full := range []bool{false, true} {
		name := "changes"
		if full {
			name = "replacement"
		}
		t.Run(name, func(t *testing.T) {
			f := newFixture(t, true)
			ctx := context.Background()
			owner := f.s.investmentSubject()
			price := func(day, value, final, source string) investmentRow {
				return investmentRow{"instrument_id": "CRYPTO:CRYPTO:BTC:USD", "session_date": day, "valuation_date": day,
					"price_type": "close", "price": value, "is_final": final, "source": source}
			}
			initial, err := f.s.persistInvestment(ctx, owner, investmentWrite{Tables: investmentRows{
				"market_instruments":  {{"id": "CRYPTO:CRYPTO:BTC:USD", "asset_type": "crypto", "symbol": "BTC", "exchange": "BINANCE", "name": "BTC", "quote_currency": "USD", "price_type": "close"}},
				"market_daily_prices": {price("2026-12-02", "100", "1", "collector"), price("2026-12-04", "101", "1", "collector")},
			}})
			if err != nil {
				t.Fatal(err)
			}
			if _, err = f.s.persistInvestment(ctx, "other", investmentWrite{Tables: investmentRows{}}); err != nil {
				t.Fatal(err)
			}
			read := func(who string) investmentState {
				t.Helper()
				tx, e := f.s.investment.BeginTx(ctx, nil)
				if e != nil {
					t.Fatal(e)
				}
				defer tx.Rollback()
				s, e := readInvestmentState(ctx, tx, who, nil)
				if e != nil {
					t.Fatal(e)
				}
				return s
			}
			clear := func(who string) {
				t.Helper()
				s := read(who)
				through := "2026-12-04"
				_, e := f.s.persistInvestmentChanges(ctx, who, investmentChangeWrite{Generation: s.Generation, Revision: s.Revision,
					Through: &through, Changes: investmentChanges{}})
				if e != nil {
					t.Fatal(e)
				}
			}
			write := func(rows []investmentRow) {
				t.Helper()
				s := read(owner)
				if full {
					_, err = f.s.persistInvestment(ctx, owner, investmentWrite{Generation: s.Generation, Through: s.Through,
						Tables: investmentRows{"market_daily_prices": rows}})
				} else {
					_, err = f.s.persistInvestmentChanges(ctx, owner, investmentChangeWrite{Generation: s.Generation, Revision: s.Revision,
						Through: s.Through, Changes: investmentChanges{"market_daily_prices": {Upserts: rows}}})
				}
				if err != nil {
					t.Fatal(err)
				}
			}
			clear(owner)
			clear("other")
			write([]investmentRow{price("2026-12-02", "100", "1", "collector"), price("2026-12-04", "102", "1", "collector")})
			for _, who := range []string{owner, "other"} {
				if s := read(who); s.DirtyFrom == nil || *s.DirtyFrom != "2026-12-04" {
					t.Fatal("unchanged December 2 row invalidated earlier snapshots", who, s.DirtyFrom, initial.Revision)
				}
			}
			clear(owner)
			clear("other")
			otherRevision := read("other").Revision
			metadata := price("2026-12-02", "100.0000", "1", "another-provider")
			metadata["closed_at_utc"] = "2026-12-02T23:59:59Z"
			write([]investmentRow{metadata})
			if read(owner).DirtyFrom != nil || read("other").DirtyFrom != nil || read("other").Revision != otherRevision {
				t.Fatal("source, timestamp and numeric formatting must not invalidate confirmed valuations")
			}
			write([]investmentRow{price("2026-12-05", "103", "0", "live")})
			if read(owner).DirtyFrom != nil || read("other").DirtyFrom != nil {
				t.Fatal("intraday price invalidated history")
			}
			write([]investmentRow{price("2026-12-05", "103", "1", "close")})
			if s := read(owner); s.DirtyFrom == nil || *s.DirtyFrom != "2026-12-05" {
				t.Fatal("formal promotion must invalidate its valuation date")
			}
			clear(owner)
			clear("other")
			write([]investmentRow{price("2026-12-02", "99", "0", "live")})
			if read(owner).DirtyFrom != nil || read("other").DirtyFrom != nil {
				t.Fatal("ignored provisional replacement invalidated a formal close")
			}
			_, err = f.s.persistInvestmentChanges(ctx, owner, investmentChangeWrite{Changes: investmentChanges{
				"market_daily_prices": {Deletes: []investmentRow{{"instrument_id": "CRYPTO:CRYPTO:BTC:USD", "session_date": "2026-12-02", "price_type": "close"}}},
			}})
			if err != nil {
				t.Fatal(err)
			}
			if s := read(owner); s.DirtyFrom == nil || *s.DirtyFrom != "2026-12-02" {
				t.Fatal("deleting a formal close must preserve the gap")
			}
		})
	}
}

func TestSnapshotInvalidationIgnoresOldFinalFXInMixedBatch(t *testing.T) {
	f := newFixture(t, true)
	ctx := context.Background()
	owner := f.s.investmentSubject()
	rate := func(day, value string) investmentRow {
		return investmentRow{"rate_date": day, "base_currency": "USD", "quote_currency": "CNY", "rate": value, "is_final": "1", "source": "official"}
	}
	initial, err := f.s.persistInvestment(ctx, owner, investmentWrite{Tables: investmentRows{"market_daily_fx": {rate("2026-12-02", "7")}}})
	if err != nil {
		t.Fatal(err)
	}
	clean, err := f.s.persistInvestmentChanges(ctx, owner, investmentChangeWrite{Generation: initial.Generation, Revision: initial.Revision, Changes: investmentChanges{}})
	if err != nil {
		t.Fatal(err)
	}
	result, err := f.s.persistInvestmentChanges(ctx, owner, investmentChangeWrite{Generation: clean.Generation, Revision: clean.Revision, Changes: investmentChanges{
		"market_daily_fx": {Upserts: []investmentRow{rate("2026-12-02", "9"), rate("2026-12-04", "7.1")}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	if result.DirtyFrom == nil || *result.DirtyFrom != "2026-12-04" {
		t.Fatal("ignored older final FX moved the dirty boundary backwards", result.DirtyFrom)
	}
}
