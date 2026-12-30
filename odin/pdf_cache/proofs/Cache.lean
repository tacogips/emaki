/-
  Cache.lean: arithmetic and ordering facts behind odin/pdf_cache/core.odin.

  Self-contained, no imports, no `sorry`, no `admit`, no new axioms.

  The resident model takes each demand class as given. That `pick_victim` derives it from the
  visible demand union and the LOD is checked by the Quint replay, not proved.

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

/-! ### Actual residents: which victim leaves (`pick_victim` and `complete`)

The charge-only loop above cannot say which resident leaves. Here residents are explicit:
class 0 is undemanded, 1 a demanded Page and 2 a demanded Thumbnail; only ages strictly below
the job's start age are eligible. -/

structure Resident where
  key : Nat
  age : Nat
  bytes : Nat
  cls : Nat
deriving DecidableEq

/-- `a` leaves before `b`: lower demand class, then older. -/
def better (a b : Resident) : Bool :=
  decide (a.cls < b.cls) || (decide (a.cls = b.cls) && decide (a.age < b.age))

/-- The scan of `pick_victim`: the best so far changes only for a strictly better resident. -/
def pickFrom (best : Resident) : List Resident → Resident
  | [] => best
  | e :: es => pickFrom (if better e best then e else best) es

def pick (before : Nat) (es : List Resident) : Option Resident :=
  match es.filter (fun e => decide (e.age < before)) with
  | [] => none
  | e :: rest => some (pickFrom e rest)

theorem better_iff (a b : Resident) :
    better a b = true ↔ a.cls < b.cls ∨ (a.cls = b.cls ∧ a.age < b.age) := by
  simp [better]

/-- The scan returns one of its inputs and none of them is strictly better. -/
theorem pickFrom_spec (l : List Resident) :
    ∀ best : Resident, pickFrom best l ∈ best :: l ∧
      ∀ e ∈ best :: l, better e (pickFrom best l) = false := by
  induction l with
  | nil =>
    intro best
    refine ⟨by simp [pickFrom], fun e he => ?_⟩
    have : e = best := by simpa using he
    subst this
    simp [pickFrom, better]
  | cons x xs ih =>
    intro best
    simp only [pickFrom]
    cases hx : better x best with
    | true =>
      simp only [ite_true]
      obtain ⟨hm, hmin⟩ := ih x
      refine ⟨List.mem_cons_of_mem _ hm, fun e he => ?_⟩
      rcases List.mem_cons.mp he with h | h
      · subst h
        have h1 := hmin x (List.mem_cons_self ..)
        rw [Bool.eq_false_iff] at h1 ⊢
        rw [Ne, better_iff] at h1 ⊢
        rw [better_iff] at hx
        omega
      · exact hmin e h
    | false =>
      simp only [Bool.false_eq_true, ite_false]
      obtain ⟨hm, hmin⟩ := ih best
      refine ⟨?_, fun e he => ?_⟩
      · rcases List.mem_cons.mp hm with h | h
        · exact List.mem_cons.mpr (Or.inl h)
        · exact List.mem_cons_of_mem _ (List.mem_cons_of_mem _ h)
      · rcases List.mem_cons.mp he with h | h
        · exact hmin e (List.mem_cons.mpr (Or.inl h))
        · rcases List.mem_cons.mp h with h | h
          · subst h
            have h1 := hmin best (List.mem_cons_self ..)
            rw [Bool.eq_false_iff] at h1 hx ⊢
            rw [Ne, better_iff] at h1 hx ⊢
            omega
          · exact hmin e (List.mem_cons_of_mem _ h)

/-- No victim exactly when no resident is eligible. -/
theorem pick_none_iff (before : Nat) (es : List Resident) :
    pick before es = none ↔ ∀ e ∈ es, ¬ e.age < before := by
  unfold pick
  split
  · rename_i h
    simpa [List.filter_eq_nil_iff] using h
  · rename_i e rest h
    have he : e ∈ es.filter (fun e => decide (e.age < before)) := by rw [h]; simp
    rw [List.mem_filter] at he
    refine ⟨fun hn => by simp at hn, fun hall => ?_⟩
    exact absurd (by simpa using he.2) (hall e he.1)

