package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	"hako/server/internal/dbschema"
)

const applicationDatabaseEndpoint = "/api/v1/databases/query"

func TestApplicationDatabasePermissionLifecycle(t *testing.T) {
	f := newFixture(t, true)
	admin := loginAdmin(f)
	var created struct {
		Application  applicationView
		ClientSecret string
	}
	if err := json.Unmarshal(admin.call("POST", "applications", map[string]any{"name": "Reader", "origin": "https://reader.example.invalid"}, 201), &created); err != nil {
		t.Fatal(err)
	}
	client := AuthClientConfig{ID: created.Application.ID}
	query := map[string]any{"operation": "schema"}
	call := func(secret string, expected int) []byte {
		t.Helper()
		w := marketCall(f, client, secret, "POST", applicationDatabaseEndpoint, query)
		if w.Code != expected {
			t.Fatalf("status %d, want %d: %s", w.Code, expected, w.Body.String())
		}
		return w.Body.Bytes()
	}
	if created.Application.DatabaseReadEnabled {
		t.Fatal("database access enabled by default")
	}
	call(created.ClientSecret, 403)
	call(randomToken(), 401)
	if w := marketCall(f, client, created.ClientSecret, "PATCH", "/api/v1/applications/"+client.ID, map[string]bool{"databaseReadEnabled": true}); w.Code != 401 {
		t.Fatal("application can grant its own permission", w.Code)
	}
	// The native administration endpoint persists exactly the same permission as Web.
	status, data := consoleApplicationCall(f, "PATCH", "/api/v1/applications/"+client.ID, map[string]bool{"databaseReadEnabled": true}, f.tokens.AccessToken)
	if status != 200 || !bytes.Contains(data, []byte(`"databaseReadEnabled":true`)) {
		t.Fatalf("native grant: %d %s", status, data)
	}
	call(created.ClientSecret, 200)
	for _, header := range []string{"Origin", "Sec-Fetch-Site"} {
		r := httptest.NewRequest("POST", f.s.config.PublicURL+applicationDatabaseEndpoint, strings.NewReader(`{"operation":"schema"}`))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("X-Hako-Client", client.ID)
		r.Header.Set("Authorization", "Bearer "+created.ClientSecret)
		r.Header.Set(header, "https://reader.example.invalid")
		w := httptest.NewRecorder()
		f.s.ServeHTTP(w, r)
		if w.Code != 401 {
			t.Fatal("browser credentials accepted", header, w.Code)
		}
	}
	// Console DPoP and former Agent credentials do not substitute for application credentials.
	status, _ = consoleApplicationCall(f, "POST", applicationDatabaseEndpoint, query, f.tokens.AccessToken)
	if status != 401 {
		t.Fatal("Console token accepted", status)
	}
	for _, path := range []string{"/api/v1/agents/databases/query", "/api/v1/agents/data-query", "/consilium/api/agents/PC/data-query"} {
		status, _ := f.call("POST", path, query, "")
		if status != 404 && status != 405 {
			t.Fatal("retired Agent route still available", path, status)
		}
	}
	admin.call("PATCH", "applications/"+client.ID, map[string]bool{"databaseReadEnabled": false}, 200)
	call(created.ClientSecret, 403)
	admin.call("PATCH", "applications/"+client.ID, map[string]bool{"databaseReadEnabled": true, "enabled": false}, 200)
	call(created.ClientSecret, 401)
	admin.call("PATCH", "applications/"+client.ID, map[string]bool{"enabled": true}, 200)
	var rotated struct{ ClientSecret string }
	if err := json.Unmarshal(admin.call("POST", "applications/"+client.ID+"/rotate", map[string]any{}, 200), &rotated); err != nil {
		t.Fatal(err)
	}
	call(created.ClientSecret, 401)
	call(rotated.ClientSecret, 200)
	// Permissions survive a restart; no runtime-only grant or Agent identity is involved.
	restarted, err := New(f.s.config)
	if err != nil {
		t.Fatal(err)
	}
	defer restarted.Close()
	c, ok := restarted.authClient(client.ID)
	if !ok || !c.DatabaseReadEnabled || !equal(c.SecretHash, digest(rotated.ClientSecret)) {
		t.Fatal("application grant not persisted")
	}
}

