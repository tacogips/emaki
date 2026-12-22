/-
  Verified.lean: proofs for the abstract token selection of `odin/font_catalog`.

  Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d
  (crates/emaki-gpui/src/fonts.rs, resolve_list and first_installed).

  Scope. An executable model over `List Out` where each token of a family list
  has already been classified as a miss, a system stop or an installed ordinal.
  Lean core only: no Mathlib, no `sorry`, no `admit`, no new axioms, no runtime
  bindings. Proved here:

    1. A miss defers to the suffix (`select_miss_cons`) and any run of misses
       defers to what follows (`select_misses`).
    2. The first non-miss after only misses fixes the result for every suffix,
       including a system stop (`select_first`, `select_first_sys`).
    3. Once a prefix decides, no suffix can change it (`select_some_append`).
    4. Generic search over availability by rank returns the least available
       rank and nothing earlier is available (`search_spec`), or none exactly
       when nothing is available (`search_none`).

    5. Weight decisions on exact scaled naturals: interval projection bounds,
       identity, idempotence and minimum distance, the [100, 900] clamp, and
       nearest candidate selection with lower weight ties. An empty candidate
       set selects nothing.

  Not proved: Unicode lowercase, parsing, floating point, FFI or memory. The
  Odin tests compare exhaustive short encoded vectors with the public
  resolve_list using actual names.
-/

inductive Out where
  | miss : Out
  | sys : Out
  | inst : Nat → Out
  deriving DecidableEq, Repr

/-- First non-miss outcome. `none` means every token missed (system face). -/
def select : List Out → Option Out
  | [] => none
  | o :: rest =>
    match o with
    | Out.miss => select rest
    | o' => some o'

theorem select_miss_cons (l : List Out) : select (Out.miss :: l) = select l := by
  simp [select]

theorem select_misses (ms l : List Out) (h : ∀ x ∈ ms, x = Out.miss) :
    select (ms ++ l) = select l := by
  induction ms with
  | nil => rfl
  | cons m rest ih =>
    have hm : m = Out.miss := h m (by simp)
    have hr : ∀ x ∈ rest, x = Out.miss := fun x hx => h x (by simp [hx])
    subst hm
    simp [select, ih hr]

theorem select_first (ms : List Out) (o : Out) (l : List Out)
    (h : ∀ x ∈ ms, x = Out.miss) (ho : o ≠ Out.miss) :
    select (ms ++ o :: l) = some o := by
  rw [select_misses ms (o :: l) h]
  cases o with
  | miss => exact absurd rfl ho
  | sys => simp [select]
  | inst n => simp [select]

theorem select_first_sys (ms l : List Out) (h : ∀ x ∈ ms, x = Out.miss) :
    select (ms ++ Out.sys :: l) = some Out.sys :=
  select_first ms Out.sys l h (by intro e; cases e)

theorem select_some_append (p s : List Out) (h : select p ≠ none) :
    select (p ++ s) = select p := by
  induction p with
  | nil => exact absurd rfl h
  | cons o rest ih =>
    cases o with
    | miss =>
      have h' : select rest ≠ none := by simpa [select] using h
      have := ih h'
      simpa [select] using this
    | sys => simp [select]
    | inst n => simp [select]

/-- Index of the first available entry of a preference chain. -/
def search : List Bool → Option Nat
  | [] => none
  | true :: _ => some 0
  | false :: rest => (search rest).map Nat.succ

theorem search_spec (l : List Bool) (i : Nat) (h : search l = some i) :
    l[i]? = some true ∧ ∀ j, j < i → l[j]? = some false := by
  induction l generalizing i with
  | nil => simp [search] at h
  | cons b rest ih =>
    cases b with
    | true =>
      simp [search] at h
      subst h
      simp
    | false =>
      simp [search] at h
      obtain ⟨k, hk, rfl⟩ := h
      obtain ⟨h1, h2⟩ := ih k hk
      refine ⟨by simpa using h1, ?_⟩
      intro j hj
      cases j with
      | zero => simp
      | succ j' => simpa using h2 j' (by omega)

theorem search_none (l : List Bool) (h : search l = none) : ∀ b ∈ l, b = false := by
  induction l with
  | nil => simp
  | cons b rest ih =>
    cases b with
    | true => simp [search] at h
    | false =>
      have h' : search rest = none := by simpa [search] using h
      intro x hx
      simp at hx
      rcases hx with hx | hx
      · exact hx
      · exact ih h' x hx

