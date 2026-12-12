package server

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"reflect"
	"strconv"
	"strings"
	"time"
)

type investmentChange struct {
	Upserts []investmentRow `json:"upserts"`
	Deletes []investmentRow `json:"deletes"`
}
type investmentChanges map[string]investmentChange
type investmentChangeWrite struct {
	Generation    int64                     `json:"generation"`
	Revision      int64                     `json:"revision"`
	DirtyFrom     *string                   `json:"dirtyFrom"`
	Through       *string                   `json:"through"`
	Changes       investmentChanges         `json:"changes"`
	SnapshotBatch *investmentSnapshotCommit `json:"snapshotBatch"`
}
type investmentChangeResult struct {
	Generation       int64             `json:"generation"`
	Revision         int64             `json:"revision"`
	DirtyFrom        *string           `json:"dirtyFrom"`
	Through          *string           `json:"through"`
	Changes          investmentChanges `json:"changes"`
	ReloadRequired   bool              `json:"reloadRequired"`
	AccountDirtyFrom map[string]string `json:"accountDirtyFrom"`
}

func (s *Server) changeInvestment(w http.ResponseWriter, r *http.Request) {
	owner, ok := s.investmentOwner(w, r)
	if !ok {
		return
	}
	var input investmentChangeWrite
	if !decode(w, r, &input) {
		return
	}
	result, err := s.persistInvestmentChanges(r.Context(), owner, input)
	switch {
	case errors.Is(err, errInvestmentConflict):
		reject(w, 409, "investment_conflict")
	case errors.Is(err, errInvestmentInvalid):
		reject(w, 400, "invalid_investment_data")
	case err != nil:
		reject(w, 503, "storage_unavailable")
	default:
		respond(w, 200, result)
	}
}

