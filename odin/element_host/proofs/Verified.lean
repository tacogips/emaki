/-
  odin/element_host proofs: pure relations behind key admission, bounded retirement and the
  Markdown anchor offsets.

  * `admitted`       - a draw may reach a renderer only for the current host, the current revision
                       and a key whose id, kind bytes and payload bytes all occur in the latest
                       report (visibility and routing are checked afterwards).
  * `retiredPrefix`, `retainedSuffix` - the bounded FIFO of deleted mounts: of a queue Q (old FIFO
                       without restorations, then the deleted mounted rows in old report order) the
                       oldest excess is retired and at most `tomb` entries are retained.
  * `posAux`         - the byte offset of each converted anchor: the literal bytes before it plus
                       three bytes (one U+FFFC) for every earlier anchor.

  Assumptions (checked by native tests, not proved here): literal chunk lengths are byte counts of
  complete UTF-8 lines, so every anchor starts on a scalar boundary; all sums are below
  max(int), which production guards with MAX_TEXT_LEN before converting; parsing, allocation,
  callbacks and the FFI are covered by the Odin suites. No axioms, `sorry` or `native_decide`.
-/

namespace Emaki.ElementHost

variable {α : Type}

-- ---------------------------------------------------------------------------
-- Admission

/-- Bytes are modelled as lists of naturals. -/
structure Key where
  id : Nat
  kind : List Nat
  payload : List Nat
  deriving DecidableEq

def admitted (curHost curRev : Nat) (reported : List Key) (host rev : Nat) (k : Key) : Prop :=
  host = curHost ∧ rev = curRev ∧ k ∈ reported

/-- Admission is necessary and sufficient: matching host and revision and a reported key equal in
    every component. -/
theorem admission_iff (curHost curRev : Nat) (reported : List Key) (host rev : Nat) (k : Key) :
    admitted curHost curRev reported host rev k ↔
      (host = curHost ∧ rev = curRev ∧
        ∃ k' ∈ reported, k'.id = k.id ∧ k'.kind = k.kind ∧ k'.payload = k.payload) := by
  constructor
  · rintro ⟨h1, h2, h3⟩
    exact ⟨h1, h2, k, h3, rfl, rfl, rfl⟩
  · rintro ⟨h1, h2, k', hm, a, b, c⟩
    have e : k' = k := by
      cases k'
      cases k
      simp_all
    subst e
    exact ⟨h1, h2, hm⟩

theorem admission_needs_host (curHost curRev : Nat) (reported : List Key) (host rev : Nat) (k : Key)
    (h : host ≠ curHost) : ¬ admitted curHost curRev reported host rev k := by
  rintro ⟨h1, _, _⟩
  exact h h1

theorem admission_needs_revision (curHost curRev : Nat) (reported : List Key) (host rev : Nat)
    (k : Key) (h : rev ≠ curRev) : ¬ admitted curHost curRev reported host rev k := by
  rintro ⟨_, h2, _⟩
  exact h h2

/-- The report rejects duplicate ids, so ids identify keys. -/
def UniqueIds (l : List Key) : Prop := ∀ a ∈ l, ∀ b ∈ l, a.id = b.id → a = b

/-- Under unique ids a key that differs from the reported key of the same id in any one field is
    not admitted. -/
