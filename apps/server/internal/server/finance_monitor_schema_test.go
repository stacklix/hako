package server

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"database/sql"
	"encoding/json"
	"fmt"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"hako/server/internal/dbschema"
)

func financeSchemaTestCipher(t *testing.T) cipher.AEAD {
	t.Helper()
	block, err := aes.NewCipher(make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		t.Fatal(err)
	}
	return aead
}

func TestFinanceDatabaseRejectsUnsupportedSchemaWithoutChangingRecords(t *testing.T) {
	for _, version := range []int{1, 2, financeMonitorSchemaVersion + 1} {
		t.Run(fmt.Sprintf("schema_%d", version), func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "main.sqlite")
			db, err := sql.Open("sqlite", path+".finance.sqlite")
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			if _, err := db.Exec(fmt.Sprintf(`CREATE TABLE original (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
				INSERT INTO original VALUES ('preserved',x'010203'); PRAGMA user_version=%d`, version)); err != nil {
				t.Fatal(err)
			}
			before, err := dbschema.Inspect(context.Background(), db)
			if err != nil {
				t.Fatal(err)
			}
			opened, err := openFinanceMonitor(path, financeSchemaTestCipher(t))
			if opened != nil {
				opened.db.Close()
				t.Fatal("unsupported finance database was opened")
			}
			if err == nil || !strings.Contains(err.Error(), fmt.Sprintf("unsupported database schema version %d (expected %d)", version, financeMonitorSchemaVersion)) {
				t.Fatalf("unexpected schema rejection: %v", err)
			}
			after, err := dbschema.Inspect(context.Background(), db)
			if err != nil || !reflect.DeepEqual(before, after) {
				t.Fatalf("unsupported database schema changed: %v", err)
			}
			var payload []byte
			if err := db.QueryRow("SELECT payload FROM original WHERE id='preserved'").Scan(&payload); err != nil || !bytes.Equal(payload, []byte{1, 2, 3}) {
				t.Fatalf("unsupported database records changed: %v", err)
			}
		})
	}
}

func TestFinanceCurrentSchemaReopensWithoutChangingHistory(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.sqlite")
	aead := financeSchemaTestCipher(t)
	f, err := openFinanceMonitor(path, aead)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if f != nil {
			f.db.Close()
		}
	})
	event := financeEvent{ID: "event", Price: "34", QuoteKind: "open", Title: "开盘价提醒", ReadAt: 103}
	payload, err := financeJSON(event)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.db.Exec(`INSERT INTO finance_monitor_instruments VALUES('instrument',x'0102');
		INSERT INTO finance_monitor_rules VALUES('rule','instrument',1,'lt',35000000,0,x'0304');
		INSERT INTO finance_monitor_checks VALUES('check','instrument','2026-12-11',0,0,'completed','worker','',101,2,x'0506');
		INSERT INTO finance_monitor_events VALUES('event','check',102,103,?);
		INSERT INTO finance_monitor_event_rules VALUES('event','rule',7,'',x'0708');
		INSERT INTO finance_notification_deliveries VALUES('delivery','event','bark','accepted',2,104,105,'worker','',x'090a');
		INSERT INTO finance_monitor_workers VALUES('worker',106,'2.0.0');
		INSERT INTO finance_monitor_thresholds VALUES('instrument','2026-12-11','lt',35000000,'event');`, payload); err != nil {
		t.Fatal(err)
	}
	schema, err := dbschema.Inspect(context.Background(), f.db)
	if err != nil || schema.Version != financeMonitorSchemaVersion || len(schema.Tables) != 9 {
		t.Fatalf("unexpected current finance schema: %v", err)
	}
	contents := func() map[string][][]any {
		t.Helper()
		result := map[string][][]any{}
		for _, table := range schema.Tables {
			rows, err := f.db.Query("SELECT * FROM " + table.Name + " ORDER BY rowid")
			if err != nil {
				t.Fatal(err)
			}
			columns, err := rows.Columns()
			if err != nil {
				rows.Close()
				t.Fatal(err)
			}
			for rows.Next() {
				values := make([]any, len(columns))
				pointers := make([]any, len(values))
				for i := range values {
					pointers[i] = &values[i]
				}
				if err := rows.Scan(pointers...); err != nil {
					rows.Close()
					t.Fatal(err)
				}
				result[table.Name] = append(result[table.Name], values)
			}
			err = rows.Err()
			rows.Close()
			if err != nil {
				t.Fatal(err)
			}
		}
		return result
	}
	before := contents()
	for range 2 {
		if err := f.db.Close(); err != nil {
			t.Fatal(err)
		}
		f, err = openFinanceMonitor(path, aead)
		if err != nil {
			t.Fatal(err)
		}
		after, err := dbschema.Inspect(context.Background(), f.db)
		if err != nil || !reflect.DeepEqual(schema, after) || !reflect.DeepEqual(before, contents()) {
			t.Fatalf("reopening changed current schema or history: %v", err)
		}
		var saved []byte
		if err := f.db.QueryRow("SELECT payload FROM finance_monitor_events WHERE id='event'").Scan(&saved); err != nil {
			t.Fatal(err)
		}
		var decoded financeEvent
		if err := json.Unmarshal(saved, &decoded); err != nil || !bytes.Equal([]byte(payload), saved) || decoded.Price != event.Price || decoded.QuoteKind != "open" || decoded.Title != event.Title || decoded.ReadAt != event.ReadAt {
			t.Fatalf("historical notification changed: %v", err)
		}
		var foreignKeys int
		if err := f.db.QueryRow("PRAGMA foreign_keys").Scan(&foreignKeys); err != nil || foreignKeys != 1 {
			t.Fatalf("foreign key enforcement changed: %d (%v)", foreignKeys, err)
		}
	}
}
