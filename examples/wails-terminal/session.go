package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sync"
)

// process is the application behind a session: a shell on a pseudo-terminal, or a fake in tests.
type process interface {
	Read(p []byte) (int, error)
	Write(p []byte) (int, error)
	Resize(cols, rows uint16) error
	Kill() error
	// Wait returns the exit code once the process has ended.
	Wait() int32
}

type spawner func(cols, rows uint16) (process, error)

// sink is the attached frontend connection.
type sink interface {
	// Send delivers one frame; an error detaches the sink.
	Send(frame []byte) error
	Close()
}

// Frame types, server to client. See src/term/ws-backend.ts.
const (
	frameOutput   = 0
	frameHello    = 1
	frameSnapshot = 2
	frameExit     = 3
)

type Config struct {
	Flow FlowConfig
	// MaxLog bounds the output kept for replay. When it is full the reader stops, which blocks
	// the application rather than losing output.
	MaxLog int
	// MaxSnapshot bounds a checkpoint accepted from the frontend.
	MaxSnapshot int
	// Persistent keeps a session running after its frontend disconnects.
	Persistent bool
}

func defaultConfig() Config {
	return Config{Flow: FlowConfig{High: 1 << 20, Low: 1 << 18, Chunk: 1 << 15}, MaxLog: 8 << 20, MaxSnapshot: 64 << 20, Persistent: true}
}

// Session owns one process and the output the next attach needs: the frontend's last checkpoint
// and every byte produced after it. The backend never interprets the bytes.
type Session struct {
	id   string
	proc process
	mgr  *Manager

	mu   sync.Mutex
	cond *sync.Cond
	// log holds output from offset logStart (in the numbering of the current attach) onwards.
	log      []byte
	logStart uint64
	// sendPos is how much of log the attached sink has been sent.
	sendPos  int
	snapshot []byte
	flow     FlowState
	conn     sink
	exited   bool
	exitCode int32
	closed   bool
}

func (s *Session) ID() string { return s.id }

// read copies process output into the log until the process ends.
func (s *Session) read() {
	buf := make([]byte, s.mgr.cfg.Flow.Chunk)
	for {
		s.mu.Lock()
		for len(s.log) >= s.mgr.cfg.MaxLog && !s.closed {
			s.cond.Wait()
		}
		closed := s.closed
		s.mu.Unlock()
		if closed {
			return
		}
		n, err := s.proc.Read(buf)
		var code int32
		if err != nil {
			code = s.proc.Wait()
		}
		s.mu.Lock()
		if n > 0 {
			s.log = append(s.log, buf[:n]...)
		}
		if err != nil {
			s.exited, s.exitCode = true, code
		}
		s.cond.Broadcast()
		s.mu.Unlock()
		if err != nil {
			return
		}
	}
}

// send forwards the log to one sink under flow control, then the exit status.
func (s *Session) send(c sink) {
	chunk := int(s.mgr.cfg.Flow.Chunk)
	for {
		s.mu.Lock()
		for s.conn == c && !s.closed && (s.flow.Paused || s.sendPos >= len(s.log)) && !(s.exited && s.sendPos >= len(s.log)) {
			s.cond.Wait()
		}
		if s.conn != c || s.closed {
			s.mu.Unlock()
			return
		}
		if s.sendPos >= len(s.log) {
			code := s.exitCode
			s.mu.Unlock()
			u := uint32(code)
			_ = c.Send([]byte{frameExit, byte(u >> 24), byte(u >> 16), byte(u >> 8), byte(u)})
			s.mgr.remove(s)
			return
		}
		n := min(chunk, len(s.log)-s.sendPos)
		frame := make([]byte, n+1)
		frame[0] = frameOutput
		copy(frame[1:], s.log[s.sendPos:s.sendPos+n])
		s.sendPos += n
		s.flow = s.mgr.cfg.Flow.Send(s.flow, uint64(n))
		s.mu.Unlock()
		if err := c.Send(frame); err != nil {
			s.Detach(c)
			return
		}
	}
}

// Attach makes c the session's frontend. Offsets restart at zero: the frontend first receives the
// checkpoint (if any) and then everything in the log.
func (s *Session) Attach(c sink, hello []byte, cols, rows uint16) error {
	s.mu.Lock()
	old := s.conn
	s.conn, s.logStart, s.sendPos, s.flow = c, 0, 0, FlowState{}
	snapshot := s.snapshot
	s.cond.Broadcast()
	s.mu.Unlock()
	if old != nil {
		old.Close()
	}
	_ = s.proc.Resize(cols, rows)
	if err := c.Send(append([]byte{frameHello}, hello...)); err != nil {
		s.Detach(c)
		return err
	}
	if snapshot != nil {
		if err := c.Send(append([]byte{frameSnapshot}, snapshot...)); err != nil {
			s.Detach(c)
			return err
		}
	}
	go s.send(c)
	return nil
}

