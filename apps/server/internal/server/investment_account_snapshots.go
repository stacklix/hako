package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"reflect"
	"strings"
	"time"
)

// Account invalidations survive process restarts and partial monthly commits.
// Native account values retain full precision so reused rows aggregate exactly.
func migrateInvestmentAccountSnapshots(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version != 12 {
		return nil
	}
	if _, err = tx.Exec(`ALTER TABLE investment_books ADD COLUMN snapshot_account_dirty_from TEXT NOT NULL DEFAULT '{}';
        ALTER TABLE investment_account_daily_snapshots ADD COLUMN cash_native_raw TEXT;
        ALTER TABLE investment_account_daily_snapshots ADD COLUMN holdings_native_raw TEXT;
        ALTER TABLE investment_account_daily_snapshots ADD COLUMN gain_native_raw TEXT;
        UPDATE investment_books SET snapshot_account_dirty_from=COALESCE((SELECT json_group_object(id,investment_books.snapshot_dirty_from)
            FROM investment_accounts WHERE book_id=investment_books.id),'{}') WHERE snapshot_dirty_from IS NOT NULL;`); err != nil {
		return err
	}
	for _, table := range investmentAuditTables() {
		if table.name != "investment_books" && table.name != "investment_account_daily_snapshots" {
			continue
		}
		if _, err = tx.Exec("DROP TRIGGER " + table.name + "_audit_insert; DROP TRIGGER " + table.name + "_audit_update"); err != nil {
			return err
		}
		if _, err = tx.Exec(investmentAuditTriggers(table)); err != nil {
			return err
		}
	}
	if _, err = tx.Exec("PRAGMA user_version=13"); err != nil {
		return err
	}
	return tx.Commit()
}

func readInvestmentAccountDirty(ctx context.Context, tx *sql.Tx, book string) (map[string]string, error) {
	result := map[string]string{}
	var encoded string
	if err := tx.QueryRowContext(ctx, "SELECT snapshot_account_dirty_from FROM investment_books WHERE id=?", book).Scan(&encoded); err != nil {
		return nil, err
	}
	if err := json.Unmarshal([]byte(encoded), &result); err != nil {
		return nil, err
	}
	if result == nil {
		result = map[string]string{}
	}
	return result, nil
}

type investmentAccountImpact struct {
	dates              map[string]map[string]string
	marketDependencies map[string][]investmentSnapshotDependency
}

type investmentSnapshotDependency struct{ book, account, first string }

// A batch can contain years of observations for the same instrument. Resolve
// its account references once, after the batch's event changes have been applied.
func (impact *investmentAccountImpact) market(ctx context.Context, tx *sql.Tx, key, query, floor string, args ...any) error {
	if impact.marketDependencies == nil {
		impact.marketDependencies = map[string][]investmentSnapshotDependency{}
	}
	dependencies, known := impact.marketDependencies[key]
	if !known {
		rows, err := tx.QueryContext(ctx, query, args...)
		if err != nil {
			return err
		}
		for rows.Next() {
			var value investmentSnapshotDependency
			if err = rows.Scan(&value.book, &value.account, &value.first); err != nil {
				rows.Close()
				return err
			}
			dependencies = append(dependencies, value)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
		impact.marketDependencies[key] = dependencies
	}
	for _, value := range dependencies {
		day := value.first
		if floor > day {
			day = floor
		}
		impact.add(value.book, value.account, day)
	}
	return nil
}

func (impact *investmentAccountImpact) add(book, account, day string) {
	if book == "" || account == "" || !validInvestmentDate(day) {
		return
	}
	if impact.dates == nil {
		impact.dates = map[string]map[string]string{}
	}
	if impact.dates[book] == nil {
		impact.dates[book] = map[string]string{}
	}
	if old := impact.dates[book][account]; old == "" || day < old {
		impact.dates[book][account] = day
	}
}

func (impact *investmentAccountImpact) collect(ctx context.Context, tx *sql.Tx, query, floor string, args ...any) error {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var book, account, day string
		if err = rows.Scan(&book, &account, &day); err != nil {
			return err
		}
		if floor > day {
			day = floor
		}
		impact.add(book, account, day)
	}
	return rows.Err()
}

func snapshotFinancialRow(table string, row investmentRow) investmentRow {
	if row == nil {
		return nil
	}
	fields := map[string]string{
		"investment_events":                   "account_id asset_id event_type effective_date sequence amount quantity unit_price fee settled_amount transfer_id transfer_account_id deleted_at",
		"investment_accounts":                 "account_type currency",
		"investment_assets":                   "instrument_id asset_type settlement_unit annual_rate maturity_date position_side symbol quote_currency exchange",
		"investment_derivative_event_details": "trade_action position_side margin_delta",
		"investment_manual_prices":            "value is_final",
		"market_instruments":                  "asset_type symbol exchange quote_currency price_type",
		"market_derivative_specs":             "contract_multiplier expiry_date",
	}[table]
	if fields == "" {
		return nil
	}
	result := investmentRow{}
	for _, key := range strings.Fields(fields) {
		result[key] = row[key]
	}
	return result
}

