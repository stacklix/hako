package server

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestLedgerRefusesOrphanedSidecars(t *testing.T) {
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		t.Run(suffix, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "ledger.sqlite")
			if err := os.WriteFile(path+suffix, []byte("journal"), 0600); err != nil {
				t.Fatal(err)
			}
			if db, err := openInvestmentDB(filepath.Join(dir, "main.sqlite")); err == nil {
				db.Close()
				t.Fatal("created ledger over orphaned SQLite files")
			}
			if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("unexpected ledger file: %v", err)
			}
			if data, err := os.ReadFile(path + suffix); err != nil || string(data) != "journal" {
				t.Fatalf("changed SQLite file %s: %v", suffix, err)
			}
		})
	}
}

func TestLedgerPathAvoidsMainDatabase(t *testing.T) {
	main := filepath.Join(t.TempDir(), "ledger.sqlite")
	if err := os.WriteFile(main, []byte("main"), 0600); err != nil {
		t.Fatal(err)
	}
	db, err := openInvestmentDB(main)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(main); err != nil || string(data) != "main" {
		t.Fatalf("main database changed: %v", err)
	}
}
