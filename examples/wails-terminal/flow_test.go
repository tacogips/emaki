package main

import (
	"math/rand"
	"testing"
)

// The properties proved for Emaki.Flow, checked on the Go port with random event sequences.
func TestFlowInvariant(t *testing.T) {
	rng := rand.New(rand.NewSource(1))
	for round := 0; round < 2000; round++ {
		cfg := FlowConfig{High: uint64(rng.Intn(50) + 2), Chunk: uint64(rng.Intn(20) + 1)}
		cfg.Low = uint64(rng.Intn(int(cfg.High)))
		s := FlowState{}
		for step := 0; step < 200; step++ {
			if rng.Intn(2) == 0 {
				before := s
				s = cfg.Send(s, uint64(rng.Intn(40)))
				if before.Paused && s != before {
					t.Fatalf("a paused sender sent: %+v -> %+v", before, s)
				}
			} else {
				s = cfg.Ack(s, uint64(rng.Intn(40)))
			}
			if s.Acked > s.Sent {
				t.Fatalf("acked beyond sent: %+v", s)
			}
			if s.Outstanding() >= cfg.High+cfg.Chunk {
				t.Fatalf("in flight %d not below high+chunk %d", s.Outstanding(), cfg.High+cfg.Chunk)
			}
			if !s.Paused && s.Outstanding() >= cfg.High {
				t.Fatalf("running with %d in flight, high %d", s.Outstanding(), cfg.High)
			}
		}
		if s = cfg.Ack(s, s.Outstanding()); s.Paused {
			t.Fatalf("still paused after acknowledging everything: %+v", s)
		}
	}
}
