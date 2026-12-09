package server

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"hako/server/internal/workshop"
)

func rateRequest(f *fixture, method, path, ip string, headers http.Header, body string) *httptest.ResponseRecorder {
	f.t.Helper()
	r := httptest.NewRequest(method, f.s.config.PublicURL+path, strings.NewReader(body))
	r.RemoteAddr = ip + ":50000"
	for key, values := range headers {
		r.Header[key] = append([]string{}, values...)
	}
	w := httptest.NewRecorder()
	f.s.ServeHTTP(w, r)
	return w
}

func TestRateLimitAnonymousTrafficCannotBlockAuthenticatedRequests(t *testing.T) {
	for _, tc := range []struct {
		name, method, path string
		count              int
	}{
		{"api", "GET", "/api/v1/auth/session", 600},
		{"refresh", "POST", "/api/v1/auth/refresh", 120},
		{"admin", "GET", "/consilium/api/session", 600},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newFixture(t, true)
			a := loginAdmin(f)
			// The attacker shares the valid client's IP, as with NAT or a proxy.
			for i := 0; i <= tc.count; i++ {
				w := rateRequest(f, tc.method, tc.path, "127.0.0.1", nil, "")
				want := http.StatusUnauthorized
				if i == tc.count {
					want = http.StatusTooManyRequests
				}
				if w.Code != want {
					t.Fatalf("anonymous attempt %d: %d, want %d", i, w.Code, want)
				}
			}
			if status, _ := f.call("GET", "/api/v1/auth/session", nil, f.tokens.AccessToken); status != 200 {
				t.Fatalf("valid session blocked: %d", status)
			}
			status, _ := f.call("POST", "/api/v1/auth/refresh", map[string]string{
				"sessionId": f.tokens.SessionID, "deviceId": f.deviceID, "refreshToken": f.tokens.RefreshToken, "rotationId": randomToken(),
			}, "")
			if status != 200 {
				t.Fatalf("valid refresh blocked: %d", status)
			}
			a.call("GET", "session", nil, 200)
		})
	}
}

func TestRateLimitSessionBudgetsStillEnforcedAndIndependent(t *testing.T) {
	f := newFixture(t, true)
	a, b := loginAdmin(f), loginAdmin(f)
	for i := 0; i < 600; i++ {
		if !f.s.allow("admin-api:"+digest(a.cookie.Value), 600, time.Minute) {
			t.Fatal("unexpected admin quota")
		}
	}
	a.call("GET", "session", nil, 429)
	b.call("GET", "session", nil, 200)
	for i := 0; i < 600; i++ {
		// Approval calls already used some of this session's API budget.
		f.s.allow("api:"+f.tokens.SessionID, 600, time.Minute)
	}
	if status, _ := f.call("GET", "/api/v1/auth/session", nil, f.tokens.AccessToken); status != 429 {
		t.Fatalf("API quota not enforced: %d", status)
	}
	// A separately registered device has a real independent session, even on the same IP.
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	second, err := parseConsole(ConsoleConfig{Name: "Other device", PublicKeyPEM: publicPEM(t, &key.PublicKey)}, false)
	if err != nil {
		t.Fatal(err)
	}
	next, err := loadRegistry(f.s.registry.Load().Agents, append(append([]ConsoleConfig{}, f.s.registry.Load().Consoles...), second), false)
	if err != nil {
		t.Fatal(err)
	}
	if err := f.s.saveRegistry(next); err != nil {
		t.Fatal(err)
	}
	other := *f
	other.key, other.deviceID, other.tokens = key, second.thumb, tokens{}
	ensureConsoleLogin(&other)
	if status, _ := other.call("GET", "/api/v1/auth/session", nil, other.tokens.AccessToken); status != 200 {
		t.Fatalf("other device blocked: %d", status)
	}
	// Refresh has its own session budget and is still usable when API calls are full.
	status, _ := f.call("POST", "/api/v1/auth/refresh", map[string]string{
		"sessionId": f.tokens.SessionID, "deviceId": f.deviceID, "refreshToken": f.tokens.RefreshToken, "rotationId": randomToken(),
	}, "")
	if status != 200 {
		t.Fatalf("API quota prevented refresh: %d", status)
	}
	for i := 0; i < 120; i++ {
		f.s.allow("refresh:"+f.tokens.SessionID, 120, time.Minute)
	}
	status, _ = f.call("POST", "/api/v1/auth/refresh", map[string]string{
		"sessionId": f.tokens.SessionID, "deviceId": f.deviceID, "refreshToken": f.tokens.RefreshToken, "rotationId": randomToken(),
	}, "")
	if status != 429 {
		t.Fatalf("refresh quota not enforced: %d", status)
	}
	var exists bool
	f.s.store.inspect(func(st state) { exists = st.Sessions[f.tokens.SessionID] != nil })
	if !exists {
		t.Fatal("rate-limited refresh revoked the session")
	}
}

