package server

import (
	"crypto/rand"
	"embed"
	"mime"
	"net/http"
	"net/url"
	"path"
	"strings"
	"time"

	"hako/server/internal/agent"
)

//go:embed web/*
var adminFiles embed.FS

type adminSession struct {
	ClientID, ClientName, ClientOrigin string
	ClientKeyHash                      string
	NativeConsentID                    string
	ID, Browser                        string
	CSRF                               string
	Created, LastUsed                  time.Time
	ApproverSessionID, ApproverThumb   string
}

func (s *Server) adminRoutes() {
	s.mux.HandleFunc("GET /consilium", func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/consilium/", http.StatusSeeOther) })
	pages := map[string]string{"/consilium/": "index.html", "/consilium/agents": "index.html", "/consilium/applications": "index.html", "/consilium/system": "index.html", "/consilium/notifications": "index.html", "/consilium/notifications/overview": "index.html", "/consilium/notifications/channels": "index.html", "/consilium/notifications/bots": "index.html", "/consilium/notifications/messages": "index.html", "/consilium/notifications/webhooks": "index.html", "/consilium/notifications/settings": "index.html", "/consilium/app.js": "app.js", "/consilium/applications.js": "applications.js", "/consilium/style.css": "style.css", "/consilium/sora-logo.svg": "sora-logo.svg",
		"/consilium/investment": "index.html", "/consilium/investment.js": "investment.js",
		"/consilium/workshop": "index.html", "/consilium/workshop.js": "workshop.js", "/consilium/workshop.css": "workshop.css", "/consilium/workshop-commands.js": "workshop-commands.js", "/consilium/workshop-connection.js": "workshop-connection.js"}
	for view := range investmentAdminTables {
		pages["/consilium/investment/"+view] = "index.html"
	}
	for _, file := range []string{"terminal.js", "session-dock.js", "terminal-connection.js", "terminal.css", "terminal-xterm.js", "terminal-xterm.css", "terminal-fit.js", "terminal-vendor-LICENSE.txt"} {
		pages["/consilium/"+file] = file
	}
	pages["/consilium/system/data"] = "index.html"
	pages["/consilium/agents/overview"] = "index.html"
	pages["/consilium/agents/terminal"] = "index.html"
	pages["/consilium/agents/files"] = "index.html"
	pages["/consilium/device-files.js"] = "device-files.js"
	pages["/consilium/device-files.css"] = "device-files.css"
	pages["/consilium/system-data.js"] = "system-data.js"
	pages["/consilium/system-data.css"] = "system-data.css"
	pages["/consilium/marked.js"] = "marked.js"
	pages["/consilium/workshop-markdown.js"] = "workshop-markdown.js"
	pages["/consilium/workshop-image-markup.js"] = "workshop-image-markup.js"
	for _, file := range []string{"workshop-diagrams.js", "mermaid.js", "mermaid-LICENSE.txt"} {
		pages["/consilium/"+file] = file
	}
	pages["/consilium/workshop-prototype.js"] = "workshop-prototype.js"
	pages["/consilium/workshop-prototype-frame.html"] = "workshop-prototype-frame.html"
	for _, file := range []string{"connection-backup.js", "connection-backup-worker.js", "connection-backup-argon.js", "connection-backup-LICENSE.txt"} {
		pages["/consilium/"+file] = file
	}
	for route, file := range pages {
		s.mux.HandleFunc("GET "+route, func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != route {
				http.NotFound(w, r)
				return
			}
			adminHeaders(w)
			if file == "workshop-prototype-frame.html" {
				// The preview can run inline interactions but never shares the app's origin,
				// even when opened directly instead of inside its sandboxed iframe.
				w.Header().Set("Content-Security-Policy", "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'self'")
				w.Header().Set("X-Frame-Options", "SAMEORIGIN")
			}
			if file == "connection-backup-worker.js" {
				w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'")
			}
			if file == "index.html" {
				// xterm's DOM renderer generates font/theme styles at runtime.
				policy := strings.Replace(w.Header().Get("Content-Security-Policy"), "style-src 'self'", "style-src 'self' 'unsafe-inline'", 1)
				endpoint, _ := url.Parse(s.config.PublicURL)
				if endpoint.Scheme == "https" {
					endpoint.Scheme = "wss"
				} else {
					endpoint.Scheme = "ws"
				}
				// Every entry route serves the same SPA and must allow its workspaces.
				policy = strings.Replace(policy, "connect-src 'self'", "connect-src 'self' https: "+endpoint.String(), 1)
				policy = strings.Replace(policy, "img-src 'self'", "img-src 'self' blob: data:", 1)
				w.Header().Set("Content-Security-Policy", policy+"; frame-src 'self' blob:; worker-src 'self'")
			}
			data, _ := adminFiles.ReadFile("web/" + file)
			w.Header().Set("Content-Type", map[string]string{".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8", ".svg": "image/svg+xml", ".txt": "text/plain; charset=utf-8"}[path.Ext(file)])
			_, _ = w.Write(data)
		})
	}
	s.qrLoginRoutes()
	s.connectionBackupRoutes()
	s.workshopAdminRoutes()
	s.applicationManagementRoutes()
	s.mux.HandleFunc("GET /consilium/api/investment/{view}", s.admin(s.adminInvestment))
	s.mux.HandleFunc("GET /consilium/api/system/databases", s.admin(s.adminDatabaseSchemas))
	s.mux.HandleFunc("POST /consilium/api/system/databases/{database}/query", s.admin(s.adminDatabaseQuery))
	s.mux.HandleFunc("GET /consilium/api/session", s.admin(s.adminCurrent))
	s.mux.HandleFunc("POST /consilium/api/logout", s.admin(s.adminLogout))
	s.mux.HandleFunc("GET /consilium/api/agents", s.admin(s.adminAgents))
	s.mux.HandleFunc("GET /consilium/api/agents/{id}/terminal", s.admin(s.adminTerminal))
	s.mux.HandleFunc("POST /consilium/api/agents", s.admin(s.registerAgent))
	s.mux.HandleFunc("DELETE /consilium/api/agents/{id}", s.admin(s.adminDeleteAgent))
	s.mux.HandleFunc("POST /consilium/api/agents/{id}/requests", s.admin(s.forwardAgentRequest))
	s.mux.HandleFunc("POST /consilium/api/agents/{id}/modules/open", s.admin(func(w http.ResponseWriter, r *http.Request) {
		var request agent.Request
		if decode(w, r, &request) {
			s.callAgentModule(r.Context(), r.PathValue("id"), request).writeHTTP(w)
		}
	}))
}

