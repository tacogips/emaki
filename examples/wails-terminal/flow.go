package main

// Flow control between the pseudo-terminal reader and the frontend parser.
//
// This is a port of the Lean model Emaki.Flow (proofs/Emaki/Flow.lean), which proves that the
// bytes in flight stay below High+Chunk, that they are below High while the reader runs, and
// that the reader resumes once the frontend has acknowledged everything.

type FlowConfig struct {
	High  uint64 // stop sending at this many unacknowledged bytes
	Low   uint64 // resume at this many
	Chunk uint64 // largest single send
}

type FlowState struct {
	Sent   uint64
	Acked  uint64
	Paused bool
}

func (s FlowState) Outstanding() uint64 { return s.Sent - s.Acked }

// Send records a delivery of n bytes (at most one chunk). A paused sender delivers nothing.
func (c FlowConfig) Send(s FlowState, n uint64) FlowState {
	if s.Paused {
		return s
	}
	s.Sent += min(n, c.Chunk)
	s.Paused = c.High <= s.Sent-s.Acked
	return s
}

// Ack records that the frontend parsed n more bytes. More than was sent counts as everything.
func (c FlowConfig) Ack(s FlowState, n uint64) FlowState {
	acked := s.Acked + n
	if acked > s.Sent || acked < s.Acked {
		acked = s.Sent
	}
	s.Acked = acked
	s.Paused = s.Paused && c.Low < s.Sent-acked
	return s
}
