package server

import (
	"net/http"
	"time"

	"github.com/gorilla/websocket"
)

// Browser terminals use the existing administrator cookie. The first frame
// proves possession of the session CSRF token before any Agent channel opens.
// SSH payloads then share the native client's opaque multiplexed transport.
func (s *Server) adminTerminal(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Origin") != s.config.PublicURL || r.URL.RawQuery != "" {
		reject(w, http.StatusForbidden, "invalid_origin")
		return
	}
	cookie, _ := r.Cookie(s.adminCookieName())
	id := digest(cookie.Value)
	valid := func() bool {
		s.adminMu.Lock()
		defer s.adminMu.Unlock()
		ss, ok := s.adminSessions[id]
		return ok && ss.ClientID == "" && !adminExpired(ss, time.Now()) && s.validAdminApprover(ss.ApproverSessionID, ss.ApproverThumb)
	}
	upgrader := websocket.Upgrader{HandshakeTimeout: 5 * time.Second, CheckOrigin: func(r *http.Request) bool {
		return r.Header.Get("Origin") == s.config.PublicURL
	}}
	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer ws.Close()
	ws.SetReadLimit(4096)
	_ = ws.SetReadDeadline(time.Now().Add(5 * time.Second))
	var hello struct {
		CSRFToken string `json:"csrfToken"`
	}
	if ws.ReadJSON(&hello) != nil || !valid() {
		return
	}
	s.adminMu.Lock()
	csrf := s.adminSessions[id].CSRF
	s.adminMu.Unlock()
	if csrf == "" || !equal(csrf, hello.CSRFToken) {
		_ = ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.ClosePolicyViolation, "invalid_csrf"), time.Now().Add(time.Second))
		return
	}
	s.streamSSH(r.Context(), r.PathValue("id"), ws, true, valid, func() {
		// Only actual client input extends idle lifetime, never terminal output
		// or transport pings. Revalidation continues throughout the connection.
		s.adminMu.Lock()
		defer s.adminMu.Unlock()
		if ss, ok := s.adminSessions[id]; ok && !adminExpired(ss, time.Now()) {
			ss.LastUsed = time.Now()
			s.adminSessions[id] = ss
		}
	})
}
