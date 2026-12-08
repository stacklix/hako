package server

import (
	"database/sql"
	"fmt"
	"strings"
)

// Database audit times are separate from client-supplied event/calendar times.
// They are deliberately absent from investmentTable.fields and write payloads.
const investmentAuditColumns = "db_created_at db_updated_at"

func investmentAuditTables() []investmentTable {
	tables := append([]investmentTable{}, investmentTables...)
	return append(tables,
		investmentTable{name: "investment_books", keys: "owner_id", fields: "id name timezone generation revision snapshot_dirty_from snapshot_through"},
		investmentTable{name: "market_trading_calendars", keys: "market year", fields: "trading_days session_overrides source updated_at updated_by revision"})
}

func investmentAuditTriggers(table investmentTable) string {
	keys := table.storageKeys()
	if table.name == "investment_books" || table.name == "market_trading_calendars" {
		keys = strings.Fields(table.keys)
	}
	where := make([]string, len(keys))
	for i, key := range keys {
		where[i] = key + " IS NEW." + key
	}
	// Limit UPDATE OF to business columns: the trigger's own audit UPDATE never
	// retriggers itself, even with PRAGMA recursive_triggers enabled.
	columns := append(append([]string{}, keys...), strings.Fields(table.fields)...)
	const now = "strftime('%Y-%m-%dT%H:%M:%fZ','now')"
	return fmt.Sprintf(`CREATE TRIGGER %s_audit_insert AFTER INSERT ON %s BEGIN
		UPDATE %s SET db_created_at=%s,db_updated_at=%s WHERE %s;
	END;
	CREATE TRIGGER %s_audit_update AFTER UPDATE OF %s ON %s BEGIN
		UPDATE %s SET db_updated_at=%s WHERE %s;
	END;`, table.name, table.name, table.name, now, now, strings.Join(where, " AND "),
		table.name, strings.Join(columns, ","), table.name, table.name, now, strings.Join(where, " AND "))
}

func addInvestmentAuditTimestamps(tx *sql.Tx) error {
	for _, table := range investmentAuditTables() {
		for _, column := range strings.Fields(investmentAuditColumns) {
			// Existing rows stay NULL: the original database write times are unknown.
			if _, err := tx.Exec("ALTER TABLE " + table.name + " ADD COLUMN " + column + " TEXT"); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(investmentAuditTriggers(table)); err != nil {
			return err
		}
	}
	return nil
}

func upgradeInvestmentTimestamps(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err := tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version != 10 {
		return nil
	}
	if err := addInvestmentAuditTimestamps(tx); err != nil {
		return err
	}
	if _, err := tx.Exec(fmt.Sprintf("PRAGMA user_version=%d", investmentSchemaVersion)); err != nil {
		return err
	}
	return tx.Commit()
}
