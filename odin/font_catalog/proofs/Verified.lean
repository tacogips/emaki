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

-- Concrete kernel-checked examples of the pinned fixtures.
example : select [Out.miss, Out.inst 2, Out.sys] = some (Out.inst 2) := rfl
example : select [Out.miss, Out.sys, Out.inst 1] = some Out.sys := rfl
example : select [Out.miss, Out.miss] = none := rfl
example : search [false, false, true, true] = some 2 := rfl
example : search [false, false] = none := rfl

#eval select [Out.miss, Out.sys, Out.inst 1]
#eval search [false, true]
