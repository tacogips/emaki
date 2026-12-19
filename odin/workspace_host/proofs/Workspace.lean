namespace Emaki.Workspace

-- Rows are (positive lifetime key, interned title). Zero requests fallback.
def lookup (title : Nat) : List (Nat × Nat) → Nat
  | [] => 0
  | (k,t) :: xs => if title ≠ 0 ∧ t = title then k else lookup title xs

def choose (title : Nat) (rows : List (Nat × Nat)) : Nat :=
  match rows with
  | [] => 0
  | (k,t) :: xs =>
    let hit := lookup title ((k,t) :: xs)
    if hit = 0 then k else hit

theorem lookup_first (q k : Nat) (xs : List (Nat × Nat)) (hq : q ≠ 0) :
    lookup q ((k,q) :: xs) = k := by
  simp [lookup, hq]

theorem lookup_member (q : Nat) (xs : List (Nat × Nat)) (h : lookup q xs ≠ 0) :
    (lookup q xs, q) ∈ xs := by
  induction xs with
  | nil => simp [lookup] at h
  | cons a xs ih =>
    obtain ⟨k,t⟩ := a
    simp only [lookup] at h ⊢
    by_cases e : q ≠ 0 ∧ t = q
    · rw [ite_eq_left e]
      exact List.mem_cons.mpr (Or.inl (by rw [e.2]))
    · rw [ite_eq_right e] at h ⊢
      exact List.mem_cons.mpr (Or.inr (ih h))

theorem lookup_present (q : Nat) (xs : List (Nat × Nat)) (hq : q ≠ 0)
    (positive : ∀ a ∈ xs, a.1 ≠ 0) (found : ∃ k, (k,q) ∈ xs) :
    lookup q xs ≠ 0 := by
  induction xs with
  | nil => simp at found
  | cons a xs ih =>
    obtain ⟨k,t⟩ := a
    by_cases e : t = q
    · simpa [lookup, hq, e] using positive (k,t) (by simp)
    · rw [lookup, ite_eq_right (by simp [e])]
      apply ih
      · intro b hb
        exact positive b (List.mem_cons_of_mem _ hb)
      · obtain ⟨j,hj⟩ := found
        rcases List.mem_cons.mp hj with he | hm
        · exact False.elim (e (congrArg Prod.snd he).symm)
        · exact ⟨j,hm⟩

theorem choose_live (q k t : Nat) (xs : List (Nat × Nat)) :
    choose q ((k,t)::xs) = k ∨
    (choose q ((k,t)::xs),q) ∈ ((k,t)::xs) := by
  simp only [choose]
  split
  · exact Or.inl rfl
  · exact Or.inr (lookup_member _ _ (by assumption))

theorem missing_first (q k t : Nat) (xs : List (Nat × Nat))
    (h : ∀ i, (i,q) ∉ ((k,t)::xs)) : choose q ((k,t)::xs) = k := by
  have z : lookup q ((k,t)::xs) = 0 := by
    apply Classical.byContradiction
    intro hn
    exact h _ (lookup_member _ _ hn)
  simp [choose, z]

-- tier 0 offscreen, 1 overscan, 2 active. Clip is independent.
def mounted (live tier : Nat) : Nat :=
  if live = 1 ∧ (tier = 1 ∨ tier = 2) then 1 else 0

def paint (live tier clip : Nat) : Nat :=
  if mounted live tier = 1 ∧ clip = 1 then 1 else 0

theorem paint_exact (l t c : Nat) :
    paint l t c = 1 ↔ l = 1 ∧ (t = 1 ∨ t = 2) ∧ c = 1 := by
  grind [paint, mounted]

-- Checked against the current registration, even for a captured continuation.
def effective (key selected active live tier : Nat) : Nat :=
  if active = 1 ∧ mounted live tier = 1 ∧ selected = key then key else 0

def route (key requested owner : Nat) : Nat :=
  if requested = key ∧ owner = key then key else 0

theorem keyboard_exact (k q s a l t : Nat) (hk : k ≠ 0) :
    route k q (effective k s a l t) = k ↔
    q = k ∧ a = 1 ∧ l = 1 ∧ (t = 1 ∨ t = 2) ∧ s = k := by
  unfold route effective mounted
  grind

def pointerOwner (held hit : Nat) : Nat := if held = 0 then hit else held

theorem capture_unique (k q held hit : Nat) (h : held ≠ 0)
    (ok : route k q (pointerOwner held hit) ≠ 0) :
    q = held ∧ k = held := by
  unfold route pointerOwner at ok
  grind

-- The native boundary admits only preserved primary-button continuations.
def primaryContinuation (button up held : Nat) : Nat :=
  if button = 0 ∧ (up = 1 ∨ held = 1) then 1 else 0

theorem foreign_never_continues (b u h : Nat) (hb : b ≠ 0) :
    primaryContinuation b u h = 0 := by simp [primaryContinuation, hb]

theorem lost_primary_never_moves (b : Nat) : primaryContinuation b 0 0 = 0 := by
  simp [primaryContinuation]

-- One pane's two slots. Zero is free. The issuer never reuses a serial.
structure Ledger where
  x : Nat
  y : Nat
  issued : Nat
  retired : Nat

def unitDebt (x : Nat) : Nat := if x = 0 then 0 else 1
def debt (s : Ledger) : Nat := unitDebt s.x + unitDebt s.y
def maxSerial : Nat := 18446744073709551615

