package server

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"
	"hako/server/internal/workshop"
)

var workshopOperationID = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

func (s *Server) workshopAgentSocket(w http.ResponseWriter, r *http.Request) {
	s.workshopWorkerSocket(w, r, &s.workshopHub, true)
}

func (s *Server) commandAgentSocket(w http.ResponseWriter, r *http.Request) {
	s.workshopWorkerSocket(w, r, &s.commandHub, false)
}

func (s *Server) workshopWorkerSocket(w http.ResponseWriter, r *http.Request, hub *workshop.Hub, terminals bool) {
	if !s.allowSource(r, "workshop-handshake:"+r.URL.Path, 30, time.Minute) {
		reject(w, 429, "rate_limited")
		return
	}
	u := websocket.Upgrader{HandshakeTimeout: 5 * time.Second, CheckOrigin: func(r *http.Request) bool { return r.Header.Get("Origin") == "" }}
	ws, err := u.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer ws.Close()
	role := "agent"
	if !terminals {
		role = "command_agent"
	}
	diagnostics := workshop.NewSocketLog(role, randomToken(), s.workshopDiagnostics.Append)
	defer diagnostics.Event("closed", nil)
	ws.SetReadLimit(64 * 1024)
	_ = ws.SetReadDeadline(time.Now().Add(10 * time.Second))
	fail := func() {
		diagnostics.Event("authentication_failed", nil)
		_ = ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.ClosePolicyViolation, "workshop authentication failed"), time.Now().Add(time.Second))
	}
	var hello workshop.Frame
	helloError := ws.ReadJSON(&hello)
	if helloError != nil {
		diagnostics.Event("authentication_hello_read_failed", helloError)
	}
	if helloError != nil || hello.Kind != "hello" || hello.Protocol != workshop.Protocol || !equal(hello.Account, s.config.Username) {
		fail()
		return
	}
	var configured *AgentConfig
	for _, entry := range s.registry.Load().Agents {
		if equal(entry.keyID, hello.KeyID) {
			copy := entry
			configured = &copy
			break
		}
	}
	if configured == nil {
		fail()
		return
	}
	c := workshop.New(ws, randomToken)
	c.Diagnostics = diagnostics
	payload := []byte("hako-workshop-auth/v1\n" + s.config.PublicURL + "\n" + hello.Account + "\n" + hello.KeyID + "\n" + randomToken())
	if err := c.Send(map[string]any{"kind": "challenge", "protocol": workshop.Protocol, "payload": base64.StdEncoding.EncodeToString(payload)}); err != nil {
		diagnostics.Event("authentication_challenge_write_failed", err)
		return
	}
	var proof workshop.Frame
	proofError := ws.ReadJSON(&proof)
	if proofError != nil {
		diagnostics.Event("authentication_proof_read_failed", proofError)
	}
	if proofError != nil || proof.Kind != "proof" {
		fail()
		return
	}
	signature, err := base64.StdEncoding.DecodeString(proof.Signature)
	hash := sha256.Sum256(payload)
	if err != nil || rsa.VerifyPSS(configured.key, crypto.SHA256, hash[:], signature, &rsa.PSSOptions{SaltLength: rsa.PSSSaltLengthEqualsHash}) != nil {
		fail()
		return
	}
	if !s.allow("workshop-connect:"+role+":"+configured.ID, 30, time.Minute) {
		_ = ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseTryAgainLater, "rate limited"), time.Now().Add(time.Second))
		return
	}
	s.registryMu.Lock()
	trusted := false
	for _, entry := range s.registry.Load().Agents {
		if entry.ID == configured.ID && entry.keyID == configured.keyID {
			trusted = true
			break
		}
	}
	if !trusted {
		s.registryMu.Unlock()
		fail()
		return
	}
	if terminals && hello.Registration != nil && !s.registerWorkshopComputer(*configured, hello.Registration) {
		s.registryMu.Unlock()
		fail()
		return
	}
	if terminals {
		c.Register = func(registration *workshop.Registration) bool {
			s.registryMu.Lock()
			defer s.registryMu.Unlock()
			current, _ := hub.Lookup(configured.ID)
			return current == c && s.registerWorkshopComputer(*configured, registration)
		}
	}
	if err := c.Send(workshop.Frame{Kind: "welcome", Protocol: workshop.Protocol, ComputerID: configured.ID}); err != nil {
		diagnostics.Event("authentication_welcome_write_failed", err)
		s.registryMu.Unlock()
		return
	}
	old := hub.Register(configured.ID, c)
	s.registryMu.Unlock()
	if old != nil {
		old.Diagnostics.Event("replaced_by_new_connection", nil)
		old.Close()
	}
	c.Terminal = func(frame workshop.Frame) bool {
		if !terminals {
			return false
		}
		// Identity comes from the RSA proof, never from the event body.
		s.registryMu.Lock()
		defer s.registryMu.Unlock()
		current, _ := hub.Lookup(configured.ID)
		if current != c {
			return false
		}
		for _, entry := range s.registry.Load().Agents {
			if entry.ID == configured.ID && entry.keyID == configured.keyID {
				return s.receiveWorkshopTerminal(entry, frame)
			}
		}
		return false
	}
	if hello.Diagnostics && terminals {
		go func() {
			cursor := hello.Cursor
			ticker := time.NewTicker(5 * time.Second)
			defer ticker.Stop()
			for {
				rows := s.workshopDiagnostics.Since(cursor)
				if len(rows) > 0 {
					if err := c.Send(map[string]any{"kind": "diagnostics", "records": rows}); err != nil {
						diagnostics.Event("diagnostic_delivery_failed", err)
						c.Close()
						return
					}
					cursor = rows[len(rows)-1].Sequence
				}
				select {
				case <-c.Done():
					return
				case <-ticker.C:
				}
			}
		}()
	}
	hub.Run(configured.ID, c)
}

