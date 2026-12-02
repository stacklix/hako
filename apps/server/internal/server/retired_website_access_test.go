package server

import (
	"bytes"
	"net/http"
	"os"
	"testing"
)

func TestWebsiteAccessRemovedWithoutTouchingStoredLogs(t *testing.T) {
	f := newFixture(t, true)
	path := f.s.config.Database + ".access.db"
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("server must not create an access statistics database: %v", err)
	}
	stored := []byte("existing access statistics remain operator-managed")
	if err := os.WriteFile(path, stored, 0600); err != nil {
		t.Fatal(err)
	}
	a := loginAdmin(f)
	for _, route := range []string{
		"/consilium/access-logs", "/consilium/access-logs.js",
		"/consilium/api/access-logs", "/consilium/api/access-logs/hour",
		"/consilium/api/access-logs/rankings", "/consilium/api/access-logs/records",
		"/api/v1/access-logs", "/api/v1/access-logs/hour",
		"/api/v1/access-logs/rankings", "/api/v1/access-logs/records",
	} {
		status, _, _ := a.request(http.MethodGet, route, nil, "", "")
		if status != http.StatusNotFound {
			t.Errorf("retired route %s returned %d", route, status)
		}
	}
	listing := a.call("GET", "system/databases", nil, http.StatusOK)
	if bytes.Contains(listing, []byte(".access.db")) || bytes.Contains(listing, []byte(`"id":"access"`)) {
		t.Fatal("retired statistics database is still exposed in data management")
	}
	a.call("POST", "system/databases/access/query", map[string]any{"sql": "SELECT 1"}, http.StatusNotFound)
	actual, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(actual, stored) {
		t.Fatalf("retiring the feature changed existing statistics: %v", err)
	}
}
