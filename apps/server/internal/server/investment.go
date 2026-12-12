package server

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"hako/server/internal/dbschema"
)

type investmentRow map[string]string
type investmentRows map[string][]investmentRow

type investmentTable struct {
	name, keys, fields string
	output             bool
}

var investmentTables = []investmentTable{
	{"market_instruments", "id", "asset_type symbol exchange name quote_currency price_type", false},
	{"market_derivative_specs", "instrument_id", "contract_multiplier expiry_date", false},
	{"investment_accounts", "id", "name account_type currency sort_order archived_at", false},
	{"investment_assets", "id", "instrument_id name asset_type settlement_unit annual_rate maturity_date position_side symbol quote_currency exchange", false},
	{"investment_events", "id", "account_id asset_id event_type effective_date sequence amount quantity unit_price fee settled_amount transfer_id transfer_account_id note version created_at updated_at deleted_at", false},
	{"investment_derivative_event_details", "event_id", "trade_action position_side margin_delta", false},
	{"investment_plans", "id", "account_id asset_id amount frequency schedule_day next_date enabled last_result sort_order", false},
	{"investment_plan_runs", "plan_id scheduled_date", "status event_id executed_at result_detail", false},
	{"investment_watchlist", "asset_id", "instrument_id sort_order", false},
	{"market_daily_prices", "instrument_id session_date price_type", "source closed_at_utc valuation_date price is_final revision", false},
	{"market_daily_fx", "rate_date base_currency quote_currency", "rate source available_at_utc is_final revision", false},
	{"investment_manual_prices", "asset_id valuation_date", "value source is_final", false},
	{"investment_daily_snapshots", "snapshot_date", "total_cny total_usd cumulative_gain_cny daily_gain_cny status missing_inputs computed_revision", true},
	{"investment_account_daily_snapshots", "account_id snapshot_date", "cash_native holdings_native gain_native cash_native_raw holdings_native_raw gain_native_raw status", true},
	{"investment_balance_accounts", "id", "name category currency sort_order", false},
	{"investment_balance_records", "id", "balance_account_id recorded_at amount", false},
}

var (
	errInvestmentConflict  = errors.New("investment_conflict")
	errInvestmentInvalid   = errors.New("invalid_investment_data")
	investmentDay          = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
	investmentDecimal      = regexp.MustCompile(`^-?\d+(\.\d+)?$`)
	investmentNumberFields = " amount quantity unit_price fee settled_amount annual_rate margin_delta price rate value contract_multiplier total_cny total_usd cumulative_gain_cny daily_gain_cny cash_native holdings_native gain_native cash_native_raw holdings_native_raw gain_native_raw "
)

const investmentIntegerFields = " sequence sort_order enabled schedule_day is_final version revision computed_revision "

var investmentRequired = map[string]string{
	"market_instruments":                 "asset_type symbol exchange name quote_currency price_type",
	"market_derivative_specs":            "contract_multiplier",
	"investment_accounts":                "name account_type currency sort_order",
	"investment_assets":                  "name asset_type quote_currency settlement_unit",
	"investment_events":                  "account_id effective_date sequence event_type",
	"investment_plans":                   "account_id amount frequency schedule_day next_date enabled",
	"investment_watchlist":               "sort_order",
	"market_daily_prices":                "price",
	"market_daily_fx":                    "rate",
	"investment_manual_prices":           "value",
	"investment_daily_snapshots":         "status computed_revision",
	"investment_account_daily_snapshots": "status",
	"investment_balance_accounts":        "name category currency",
	"investment_balance_records":         "balance_account_id recorded_at amount",
}

type investmentState struct {
	Calendars        []tradingCalendar `json:"calendars"`
	Generation       int64             `json:"generation"`
	Revision         int64             `json:"revision"`
	DirtyFrom        *string           `json:"dirtyFrom"`
	Through          *string           `json:"through"`
	Tables           investmentRows    `json:"tables"`
	AccountDirtyFrom map[string]string `json:"accountDirtyFrom"`
}

type investmentWrite struct {
	Generation int64          `json:"generation"`
	DirtyFrom  *string        `json:"dirtyFrom"`
	Through    *string        `json:"through"`
	Tables     investmentRows `json:"tables"`
}

func (t investmentTable) columns() []string {
	return strings.Fields(t.keys + " " + t.fields)
}