func (impact *investmentAccountImpact) record(ctx context.Context, tx *sql.Tx, book, table string, before, after investmentRow) error {
	if table == "market_daily_prices" || table == "market_daily_fx" {
		var market investmentMarketImpact
		market.record(table, before, after)
		if market.from == "" {
			return nil
		}
		row := after
		if row == nil {
			row = before
		}
		if table == "market_daily_prices" {
			return impact.market(ctx, tx, "price:"+row["instrument_id"], `SELECT e.book_id,e.account_id,MIN(e.effective_date) FROM investment_events e
                JOIN investment_assets a ON a.book_id=e.book_id AND a.id=e.asset_id
                WHERE a.instrument_id=? GROUP BY e.book_id,e.account_id`, market.from, row["instrument_id"])
		}
		// FX normally changes only portfolio conversion. HK Connect holdings
		// additionally use HKD/CNY inside their CNY-denominated account value.
		if row["base_currency"] == "HKD" {
			return impact.market(ctx, tx, "fx:HKD", `SELECT e.book_id,e.account_id,MIN(e.effective_date) FROM investment_events e
                JOIN investment_assets a ON a.book_id=e.book_id AND a.id=e.asset_id
                WHERE a.exchange='HK_CONNECT' GROUP BY e.book_id,e.account_id`, market.from)
		}
		return nil
	}
	if reflect.DeepEqual(snapshotFinancialRow(table, before), snapshotFinancialRow(table, after)) {
		return nil
	}
	for _, row := range []investmentRow{before, after} {
		if row == nil {
			continue
		}
		var err error
		switch table {
		case "investment_events":
			impact.add(book, row["account_id"], row["effective_date"])
		case "investment_accounts":
			err = impact.collect(ctx, tx, `SELECT book_id,account_id,MIN(effective_date) FROM investment_events WHERE book_id=? AND account_id=? GROUP BY book_id,account_id`, "", book, row["id"])
		case "investment_assets", "investment_manual_prices":
			id, floor := row["id"], ""
			if table == "investment_manual_prices" {
				id, floor = row["asset_id"], row["valuation_date"]
			}
			err = impact.collect(ctx, tx, `SELECT book_id,account_id,MIN(effective_date) FROM investment_events WHERE book_id=? AND asset_id=? GROUP BY book_id,account_id`, floor, book, id)
		case "investment_derivative_event_details":
			err = impact.collect(ctx, tx, `SELECT book_id,account_id,effective_date FROM investment_events WHERE book_id=? AND id=?`, "", book, row["event_id"])
		case "market_instruments", "market_derivative_specs":
			id := row["id"]
			if table == "market_derivative_specs" {
				id = row["instrument_id"]
			}
			err = impact.collect(ctx, tx, `SELECT e.book_id,e.account_id,MIN(e.effective_date) FROM investment_events e
                JOIN investment_assets a ON a.book_id=e.book_id AND a.id=e.asset_id WHERE a.instrument_id=? GROUP BY e.book_id,e.account_id`, "", id)
		}
		if err != nil {
			return err
		}
	}
	return nil
}

func (impact *investmentAccountImpact) persist(ctx context.Context, tx *sql.Tx, caller string, marketInvalidated bool) error {
	for book, accounts := range impact.dates {
		pending, err := readInvestmentAccountDirty(ctx, tx, book)
		if err != nil {
			return err
		}
		first := ""
		for id, day := range accounts {
			if pending[id] == "" || day < pending[id] {
				pending[id] = day
			}
			if first == "" || day < first {
				first = day
			}
		}
		rows, err := tx.QueryContext(ctx, "SELECT id FROM investment_accounts WHERE book_id=?", book)
		if err != nil {
			return err
		}
		existing := map[string]bool{}
		for rows.Next() {
			var id string
			if err = rows.Scan(&id); err != nil {
				rows.Close()
				return err
			}
			existing[id] = true
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
		for id := range pending {
			if !existing[id] {
				delete(pending, id)
			}
		}
		encoded, err := json.Marshal(pending)
		if err != nil {
			return err
		}
		increment := 0
		if book != caller && !marketInvalidated {
			increment = 1
		}
		if _, err = tx.ExecContext(ctx, `UPDATE investment_books SET snapshot_account_dirty_from=?,
            snapshot_dirty_from=CASE WHEN snapshot_dirty_from IS NULL OR snapshot_dirty_from>? THEN ? ELSE snapshot_dirty_from END,
            revision=revision+? WHERE id=?`, string(encoded), first, first, increment, book); err != nil {
			return err
		}
	}
	return nil
}

type investmentSnapshotCommit struct {
	AccountID *string `json:"accountID"`
	From      string  `json:"from"`
	Through   string  `json:"through"`
}

func acknowledgeInvestmentAccountSnapshots(ctx context.Context, tx *sql.Tx, book string, input investmentChangeWrite) error {
	batch := input.SnapshotBatch
	if batch == nil {
		return nil
	}
	if !validInvestmentDate(batch.From) || !validInvestmentDate(batch.Through) || batch.From > batch.Through {
		return errInvestmentInvalid
	}
	table := "investment_daily_snapshots"
	if batch.AccountID != nil {
		table = "investment_account_daily_snapshots"
	}
	for name, change := range input.Changes {
		if name != table {
			return errInvestmentInvalid
		}
		for _, rows := range [][]investmentRow{change.Upserts, change.Deletes} {
			for _, row := range rows {
				if row["snapshot_date"] < batch.From || row["snapshot_date"] > batch.Through ||
					batch.AccountID != nil && row["account_id"] != *batch.AccountID {
					return errInvestmentInvalid
				}
			}
		}
	}
	pending, err := readInvestmentAccountDirty(ctx, tx, book)
	if err != nil {
		return err
	}
	if batch.AccountID != nil {
		if day := pending[*batch.AccountID]; day != "" && batch.From <= day && day <= batch.Through {
			last, _ := time.Parse(time.DateOnly, batch.Through)
			pending[*batch.AccountID] = last.AddDate(0, 0, 1).Format(time.DateOnly)
		}
	} else {
		for id, day := range pending {
			if day <= batch.Through {
				return errInvestmentConflict
			}
			if input.DirtyFrom == nil {
				delete(pending, id)
			}
		}
	}
	encoded, err := json.Marshal(pending)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, "UPDATE investment_books SET snapshot_account_dirty_from=? WHERE id=?", string(encoded), book)
	return err
}