func workshopFailure(id, code, message string) workshop.Frame {
	return workshop.Frame{Kind: "failure", ID: id, Error: &workshop.Error{Code: code, Message: message}}
}

func (s *Server) workshopComputers() any {
	items := []map[string]any{}
	registered := map[string]workshopComputer{}
	s.store.inspect(func(st state) {
		for id, computer := range st.WorkshopComputers {
			registered[id] = computer
		}
	})
	for _, entry := range s.registry.Load().Agents {
		computer, ok := registered[entry.ID]
		if !ok || computer.KeyID != entry.keyID {
			continue
		}
		c, _ := s.workshopHub.Lookup(entry.ID)
		online := c != nil
		if online {
			select {
			case <-c.Done():
				online = false
			default:
			}
		}
		items = append(items, map[string]any{"id": entry.ID, "name": entry.Name, "online": online,
			"protocolVersion": computer.ProtocolVersion, "lan": map[string]any{"addresses": computer.Addresses, "port": computer.Port}})
	}
	return map[string]any{"computers": items}
}

func (s *Server) workshopCall(ctx context.Context, request workshop.Frame) workshop.Frame {
	id := request.ID
	if request.Kind != "call" || !identifier.MatchString(id) || (request.Binary == nil && (len(request.Params) > 16*1024 || !json.Valid(request.Params) || len(request.Params) == 0 || request.Params[0] != '{')) {
		return workshopFailure(id, "invalid_request", "无效的代码工坊请求。")
	}
	if request.Method == "computers.list" {
		data, _ := json.Marshal(s.workshopComputers())
		return workshop.Frame{Kind: "result", ID: id, Result: data}
	}
	if !identifier.MatchString(request.ComputerID) {
		return workshopFailure(id, "invalid_request", "无效的执行电脑。")
	}
	hub := &s.workshopHub
	if strings.HasPrefix(request.Method, "commands.") && request.Method != "commands.open" {
		hub = &s.commandHub
	}
	c, _ := hub.Lookup(request.ComputerID)
	if c == nil {
		return workshopFailure(id, "computer_offline", "执行电脑未连接代码工坊。")
	}
	select {
	case s.workshopRequests <- struct{}{}:
		defer func() { <-s.workshopRequests }()
	default:
		return workshopFailure(id, "workshop_busy", "代码工坊请求已满。")
	}
	ctx, cancel := context.WithTimeout(ctx, s.config.RequestTimeout)
	defer cancel()
	result, err := c.Call(ctx, request)
	if err != nil {
		code := "workshop_disconnected"
		if errors.Is(err, workshop.ErrBusy) {
			code = "workshop_busy"
		} else if errors.Is(err, context.DeadlineExceeded) {
			code = "workshop_timeout"
		}
		return workshopFailure(id, code, "代码工坊暂时无法响应，请核对任务结果后重试。")
	}
	result.ID = id
	return result
}

