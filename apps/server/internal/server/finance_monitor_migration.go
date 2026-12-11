package server

import (
	"context"
	"errors"
	"fmt"
)

// The only supported upgrade is the deployed opening-price schema (2) to
// intraday checks (3). Payload conversion, table replacement and daily dedup
// seeding commit together, before any worker or notification outbox starts.
// Remove this one-release migration in the next server release (0.13.1);
// subsequent releases require an already-upgraded schema 3 database.
func (f *financeMonitorStore) migrateOpeningChecks() (err error) {
	ctx := context.Background()
	conn, err := f.db.Conn(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()
	var version int
	if err = conn.QueryRowContext(ctx, `PRAGMA user_version`).Scan(&version); err != nil || version != 2 {
		return err
	}
	// Foreign keys are disabled only on this pinned startup connection. Keeping
	// dependent table names unchanged preserves their references and payloads.
	if _, err = conn.ExecContext(ctx, `PRAGMA foreign_keys=OFF`); err != nil {
		return err
	}
	defer func() {
		_, restoreErr := conn.ExecContext(ctx, `PRAGMA foreign_keys=ON`)
		if err == nil {
			err = restoreErr
		}
	}()
	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = tx.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version != 2 {
		return fmt.Errorf("finance schema changed during migration: %d", version)
	}
	_, err = tx.Exec(`
CREATE TABLE finance_monitor_checks_v3(id TEXT PRIMARY KEY, instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id), trade_date TEXT NOT NULL, slot_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, status TEXT NOT NULL, worker_id TEXT NOT NULL, claim_hash TEXT NOT NULL, claimed_at INTEGER NOT NULL, attempt INTEGER NOT NULL DEFAULT 1, payload BLOB NOT NULL, UNIQUE(instrument_id,trade_date,slot_at));
INSERT INTO finance_monitor_checks_v3 SELECT id,instrument_id,trade_date,0,0,CASE WHEN status IN ('claimed','pending') THEN 'uncertain' ELSE status END,worker_id,'',claimed_at,attempt,payload FROM finance_monitor_checks;
CREATE TABLE finance_monitor_thresholds(instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id),trade_date TEXT NOT NULL,condition TEXT NOT NULL,threshold INTEGER NOT NULL,event_id TEXT NOT NULL REFERENCES finance_monitor_events(id),PRIMARY KEY(instrument_id,trade_date,condition,threshold));`)
	if err != nil {
		return err
	}
	rows, err := tx.Query(`SELECT id,status,attempt,claimed_at,payload FROM finance_monitor_checks_v3`)
	if err != nil {
		return err
	}
	checks := []financeCheck{}
	for rows.Next() {
		var id, status string
		var attempt int
		var claimed int64
		var data []byte
		var legacy struct {
			financeCheck
			Open string `json:"open"`
		}
		if err = rows.Scan(&id, &status, &attempt, &claimed, &data); err == nil {
			err = f.open(id, data, &legacy)
		}
		if err != nil {
			break
		}
		check := legacy.financeCheck
		check.ID, check.Status, check.Attempt, check.ClaimedAt = id, status, attempt, claimed
		check.Price, check.PreviousClose, check.ChangePercent, check.QuoteKind = legacy.Open, "", "", "open"
		check.ExpiresAt, check.ClaimToken = 0, ""
		if check.Error == "invalid_open" {
			check.Error = "invalid_price"
		}
		checks = append(checks, check)
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil {
		return fmt.Errorf("migrate finance checks: %w", err)
	}
	if rowErr != nil {
		return rowErr
	}
	byID := map[string]financeCheck{}
	for _, check := range checks {
		blob, sealErr := f.seal(check.ID, check)
		if sealErr != nil {
			return sealErr
		}
		if _, err = tx.Exec(`UPDATE finance_monitor_checks_v3 SET payload=? WHERE id=?`, blob, check.ID); err != nil {
			return err
		}
		byID[check.ID] = check
	}
	rows, err = tx.Query(`SELECT id,payload FROM finance_monitor_events ORDER BY created_at,id`)
	if err != nil {
		return err
	}
	events := []financeEvent{}
	for rows.Next() {
		var id string
		var data []byte
		var legacy struct {
			financeEvent
			Open string `json:"open"`
		}
		if err = rows.Scan(&id, &data); err == nil {
			err = f.open(id, data, &legacy)
		}
		if err != nil {
			break
		}
		event := legacy.financeEvent
		check, exists := byID[event.CheckID]
		if !exists || event.ID != id || event.Instrument.ID != check.Instrument.ID || event.TradeDate != check.TradeDate {
			err = errors.New("invalid opening-price event identity")
			break
		}
		event.Price, event.PreviousClose, event.ChangePercent, event.QuoteKind = legacy.Open, "", "", "open"
		event.SourceTime = check.SourceTime
		events = append(events, event)
	}
	rowErr = rows.Err()
	rows.Close()
	if err != nil {
		return fmt.Errorf("migrate finance events: %w", err)
	}
	if rowErr != nil {
		return rowErr
	}
	for _, event := range events {
		blob, sealErr := f.seal(event.ID, event)
		if sealErr != nil {
			return sealErr
		}
		if _, err = tx.Exec(`UPDATE finance_monitor_events SET payload=? WHERE id=?`, blob, event.ID); err != nil {
			return err
		}
		for _, hit := range event.Hits {
			for _, rule := range append([]financeRule{hit.Rule}, hit.Covered...) {
				threshold, valid := financePrice(rule.Price)
				if !valid || (rule.Condition != "lt" && rule.Condition != "gt") {
					return errors.New("invalid opening-price event threshold")
				}
				_, err = tx.Exec(`INSERT OR IGNORE INTO finance_monitor_thresholds(instrument_id,trade_date,condition,threshold,event_id) VALUES(?,?,?,?,?)`, event.Instrument.ID, event.TradeDate, rule.Condition, threshold, event.ID)
				if err != nil {
					return err
				}
			}
		}
	}
	if _, err = tx.Exec(`DROP TABLE finance_monitor_checks; ALTER TABLE finance_monitor_checks_v3 RENAME TO finance_monitor_checks`); err != nil {
		return err
	}
	rows, err = tx.Query(`PRAGMA foreign_key_check`)
	if err != nil {
		return err
	}
	broken := rows.Next()
	rowErr = rows.Err()
	rows.Close()
	if broken {
		return errors.New("finance migration failed foreign key validation")
	}
	if rowErr != nil {
		return rowErr
	}
	if _, err = tx.Exec(fmt.Sprintf(`PRAGMA user_version=%d`, financeMonitorSchemaVersion)); err != nil {
		return err
	}
	return tx.Commit()
}
