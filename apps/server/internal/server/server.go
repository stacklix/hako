package server

import (
	"crypto/rsa"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"hako/server/internal/agent"
	"hako/server/internal/notify"
	"hako/server/internal/workshop"
)

type AgentConfig struct {
	ID            string          `json:"id"`
	Name          string          `json:"name"`
	PublicKeyFile string          `json:"publicKeyFile"`
	PublicKeyPEM  string          `json:"publicKeyPem,omitempty"`
	Capabilities  json.RawMessage `json:"capabilities"`
	Modules       json.RawMessage `json:"modules"`
	key           *rsa.PublicKey
	keyID         string
}

type Config struct {
	Database            string
	MasterKey           []byte
	Username            string
	Consoles            []ConsoleConfig
	PublicURL           string
	TrustedProxies      string
	Agents              []AgentConfig
	RequestTimeout      time.Duration
	NotificationWebDir  string
	NotificationDataDir string
}

type bucket struct {
	count int
	until time.Time
}

type Server struct {
	oidc                *oidcProvider
	config              Config
	trustedProxies      proxyTrust
	store               *store
	investment          *sql.DB
	finance             *financeMonitorStore
	mux                 *http.ServeMux
	mu                  sync.Mutex
	agentHub            agent.Hub
	streamMu            sync.Mutex
	streams             map[string]*binaryStream
	workshopHub         workshop.Hub
	commandHub          workshop.Hub
	workshopRequests    chan struct{}
	limits              map[string]bucket
	sourceLimits        map[string]bucket
	requests            chan struct{}
	registry            atomic.Pointer[Registry]
	registryMu          sync.Mutex
	loginPromptStreams  map[string]chan struct{}
	adminMu             sync.Mutex
	adminSessions       map[string]adminSession
	adminLogins         map[string]*adminLoginRequest
	nativeApps          *nativeApplicationAuth
	notifications       *notify.Service
	workshopPushMu      sync.Mutex
	workshopDiagnostics *workshop.DiagnosticJournal
}

var identifier = regexp.MustCompile(`^[A-Za-z0-9_-]{1,80}$`)
var errInvalidSession = errors.New("invalid_session")