func TestRateLimitForgedProofCannotConsumeClaimedSessionBudget(t *testing.T) {
	f := newFixture(t, true)
	refresh := map[string]string{"sessionId": f.tokens.SessionID, "deviceId": f.deviceID, "refreshToken": f.tokens.RefreshToken, "rotationId": randomToken()}
	body, err := json.Marshal(refresh)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		path, method, body string
		attempts           int
	}{
		{"/api/v1/auth/session", "GET", "", 600},
		{"/api/v1/auth/refresh", "POST", string(body), 120},
	} {
		for i := 0; i <= tc.attempts; i++ {
			headers := http.Header{"Authorization": {"DPoP " + f.tokens.AccessToken}, "X-Hako-Device": {f.deviceID}, "DPoP": {"forged.proof.signature"}}
			w := rateRequest(f, tc.method, tc.path, "127.0.0.1", headers, tc.body)
			want := 401
			if i == tc.attempts {
				want = 429
			}
			if w.Code != want {
				t.Fatalf("forged %s response %d, want %d", tc.path, w.Code, want)
			}
		}
	}
	if status, _ := f.call("GET", "/api/v1/auth/session", nil, f.tokens.AccessToken); status != 200 {
		t.Fatalf("forged proof blocked valid session: %d", status)
	}
	if status, _ := f.call("POST", "/api/v1/auth/refresh", refresh, ""); status != 200 {
		t.Fatalf("forged proof blocked valid refresh: %d", status)
	}
}

func TestRateLimitFirstLoginAnonymousSourcesCannotUseOtherDevicesBudget(t *testing.T) {
	f := newFixture(t, false)
	for source := 1; source <= 4; source++ {
		for i := 0; i <= 12; i++ {
			w := rateRequest(f, "POST", "/api/v1/auth/challenge", fmt.Sprintf("198.51.100.%d", source), nil, "")
			want := 401
			if i == 12 {
				want = 429
			}
			if w.Code != want {
				t.Fatalf("anonymous challenge response %d, want %d", w.Code, want)
			}
		}
	}
	ensureConsoleLogin(f)
	for i := 0; i < 30; i++ {
		f.s.allow("auth:"+f.deviceID, 30, time.Minute)
	}
	if status, _ := f.call("POST", "/api/v1/auth/challenge", map[string]string{"username": "owner", "deviceId": f.deviceID}, ""); status != 429 {
		t.Fatalf("device login quota not enforced: %d", status)
	}
}

func TestRateLimitAgentHandshakesAreSourceScoped(t *testing.T) {
	f := newFixture(t, false)
	for _, endpoint := range []string{"/ws/agent", "/ws/workshop/agent", "/ws/workshop/command-agent"} {
		for i := 0; i <= 30; i++ {
			w := rateRequest(f, "GET", endpoint, "198.51.100.7", nil, "")
			want := http.StatusBadRequest
			if i == 30 {
				want = http.StatusTooManyRequests
			}
			if w.Code != want {
				t.Fatalf("%s attempt %d: %d, want %d", endpoint, i, w.Code, want)
			}
		}
	}
	// Real RSA challenge handshakes must still reach the authenticated state.
	f.connectAgent(false)
	connectWorkshop(t, f)
	connectWorkshopRole(t, f, true)
}

