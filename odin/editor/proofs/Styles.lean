/-
  Styles.lean: the row-level edit certificate behind the engine's lexer
  invalidation (Odin `engine_apply_edit` publishing Transition{first, last, delta}
  and calling `hl.invalidate_from`), the deterministic-fold consequences, bounded
  catch-up progress and the reset/edit transition shape of decorations.

  Scope. A mathematical statement over rows `Nat → α` (each row is an LF-free
  line) and unbounded `Nat` counts, plus a byte-level LF-separated model
  (`edit_rows_certificate`, `edit_states_certificate`) proving that the numbers
  `engine_apply_edit` derives (first = line_at_offset(old, from), last =
  line_at_offset(new, from + |ins|), signed line-count delta) satisfy the
  splice premise. It does NOT cover native allocation, finite
  `uint` arithmetic, UTF-8 decoding, the tokenizer's correctness, the decoration
  mapping arithmetic (see odin/decor/proofs/Decor.lean) or any Odin API
  behaviour. Those are covered by tests and the bounded Quint replay.

  Row model. The old document has `n` rows `f`. An accepted edit replaces the
  `m ≥ 1` old rows starting at `first` by `m' ≥ 1` rows `g` (the rows touched by
  the edit: first is the old row at `from`, last = first + m' - 1 the new row at
  the end of the insertion). Every other row is shared: rows before `first`
  unchanged, rows after the replaced block shifted by delta = m' - m. `splice`
  is the new document; the theorems below state exactly the certificate.

  No `sorry`, no `admit`, no new axiom.
-/

namespace Emaki.Styles

/-! ## The edit certificate -/

/-- Rows of the new document. -/
def splice {α : Type} (f g : Nat → α) (first m m' i : Nat) : α :=
  if i < first then f i else if i < first + m' then g (i - first) else f (i - m' + m)

