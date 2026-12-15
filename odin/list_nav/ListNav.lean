/-
  ListNav.lean: mathematical contract of odin/list_nav with proofs.

  Pure definitions and theorems over unbounded `Int` and `Option Int`. The
  Odin procedures `list_key`, `step_index` and `activation_target_flags` are
  checked against these definitions by `Oracle.lean`, which evaluates them on
  the same vectors as the native package (check.py compares case by case).

  Proved, for every Int input (no case is sampled):

    * list_key: composition passes everything, Enter always activates, plain
      Up/Down move, modified Up/Down and all other keys pass;
    * step: absent exactly when n <= 0; every result is in 0 <= r < n; a
      missing or negative selection starts at 0 (forward) or n - 1 (backward);
      a stale index at or above n lands on n - 1 in both directions; edges are
      stable; in range it moves by exactly one; a singleton returns 0;
    * no overflow: for ANY signed bounds lo <= -1, 1 <= hi and any n <= hi,
      every operand and result of the executed `n - 1`, `i + 1` and `i - 1`
      is representable, and the guards that precede each of them are exactly
      the branch conditions of the definition;
    * activation: no row when the rows do not match or n <= 0 (stale rows
      never activate); a valid selection wins over the fallback whatever the
      query; otherwise row 0 exactly when the query is nonempty; every result
      is in range.

  Not covered here (checked by native tests, the Rust comparison and replay):
  the correspondence between these definitions and the Odin source, byte
  equality of strings (the caller supplies it as `eligible`) and machine
  execution. No sorry, admit or axiom is used.
-/

namespace ListNav

/-! ## Key routing -/

inductive Key where
  | other
  | up
  | down
  | enter
  deriving DecidableEq, Repr

inductive Cmd where
  | pass
  | up
  | down
  | activate
  deriving DecidableEq, Repr

def listKey (k : Key) (modified composing : Bool) : Cmd :=
  if composing then Cmd.pass
  else
    match k with
    | Key.enter => Cmd.activate
    | Key.up => if modified then Cmd.pass else Cmd.up
    | Key.down => if modified then Cmd.pass else Cmd.down
    | Key.other => Cmd.pass

theorem listKey_composing (k : Key) (m : Bool) : listKey k m true = Cmd.pass := by
  simp [listKey]

theorem listKey_enter (m : Bool) : listKey Key.enter m false = Cmd.activate := by
  simp [listKey]

theorem listKey_up_plain : listKey Key.up false false = Cmd.up := by
  simp [listKey]

theorem listKey_down_plain : listKey Key.down false false = Cmd.down := by
  simp [listKey]

theorem listKey_up_modified : listKey Key.up true false = Cmd.pass := by
  simp [listKey]

theorem listKey_down_modified : listKey Key.down true false = Cmd.pass := by
  simp [listKey]

theorem listKey_other (m c : Bool) : listKey Key.other m c = Cmd.pass := by
  cases c <;> simp [listKey]

/-! ## Stepping -/

/-- A missing selection reads as -1; every negative index is unselected. -/
def sel (c : Option Int) : Int :=
  match c with
  | none => -1
  | some i => i

def stepFwd (i n : Int) : Int :=
  if i < 0 then 0
  else if n ≤ i then n - 1
  else if i = n - 1 then n - 1
  else i + 1

def stepBack (i n : Int) : Int :=
  if i < 0 then n - 1
  else if n ≤ i then n - 1
  else if i = 0 then 0
  else i - 1

def step (c : Option Int) (n : Int) (fwd : Bool) : Option Int :=
  if n ≤ 0 then none
  else
    match fwd with
    | true => some (stepFwd (sel c) n)
    | false => some (stepBack (sel c) n)