func New(config Config) (*Server, error) {
	u, err := url.Parse(config.PublicURL)
	if err != nil || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return nil, fmt.Errorf("public URL must be an origin without a path")
	}
	if u.Scheme != "https" && !(u.Scheme == "http" && (u.Hostname() == "localhost" || net.ParseIP(u.Hostname()).IsLoopback())) {
		return nil, fmt.Errorf("HTTPS required except on loopback")
	}
	config.PublicURL = strings.TrimRight(config.PublicURL, "/")
	if len(config.MasterKey) != 32 || !identifier.MatchString(config.Username) {
		return nil, fmt.Errorf("master key must be 32 bytes; configure a valid single username")
	}
	if config.RequestTimeout == 0 {
		config.RequestTimeout = 10 * time.Second
	}
	proxies, err := parseTrustedProxies(config.TrustedProxies)
	if err != nil {
		return nil, err
	}
	st, err := openStore(config.Database, config.MasterKey)
	if err != nil {
		return nil, err
	}
	s := &Server{config: config, store: st, mux: http.NewServeMux(), limits: map[string]bucket{}, sourceLimits: map[string]bucket{}, requests: make(chan struct{}, 32), workshopRequests: make(chan struct{}, 32), adminSessions: map[string]adminSession{}, adminLogins: map[string]*adminLoginRequest{}}
	s.trustedProxies = proxies
	diagnosticPath := ""
	if config.Database != "" && config.Database != ":memory:" {
		diagnosticPath = config.Database + ".workshop-diagnostics.jsonl"
	}
	s.workshopDiagnostics = workshop.NewDiagnosticJournal(diagnosticPath)
	var registry *Registry
	if err := st.update(func(value *state) error {
		if value.Subject == "" {
			value.Subject = randomToken()
		}
		if value.AuthClients == nil {
			value.AuthClients = map[string]AuthClientConfig{}
		}
		var err error
		var agents []AgentConfig
		switch {
		case value.Registry != nil:
			agents = value.Registry.Agents
		case st.empty:
			agents = config.Agents
		default:
			return errors.New("main database is missing its Agent registry")
		}
		// Agent keys are managed in the database. Console trust always comes from operator configuration.
		registry, err = loadRegistry(agents, config.Consoles, true)
		if err != nil {
			return err
		}
		value.Registry = registry
		for id, ss := range value.Sessions {
			if !trustedConsoleState(value, ss.Thumb) {
				delete(value.Sessions, id)
			}
		}
		for id, ch := range value.Challenges {
			if !trustedConsoleState(value, ch.Thumb) {
				delete(value.Challenges, id)
			}
		}
		return nil
	}); err != nil {
		st.db.Close()
		return nil, err
	}
	s.registry.Store(registry)
	s.config.Agents, s.config.Consoles = registry.Agents, registry.Consoles
	s.publicRoutes()
	s.adminRoutes()
	if err := s.initOIDC(); err != nil {
		st.db.Close()
		return nil, err
	}
	s.appLoginRoutes()
	s.nativeAppLoginRoutes()
	s.systemRoutes()
	s.consoleRoutes()
	s.agentRoutes()
	s.workshopRoutes()
	s.notificationRoutes()
	if s.investment, err = openInvestmentDB(config.Database); err != nil {
		_ = s.Close()
		return nil, fmt.Errorf("open ledger database: %w", err)
	}
	s.investmentRoutes()
	if err := s.startNotifications(); err != nil {
		_ = s.Close()
		return nil, fmt.Errorf("start notifications: %w", err)
	}
	if s.finance, err = openFinanceMonitor(config.Database); err != nil {
		_ = s.Close()
		return nil, fmt.Errorf("open finance monitor database: %w", err)
	}
	s.financeMonitorRoutes()
	s.startFinanceOutbox()
	return s, nil
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if strings.HasPrefix(r.URL.Path, "/oidc/") {
		w.Header().Set("Referrer-Policy", "no-referrer")
		if strings.HasPrefix(r.URL.Path, "/oidc/requests/") || r.URL.Path == "/oidc/authorize" {
			u, _ := url.Parse(s.config.PublicURL)
			if r.Host != u.Host {
				reject(w, 400, "invalid_request")
				return
			}
		}
	}
	limit := int64(16 * 1024)
	if r.Method == http.MethodPut && r.URL.Path == financeWatchlistPath {
		limit = 2 << 20
	}
	if r.Method == http.MethodPut && (strings.HasPrefix(r.URL.Path, "/consilium/api/connection-backups/") || strings.HasPrefix(r.URL.Path, "/api/v1/connection-backups/")) {
		limit = connectionBackupBodyLimit
	}
	if r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/requests") &&
		(strings.HasPrefix(r.URL.Path, "/api/v1/agents/") || strings.HasPrefix(r.URL.Path, "/api/v1/proxy/") || strings.HasPrefix(r.URL.Path, "/consilium/api/agents/")) {
		limit = agent.MaxRequestBytes
	}
	if r.Method == http.MethodPut && r.URL.Path == "/api/v1/investment/book" {
		limit = 32 * 1024 * 1024
	}
	if r.Method == http.MethodPost && r.URL.Path == "/api/v1/investment/book/changes" {
		limit = 256 * 1024
	}
	if r.Method == http.MethodPost && (strings.HasPrefix(r.URL.Path, "/webhook/notifications/") ||
		strings.HasPrefix(r.URL.Path, "/consilium/api/notifications/webhooks/") ||
		strings.HasPrefix(r.URL.Path, "/api/v1/notifications/manage/webhooks/")) {
		limit = notificationBodyLimit
	}
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	s.mux.ServeHTTP(w, r)
}

func (s *Server) Close() error {
	var financeErr error
	if s.finance != nil {
		financeErr = s.finance.close()
	}
	s.adminMu.Lock()
	for id, stream := range s.loginPromptStreams {
		close(stream)
		delete(s.loginPromptStreams, id)
	}
	s.adminMu.Unlock()
	var notificationErr error
	if s.notifications != nil {
		notificationErr = s.notifications.Close()
	}
	s.agentHub.Close()
	s.workshopHub.Close()
	s.commandHub.Close()
	var investmentErr error
	if s.investment != nil {
		investmentErr = s.investment.Close()
	}
	return errors.Join(financeErr, notificationErr, investmentErr, s.store.db.Close())
}

