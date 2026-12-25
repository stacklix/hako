package agent

import (
	"context"
	"net"
	"sync"

	"github.com/gorilla/websocket"
)

const MaxSSHFrame = 64 * 1024
const MaxSSHSessions = 8
const TerminalProtocol = 2

// Only transport kind, size and stream ID are interpreted here. SSH payloads
// remain opaque and are validated by the device and calling client.
type SSHFrame struct {
	Type     string `json:"type"`
	ID       string `json:"id"`
	Kind     int    `json:"kind,omitempty"`
	Data     []byte `json:"data,omitempty"`
	WebAdmin bool   `json:"webAdmin,omitempty"`
}

type agentSSH struct {
	id    string
	input chan Message
	done  chan struct{}
	close func()
}

type SSHChannel struct {
	Incoming <-chan Message
	Done     <-chan struct{}
	Send     func(int, []byte) error
}

func (c *Connection) publishSSH(message Message) {
	c.mu.Lock()
	tunnel := c.ssh[message.ID]
	c.mu.Unlock()
	if tunnel == nil {
		return
	}
	if message.Type == "ssh_data" && ((message.Kind != websocket.TextMessage && message.Kind != websocket.BinaryMessage) || len(message.Data) > MaxSSHFrame) {
		tunnel.close()
		return
	}
	select {
	case <-tunnel.done:
	case tunnel.input <- message:
	default:
		tunnel.close()
	}
}

func (c *Connection) OpenSSH(ctx context.Context, webAdmin bool) (*SSHChannel, func(), error) {
	tunnel := &agentSSH{id: c.newID(), input: make(chan Message, 64), done: make(chan struct{})}
	var once sync.Once
	tunnel.close = func() {
		once.Do(func() {
			close(tunnel.done)
			c.mu.Lock()
			delete(c.ssh, tunnel.id)
			c.mu.Unlock()
			select {
			case <-c.done:
			default:
				if c.Send(SSHFrame{Type: "ssh_close", ID: tunnel.id}) != nil {
					c.Close()
				}
			}
		})
	}
	c.mu.Lock()
	if len(c.ssh) >= MaxSSHSessions {
		c.mu.Unlock()
		return nil, nil, ErrBusy
	}
	if c.ssh == nil {
		c.ssh = make(map[string]*agentSSH)
	}
	c.ssh[tunnel.id] = tunnel
	c.mu.Unlock()
	select {
	case <-c.done:
		tunnel.close()
		return nil, nil, net.ErrClosed
	default:
	}
	if err := c.Send(SSHFrame{Type: "ssh_open", ID: tunnel.id, WebAdmin: webAdmin}); err != nil {
		c.Close()
		tunnel.close()
		return nil, nil, err
	}
	go func() {
		select {
		case <-ctx.Done():
		case <-c.done:
		case <-tunnel.done:
		}
		tunnel.close()
	}()
	channel := &SSHChannel{Incoming: tunnel.input, Done: tunnel.done}
	channel.Send = func(kind int, data []byte) error {
		if (kind != websocket.TextMessage && kind != websocket.BinaryMessage) || len(data) > MaxSSHFrame {
			return net.ErrClosed
		}
		select {
		case <-tunnel.done:
			return net.ErrClosed
		default:
			return c.Send(SSHFrame{Type: "ssh_data", ID: tunnel.id, Kind: kind, Data: data})
		}
	}
	return channel, tunnel.close, nil
}