/-- A victim is a resident, strictly older than the start age, and no eligible resident is
strictly better. -/
theorem pick_some (before : Nat) (es : List Resident) (v : Resident)
    (h : pick before es = some v) :
    v ∈ es ∧ v.age < before ∧ ∀ e ∈ es, e.age < before → better e v = false := by
  unfold pick at h
  split at h
  · simp at h
  · rename_i x rest hf
    injection h with h
    obtain ⟨hm, hmin⟩ := pickFrom_spec rest x
    rw [h] at hm hmin
    rw [← hf] at hm hmin
    rw [List.mem_filter] at hm
    refine ⟨hm.1, by simpa using hm.2, fun e he hage => ?_⟩
    exact hmin e (List.mem_filter.mpr ⟨he, by simpa using hage⟩)

def sumB : List Resident → Nat
  | [] => 0
  | e :: es => e.bytes + sumB es

/-- Removing a resident removes one entry and exactly its charge. -/
theorem erase_exact (v : Resident) :
    ∀ es : List Resident, v ∈ es →
      (es.erase v).length + 1 = es.length ∧ sumB (es.erase v) + v.bytes = sumB es := by
  intro es
  induction es with
  | nil => simp
  | cons x xs ih =>
    intro hm
    by_cases hx : x = v
    · subst hx
      rw [List.erase_cons_head]
      refine ⟨rfl, ?_⟩
      simp only [sumB]
      omega
    · have hm' : v ∈ xs := by
        rcases List.mem_cons.mp hm with h | h
        · exact absurd h.symm hx
        · exact h
      obtain ⟨hl, hs⟩ := ih hm'
      rw [List.erase_cons_tail (by simpa using hx)]
      refine ⟨by simp only [List.length_cons]; omega, ?_⟩
      simp only [sumB]
      omega

def room (limitB limitN incoming : Nat) (es : List Resident) : Prop :=
  es.length < limitN ∧ incoming ≤ limitB - sumB es

instance (limitB limitN incoming : Nat) (es : List Resident) :
    Decidable (room limitB limitN incoming es) := by unfold room; infer_instance

/-- The eviction loop over actual residents: `(admitted, residents left, victims in order)`. -/
def admit (limitB limitN incoming before : Nat) (es : List Resident) :
    Bool × List Resident × List Resident :=
  if room limitB limitN incoming es then (true, es, [])
  else
    match _h : pick before es with
    | none => (false, es, [])
    | some v =>
      let r := admit limitB limitN incoming before (es.erase v)
      (r.1, r.2.1, v :: r.2.2)
termination_by es.length
decreasing_by
  have := (erase_exact v es (pick_some before es v _h).1).1
  omega