/-- Every finite f32 weight in [100, 900] is a multiple of 1 / 131072. -/
def weightScale : Nat := 131072

def project (lo hi w : Nat) : Nat := if w < lo then lo else if hi < w then hi else w

def dist (a b : Nat) : Nat := (a - b) + (b - a)

theorem project_bounds (lo hi w : Nat) (h : lo ≤ hi) :
    lo ≤ project lo hi w ∧ project lo hi w ≤ hi := by
  unfold project
  split
  · omega
  · split <;> omega

theorem project_identity (lo hi w : Nat) (h1 : lo ≤ w) (h2 : w ≤ hi) :
    project lo hi w = w := by
  unfold project
  split
  · omega
  · split <;> omega

theorem project_idempotent (lo hi w : Nat) (h : lo ≤ hi) :
    project lo hi (project lo hi w) = project lo hi w :=
  project_identity lo hi _ (project_bounds lo hi w h).1 (project_bounds lo hi w h).2

theorem project_nearest (lo hi w x : Nat) (h1 : lo ≤ x) (h2 : x ≤ hi) :
    dist (project lo hi w) w ≤ dist x w := by
  unfold dist project
  split
  · omega
  · split <;> omega

def clampWeight (w : Nat) : Nat := project (100 * weightScale) (900 * weightScale) w

theorem clampWeight_bounds (w : Nat) :
    100 * weightScale ≤ clampWeight w ∧ clampWeight w ≤ 900 * weightScale :=
  project_bounds _ _ w (by unfold weightScale; omega)

theorem clampWeight_identity (w : Nat) (h1 : 100 * weightScale ≤ w) (h2 : w ≤ 900 * weightScale) :
    clampWeight w = w :=
  project_identity _ _ w h1 h2

theorem clampWeight_idempotent (w : Nat) : clampWeight (clampWeight w) = clampWeight w :=
  project_idempotent _ _ w (by unfold weightScale; omega)

def nearer (w a b : Nat) : Prop := dist a w < dist b w ∨ (dist a w = dist b w ∧ a < b)

instance (w a b : Nat) : Decidable (nearer w a b) :=
  inferInstanceAs (Decidable (dist a w < dist b w ∨ (dist a w = dist b w ∧ a < b)))

def best (w : Nat) : List Nat → Option Nat
  | [] => none
  | c :: rest =>
    match best w rest with
    | none => some c
    | some b => if nearer w b c then some b else some c

theorem best_none (w : Nat) (l : List Nat) (h : best w l = none) : l = [] := by
  cases l with
  | nil => rfl
  | cons c rest =>
    simp only [best] at h
    split at h
    · cases h
    · split at h <;> cases h

theorem best_spec (w : Nat) (l : List Nat) (r : Nat) (h : best w l = some r) :
    r ∈ l ∧ ∀ c ∈ l, dist r w < dist c w ∨ (dist r w = dist c w ∧ r ≤ c) := by
  induction l generalizing r with
  | nil => simp [best] at h
  | cons c rest ih =>
    simp only [best] at h
    split at h
    next hn =>
      have he := best_none w rest hn
      subst he
      cases h
      refine ⟨by simp, ?_⟩
      intro x hx
      simp at hx
      subst hx
      omega
    next b hb =>
      obtain ⟨hmem, hmin⟩ := ih b hb
      split at h
      next hlt =>
        cases h
        refine ⟨List.mem_cons_of_mem _ hmem, ?_⟩
        intro x hx
        rcases List.mem_cons.mp hx with hx | hx
        · subst hx
          unfold nearer at hlt
          omega
        · exact hmin x hx
      next hge =>
        cases h
        refine ⟨by simp, ?_⟩
        intro x hx
        rcases List.mem_cons.mp hx with hx | hx
        · subst hx
          omega
        · have := hmin x hx
          unfold nearer at hge
          omega

example : best 550 [700, 400] = some 400 := by decide
example : best 551 [400, 700] = some 700 := by decide
example : best 500 [] = none := rfl

-- Concrete kernel-checked examples of the pinned fixtures.
example : select [Out.miss, Out.inst 2, Out.sys] = some (Out.inst 2) := rfl
example : select [Out.miss, Out.sys, Out.inst 1] = some Out.sys := rfl
example : select [Out.miss, Out.miss] = none := rfl
example : search [false, false, true, true] = some 2 := rfl
example : search [false, false] = none := rfl

#eval select [Out.miss, Out.sys, Out.inst 1]
#eval search [false, true]
