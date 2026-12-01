/-
  Emaki/Lasso.lean: Formal specification of unified Freehand Lasso Selection shared across
  Text Editor, Markdown/Rich Viewer, and PDF/Page-Image Viewer:
  - Format-agnostic hit targets (`textSpan` grouped by block/paragraph/column, `mediaElement`)
  - Degenerate polygon guard (`< 3` points -> empty selection)
  - Block-scoped sentence expansion reusing `Emaki.PageView.expandToSentence`
  - Soundness theorems: expanded text ranges stay in bounds and enclose raw hits;
    selected media IDs belong to existing targets.
-/

import Emaki.PageView

namespace Emaki.Lasso

open Emaki.PageView

/-- 2D integer point in surface-local coordinates. -/
structure SurfacePt where
  x : Int
  y : Int
  deriving Repr, DecidableEq

/-- Axis-aligned hit box in surface-local coordinates. -/
structure HitBox where
  x0 : Int
  y0 : Int
  x1 : Int
  y1 : Int
  deriving Repr, DecidableEq

def HitBox.Wf (b : HitBox) : Prop :=
  b.x0 ≤ b.x1 ∧ b.y0 ≤ b.y1

def HitBox.containsPt (b : HitBox) (p : SurfacePt) : Bool :=
  b.x0 ≤ p.x && p.x ≤ b.x1 && b.y0 ≤ p.y && p.y ≤ b.y1

/-- Kind of selectable target on any Emaki surface (Text Editor, Markdown/Rich Viewer, PDF Viewer). -/
inductive TargetKind where
  | textSpan     (blockId : Nat) (fromOff toOff : Nat)
  | mediaElement (elementId : Nat)
  deriving Repr, DecidableEq

structure LassoTarget where
  box  : HitBox
  kind : TargetKind
  deriving Repr, DecidableEq

/-- A polygon must have at least 3 vertices to enclose an area. -/
def isValidPolygon (poly : List SurfacePt) : Bool :=
  poly.length ≥ 3

/-- Abstract polygon-box overlap predicate (implemented via even-odd fill + vertex-in-box
    + edge-intersection in Rust so even a small lasso wholly inside a large image hits). -/
def filterHits (overlaps : List SurfacePt → HitBox → Bool)
    (poly : List SurfacePt) (targets : List LassoTarget) : List LassoTarget :=
  if isValidPolygon poly then
    targets.filter (fun t => overlaps poly t.box)
  else
    []

theorem filterHits_degenerate_empty (overlaps : List SurfacePt → HitBox → Bool)
    (poly : List SurfacePt) (targets : List LassoTarget) (h : poly.length < 3) :
    filterHits overlaps poly targets = [] := by
  unfold filterHits isValidPolygon
  have hfalse : (decide (poly.length ≥ 3)) = false := by
    simp only [decide_eq_false_iff_not]; omega
  simp [hfalse]

theorem filterHits_subset (overlaps : List SurfacePt → HitBox → Bool)
    (poly : List SurfacePt) (targets : List LassoTarget) (t : LassoTarget)
    (h : t ∈ filterHits overlaps poly targets) :
    t ∈ targets := by
  unfold filterHits at h
  split at h
  · exact (List.mem_filter.mp h).1
  · cases h

/-- Extract selected media element IDs from hit targets. -/
def extractMediaIds (hits : List LassoTarget) : List Nat :=
  hits.filterMap fun t =>
    match t.kind with
    | .mediaElement id => some id
    | .textSpan _ _ _  => none

theorem extractMediaIds_mem (overlaps : List SurfacePt → HitBox → Bool)
    (poly : List SurfacePt) (targets : List LassoTarget) (id : Nat)
    (h : id ∈ extractMediaIds (filterHits overlaps poly targets)) :
    ∃ t ∈ targets, t.kind = .mediaElement id := by
  unfold extractMediaIds at h
  rcases List.mem_filterMap.mp h with ⟨t, ht, hsome⟩
  cases hk : t.kind with
  | textSpan _ _ _ => simp [hk] at hsome
  | mediaElement eid =>
    simp [hk] at hsome
    subst hsome
    exact ⟨t, filterHits_subset overlaps poly targets t ht, hk⟩

/-- Expand a single text hit `[fromOff, toOff)` within its owning block's character stream
    to full sentence boundaries (`Emaki.PageView.expandToSentence`). -/
def expandBlockHit (blockChars : List Char) (fromOff toOff : Nat) : Nat × Nat :=
  expandToSentence blockChars fromOff toOff

theorem expandBlockHit_sound (blockChars : List Char) (fromOff toOff : Nat)
    (hft : fromOff ≤ toOff) (htl : toOff ≤ blockChars.length) :
    let res := expandBlockHit blockChars fromOff toOff
    res.1 ≤ fromOff ∧ toOff ≤ res.2 ∧ res.2 ≤ blockChars.length :=
  expandToSentence_contains blockChars fromOff toOff hft htl

end Emaki.Lasso