func (s *Server) workshopClientSocket(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Origin") != "" {
		reject(w, 403, "origin_not_allowed")
		return
	}
	sessionID, ok := s.authorized(w, r)
	if !ok {
		return
	}
	if !s.allow("workshop-client:"+sessionID, 30, time.Minute) {
		reject(w, 429, "rate_limited")
		return
	}
	u := websocket.Upgrader{HandshakeTimeout: 5 * time.Second}
	ws, err := u.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer ws.Close()
	diagnostics := workshop.NewSocketLog("client", randomToken(), s.workshopDiagnostics.Append)
	defer diagnostics.Event("closed", nil)
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	tokenDigest := digest(strings.TrimPrefix(r.Header.Get("Authorization"), "DPoP "))
	valid := func() bool {
		active := false
		s.store.inspect(func(st state) {
			ss := st.Sessions[sessionID]
			active = ss != nil && ss.Access[tokenDigest] > time.Now().Unix() && trustedConsoleState(&st, ss.Thumb)
		})
		return active
	}
	write := func(value any) bool {
		_ = ws.SetWriteDeadline(time.Now().Add(5 * time.Second))
		if err := ws.WriteJSON(value); err != nil {
			diagnostics.Event("write_failed", err)
			return false
		}
		return true
	}
	if !valid() || !write(workshop.Frame{Kind: "welcome", Protocol: workshop.Protocol}) {
		return
	}
	commands := make(chan workshop.Frame, 16)
	ws.SetReadLimit(workshop.MaximumBinaryFrame)
	_ = ws.SetReadDeadline(time.Now().Add(45 * time.Second))
	ws.SetPongHandler(func(string) error { return ws.SetReadDeadline(time.Now().Add(45 * time.Second)) })
	stream := r.PathValue("computerID") != ""
	go func() {
		defer cancel()
		for {
			kind, data, err := ws.ReadMessage()
			if err != nil || stream {
				if err != nil {
					diagnostics.Event("read_failed", err)
				}
				return
			}
			var frame workshop.Frame
			if kind == websocket.BinaryMessage {
				var decodeError error
				frame, decodeError = workshop.DecodeBinary(data)
				if decodeError != nil {
					diagnostics.Event("invalid_binary_header", nil)
					return
				}
			} else if kind != websocket.TextMessage || len(data) > 17*1024 || !decodeJSON(strings.NewReader(string(data)), &frame) {
				diagnostics.Event("invalid_client_frame", nil)
				return
			}
			select {
			case commands <- frame:
			case <-ctx.Done():
				return
			default:
				diagnostics.Event("client_queue_overflow", nil)
				return
			}
		}
	}()
	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()
	ping := func() bool {
		if !valid() {
			diagnostics.Event("authentication_expired", nil)
			return false
		}
		if err := ws.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)); err != nil {
			diagnostics.Event("ping_failed", err)
			return false
		}
		return true
	}
	if stream {
		s.workshopEvents(ctx, r, heartbeat.C, ping, valid, write)
		return
	}
	replies := make(chan workshop.Frame, 16)
	type subscription struct {
		cancel context.CancelFunc
		done   chan struct{}
	}
	subscriptions := map[string]subscription{}
	events := make(chan workshop.Frame, 32)
	defer func() {
		cancel()
		for _, sub := range subscriptions {
			sub.cancel()
		}
		for _, sub := range subscriptions {
			<-sub.done
		}
	}()
	inFlight := 0
	for {
		select {
		case <-ctx.Done():
			return
		case <-heartbeat.C:
			if !ping() {
				return
			}
		case command := <-commands:
			if !valid() {
				return
			}
			if command.Kind == "unwatch" {
				if sub, ok := subscriptions[command.ID]; ok {
					sub.cancel()
					<-sub.done
					delete(subscriptions, command.ID)
				}
				if !write(workshop.Frame{Kind: "unwatched", ID: command.ID}) {
					return
				}
				continue
			}
			if command.Kind == "watch" {
				if command.ID == "" || len(command.ID) > 80 || !workshopOperationID.MatchString(command.OperationID) || command.Cursor < 0 {
					if !write(workshopFailure(command.ID, "invalid_request", "无效的代码工坊订阅。")) {
						return
					}
					continue
				}
				if _, exists := subscriptions[command.ID]; exists || len(subscriptions) >= 16 || !s.allow("workshop-api:"+sessionID, 600, time.Minute) {
					if !write(workshopFailure(command.ID, "workshop_busy", "代码工坊订阅已满。")) {
						return
					}
					continue
				}
				// Subscription IDs belong to this client; the hub assigns independent Agent IDs.
				watching, stop := context.WithCancel(ctx)
				done := make(chan struct{})
				subscriptions[command.ID] = subscription{stop, done}
				go func(command workshop.Frame) {
					defer close(done)
					emit := func(frame workshop.Frame) bool {
						frame.ID = command.ID
						select {
						case events <- frame:
							return true
						case <-watching.Done():
							return false
						}
					}
					c, _ := s.workshopHub.Lookup(command.ComputerID)
					if c == nil {
						diagnostics.Event("subscription_computer_offline", nil)
						emit(workshopFailure(command.ID, "computer_offline", "执行电脑未连接代码工坊。"))
						return
					}
					sub, err := c.Subscribe(command.OperationID, command.Cursor)
					if err != nil {
						diagnostics.Event("subscription_start_failed", err)
						emit(workshopFailure(command.ID, "workshop_busy", "代码工坊订阅已满。"))
						return
					}
					defer c.Unsubscribe(sub)
					for {
						select {
						case <-watching.Done():
							return
						case <-c.Done():
							diagnostics.Event("subscription_agent_disconnected", nil)
							emit(workshopFailure(command.ID, "workshop_disconnected", "代码工坊连接已中断。"))
							return
						case <-sub.Overflow:
							diagnostics.Event("subscription_overflow", nil)
							emit(workshopFailure(command.ID, "stream_overflow", "代码工坊事件积压，请重新连接。"))
							return
						case frame := <-sub.Updates:
							if !emit(frame) || frame.Error != nil {
								return
							}
						}
					}
				}(command)
				continue
			}
			if inFlight >= 16 || !s.allow("workshop-api:"+sessionID, 600, time.Minute) {
				if !write(workshopFailure(command.ID, "workshop_busy", "代码工坊请求已满。")) {
					return
				}
				continue
			}
			inFlight++
			go func() {
				reply := s.workshopCall(ctx, command)
				select {
				case replies <- reply:
				case <-ctx.Done():
				}
			}()
		case event := <-events:
			if _, exists := subscriptions[event.ID]; !exists {
				continue
			}
			if !valid() || !write(event) {
				return
			}
			if event.Error != nil {
				sub := subscriptions[event.ID]
				sub.cancel()
				<-sub.done
				delete(subscriptions, event.ID)
			}
		case reply := <-replies:
			inFlight--
			if !valid() || !write(reply) {
				return
			}
		}
	}
}