func TestApplicationDatabasesAreExplicitAndReadOnly(t *testing.T) {
	t.Setenv("HAKO_NOTIFICATION_ENCRYPTION_KEY", "")
	f := newFixture(t, true)
	secret := randomToken()
	client := AuthClientConfig{ID: "reader", Name: "Reader", Origin: "https://reader.example.invalid", Enabled: true, DatabaseReadEnabled: true, SecretHash: digest(secret)}
	if err := f.s.store.update(func(st *state) error { st.AuthClients[client.ID] = client; return nil }); err != nil {
		t.Fatal(err)
	}
	call := func(body map[string]any, expected int) []byte {
		t.Helper()
		w := marketCall(f, client, secret, "POST", applicationDatabaseEndpoint, body)
		if w.Code != expected {
			t.Fatalf("%v: %d want %d: %s", body, w.Code, expected, w.Body.String())
		}
		return w.Body.Bytes()
	}
	var catalog struct{ Databases []databaseInfo }
	if err := json.Unmarshal(call(map[string]any{"operation": "schema"}, 200), &catalog); err != nil || len(catalog.Databases) != 4 {
		t.Fatal("invalid catalog", catalog, err)
	}
	if catalog.Databases[1].ID != "notifications" || catalog.Databases[1].Status != "disabled" {
		t.Fatal("disabled database not reported")
	}
	call(map[string]any{"operation": "schema", "database": "notifications"}, 409)
	call(map[string]any{"operation": "query", "database": "notifications", "sql": "SELECT 1"}, 409)
	f.s.config.NotificationDataDir = t.TempDir()
	if err := f.s.startNotifications(); err != nil {
		t.Fatal(err)
	}
	for _, db := range []struct {
		id      string
		version int
	}{{"main", 2}, {"investment", investmentSchemaVersion}, {"finance", financeMonitorSchemaVersion}, {"notifications", 2}} {
		var schema struct {
			Database        string
			Schema          dbschema.Schema
			ExpectedVersion int
		}
		data := call(map[string]any{"operation": "schema", "database": db.id}, 200)
		if err := json.Unmarshal(data, &schema); err != nil || schema.Database != db.id || schema.Schema.Version != db.version || schema.ExpectedVersion != db.version || len(schema.Schema.Tables) == 0 {
			t.Fatalf("%s schema: %s (%v)", db.id, data, err)
		}
		var result dbschema.QueryResult
		data = call(map[string]any{"operation": "query", "database": db.id, "sql": "SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name", "limit": 1}, 200)
		if err := json.Unmarshal(data, &result); err != nil || len(result.Rows) != 1 || (db.id != "main" && !result.HasMore) || result.Limit != 1 {
			t.Fatalf("invalid page: %s (%v)", data, err)
		}
	}
	var page dbschema.QueryResult
	data := call(map[string]any{"operation": "query", "database": "main", "sql": "SELECT 1 AS n UNION ALL SELECT 2", "limit": 1, "offset": 1}, 200)
	if err := json.Unmarshal(data, &page); err != nil || len(page.Rows) != 1 || page.Offset != 1 || page.HasMore || page.Rows[0][0] != "2" {
		t.Fatalf("invalid offset page: %s (%v)", data, err)
	}
	for _, body := range []map[string]any{
		{"operation": "query", "sql": "SELECT 1"},
		{"operation": "delete", "database": "finance"},
		{"operation": "query", "database": "finance", "sql": "DELETE FROM finance_monitor_rules"},
		{"operation": "query", "database": "finance", "sql": "ATTACH DATABASE ':memory:' AS other"},
		{"operation": "query", "database": "finance", "sql": "SELECT 1; SELECT 2"},
		{"operation": "query", "database": "finance", "sql": "SELECT 1", "limit": 201},
	} {
		call(body, 400)
	}
	call(map[string]any{"operation": "query", "database": "unknown", "sql": "SELECT 1"}, 404)
	call(map[string]any{"operation": "schema", "database": "unknown"}, 404)
	data = call(map[string]any{"operation": "query", "database": "finance", "sql": "SELECT X'010203' AS opaque"}, 200)
	if !bytes.Contains(data, []byte("[BLOB: 3 bytes]")) {
		t.Fatal("BLOB contents exposed", string(data))
	}
}
