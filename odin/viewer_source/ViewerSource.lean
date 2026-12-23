import Std

/-!
Safety of live source replacement (odin/viewer_source). The model is the decision
level of `admit`, the commit step and the pending correction. The Quint model and the
replay in tests/viewer_source compare the production procedures case by case. This
file proves what must hold for every delivery sequence: refusal preserves committed
identity, accepted versions strictly increase and never wrap, the original correction
survives every event except an explicit scroll, a current publication and close,
including its entry identity, reads and aborts change nothing committed, and the
resolved line index is in range. Float geometry, allocation, FFI and GPU settlement
are outside this model and are covered by tests.
-/

namespace ViewerSource

/-- `entry` is the owning entry id and the line within it, when the source has entries. -/
structure Anchor where
  bottom : Bool
  line : Nat
  off : Nat
  entry : Option (Nat × Nat)
  deriving DecidableEq

structure St where
  live : Bool
  inCall : Bool
  work : Nat
  hasVer : Bool
  ver : Nat
  pending : Bool
  anc : Anchor
  serial : Nat
  deriving DecidableEq

inductive Ev where
  | begin (v : Nat) (metrics busy : Bool)
  | commit (v : Nat) (a : Anchor)
  | abort
  | scroll
  | publish (sr : Nat) (cur : Bool)
  | resize
  | stop
  | quiesce
  | close
  | workBegin
  | workEnd
  | read

/-- A producer version is newer when none was committed or it is strictly greater. -/
def newer (s : St) (v : Nat) : Bool := !s.hasVer || decide (s.ver < v)

def okCommit (s : St) (v : Nat) : Bool := s.live && newer s v

def admits (s : St) (v : Nat) (metrics busy : Bool) : Bool :=
  s.live && !s.inCall && decide (s.work = 0) && !busy && newer s v && metrics

/-- Outcome codes: 0 none, 1 proceed, 2 request display, 3 refused. -/
def beginS (s : St) (v : Nat) (metrics busy : Bool) : St × Nat :=
  if admits s v metrics busy = true then ({ s with inCall := true }, 1) else (s, 3)

def commitS (s : St) (v : Nat) (a : Anchor) : St × Nat :=
  if s.inCall = false then (s, 3)
  else if okCommit s v = true then
    ({ s with inCall := false, hasVer := true, ver := v, serial := s.serial + 1,
              pending := true, anc := if s.pending then s.anc else a }, 2)
  else ({ s with inCall := false }, 3)

def step (s : St) (e : Ev) : St × Nat :=
  match e with
  | .begin v m b => beginS s v m b
  | .commit v a => commitS s v a
  | .abort => ({ s with inCall := false }, 0)
  | .scroll => ({ s with pending := false }, 0)
  | .publish sr cur =>
    if cur && s.pending && decide (sr = s.serial) then ({ s with pending := false }, 0) else (s, 0)
  | .resize => (s, 0)
  | .stop => ({ s with live := false }, 0)
  | .quiesce => ({ s with live := false }, 0)
  | .close => ({ s with live := false, pending := false }, 0)
  | .workBegin => ({ s with work := s.work + 1 }, 0)
  | .workEnd => ({ s with work := s.work - 1 }, 0)
  | .read => (s, 0)

/-- Events that cannot cancel a pending correction: an obsolete publication keeps it. -/
def keepsOrigin (e : Ev) : Bool :=
  match e with
  | .scroll => false
  | .close => false
  | .publish _ cur => !cur
  | _ => true

def run : St → List Ev → St
  | s, [] => s
  | s, e :: es => run (step s e).1 es

theorem newer_gt (s : St) (v : Nat) (h : newer s v = true) (hh : s.hasVer = true) : s.ver < v := by
  simp [newer, hh] at h
  exact h

theorem okCommit_gt (s : St) (v : Nat) (h : okCommit s v = true) (hh : s.hasVer = true) :
    s.ver < v := by
  simp only [okCommit, Bool.and_eq_true] at h
  exact newer_gt s v h.2 hh

/-- A refused begin changes nothing: version, pending origin and flags stay. -/
theorem begin_refused_identity (s : St) (v : Nat) (m b : Bool)
    (h : (beginS s v m b).2 = 3) : (beginS s v m b).1 = s := by
  by_cases ha : admits s v m b = true
  · simp [beginS, ha] at h
  · simp [beginS, ha]

/-- Only a strict increase commits. -/
theorem commit_strict (s : St) (v : Nat) (a : Anchor) (h : (commitS s v a).2 = 2) :
    okCommit s v = true ∧ (commitS s v a).1.ver = v := by
  by_cases h1 : s.inCall = false
  · simp [commitS, h1] at h
  · by_cases h2 : okCommit s v = true
    · simp [commitS, h1, h2]
    · simp [commitS, h1, h2] at h