func TestRateLimitPublicLoginSourcesRespectTrustedProxies(t *testing.T) {
	f := newFixture(t, false)
	proxies, err := parseTrustedProxies("127.0.0.1")
	if err != nil {
		t.Fatal(err)
	}
	f.s.trustedProxies = proxies
	c, _ := oidcTestClient(f, "oidc-rate")
	for _, tc := range []struct {
		path, method, body string
		maximum, success   int
	}{
		{"/consilium/api/login/requests", "POST", "{}", 8, 201},
		{"/oidc/authorize?" + oidcQuery(c).Encode(), "GET", "", 20, 303},
	} {
		for source := 1; source <= 8; source++ {
			headers := http.Header{"Content-Type": {"application/json"}, "Origin": {f.s.config.PublicURL}, "X-Forwarded-For": {fmt.Sprintf("198.51.100.%d", source)}}
			for i := 0; i < tc.maximum; i++ {
				if w := rateRequest(f, tc.method, tc.path, "127.0.0.1", headers, tc.body); w.Code != tc.success {
					t.Fatalf("source %d request %d: %s = %d", source, i, tc.path, w.Code)
				}
			}
			if w := rateRequest(f, tc.method, tc.path, "127.0.0.1", headers, tc.body); w.Code != 429 {
				t.Fatalf("source quota bypassed: %d", w.Code)
			}
		}
		headers := http.Header{"Content-Type": {"application/json"}, "Origin": {f.s.config.PublicURL}, "X-Forwarded-For": {"203.0.113.9"}}
		if w := rateRequest(f, tc.method, tc.path, "127.0.0.1", headers, tc.body); w.Code != tc.success {
			t.Fatalf("unrelated source blocked: %d", w.Code)
		}
	}
	// An untrusted peer cannot reset its source budget with spoofed forwarding headers.
	for i := 0; i < 9; i++ {
		headers := http.Header{"Content-Type": {"application/json"}, "Origin": {f.s.config.PublicURL}, "X-Forwarded-For": {fmt.Sprintf("203.0.113.%d", i)}}
		want := 201
		if i == 8 {
			want = 429
		}
		if w := rateRequest(f, "POST", "/consilium/api/login/requests", "192.0.2.1", headers, "{}"); w.Code != want {
			t.Fatalf("untrusted proxy source isolation: %d, want %d", w.Code, want)
		}
	}
}

func TestRateLimitApplicationAndOIDCCredentialsHaveIndependentBudgets(t *testing.T) {
	f := newFixture(t, true)
	c, secret := oidcTestClient(f, "rate-client")
	_, code := approvedOIDCCode(f, c)
	for i := 0; i <= 360; i++ {
		w := appCall(f, c, randomToken(), "GET", "/session", "", "", nil)
		want := 401
		if i == 360 {
			want = 429
		}
		if w.Code != want {
			t.Fatalf("invalid application credentials: %d, want %d", w.Code, want)
		}
	}
	startApp(f, c, secret, "login")
	for i := 0; i <= 120; i++ {
		w := oidcRequest(f, "POST", "/oidc/token", tokenForm(c, code).Encode(), nil, c.ID, randomToken(), "")
		want := 401
		if i == 120 {
			want = 429
		}
		if w.Code != want {
			t.Fatalf("invalid OIDC client: %d, want %d", w.Code, want)
		}
	}
	token := oidcAccess(f, exchangeOIDC(f, c, secret, code))
	for i := 0; i <= 240; i++ {
		w := oidcRequest(f, "GET", "/oidc/userinfo", "", nil, "", "", randomToken())
		want := 401
		if i == 240 {
			want = 429
		}
		if w.Code != want {
			t.Fatalf("invalid OIDC access token: %d, want %d", w.Code, want)
		}
	}
	if w := oidcRequest(f, "GET", "/oidc/userinfo", "", nil, "", "", token); w.Code != 200 {
		t.Fatalf("valid OIDC token blocked: %d", w.Code)
	}
	other, otherSecret := oidcTestClient(f, "other-rate-client")
	for i := 0; i < 120; i++ {
		f.s.allow("oidc-token:"+c.ID, 120, time.Minute)
	}
	if w := exchangeOIDC(f, c, secret, randomToken()); w.Code != 429 {
		t.Fatalf("OIDC client quota missing: %d", w.Code)
	}
	if w := exchangeOIDC(f, other, otherSecret, randomToken()); w.Code != 400 {
		t.Fatalf("other OIDC client blocked: %d", w.Code)
	}
}