func (t investmentTable) shared() bool {
	return t.name == "market_daily_fx" || t.name == "market_instruments" || t.name == "market_derivative_specs" || t.name == "market_daily_prices"
}

func (t investmentTable) storageColumns() []string {
	if t.shared() {
		return t.columns()
	}
	return append([]string{"book_id"}, t.columns()...)
}

func (t investmentTable) storageKeys() []string {
	keys := strings.Fields(t.keys)
	if t.shared() {
		return keys
	}
	return append([]string{"book_id"}, keys...)
}

func (t investmentTable) scope(book string) (string, []any) {
	if t.shared() {
		return "1=1", nil
	}
	return "book_id=?", []any{book}
}

func openInvestmentDB(mainPath string) (*sql.DB, error) {
	path := mainPath
	if path != ":memory:" {
		path = filepath.Join(filepath.Dir(mainPath), "investment.sqlite")
		if filepath.Clean(path) == filepath.Clean(mainPath) {
			path = mainPath + ".ledger"
		}
		file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			return nil, err
		}
		if err := file.Close(); err != nil {
			return nil, err
		}
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	_, err = db.Exec("PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000")
	if err == nil {
		err = migrateInvestmentAccountSnapshots(db)
	}
	if err == nil {
		err = dbschema.InitializeVersion(db, investmentSchemaVersion, func(tx *sql.Tx) error {
			if _, err := tx.Exec(`CREATE TABLE investment_books (
				owner_id TEXT PRIMARY KEY, id TEXT NOT NULL UNIQUE, name TEXT NOT NULL DEFAULT '我的投资',
				timezone TEXT NOT NULL DEFAULT 'Asia/Shanghai', generation INTEGER NOT NULL DEFAULT 0,
				revision INTEGER NOT NULL DEFAULT 0, snapshot_dirty_from TEXT, snapshot_through TEXT,
				snapshot_account_dirty_from TEXT NOT NULL DEFAULT '{}',
				` + investmentAuditColumnDefinitions + `)`); err != nil {
				return err
			}
			for _, table := range investmentTables {
				keys := strings.Fields(table.keys)
				definitions := []string{}
				if !table.shared() {
					definitions = append(definitions, "book_id TEXT NOT NULL")
				}
				for i, column := range table.columns() {
					definition := column + " TEXT"
					if table.name == "investment_accounts" && column == "account_type" {
						definition += " CHECK(account_type IN (" + investmentAccountTypesSQL + "))"
					}
					if strings.Contains(investmentIntegerFields, " "+column+" ") {
						definition = column + " INTEGER"
					}
					if i < len(keys) {
						definition += " NOT NULL"
					}
					definitions = append(definitions, definition)
				}
				definitions = append(definitions, investmentAuditColumnDefinitions, "PRIMARY KEY("+strings.Join(table.storageKeys(), ",")+")")
				if _, err := tx.Exec("CREATE TABLE " + table.name + " (" + strings.Join(definitions, ",") + ") WITHOUT ROWID"); err != nil {
					return err
				}
			}
			_, err := tx.Exec(`CREATE INDEX investment_events_account_day
				ON investment_events(book_id,account_id,effective_date,sequence);
				CREATE INDEX investment_balance_records_account_day
				ON investment_balance_records(book_id,balance_account_id,recorded_at);`)
			if err != nil {
				return err
			}
			if _, err = tx.Exec(marketCalendarsSQL); err != nil {
				return err
			}
			return createInvestmentAuditTriggers(tx)
		})
	}
	if err != nil {
		_ = db.Close()
		return nil, err
	}
	return db, nil
}

func (s *Server) investmentRoutes() {
	s.mux.HandleFunc("GET /api/v1/investment/version", s.investmentVersion)
	s.mux.HandleFunc("GET /api/v1/investment/book", s.readInvestment)
	s.mux.HandleFunc("PUT /api/v1/investment/book", s.writeInvestment)
	s.mux.HandleFunc("POST /api/v1/investment/book/changes", s.changeInvestment)
	s.mux.HandleFunc("GET /api/v1/market/update-targets", s.marketUpdateTargets)
	s.mux.HandleFunc("POST /api/v1/market/quote-batches", s.writeMarketQuotes)
	s.mux.HandleFunc("GET /api/v1/market/calendars", s.readMarketCalendars)
	s.mux.HandleFunc("PUT /api/v1/market/calendars", s.writeMarketCalendar)
	s.mux.HandleFunc("GET /api/v1/investment/export", s.exportInvestment)
}

