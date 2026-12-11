package server

import "database/sql"

// The note migration adds one nullable text column. Existing transaction values,
// book revisions, snapshots and audit timestamps remain untouched.
func migrateInvestmentNotes(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version != 11 {
		return nil
	}
	if _, err = tx.Exec("ALTER TABLE investment_events ADD COLUMN note TEXT"); err != nil {
		return err
	}
	// Include note-only changes in the existing audit timestamp mechanism.
	if _, err = tx.Exec("DROP TRIGGER investment_events_audit_insert; DROP TRIGGER investment_events_audit_update"); err != nil {
		return err
	}
	for _, table := range investmentTables {
		if table.name == "investment_events" {
			if _, err = tx.Exec(investmentAuditTriggers(table)); err != nil {
				return err
			}
			break
		}
	}
	if _, err = tx.Exec("PRAGMA user_version=12"); err != nil {
		return err
	}
	return tx.Commit()
}