func (s *Server) workshopEvents(ctx context.Context, r *http.Request, heartbeat <-chan time.Time, ping, valid func() bool, write func(any) bool) {
	fail := func(code, message string) {
		if ctx.Err() == nil && valid() {
			write(workshopFailure("", code, message))
		}
	}
	operation := r.PathValue("operationID")
	cursor, err := strconv.ParseInt(r.PathValue("cursor"), 10, 64)
	if err != nil || cursor < 0 || !workshopOperationID.MatchString(operation) {
		fail("invalid_request", "无效的代码工坊事件游标。")
		return
	}
	c, _ := s.workshopHub.Lookup(r.PathValue("computerID"))
	if c == nil {
		fail("computer_offline", "执行电脑未连接代码工坊。")
		return
	}
	sub, err := c.Subscribe(operation, cursor)
	if err != nil {
		fail("workshop_busy", "代码工坊订阅已满。")
		return
	}
	defer c.Unsubscribe(sub)
	for {
		select {
		case <-ctx.Done():
			return
		case <-c.Done():
			fail("workshop_disconnected", "代码工坊连接已中断。")
			return
		case <-sub.Overflow:
			fail("stream_overflow", "代码工坊事件积压，请重新连接。")
			return
		case <-heartbeat:
			if !ping() {
				return
			}
		case frame := <-sub.Updates:
			frame.ID = ""
			if !valid() || !write(frame) || frame.Error != nil {
				return
			}
		}
	}
}
