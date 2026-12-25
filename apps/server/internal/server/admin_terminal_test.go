package server

import (
	"crypto/tls"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"hako/server/internal/agent"
)

func browserTerminal(a *adminClient, origin, csrf string) (*websocket.Conn, *http.Response, error) {
	headers := http.Header{"Origin": []string{origin}}
	if a.cookie != nil {
		headers.Set("Cookie", a.cookie.String())
	}
	dialer := websocket.Dialer{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	ws, response, err := dialer.Dial("ws"+strings.TrimPrefix(a.f.http.URL, "http")+"/consilium/api/agents/PC/terminal", headers)
	if err == nil {
		err = ws.WriteJSON(map[string]string{"csrfToken": csrf})
	}
	return ws, response, err
}

func TestBrowserTerminalAuthenticationAndOpaqueTransport(t *testing.T) {
	f := newFixture(t, true)
	a := loginAdmin(f)
	for _, sample := range []struct {
		cookie bool
		origin string
		status int
	}{
		{false, f.http.URL, 401}, {true, "", 403}, {true, "https://untrusted.invalid", 403},
	} {
		client := *a
		if !sample.cookie {
			client.cookie = nil
		}
		ws, response, err := browserTerminal(&client, sample.origin, a.csrf)
		if err == nil || response == nil || response.StatusCode != sample.status {
			if ws != nil {
				ws.Close()
			}
			t.Fatalf("browser authentication accepted: cookie=%v status=%v", sample.cookie, response)
		}
		response.Body.Close()
	}
	peer := f.connectAgentFeatures("PC", false, true)
	bad, _, err := browserTerminal(a, f.http.URL, "wrong")
	if err != nil {
		t.Fatal(err)
	}
	_ = bad.SetReadDeadline(time.Now().Add(5 * time.Second))
	_, _, err = bad.ReadMessage()
	bad.Close()
	if !websocket.IsCloseError(err, websocket.ClosePolicyViolation) {
		t.Fatalf("missing CSRF rejection: %v", err)
	}
	first, _, err := browserTerminal(a, f.http.URL, a.csrf)
	if err != nil {
		t.Fatal(err)
	}
	defer first.Close()
	readTerminalMessage(t, first, websocket.TextMessage, []byte("terminal_transport_ready"))
	opening := readAgentFrame[agent.SSHFrame](t, peer)
	payload := []byte(`{"host":42,"password":false,"future":{"unknown":true}}`)
	if first.WriteMessage(websocket.TextMessage, payload) != nil {
		t.Fatal("browser write failed")
	}
	frame := readAgentFrame[agent.SSHFrame](t, peer)
	if frame.ID != opening.ID || frame.Kind != websocket.TextMessage || string(frame.Data) != string(payload) {
		t.Fatal("browser terminal interpreted SSH payload")
	}
	native, _, err := dialConsoleAgentSocket(f, "/ws/console/agents/terminal/PC", true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer native.Close()
	readTerminalMessage(t, native, websocket.TextMessage, []byte("terminal_transport_ready"))
	nativeOpen := readAgentFrame[agent.SSHFrame](t, peer)
	if !opening.WebAdmin || !nativeOpen.WebAdmin {
		t.Fatal("authenticated browser and trusted native terminals must both permit a local shell")
	}
	writeAgentFrame(t, peer, agent.SSHFrame{Type: "ssh_data", ID: opening.ID, Kind: websocket.BinaryMessage, Data: []byte("browser\x1b[31m")})
	readTerminalMessage(t, first, websocket.BinaryMessage, []byte("browser\x1b[31m"))
	first.Close()
	if closing := readAgentFrame[agent.SSHFrame](t, peer); closing.Type != "ssh_close" || closing.ID != opening.ID {
		t.Fatal("browser close affected native terminal")
	}
	if native.WriteMessage(websocket.BinaryMessage, []byte("pwd\r")) != nil {
		t.Fatal("native terminal disconnected")
	}
	if frame := readAgentFrame[agent.SSHFrame](t, peer); frame.ID != nativeOpen.ID || string(frame.Data) != "pwd\r" {
		t.Fatal("native input lost")
	}
}

func TestBrowserTerminalSessionRevocationAndSharedLimit(t *testing.T) {
	f := newFixture(t, true)
	a := loginAdmin(f)
	peer := f.connectAgentFeatures("PC", false, true)
	var sessions []*websocket.Conn
	for i := 0; i < agent.MaxSSHSessions; i++ {
		ws, _, err := browserTerminal(a, f.http.URL, a.csrf)
		if err != nil {
			t.Fatal(err)
		}
		defer ws.Close()
		sessions = append(sessions, ws)
		readTerminalMessage(t, ws, websocket.TextMessage, []byte("terminal_transport_ready"))
		readAgentFrame[agent.SSHFrame](t, peer)
	}
	blocked, _, err := dialConsoleAgentSocket(f, "/ws/console/agents/terminal/PC", true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer blocked.Close()
	readTerminalMessage(t, blocked, websocket.TextMessage, []byte("ssh_busy"))
	// Input, unlike output/heartbeat, counts as administrator activity.
	f.s.adminMu.Lock()
	key := digest(a.cookie.Value)
	ss := f.s.adminSessions[key]
	ss.LastUsed = time.Now().Add(-20 * time.Minute)
	f.s.adminSessions[key] = ss
	f.s.adminMu.Unlock()
	sessions[0].WriteMessage(websocket.BinaryMessage, []byte("a"))
	readAgentFrame[agent.SSHFrame](t, peer)
	deadline := time.Now().Add(5 * time.Second)
	for {
		f.s.adminMu.Lock()
		touched := time.Since(f.s.adminSessions[key].LastUsed) < time.Minute
		f.s.adminMu.Unlock()
		if touched {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("terminal input did not refresh idle session")
		}
		time.Sleep(time.Millisecond)
	}
	a.call("POST", "logout", nil, 200)
	sessions[0].WriteMessage(websocket.BinaryMessage, []byte("not forwarded"))
	_ = sessions[0].SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, _, err := sessions[0].ReadMessage(); err == nil {
		t.Fatal("revoked browser session remained active")
	}
	if frame := readAgentFrame[agent.SSHFrame](t, peer); frame.Type != "ssh_close" {
		t.Fatal("revoked session forwarded input")
	}
}