def valid (s : Ledger) : Prop :=
  s.issued = s.retired + debt s ∧ s.x ≤ s.issued ∧ s.y ≤ s.issued ∧
  (s.x = 0 ∨ s.x ≠ s.y) ∧ s.issued ≤ maxSerial

inductive Admission where
  | limit | pressure | issued
  deriving DecidableEq

def admit (s : Ledger) : Admission :=
  if s.issued ≥ maxSerial then .limit
  else if debt s = 2 then .pressure
  else .issued

def pin (s : Ledger) : Ledger :=
  if admit s ≠ .issued then s
  else if s.x = 0 then {s with x := s.issued + 1, issued := s.issued + 1}
  else if s.y = 0 then {s with y := s.issued + 1, issued := s.issued + 1}
  else s

def finish (s : Ledger) (ticket : Nat) : Ledger :=
  if ticket = 0 then s
  else if s.x = ticket then {s with x := 0, retired := s.retired + 1}
  else if s.y = ticket then {s with y := 0, retired := s.retired + 1}
  else s

theorem empty_valid : valid ⟨0,0,0,0⟩ := by simp [valid, debt, unitDebt]

theorem pin_valid (s : Ledger) (h : valid s) : valid (pin s) := by
  unfold pin admit
  repeat' split
  all_goals simp_all [valid, debt, unitDebt] <;> grind

theorem finish_valid (s : Ledger) (t : Nat) (h : valid s) : valid (finish s t) := by
  unfold finish
  repeat' split
  all_goals simp only [valid, debt, unitDebt] at * <;> grind

theorem pin_progress (s : Ledger) :
    (pin s).issued = s.issued + 1 ↔ s.issued < maxSerial ∧ debt s < 2 := by
  unfold pin admit debt unitDebt
  grind

theorem limit_exact (s : Ledger) : admit s = .limit ↔ maxSerial ≤ s.issued := by
  unfold admit
  grind

theorem pressure_exact (s : Ledger) :
    admit s = .pressure ↔ s.issued < maxSerial ∧ debt s = 2 := by
  unfold admit
  grind

theorem finish_exact (s : Ledger) (t : Nat) :
    (finish s t).retired = s.retired + 1 ↔ t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  unfold finish
  grind

theorem stale (s : Ledger) (t : Nat) (hx : s.x ≠ t) (hy : s.y ≠ t) :
    finish s t = s := by simp [finish, hx, hy]

theorem once (s : Ledger) (t : Nat) (h : valid s) :
    finish (finish s t) t = finish s t := by
  unfold valid at h
  unfold finish
  grind (splits := 30)

inductive Witness where
  | pending | discard | success | failure
  deriving DecidableEq

-- The adapter supplies the observed incarnation after validating the host lifetime,
-- physical slot and sequence. The ledger stores the reserved incarnation per ticket.
def classify (expected observed : Nat) (w : Witness) : Witness :=
  if expected = 0 ∨ observed ≠ expected then .pending else w

def settle (s : Ledger) (ticket expected observed : Nat) (w : Witness) : Ledger :=
  if classify expected observed w = .pending then s else finish s ticket

def acknowledge (s : Ledger) (ticket expected observed : Nat) (w : Witness) : Bool :=
  decide (classify expected observed w = .success ∧ (settle s ticket expected observed w).retired = s.retired + 1)

theorem settle_valid (s : Ledger) (t e i : Nat) (w : Witness) (h : valid s) :
    valid (settle s t e i w) := by
  unfold settle
  split
  · exact h
  · exact finish_valid s t h

theorem pending_keeps_debt (s : Ledger) (t e i : Nat) :
    settle s t e i .pending = s := by simp [settle, classify]

theorem mismatch_keeps_debt (s : Ledger) (t e i : Nat) (w : Witness) (h : i ≠ e) :
    settle s t e i w = s := by simp [settle, classify, h]

theorem retirement_exact (s : Ledger) (t e i : Nat) (w : Witness) :
    (settle s t e i w).retired = s.retired + 1 ↔
    e ≠ 0 ∧ i = e ∧ w ≠ .pending ∧ t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  rw [settle]
  split <;> simp_all [classify, finish_exact] <;> grind

theorem acknowledgement_exact (s : Ledger) (t e i : Nat) (w : Witness) :
    acknowledge s t e i w = true ↔
    e ≠ 0 ∧ i = e ∧ w = .success ∧ t ≠ 0 ∧ (s.x = t ∨ s.y = t) := by
  simp [acknowledge, retirement_exact, classify]
  grind

theorem ceiling_boundary :
    let s := Ledger.mk 0 0 (maxSerial - 1) (maxSerial - 1)
    let p := pin s
    let r := settle p maxSerial 7 7 .success
    p.x = maxSerial ∧ p.issued = maxSerial ∧ r.retired = maxSerial ∧
      debt r = 0 ∧ admit r = .limit := by decide

def release (closing permitted released : Nat) (s : Ledger) : Nat :=
  if closing = 1 ∧ permitted = 1 ∧ released = 0 ∧ debt s = 0 then 1 else 0

theorem release_after_last (c p r : Nat) (s : Ledger) (h : valid s) :
    release c p r s = 1 ↔ c = 1 ∧ p = 1 ∧ r = 0 ∧ s.issued = s.retired := by
  unfold valid at h
  unfold release
  split <;> omega

end Emaki.Workspace
