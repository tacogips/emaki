/-
  Emaki/BentoGrid.lean: Formal specification and proofs for
  `emaki_gpui::kit::bento_grid` (1-col / 2-col row normalization, drop-zone
  classification, panel conservation, and 1..=2 column width preservation)
  and `emaki_gpui::kit::charts::palette` (same-vendor hue clustering and
  cross-vendor circular hue separation in milli-turns 0..=1000).
-/

namespace Emaki.BentoGrid

-- ============================================================================
-- 1. Bento 1-col / 2-col row splitting & panel conservation
-- ============================================================================

def flattenRows {α : Type} : List (List α) → List α
  | [] => []
  | r :: rs => r ++ flattenRows rs

def splitPairs {α : Type} : List α → List (List α)
  | [] => []
  | [a] => [[a]]
  | a :: b :: rest => [a, b] :: splitPairs rest

theorem splitPairs_row_bounds {α : Type} (xs : List α) :
    ∀ r ∈ splitPairs xs, 1 ≤ r.length ∧ r.length ≤ 2 := by
  match xs with
  | [] =>
    intro r hr
    simp [splitPairs] at hr
  | [a] =>
    intro r hr
    simp [splitPairs] at hr
    subst hr
    simp
  | a :: b :: rest =>
    intro r hr
    simp only [splitPairs, List.mem_cons] at hr
    rcases hr with rfl | htail
    · simp
    · exact splitPairs_row_bounds rest r htail

theorem splitPairs_preserves_order {α : Type} (xs : List α) :
    flattenRows (splitPairs xs) = xs := by
  match xs with
  | [] => rfl
  | [a] => simp [splitPairs, flattenRows]
  | a :: b :: rest =>
    simp [splitPairs, flattenRows, splitPairs_preserves_order rest]

-- ============================================================================
-- 2. Drop-zone classification (basis points 0..=10000 for [0.00, 1.00])
-- ============================================================================

inductive BentoDropPlacement (α : Type) where
  | beforeRowOf (anchor : α)
  | afterRowOf  (anchor : α)
  | leftOf      (anchor : α)
  | rightOf     (anchor : α)
  deriving Repr, DecidableEq

def BentoDropPlacement.isSide {α : Type} : BentoDropPlacement α → Bool
  | .leftOf _  => true
  | .rightOf _ => true
  | _          => false

def classifyBentoRowDrop {α : Type} (relX relY : Nat) (nonDragged : List α) :
    Option (BentoDropPlacement α) :=
  match nonDragged with
  | [] => none
  | anchor :: rest =>
    if relY < 2200 then
      some (.beforeRowOf anchor)
    else if relY > 7800 then
      some (.afterRowOf anchor)
    else if rest.isEmpty then
      if relX < 5000 then
        some (.leftOf anchor)
      else
        some (.rightOf anchor)
    else if relY < 5000 then
      some (.beforeRowOf anchor)
    else
      some (.afterRowOf anchor)

theorem classifyBentoRowDrop_empty {α : Type} (relX relY : Nat) :
    classifyBentoRowDrop relX relY ([] : List α) = none := by
  rfl

theorem classifyBentoRowDrop_nonempty_isSome {α : Type} (relX relY : Nat)
    (anchor : α) (rest : List α) :
    (classifyBentoRowDrop relX relY (anchor :: rest)).isSome = true := by
  simp only [classifyBentoRowDrop]
  repeat (first | split | rfl)

theorem classifyBentoRowDrop_two_col_never_side {α : Type} (relX relY : Nat)
    (a b : α) (rest : List α) (p : BentoDropPlacement α)
    (h : classifyBentoRowDrop relX relY (a :: b :: rest) = some p) :
    p.isSide = false := by
  unfold classifyBentoRowDrop at h
  dsimp only [List.isEmpty] at h
  by_cases h1 : relY < 2200
  · simp [h1] at h
    subst h
    rfl
  · by_cases h2 : relY > 7800
    · simp [h1, h2] at h
      subst h
      rfl
    · by_cases h3 : relY < 5000
      · simp [h1, h2, h3] at h
        subst h
        rfl
      · simp [h1, h2, h3] at h
        subst h
        rfl

-- ============================================================================
-- 3. Anchor-row drop expansion preserves 1..=2 column bounds and panel count
-- ============================================================================

inductive DropKind where
  | beforeRow
  | afterRow
  | leftCol
  | rightCol
  deriving Repr, DecidableEq

