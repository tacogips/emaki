package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type fakeProcess struct {
	out    *io.PipeReader
	feed   *io.PipeWriter
	mu     sync.Mutex
	input  bytes.Buffer
	sizes  [][2]uint16
	killed bool
}

func newFake() *fakeProcess {
	r, w := io.Pipe()
	return &fakeProcess{out: r, feed: w}
}
func (f *fakeProcess) Read(p []byte) (int, error) { return f.out.Read(p) }
func (f *fakeProcess) Write(p []byte) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.input.Write(p)
}
func (f *fakeProcess) Resize(cols, rows uint16) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.sizes = append(f.sizes, [2]uint16{cols, rows})
	return nil
}
func (f *fakeProcess) Kill() error {
	f.mu.Lock()
	f.killed = true
	f.mu.Unlock()
	return f.feed.Close()
}
func (f *fakeProcess) Wait() int32 { return 7 }
func (f *fakeProcess) wasKilled() bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.killed
}

type fakeSink struct {
	mu     sync.Mutex
	frames [][]byte
	closed bool
}

func (s *fakeSink) Send(frame []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return io.ErrClosedPipe
	}
	s.frames = append(s.frames, frame)
	return nil
}
func (s *fakeSink) Close() {
	s.mu.Lock()
	s.closed = true
	s.mu.Unlock()
}
func (s *fakeSink) output() []byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []byte
	for _, frame := range s.frames {
		if frame[0] == frameOutput {
			out = append(out, frame[1:]...)
		}
	}
	return out
}
func (s *fakeSink) kinds() []byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	kinds := make([]byte, len(s.frames))
	for i, frame := range s.frames {
		kinds[i] = frame[0]
	}
	return kinds
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(time.Millisecond)
	}
}

func testManager(cfg Config) (*Manager, *fakeProcess) {
	fake := newFake()
	return newManager(cfg, func(uint16, uint16) (process, error) { return fake, nil }), fake
}

func smallConfig() Config {
	return Config{Flow: FlowConfig{High: 64, Low: 16, Chunk: 8}, MaxLog: 256, MaxSnapshot: 1024, Persistent: true}
}

func TestFlowControlPausesUntilAcknowledged(t *testing.T) {
	mgr, fake := testManager(smallConfig())
	s, resumed, err := mgr.Open("", 80, 24)
	if err != nil || resumed {
		t.Fatal(err, resumed)
	}
	sink := &fakeSink{}
	if err := s.Attach(sink, []byte("{}"), 80, 24); err != nil {
		t.Fatal(err)
	}
	data := bytes.Repeat([]byte("0123456789"), 20)
	go func() { _, _ = fake.feed.Write(data) }()
	eventually(t, "the sender to pause", func() bool { return len(sink.output()) >= 64 })
	time.Sleep(20 * time.Millisecond)
	if got := len(sink.output()); got >= 64+8 {
		t.Fatalf("sent %d bytes without acknowledgement; the limit is high+chunk", got)
	}
	acked := 0
	eventually(t, "all output after acknowledgements", func() bool {
		if n := len(sink.output()); n > acked {
			s.Ack(sink, uint64(n-acked))
			acked = n
		}
		return acked == len(data)
	})
	if !bytes.Equal(sink.output(), data) {
		t.Fatal("output differs from what the process wrote")
	}
}