func (s *Server) investmentOwner(w http.ResponseWriter, r *http.Request) (string, bool) {
	if _, ok := s.authorized(w, r); !ok {
		return "", false
	}
	return s.investmentSubject(), true
}

func (s *Server) investmentSubject() string {
	var owner string
	s.store.inspect(func(state state) { owner = state.Subject })
	return owner
}

func (s *Server) readInvestment(w http.ResponseWriter, r *http.Request) {
	owner, ok := s.investmentOwner(w, r)
	if !ok {
		return
	}
	s.readInvestmentBook(w, r, owner, nil)
}

func (s *Server) readInvestmentBook(w http.ResponseWriter, r *http.Request, owner string, tables []string) {
	tx, err := s.investment.BeginTx(r.Context(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		reject(w, 503, "storage_unavailable")
		return
	}
	defer tx.Rollback()
	state, err := readInvestmentState(r.Context(), tx, owner, tables)
	if err != nil {
		reject(w, 503, "storage_unavailable")
		return
	}
	respond(w, 200, state)
}

func readInvestmentState(ctx context.Context, tx *sql.Tx, owner string, tables []string) (investmentState, error) {
	state := investmentState{Tables: investmentRows{}, AccountDirtyFrom: map[string]string{}}
	calendars, calendarErr := readTradingCalendars(ctx, tx)
	if calendarErr != nil {
		return state, calendarErr
	}
	state.Calendars = calendars
	var bookID string
	err := tx.QueryRowContext(ctx, "SELECT id,generation,revision,snapshot_dirty_from,snapshot_through FROM investment_books WHERE owner_id=?", owner).
		Scan(&bookID, &state.Generation, &state.Revision, &state.DirtyFrom, &state.Through)
	if errors.Is(err, sql.ErrNoRows) {
		for _, table := range investmentTables {
			if !table.shared() || (tables != nil && !slices.Contains(tables, table.name)) {
				continue
			}
			rows, readErr := table.read(ctx, tx, "")
			if readErr != nil {
				return state, readErr
			}
			if len(rows) > 0 {
				state.Tables[table.name] = rows
			}
		}
		return state, nil
	}
	if err != nil {
		return state, err
	}
	state.AccountDirtyFrom, err = readInvestmentAccountDirty(ctx, tx, bookID)
	if err != nil {
		return state, err
	}
	for _, table := range investmentTables {
		if tables != nil && !slices.Contains(tables, table.name) {
			continue
		}
		rows, err := table.read(ctx, tx, bookID)
		if err != nil {
			return state, err
		}
		state.Tables[table.name] = rows
	}
	return state, nil
}

func (t investmentTable) read(ctx context.Context, tx *sql.Tx, owner string) ([]investmentRow, error) {
	columns := t.columns()
	where, params := t.scope(owner)
	rows, err := tx.QueryContext(ctx, "SELECT "+strings.Join(columns, ",")+" FROM "+t.name+
		" WHERE "+where+" ORDER BY "+strings.Join(strings.Fields(t.keys), ","), params...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []investmentRow{}
	values := make([]sql.NullString, len(columns))
	args := make([]any, len(columns))
	for i := range values {
		args[i] = &values[i]
	}
	for rows.Next() {
		if err := rows.Scan(args...); err != nil {
			return nil, err
		}
		row := investmentRow{}
		for i, value := range values {
			if value.Valid {
				row[columns[i]] = value.String
			}
		}
		result = append(result, row)
	}
	return result, rows.Err()
}

func (s *Server) writeInvestment(w http.ResponseWriter, r *http.Request) {
	owner, ok := s.investmentOwner(w, r)
	if !ok {
		return
	}
	var write investmentWrite
	if !decode(w, r, &write) {
		return
	}
	state, err := s.persistInvestment(r.Context(), owner, write)
	switch {
	case errors.Is(err, errInvestmentConflict):
		reject(w, 409, "investment_conflict")
	case errors.Is(err, errInvestmentInvalid):
		reject(w, 400, "invalid_investment_data")
	case err != nil:
		reject(w, 503, "storage_unavailable")
	default:
		respond(w, 200, state)
	}
}

func (s *Server) persistInvestment(ctx context.Context, owner string, write investmentWrite) (investmentState, error) {
	state := investmentState{Tables: write.Tables}
	if write.Generation < 0 || len(write.Tables) > len(investmentTables) ||
		(write.DirtyFrom != nil && !validInvestmentDate(*write.DirtyFrom)) ||
		(write.Through != nil && !validInvestmentDate(*write.Through)) {
		return state, errInvestmentInvalid
	}
	tx, err := s.investment.BeginTx(ctx, nil)
	if err != nil {
		return state, err
	}
	defer tx.Rollback()
	var bookID string
	err = tx.QueryRowContext(ctx, "SELECT id,generation,revision FROM investment_books WHERE owner_id=?", owner).
		Scan(&bookID, &state.Generation, &state.Revision)
	if errors.Is(err, sql.ErrNoRows) && write.Generation == 0 {
		var id [16]byte
		if _, err := rand.Read(id[:]); err != nil {
			return state, err
		}
		id[6], id[8] = id[6]&0x0f|0x40, id[8]&0x3f|0x80
		bookID = fmt.Sprintf("%X-%X-%X-%X-%X", id[:4], id[4:6], id[6:8], id[8:10], id[10:])
		if _, err := tx.ExecContext(ctx, "INSERT INTO investment_books(owner_id,id) VALUES(?,?)", owner, bookID); err != nil {
			return state, err
		}
	} else if errors.Is(err, sql.ErrNoRows) {
		return state, errInvestmentConflict
	} else if err != nil {
		return state, err
	}
	if state.Generation != write.Generation {
		return state, errInvestmentConflict
	}
	matched := 0
	inputsChanged := false
	outputsChanged := false
	var marketImpact investmentMarketImpact
	var accountImpact investmentAccountImpact
	for _, table := range investmentTables {
		rows, supplied := write.Tables[table.name]
		if !supplied {
			continue
		}
		matched++
		inputsChanged = inputsChanged || !table.output
		outputsChanged = outputsChanged || table.output
		if table.name == "investment_daily_snapshots" {
			for _, row := range rows {
				if row["computed_revision"] != strconv.FormatInt(state.Revision, 10) {
					return state, errInvestmentConflict
				}
			}
		}
		previous := map[string]investmentRow{}
		if !table.output {
			old, readErr := table.read(ctx, tx, bookID)
			if readErr != nil {
				return state, readErr
			}
			for _, row := range old {
				previous[investmentRowKey(row, strings.Fields(table.keys))] = row
			}
		}
		if err := table.replace(ctx, tx, bookID, rows); err != nil {
			return state, err
		}
		if table.shared() {
			state.Tables[table.name], err = table.read(ctx, tx, bookID)
			if err != nil {
				return state, err
			}
			for _, row := range state.Tables[table.name] {
				marketImpact.record(table.name, previous[investmentRowKey(row, strings.Fields(table.keys))], row)
			}
		}
		if !table.output {
			current, readErr := table.read(ctx, tx, bookID)
			if readErr != nil {
				return state, readErr
			}
			for _, row := range current {
				key := investmentRowKey(row, strings.Fields(table.keys))
				if err = accountImpact.record(ctx, tx, bookID, table.name, previous[key], row); err != nil {
					return state, err
				}
				delete(previous, key)
			}
			for _, row := range previous {
				if err = accountImpact.record(ctx, tx, bookID, table.name, row, nil); err != nil {
					return state, err
				}
			}
		}
	}
	if matched != len(write.Tables) || (inputsChanged && outputsChanged) {
		return state, errInvestmentInvalid
	}
	if err := validateInvestmentLinks(ctx, tx, bookID); err != nil {
		return state, err
	}
	if inputsChanged {
		state.Revision++
	}
	state.Generation++
	state.DirtyFrom, state.Through = write.DirtyFrom, write.Through
	if sharedFXFrom := marketImpact.from; sharedFXFrom != "" {
		if state.DirtyFrom == nil || sharedFXFrom < *state.DirtyFrom {
			state.DirtyFrom = &sharedFXFrom
		}
		if err := invalidateSharedFX(ctx, tx, bookID, sharedFXFrom); err != nil {
			return state, err
		}
	}
	if err = accountImpact.persist(ctx, tx, bookID, marketImpact.from != ""); err != nil {
		return state, err
	}
	for _, day := range accountImpact.dates[bookID] {
		if state.DirtyFrom == nil || day < *state.DirtyFrom {
			first := day
			state.DirtyFrom = &first
		}
	}
	state.AccountDirtyFrom, err = readInvestmentAccountDirty(ctx, tx, bookID)
	if err != nil {
		return state, err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE investment_books SET generation=?,revision=?,snapshot_dirty_from=?,snapshot_through=? WHERE owner_id=?",
		state.Generation, state.Revision, state.DirtyFrom, state.Through, owner); err != nil {
		return state, err
	}
	if err := tx.Commit(); err != nil {
		return state, err
	}
	marketImpact.log("book_replace", state.Revision)
	return state, nil
}

func (t investmentTable) replace(ctx context.Context, tx *sql.Tx, owner string, rows []investmentRow) error {
	if rows == nil || len(rows) > 500_000 {
		return errInvestmentInvalid
	}
	keys := strings.Fields(t.keys)
	seen := make(map[string]bool, len(rows))
	var previous []investmentRow
	if !t.shared() {
		var err error
		previous, err = t.read(ctx, tx, owner)
		if err != nil {
			return err
		}
	}
	// Update retained rows in place so full uploads preserve their creation time.
	// Omitted shared observations remain available to other ledgers.
	for _, row := range rows {
		if err := t.prepareRow(row); err != nil {
			return err
		}
		key := investmentRowKey(row, keys)
		if seen[key] {
			return errInvestmentInvalid
		}
		seen[key] = true
		if err := t.upsert(ctx, tx, owner, row); err != nil {
			return err
		}
	}
	for _, row := range previous {
		if seen[investmentRowKey(row, keys)] {
			continue
		}
		where, args := []string{"book_id=?"}, []any{owner}
		for _, column := range keys {
			where = append(where, column+"=?")
			args = append(args, row[column])
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM "+t.name+" WHERE "+strings.Join(where, " AND "), args...); err != nil {
			return err
		}
	}
	return nil
}

func validInvestmentDate(value string) bool {
	if !investmentDay.MatchString(value) {
		return false
	}
	_, err := time.Parse(time.DateOnly, value)
	return err == nil
}

func investmentRowKey(row investmentRow, keys []string) string {
	var key strings.Builder
	for _, column := range keys {
		key.WriteString(row[column])
		key.WriteByte(0)
	}
	return key.String()
}

func investmentQuoteChanged(before, after investmentRow, columns []string) bool {
	for _, column := range columns {
		if column != "revision" && before[column] != after[column] {
			return true
		}
	}
	return false
}

func validateInvestmentLinks(ctx context.Context, tx *sql.Tx, owner string) error {
	for _, link := range []struct{ from, column, to, target string }{
		{"investment_events", "account_id", "investment_accounts", "id"},
		{"investment_events", "asset_id", "investment_assets", "id"},
		{"investment_events", "transfer_account_id", "investment_accounts", "id"},
		{"investment_derivative_event_details", "event_id", "investment_events", "id"},
		{"investment_assets", "instrument_id", "market_instruments", "id"},
		{"market_derivative_specs", "instrument_id", "market_instruments", "id"},
		{"market_daily_prices", "instrument_id", "market_instruments", "id"},
		{"investment_manual_prices", "asset_id", "investment_assets", "id"},
		{"investment_watchlist", "asset_id", "investment_assets", "id"},
		{"investment_plans", "account_id", "investment_accounts", "id"},
		{"investment_plans", "asset_id", "investment_assets", "id"},
		{"investment_plan_runs", "plan_id", "investment_plans", "id"},
		{"investment_account_daily_snapshots", "account_id", "investment_accounts", "id"},
		{"investment_balance_records", "balance_account_id", "investment_balance_accounts", "id"},
	} {
		var missing bool
		sharedFrom, sharedTo := false, false
		for _, table := range investmentTables {
			if table.name == link.from {
				sharedFrom = table.shared()
			}
			if table.name == link.to {
				sharedTo = table.shared()
			}
		}
		where, args := "1=1", []any{}
		if !sharedFrom && !sharedTo {
			where = "a.book_id=?"
			args = append(args, owner)
		}
		targetScope := ""
		if !sharedTo {
			targetScope = "b.book_id=a.book_id AND "
		}
		query := "SELECT EXISTS(SELECT 1 FROM " + link.from + " a WHERE " + where + " AND a." + link.column +
			" IS NOT NULL AND NOT EXISTS(SELECT 1 FROM " + link.to + " b WHERE " + targetScope + "b." + link.target + "=a." + link.column + "))"
		if err := tx.QueryRowContext(ctx, query, args...).Scan(&missing); err != nil {
			return err
		}
		if missing {
			return errInvestmentInvalid
		}
	}
	var invalid bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS(
		SELECT 1 FROM investment_events e JOIN investment_assets a ON a.book_id=e.book_id AND a.id=e.asset_id
		JOIN investment_accounts c ON c.book_id=e.book_id AND c.id=e.account_id
		WHERE e.book_id=? AND e.event_type='cost_adjustment'
		AND (a.asset_type NOT IN ('stock','etf','fund') OR a.settlement_unit<>c.currency))`, owner).Scan(&invalid); err != nil {
		return err
	}
	if invalid {
		return errInvestmentInvalid
	}
	return nil
}

func (t investmentTable) prepareRow(row investmentRow) error {
	keys := strings.Fields(t.keys)
	allowed := make(map[string]bool)
	for _, column := range t.columns() {
		allowed[column] = true
	}
	for _, column := range keys {
		value, exists := row[column]
		if !exists || (value == "" && column != "source") || strings.ContainsRune(value, 0) {
			return errInvestmentInvalid
		}
	}
	for _, field := range strings.Fields(investmentRequired[t.name]) {
		if _, exists := row[field]; !exists {
			return errInvestmentInvalid
		}
	}
	for column, value := range row {
		if !allowed[column] || len(value) > 16384 ||
			(strings.Contains(investmentNumberFields, " "+column+" ") && !investmentDecimal.MatchString(value)) {
			return errInvestmentInvalid
		}
		if strings.Contains(investmentIntegerFields, " "+column+" ") {
			number, err := strconv.ParseInt(value, 10, 64)
			if err != nil || number < 0 || ((column == "enabled" || column == "is_final") && number > 1) {
				return errInvestmentInvalid
			}
		}
		if (strings.HasSuffix(column, "_date") || column == "effective_date") && !validInvestmentDate(value) {
			return errInvestmentInvalid
		}
	}
	if row["event_type"] == "cost_adjustment" && !validCostAdjustment(row) {
		return errInvestmentInvalid
	}
	normalizeInvestmentNumbers(row)
	if kind, exists := row["asset_type"]; exists && !slices.Contains([]string{
		"stock", "etf", "fund", "future", "crypto", "generic", "insurance", "wealth", "deposit", "certificate",
	}, kind) {
		return errInvestmentInvalid
	}
	if t.name == "investment_accounts" && !slices.Contains([]string{
		"securities", "fund_wealth", "futures", "deposits", "crypto", "insurance",
	}, row["account_type"]) {
		return errInvestmentInvalid
	}
	if kind, exists := row["event_type"]; exists && !slices.Contains([]string{
		"deposit", "withdrawal", "adjustment", "opening", "buy", "sell", "transfer_out", "transfer_in", "income",
		"dividend", "bonus_shares", "staking_reward", "spot_adjustment", "derivative_margin", "derivative_settlement", "derivative_trade", "insurance_withdrawal", "cost_adjustment",
	}, kind) {
		return errInvestmentInvalid
	}
	if t.name == "investment_plans" && !validInvestmentPlan(row) {
		return errInvestmentInvalid
	}
	if t.name == "market_instruments" {
		if strings.TrimSpace(row["symbol"]) == "" {
			return errInvestmentInvalid
		}
		canonical := canonicalInvestmentInstrument(row)
		if row["id"] != canonical["id"] {
			return errInvestmentInvalid
		}
		priceType := "close"
		if row["asset_type"] == "fund" {
			priceType = "nav"
		}
		if row["price_type"] != priceType {
			return errInvestmentInvalid
		}
		for _, key := range []string{"asset_type", "symbol", "exchange", "quote_currency"} {
			row[key] = canonical[key]
		}
	}
	return nil
}
