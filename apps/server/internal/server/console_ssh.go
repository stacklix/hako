package server

import (
	"context"
	"errors"
	"time"

	"github.com/gorilla/websocket"
	"hako/server/internal/agent"
)

// Relay terminal streams without decoding targets, credentials, commands,
// authentication results, host keys or device errors.
func (s *Server) streamSSH(ctx context.Context, agentID string, ws *websocket.Conn, webAdmin bool, valid func() bool, onInput func()) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	write := func(kind int, data []byte) error {
		_ = ws.SetWriteDeadline(time.Now().Add(5 * time.Second))
		return ws.WriteMessage(kind, data)
	}
	control := func(state string) { _ = write(websocket.TextMessage, []byte(state)) }
	if !valid() {
		return
	}
	peer, _ := s.agentHub.Lookup(agentID)
	if peer == nil {
		control("agent_offline")
		return
	}
	if !peer.HasSSHTunnel() {
		control("ssh_unsupported")
		return
	}
	channel, closeTunnel, err := peer.OpenSSH(ctx, webAdmin)
	if err != nil {
		if errors.Is(err, agent.ErrBusy) {
			control("ssh_busy")
		} else {
			control("ssh_unavailable")
		}
		return
	}
	defer closeTunnel()
	if write(websocket.TextMessage, []byte("terminal_transport_ready")) != nil {
		return
	}
	ws.SetReadLimit(agent.MaxSSHFrame)
	_ = ws.SetReadDeadline(time.Now().Add(45 * time.Second))
	ws.SetPongHandler(func(string) error { return ws.SetReadDeadline(time.Now().Add(45 * time.Second)) })
	go func() {
		defer cancel()
		for {
			kind, data, err := ws.ReadMessage()
			if err != nil || !valid() || channel.Send(kind, data) != nil {
				return
			}
			if onInput != nil {
				onInput()
			}
		}
	}()
	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-channel.Done:
			return
		case <-peer.Done():
			return
		case frame := <-channel.Incoming:
			if frame.Type == "ssh_closed" || !valid() || write(frame.Kind, frame.Data) != nil {
				return
			}
		case <-heartbeat.C:
			if !valid() || ws.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)) != nil {
				return
			}
		}
	}
}