func TestRateLimitWebSocketCallsShareOnlyTheirOwnSessionQuota(t *testing.T) {
	f := newFixture(t, true)
	console := openConsoleAgentSocket(t, f, "/ws/console/agents")
	workshopClient := openWorkshopClient(t, f, "/ws/workshop/client")
	// Unrelated sessions must not exhaust this client's WebSocket call budgets.
	for i := 0; i < 600; i++ {
		f.s.allow("api:another-session", 600, time.Minute)
		f.s.allow("workshop-api:another-session", 600, time.Minute)
	}
	writeAgentFrame(t, console, consoleAgentCommand{ID: "available", Type: "list"})
	if reply := readAgentFrame[consoleAgentReply](t, console); reply.Status != 200 {
		t.Fatalf("other session blocked console: %d", reply.Status)
	}
	writeAgentFrame(t, workshopClient, workshop.Frame{Kind: "call", ID: "available", ComputerID: "PC", Method: "fixture", Params: []byte("{}")})
	if reply := readAgentFrame[workshop.Frame](t, workshopClient); reply.Error == nil || reply.Error.Code != "computer_offline" {
		t.Fatalf("other session blocked workshop: %+v", reply.Error)
	}
	for i := 0; i < 600; i++ {
		f.s.allow("api:"+f.tokens.SessionID, 600, time.Minute)
		f.s.allow("workshop-api:"+f.tokens.SessionID, 600, time.Minute)
	}
	writeAgentFrame(t, console, consoleAgentCommand{ID: "limited", Type: "list"})
	if reply := readAgentFrame[consoleAgentReply](t, console); reply.Status != 429 {
		t.Fatalf("own console quota ignored: %d", reply.Status)
	}
	writeAgentFrame(t, workshopClient, workshop.Frame{Kind: "call", ID: "limited", ComputerID: "PC", Method: "fixture", Params: []byte("{}")})
	if reply := readAgentFrame[workshop.Frame](t, workshopClient); reply.Error == nil || reply.Error.Code != "workshop_busy" {
		t.Fatalf("own workshop quota ignored: %+v", reply.Error)
	}
}

func TestRateLimitCapacityExpiryAndConcurrentAdmission(t *testing.T) {
	now := time.Now()
	pool := map[string]bucket{}
	for i := 0; i < maximumRateBuckets; i++ {
		allowRateBucket(pool, fmt.Sprint(i), 2, time.Minute, now)
	}
	if !allowRateBucket(pool, "0", 2, time.Minute, now) || allowRateBucket(pool, "0", 2, time.Minute, now) {
		t.Fatal("full map changed existing quota")
	}
	if !allowRateBucket(pool, "new", 2, time.Minute, now) || len(pool) != maximumRateBuckets {
		t.Fatal("capacity blocked a new identity or grew without bound")
	}
	if !allowRateBucket(pool, "new", 2, time.Minute, now.Add(time.Minute)) || len(pool) != 1 {
		t.Fatal("expired quotas were not reclaimed")
	}
	s := &Server{limits: map[string]bucket{}, sourceLimits: map[string]bucket{}}
	r := httptest.NewRequest("GET", "/", nil)
	for i := 0; i <= maximumRateBuckets; i++ {
		s.allowSource(r, fmt.Sprint(i), 1, time.Minute)
	}
	if len(s.sourceLimits) != maximumRateBuckets || len(s.limits) != 0 || !s.allow("authenticated", 1, time.Minute) {
		t.Fatal("anonymous map saturation affected authenticated pool")
	}
	var wg sync.WaitGroup
	accepted := make(chan struct{}, 100)
	for i := 0; i < 100; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if s.allow("concurrent", 10, time.Minute) {
				accepted <- struct{}{}
			}
		}()
	}
	wg.Wait()
	if len(accepted) != 10 {
		t.Fatalf("concurrent quota admitted %d instead of 10", len(accepted))
	}
}