/-- Everything the loop guarantees, for admission and refusal alike: exact accounting of what
left and what stayed, room iff admitted, exhaustion on refusal, eligible victims only, newer
residents kept, and every victim no worse than any later victim or eligible survivor. -/
theorem admit_spec (limitB limitN incoming before : Nat) (es : List Resident) :
    let r := admit limitB limitN incoming before es
    r.2.1.length + r.2.2.length = es.length ∧
    sumB r.2.1 + sumB r.2.2 = sumB es ∧
    (r.1 = true → room limitB limitN incoming r.2.1) ∧
    (r.1 = false → ¬ room limitB limitN incoming r.2.1 ∧ ∀ e ∈ r.2.1, ¬ e.age < before) ∧
    (∀ e ∈ r.2.1, e ∈ es) ∧
    (∀ v ∈ r.2.2, v ∈ es ∧ v.age < before) ∧
    (∀ e ∈ es, before ≤ e.age → e ∈ r.2.1) ∧
    (∀ v ∈ r.2.2, ∀ e ∈ r.2.1, e.age < before → better e v = false) ∧
    r.2.2.Pairwise (fun a b => better b a = false) := by
  induction es using admit.induct limitB limitN incoming before with
  | case1 es hfit =>
    rw [admit, ite_eq_left hfit]
    simp [hfit, sumB]
    exact fun _ he _ => he
  | case2 es hfit hp =>
    rw [admit, ite_eq_right hfit]
    split
    · have hn := (pick_none_iff before es).mp hp
      refine ⟨rfl, by simp [sumB], by simp, fun _ => ⟨hfit, hn⟩, fun _ he => he, by simp,
        fun _ he _ => he, by simp, List.Pairwise.nil⟩
    · rename_i v hv
      rw [hp] at hv
      exact absurd hv (by simp)
  | case3 es hfit v hp ih =>
    rw [admit, ite_eq_right hfit]
    split
    · rename_i hn
      rw [hp] at hn
      exact absurd hn (by simp)
    · rename_i w hw
      rw [hp] at hw
      injection hw with hw
      subst hw
      obtain ⟨hvm, hva, hvmin⟩ := pick_some before es v hp
      obtain ⟨hl, hs⟩ := erase_exact v es hvm
      obtain ⟨a, b, c, d, e, f, g, i, j⟩ := ih
      have sub : ∀ x ∈ es.erase v, x ∈ es := fun x hx => List.mem_of_mem_erase hx
      refine ⟨?_, ?_, c, d, fun x hx => sub x (e x hx), ?_, ?_, ?_, ?_⟩
      · simp only [List.length_cons]; omega
      · simp only [sumB]; omega
      · intro u hu
        rcases List.mem_cons.mp hu with h | h
        · subst h; exact ⟨hvm, hva⟩
        · exact ⟨sub u (f u h).1, (f u h).2⟩
      · intro x hx hage
        have hne : x ≠ v := fun h => by subst h; omega
        exact g x ((List.mem_erase_of_ne hne).mpr hx) hage
      · intro u hu x hx hage
        rcases List.mem_cons.mp hu with h | h
        · subst h; exact hvmin x (sub x (e x hx)) hage
        · exact i u h x hx hage
      · refine List.Pairwise.cons (fun u hu => ?_) j
        exact hvmin u (sub u (f u hu).1) (f u hu).2

/-- The whole admission of `complete`: an oversized image evicts nothing. -/
def completeR (limitB limitN incoming before : Nat) (es : List Resident) :
    Bool × List Resident × List Resident :=
  if limitB < incoming then (false, es, [])
  else admit limitB limitN incoming before es

theorem oversized_keeps_residents (limitB limitN incoming before : Nat) (es : List Resident)
    (h : limitB < incoming) : completeR limitB limitN incoming before es = (false, es, []) := by
  simp [completeR, h]

/-- Both bounds hold after an admission from a state within the byte limit. -/
theorem admit_keeps_both_bounds (limitB limitN incoming before : Nat) (es : List Resident)
    (hl : sumB es ≤ limitB) (h : (admit limitB limitN incoming before es).1 = true) :
    (admit limitB limitN incoming before es).2.1.length + 1 ≤ limitN ∧
    sumB (admit limitB limitN incoming before es).2.1 + incoming ≤ limitB := by
  obtain ⟨_, hs, hr, _⟩ := admit_spec limitB limitN incoming before es
  have := hr h
  unfold room at this
  omega

/-! The case the charges cannot separate: an older demanded thumbnail and a demanded page of
one byte each, both older than the job. The page must leave. -/

def oldThumbnail : Resident := { key := 1, age := 1, bytes := 1, cls := 2 }
def demandedPage : Resident := { key := 2, age := 2, bytes := 1, cls := 1 }

theorem selector_takes_the_page : pick 3 [oldThumbnail, demandedPage] = some demandedPage := by
  decide

theorem thumbnail_is_not_minimal :
    ¬ ∀ e ∈ [oldThumbnail, demandedPage], e.age < 3 → better e oldThumbnail = false := by
  decide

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
