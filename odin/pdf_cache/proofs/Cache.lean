/-
  Cache.lean: arithmetic and ordering facts behind odin/pdf_cache/core.odin.

  Self-contained, no imports, no `sorry`, no `admit`, no new axioms.

  Scope. Every statement is over unbounded `Nat`. The Odin core uses `u64` byte counts, `int`
  entry counts and a `u64` clock. The refinement from these to the fixed-width code is an
  ASSUMPTION stated here, not proved:

    * `live <= limit` holds before every admission (the core's accounting invariant, checked
      by the unit tests and the Quint model), so the checked subtraction `limit - live` of
      `fits` never wraps;
    * the clock is advanced only after the batch test `clock <= max - n` of
      `batch_overflow_iff`, and `get` refuses a clock already at `max`, so no `u64` increment
      overflows;
    * entry counts are `int` values bounded by the allocation sizes the allocator granted.

  These proofs make NO claim about the allocator, thread scheduling, Page_Source behavior,
  Metal object lifetime or GPU safety. Those are covered by the Odin tests (tracking and
  failing allocators, worker barriers, the offscreen device gate) and are not arithmetic.
-/

namespace Emaki.PdfCache

/-! ### The fit test (`fits` in core.odin) -/

/-- With `live <= limit` the subtraction form used by the core is the exact sum test. -/
theorem fit_iff (live limit incoming : Nat) (h : live ≤ limit) :
    incoming ≤ limit - live ↔ live + incoming ≤ limit := by
  omega

/-- The bytes limit holds after an admission that passed the test. -/
theorem admission_keeps_byte_limit (live limit incoming : Nat) (h : live ≤ limit)
    (hf : incoming ≤ limit - live) : live + incoming ≤ limit := by
  omega

/-- The entry limit holds after an admission that passed the test. -/
theorem admission_keeps_entry_limit (count limit : Nat) (hf : count < limit) :
    count + 1 ≤ limit := by
  omega

/-- Both bounds together, as in `complete`. -/
theorem admission_keeps_both_bounds (count maxEntries live maxBytes incoming : Nat)
    (hl : live ≤ maxBytes) (hc : count < maxEntries ∧ incoming ≤ maxBytes - live) :
    count + 1 ≤ maxEntries ∧ live + incoming ≤ maxBytes := by
  omega

/-! ### Exact sums -/

/-- Sum of the byte charges of a resident list of `(key, bytes)` pairs. -/
def totalE : List (Nat × Nat) → Nat
  | [] => 0
  | (_, b) :: es => b + totalE es

theorem totalE_append (xs ys : List (Nat × Nat)) :
    totalE (xs ++ ys) = totalE xs + totalE ys := by
  induction xs with
  | nil => simp [totalE]
  | cons x xs ih =>
    cases x with
    | mk k b =>
      simp only [List.cons_append, totalE, ih]
      omega

/-- Removing the one resident `(k, b)` subtracts exactly `b` (a single removal, no double
subtraction): the list is split at the victim, which occurs once because keys are distinct. -/
theorem removal_preserves_sum (pre post : List (Nat × Nat)) (k b : Nat) :
    totalE (pre ++ post) + b = totalE (pre ++ (k, b) :: post) := by
  rw [totalE_append, totalE_append]
  simp only [totalE]
  omega

/-- Inserting a fresh resident adds exactly its charge. -/
theorem fresh_insertion_adds (es : List (Nat × Nat)) (k b : Nat) :
    totalE ((k, b) :: es) = b + totalE es := by
  simp only [totalE]

/-! ### Eviction loop: exclusion of ages and termination -/

/-- Residents considered for eviction while admitting a job that started at age `before`. -/
def eligible (before : Nat) (es : List (Nat × Nat)) : List (Nat × Nat) :=
  es.filter (fun e => decide (e.1 < before))

/-- Here a pair is `(age, bytes)`. Only ages strictly below the start age are eligible. -/
theorem eligible_age_lt (before : Nat) (es : List (Nat × Nat)) (e : Nat × Nat)
    (h : e ∈ eligible before es) : e.1 < before := by
  unfold eligible at h
  have h2 := (List.mem_filter.mp h).2
  simpa using h2

theorem eligible_excludes_newer (before : Nat) (es : List (Nat × Nat)) (e : Nat × Nat)
    (h : before ≤ e.1) : e ∉ eligible before es := by
  intro hm
  have := eligible_age_lt before es e hm
  omega

/-- The candidate set never grows. -/
theorem eligible_length_le (before : Nat) (es : List (Nat × Nat)) :
    (eligible before es).length ≤ es.length := by
  unfold eligible
  exact List.length_filter_le _ _