def applyPlacementToRow {α : Type} (dragged : α) (kind : DropKind) (row : List α) :
    List (List α) :=
  match kind with
  | .beforeRow => [[dragged], row]
  | .afterRow  => [row, [dragged]]
  | .leftCol   => if row.length < 2 then [dragged :: row] else [[dragged], row]
  | .rightCol  => if row.length < 2 then [row ++ [dragged]] else [row, [dragged]]

theorem applyPlacementToRow_bounds {α : Type} (dragged : α) (kind : DropKind) (row : List α)
    (hrow : 1 ≤ row.length ∧ row.length ≤ 2) :
    ∀ r ∈ applyPlacementToRow dragged kind row, 1 ≤ r.length ∧ r.length ≤ 2 := by
  intro r hr
  cases kind with
  | beforeRow =>
    simp only [applyPlacementToRow, List.mem_cons, List.not_mem_nil, or_false] at hr
    rcases hr with rfl | rfl
    · simp
    · exact hrow
  | afterRow =>
    simp only [applyPlacementToRow, List.mem_cons, List.not_mem_nil, or_false] at hr
    rcases hr with rfl | rfl
    · exact hrow
    · simp
  | leftCol =>
    unfold applyPlacementToRow at hr
    by_cases hlt : row.length < 2
    · simp [hlt] at hr
      subst hr
      simp only [List.length_cons]
      omega
    · simp [hlt] at hr
      rcases hr with rfl | rfl
      · simp
      · exact hrow
  | rightCol =>
    unfold applyPlacementToRow at hr
    by_cases hlt : row.length < 2
    · simp [hlt] at hr
      subst hr
      simp only [List.length_append, List.length_singleton]
      omega
    · simp [hlt] at hr
      rcases hr with rfl | rfl
      · exact hrow
      · simp

theorem applyPlacementToRow_conserves_count {α : Type} (dragged : α) (kind : DropKind)
    (row : List α) :
    (flattenRows (applyPlacementToRow dragged kind row)).length = row.length + 1 := by
  cases kind with
  | beforeRow =>
    simp [applyPlacementToRow, flattenRows]
  | afterRow =>
    simp [applyPlacementToRow, flattenRows]
  | leftCol =>
    unfold applyPlacementToRow
    by_cases hlt : row.length < 2
    · simp [hlt, flattenRows]
    · simp [hlt, flattenRows]
  | rightCol =>
    unfold applyPlacementToRow
    by_cases hlt : row.length < 2
    · simp [hlt, flattenRows]
    · simp [hlt, flattenRows]

-- ============================================================================
-- 4. Vendor-family hue clustering & cross-vendor separation (milli-turns 0..=1000)
-- ============================================================================

def familyHue1000 (baseHue delta : Int) : Int :=
  baseHue + delta

theorem same_vendor_hue_spread_le_76 (base d1 d2 : Int)
    (hd1 : -38 ≤ d1 ∧ d1 ≤ 38) (hd2 : -38 ≤ d2 ∧ d2 ≤ 38) :
    -76 ≤ familyHue1000 base d1 - familyHue1000 base d2 ∧
    familyHue1000 base d1 - familyHue1000 base d2 ≤ 76 := by
  unfold familyHue1000
  omega

/-- Anthropic (`0.055 = 55`) and Google (`0.595 = 595`) remain separated by at least
    `0.250 = 250` milli-turns along both circular wrap directions for all valid model deltas. -/
theorem anthropic_google_circular_hue_separated (dAnthropic dGoogle : Int)
    (ha : -38 ≤ dAnthropic ∧ dAnthropic ≤ 38)
    (hg : -38 ≤ dGoogle ∧ dGoogle ≤ 38) :
    let hA := familyHue1000 55 dAnthropic
    let hG := familyHue1000 595 dGoogle
    250 ≤ hG - hA ∧ 250 ≤ 1000 - (hG - hA) := by
  dsimp only [familyHue1000]
  omega

/-- Anthropic (`0.055 = 55`) and OpenAI (`0.430 = 430`) remain separated by at least
    `0.250 = 250` milli-turns along both circular wrap directions for all valid model deltas. -/
theorem anthropic_openai_circular_hue_separated (dAnthropic dOpenai : Int)
    (ha : -38 ≤ dAnthropic ∧ dAnthropic ≤ 38)
    (ho : -38 ≤ dOpenai ∧ dOpenai ≤ 38) :
    let hA := familyHue1000 55 dAnthropic
    let hO := familyHue1000 430 dOpenai
    250 ≤ hO - hA ∧ 250 ≤ 1000 - (hO - hA) := by
  dsimp only [familyHue1000]
  omega

end Emaki.BentoGrid
