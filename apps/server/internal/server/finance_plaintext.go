package server

import (
	"crypto/cipher"
	"database/sql"
	"encoding/json"
	"fmt"
	"unicode/utf8"
)

// Schema 3 sealed the original JSON using the row identity as associated data.
// Preserve the original bytes (including any fields unknown to this release).
func migrateFinancePayloads(tx *sql.Tx, aead cipher.AEAD) error {
	for _, table := range []string{
		"finance_monitor_instruments", "finance_monitor_rules", "finance_monitor_checks",
		"finance_monitor_events", "finance_monitor_event_rules", "finance_notification_deliveries",
	} {
		key := "id"
		if table == "finance_monitor_event_rules" {
			key = "event_id || '/' || rule_id"
		}
		if _, err := tx.Exec("ALTER TABLE " + table + " ADD COLUMN plain_json TEXT NOT NULL DEFAULT '{}'"); err != nil {
			return err
		}
		// Finish each cursor before updating its source. Bound memory for long check histories.
		var after int64
		where := ""
		for {
			rows, err := tx.Query("SELECT rowid," + key + ",payload FROM " + table + where + " ORDER BY rowid LIMIT 128")
			if err != nil {
				return err
			}
			type record struct {
				row  int64
				data string
			}
			batch := make([]record, 0, 128)
			for rows.Next() {
				var row int64
				var id string
				var data []byte
				if err := rows.Scan(&row, &id, &data); err != nil {
					rows.Close()
					return err
				}
				n := aead.NonceSize()
				if len(data) < n+aead.Overhead() {
					rows.Close()
					return fmt.Errorf("truncated payload in %s at row %d", table, row)
				}
				original, err := aead.Open(nil, data[:n], data[n:], []byte("finance-monitor/v1/"+id))
				if err != nil || !utf8.Valid(original) || !json.Valid(original) || original[0] != '{' {
					rows.Close()
					return fmt.Errorf("cannot convert %s at row %d", table, row)
				}
				batch = append(batch, record{row, string(original)})
			}
			if err := rows.Err(); err != nil {
				return err
			}
			for _, entry := range batch {
				if _, err := tx.Exec("UPDATE "+table+" SET plain_json=? WHERE rowid=?", entry.data, entry.row); err != nil {
					return err
				}
				after = entry.row
			}
			if len(batch) < 128 {
				break
			}
			where = fmt.Sprintf(" WHERE rowid > %d", after)
		}
		if _, err := tx.Exec("ALTER TABLE " + table + " DROP COLUMN payload; ALTER TABLE " + table + " RENAME COLUMN plain_json TO payload"); err != nil {
			return err
		}
	}
	return nil
}