func adminHeaders(w http.ResponseWriter) {
	w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Referrer-Policy", "no-referrer")
}
func (s *Server) adminCookieName() string {
	if strings.HasPrefix(s.config.PublicURL, "https://") {
		return "__Host-hako_admin"
	}
	return "hako_admin"
}
func (s *Server) adminCookie(w http.ResponseWriter, value string, maxAge int) {
	http.SetCookie(w, &http.Cookie{Name: s.adminCookieName(), Value: value, Path: "/", Secure: strings.HasPrefix(s.config.PublicURL, "https://"), HttpOnly: true, SameSite: http.SameSiteStrictMode, MaxAge: maxAge})
}
func (s *Server) adminOrigin(w http.ResponseWriter, r *http.Request, mutation bool) bool {
	adminHeaders(w)
	u, _ := url.Parse(s.config.PublicURL)
	if !sameAdminHost(r.Host, u) || r.Header.Get("Sec-Fetch-Site") == "cross-site" || (r.Header.Get("Origin") != "" && r.Header.Get("Origin") != s.config.PublicURL) || (mutation && r.Header.Get("Origin") != s.config.PublicURL) {
		reject(w, 403, "invalid_origin")
		return false
	}
	if !s.hasAdminConsole() {
		reject(w, 503, "admin_not_configured")
		return false
	}
	if mutation && r.Method != "DELETE" {
		media, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
		if media != "application/json" {
			reject(w, 415, "json_required")
			return false
		}
	}
	return true
}

