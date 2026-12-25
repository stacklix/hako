package server

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"time"
)

const connectionBackupBodyLimit = 1500000

// All connection fields stay inside the browser-encrypted ciphertext. These
// records also receive the main store's server-side encryption at rest.
type connectionBackupEnvelope struct {
	FormatVersion int    `json:"formatVersion"`
	Owner         string `json:"owner"`
	Kind          string `json:"kind"`
	Scope         string `json:"scope"`
	KDF           string `json:"kdf"`
	KDFParams     struct {
		MemoryKiB   int `json:"memoryKiB"`
		Iterations  int `json:"iterations"`
		Parallelism int `json:"parallelism"`
	} `json:"kdfParams"`
	Salt       string `json:"salt"`
	Cipher     string `json:"cipher"`
	Nonce      string `json:"nonce"`
	Ciphertext string `json:"ciphertext"`
}

type connectionBackup struct {
	Envelope  connectionBackupEnvelope `json:"envelope"`
	CreatedAt string                   `json:"createdAt"`
	UpdatedAt string                   `json:"updatedAt"`
}

func (s *Server) connectionBackupRoutes() {
	// Native Console requests and Web administrators address the same encrypted records.
	s.mux.HandleFunc("GET /api/v1/connection-backups/{kind}/{scope}", func(w http.ResponseWriter, r *http.Request) {
		if _, ok := s.authorized(w, r); ok {
			s.adminGetConnectionBackup(w, r)
		}
	})
	s.mux.HandleFunc("PUT /api/v1/connection-backups/{kind}/{scope}", func(w http.ResponseWriter, r *http.Request) {
		if _, ok := s.authorized(w, r); ok {
			s.adminPutConnectionBackup(w, r)
		}
	})
	s.mux.HandleFunc("GET /consilium/api/connection-backups/{kind}/{scope}", s.admin(s.adminGetConnectionBackup))
	s.mux.HandleFunc("PUT /consilium/api/connection-backups/{kind}/{scope}", s.admin(s.adminPutConnectionBackup))
}

func (s *Server) connectionBackupKey(w http.ResponseWriter, r *http.Request) (string, bool) {
	w.Header().Set("Cache-Control", "no-store")
	kind, scope := r.PathValue("kind"), r.PathValue("scope")
	if !((kind == "workshop" && scope == "all") || (kind == "terminal" && identifier.MatchString(scope))) {
		reject(w, http.StatusBadRequest, "invalid_backup_scope")
		return "", false
	}
	if kind == "terminal" {
		found := false
		for _, agent := range s.registry.Load().Agents {
			if agent.ID == scope {
				found = true
				break
			}
		}
		if !found {
			reject(w, http.StatusNotFound, "agent_not_found")
			return "", false
		}
	}
	// The single-owner service derives ownership from its authenticated account,
	// never from a query parameter or a submitted owner field.
	key, _ := json.Marshal([]string{s.config.Username, kind, scope})
	return string(key), true
}

func (s *Server) adminGetConnectionBackup(w http.ResponseWriter, r *http.Request) {
	key, ok := s.connectionBackupKey(w, r)
	if !ok {
		return
	}
	var backup connectionBackup
	s.store.inspect(func(st state) { backup, ok = st.ConnectionBackups[key] })
	if !ok {
		reject(w, http.StatusNotFound, "connection_backup_not_found")
		return
	}
	respond(w, http.StatusOK, backup)
}

func validBackupBase64(value string, min, max int) bool {
	if len(value) > base64.StdEncoding.EncodedLen(max) {
		return false
	}
	data, err := base64.StdEncoding.Strict().DecodeString(value)
	return err == nil && len(data) >= min && len(data) <= max && base64.StdEncoding.EncodeToString(data) == value
}

func (s *Server) adminPutConnectionBackup(w http.ResponseWriter, r *http.Request) {
	key, ok := s.connectionBackupKey(w, r)
	if !ok {
		return
	}
	var input connectionBackupEnvelope
	if !decode(w, r, &input) {
		return
	}
	p := input.KDFParams
	if input.FormatVersion != 1 || input.Owner != s.config.Username || input.Kind != r.PathValue("kind") || input.Scope != r.PathValue("scope") ||
		input.KDF != "argon2id" || p.MemoryKiB != 65536 || p.Iterations != 3 || p.Parallelism != 4 || input.Cipher != "AES-256-GCM" ||
		!validBackupBase64(input.Salt, 16, 16) || !validBackupBase64(input.Nonce, 12, 12) || !validBackupBase64(input.Ciphertext, 17, 1024*1024+16) {
		reject(w, http.StatusBadRequest, "invalid_connection_backup")
		return
	}
	var saved connectionBackup
	err := s.store.update(func(st *state) error {
		if st.ConnectionBackups == nil {
			st.ConnectionBackups = make(map[string]connectionBackup)
		}
		now := time.Now().UTC().Format(time.RFC3339Nano)
		saved = connectionBackup{Envelope: input, CreatedAt: now, UpdatedAt: now}
		if previous, exists := st.ConnectionBackups[key]; exists {
			saved.CreatedAt = previous.CreatedAt
		}
		// Deliberately unconditional: the last successful write replaces the
		// whole snapshot, including its password-derived encryption parameters.
		st.ConnectionBackups[key] = saved
		return nil
	})
	if err != nil {
		reject(w, http.StatusInternalServerError, "storage_unavailable")
		return
	}
	respond(w, http.StatusOK, map[string]string{"createdAt": saved.CreatedAt, "updatedAt": saved.UpdatedAt})
}
