/-
  Verified.lean: Nat specifications of the arithmetic and presentation decisions in
  odin/media_playback/{arithmetic,scheduler}.odin, with machine-bound lemmas.

  Correspondence (theorem group -> production helper and branch):
    grid_saturates, successor_checked   -> grid_ms, rich.position_ms, next_slot
    estimate_ceil, seek_floor           -> rich.loaded (estimate_last_slot), rich.seek (seek_slot)
    packed_fits, padded_last_byte       -> layout, native_layout
    initial_decision, wake_decision     -> present_decision, advance on Wake after Wait
    drop_requires_newer,
    terminal_preserves_candidate        -> drop_if_newer, advance in Lookahead mode

  Proof scope: universal statements over Nat with the stated u64/u32/u128 bounds. The Odin
  tests compare these definitions, through proofs/Oracle.lean vectors, with the production
  procedures; native FFI and concurrency are covered by the native and race tests.
-/

set_option linter.deprecated false

namespace Emaki.MediaPlayback

def M: Nat := 18446744073709551615
def U32 : Nat := 4294967295
def U128 : Nat := 340282366920938463463374607431768211456
def FRAME_LIMIT : Nat := 67108864

theorem M_val : M = 18446744073709551615 := rfl

/-! ## Grid time and checked successor -/

def grid (s r : Nat) : Nat := min M (1000 * s / r)

theorem grid_le (s r : Nat) : grid s r ≤ M := Nat.min_le_left _ _

theorem grid_saturates (s r : Nat) (h : M ≤ 1000 * s / r) : grid s r = M :=
  Nat.min_eq_left h

theorem grid_exact (s r : Nat) (h : 1000 * s / r ≤ M) : grid s r = 1000 * s / r :=
  Nat.min_eq_right h

/-- slot * 1000 stays below 2^128 for any u64 slot. -/
theorem slot_mul_fits (s : Nat) (h : s ≤ M) : 1000 * s < U128 := by
  unfold U128
  have := M_val
  omega

/-- u64 * u32 stays below 2^128. -/
theorem u64_u32_fits (d r : Nat) (hd : d ≤ M) (hr : r ≤ U32) : d * r + 999 < U128 := by
  have h1 : d * r ≤ M * U32 := Nat.mul_le_mul hd hr
  have h2 : M * U32 + 999 < U128 := by decide
  omega

def succChecked (s : Nat) : Option Nat := if s = M then none else some (s + 1)

theorem successor_none_iff (s : Nat) : succChecked s = none ↔ s = M := by
  unfold succChecked
  by_cases h : s = M <;> simp [h]

theorem successor_checked (s n : Nat) (h : s ≤ M) (e : succChecked s = some n) :
    n = s + 1 ∧ n ≤ M ∧ s < n := by
  unfold succChecked at e
  by_cases hm : s = M
  · simp [hm] at e
  · simp [hm] at e
    have hl : s < M := Nat.lt_of_le_of_ne h hm
    omega

/-! ## Duration estimate and seek -/

def estimate (d r : Nat) : Nat := min M (((d * r + 999) / 1000) - 1)

theorem ceil_char (n : Nat) : n ≤ 1000 * ((n + 999) / 1000) ∧ 1000 * ((n + 999) / 1000) < n + 1000 := by
  omega

theorem estimate_ceil (d r : Nat) (h : ((d * r + 999) / 1000) - 1 ≤ M) :
    estimate d r = ((d * r + 999) / 1000) - 1 :=
  Nat.min_eq_right h

theorem estimate_le (d r : Nat) : estimate d r ≤ M := Nat.min_le_left _ _

theorem estimate_zero (r : Nat) : estimate 0 r = 0 := by
  simp [estimate]

def seekSlot (t r last : Nat) : Nat := min last (t * r / 1000)

theorem seek_floor (t r last : Nat) (h : t * r / 1000 ≤ last) : seekSlot t r last = t * r / 1000 :=
  Nat.min_eq_right h

theorem seek_clamped (t r last : Nat) : seekSlot t r last ≤ last := Nat.min_le_left _ _

