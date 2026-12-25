package server

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
)

func backupEnvelope(kind, scope, content string) connectionBackupEnvelope {
	v := connectionBackupEnvelope{FormatVersion: 1, Owner: "owner", Kind: kind, Scope: scope, KDF: "argon2id", Cipher: "AES-256-GCM",
		Salt: base64.StdEncoding.EncodeToString(make([]byte, 16)), Nonce: base64.StdEncoding.EncodeToString(make([]byte, 12)),
		Ciphertext: base64.StdEncoding.EncodeToString([]byte(content))}
	v.KDFParams.MemoryKiB, v.KDFParams.Iterations, v.KDFParams.Parallelism = 65536, 3, 4
	return v
}

func TestConnectionBackupAuthorizationAndIsolation(t *testing.T) {
	f := newFixture(t, false)
	a := &adminClient{f: f}
	a.call("GET", "connection-backups/workshop/all", nil, 401)
	a.call("PUT", "connection-backups/workshop/all", backupEnvelope("workshop", "all", strings.Repeat("x", 20)), 401)
	a = loginAdmin(f)
	a.call("GET", "connection-backups/workshop/all", nil, 404)
	v := backupEnvelope("workshop", "all", strings.Repeat("ciphertext", 2000))
	if code, _, _ := a.request("PUT", "/consilium/api/connection-backups/workshop/all", v, f.s.config.PublicURL, "wrong"); code != 403 {
		t.Fatal("write accepted without CSRF")
	}
	if code, _, _ := a.request("PUT", "/consilium/api/connection-backups/workshop/all", v, "https://attacker.invalid", a.csrf); code != 403 {
		t.Fatal("cross-origin write accepted")
	}
	a.call("PUT", "connection-backups/workshop/all", v, 200)
	a.call("GET", "connection-backups/terminal/PC", nil, 404)
	a.call("GET", "connection-backups/terminal/missing", nil, 404)
	a.call("GET", "connection-backups/workshop/PC", nil, 400)
	a.call("PUT", "connection-backups/terminal/PC", v, 400)
	v.Owner = "another-owner"
	a.call("PUT", "connection-backups/workshop/all", v, 400)
	_, _, response := a.request("GET", "/consilium/api/connection-backups/workshop/all", nil, "", "")
	if response.Header.Get("Cache-Control") != "no-store" {
		t.Fatal("backup response can be cached")
	}
}

func TestNativeAndWebConnectionBackupsShareTheSameRecord(t *testing.T) {
	f := newFixture(t, true)
	a := loginAdmin(f)
	const path = "/api/v1/connection-backups/terminal/PC"
	first := backupEnvelope("terminal", "PC", "web-encrypted-configuration")
	if code, _ := f.call("GET", path, nil, ""); code != 401 {
		t.Fatal(code)
	}
	if code, _ := f.call("PUT", path, first, ""); code != 401 {
		t.Fatal(code)
	}
	a.call("PUT", "connection-backups/terminal/PC", first, 200)
	code, data := f.call("GET", path, nil, f.tokens.AccessToken)
	var saved connectionBackup
	if code != 200 || json.Unmarshal(data, &saved) != nil || saved.Envelope.Ciphertext != first.Ciphertext {
		t.Fatal("native client cannot read the Web backup", code)
	}
	second := backupEnvelope("terminal", "PC", "native-encrypted-configuration")
	if code, _ := f.call("PUT", path, second, f.tokens.AccessToken); code != 200 {
		t.Fatal(code)
	}
	if json.Unmarshal(a.call("GET", "connection-backups/terminal/PC", nil, 200), &saved) != nil || saved.Envelope.Ciphertext != second.Ciphertext {
		t.Fatal("Web cannot read native replacement")
	}
	if code, _ := f.call("GET", "/api/v1/connection-backups/terminal/other", nil, f.tokens.AccessToken); code != 404 {
		t.Fatal("scope leak", code)
	}
	if code, _ := f.call("PUT", path, backupEnvelope("workshop", "all", "wrong-scope-configuration"), f.tokens.AccessToken); code != 400 {
		t.Fatal(code)
	}
}

func TestConnectionBackupUnconditionalReplacementAndPersistence(t *testing.T) {
	f := newFixture(t, false)
	a := loginAdmin(f)
	first := backupEnvelope("workshop", "all", "first-encrypted-configuration")
	second := backupEnvelope("workshop", "all", "entirely-different-password-ciphertext")
	second.Salt = base64.StdEncoding.EncodeToString([]byte("new-random-salt!"))
	a.call("PUT", "connection-backups/workshop/all", first, 200)
	var original, replacement connectionBackup
	_ = json.Unmarshal(a.call("GET", "connection-backups/workshop/all", nil, 200), &original)
	a.call("PUT", "connection-backups/terminal/PC", backupEnvelope("terminal", "PC", "independent-terminal-ciphertext"), 200)
	a.call("PUT", "connection-backups/workshop/all", second, 200)
	_ = json.Unmarshal(a.call("GET", "connection-backups/workshop/all", nil, 200), &replacement)
	if replacement.Envelope.Ciphertext != second.Ciphertext || replacement.Envelope.Salt != second.Salt || replacement.CreatedAt != original.CreatedAt || replacement.UpdatedAt == "" {
		t.Fatal("backup was not unconditionally replaced")
	}
	terminal := a.call("GET", "connection-backups/terminal/PC", nil, 200)
	if strings.Contains(string(terminal), second.Ciphertext) {
		t.Fatal("workshop write changed terminal backup")
	}
	reopened, err := openStore(f.s.config.Database, f.s.config.MasterKey)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.db.Close()
	reopened.inspect(func(st state) {
		if len(st.ConnectionBackups) != 2 {
			t.Fatal("backups did not persist")
		}
	})
	var stored []byte
	if err := f.s.store.db.QueryRow("SELECT value FROM state WHERE id=1").Scan(&stored); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(stored), second.Ciphertext) {
		t.Fatal("backup did not receive server-side encryption")
	}
}

func TestConnectionBackupRejectsInvalidEnvelopesWithoutOverwriting(t *testing.T) {
	f := newFixture(t, false)
	a := loginAdmin(f)
	v := backupEnvelope("workshop", "all", "valid-encrypted-configuration")
	a.call("PUT", "connection-backups/workshop/all", v, 200)
	for _, mutate := range []func(*connectionBackupEnvelope){
		func(v *connectionBackupEnvelope) { v.FormatVersion = 2 },
		func(v *connectionBackupEnvelope) { v.KDFParams.MemoryKiB = 2000000 },
		func(v *connectionBackupEnvelope) { v.KDF = "plaintext" },
		func(v *connectionBackupEnvelope) { v.Nonce = "invalid" },
		func(v *connectionBackupEnvelope) { v.Ciphertext = strings.Repeat("A", connectionBackupBodyLimit) },
	} {
		invalid := v
		mutate(&invalid)
		a.call("PUT", "connection-backups/workshop/all", invalid, 400)
	}
	data := a.call("GET", "connection-backups/workshop/all", nil, 200)
	if !strings.Contains(string(data), v.Ciphertext) {
		t.Fatal("invalid write changed the previous backup")
	}
	// The encrypted database contains neither user-selected backup passwords nor
	// decrypted connection objects; the API accepts only the defined envelope.
	raw := map[string]any{}
	encoded, _ := json.Marshal(v)
	_ = json.Unmarshal(encoded, &raw)
	raw["password"] = "never-store-this-password"
	a.call("PUT", "connection-backups/workshop/all", raw, 400)
}
