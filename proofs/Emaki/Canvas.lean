/-
  Emaki/Canvas.lean: Formal specification of the Nodetto-inspired embedded drawing canvas:
  vector shapes (freehand stroke, rect, ellipse, line, arrow, text), camera pan/zoom,
  bounding-box hit-testing, z-order, and undo/redo history.
-/

namespace Emaki.Canvas

/-- 2D integer/fixed-point coordinate (in 1/100th px units for exact arithmetic in proofs). -/
structure Pt where
  x : Int
  y : Int
  deriving Repr, DecidableEq

/-- Axis-aligned bounding box. -/
structure BBox where
  minX : Int
  minY : Int
  maxX : Int
  maxY : Int
  deriving Repr, DecidableEq

def BBox.Wf (b : BBox) : Prop :=
  b.minX ≤ b.maxX ∧ b.minY ≤ b.maxY

def BBox.contains (b : BBox) (p : Pt) : Bool :=
  b.minX ≤ p.x && p.x ≤ b.maxX && b.minY ≤ p.y && p.y ≤ b.maxY

def BBox.fromCorners (a b : Pt) : BBox :=
  { minX := min a.x b.x
  , minY := min a.y b.y
  , maxX := max a.x b.x
  , maxY := max a.y b.y }

theorem BBox.fromCorners_wf (a b : Pt) : (BBox.fromCorners a b).Wf := by
  unfold BBox.fromCorners BBox.Wf
  dsimp only
  constructor <;> omega

/-- Supported Nodetto-style drawing primitives. -/
inductive ShapeKind where
  | freehand (pts : List Pt)
  | rect     (a b : Pt)
  | ellipse  (a b : Pt)
  | line     (a b : Pt)
  | arrow    (a b : Pt)
  | text     (origin : Pt) (w h : Nat) (label : String)
  deriving Repr, DecidableEq

structure Shape where
  id          : Nat
  kind        : ShapeKind
  strokeWidth : Nat   -- >= 1
  deriving Repr, DecidableEq

/-- Bounding box of a point list. -/
def pointsBBox : List Pt → Option BBox
  | [] => none
  | p :: ps =>
    let init : BBox := { minX := p.x, minY := p.y, maxX := p.x, maxY := p.y }
    some <| ps.foldl (fun acc q =>
      { minX := min acc.minX q.x
      , minY := min acc.minY q.y
      , maxX := max acc.maxX q.x
      , maxY := max acc.maxY q.y }) init

theorem foldl_bbox_wf (acc : BBox) (ps : List Pt) (h : acc.Wf) :
    (ps.foldl (fun a q =>
      { minX := min a.minX q.x
      , minY := min a.minY q.y
      , maxX := max a.maxX q.x
      , maxY := max a.maxY q.y }) acc).Wf := by
  induction ps generalizing acc with
  | nil => exact h
  | cons q qs ih =>
    apply ih
    rcases h with ⟨hx, hy⟩
    unfold BBox.Wf
    dsimp only
    omega

theorem pointsBBox_wf (ps : List Pt) (b : BBox) (h : pointsBBox ps = some b) : b.Wf := by
  cases ps with
  | nil => cases h
  | cons p qs =>
    simp only [pointsBBox, Option.some.injEq] at h
    subst h
    apply foldl_bbox_wf
    unfold BBox.Wf
    dsimp only
    omega

def ShapeKind.bbox : ShapeKind → Option BBox
  | .freehand pts   => pointsBBox pts
  | .rect a b       => some (BBox.fromCorners a b)
  | .ellipse a b    => some (BBox.fromCorners a b)
  | .line a b       => some (BBox.fromCorners a b)
  | .arrow a b      => some (BBox.fromCorners a b)
  | .text o w h _   => some { minX := o.x, minY := o.y, maxX := o.x + w, maxY := o.y + h }

theorem ShapeKind.bbox_wf (k : ShapeKind) (b : BBox) (h : k.bbox = some b) : b.Wf := by
  cases k with
  | freehand pts => exact pointsBBox_wf pts b h
  | rect a b' =>
    simp only [ShapeKind.bbox, Option.some.injEq] at h; subst h; exact BBox.fromCorners_wf a b'
  | ellipse a b' =>
    simp only [ShapeKind.bbox, Option.some.injEq] at h; subst h; exact BBox.fromCorners_wf a b'
  | line a b' =>
    simp only [ShapeKind.bbox, Option.some.injEq] at h; subst h; exact BBox.fromCorners_wf a b'
  | arrow a b' =>
    simp only [ShapeKind.bbox, Option.some.injEq] at h; subst h; exact BBox.fromCorners_wf a b'
  | text o w h' _ =>
    simp only [ShapeKind.bbox, Option.some.injEq] at h; subst h
    unfold BBox.Wf; dsimp only; omega