/-- A refused commit keeps the committed version and the pending origin. -/
theorem commit_refused_identity (s : St) (v : Nat) (a : Anchor) (h : (commitS s v a).2 = 3) :
    (commitS s v a).1.ver = s.ver ∧ (commitS s v a).1.hasVer = s.hasVer ∧
    (commitS s v a).1.pending = s.pending ∧ (commitS s v a).1.anc = s.anc := by
  by_cases h1 : s.inCall = false
  · simp [commitS, h1]
  · by_cases h2 : okCommit s v = true
    · simp [commitS, h1, h2] at h
    · simp [commitS, h1, h2]

/-- A commit never replaces an existing pending origin. -/
theorem commit_origin (s : St) (v : Nat) (a : Anchor) (hp : s.pending = true) :
    (commitS s v a).1.pending = true ∧ (commitS s v a).1.anc = s.anc := by
  by_cases h1 : s.inCall = false
  · simp [commitS, h1, hp]
  · by_cases h2 : okCommit s v = true
    · simp [commitS, h1, h2, hp]
    · simp [commitS, h1, h2, hp]

/-- The committed version never decreases and never disappears. -/
theorem commit_mono (s : St) (v : Nat) (a : Anchor) (hh : s.hasVer = true) :
    (commitS s v a).1.hasVer = true ∧ s.ver ≤ (commitS s v a).1.ver := by
  by_cases h1 : s.inCall = false
  · simp [commitS, h1, hh]
  · by_cases h2 : okCommit s v = true
    · have hg := okCommit_gt s v h2 hh
      have e : (commitS s v a).1.ver = v := by simp [commitS, h1, h2]
      have e2 : (commitS s v a).1.hasVer = true := by simp [commitS, h1, h2]
      exact ⟨e2, by rw [e]; omega⟩
    · simp [commitS, h1, h2, hh]

/-- At the maximum no newer value exists: nothing commits and nothing wraps. -/
theorem max_no_newer (s : St) (v bound : Nat) (hh : s.hasVer = true) (hv : s.ver = bound)
    (hle : v ≤ bound) : ¬ okCommit s v = true := by
  intro h
  have := okCommit_gt s v h hh
  omega

/-- Equal is a duplicate and lower is stale: neither is admitted. -/
theorem not_newer_not_admitted (s : St) (v : Nat) (m b : Bool) (hh : s.hasVer = true)
    (hle : v ≤ s.ver) : admits s v m b = false := by
  have hlt : ¬ s.ver < v := by omega
  have hn : newer s v = false := by simp [newer, hh, hlt]
  cases m <;> cases b <;> simp [admits, hn]

/-- Every event except scroll, close and a current publication keeps the original correction. -/
theorem step_keeps (s : St) (e : Ev) (hk : keepsOrigin e = true) (hp : s.pending = true) :
    (step s e).1.pending = true ∧ (step s e).1.anc = s.anc := by
  cases e with
  | begin _ _ _ =>
    simp only [step, beginS]
    split <;> simp [hp]
  | commit v a => exact commit_origin s v a hp
  | abort => simp [step, hp]
  | scroll => simp [keepsOrigin] at hk
  | publish _ _ =>
    simp [keepsOrigin] at hk
    simp [step, hk, hp]
  | resize => simp [step, hp]
  | stop => simp [step, hp]
  | quiesce => simp [step, hp]
  | close => simp [keepsOrigin] at hk
  | workBegin => simp [step, hp]
  | workEnd => simp [step, hp]
  | read => simp [step, hp]

/-- By induction over arbitrary deliveries: any run of events that never scrolls, closes
or publishes a current frame leaves the original line and offset available. -/
theorem run_keeps (es : List Ev) : ∀ s : St, (∀ e ∈ es, keepsOrigin e = true) →
    s.pending = true → (run s es).pending = true ∧ (run s es).anc = s.anc := by
  induction es with
  | nil => intro s _ hp; simp [run, hp]
  | cons e es ih =>
    intro s h hp
    have he : keepsOrigin e = true := h e (by simp)
    have hs := step_keeps s e he hp
    have hrest : ∀ x ∈ es, keepsOrigin x = true := fun x hx => h x (by simp [hx])
    have hi := ih (step s e).1 hrest hs.1
    simp only [run]
    exact ⟨hi.1, hi.2.trans hs.2⟩