/-- Rows strictly before `first` are the old rows. -/
theorem splice_prefix {α : Type} (f g : Nat → α) (first m m' i : Nat)
    (h : i < first) : splice f g first m m' i = f i := by
  unfold splice
  rw [ite_eq_left h]

/-- Rows inside the replaced block come from the inserted rows. -/
theorem splice_mid {α : Type} (f g : Nat → α) (first m m' i : Nat)
    (h1 : first ≤ i) (h2 : i < first + m') :
    splice f g first m m' i = g (i - first) := by
  unfold splice
  rw [ite_eq_right (by omega), ite_eq_left h2]

/-- For every new row `i > last = first + m' - 1`, the row equals old row
`i - delta` where `delta = m' - m` (written `i - m' + m` over `Nat`). -/
theorem splice_suffix {α : Type} (f g : Nat → α) (first m m' i : Nat)
    (h : first + m' ≤ i) : splice f g first m m' i = f (i - m' + m) := by
  unfold splice
  rw [ite_eq_right (by omega), ite_eq_right (by omega)]

/-- Counting: when the replaced block fits in the old document, the new row
count is `n - m + m'` and the shared suffix has the same length on both sides. -/
theorem suffix_length {n m m' first : Nat} (h : first + m ≤ n) :
    (n - m + m') - (first + m') = n - (first + m) := by
  omega

/-! ## Lexer state as a deterministic fold -/

/-- `run step rows s0 i` is the state after scanning rows `[0, i)`: Highlight's
F(D, i). -/
def run {α σ : Type} (step : σ → α → σ) (rows : Nat → α) (s0 : σ) : Nat → σ
  | 0 => s0
  | i + 1 => step (run step rows s0 i) (rows i)

/-- Rows that agree below `bound` give equal states up to `bound`: exact prefix
checkpoints survive an edit at or after them. -/
theorem run_prefix {α σ : Type} (step : σ → α → σ) (f g : Nat → α) (s0 : σ) (bound : Nat)
    (hrows : ∀ j, j < bound → g j = f j) :
    ∀ i, i ≤ bound → run step g s0 i = run step f s0 i := by
  intro i
  induction i with
  | zero => intro _; rfl
  | succ k ih =>
    intro hk
    have h1 : k ≤ bound := by omega
    have h2 : k < bound := by omega
    show step (run step g s0 k) (g k) = step (run step f s0 k) (f k)
    rw [ih h1, hrows k h2]

/-- Equal state at aligned positions `p` (new) and `q` (old) plus identical rows
afterwards gives equal states at every later aligned pair: promoting a stale
checkpoint after an equality is sound. -/
theorem run_suffix {α σ : Type} (step : σ → α → σ) (f g : Nat → α) (s0 : σ) (p q : Nat)
    (heq : run step g s0 p = run step f s0 q)
    (hrows : ∀ k, g (p + k) = f (q + k)) :
    ∀ k, run step g s0 (p + k) = run step f s0 (q + k) := by
  intro k
  induction k with
  | zero => exact heq
  | succ k ih =>
    show step (run step g s0 (p + k)) (g (p + k)) = step (run step f s0 (q + k)) (f (q + k))
    rw [ih, hrows k]

/-- The engine certificate end to end: if the state after the replaced block
agrees with the old state after the old block, every later state equals the old
state shifted by delta. -/
theorem splice_states {α σ : Type} (step : σ → α → σ) (f g : Nat → α) (s0 : σ)
    (first m m' : Nat)
    (heq : run step (splice f g first m m') s0 (first + m') = run step f s0 (first + m)) :
    ∀ k, run step (splice f g first m m') s0 (first + m' + k) = run step f s0 (first + m + k) := by
  apply run_suffix step f (splice f g first m m') s0 (first + m') (first + m) heq
  intro k
  rw [splice_suffix f g first m m' (first + m' + k) (by omega)]
  have e : first + m' + k - m' + m = first + m + k := by omega
  rw [e]

/-! ## LF-separated byte model of the certificate

Text is a list of bytes (`Nat`, LF = 10). UTF-8 needs no extra case: an LF byte
never occurs inside a multi-byte scalar and offsets are natural byte counts.
`rowAt t i` is the i-th LF-free row of `t` (a document has one more row than
LFs; indexes past the end read as the empty row). `lineAt t p` is Odin's
`document_line_at_offset`: the number of LFs strictly before byte `p`. -/

/-- Number of LF bytes. -/
def lfc : List Nat → Nat
  | [] => 0
  | b :: t => (if b = 10 then 1 else 0) + lfc t

theorem lfc_append (A B : List Nat) : lfc (A ++ B) = lfc A + lfc B := by
  induction A with
  | nil => show lfc B = 0 + lfc B; omega
  | cons b t ih =>
    show (if b = 10 then 1 else 0) + lfc (t ++ B) = ((if b = 10 then 1 else 0) + lfc t) + lfc B
    rw [ih, Nat.add_assoc]

/-- The i-th row. -/
def rowAt : List Nat → Nat → List Nat
  | [], _ => []
  | b :: t, i =>
    if b = 10 then
      (match i with
        | 0 => []
        | j + 1 => rowAt t j)
    else
      (match i with
        | 0 => b :: rowAt t 0
        | j + 1 => rowAt t (j + 1))

/-- Row index containing byte offset `p`. -/
def lineAt (t : List Nat) (p : Nat) : Nat := lfc (t.take p)

/-- Number of rows. -/
def lineCount (t : List Nat) : Nat := lfc t + 1

/-- Rows strictly before the `lfc A`-th depend on `A` alone. -/
theorem rowAt_prefix (A B1 B2 : List Nat) :
    ∀ i, i < lfc A → rowAt (A ++ B1) i = rowAt (A ++ B2) i := by
  induction A with
  | nil => intro i h; exact absurd h (by simp [lfc])
  | cons b t ih =>
    intro i h
    by_cases hb : b = 10
    · have hl : lfc (b :: t) = 1 + lfc t := by simp [lfc, hb]
      cases i with
      | zero => simp [rowAt, hb]
      | succ j =>
        have hj : j < lfc t := by omega
        simp [rowAt, hb, ih j hj]
    · have hl : lfc (b :: t) = lfc t := by simp [lfc, hb]
      rw [hl] at h
      cases i with
      | zero =>
        simp [rowAt, hb, ih 0 h]
      | succ j =>
        simp [rowAt, hb, ih (j + 1) h]

/-- Rows after the one containing the join are those of the tail alone. -/
theorem rowAt_suffix (A B : List Nat) :
    ∀ j, 1 ≤ j → rowAt (A ++ B) (lfc A + j) = rowAt B j := by
  induction A with
  | nil => intro j _; show rowAt B (0 + j) = rowAt B j; rw [Nat.zero_add]
  | cons b t ih =>
    intro j hj
    obtain ⟨j', rfl⟩ : ∃ j', j = j' + 1 := ⟨j - 1, by omega⟩
    by_cases hb : b = 10
    · have hl : lfc (b :: t) = 1 + lfc t := by simp [lfc, hb]
      have hi : 1 + lfc t + (j' + 1) = (lfc t + (j' + 1)) + 1 := by omega
      rw [hl, hi]
      have h := ih (j' + 1) (by omega)
      simp [rowAt, hb, h]
    · have hl : lfc (b :: t) = lfc t := by simp [lfc, hb]
      have hi : lfc t + (j' + 1) = (lfc t + j') + 1 := by omega
      rw [hl, hi]
      have h := ih (j' + 1) (by omega)
      rw [hi] at h
      simp [rowAt, hb, h]

/-! An LF-separated edit `L ++ removed ++ R → L ++ ins ++ R` at `from = |L|`,
`to = |L| + |removed|`. Odin derives `first = lineAt old from`,
`last = lineAt new (from + |ins|)` and the signed `delta` of line counts. The
replaced block is `m = lineAt old to - first + 1` old rows and
`m' = last - first + 1` new rows. -/

/-- Taking exactly the length of the left operand returns it. -/
theorem take_length_append (A B : List Nat) : (A ++ B).take A.length = A := by
  induction A with
  | nil => rfl
  | cons a t ih =>
    show a :: (t ++ B).take t.length = a :: t
    rw [ih]

theorem edit_first (L removed ins R : List Nat) :
    lineAt (L ++ removed ++ R) L.length = lfc L ∧
    lineAt (L ++ ins ++ R) L.length = lfc L := by
  unfold lineAt
  constructor
  · have h := take_length_append L (removed ++ R)
    rw [List.append_assoc, h]
  · have h := take_length_append L (ins ++ R)
    rw [List.append_assoc, h]

theorem edit_last (L ins R : List Nat) :
    lineAt (L ++ ins ++ R) (L.length + ins.length) = lfc (L ++ ins) := by
  unfold lineAt
  have h := take_length_append (L ++ ins) R
  rw [List.length_append] at h
  rw [h]

/-- Signed row delta equals the inserted minus the removed LF count. -/
theorem edit_delta (L removed ins R : List Nat) :
    (lineCount (L ++ ins ++ R) : Int) - (lineCount (L ++ removed ++ R) : Int)
      = ((lfc (L ++ ins) - lfc L + 1 : Nat) : Int) - ((lfc (L ++ removed) - lfc L + 1 : Nat) : Int) := by
  unfold lineCount
  simp only [lfc_append]
  omega

/-- The certificate: rows before `first` are old rows; rows from `first + m'`
on are old rows shifted by `delta = m' - m`. -/
theorem edit_rows_certificate (L removed ins R : List Nat) :
    let old := L ++ removed ++ R
    let new := L ++ ins ++ R
    let first := lineAt old L.length
    let last := lineAt new (L.length + ins.length)
    let m := lineAt old (L.length + removed.length) - first + 1
    let m' := last - first + 1
    (∀ i, i < first → rowAt new i = rowAt old i) ∧
    (∀ i, first + m' ≤ i → rowAt new i = rowAt old (i - m' + m)) := by
  intro old new first last m m'
  have hf : first = lfc L := (edit_first L removed ins R).1
  have hl : last = lfc (L ++ ins) := edit_last L ins R
  have ho : lineAt old (L.length + removed.length) = lfc (L ++ removed) := edit_last L removed R
  have hLi : lfc (L ++ ins) = lfc L + lfc ins := lfc_append L ins
  have hLr : lfc (L ++ removed) = lfc L + lfc removed := lfc_append L removed
  constructor
  · intro i hi
    rw [hf] at hi
    show rowAt (L ++ ins ++ R) i = rowAt (L ++ removed ++ R) i
    rw [List.append_assoc, List.append_assoc]
    exact rowAt_prefix L (ins ++ R) (removed ++ R) i hi
  · intro i hi
    have hm : m = lfc removed + 1 := by
      show lineAt old (L.length + removed.length) - first + 1 = _
      rw [ho, hf, hLr]; omega
    have hm' : m' = lfc ins + 1 := by
      show last - first + 1 = _
      rw [hl, hf, hLi]; omega
    obtain ⟨j, hj⟩ : ∃ j, i = lfc (L ++ ins) + (j + 1) := ⟨i - lfc (L ++ ins) - 1, by omega⟩
    have h1 : rowAt new i = rowAt R (j + 1) := by
      rw [hj]
      exact rowAt_suffix (L ++ ins) R (j + 1) (by omega)
    have hidx : i - m' + m = lfc (L ++ removed) + (j + 1) := by omega
    have h2 : rowAt old (i - m' + m) = rowAt R (j + 1) := by
      rw [hidx]
      exact rowAt_suffix (L ++ removed) R (j + 1) (by omega)
    rw [h1, h2]

/-- End to end on bytes: for any deterministic row scanner, states up to
`first` are unchanged, and if the state after the new block (`first + m'` rows)
equals the old state after the old block (`first + m` rows) every later state
equals the old state shifted by delta. This is the premise behind
`hl.invalidate_from(first, last, delta)`. -/
theorem edit_states_certificate {σ : Type} (step : σ → List Nat → σ) (s0 : σ)
    (L removed ins R : List Nat) :
    let old := L ++ removed ++ R
    let new := L ++ ins ++ R
    let first := lineAt old L.length
    let last := lineAt new (L.length + ins.length)
    let m := lineAt old (L.length + removed.length) - first + 1
    let m' := last - first + 1
    (∀ i, i ≤ first → run step (rowAt new) s0 i = run step (rowAt old) s0 i) ∧
    (run step (rowAt new) s0 (first + m') = run step (rowAt old) s0 (first + m) →
      ∀ k, run step (rowAt new) s0 (first + m' + k) = run step (rowAt old) s0 (first + m + k)) := by
  intro old new first last m m'
  obtain ⟨hp, hs⟩ := edit_rows_certificate L removed ins R
  constructor
  · exact run_prefix step (rowAt old) (rowAt new) s0 first (fun j hj => hp j hj)
  · intro heq
    exact run_suffix step (rowAt old) (rowAt new) s0 (first + m') (first + m) heq
      (fun k => by
        have h : rowAt new (first + m' + k) =
            rowAt old (first + m' + k - m' + m) :=
          hs (first + m' + k) (Nat.le_add_right (first + m') k)
        have e : first + m' + k - m' + m = first + m + k := by omega
        rw [e] at h
        exact h)

/-! ## Bounded catch-up progress -/

/-- One budgeted advance of the exact cursor toward the target. -/
def catchStep (cursor target budget : Nat) : Nat :=
  if cursor < target then min target (cursor + budget) else cursor

/-- With a positive budget a unit of work remains: the cursor strictly advances,
never passes the target and the remaining distance drops by exactly
`min distance budget`. -/
theorem catchStep_progress (cursor target budget : Nat)
    (hlt : cursor < target) (hb : 0 < budget) :
    cursor < catchStep cursor target budget ∧
    catchStep cursor target budget ≤ target ∧
    (target - catchStep cursor target budget) + min (target - cursor) budget = target - cursor := by
  unfold catchStep
  rw [ite_eq_left hlt]
  refine ⟨?_, ?_, ?_⟩ <;> omega

/-- A finished cursor stays put. -/
theorem catchStep_done (cursor target budget : Nat) (h : target ≤ cursor) :
    catchStep cursor target budget = cursor := by
  unfold catchStep
  rw [ite_eq_right (by omega)]

/-- `n` successive advances. -/
def catchIter (target budget : Nat) : Nat → Nat → Nat
  | 0, c => c
  | n + 1, c => catchIter target budget n (catchStep c target budget)

/-- Convergence: from any cursor not past the target, `n` advances with
`target ≤ cursor + n * budget` reach exactly the target. -/
theorem catchIter_converges (target budget : Nat) :
    ∀ n c, c ≤ target → target ≤ c + n * budget → catchIter target budget n c = target := by
  intro n
  induction n with
  | zero =>
    intro c h1 h2
    show c = target
    omega
  | succ k ih =>
    intro c h1 h2
    show catchIter target budget k (catchStep c target budget) = target
    have hm : (k + 1) * budget = k * budget + budget := Nat.succ_mul k budget
    by_cases hc : c < target
    · have hs : catchStep c target budget = min target (c + budget) := by
        unfold catchStep
        rw [ite_eq_left hc]
      apply ih
      · rw [hs]; omega
      · rw [hs]; omega
    · have hs : catchStep c target budget = c := catchStep_done c target budget (by omega)
      rw [hs]
      apply ih
      · exact h1
      · omega

/-! ## Transition shape of decorations and demand -/

/-- The slice of engine state that matters here: the raw decoration table (as an
opaque value), its revision, the lexer's demand and the editor revision. -/
structure Eng (δ : Type) where
  decs : δ
  decRev : Nat
  demand : Nat
  rev : Nat

/-- Load, undo and redo: the lexer is reset, raw decorations and their revision
are retained, the editor revision advances once. -/
def reset {δ : Type} (e : Eng δ) : Eng δ :=
  { decs := e.decs, decRev := e.decRev, demand := 0, rev := e.rev + 1 }

/-- An accepted edit: decorations are mapped once through the edit (`mapD`), the
store revision advances once when an owner exists, invalidation keeps the
historical demand, the editor revision advances once. -/
def edit {δ : Type} (mapD : δ → δ) (hasOwner : Bool) (e : Eng δ) : Eng δ :=
  { decs := mapD e.decs
    decRev := if hasOwner then e.decRev + 1 else e.decRev
    demand := e.demand
    rev := e.rev + 1 }

theorem reset_keeps_decorations {δ : Type} (e : Eng δ) :
    (reset e).decs = e.decs ∧ (reset e).decRev = e.decRev := ⟨rfl, rfl⟩

theorem reset_clears_demand {δ : Type} (e : Eng δ) : (reset e).demand = 0 := rfl

theorem reset_bumps_once {δ : Type} (e : Eng δ) : (reset e).rev = e.rev + 1 := rfl

theorem edit_bumps_once {δ : Type} (mapD : δ → δ) (b : Bool) (e : Eng δ) :
    (edit mapD b e).rev = e.rev + 1 := rfl

theorem edit_keeps_demand {δ : Type} (mapD : δ → δ) (b : Bool) (e : Eng δ) :
    (edit mapD b e).demand = e.demand := rfl

/-- An edit on an ownerless store leaves the store revision untouched. -/
theorem edit_ownerless_store_revision {δ : Type} (mapD : δ → δ) (e : Eng δ) :
    (edit mapD false e).decRev = e.decRev := rfl

/-- A rejected operation is the identity: nothing is mapped or invalidated. -/
def rejected {δ : Type} (e : Eng δ) : Eng δ := e

theorem rejected_identity {δ : Type} (e : Eng δ) : rejected e = e := rfl

/-- A positive budget suffices in at most one advance per remaining row. -/
theorem catchIter_remaining (target budget cursor : Nat)
    (hb : 0 < budget) (hc : cursor ≤ target) :
    catchIter target budget (target - cursor) cursor = target := by
  apply catchIter_converges target budget _ _ hc
  have h := Nat.mul_le_mul_left (target - cursor) hb
  rw [Nat.mul_one] at h
  omega

end Emaki.Styles
