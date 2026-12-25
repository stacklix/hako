package server

import (
	"database/sql"
	"fmt"
	"strings"
)

// Database audit times are separate from client-supplied event/calendar times.
// They are deliberately absent from investmentTable.fields and write payloads.
const investmentAuditColumns = "db_created_at db_updated_at"
const investmentAuditColumnDefinitions = "db_created_at TEXT,db_updated_at TEXT"

func investmentAuditTables() []investmentTable {
	tables := append([]investmentTable{}, investmentTables...)
	tables = append(tables, expenseTables...)
	return append(tables,
		investmentTable{name: "investment_books", keys: "owner_id", fields: "id name timezone generation revision snapshot_dirty_from snapshot_through snapshot_account_dirty_from"},
		investmentTable{name: "market_trading_calendars", keys: "market year", fields: "trading_days session_overrides source updated_at updated_by revision"})
}

func (table investmentTable) auditKeys() []string {
	keys := strings.Fields(table.keys)
	if keys[0] == "owner_id" || table.name == "market_trading_calendars" {
		return keys
	}
	return table.storageKeys()
}

func investmentAuditTriggers(table investmentTable) string {
	keys := table.auditKeys()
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

func createInvestmentAuditTriggers(tx *sql.Tx) error {
	for _, table := range investmentAuditTables() {
		if _, err := tx.Exec(investmentAuditTriggers(table)); err != nil {
			return err
		}
	}
	return nil
}