func (s *Session) HasSnapshot() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.snapshot != nil
}

// Detach disconnects c. A persistent session keeps running; otherwise it ends.
func (s *Session) Detach(c sink) {
	s.mu.Lock()
	current := s.conn == c
	if current {
		s.conn = nil
		s.cond.Broadcast()
	}
	s.mu.Unlock()
	if current && !s.mgr.cfg.Persistent {
		s.Kill()
	}
}

func (s *Session) Input(c sink, data []byte) {
	if s.attached(c) {
		_, _ = s.proc.Write(data)
	}
}

func (s *Session) Resize(c sink, cols, rows uint16) {
	if s.attached(c) {
		_ = s.proc.Resize(cols, rows)
	}
}

func (s *Session) attached(c sink) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn == c && !s.closed
}

func (s *Session) Ack(c sink, n uint64) {
	s.mu.Lock()
	if s.conn == c {
		s.flow = s.mgr.cfg.Flow.Ack(s.flow, n)
		s.cond.Broadcast()
	}
	s.mu.Unlock()
}

// Checkpoint stores the frontend's snapshot of the terminal after the first offset bytes of this
// attach and forgets those bytes. An offset outside what has been sent is ignored.
func (s *Session) Checkpoint(c sink, offset uint64, snapshot []byte) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn != c || len(snapshot) > s.mgr.cfg.MaxSnapshot || offset < s.logStart || offset-s.logStart > uint64(s.sendPos) {
		return false
	}
	drop := int(offset - s.logStart)
	s.log = append(make([]byte, 0, len(s.log)-drop), s.log[drop:]...)
	s.logStart, s.sendPos = offset, s.sendPos-drop
	s.snapshot = append([]byte(nil), snapshot...)
	s.cond.Broadcast()
	return true
}

func (s *Session) Kill() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	conn := s.conn
	s.conn = nil
	s.cond.Broadcast()
	s.mu.Unlock()
	_ = s.proc.Kill()
	if conn != nil {
		conn.Close()
	}
	s.mgr.remove(s)
}

// Manager holds the sessions of one application run.
type Manager struct {
	cfg   Config
	spawn spawner
	mu    sync.Mutex
	byID  map[string]*Session
}

func newManager(cfg Config, spawn spawner) *Manager {
	return &Manager{cfg: cfg, spawn: spawn, byID: make(map[string]*Session)}
}

// Open returns the session with the given id when it still exists, or starts a new one.
func (m *Manager) Open(id string, cols, rows uint16) (*Session, bool, error) {
	m.mu.Lock()
	if s, ok := m.byID[id]; ok && id != "" {
		m.mu.Unlock()
		return s, true, nil
	}
	m.mu.Unlock()
	proc, err := m.spawn(cols, rows)
	if err != nil {
		return nil, false, err
	}
	raw := make([]byte, 16)
	if _, err := rand.Read(raw); err != nil {
		_ = proc.Kill()
		return nil, false, errors.New("no session id")
	}
	s := &Session{id: hex.EncodeToString(raw), proc: proc, mgr: m}
	s.cond = sync.NewCond(&s.mu)
	m.mu.Lock()
	m.byID[s.id] = s
	m.mu.Unlock()
	go s.read()
	return s, false, nil
}

func (m *Manager) remove(s *Session) {
	m.mu.Lock()
	if m.byID[s.id] == s {
		delete(m.byID, s.id)
	}
	m.mu.Unlock()
}

func (m *Manager) Count() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.byID)
}

// Attached reports how many sessions have a frontend connected.
func (m *Manager) Attached() int {
	m.mu.Lock()
	all := make([]*Session, 0, len(m.byID))
	for _, s := range m.byID {
		all = append(all, s)
	}
	m.mu.Unlock()
	n := 0
	for _, s := range all {
		s.mu.Lock()
		if s.conn != nil {
			n++
		}
		s.mu.Unlock()
	}
	return n
}

func (m *Manager) KillAll() {
	m.mu.Lock()
	all := make([]*Session, 0, len(m.byID))
	for _, s := range m.byID {
		all = append(all, s)
	}
	m.mu.Unlock()
	for _, s := range all {
		s.Kill()
	}
}