theorem step_mono (s : St) (e : Ev) (hh : s.hasVer = true) :
    (step s e).1.hasVer = true ∧ s.ver ≤ (step s e).1.ver := by
  cases e with
  | begin _ _ _ =>
    simp only [step, beginS]
    split <;> simp [hh]
  | commit v a => exact commit_mono s v a hh
  | abort => simp [step, hh]
  | scroll => simp [step, hh]
  | publish _ _ =>
    simp only [step]
    split <;> simp [hh]
  | resize => simp [step, hh]
  | stop => simp [step, hh]
  | quiesce => simp [step, hh]
  | close => simp [step, hh]
  | workBegin => simp [step, hh]
  | workEnd => simp [step, hh]
  | read => simp [step, hh]

/-- Geometry reads and a refused staging that aborts. -/
def isRead (e : Ev) : Bool :=
  match e with
  | .read => true
  | .abort => true
  | _ => false

/-- By induction over any number of reads and aborts: committed identity and the
original correction are unchanged. -/
theorem run_reads_identity (es : List Ev) : ∀ s : St, (∀ e ∈ es, isRead e = true) →
    (run s es).ver = s.ver ∧ (run s es).hasVer = s.hasVer ∧
    (run s es).pending = s.pending ∧ (run s es).anc = s.anc := by
  induction es with
  | nil => intro s _; simp [run]
  | cons e es ih =>
    intro s h
    have he : isRead e = true := h e (by simp)
    have hrest : ∀ x ∈ es, isRead x = true := fun x hx => h x (by simp [hx])
    have hi := ih (step s e).1 hrest
    have hs : (step s e).1.ver = s.ver ∧ (step s e).1.hasVer = s.hasVer ∧
        (step s e).1.pending = s.pending ∧ (step s e).1.anc = s.anc := by
      cases e <;> simp [isRead] at he <;> simp [step]
    simp only [run]
    exact ⟨hi.1.trans hs.1, hi.2.1.trans hs.2.1, hi.2.2.1.trans hs.2.2.1, hi.2.2.2.trans hs.2.2.2⟩

/-- Over arbitrary deliveries accepted versions only increase and a committed version stays. -/
theorem run_mono (es : List Ev) : ∀ s : St, s.hasVer = true →
    (run s es).hasVer = true ∧ s.ver ≤ (run s es).ver := by
  induction es with
  | nil => intro s hh; simp [run, hh]
  | cons e es ih =>
    intro s hh
    have hs := step_mono s e hh
    have hi := ih (step s e).1 hs.1
    simp only [run]
    exact ⟨hi.1, Nat.le_trans hs.2 hi.2⟩

-- ---- resolved line index ---------------------------------------------------------

/-- The line used to restore a correction. Separate case for an empty document. -/
def idx (line count : Nat) : Nat :=
  if count = 0 then 0 else if line < count then line else count - 1

theorem idx_lt (line count : Nat) (h : 0 < count) : idx line count < count := by
  unfold idx
  split
  · omega
  · split <;> omega

theorem idx_present (line count : Nat) (h : line < count) : idx line count = line := by
  unfold idx
  have h0 : ¬ count = 0 := by omega
  simp only [h0, h, ↓reduceIte]

theorem idx_empty (line : Nat) : idx line 0 = 0 := by
  simp [idx]

/-- The placement of a saved line. `found` is the saved entry's first line and line
count in the new document. It is `none` when that entry is absent. -/
def place (line count rel : Nat) (found : Option (Nat × Nat)) : Nat :=
  if count = 0 then 0
  else match found with
    | some (first, n) => if n = 0 then idx line count else min (first + min rel (n - 1)) (count - 1)
    | none => idx line count

theorem place_empty (line rel : Nat) (found : Option (Nat × Nat)) : place line 0 rel found = 0 := by
  simp [place]

theorem place_missing (line count rel : Nat) : place line count rel none = idx line count := by
  by_cases h : count = 0
  · subst h
    rfl
  · simp only [place, h, ↓reduceIte]

theorem place_lt (line count rel : Nat) (found : Option (Nat × Nat)) (h : 0 < count) :
    place line count rel found < count := by
  have h0 : ¬ count = 0 := by omega
  cases found with
  | none =>
    simp only [place, h0, ↓reduceIte]
    exact idx_lt line count h
  | some p =>
    cases p with
    | mk first n =>
      by_cases hn : n = 0
      · simp only [place, h0, hn, ↓reduceIte]
        exact idx_lt line count h
      · simp only [place, h0, hn, ↓reduceIte]
        have := Nat.min_le_right (first + min rel (n - 1)) (count - 1)
        omega

/-- A present entry that fits is followed, clamped within itself. -/
theorem place_follows (line count rel first n : Nat) (hn : 0 < n) (hfit : first + n ≤ count) :
    place line count rel (some (first, n)) = first + min rel (n - 1) := by
  have h0 : ¬ count = 0 := by omega
  have hn0 : ¬ n = 0 := by omega
  have hr := Nat.min_le_right rel (n - 1)
  have hle : first + min rel (n - 1) ≤ count - 1 := by omega
  simp only [place, h0, hn0, ↓reduceIte]
  exact Nat.min_eq_left hle