theorem stepFwd_ge (i n : Int) (hn : 0 < n) : 0 ≤ stepFwd i n := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepFwd_lt (i n : Int) (hn : 0 < n) : stepFwd i n < n := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_ge (i n : Int) (hn : 0 < n) : 0 ≤ stepBack i n := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem stepBack_lt (i n : Int) (hn : 0 < n) : stepBack i n < n := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem stepFwd_unselected (i n : Int) (h : i < 0) : stepFwd i n = 0 := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_unselected (i n : Int) (h : i < 0) : stepBack i n = n - 1 := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem stepFwd_stale (i n : Int) (h : n ≤ i) (hn : 0 < n) : stepFwd i n = n - 1 := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_stale (i n : Int) (h : n ≤ i) (hn : 0 < n) : stepBack i n = n - 1 := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem stepFwd_edge (i n : Int) (h0 : 0 ≤ i) (h1 : i = n - 1) : stepFwd i n = n - 1 := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_edge (n : Int) (hn : 0 < n) : stepBack 0 n = 0 := by
  unfold stepBack
  repeat' split
  all_goals omega

/-- In range, forward moves exactly one row up unless that leaves the list. -/
theorem stepFwd_moves (i n : Int) (h0 : 0 ≤ i) (h1 : i < n) :
    stepFwd i n = i + 1 ↔ i + 1 < n := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_moves (i n : Int) (h0 : 0 < i) (h1 : i < n) : stepBack i n = i - 1 := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem stepFwd_singleton (i : Int) : stepFwd i 1 = 0 := by
  unfold stepFwd
  repeat' split
  all_goals omega

theorem stepBack_singleton (i : Int) : stepBack i 1 = 0 := by
  unfold stepBack
  repeat' split
  all_goals omega

theorem step_nonpos (c : Option Int) (n : Int) (f : Bool) (h : n ≤ 0) : step c n f = none := by
  simp [step, h]

theorem step_true (c : Option Int) (n : Int) (hn : 0 < n) :
    step c n true = some (stepFwd (sel c) n) := by
  simp [step, show ¬ n ≤ 0 by omega]

theorem step_false (c : Option Int) (n : Int) (hn : 0 < n) :
    step c n false = some (stepBack (sel c) n) := by
  simp [step, show ¬ n ≤ 0 by omega]

/-- Absent exactly for a nonpositive length. -/
theorem step_none_iff (c : Option Int) (n : Int) (f : Bool) :
    step c n f = none ↔ n ≤ 0 := by
  constructor
  · intro h
    by_cases hn : n ≤ 0
    · exact hn
    have hp : 0 < n := by omega
    cases f
    · rw [step_false c n hp] at h
      cases h
    · rw [step_true c n hp] at h
      cases h
  · intro h
    exact step_nonpos c n f h

/-- Every returned index is a row. -/
theorem step_bound (c : Option Int) (n : Int) (f : Bool) (r : Int)
    (h : step c n f = some r) : 0 ≤ r ∧ r < n := by
  by_cases hn : n ≤ 0
  · rw [step_nonpos c n f hn] at h
    cases h
  · have hp : 0 < n := by omega
    cases f
    · rw [step_false c n hp] at h
      have e := Option.some.inj h
      have h1 := stepBack_ge (sel c) n hp
      have h2 := stepBack_lt (sel c) n hp
      omega
    · rw [step_true c n hp] at h
      have e := Option.some.inj h
      have h1 := stepFwd_ge (sel c) n hp
      have h2 := stepFwd_lt (sel c) n hp
      omega

/-- The representable range of a signed machine integer: any bounds with
    -1, 0 and 1 inside. Every executed subtraction or addition has its operands
    and result inside the bounds, and the result is a row. -/