theorem seek_le_floor (t r last : Nat) : seekSlot t r last ≤ t * r / 1000 := Nat.min_le_right _ _

def positionMs (s r : Nat) : Nat := if r = 0 then 0 else min M (1000 * s / r)

theorem position_zero_rate (s : Nat) : positionMs s 0 = 0 := by
  simp [positionMs]

theorem position_is_grid (s r : Nat) (h : r ≠ 0) : positionMs s r = grid s r := by
  simp [positionMs, grid, h]

-- Rust driver and playback regressions (reference tests.rs / driver.rs).
theorem rust_last_1000 : estimate 1000 10 = 9 := by decide
theorem rust_last_1001 : estimate 1001 10 = 10 := by decide
theorem rust_seek_500 : seekSlot 500 10 (estimate 1000 10) = 5 := by decide
theorem rust_seek_550 : seekSlot 550 10 (estimate 1000 10) = 5 := by decide
theorem rust_seek_5000 : seekSlot 5000 10 (estimate 1000 10) = 9 := by decide

/-! ## Layout -/

abbrev packedOk (w h : Nat) : Prop := 0 < w ∧ 0 < h ∧ 4 * w * h ≤ FRAME_LIMIT

theorem packed_fits (w h : Nat) (hp : packedOk w h) :
    4 * w ≤ FRAME_LIMIT ∧ 4 * w * h ≤ FRAME_LIMIT ∧ 4 * w * h < U128 := by
  obtain ⟨_, hh, hb⟩ := hp
  have h1 : 4 * w * 1 ≤ 4 * w * h := Nat.mul_le_mul_left (4 * w) hh
  have h2 : FRAME_LIMIT < U128 := by decide
  omega

theorem packed_rejects_over (w h : Nat) (e : FRAME_LIMIT < 4 * w * h) : ¬ packedOk w h := by
  intro ⟨_, _, hb⟩
  omega

abbrev paddedOk (w h stride acc : Nat) : Prop :=
  0 < w ∧ 0 < h ∧ 4 * w ≤ stride ∧ (h - 1) * stride + 4 * w ≤ acc

/-- The final accessible byte index is bounded by the accessible size. -/
theorem padded_last_byte (w h stride acc : Nat) (hp : paddedOk w h stride acc) :
    (h - 1) * stride + 4 * w ≤ acc := by
  obtain ⟨_, _, _, hc⟩ := hp
  exact hc

theorem padded_one_short (w h stride acc : Nat) (e : (h - 1) * stride + 4 * w = acc + 1) :
    ¬ paddedOk w h stride acc := by
  intro ⟨_, _, _, hc⟩
  omega

theorem padded_u128 (w h stride : Nat) (hw : w ≤ U32) (hh : h ≤ M) (hs : stride ≤ M) :
    (h - 1) * stride + 4 * w < U128 := by
  have h1 : (h - 1) * stride ≤ M * M := Nat.mul_le_mul (by omega) hs
  have h2 : M * M + 4 * U32 < U128 := by decide
  omega

/-! ## Presentation decisions -/

inductive Dec | wait | show | look
  deriving DecidableEq

def presentDecision (e p o res : Nat) (pinned : Bool) : Dec :=
  if e < p - o then Dec.wait
  else if pinned = false ∧ res < e - (p - o) then Dec.look
  else Dec.show

theorem initial_decision_wait (e p o res : Nat) (pin : Bool) :
    presentDecision e p o res pin = Dec.wait ↔ e < p - o := by
  unfold presentDecision
  by_cases h1 : e < p - o
  · rw [if_pos h1]
    exact ⟨fun _ => h1, fun _ => rfl⟩
  · rw [if_neg h1]
    by_cases h2 : pin = false ∧ res < e - (p - o)
    · rw [if_pos h2]
      exact ⟨fun h => Dec.noConfusion h, fun h => absurd h h1⟩
    · rw [if_neg h2]
      exact ⟨fun h => Dec.noConfusion h, fun h => absurd h h1⟩