-- ---- retained selection ----------------------------------------------------------

/-- One endpoint in its entry's content range `[first, last]`. `found` is `none`
when the entry disappeared. The offset is never clamped. -/
def resolveOffset (found : Option (Nat × Nat)) (off : Nat) : Option Nat :=
  match found with
  | some (first, last) => if first ≤ last ∧ off ≤ last - first then some (first + off) else none
  | none => none

/-- Both endpoints or the unanchored caret at zero. -/
def resolveSelection (a h : Option Nat) : (Nat × Nat) × Bool :=
  match a, h with
  | some x, some y => ((x, y), true)
  | _, _ => ((0, 0), false)

theorem resolveOffset_valid (first last off : Nat) (h1 : first ≤ last) (h2 : off ≤ last - first) :
    resolveOffset (some (first, last)) off = some (first + off) := by
  simp [resolveOffset, h1, h2]

theorem resolveOffset_in_entry (first last off pos : Nat)
    (h : resolveOffset (some (first, last)) off = some pos) :
    first ≤ pos ∧ pos ≤ last ∧ pos - first = off := by
  by_cases hc : first ≤ last ∧ off ≤ last - first
  · simp [resolveOffset, hc] at h
    omega
  · simp [resolveOffset, hc] at h

theorem resolveOffset_missing (off : Nat) : resolveOffset none off = none := by
  rfl

theorem resolveOffset_shortened (first last off : Nat) (h : last - first < off) :
    resolveOffset (some (first, last)) off = none := by
  have hn : ¬ off ≤ last - first := by omega
  simp [resolveOffset, hn]

theorem resolveSelection_lost (a h : Option Nat) (hl : a = none ∨ h = none) :
    resolveSelection a h = ((0, 0), false) := by
  cases a <;> cases h <;> simp [resolveSelection] at hl ⊢

theorem resolveSelection_directed (x y : Nat) : resolveSelection (some x) (some y) = ((x, y), true) := by
  rfl

-- ---- executable vectors ----------------------------------------------------------
-- The same vectors are asserted against the public Odin decisions in policy_test.odin.

def s0 : St :=
  { live := true, inCall := false, work := 0, hasVer := true, ver := 1, pending := false,
    anc := ⟨false, 0, 0, none⟩, serial := 0 }

example : (step s0 (.begin 3 true false)).2 = 1 := by decide
example : (step s0 (.begin 1 true false)).2 = 3 := by decide
example : (step s0 (.begin 0 true false)).2 = 3 := by decide
example : (step s0 (.begin 3 false false)).2 = 3 := by decide
example : (step s0 (.begin 3 true true)).2 = 3 := by decide
example : (step { s0 with inCall := true } (.begin 4 true false)).2 = 3 := by decide
example : (step { s0 with inCall := true } (.commit 3 ⟨false, 2, 7, none⟩)).1.anc
    = ⟨false, 2, 7, none⟩ := by decide
example : (step { s0 with inCall := true, pending := true, anc := ⟨false, 2, 7, some (9, 1)⟩ }
    (.commit 4 ⟨true, 0, 0, none⟩)).1.anc = ⟨false, 2, 7, some (9, 1)⟩ := by decide
example : (step { s0 with ver := 18446744073709551615 } (.begin 18446744073709551615 true false)).2 = 3 := by decide
example : (step { s0 with inCall := true } (.commit 18446744073709551615 ⟨true, 0, 0, none⟩)).1.ver
    = 18446744073709551615 := by decide
example : (step { s0 with pending := true, serial := 2 } (.publish 2 true)).1.pending = false := by decide
example : (step { s0 with pending := true, serial := 2 } (.publish 1 true)).1.pending = true := by decide
example : (step { s0 with pending := true, serial := 2 } (.publish 2 false)).1.pending = true := by decide
example : idx 9 8 = 7 := by decide
example : idx 2 12 = 2 := by decide
example : idx 5 0 = 0 := by decide
example : place 2 8 1 (some (3, 2)) = 4 := by decide
example : place 2 8 5 (some (3, 2)) = 4 := by decide
example : place 2 8 1 none = 2 := by decide
example : place 2 0 1 (some (3, 2)) = 0 := by decide
example : resolveOffset (some (18, 30)) 4 = some 22 := by decide
example : resolveOffset (some (18, 30)) 12 = some 30 := by decide
example : resolveOffset (some (18, 30)) 13 = none := by decide
example : resolveSelection (some 22) (some 9) = ((22, 9), true) := by decide
example : resolveSelection (some 22) none = ((0, 0), false) := by decide

end ViewerSource
