package server

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

func ledgerPath(mainPath string) string {
	path := filepath.Join(filepath.Dir(mainPath), "ledger.sqlite")
	if path == filepath.Clean(mainPath) {
		return mainPath + ".ledger"
	}
	return path
}

// SQLite handles recovery for an existing ledger. Never create a new one
// over a missing database's WAL or journal.
func checkLedgerSidecars(path string) error {
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		return err
	}
	for _, suffix := range []string{"-wal", "-shm", "-journal"} {
		if _, err := os.Lstat(path + suffix); err == nil {
			return fmt.Errorf("unresolved SQLite file %s", path+suffix)
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}