theorem initial_decision_look (e p o res : Nat) (pin : Bool) :
    presentDecision e p o res pin = Dec.look ↔
      ((¬ e < p - o) ∧ (pin = false ∧ res < e - (p - o))) := by
  unfold presentDecision
  by_cases h1 : e < p - o
  · rw [if_pos h1]
    exact ⟨fun h => Dec.noConfusion h, fun h => absurd h1 h.1⟩
  · rw [if_neg h1]
    by_cases h2 : pin = false ∧ res < e - (p - o)
    · rw [if_pos h2]
      exact ⟨fun _ => ⟨h1, h2⟩, fun _ => rfl⟩
    · rw [if_neg h2]
      exact ⟨fun h => Dec.noConfusion h, fun h => absurd h.2 h2⟩

/-- Lateness equal to the resolution is not late. -/
theorem initial_decision_boundary (e p o res : Nat) (pin : Bool)
    (h1 : ¬ e < p - o) (h2 : e - (p - o) ≤ res) : presentDecision e p o res pin = Dec.show := by
  have h3 : ¬ (pin = false ∧ res < e - (p - o)) := by
    intro h
    have h4 := h.2
    omega
  unfold presentDecision
  rw [if_neg h1, if_neg h3]

theorem initial_decision_pinned (e p o res : Nat) (h1 : ¬ e < p - o) :
    presentDecision e p o res true = Dec.show := by
  have h3 : ¬ (true = false ∧ res < e - (p - o)) := fun h => Bool.noConfusion h.1
  unfold presentDecision
  rw [if_neg h1, if_neg h3]

/-- The first Rust vectors: 99 waits for 100; 667 shows for 333/334; 668 looks ahead. -/
theorem rust_wait_99 : presentDecision 99 100 0 100 false = Dec.wait := by decide
theorem rust_show_667 : presentDecision 667 333 0 334 false = Dec.show := by decide
theorem rust_look_668 : presentDecision 668 333 0 334 false = Dec.look := by decide

def wakeDecision (e due : Nat) : Dec := if e < due then Dec.wait else Dec.show

theorem wake_decision_wait (e due : Nat) : wakeDecision e due = Dec.wait ↔ e < due := by
  unfold wakeDecision
  by_cases h : e < due
  · rw [if_pos h]
    exact ⟨fun _ => h, fun _ => rfl⟩
  · rw [if_neg h]
    exact ⟨fun h' => Dec.noConfusion h', fun h' => absurd h' h⟩

