package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"sync"

	"github.com/gorilla/websocket"
)

// Frame types, client to server. See src/term/ws-backend.ts.
const (
	frameInput      = 0
	frameResize     = 1
	frameAck        = 2
	frameCheckpoint = 3
	frameKill       = 4
)

// Server exposes the sessions over a WebSocket on the loopback interface. The URL carries a
// random token generated at startup; without it a connection is refused before the upgrade.
type Server struct {
	mgr      *Manager
	token    string
	listener net.Listener
	upgrader websocket.Upgrader
}

func newServer(mgr *Manager) (*Server, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return nil, err
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	s := &Server{mgr: mgr, token: hex.EncodeToString(raw), listener: listener}
	// The token is checked before upgrading; any page that knows it was given it by this process.
	s.upgrader = websocket.Upgrader{ReadBufferSize: 1 << 16, WriteBufferSize: 1 << 16, CheckOrigin: func(*http.Request) bool { return true }}
	mux := http.NewServeMux()
	mux.HandleFunc("/term", s.handle)
	go func() { _ = http.Serve(listener, mux) }()
	return s, nil
}

func (s *Server) URL() string {
	return fmt.Sprintf("ws://%s/term?token=%s", s.listener.Addr().String(), s.token)
}

func (s *Server) Close() { _ = s.listener.Close() }

type wsSink struct {
	conn *websocket.Conn
	mu   sync.Mutex
}

func (w *wsSink) Send(frame []byte) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.conn.WriteMessage(websocket.BinaryMessage, frame)
}
func (w *wsSink) Close() { _ = w.conn.Close() }

func dimension(value string, fallback uint16) uint16 {
	n, err := strconv.Atoi(value)
	if err != nil || n < 1 || n > 4096 {
		return fallback
	}
	return uint16(n)
}

func (s *Server) handle(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	if subtle.ConstantTimeCompare([]byte(query.Get("token")), []byte(s.token)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	cols, rows := dimension(query.Get("cols"), 80), dimension(query.Get("rows"), 24)
	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	conn.SetReadLimit(int64(s.mgr.cfg.MaxSnapshot) + 16)
	session, resumed, err := s.mgr.Open(query.Get("session"), cols, rows)
	if err != nil {
		_ = conn.Close()
		return
	}
	sink := &wsSink{conn: conn}
	hello, _ := json.Marshal(map[string]any{"sessionId": session.ID(), "resumed": resumed, "snapshot": resumed && session.HasSnapshot()})
	if err := session.Attach(sink, hello, cols, rows); err != nil {
		return
	}
	defer session.Detach(sink)
	for {
		kind, frame, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if kind != websocket.BinaryMessage || len(frame) == 0 {
			continue
		}
		body := frame[1:]
		switch frame[0] {
		case frameInput:
			session.Input(sink, body)
		case frameResize:
			if len(body) >= 4 {
				session.Resize(sink, max(binary.BigEndian.Uint16(body), 1), max(binary.BigEndian.Uint16(body[2:]), 1))
			}
		case frameAck:
			if len(body) >= 4 {
				session.Ack(sink, uint64(binary.BigEndian.Uint32(body)))
			}
		case frameCheckpoint:
			if len(body) >= 8 {
				session.Checkpoint(sink, binary.BigEndian.Uint64(body), body[8:])
			}
		case frameKill:
			session.Kill()
			return
		}
	}
}