func (s *Server) persistInvestmentChanges(ctx context.Context, owner string, input investmentChangeWrite) (investmentChangeResult, error) {
	result := investmentChangeResult{Changes: investmentChanges{}}
	if input.Generation < 0 || input.Revision < 0 || len(input.Changes) > len(investmentTables) ||
		(input.DirtyFrom != nil && !validInvestmentDate(*input.DirtyFrom)) || (input.Through != nil && !validInvestmentDate(*input.Through)) {
		return result, errInvestmentInvalid
	}
	tx, err := s.investment.BeginTx(ctx, nil)
	if err != nil {
		return result, err
	}
	defer tx.Rollback()
	var bookID string
	err = tx.QueryRowContext(ctx, "SELECT id,generation,revision,snapshot_dirty_from,snapshot_through FROM investment_books WHERE owner_id=?", owner).
		Scan(&bookID, &result.Generation, &result.Revision, &result.DirtyFrom, &result.Through)
	if errors.Is(err, sql.ErrNoRows) && input.Generation == 0 {
		var id [16]byte
		if _, err = rand.Read(id[:]); err != nil {
			return result, err
		}
		id[6] = id[6]&0x0f | 0x40
		id[8] = id[8]&0x3f | 0x80
		bookID = fmt.Sprintf("%X-%X-%X-%X-%X", id[:4], id[4:6], id[6:8], id[8:10], id[10:])
		_, err = tx.ExecContext(ctx, "INSERT INTO investment_books(owner_id,id) VALUES(?,?)", owner, bookID)
	} else if errors.Is(err, sql.ErrNoRows) {
		return result, errInvestmentConflict
	}
	if err != nil {
		return result, err
	}
	marketOnly := len(input.Changes) > 0
	for name := range input.Changes {
		marketOnly = marketOnly && (name == "market_daily_prices" || name == "market_daily_fx")
	}
	if !marketOnly && result.Generation != input.Generation {
		return result, errInvestmentConflict
	}
	// An unchanged snapshot batch can advance its checkpoint without row writes.
	// Its metadata still depends on the exact input revision: a late NAV must not
	// lose an earlier dirty date merely because this request has an empty delta.
	metadataChanged := !reflect.DeepEqual(result.DirtyFrom, input.DirtyFrom) || !reflect.DeepEqual(result.Through, input.Through)
	if (len(input.Changes) == 0 && metadataChanged || input.SnapshotBatch != nil) && result.Revision != input.Revision {
		return result, errInvestmentConflict
	}
	// Quotes change independently of ledger generation. This hints a cache reload;
	// it never rejects a quote write based on the revision supplied by the client.
	result.ReloadRequired = result.Revision != input.Revision || result.Generation != input.Generation

	var before int64
	if err = tx.QueryRowContext(ctx, "SELECT total_changes()").Scan(&before); err != nil {
		return result, err
	}
	inputs, outputs, matched := false, false, 0
	var marketImpact investmentMarketImpact
	var accountImpact investmentAccountImpact
	for _, table := range investmentTables {
		change, ok := input.Changes[table.name]
		if !ok {
			continue
		}
		matched++
		if len(change.Upserts)+len(change.Deletes) > 500_000 || (len(change.Upserts) == 0 && len(change.Deletes) == 0) {
			return result, errInvestmentInvalid
		}
		inputs = inputs || !table.output
		outputs = outputs || table.output
		seen := map[string]bool{}
		keys := strings.Fields(table.keys)
		confirmed := investmentChange{Upserts: []investmentRow{}, Deletes: []investmentRow{}}
		for _, row := range change.Deletes {
			if len(row) != len(keys) {
				return result, errInvestmentInvalid
			}
			for _, key := range keys {
				value, ok := row[key]
				if !ok || (value == "" && key != "source") || strings.ContainsRune(value, 0) {
					return result, errInvestmentInvalid
				}
			}
			key := investmentRowKey(row, keys)
			if seen[key] {
				return result, errInvestmentInvalid
			}
			seen[key] = true
			var previous investmentRow
			if !table.output {
				previous, err = table.row(ctx, tx, bookID, row)
				if err != nil {
					return result, err
				}
			}
			scope, args := table.scope(bookID)
			where := []string{scope}
			for _, column := range keys {
				where = append(where, column+"=?")
				args = append(args, row[column])
			}
			if _, err = tx.ExecContext(ctx, "DELETE FROM "+table.name+" WHERE "+strings.Join(where, " AND "), args...); err != nil {
				return result, err
			}
			marketImpact.record(table.name, previous, nil)
			if err = accountImpact.record(ctx, tx, bookID, table.name, previous, nil); err != nil {
				return result, err
			}
			confirmed.Deletes = append(confirmed.Deletes, row)
		}
		for _, row := range change.Upserts {
			if err = table.prepareRow(row); err != nil {
				return result, err
			}
			key := investmentRowKey(row, keys)
			if seen[key] {
				return result, errInvestmentInvalid
			}
			seen[key] = true
			if table.name == "investment_daily_snapshots" && row["computed_revision"] != strconv.FormatInt(result.Revision, 10) {
				return result, errInvestmentConflict
			}
			var previous investmentRow
			if !table.output {
				previous, err = table.row(ctx, tx, bookID, row)
				if err != nil {
					return result, err
				}
			}
			if err = table.upsert(ctx, tx, bookID, row); err != nil {
				return result, err
			}
			marketImpact.record(table.name, previous, row)
			if err = accountImpact.record(ctx, tx, bookID, table.name, previous, row); err != nil {
				return result, err
			}
			confirmed.Upserts = append(confirmed.Upserts, row)
		}
		result.Changes[table.name] = confirmed
	}
	if matched != len(input.Changes) || (inputs && outputs) {
		return result, errInvestmentInvalid
	}
	if outputs && result.ReloadRequired {
		return result, errInvestmentConflict
	}
	if err = validateInvestmentLinks(ctx, tx, bookID); err != nil {
		return result, err
	}
	var after int64
	if err = tx.QueryRowContext(ctx, "SELECT total_changes()").Scan(&after); err != nil {
		return result, err
	}
	changed := after != before
	if sharedFXFrom := marketImpact.from; sharedFXFrom != "" {
		if input.DirtyFrom == nil || sharedFXFrom < *input.DirtyFrom {
			input.DirtyFrom = &sharedFXFrom
		}
		if err = invalidateSharedFX(ctx, tx, bookID, sharedFXFrom); err != nil {
			return result, err
		}
	}
	if err = accountImpact.persist(ctx, tx, bookID, marketImpact.from != ""); err != nil {
		return result, err
	}
	for _, day := range accountImpact.dates[bookID] {
		if input.DirtyFrom == nil || day < *input.DirtyFrom {
			first := day
			input.DirtyFrom = &first
		}
	}
	if err = acknowledgeInvestmentAccountSnapshots(ctx, tx, bookID, input); err != nil {
		return result, err
	}
	result.AccountDirtyFrom, err = readInvestmentAccountDirty(ctx, tx, bookID)
	if err != nil {
		return result, err
	}
	if changed || input.SnapshotBatch != nil || !reflect.DeepEqual(result.DirtyFrom, input.DirtyFrom) || !reflect.DeepEqual(result.Through, input.Through) {
		if changed && inputs {
			result.Revision++
		}
		if !marketOnly {
			result.Generation++
		}
		if marketOnly {
			if input.DirtyFrom != nil && (result.DirtyFrom == nil || *input.DirtyFrom < *result.DirtyFrom) {
				result.DirtyFrom = input.DirtyFrom
			}
		} else {
			if !inputs || result.DirtyFrom == nil || (input.DirtyFrom != nil && *input.DirtyFrom < *result.DirtyFrom) {
				result.DirtyFrom = input.DirtyFrom
			}
			result.Through = input.Through
		}
		if _, err = tx.ExecContext(ctx, "UPDATE investment_books SET generation=?,revision=?,snapshot_dirty_from=?,snapshot_through=? WHERE owner_id=?", result.Generation, result.Revision, result.DirtyFrom, result.Through, owner); err != nil {
			return result, err
		}
	}
	if err := tx.Commit(); err != nil {
		return result, err
	}
	marketImpact.log("book_changes", result.Revision)
	return result, nil
}