theorem mismatch_excluded (l : List Key) (hu : UniqueIds l) (k' k : Key) (hk' : k' ∈ l)
    (hid : k'.id = k.id) (hne : k' ≠ k) : k ∉ l := by
  intro hk
  exact hne (hu k' hk' k hk hid)

theorem payload_mismatch_excluded (l : List Key) (hu : UniqueIds l) (k' k : Key) (hk' : k' ∈ l)
    (hid : k'.id = k.id) (_hkind : k'.kind = k.kind) (hp : k'.payload ≠ k.payload) : k ∉ l := by
  apply mismatch_excluded l hu k' k hk' hid
  intro e
  exact hp (by rw [e])

-- ---------------------------------------------------------------------------
-- Bounded retirement

def tomb : Nat := 16

def retiredPrefix (q : List α) : List α := q.take (q.length - tomb)
def retainedSuffix (q : List α) : List α := q.drop (q.length - tomb)

/-- Prefix retirement and suffix retention concatenate to Q in order. -/
theorem retire_concat (q : List α) : retiredPrefix q ++ retainedSuffix q = q := by
  unfold retiredPrefix retainedSuffix
  exact List.take_append_drop _ _

theorem retained_length (q : List α) : (retainedSuffix q).length = min tomb q.length := by
  unfold retainedSuffix tomb
  rw [List.length_drop]
  omega

theorem retired_length (q : List α) : (retiredPrefix q).length = q.length - tomb := by
  unfold retiredPrefix tomb
  rw [List.length_take]
  omega

/-- Unique slot identities stay unique and disjoint: nothing is both retired and retained. -/
theorem retire_disjoint (q : List α) (h : q.Nodup) :
    ∀ x, x ∈ retiredPrefix q → x ∉ retainedSuffix q := by
  intro x hx hy
  have h2 : List.Pairwise (· ≠ ·) (retiredPrefix q ++ retainedSuffix q) := by
    rw [retire_concat]
    exact h
  rw [List.pairwise_append] at h2
  exact h2.2.2 x hx x hy rfl

/-- Conservation: every queue entry is retired or retained, and nothing else appears. -/
theorem retire_conserves (q : List α) (x : α) :
    x ∈ q ↔ x ∈ retiredPrefix q ∨ x ∈ retainedSuffix q := by
  rw [← List.mem_append, retire_concat]

/-- Same-revision queue: the old FIFO without restored entries, then the deleted mounted rows. -/
def queue (fifo : List α) (restored : α → Bool) (deleted : List α) : List α :=
  fifo.filter (fun x => !restored x) ++ deleted

theorem same_revision_split (fifo : List α) (restored : α → Bool) (deleted : List α) :
    retiredPrefix (queue fifo restored deleted) ++ retainedSuffix (queue fifo restored deleted) =
      queue fifo restored deleted :=
  retire_concat _

theorem queue_members (fifo : List α) (restored : α → Bool) (deleted : List α) (x : α) :
    x ∈ queue fifo restored deleted → x ∈ fifo ∨ x ∈ deleted := by
  intro h
  unfold queue at h
  rcases List.mem_append.mp h with h | h
  · exact Or.inl (List.mem_filter.mp h).1
  · exact Or.inr h

/-- A restored entry is never retired, because it leaves the queue before the split. -/
theorem restored_not_queued (fifo : List α) (restored : α → Bool) (x : α)
    (hx : restored x = true) : x ∉ fifo.filter (fun y => !restored y) := by
  intro h
  have := (List.mem_filter.mp h).2
  simp [hx] at this

/-- A restored slot cannot be retired when deleted slots exclude it. -/
theorem restored_not_retired (fifo deleted : List α) (restored : α → Bool) (x : α)
    (hx : restored x = true) (hd : x ∉ deleted) :
    x ∉ retiredPrefix (queue fifo restored deleted) := by
  intro h
  have hq : x ∈ queue fifo restored deleted := (retire_conserves _ _).2 (Or.inl h)
  unfold queue at hq
  rcases List.mem_append.mp hq with hf | hd'
  · exact restored_not_queued fifo restored x hx hf
  · exact hd hd'

/-- A higher revision retires old rows in report order then the FIFO front to back, and keeps none. -/
def revisionReset (rows fifo : List α) : List α × List α := (rows ++ fifo, [])

theorem revision_reset_retains_none (rows fifo : List α) : (revisionReset rows fifo).2 = [] := rfl

theorem revision_reset_retires_all (rows fifo : List α) : (revisionReset rows fifo).1 = rows ++ fifo :=
  rfl

-- ---------------------------------------------------------------------------
-- Anchor offsets

/-- `posAux acc lits`: `lits` are the literal byte counts before each anchor; each anchor itself
    occupies three bytes in the converted text. -/
def posAux : Nat → List Nat → List Nat
  | _, [] => []
  | acc, l :: ls => (acc + l) :: posAux (acc + l + 3) ls

theorem posAux_length (ls : List Nat) : ∀ acc, (posAux acc ls).length = ls.length := by
  induction ls with
  | nil => intro acc; rfl
  | cons l ls ih => intro acc; simp [posAux, ih]

theorem posAux_ge (ls : List Nat) : ∀ acc x, x ∈ posAux acc ls → acc ≤ x := by
  induction ls with
  | nil => intro acc x h; simp [posAux] at h
  | cons l ls ih =>
    intro acc x h
    simp [posAux] at h
    rcases h with h | h
    · omega
    · have := ih (acc + l + 3) x h
      omega

/-- Marker offsets are strictly increasing. -/
theorem posAux_sorted (ls : List Nat) : ∀ acc, List.Pairwise (· < ·) (posAux acc ls) := by
  induction ls with
  | nil => intro acc; simp [posAux]
  | cons l ls ih =>
    intro acc
    simp only [posAux, List.pairwise_cons]
    refine ⟨fun x hx => ?_, ih _⟩
    have := posAux_ge ls (acc + l + 3) x hx
    omega

/-- Every marker (three bytes) lies within the final text of `acc + Σ lits + 3 * #markers` bytes. -/
theorem posAux_within (ls : List Nat) :
    ∀ acc x, x ∈ posAux acc ls → x + 3 ≤ acc + ls.sum + 3 * ls.length := by
  induction ls with
  | nil => intro acc x h; simp [posAux] at h
  | cons l ls ih =>
    intro acc x h
    simp [posAux] at h
    rcases h with h | h
    · simp [List.sum_cons]
      omega
    · have := ih (acc + l + 3) x h
      simp [List.sum_cons]
      omega

/-- The offset of marker `i` is the literal bytes up to and including its chunk plus three times
    the number of earlier markers. -/
theorem posAux_get (ls : List Nat) :
    ∀ (acc i : Nat) (h : i < (posAux acc ls).length),
      (posAux acc ls)[i] = acc + (ls.take (i + 1)).sum + 3 * i := by
  induction ls with
  | nil => intro acc i h; simp [posAux] at h
  | cons l ls ih =>
    intro acc i h
    cases i with
    | zero => simp [posAux]
    | succ i =>
      have h' : i < (posAux (acc + l + 3) ls).length := by
        simp [posAux] at h
        omega
      have e := ih (acc + l + 3) i h'
      simp [posAux, e, List.sum_cons]
      omega

end Emaki.ElementHost