// Proxies can preserve an explicit default port or domain capitalization in
// Host. Compare the authority without trusting any forwarded host headers.
func sameAdminHost(host string, public *url.URL) bool {
	u, err := url.Parse("//" + host)
	if err != nil || u.Host == "" || u.User != nil || u.Path != "" || u.ForceQuery || u.RawQuery != "" || u.Fragment != "" || strings.ContainsAny(host, "\\#") || strings.HasSuffix(host, ":") {
		return false
	}
	port := func(value *url.URL) string {
		if value.Port() != "" {
			return value.Port()
		}
		if public.Scheme == "https" {
			return "443"
		}
		return "80"
	}
	return strings.EqualFold(u.Hostname(), public.Hostname()) && port(u) == port(public)
}
func adminExpired(ss adminSession, now time.Time) bool {
	return now.Sub(ss.Created) >= 12*time.Hour || now.Sub(ss.LastUsed) >= 30*time.Minute
}
func (s *Server) admin(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		mutation := r.Method != "GET"
		if !s.adminOrigin(w, r, mutation) {
			return
		}
		cookie, err := r.Cookie(s.adminCookieName())
		if err != nil {
			s.rejectAuthentication(w, r, "admin-api", 600, "admin_login_required")
			return
		}
		s.adminMu.Lock()
		id := digest(cookie.Value)
		ss, ok := s.adminSessions[id]
		if !ok || ss.ClientID != "" || adminExpired(ss, time.Now()) || !s.validAdminApprover(ss.ApproverSessionID, ss.ApproverThumb) {
			delete(s.adminSessions, id)
			s.adminMu.Unlock()
			s.adminCookie(w, "", -1)
			s.rejectAuthentication(w, r, "admin-api", 600, "admin_login_required")
			return
		}
		if mutation && !equal(ss.CSRF, r.Header.Get("X-CSRF-Token")) {
			s.adminMu.Unlock()
			reject(w, 403, "invalid_csrf")
			return
		}
		if !s.allow("admin-api:"+id, 600, time.Minute) {
			s.adminMu.Unlock()
			reject(w, 429, "rate_limited")
			return
		}
		// Passive polling does not extend an idle administrator's session.
		passiveWorkshop := r.URL.Path == "/consilium/api/workshop/calls" && r.Header.Get("X-Hako-Passive") == "1"
		passiveSession := r.Method == http.MethodGet && r.URL.Path == "/consilium/api/session" && r.Header.Get("X-Hako-Passive") == "1"
		if !passiveWorkshop && !passiveSession && (r.Method != http.MethodGet || (r.URL.Path != "/consilium/api/agents" && !strings.HasPrefix(r.URL.Path, "/consilium/api/notifications/") && !strings.HasPrefix(r.URL.Path, "/consilium/api/workshop/"))) {
			ss.LastUsed = time.Now()
			s.adminSessions[id] = ss
		}
		s.adminMu.Unlock()
		next(w, r)
	}
}
func (s *Server) adminCurrent(w http.ResponseWriter, r *http.Request) {
	c, _ := r.Cookie(s.adminCookieName())
	s.adminMu.Lock()
	ss := s.adminSessions[digest(c.Value)]
	s.adminMu.Unlock()
	respond(w, 200, map[string]string{"csrfToken": ss.CSRF, "username": s.config.Username})
}
func (s *Server) adminLogout(w http.ResponseWriter, r *http.Request) {
	c, _ := r.Cookie(s.adminCookieName())
	s.adminMu.Lock()
	delete(s.adminSessions, digest(c.Value))
	s.adminMu.Unlock()
	s.adminCookie(w, "", -1)
	respond(w, 200, map[string]bool{"ok": true})
}
func (s *Server) adminAgents(w http.ResponseWriter, r *http.Request) {
	respond(w, 200, map[string]any{"agents": s.agentItems(true), "updatedAt": time.Now().UTC().Format(time.RFC3339)})
}
func registryError(w http.ResponseWriter, err error) {
	respond(w, 400, map[string]string{"error": "invalid_public_key_or_device", "message": err.Error()})
}

type agentRegistration struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	PublicKeyPEM string `json:"publicKeyPem"`
}

// Each entry point authenticates before sharing registry validation and persistence.
func (s *Server) registerAgent(w http.ResponseWriter, r *http.Request) {
	var request agentRegistration
	if !decode(w, r, &request) {
		return
	}
	s.saveAgentRegistration(request).writeHTTP(w)
}

func (s *Server) saveAgentRegistration(request agentRegistration) agentAPIReply {
	s.registryMu.Lock()
	defer s.registryMu.Unlock()
	old := s.registry.Load()
	if request.ID == "" {
		used := make(map[string]bool, len(old.Agents))
		for _, agent := range old.Agents {
			used[agent.ID] = true
		}
		var err error
		request.ID, err = allocateAgentID(used, rand.Reader)
		if err != nil {
			return agentAPIFailure(503, "device_id_unavailable")
		}
	}
	a, err := parseAgent(AgentConfig{ID: request.ID, Name: request.Name, PublicKeyPEM: request.PublicKeyPEM}, false)
	if err != nil {
		return agentAPIReply{400, map[string]string{"error": "invalid_public_key_or_device", "message": err.Error()}}
	}
	for _, v := range old.Agents {
		if v.ID == a.ID || v.keyID == a.keyID {
			return agentAPIFailure(409, "duplicate_agent")
		}
	}
	next, err := loadRegistry(append(append([]AgentConfig{}, old.Agents...), a), old.Consoles, false)
	if err != nil {
		return agentAPIReply{400, map[string]string{"error": "invalid_public_key_or_device", "message": err.Error()}}
	}
	if err = s.saveRegistry(next); err != nil {
		return agentAPIFailure(503, "storage_unavailable")
	}
	return agentAPIReply{201, map[string]string{"id": a.ID, "keyId": a.keyID}}
}
func (s *Server) adminDeleteAgent(w http.ResponseWriter, r *http.Request) {
	s.registryMu.Lock()
	defer s.registryMu.Unlock()
	old := s.registry.Load()
	agents := []AgentConfig{}
	for _, a := range old.Agents {
		if a.ID != r.PathValue("id") {
			agents = append(agents, a)
		}
	}
	if len(agents) == len(old.Agents) {
		reject(w, 404, "agent_not_found")
		return
	}
	next, err := loadRegistry(agents, old.Consoles, false)
	if err != nil {
		registryError(w, err)
		return
	}
	if err = s.saveRegistry(next); err != nil {
		reject(w, 503, "storage_unavailable")
		return
	}
	s.agentHub.Remove(r.PathValue("id"))
	s.workshopHub.Remove(r.PathValue("id"))
	s.commandHub.Remove(r.PathValue("id"))
	respond(w, 200, map[string]bool{"ok": true})
}