/-- Canvas camera with integer pan and bounded zoom (in percent: 20..400, 100 = 1.0x). -/
structure Camera where
  panX    : Int
  panY    : Int
  zoomPct : Nat
  deriving Repr, DecidableEq

def clampZoomPct (z : Nat) : Nat := max 20 (min z 400)

theorem clampZoomPct_bounds (z : Nat) :
    20 ≤ clampZoomPct z ∧ clampZoomPct z ≤ 400 := by
  unfold clampZoomPct; omega

def Camera.Wf (c : Camera) : Prop :=
  20 ≤ c.zoomPct ∧ c.zoomPct ≤ 400

def Camera.clamp (c : Camera) : Camera :=
  { c with zoomPct := clampZoomPct c.zoomPct }

theorem Camera.clamp_wf (c : Camera) : c.clamp.Wf :=
  clampZoomPct_bounds c.zoomPct

/-- World-to-screen projection using integer fixed-point zoom (`zoomPct / 100`). -/
def Camera.worldToScreen (c : Camera) (p : Pt) : Pt :=
  { x := ((p.x - c.panX) * Int.ofNat c.zoomPct) / 100
  , y := ((p.y - c.panY) * Int.ofNat c.zoomPct) / 100 }

/-- Inverse screen-to-world projection using integer fixed-point zoom (`zoomPct / 100`). -/
def Camera.screenToWorld (c : Camera) (s : Pt) : Pt :=
  { x := (s.x * 100) / Int.ofNat c.zoomPct + c.panX
  , y := (s.y * 100) / Int.ofNat c.zoomPct + c.panY }

def Shape.Wf (s : Shape) : Prop :=
  1 ≤ s.strokeWidth

/-- Hit-test topmost shape (reverse z-order) whose bounding box contains `pt`. -/
def hitTest (shapes : List Shape) (pt : Pt) : Option Nat :=
  (shapes.reverse.find? (fun s =>
    match s.kind.bbox with
    | some b => b.contains pt
    | none   => false)).map (·.id)

theorem hitTest_mem (shapes : List Shape) (pt : Pt) (id : Nat)
    (h : hitTest shapes pt = some id) :
    ∃ s ∈ shapes, s.id = id := by
  unfold hitTest at h
  cases hf : shapes.reverse.find? (fun s => match s.kind.bbox with | some b => b.contains pt | none => false) with
  | none => simp [hf] at h
  | some s =>
    simp [hf] at h
    have hmem := List.mem_of_find?_eq_some hf
    exact ⟨s, List.mem_reverse.mp hmem, h⟩

/-- Canvas document with undo/redo stacks of shape snapshots. -/
structure CanvasDoc where
  shapes : List Shape
  undo   : List (List Shape)
  redo   : List (List Shape)
  deriving Repr, DecidableEq

/-- Unique shape IDs invariant for a canvas document. -/
def CanvasDoc.UniqueIds (c : CanvasDoc) : Prop :=
  (c.shapes.map (·.id)).Nodup

def CanvasDoc.addShape (c : CanvasDoc) (s : Shape) : CanvasDoc :=
  { shapes := c.shapes ++ [s], undo := c.shapes :: c.undo, redo := [] }

def CanvasDoc.deleteShape (c : CanvasDoc) (id : Nat) : CanvasDoc :=
  { shapes := c.shapes.filter (fun s => s.id != id), undo := c.shapes :: c.undo, redo := [] }

def CanvasDoc.performUndo (c : CanvasDoc) : CanvasDoc :=
  match c.undo with
  | []      => c
  | u :: us => { shapes := u, undo := us, redo := c.shapes :: c.redo }

def CanvasDoc.performRedo (c : CanvasDoc) : CanvasDoc :=
  match c.redo with
  | []      => c
  | r :: rs => { shapes := r, undo := c.shapes :: c.undo, redo := rs }

theorem CanvasDoc.addShape_undo_roundtrip (c : CanvasDoc) (s : Shape) :
    (c.addShape s).performUndo.shapes = c.shapes ∧
    (c.addShape s).performUndo.performRedo.shapes = c.shapes ++ [s] ∧
    (c.addShape s).redo = [] := by
  simp [CanvasDoc.addShape, CanvasDoc.performUndo, CanvasDoc.performRedo]

theorem CanvasDoc.deleteShape_undo_roundtrip (c : CanvasDoc) (id : Nat) :
    (c.deleteShape id).performUndo.shapes = c.shapes ∧
    (c.deleteShape id).redo = [] := by
  simp [CanvasDoc.deleteShape, CanvasDoc.performUndo]

end Emaki.Canvas
