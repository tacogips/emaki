/-
Flow control between the pseudo-terminal reader (backend) and the parser (frontend).

The reader counts bytes sent and bytes acknowledged. It stops reading when the outstanding amount
reaches `high` and resumes when acknowledgements bring it down to `low`. Mirrored by `flow.go` in
the Wails example backend; the frontend's part is `TerminalSession`, which acknowledges exactly the
bytes it has parsed.
-/
namespace Emaki.Flow

structure Config where
  high : Nat
  low : Nat
  /-- Largest single read. -/
  chunk : Nat

structure State where
  sent : Nat := 0
  acked : Nat := 0
  paused : Bool := false
  deriving DecidableEq, Repr

def State.outstanding (s : State) : Nat := s.sent - s.acked

/-- The reader delivers `n` bytes. It does so only while not paused, and never more than a chunk. -/
def send (cfg : Config) (s : State) (n : Nat) : State :=
  if s.paused then s else
  let sent := s.sent + min n cfg.chunk
  { s with sent, paused := decide (cfg.high ≤ sent - s.acked) }

/-- The frontend acknowledges `n` more bytes. Acknowledging more than was sent counts as everything. -/
def ack (cfg : Config) (s : State) (n : Nat) : State :=
  let acked := min s.sent (s.acked + n)
  { s with acked, paused := s.paused && decide (cfg.low < s.sent - acked) }

/-- What holds between events: acknowledgements never exceed what was sent, and the amount in
    flight stays below `high + chunk`; while the reader is running it is below `high`. -/
structure Inv (cfg : Config) (s : State) : Prop where
  acked_le : s.acked ≤ s.sent
  bounded : s.outstanding < cfg.high + cfg.chunk
  running : s.paused = false → s.outstanding < cfg.high

theorem Inv.init (cfg : Config) (h : 0 < cfg.high) : Inv cfg {} :=
  ⟨Nat.le_refl _, by simp only [State.outstanding]; omega, fun _ => by simp only [State.outstanding]; omega⟩

theorem send_inv (cfg : Config) (s : State) (n : Nat) (h : Inv cfg s) : Inv cfg (send cfg s n) := by
  unfold send
  split
  · exact h
  · rename_i hp
    have hrun := h.running (by simpa using hp)
    have ha := h.acked_le
    simp only [State.outstanding] at hrun
    refine ⟨?_, ?_, ?_⟩
    · simp only; omega
    · simp only [State.outstanding]; omega
    · intro hpaused
      simp only [decide_eq_false_iff_not, Nat.not_le] at hpaused
      simpa [State.outstanding] using hpaused

theorem ack_inv (cfg : Config) (s : State) (n : Nat) (hl : cfg.low < cfg.high) (h : Inv cfg s) : Inv cfg (ack cfg s n) := by
  unfold ack
  have ha := h.acked_le
  have hb := h.bounded
  simp only [State.outstanding] at hb
  refine ⟨?_, ?_, ?_⟩
  · simp only; omega
  · simp only [State.outstanding]; omega
  · intro hpaused
    simp only [Bool.and_eq_false_iff, decide_eq_false_iff_not, Nat.not_lt] at hpaused
    simp only [State.outstanding]
    rcases hpaused with hp | hp
    · have hr := h.running hp
      simp only [State.outstanding] at hr; omega
    · omega

/-- The reader cannot stay stopped once the frontend has caught up. -/
theorem ack_all_resumes (cfg : Config) (s : State) (n : Nat) (h : s.outstanding ≤ n) : (ack cfg s n).paused = false := by
  simp only [ack, State.outstanding] at h ⊢
  have : s.sent - min s.sent (s.acked + n) = 0 := by omega
  simp [this]

end Emaki.Flow
