package server

import (
	"context"
	"database/sql"
	"log"
	"math/big"
	"strings"
)

// Investment is a separate SQLite database with its own schema version.
const investmentSchemaVersion = 14

// Removing the retired watchlist and advancing the version commit together.
// Other schemas remain subject to the normal version check.
func removeInvestmentWatchlist(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err := tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version != 13 {
		return nil
	}
	if _, err := tx.Exec("DROP TABLE investment_watchlist; PRAGMA user_version=14"); err != nil {
		return err
	}
	return tx.Commit()
}

const investmentAccountTypesSQL = "'securities','fund_wealth','futures','deposits','crypto','insurance'"

func finalInvestmentFX(row investmentRow) bool {
	if row["is_final"] != "1" {
		return false
	}
	rate, ok := new(big.Rat).SetString(row["rate"])
	return ok && rate.Sign() > 0
}

func equalInvestmentNumber(left, right string) bool {
	a, aOK := new(big.Rat).SetString(left)
	b, bOK := new(big.Rat).SetString(right)
	return aOK && bOK && a.Cmp(b) == 0
}

func earliestMarketDate(rows []investmentRow) string {
	first := ""
	for _, row := range rows {
		day := row["rate_date"]
		if day == "" {
			day = row["valuation_date"]
		}
		if day == "" {
			day = row["session_date"]
		}
		if day != "" && (first == "" || day < first) {
			first = day
		}
	}
	return first
}

// Track valuation changes per confirmed row, never the oldest date in a batch.
// Source/timestamp refreshes do not alter an already confirmed closing value.
type investmentMarketImpact struct {
	from    string
	reasons []string
}

func (impact *investmentMarketImpact) record(table string, before, after investmentRow) {
	if table != "market_daily_prices" && table != "market_daily_fx" {
		return
	}
	field := "price"
	if table == "market_daily_fx" {
		field = "rate"
	} else if (before == nil || before["is_final"] == "0") && (after == nil || after["is_final"] == "0") {
		// Intraday ticks are only used by today's estimate.
		return
	}
	if before != nil && after != nil && equalInvestmentNumber(before[field], after[field]) &&
		before["is_final"] == after["is_final"] && before["valuation_date"] == after["valuation_date"] {
		return
	}
	day := earliestMarketDate([]investmentRow{before, after})
	if day == "" {
		return
	}
	if impact.from == "" || day < impact.from {
		impact.from = day
	}
	if len(impact.reasons) < 12 {
		row := after
		if row == nil {
			row = before
		}
		target := row["instrument_id"]
		if table == "market_daily_fx" {
			target = row["base_currency"] + "/" + row["quote_currency"]
		}
		impact.reasons = append(impact.reasons, target+"@"+day+" final:"+before["is_final"]+"->"+after["is_final"])
	}
}

func (impact investmentMarketImpact) log(channel string, revision int64) {
	if impact.from != "" {
		log.Printf("investment_snapshot_invalidated channel=%s revision=%d from=%s inputs=%q", channel, revision, impact.from, strings.Join(impact.reasons, ";"))
	}
}

// Shared FX can change every ledger's valuation, including ledgers that did
// not make the request. Leave the caller's metadata to its normal transaction.
func invalidateSharedFX(ctx context.Context, tx *sql.Tx, caller, from string) error {
	_, err := tx.ExecContext(ctx, `UPDATE investment_books SET revision=revision+1,
		snapshot_dirty_from=CASE WHEN snapshot_dirty_from IS NULL OR snapshot_dirty_from>? THEN ? ELSE snapshot_dirty_from END
		WHERE id<>?`, from, from, caller)
	return err
}