theorem step_no_overflow (lo hi i n : Int) (hlo : lo ≤ -1) (_hhi : 1 ≤ hi)
    (hn0 : 0 < n) (hnh : n ≤ hi) :
    (lo ≤ n - 1 ∧ n - 1 ≤ hi ∧ 0 ≤ n - 1 ∧ n - 1 < n) ∧
    (0 ≤ i → i < n - 1 → lo ≤ i + 1 ∧ i + 1 ≤ hi ∧ i + 1 < n) ∧
    (0 < i → i < n → lo ≤ i - 1 ∧ i - 1 ≤ hi ∧ 0 ≤ i - 1) := by
  refine ⟨by omega, fun h1 h2 => by omega, fun h1 h2 => by omega⟩

/-- The results are representable whenever the length is. -/
theorem step_repr (lo hi : Int) (c : Option Int) (n : Int) (f : Bool) (r : Int)
    (hlo : lo ≤ 0) (hnh : n ≤ hi) (h : step c n f = some r) : lo ≤ r ∧ r ≤ hi := by
  have b := step_bound c n f r h
  omega

/-! ## Activation -/

def fallback (nonempty : Bool) : Option Int :=
  match nonempty with
  | true => some 0
  | false => none

def activation (eligible nonempty : Bool) (s : Option Int) (n : Int) : Option Int :=
  if eligible = true ∧ 0 < n then
    if 0 ≤ sel s ∧ sel s < n then some (sel s) else fallback nonempty
  else none

theorem fallback_inv (b : Bool) (r : Int) (h : fallback b = some r) : r = 0 := by
  cases b <;> simp [fallback] at h <;> omega

/-- Rows that do not belong to the typed query never activate. -/
theorem act_ineligible (ne : Bool) (s : Option Int) (n : Int) :
    activation false ne s n = none := by
  simp [activation]

theorem act_empty (e ne : Bool) (s : Option Int) (n : Int) (h : n ≤ 0) :
    activation e ne s n = none := by
  have hn : ¬ 0 < n := by omega
  simp [activation, hn]

/-- A valid selection wins over the fallback, for either query. -/
theorem act_valid (ne : Bool) (s : Option Int) (n : Int) (hn : 0 < n)
    (h0 : 0 ≤ sel s) (h1 : sel s < n) :
    activation true ne s n = some (sel s) := by
  unfold activation
  split
  · split
    · rfl
    · rename_i hv
      exact (hv ⟨h0, h1⟩).elim
  · rename_i hc
    exact (hc ⟨rfl, hn⟩).elim

/-- Without a valid selection the result is the fallback: row 0 iff the query
    is nonempty. -/
theorem act_fallback (ne : Bool) (s : Option Int) (n : Int) (hn : 0 < n)
    (hv : ¬ (0 ≤ sel s ∧ sel s < n)) :
    activation true ne s n = fallback ne := by
  simp [activation, hn, hv]

theorem act_fallback_nonempty (s : Option Int) (n : Int) (hn : 0 < n)
    (hv : ¬ (0 ≤ sel s ∧ sel s < n)) :
    activation true true s n = some 0 := by
  exact (act_fallback true s n hn hv).trans rfl

theorem act_fallback_blank (s : Option Int) (n : Int) (hn : 0 < n)
    (hv : ¬ (0 ≤ sel s ∧ sel s < n)) :
    activation true false s n = none := by
  exact (act_fallback false s n hn hv).trans rfl

/-- An absent selection is never valid. -/
theorem sel_none_invalid (n : Int) : ¬ (0 ≤ sel none ∧ sel none < n) := by
  show ¬ (0 ≤ (-1 : Int) ∧ (-1 : Int) < n)
  omega

theorem sel_some (i : Int) : sel (some i) = i := rfl

/-- Every activation result is a row. -/
theorem act_bound (e ne : Bool) (s : Option Int) (n r : Int)
    (h : activation e ne s n = some r) : 0 ≤ r ∧ r < n := by
  unfold activation at h
  split at h
  · rename_i hc
    have hn : 0 < n := hc.2
    split at h
    · rename_i hv
      have e1 := Option.some.inj h
      omega
    · have e1 := fallback_inv ne r h
      omega
  · cases h

end ListNav