func TestCheckpointAndReattachLoseNothing(t *testing.T) {
	mgr, fake := testManager(smallConfig())
	s, _, _ := mgr.Open("", 80, 24)
	first := &fakeSink{}
	_ = s.Attach(first, []byte("{}"), 80, 24)
	_, _ = fake.feed.Write([]byte("abcdefgh"))
	eventually(t, "first output", func() bool { return len(first.output()) == 8 })
	s.Ack(first, 8)
	if s.Checkpoint(first, 9, []byte("S")) {
		t.Fatal("accepted a checkpoint beyond what was sent")
	}
	if !s.Checkpoint(first, 5, []byte("SNAP@5")) {
		t.Fatal("rejected a valid checkpoint")
	}
	s.Detach(first)
	// Output continues while nobody is attached.
	_, _ = fake.feed.Write([]byte("ijkl"))

	again, resumed, _ := mgr.Open(s.ID(), 100, 30)
	if again != s || !resumed {
		t.Fatal("did not find the session again")
	}
	second := &fakeSink{}
	_ = s.Attach(second, []byte("{}"), 100, 30)
	eventually(t, "replay", func() bool { return len(second.output()) == 7 })
	// The snapshot covers "abcde"; the replay is everything after it.
	if got := string(second.output()); got != "fghijkl" {
		t.Fatalf("replay %q", got)
	}
	if kinds := second.kinds(); kinds[0] != frameHello || kinds[1] != frameSnapshot {
		t.Fatalf("frame order %v", kinds)
	}
	second.mu.Lock()
	snapshot := string(second.frames[1][1:])
	second.mu.Unlock()
	if snapshot != "SNAP@5" {
		t.Fatalf("snapshot %q", snapshot)
	}
	// Offsets restart at the attach: a checkpoint at 3 leaves "ijkl" for the next attach.
	s.Ack(second, 7)
	if !s.Checkpoint(second, 3, []byte("SNAP@8")) {
		t.Fatal("rejected the second checkpoint")
	}
	s.Detach(second)
	third := &fakeSink{}
	_ = s.Attach(third, []byte("{}"), 80, 24)
	eventually(t, "second replay", func() bool { return string(third.output()) == "ijkl" })
	if fake.sizes[len(fake.sizes)-1] != [2]uint16{80, 24} {
		t.Fatalf("sizes %v", fake.sizes)
	}
}

func TestDetachedSessionStopsReadingAtTheLogLimit(t *testing.T) {
	mgr, fake := testManager(smallConfig())
	s, _, _ := mgr.Open("", 80, 24)
	data := bytes.Repeat([]byte("x"), 1000)
	done := make(chan struct{})
	go func() { _, _ = fake.feed.Write(data); close(done) }()
	eventually(t, "the log to fill", func() bool {
		s.mu.Lock()
		defer s.mu.Unlock()
		return len(s.log) >= 256
	})
	time.Sleep(20 * time.Millisecond)
	select {
	case <-done:
		t.Fatal("the process was not held back")
	default:
	}
	// Attaching and checkpointing drains it without losing a byte.
	sink := &fakeSink{}
	_ = s.Attach(sink, []byte("{}"), 80, 24)
	acked, base := 0, uint64(0)
	eventually(t, "everything to arrive", func() bool {
		if n := len(sink.output()); n > acked {
			s.Ack(sink, uint64(n-acked))
			acked = n
			if s.Checkpoint(sink, uint64(n), []byte("s")) {
				base = uint64(n)
			}
		}
		return acked == len(data)
	})
	if base == 0 {
		t.Fatal("no checkpoint was accepted")
	}
}

func TestEphemeralSessionEndsOnDetachAndExitIsReported(t *testing.T) {
	cfg := smallConfig()
	cfg.Persistent = false
	mgr, fake := testManager(cfg)
	s, _, _ := mgr.Open("", 80, 24)
	sink := &fakeSink{}
	_ = s.Attach(sink, []byte("{}"), 80, 24)
	s.Detach(sink)
	eventually(t, "the process to be killed", fake.wasKilled)
	if mgr.Count() != 0 {
		t.Fatal("session still registered")
	}

	mgr2, fake2 := testManager(smallConfig())
	s2, _, _ := mgr2.Open("", 80, 24)
	sink2 := &fakeSink{}
	_ = s2.Attach(sink2, []byte("{}"), 80, 24)
	_, _ = fake2.feed.Write([]byte("bye"))
	_ = fake2.feed.Close()
	eventually(t, "the exit frame", func() bool { k := sink2.kinds(); return len(k) > 0 && k[len(k)-1] == frameExit })
	sink2.mu.Lock()
	last := sink2.frames[len(sink2.frames)-1]
	sink2.mu.Unlock()
	if string(sink2.output()) != "bye" || binary.BigEndian.Uint32(last[1:]) != 7 {
		t.Fatalf("output %q, exit frame %v", sink2.output(), last)
	}
	if mgr2.Count() != 0 {
		t.Fatal("exited session still registered")
	}
}