func respond(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func reject(w http.ResponseWriter, status int, code string) {
	respond(w, status, map[string]string{"error": code})
}
func decode(w http.ResponseWriter, r *http.Request, value any) bool {
	if !decodeJSON(r.Body, value) {
		reject(w, 400, "invalid_request")
		return false
	}
	return true
}

func decodeJSON(body io.Reader, value any) bool {
	d := json.NewDecoder(body)
	d.DisallowUnknownFields()
	return d.Decode(value) == nil && d.Decode(new(any)) == io.EOF
}

func (s *Server) preauth(w http.ResponseWriter, r *http.Request) (proof, bool) {
	// First login has no bearer credential yet. Bound proof work per source,
	// while registered devices have separate successful-login budgets below.
	if !s.allowSource(r, "auth-preauth", 12, time.Minute) {
		reject(w, 429, "rate_limited")
		return proof{}, false
	}
	p, err := verifyProof(r, s.config.PublicURL, "", time.Now())
	if err == nil && !s.trustedConsole(p.Thumb) {
		err = errors.New("untrusted_console")
	}
	if err == nil {
		err = s.store.update(func(st *state) error {
			if !trustedConsoleState(st, p.Thumb) {
				return errInvalidSession
			}
			if err := consumeProof(st, p, time.Now()); err != nil {
				return err
			}
			if !s.allow("auth:"+p.Thumb, 30, time.Minute) {
				return errRateLimited
			}
			return nil
		})
	}
	if errors.Is(err, errRateLimited) {
		reject(w, 429, "rate_limited")
		return proof{}, false
	}
	if err != nil {
		s.rejectAuthentication(w, r, "auth", 12, "invalid_device_proof")
		return proof{}, false
	}
	return p, true
}

type tokens struct {
	SessionID    string `json:"sessionId"`
	DeviceID     string `json:"deviceId"`
	AccessToken  string `json:"accessToken"`
	RefreshToken string `json:"refreshToken"`
	ExpiresAt    string `json:"expiresAt"`
}

func (s *Server) issue(st *state, ss *session) tokens {
	now := time.Now()
	for hash, exp := range ss.Access {
		if exp <= now.Unix() {
			delete(ss.Access, hash)
		}
	}
	access := ss.ID + "." + randomToken()
	exp := now.Add(15 * time.Minute)
	ss.Access[digest(access)] = exp.Unix()
	return tokens{ss.ID, ss.DeviceID, access, refreshToken(s.config.MasterKey, ss.ID, ss.Generation), exp.UTC().Format(time.RFC3339)}
}

func (s *Server) newSession(st *state, d device) tokens {
	for id, ss := range st.Sessions {
		if ss.DeviceID == d.ID {
			delete(st.Sessions, id)
		}
	}
	ss := &session{ID: randomToken(), DeviceID: d.ID, Thumb: d.Thumb, CreatedAt: time.Now().Unix(), Access: map[string]int64{}}
	ss.RefreshHash = digest(refreshToken(s.config.MasterKey, ss.ID, 0))
	st.Sessions[ss.ID] = ss
	return s.issue(st, ss)
}

func (s *Server) refresh(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("DPoP") == "" {
		s.rejectAuthentication(w, r, "refresh", 120, "invalid_device_proof")
		return
	}
	var c struct {
		SessionID    string `json:"sessionId"`
		DeviceID     string `json:"deviceId"`
		RefreshToken string `json:"refreshToken"`
		RotationID   string `json:"rotationId"`
	}
	if !decode(w, r, &c) {
		return
	}
	if len(c.RotationID) < 16 || len(c.RotationID) > 128 {
		reject(w, 400, "invalid_rotation_id")
		return
	}
	known := false
	s.store.inspect(func(st state) {
		ss := st.Sessions[c.SessionID]
		hash := digest(c.RefreshToken)
		known = ss != nil && ss.DeviceID == c.DeviceID && (equal(hash, ss.RefreshHash) || equal(hash, ss.PreviousHash))
	})
	if !known && s.sourceLimited(r, "refresh", 120) {
		reject(w, 429, "rate_limited")
		return
	}
	p, err := verifyProof(r, s.config.PublicURL, "", time.Now())
	if err != nil {
		s.rejectAuthentication(w, r, "refresh", 120, "invalid_device_proof")
		return
	}
	var result tokens
	revoked := false
	err = s.store.update(func(st *state) error {
		ss, exists := st.Sessions[c.SessionID]
		if !exists || ss.DeviceID != c.DeviceID || ss.Thumb != p.Thumb || !trustedConsoleState(st, p.Thumb) {
			return errInvalidSession
		}
		if err := consumeProof(st, p, time.Now()); err != nil {
			return err
		}
		if !s.allow("refresh:"+ss.ID, 120, time.Minute) {
			return errRateLimited
		}
		hash := digest(c.RefreshToken)
		if equal(hash, ss.RefreshHash) {
			ss.PreviousHash = ss.RefreshHash
			ss.RotationID = c.RotationID
			ss.Generation++
			ss.RefreshHash = digest(refreshToken(s.config.MasterKey, ss.ID, ss.Generation))
		} else if !(equal(hash, ss.PreviousHash) && equal(c.RotationID, ss.RotationID)) {
			delete(st.Sessions, ss.ID)
			revoked = true
			return nil
		}
		// Same rotation ID can recover a response lost in transit, with a fresh DPoP JTI.
		if len(ss.Access) >= 32 {
			ss.Access = map[string]int64{}
		}
		result = s.issue(st, ss)
		return nil
	})
	if errors.Is(err, errRateLimited) {
		reject(w, 429, "rate_limited")
		return
	}
	if errors.Is(err, errProofReplay) {
		s.rejectAuthentication(w, r, "refresh", 120, "invalid_device_proof")
		return
	}
	if err != nil && !errors.Is(err, errInvalidSession) {
		reject(w, 503, "storage_unavailable")
		return
	}
	if err != nil || revoked {
		s.rejectAuthentication(w, r, "refresh", 120, "session_revoked")
		return
	}
	respond(w, 200, result)
}

func (s *Server) authorized(w http.ResponseWriter, r *http.Request) (string, bool) {
	auth := strings.SplitN(r.Header.Get("Authorization"), " ", 2)
	if len(auth) != 2 || auth[0] != "DPoP" || len(auth[1]) > 256 {
		s.rejectAuthentication(w, r, "api", 600, "invalid_session")
		return "", false
	}
	token := auth[1]
	parts := strings.Split(token, ".")
	if len(parts) != 2 {
		s.rejectAuthentication(w, r, "api", 600, "invalid_session")
		return "", false
	}
	known := false
	s.store.inspect(func(st state) {
		ss := st.Sessions[parts[0]]
		known = ss != nil && ss.DeviceID == r.Header.Get("X-Hako-Device") && ss.Access[digest(token)] > time.Now().Unix()
	})
	if !known {
		s.rejectAuthentication(w, r, "api", 600, "invalid_session")
		return "", false
	}
	p, err := verifyProof(r, s.config.PublicURL, token, time.Now())
	if err == nil {
		err = s.store.update(func(st *state) error {
			ss, exists := st.Sessions[parts[0]]
			if !exists || ss.DeviceID != r.Header.Get("X-Hako-Device") || ss.Thumb != p.Thumb || !trustedConsoleState(st, p.Thumb) || ss.Access[digest(token)] <= time.Now().Unix() {
				return errors.New("invalid_session")
			}
			if err := consumeProof(st, p, time.Now()); err != nil {
				return err
			}
			if !s.allow("api:"+ss.ID, 600, time.Minute) {
				return errRateLimited
			}
			return nil
		})
	}
	if errors.Is(err, errRateLimited) {
		reject(w, 429, "rate_limited")
		return "", false
	}
	if err != nil {
		s.rejectAuthentication(w, r, "api", 600, "invalid_session_or_proof")
		return "", false
	}
	return parts[0], true
}

func (s *Server) currentSession(w http.ResponseWriter, r *http.Request) {
	id, ok := s.authorized(w, r)
	if !ok {
		return
	}
	respond(w, 200, map[string]string{"sessionId": id})
}
func (s *Server) logout(w http.ResponseWriter, r *http.Request) {
	id, ok := s.authorized(w, r)
	if !ok {
		return
	}
	if err := s.store.update(func(st *state) error { delete(st.Sessions, id); return nil }); err != nil {
		reject(w, 500, "storage_error")
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}

type sessionSummary struct {
	ID          string `json:"id"`
	Type        string `json:"type"`
	DeviceID    string `json:"deviceId,omitempty"`
	Browser     string `json:"browser,omitempty"`
	Application string `json:"application,omitempty"`
	Origin      string `json:"origin,omitempty"`
	CreatedAt   string `json:"createdAt"`
	LastUsedAt  string `json:"lastUsedAt,omitempty"`
	Current     bool   `json:"current"`
}

func (s *Server) sessions(w http.ResponseWriter, r *http.Request) {
	id, ok := s.authorized(w, r)
	if !ok {
		return
	}
	items := []sessionSummary{}
	s.store.inspect(func(st state) {
		for _, ss := range st.Sessions {
			items = append(items, sessionSummary{ID: ss.ID, Type: "console", DeviceID: ss.DeviceID, CreatedAt: time.Unix(ss.CreatedAt, 0).UTC().Format(time.RFC3339), Current: ss.ID == id})
		}
	})
	s.adminMu.Lock()
	for key, ss := range s.adminSessions {
		if adminExpired(ss, time.Now()) || !s.validAdminApprover(ss.ApproverSessionID, ss.ApproverThumb) {
			delete(s.adminSessions, key)
			continue
		}
		kind := "web"
		if ss.ClientID != "" {
			if c, ok := s.authClient(ss.ClientID); !ok || c.SecretHash != ss.ClientKeyHash {
				delete(s.adminSessions, key)
				continue
			}
			kind = "application"
		}
		// A native authorization is listed once as its revocable consent group,
		// including when no exchanged backend session exists or survives expiry.
		if ss.NativeConsentID != "" {
			continue
		}
		items = append(items, sessionSummary{ID: ss.ID, Type: kind, Application: ss.ClientName, Origin: ss.ClientOrigin, Browser: ss.Browser, CreatedAt: ss.Created.UTC().Format(time.RFC3339), LastUsedAt: ss.LastUsed.UTC().Format(time.RFC3339)})
	}
	if s.nativeApps != nil {
		s.cleanupNativeAppLogins(time.Now())
		for _, consent := range s.nativeApps.consents {
			client, _ := s.authClient(consent.ClientID)
			items = append(items, sessionSummary{ID: consent.ID, Type: "application", Application: client.Name,
				Origin: client.Origin, Browser: "Hako iOS 自动登录授权", CreatedAt: consent.Created.UTC().Format(time.RFC3339),
				LastUsedAt: consent.LastUsed.UTC().Format(time.RFC3339)})
		}
	}
	if s.oidc != nil {
		s.cleanupOIDCLocked(time.Now())
		for _, g := range s.oidc.codes {
			if s.validOIDCGrant(g) {
				c, _ := s.authClient(g.Auth.ClientID)
				items = append(items, sessionSummary{ID: g.ID, Type: "application", Application: c.Name + " (OIDC 待兑换)", Origin: c.Origin, Browser: g.Browser, CreatedAt: g.Created.UTC().Format(time.RFC3339), LastUsedAt: g.Created.UTC().Format(time.RFC3339)})
			}
		}
		for _, g := range s.oidc.access {
			if s.validOIDCGrant(g) {
				c, _ := s.authClient(g.Auth.ClientID)
				items = append(items, sessionSummary{ID: g.ID, Type: "application", Application: c.Name + " (OIDC)", Origin: c.Origin, Browser: g.Browser, CreatedAt: g.Created.UTC().Format(time.RFC3339), LastUsedAt: g.Created.UTC().Format(time.RFC3339)})
			}
		}
	}
	s.adminMu.Unlock()
	sort.Slice(items, func(i, j int) bool {
		if items[i].Current != items[j].Current {
			return items[i].Current
		}
		if items[i].CreatedAt != items[j].CreatedAt {
			return items[i].CreatedAt > items[j].CreatedAt
		}
		return items[i].ID < items[j].ID
	})
	respond(w, 200, map[string]any{"sessions": items})
}

func (s *Server) revokeWebSession(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	s.adminMu.Lock()
	s.revokeNativeConsent(r.PathValue("id"))
	if s.oidc != nil {
		for key, g := range s.oidc.access {
			if g.ID == r.PathValue("id") {
				delete(s.oidc.access, key)
			}
		}
		for key, g := range s.oidc.codes {
			if g.ID == r.PathValue("id") {
				delete(s.oidc.codes, key)
			}
		}
	}
	for key, ss := range s.adminSessions {
		if ss.ID == r.PathValue("id") {
			s.revokeNativeConsent(ss.NativeConsentID)
			delete(s.adminSessions, key)
			break
		}
	}
	s.adminMu.Unlock()
	respond(w, 200, map[string]bool{"ok": true})
}

// RevokeConsoles is an operator recovery action; agent keys and owner identity remain intact.
func RevokeConsoles(database string, key []byte) error {
	st, err := openStore(database, key)
	if err != nil {
		return err
	}
	defer st.db.Close()
	return st.update(func(v *state) error {
		if st.empty {
			v.Registry = &Registry{}
		}
		v.Sessions = map[string]*session{}
		return nil
	})
}
