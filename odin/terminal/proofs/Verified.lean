/-
  Verified.lean: mathematical contract of the terminal shell editor core
  (odin/terminal: edit.odin, submit.odin, key.odin, session.odin).

  Scope. The theorems below are about `List Nat` (bytes) and `Nat` (offsets,
  serials, counters). They state, over every input:

    1. Containment. A replacement [f,t) accepted by the guard `P ≤ f ≤ t ≤ N`
       yields `D[0:f] ++ I ++ D[t:N]`, with length `N - (t - f) + |I|`, the first
       `P` bytes unchanged and the caret `f + |I|` inside the new document. A
       rejected edit is the identity. The same holds for every finite sequence of
       edits (`applySeq_prefix`).
    2. History. Browsing keeps `0 ≤ i < |H|`, Up saturates at zero, one Up then
       one Down restores the exact draft, idle Down and empty history are
       identities, and a history grows by one exactly for an accepted nonempty
       submission (`pushHist_*`).
    3. Authority and identity. In the request machine only an eligible submit in
       Ready emits work, at most one request is live, a matching completion
       consumes it exactly once, cancellation revokes it, stale, duplicate and
       post-close results leave the machine unchanged, Closed is absorbing, serials
       are never reused, and issued = accepted + revoked + live
       (`step_inv`, `emit_only_eligible`, `stale_identity`, `closed_absorbing`).

  Premises stated explicitly (not proved here): the document holds valid UTF-8 and
  `f`, `t` are scalar boundaries (the Odin guard checks both before this arithmetic
  applies and the bytes `I` are validated), and Odin `uint` arithmetic is checked
  against overflow (`Overflow` errors) so the `Nat` model is faithful.

  Not covered: native UTF-8 validation, SGR decoding, process scheduling or
  teardown, allocation, Vim motions, rendering or pixels. Those are checked by the
  Odin tests, Quint replay and the Metal gates.

  No `sorry`, no `admit`, no added axioms; core Lean only.
-/

namespace Terminal

/-! ### 1. Containment -/

/-- The replacement `D[0:f] ++ I ++ D[t:N]`. -/
def splice (d : List Nat) (f t : Nat) (i : List Nat) : List Nat :=
  d.take f ++ i ++ d.drop t

/-- The shell-line guard: `P ≤ f ≤ t ≤ N`. -/
def guard (p : Nat) (d : List Nat) (f t : Nat) : Prop :=
  p ≤ f ∧ f ≤ t ∧ t ≤ d.length

instance (p : Nat) (d : List Nat) (f t : Nat) : Decidable (guard p d f t) := by
  unfold guard; exact inferInstance

