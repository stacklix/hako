package server

import (
	"bytes"
	"net/http"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"hako/server/internal/agent"
)

func readTerminalMessage(t *testing.T, ws *websocket.Conn, kind int, expected []byte) {
	t.Helper()
	_ = ws.SetReadDeadline(time.Now().Add(5 * time.Second))
	actualKind, data, err := ws.ReadMessage()
	if err != nil || actualKind != kind || !bytes.Equal(data, expected) {
		t.Fatalf("terminal transport mismatch: kind=%d bytes=%d error=%v", actualKind, len(data), err)
	}
}

func TestConsoleSSHIsAuthenticatedOpaqueMultiplexedTransport(t *testing.T) {
	f := newFixture(t, true)
	const path = "/ws/console/agents/terminal/PC"
	if ws, response, err := dialConsoleAgentSocket(f, path, false, ""); err == nil || response == nil || response.StatusCode != http.StatusUnauthorized {
		if ws != nil {
			ws.Close()
		}
		t.Fatal("terminal accepted an unauthenticated request")
	} else {
		response.Body.Close()
	}
	peer := f.connectAgentFeatures("PC", false, true)
	first, _, err := dialConsoleAgentSocket(f, path, true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer first.Close()
	readTerminalMessage(t, first, websocket.TextMessage, []byte("terminal_transport_ready"))
	opening1 := readAgentFrame[agent.SSHFrame](t, peer)
	if !opening1.WebAdmin { t.Fatal("trusted native terminal was not authorized for a local shell") }
	second, _, err := dialConsoleAgentSocket(f, path, true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	readTerminalMessage(t, second, websocket.TextMessage, []byte("terminal_transport_ready"))
	opening2 := readAgentFrame[agent.SSHFrame](t, peer)
	if opening1.Type != "ssh_open" || opening2.Type != "ssh_open" || opening1.ID == "" || opening1.ID == opening2.ID {
		t.Fatal("terminal sessions did not receive independent stream IDs")
	}
	// Deliberately not valid SSH settings: the relay must not interpret business
	// data, including unknown JSON fields, wrong field types or non-JSON text.
	for _, payload := range [][]byte{[]byte(`{"host":42,"password":false,"future":{"x":1}}`), []byte("opaque-device-command")} {
		if first.WriteMessage(websocket.TextMessage, payload) != nil {
			t.Fatal("console write failed")
		}
		frame := readAgentFrame[agent.SSHFrame](t, peer)
		if frame.ID != opening1.ID || frame.Kind != websocket.TextMessage || !bytes.Equal(frame.Data, payload) {
			t.Fatal("terminal business payload was interpreted or routed to another session")
		}
	}
	for _, sample := range []struct {
		target *websocket.Conn
		id     string
		data   []byte
	}{
		{first, opening1.ID, []byte("independent-one\x1b[31m")},
		{second, opening2.ID, []byte("independent-two\r\n")},
	} {
		writeAgentFrame(t, peer, agent.SSHFrame{Type: "ssh_data", ID: sample.id, Kind: websocket.BinaryMessage, Data: sample.data})
		readTerminalMessage(t, sample.target, websocket.BinaryMessage, sample.data)
	}
	offer := []byte(`{"type":"ssh_host_key","fingerprint":"SHA256:opaque-device-value"}`)
	writeAgentFrame(t, peer, agent.SSHFrame{Type: "ssh_data", ID: opening2.ID, Kind: websocket.TextMessage, Data: offer})
	readTerminalMessage(t, second, websocket.TextMessage, offer)
	first.Close()
	closing := readAgentFrame[agent.SSHFrame](t, peer)
	if closing.Type != "ssh_close" || closing.ID != opening1.ID {
		t.Fatal("closing one terminal closed another stream")
	}
	if second.WriteMessage(websocket.BinaryMessage, []byte("pwd\r")) != nil {
		t.Fatal("remaining terminal was disconnected")
	}
	frame := readAgentFrame[agent.SSHFrame](t, peer)
	if frame.ID != opening2.ID || frame.Kind != websocket.BinaryMessage || string(frame.Data) != "pwd\r" {
		t.Fatal("remaining stream lost input")
	}
}

func TestConsoleSSHConcurrentLimitAndSlotRelease(t *testing.T) {
	f := newFixture(t, true)
	peer := f.connectAgentFeatures("PC", false, true)
	var sessions []*websocket.Conn
	for i := 0; i < agent.MaxSSHSessions; i++ {
		ws, _, err := dialConsoleAgentSocket(f, "/ws/console/agents/terminal/PC", true, "")
		if err != nil {
			t.Fatal(err)
		}
		sessions = append(sessions, ws)
		defer ws.Close()
		readTerminalMessage(t, ws, websocket.TextMessage, []byte("terminal_transport_ready"))
		if frame := readAgentFrame[agent.SSHFrame](t, peer); frame.Type != "ssh_open" {
			t.Fatal("missing stream open")
		}
	}
	blocked, _, err := dialConsoleAgentSocket(f, "/ws/console/agents/terminal/PC", true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer blocked.Close()
	readTerminalMessage(t, blocked, websocket.TextMessage, []byte("ssh_busy"))
	sessions[0].Close()
	if frame := readAgentFrame[agent.SSHFrame](t, peer); frame.Type != "ssh_close" {
		t.Fatal("session slot did not close")
	}
	next, _, err := dialConsoleAgentSocket(f, "/ws/console/agents/terminal/PC", true, "")
	if err != nil {
		t.Fatal(err)
	}
	defer next.Close()
	readTerminalMessage(t, next, websocket.TextMessage, []byte("terminal_transport_ready"))
	if frame := readAgentFrame[agent.SSHFrame](t, peer); frame.Type != "ssh_open" {
		t.Fatal("session slot was not reusable")
	}
}