/-- A due frame is shown after a wake regardless of how late the wake was. -/
theorem wake_decision (e due : Nat) (h : due ≤ e) : wakeDecision e due = Dec.show := by
  have h' : ¬ e < due := by omega
  unfold wakeDecision
  rw [if_neg h']

/-! ## Delayed drop -/

inductive Kind | frame | eof | failure
  deriving DecidableEq

def dropIfNewer (k : Kind) (validSuccessor : Bool) : Bool :=
  decide (k = Kind.frame) && validSuccessor

theorem drop_requires_newer (k : Kind) (v : Bool) (h : dropIfNewer k v = true) :
    k = Kind.frame ∧ v = true := by
  simpa [dropIfNewer] using h

theorem drop_iff (k : Kind) (v : Bool) : dropIfNewer k v = true ↔ (k = Kind.frame ∧ v = true) := by
  simp [dropIfNewer]

/-- Whole timing decision: drop iff playing, unpinned, late and a validated newer frame. -/
def timingDrop (playing pinned : Bool) (e p o res : Nat) (k : Kind) (v : Bool) : Bool :=
  playing && decide (presentDecision e p o res pinned = Dec.look) && dropIfNewer k v

theorem timing_drop_iff (playing pinned : Bool) (e p o res : Nat) (k : Kind) (v : Bool) :
    timingDrop playing pinned e p o res k v = true ↔
      (playing = true ∧ pinned = false ∧ ¬ e < p - o ∧ res < e - (p - o) ∧ k = Kind.frame ∧ v = true) := by
  unfold timingDrop
  rw [Bool.and_eq_true, Bool.and_eq_true, decide_eq_true_eq, drop_iff, initial_decision_look]
  constructor
  · rintro ⟨⟨hp, h1, h2, h3⟩, h4, h5⟩
    exact ⟨hp, h2, h1, h3, h4, h5⟩
  · rintro ⟨hp, h2, h1, h3, h4, h5⟩
    exact ⟨⟨hp, h1, h2, h3⟩, h4, h5⟩

inductive Look | releaseCandidate | showCandidate
  deriving DecidableEq

/-- What the reducer does with the lookahead read. -/
def lookahead (k : Kind) (v : Bool) : Look :=
  if dropIfNewer k v = true then Look.releaseCandidate else Look.showCandidate

theorem terminal_preserves_candidate (k : Kind) (v : Bool) (h : k ≠ Kind.frame ∨ v = false) :
    lookahead k v = Look.showCandidate := by
  have hn : ¬ dropIfNewer k v = true := by
    intro hd
    obtain ⟨hk, hv⟩ := drop_requires_newer k v hd
    rcases h with h | h
    · exact h hk
    · rw [hv] at h
      exact Bool.noConfusion h
  simp [lookahead, hn]

theorem lookahead_release_needs_newer (k : Kind) (v : Bool) (h : lookahead k v = Look.releaseCandidate) :
    k = Kind.frame ∧ v = true := by
  unfold lookahead at h
  by_cases hd : dropIfNewer k v = true
  · exact drop_requires_newer k v hd
  · simp [hd] at h

end Emaki.MediaPlayback

#print axioms Emaki.MediaPlayback.M_val
#print axioms Emaki.MediaPlayback.grid_le
#print axioms Emaki.MediaPlayback.grid_saturates
#print axioms Emaki.MediaPlayback.grid_exact
#print axioms Emaki.MediaPlayback.slot_mul_fits
#print axioms Emaki.MediaPlayback.u64_u32_fits
#print axioms Emaki.MediaPlayback.successor_none_iff
#print axioms Emaki.MediaPlayback.successor_checked
#print axioms Emaki.MediaPlayback.ceil_char
#print axioms Emaki.MediaPlayback.estimate_ceil
#print axioms Emaki.MediaPlayback.estimate_le
#print axioms Emaki.MediaPlayback.estimate_zero
#print axioms Emaki.MediaPlayback.seek_floor
#print axioms Emaki.MediaPlayback.seek_clamped
#print axioms Emaki.MediaPlayback.seek_le_floor
#print axioms Emaki.MediaPlayback.position_zero_rate
#print axioms Emaki.MediaPlayback.position_is_grid
#print axioms Emaki.MediaPlayback.rust_last_1000
#print axioms Emaki.MediaPlayback.rust_last_1001
#print axioms Emaki.MediaPlayback.rust_seek_500
#print axioms Emaki.MediaPlayback.rust_seek_550
#print axioms Emaki.MediaPlayback.rust_seek_5000
#print axioms Emaki.MediaPlayback.packed_fits
#print axioms Emaki.MediaPlayback.packed_rejects_over
#print axioms Emaki.MediaPlayback.padded_last_byte
#print axioms Emaki.MediaPlayback.padded_one_short
#print axioms Emaki.MediaPlayback.padded_u128
#print axioms Emaki.MediaPlayback.initial_decision_wait
#print axioms Emaki.MediaPlayback.initial_decision_look
#print axioms Emaki.MediaPlayback.initial_decision_boundary
#print axioms Emaki.MediaPlayback.initial_decision_pinned
#print axioms Emaki.MediaPlayback.rust_wait_99
#print axioms Emaki.MediaPlayback.rust_show_667
#print axioms Emaki.MediaPlayback.rust_look_668
#print axioms Emaki.MediaPlayback.wake_decision_wait
#print axioms Emaki.MediaPlayback.wake_decision
#print axioms Emaki.MediaPlayback.drop_requires_newer
#print axioms Emaki.MediaPlayback.drop_iff
#print axioms Emaki.MediaPlayback.timing_drop_iff
#print axioms Emaki.MediaPlayback.terminal_preserves_candidate
#print axioms Emaki.MediaPlayback.lookahead_release_needs_newer