theorem take_append_le (a b : List Nat) :
    ∀ (n : Nat), n ≤ a.length → (a ++ b).take n = a.take n := by
  induction a with
  | nil =>
      intro n h
      have : n = 0 := by simp at h; omega
      subst this
      simp
  | cons x a ih =>
      intro n h
      cases n with
      | zero => simp
      | succ n =>
          have h' : n ≤ a.length := by simp at h; omega
          simp [ih n h']

theorem take_take_le (a : List Nat) :
    ∀ (n m : Nat), n ≤ m → (a.take m).take n = a.take n := by
  induction a with
  | nil => intro n m _; simp
  | cons x a ih =>
      intro n m h
      cases n with
      | zero => simp
      | succ n =>
          cases m with
          | zero => omega
          | succ m => simp [ih n m (by omega)]

/-- Splice length law: `N' = N - (t - f) + |I|`. -/
theorem splice_length (d i : List Nat) (f t : Nat) (h1 : f ≤ t) (h2 : t ≤ d.length) :
    (splice d f t i).length = d.length - (t - f) + i.length := by
  simp only [splice, List.length_append, List.length_take, List.length_drop]
  omega

/-- The protected prefix `D[0:P]` is unchanged by any guarded replacement. -/
theorem splice_prefix (d i : List Nat) (p f t : Nat) (hp : p ≤ f) (hf : f ≤ d.length) :
    (splice d f t i).take p = d.take p := by
  unfold splice
  have hl : p ≤ (d.take f).length := by
    simp only [List.length_take]; omega
  rw [List.append_assoc, take_append_le (d.take f) (i ++ d.drop t) p hl]
  exact take_take_le d p f hp

/-- The caret `f + |I|` lies inside the new document. -/
theorem splice_caret (d i : List Nat) (f t : Nat) (h1 : f ≤ t) (h2 : t ≤ d.length) :
    f + i.length ≤ (splice d f t i).length := by
  rw [splice_length d i f t h1 h2]
  omega

/-- The document never shrinks below `P`. -/
theorem splice_len_ge (d i : List Nat) (p f t : Nat) (hp : p ≤ f) (h1 : f ≤ t)
    (h2 : t ≤ d.length) : p ≤ (splice d f t i).length := by
  rw [splice_length d i f t h1 h2]
  omega

/-- One edit step: a rejected edit is the identity. -/
def applyEdit (p : Nat) (d : List Nat) (e : Nat × Nat × List Nat) : List Nat :=
  if guard p d e.1 e.2.1 then splice d e.1 e.2.1 e.2.2 else d

def applySeq (p : Nat) : List Nat → List (Nat × Nat × List Nat) → List Nat
  | d, [] => d
  | d, e :: es => applySeq p (applyEdit p d e) es

theorem applyEdit_reject (p : Nat) (d : List Nat) (e : Nat × Nat × List Nat)
    (h : ¬ guard p d e.1 e.2.1) : applyEdit p d e = d := by
  simp [applyEdit, h]

/-- One guarded edit preserves the protected prefix and `P ≤ N`. -/
theorem applyEdit_prefix (p : Nat) (d : List Nat) (e : Nat × Nat × List Nat)
    (hn : p ≤ d.length) :
    (applyEdit p d e).take p = d.take p ∧ p ≤ (applyEdit p d e).length := by
  by_cases h : guard p d e.1 e.2.1
  · obtain ⟨h1, h2, h3⟩ := h
    have hg : guard p d e.1 e.2.1 := ⟨h1, h2, h3⟩
    simp only [applyEdit, hg, ite_true]
    exact ⟨splice_prefix d e.2.2 p e.1 e.2.1 h1 (by omega),
      splice_len_ge d e.2.2 p e.1 e.2.1 h1 h2 h3⟩
  · rw [applyEdit_reject p d e h]
    exact ⟨rfl, hn⟩

/-- Invariant 1 over every finite edit sequence: the transcript `D[0:P]` is never
changed by any user edit sequence, accepted or rejected. -/
theorem applySeq_prefix (p : Nat) :
    ∀ (es : List (Nat × Nat × List Nat)) (d : List Nat), p ≤ d.length →
      (applySeq p d es).take p = d.take p ∧ p ≤ (applySeq p d es).length := by
  intro es
  induction es with
  | nil => intro d h; exact ⟨rfl, h⟩
  | cons e es ih =>
      intro d h
      obtain ⟨h1, h2⟩ := applyEdit_prefix p d e h
      obtain ⟨h3, h4⟩ := ih (applyEdit p d e) h2
      exact ⟨by simp only [applySeq]; rw [h3, h1], by simp only [applySeq]; exact h4⟩

/-! ### 2. History and draft -/

structure S where
  tail : List Nat
  hist : List (List Nat)
  idx : Option Nat
  draft : List Nat

/-- Up: first Up saves the tail and recalls the newest; further Up saturates at 0. -/
def up (s : S) : S :=
  if s.hist.length = 0 then s
  else
    match s.idx with
    | none =>
        { s with idx := some (s.hist.length - 1), draft := s.tail,
                 tail := s.hist.getD (s.hist.length - 1) [] }
    | some i => { s with idx := some (i - 1), tail := s.hist.getD (i - 1) [] }

/-- Down: advance, or restore the draft and leave browsing. Idle Down is identity. -/
def down (s : S) : S :=
  match s.idx with
  | none => s
  | some i =>
      if i + 1 < s.hist.length then
        { s with idx := some (i + 1), tail := s.hist.getD (i + 1) [] }
      else { s with idx := none, tail := s.draft }

def IdxOk (n : Nat) : Option Nat → Prop
  | none => True
  | some i => i < n

theorem up_bounds (s : S) (h : IdxOk s.hist.length s.idx) : IdxOk (up s).hist.length (up s).idx := by
  unfold up
  by_cases h0 : s.hist.length = 0
  · simp [h0] at *
    exact h
  · simp only [h0, ite_false]
    cases hi : s.idx with
    | none => simp [IdxOk]; omega
    | some i =>
        rw [hi] at h
        simp [IdxOk] at h ⊢
        omega

theorem down_bounds (s : S) (_h : IdxOk s.hist.length s.idx) :
    IdxOk (down s).hist.length (down s).idx := by
  unfold down
  cases hi : s.idx with
  | none => simp [IdxOk, hi]
  | some i =>
      by_cases hc : i + 1 < s.hist.length
      · simp [hc, IdxOk]
      · simp [hc, IdxOk]

/-- Up saturates at the oldest entry. -/
theorem up_saturates (s : S) (hn : s.hist.length ≠ 0) (hi : s.idx = some 0) :
    (up s).idx = some 0 := by
  simp [up, hn, hi]

/-- Idle Down is the identity. -/
theorem down_idle (s : S) (hi : s.idx = none) : down s = s := by
  simp [down, hi]

/-- An empty history makes Up the identity. -/
theorem up_empty (s : S) (h : s.hist.length = 0) : up s = s := by
  simp [up, h]

/-- One Up then one Down from idle restores the exact draft and leaves browsing. -/
theorem up_down_roundtrip (s : S) (n : Nat) (hl : s.hist.length = n + 1) (hi : s.idx = none) :
    (down (up s)).tail = s.tail ∧ (down (up s)).idx = none := by
  simp [up, down, hl, hi]

/-- A history grows by one exactly for an accepted nonempty submission. -/
def pushHist (h : List (List Nat)) (cmd : List Nat) : List (List Nat) :=
  if cmd = [] then h else h ++ [cmd]

theorem pushHist_length (h : List (List Nat)) (cmd : List Nat) :
    (pushHist h cmd).length = h.length + (if cmd = [] then 0 else 1) := by
  by_cases hc : cmd = []
  · simp [pushHist, hc]
  · simp [pushHist, hc]

theorem pushHist_changes_iff (h : List (List Nat)) (cmd : List Nat) :
    pushHist h cmd ≠ h ↔ cmd ≠ [] := by
  by_cases hc : cmd = []
  · simp [pushHist, hc]
  · constructor
    · intro _; exact hc
    · intro _ heq
      have := congrArg List.length heq
      simp [pushHist, hc] at this

/-! ### 3. Request authority, identity and cancellation -/

inductive Phase where
  | ready
  | running
  | cancelling
  | closed
  deriving DecidableEq

inductive Kind where
  | blank     -- empty line: LF and a prompt, no history, no request
  | localCmd  -- clear or a local diagnostic: history, no request
  | dispatch  -- one owned request for a runner
  deriving DecidableEq

structure M where
  phase : Phase
  live : Option Nat
  next : Nat
  issued : Nat
  accepted : Nat
  revoked : Nat
  hist : Nat

def init : M :=
  { phase := .ready, live := none, next := 1, issued := 0, accepted := 0, revoked := 0, hist := 0 }

/-- Events. `eligible` is the conjunction the Odin core evaluates itself: focused,
Insert, ordinary input owner, no Vim prompt and a fresh delivery serial. Typing,
paste, mark, recall, focus, redraw, output and Ex are `other`: they cannot submit. -/
inductive Ev where
  | submit (eligible : Bool) (k : Kind)
  | complete (id : Nat)
  | cancel
  | retire (id : Nat)
  | close
  | other

/-- The transition and whether a request was emitted. -/
def step (m : M) : Ev → M × Bool
  | .submit e k =>
      if m.phase = .ready ∧ e = true then
        match k with
        | .blank => (m, false)
        | .localCmd => ({ m with hist := m.hist + 1 }, false)
        | .dispatch =>
            ({ m with phase := .running, live := some m.next, next := m.next + 1,
                      issued := m.issued + 1, hist := m.hist + 1 }, true)
      else (m, false)
  | .complete id =>
      if m.phase = .running ∧ m.live = some id then
        ({ m with phase := .ready, live := none, accepted := m.accepted + 1 }, false)
      else (m, false)
  | .cancel =>
      if m.phase = .running then ({ m with phase := .cancelling }, false) else (m, false)
  | .retire id =>
      if m.phase = .cancelling ∧ m.live = some id then
        ({ m with phase := .ready, live := none, accepted := m.accepted + 1 }, false)
      else (m, false)
  | .close =>
      if m.phase = .closed then (m, false)
      else
        ({ m with phase := .closed, live := none,
                  revoked := m.revoked + (match m.live with | none => 0 | some _ => 1) }, false)
  | .other => (m, false)

def liveCount (m : M) : Nat :=
  match m.live with
  | none => 0
  | some _ => 1

/-- At most one live identity, always below `next`, and conservation of requests. -/
def Inv (m : M) : Prop :=
  (m.phase = .ready → m.live = none) ∧
  (m.phase = .closed → m.live = none) ∧
  ((m.phase = .running ∨ m.phase = .cancelling) → ∃ id, m.live = some id ∧ id < m.next) ∧
  m.issued = m.accepted + m.revoked + liveCount m

theorem init_inv : Inv init := by
  simp [Inv, init, liveCount]

theorem step_inv (m : M) (ev : Ev) (h : Inv m) : Inv (step m ev).1 := by
  obtain ⟨h1, h2, h3, h4⟩ := h
  cases ev with
  | submit e k =>
      by_cases hc : m.phase = .ready ∧ e = true
      · cases k
        · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
        · simp only [step, ite_eq_left hc]; exact ⟨h1, h2, h3, h4⟩
        · have hl := h1 hc.1
          simp [step, hc, Inv, liveCount]
          simp [liveCount, hl] at h4
          omega
      · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
  | complete id =>
      by_cases hc : m.phase = .running ∧ m.live = some id
      · simp [step, hc, Inv, liveCount]
        have := hc.2
        simp [liveCount, this] at h4
        omega
      · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
  | cancel =>
      by_cases hc : m.phase = .running
      · simp [step, hc, Inv]
        have := h3 (Or.inl hc)
        exact ⟨this, h4⟩
      · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
  | retire id =>
      by_cases hc : m.phase = .cancelling ∧ m.live = some id
      · simp [step, hc, Inv, liveCount]
        have := hc.2
        simp [liveCount, this] at h4
        omega
      · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
  | close =>
      by_cases hc : m.phase = .closed
      · simp [step, hc]; exact ⟨h1, h2, h3, h4⟩
      · cases hl : m.live with
        | none => simp [step, hc, Inv, liveCount, hl] at *; omega
        | some id => simp [step, hc, Inv, liveCount, hl] at *; omega
  | other => simp [step]; exact ⟨h1, h2, h3, h4⟩

/-- Only an eligible submit from Ready emits work. -/
theorem emit_only_eligible (m : M) (ev : Ev) (h : (step m ev).2 = true) :
    ∃ e k, ev = .submit e k ∧ m.phase = .ready ∧ e = true ∧ k = .dispatch := by
  cases ev with
  | submit e k =>
      by_cases hc : m.phase = .ready ∧ e = true
      · cases k
        · simp [step, hc] at h
        · simp [step, hc] at h
        · exact ⟨e, .dispatch, rfl, hc.1, hc.2, rfl⟩
      · simp [step, hc] at h
  | complete id => by_cases hc : m.phase = .running ∧ m.live = some id <;> simp [step, hc] at h
  | cancel => by_cases hc : m.phase = .running <;> simp [step, hc] at h
  | retire id => by_cases hc : m.phase = .cancelling ∧ m.live = some id <;> simp [step, hc] at h
  | close => by_cases hc : m.phase = .closed <;> simp [step, hc] at h
  | other => simp [step] at h

/-- Stale, duplicate, wrong-phase and post-close results change nothing. -/
theorem stale_identity (m : M) (id : Nat) (h : ¬ (m.phase = .running ∧ m.live = some id)) :
    (step m (.complete id)).1 = m := by
  simp [step, h]

theorem stale_retire (m : M) (id : Nat) (h : ¬ (m.phase = .cancelling ∧ m.live = some id)) :
    (step m (.retire id)).1 = m := by
  simp [step, h]

/-- A matching completion consumes the request exactly once. -/
theorem complete_consumes (m : M) (id : Nat) (hp : m.phase = .running) (hl : m.live = some id) :
    (step m (.complete id)).1.live = none ∧ (step m (.complete id)).1.phase = .ready ∧
      (step m (.complete id)).1.accepted = m.accepted + 1 := by
  simp [step, hp, hl]

/-- A second delivery of the same result is stale: it is the identity. -/
theorem complete_once (m : M) (id : Nat) (hp : m.phase = .running) (hl : m.live = some id) :
    (step (step m (.complete id)).1 (.complete id)).1 = (step m (.complete id)).1 := by
  apply stale_identity
  simp [step, hp, hl]

/-- Cancellation revokes authority: a result for the cancelled identity is stale. -/
theorem cancel_revokes (m : M) (id : Nat) (hp : m.phase = .running) :
    (step (step m .cancel).1 (.complete id)).1 = (step m .cancel).1 := by
  apply stale_identity
  simp [step, hp]

/-- Closed is absorbing: nothing changes the machine. -/
theorem closed_absorbing (m : M) (ev : Ev) (h : m.phase = .closed) : (step m ev).1 = m := by
  cases ev with
  | submit e k => simp [step, h]
  | complete id => simp [step, h]
  | cancel => simp [step, h]
  | retire id => simp [step, h]
  | close => simp [step, h]
  | other => simp [step]

/-- Typing, paste, mark, recall, focus, redraw, output and Ex never submit. -/
theorem other_never_emits (m : M) : step m .other = (m, false) := by
  simp [step]

/-- Serials are never reused: `next` never decreases and a live id is below it. -/
theorem next_monotone (m : M) (ev : Ev) : m.next ≤ (step m ev).1.next := by
  cases ev with
  | submit e k =>
      by_cases hc : m.phase = .ready ∧ e = true
      · cases k <;> simp [step, hc]
      · simp [step, hc]
  | complete id => by_cases hc : m.phase = .running ∧ m.live = some id <;> simp [step, hc]
  | cancel => by_cases hc : m.phase = .running <;> simp [step, hc]
  | retire id => by_cases hc : m.phase = .cancelling ∧ m.live = some id <;> simp [step, hc]
  | close => by_cases hc : m.phase = .closed <;> simp [step, hc]
  | other => simp [step]

/-- Only submit grows history; completion, cancellation, retirement and close do not. -/
theorem hist_only_by_submit (m : M) (ev : Ev) (h : ∀ e k, ev ≠ .submit e k) :
    (step m ev).1.hist = m.hist := by
  cases ev with
  | submit e k => exact absurd rfl (h e k)
  | complete id => by_cases hc : m.phase = .running ∧ m.live = some id <;> simp [step, hc]
  | cancel => by_cases hc : m.phase = .running <;> simp [step, hc]
  | retire id => by_cases hc : m.phase = .cancelling ∧ m.live = some id <;> simp [step, hc]
  | close => by_cases hc : m.phase = .closed <;> simp [step, hc]
  | other => simp [step]

end Terminal