func TestServerRequiresTheTokenAndSpeaksTheProtocol(t *testing.T) {
	mgr, fake := testManager(smallConfig())
	server, err := newServer(mgr)
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	bad := strings.Replace(server.URL(), "token=", "token=x", 1)
	if _, resp, err := websocket.DefaultDialer.Dial(bad, nil); err == nil || resp == nil || resp.StatusCode != http.StatusForbidden {
		t.Fatalf("connection without the token: %v", err)
	}
	conn, _, err := websocket.DefaultDialer.Dial(server.URL()+"&cols=90&rows=20", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_, frame, err := conn.ReadMessage()
	if err != nil || frame[0] != frameHello {
		t.Fatal(err, frame)
	}
	var hello struct {
		SessionID string `json:"sessionId"`
		Resumed   bool   `json:"resumed"`
		Snapshot  bool   `json:"snapshot"`
	}
	if err := json.Unmarshal(frame[1:], &hello); err != nil || hello.SessionID == "" || hello.Resumed || hello.Snapshot {
		t.Fatalf("hello %s", frame[1:])
	}
	_ = conn.WriteMessage(websocket.BinaryMessage, append([]byte{frameInput}, "ls\r"...))
	_ = conn.WriteMessage(websocket.BinaryMessage, []byte{frameResize, 0, 100, 0, 30})
	eventually(t, "input and resize", func() bool {
		fake.mu.Lock()
		defer fake.mu.Unlock()
		return fake.input.String() == "ls\r" && len(fake.sizes) == 2 && fake.sizes[1] == [2]uint16{100, 30}
	})
	_, _ = fake.feed.Write([]byte("out"))
	_, frame, err = conn.ReadMessage()
	if err != nil || frame[0] != frameOutput || string(frame[1:]) != "out" {
		t.Fatal(err, frame)
	}
	_ = conn.WriteMessage(websocket.BinaryMessage, []byte{frameAck, 0, 0, 0, 3})
	_ = conn.WriteMessage(websocket.BinaryMessage, append([]byte{frameCheckpoint, 0, 0, 0, 0, 0, 0, 0, 3}, "snap"...))
	eventually(t, "the checkpoint", func() bool { s := mgr.byID[hello.SessionID]; return s != nil && s.HasSnapshot() })
	_ = conn.Close()

	// A second connection naming the session resumes it and gets the snapshot first.
	conn2, _, err := websocket.DefaultDialer.Dial(server.URL()+"&session="+hello.SessionID, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer conn2.Close()
	_, frame, _ = conn2.ReadMessage()
	if err := json.Unmarshal(frame[1:], &hello); err != nil || !hello.Resumed || !hello.Snapshot {
		t.Fatalf("second hello %s", frame[1:])
	}
	_, frame, _ = conn2.ReadMessage()
	if frame[0] != frameSnapshot || string(frame[1:]) != "snap" {
		t.Fatalf("snapshot frame %v", frame)
	}
	_ = conn2.WriteMessage(websocket.BinaryMessage, []byte{frameKill})
	eventually(t, "the session to end", func() bool { return mgr.Count() == 0 && fake.wasKilled() })
}

func TestRealShellOnAPseudoTerminal(t *testing.T) {
	t.Setenv("SHELL", "/bin/sh")
	proc, err := spawnShell(80, 24)
	if err != nil {
		t.Skip("no pseudo-terminal available:", err)
	}
	defer proc.Kill()
	if _, err := proc.Write([]byte("printf 'A%sZ' mid; exit 3\n")); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	buf := make([]byte, 4096)
	for {
		n, err := proc.Read(buf)
		out.Write(buf[:n])
		if err != nil {
			break
		}
	}
	if !strings.Contains(out.String(), "AmidZ") {
		t.Fatalf("output %q", out.String())
	}
	if code := proc.Wait(); code != 3 {
		t.Fatalf("exit code %d", code)
	}
}