/-- The admission loop over the charges of its victims, in eviction order. Each iteration
removes one victim, so the recursion is on the shrinking candidate list: it terminates after
at most `victims.length` steps. Result `some (live', n')` is an admission, `none` a refusal. -/
def evict (limitB limitN incoming : Nat) : List Nat → Nat → Nat → Option (Nat × Nat)
  | [], live, n =>
      if n < limitN ∧ incoming ≤ limitB - live then some (live, n) else none
  | v :: vs, live, n =>
      if n < limitN ∧ incoming ≤ limitB - live then some (live, n)
      else evict limitB limitN incoming vs (live - v) (n - 1)

/-- An admission leaves room for the incoming image and never grows what was resident. -/
theorem evict_some_fits (limitB limitN incoming : Nat) :
    ∀ (vs : List Nat) (live n l' n' : Nat),
      evict limitB limitN incoming vs live n = some (l', n') →
      n' < limitN ∧ incoming ≤ limitB - l' ∧ l' ≤ live ∧ n' ≤ n := by
  intro vs
  induction vs with
  | nil =>
    intro live n l' n' h
    by_cases hfit : n < limitN ∧ incoming ≤ limitB - live
    · simp only [evict] at h
      rw [ite_eq_left hfit] at h
      injection h with h1
      injection h1 with e1 e2
      subst e1
      subst e2
      exact ⟨hfit.1, hfit.2, Nat.le_refl _, Nat.le_refl _⟩
    · simp only [evict] at h
      rw [ite_eq_right hfit] at h
      exact absurd h (by simp)
  | cons v vs ih =>
    intro live n l' n' h
    by_cases hfit : n < limitN ∧ incoming ≤ limitB - live
    · simp only [evict] at h
      rw [ite_eq_left hfit] at h
      injection h with h1
      injection h1 with e1 e2
      subst e1
      subst e2
      exact ⟨hfit.1, hfit.2, Nat.le_refl _, Nat.le_refl _⟩
    · simp only [evict] at h
      rw [ite_eq_right hfit] at h
      obtain ⟨a, b, c, d⟩ := ih (live - v) (n - 1) l' n' h
      exact ⟨a, b, by omega, by omega⟩

/-- Both limits hold after a successful admission of the loop (given `live <= limitB`). -/
theorem evict_admission_bounds (limitB limitN incoming : Nat) (vs : List Nat)
    (live n l' n' : Nat) (hl : live ≤ limitB)
    (h : evict limitB limitN incoming vs live n = some (l', n')) :
    n' + 1 ≤ limitN ∧ l' + incoming ≤ limitB := by
  obtain ⟨a, b, c, _⟩ := evict_some_fits limitB limitN incoming vs live n l' n' h
  omega

/-- A refusal from the first test: if the loop reports none, the state it was given did not
fit either, so a refusal is never reported for something that fits. -/
theorem evict_none_not_fit (limitB limitN incoming : Nat) :
    ∀ (vs : List Nat) (live n : Nat),
      evict limitB limitN incoming vs live n = none →
      ¬ (n < limitN ∧ incoming ≤ limitB - live) := by
  intro vs live n h hfit
  cases vs with
  | nil =>
    simp only [evict] at h
    rw [ite_eq_left hfit] at h
    exact absurd h (by simp)
  | cons v vs =>
    simp only [evict] at h
    rw [ite_eq_left hfit] at h
    exact absurd h (by simp)

/-! ### Generations -/

/-- Completing against the single current generation of a key. `none` means no job. The
result is the job slot afterwards and whether the completion matched. -/
def consume (cur : Option Nat) (g : Nat) : Option Nat × Bool :=
  match cur with
  | some c => if c = g then (none, true) else (some c, false)
  | none => (none, false)

/-- A stale generation cannot consume (or disturb) the current job. -/
theorem stale_cannot_consume (c g : Nat) (h : c ≠ g) :
    consume (some c) g = (some c, false) := by
  simp only [consume]
  rw [ite_eq_right h]

/-- An absent job makes every completion stale. -/
theorem absent_is_stale (g : Nat) : consume none g = (none, false) := by
  rfl

/-- A matching job is consumed exactly once. -/
theorem consume_once (c : Nat) :
    (consume (some c) c).1 = none ∧ (consume (consume (some c) c).1 c).2 = false := by
  simp [consume]

/-- Start generations are issued by successive ticks of a strictly increasing clock, so two
jobs never share a generation within one core lifetime. -/
theorem ticks_strictly_increase (clock i j : Nat) (h : i < j) :
    clock + i + 1 < clock + j + 1 := by
  omega

/-- The batch rejection test of `jobs_to_start`: a batch of `n` starts fits exactly when
`clock <= max - n`, i.e. the final tick `clock + n` does not pass the maximum. -/
theorem batch_overflow_iff (maxClock clock n : Nat) (hn : n ≤ maxClock) :
    clock > maxClock - n ↔ maxClock < clock + n := by
  omega

end Emaki.PdfCache