func (t investmentTable) row(ctx context.Context, tx *sql.Tx, book string, key investmentRow) (investmentRow, error) {
	columns := t.columns()
	scope, args := t.scope(book)
	where := []string{scope}
	for _, column := range strings.Fields(t.keys) {
		where = append(where, column+"=?")
		args = append(args, key[column])
	}
	values := make([]sql.NullString, len(columns))
	dest := make([]any, len(columns))
	for i := range values {
		dest[i] = &values[i]
	}
	err := tx.QueryRowContext(ctx, "SELECT "+strings.Join(columns, ",")+" FROM "+t.name+" WHERE "+strings.Join(where, " AND "), args...).Scan(dest...)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	row := investmentRow{}
	for i, value := range values {
		if value.Valid {
			row[columns[i]] = value.String
		}
	}
	return row, nil
}

// All rows are full records, but only the changed records are sent and written.
func (t investmentTable) upsert(ctx context.Context, tx *sql.Tx, book string, row investmentRow) error {
	previous, err := t.row(ctx, tx, book, row)
	if err != nil {
		return err
	}
	// Note is an optional annotation: omission keeps it, an explicit empty string clears it.
	if t.name == "investment_events" {
		if _, supplied := row["note"]; !supplied {
			if note, stored := previous["note"]; stored {
				row["note"] = note
			}
		}
	}
	if t.name == "market_daily_fx" && finalInvestmentFX(previous) {
		// Confirm the stored record, rather than echoing an ignored replacement.
		for key := range row {
			delete(row, key)
		}
		for key, value := range previous {
			row[key] = value
		}
		return nil
	}
	if t.name == "market_daily_prices" && previous != nil {
		oldTime, oldErr := time.Parse(time.RFC3339Nano, previous["closed_at_utc"])
		newTime, newErr := time.Parse(time.RFC3339Nano, row["closed_at_utc"])
		if previous["is_final"] == "1" && row["is_final"] != "1" || oldErr == nil && newErr == nil && newTime.Before(oldTime) && !(previous["is_final"] != "1" && row["is_final"] == "1") {
			for key := range row {
				delete(row, key)
			}
			for key, value := range previous {
				row[key] = value
			}
			return nil
		}
	}
	if t.name == "market_derivative_specs" && previous != nil {
		if !equalInvestmentNumber(previous["contract_multiplier"], row["contract_multiplier"]) {
			return errInvestmentInvalid
		}
		if _, exists := row["expiry_date"]; !exists && previous["expiry_date"] != "" {
			row["expiry_date"] = previous["expiry_date"]
		}
	}
	columns := t.columns()
	if t.name == "market_daily_prices" || t.name == "market_daily_fx" {
		revision, _ := strconv.ParseInt(previous["revision"], 10, 64)
		if revision == 0 || investmentQuoteChanged(previous, row, columns) {
			revision++
		}
		row["revision"] = strconv.FormatInt(revision, 10)
	}
	if reflect.DeepEqual(previous, row) {
		return nil
	}
	args := []any{}
	if !t.shared() {
		args = append(args, book)
	}
	for _, column := range columns {
		if v, ok := row[column]; ok {
			args = append(args, v)
		} else {
			args = append(args, nil)
		}
	}
	updates := []string{}
	for _, column := range strings.Fields(t.fields) {
		updates = append(updates, column+"=excluded."+column)
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO "+t.name+"("+strings.Join(t.storageColumns(), ",")+") VALUES (?"+strings.Repeat(",?", len(args)-1)+") ON CONFLICT("+strings.Join(t.storageKeys(), ",")+") DO UPDATE SET "+strings.Join(updates, ","), args...)
	return err
}
