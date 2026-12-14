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

/-! ## Additions for `odin/drawing`

Everything above is the baseline model, unchanged. The statements below are about the abstract
model only (unbounded `Int`/`Nat`, snapshots as lists). Floating point, finite-input policy,
allocation, UTF-8 and ownership are checked by the Odin tests. Two baseline facts are not
universal restore guarantees: `ShapeKind.text` uses natural dimensions (the Odin port accepts
finite negative `f32` dimensions), and `Shape.Wf` (`1 ≤ strokeWidth`) holds only for shapes
added through the runtime, because restore preserves stored widths verbatim. -/

/-! ### Projections at unit zoom -/

theorem Camera.worldToScreen_unit (p : Pt) :
    ({ panX := 0, panY := 0, zoomPct := 100 } : Camera).worldToScreen p = p := by
  obtain ⟨x, y⟩ := p
  show (⟨(x - 0) * 100 / 100, (y - 0) * 100 / 100⟩ : Pt) = ⟨x, y⟩
  have hx : (x - 0) * 100 / 100 = x := by omega
  have hy : (y - 0) * 100 / 100 = y := by omega
  rw [hx, hy]

theorem Camera.screenToWorld_unit (p : Pt) :
    ({ panX := 0, panY := 0, zoomPct := 100 } : Camera).screenToWorld p = p := by
  obtain ⟨x, y⟩ := p
  show (⟨x * 100 / 100 + 0, y * 100 / 100 + 0⟩ : Pt) = ⟨x, y⟩
  have hx : x * 100 / 100 + 0 = x := by omega
  have hy : y * 100 / 100 + 0 = y := by omega
  rw [hx, hy]

/-! ### Hit testing: topmost containing shape -/

def Shape.hits (s : Shape) (pt : Pt) : Bool :=
  match s.kind.bbox with
  | some b => b.contains pt
  | none   => false

theorem hitTest_eq (shapes : List Shape) (pt : Pt) :
    hitTest shapes pt = (shapes.reverse.find? (fun s => s.hits pt)).map (·.id) := rfl

theorem find?_prefix_miss {α : Type} (p : α → Bool) (s : α) (back : List α)
    (hs : p s = true) :
    ∀ (front : List α), (∀ t ∈ front, p t = false) → (front ++ s :: back).find? p = some s
  | [], _ => by simp [hs]
  | x :: xs, hf => by
    have hx : p x = false := hf x (by simp)
    have ih := find?_prefix_miss p s back hs xs (fun t ht => hf t (by simp [ht]))
    simp [hx, ih]

/-- If `s` contains the point and no shape drawn after it does, `s` is the hit. -/
theorem hitTest_last (shapes pre post : List Shape) (s : Shape) (pt : Pt)
    (hs : shapes = pre ++ s :: post) (hhit : s.hits pt = true)
    (hmiss : ∀ t ∈ post, t.hits pt = false) :
    hitTest shapes pt = some s.id := by
  have hrev : shapes.reverse = post.reverse ++ s :: pre.reverse := by
    subst hs; simp
  have h := find?_prefix_miss (fun t => t.hits pt) s pre.reverse hhit post.reverse
    (fun t ht => hmiss t (List.mem_reverse.mp ht))
  rw [hitTest_eq, hrev, h] <;> rfl

/-! ### Clear and the guarded delete -/

def CanvasDoc.clearAll (c : CanvasDoc) : CanvasDoc :=
  { shapes := [], undo := c.shapes :: c.undo, redo := [] }

/-- Clear is a no-op on an empty list (no history entry, redo kept). -/
def CanvasDoc.clear (c : CanvasDoc) : CanvasDoc :=
  if c.shapes = [] then c else c.clearAll

theorem CanvasDoc.clear_empty (c : CanvasDoc) (h : c.shapes = []) : c.clear = c := by
  rw [CanvasDoc.clear, ite_eq_left h]

theorem CanvasDoc.clear_nonempty (c : CanvasDoc) (s : Shape) (ss : List Shape)
    (h : c.shapes = s :: ss) : c.clear = c.clearAll := by
  have hne : ¬ c.shapes = [] := by rw [h]; exact List.cons_ne_nil _ _
  rw [CanvasDoc.clear, ite_eq_right hne]

/-- Undo of a clear restores the list; redo of that undo clears again; redo is invalidated. -/
theorem CanvasDoc.clear_undo_roundtrip (c : CanvasDoc) (s : Shape) (ss : List Shape)
    (h : c.shapes = s :: ss) :
    c.clear.performUndo.shapes = c.shapes ∧
    c.clear.performUndo.performRedo.shapes = [] ∧
    c.clear.redo = [] := by
  rw [CanvasDoc.clear_nonempty c s ss h]
  simp [CanvasDoc.clearAll, CanvasDoc.performUndo, CanvasDoc.performRedo]

/-- The baseline `deleteShape` is unconditional; the runtime only edits when the ID exists. -/
def CanvasDoc.deleteChecked (c : CanvasDoc) (id : Nat) : CanvasDoc :=
  if id ∈ c.shapes.map (·.id) then c.deleteShape id else c

theorem CanvasDoc.deleteChecked_missing (c : CanvasDoc) (id : Nat)
    (h : id ∉ c.shapes.map (·.id)) : c.deleteChecked id = c := by
  rw [CanvasDoc.deleteChecked, ite_eq_right h]

theorem CanvasDoc.deleteChecked_present (c : CanvasDoc) (id : Nat)
    (h : id ∈ c.shapes.map (·.id)) :
    (c.deleteChecked id).performUndo.shapes = c.shapes ∧ (c.deleteChecked id).redo = [] := by
  rw [CanvasDoc.deleteChecked, ite_eq_left h]
  exact CanvasDoc.deleteShape_undo_roundtrip c id

/-- Empty-stack undo and redo change nothing. -/
theorem CanvasDoc.undo_empty (c : CanvasDoc) (h : c.undo = []) : c.performUndo = c := by
  simp [CanvasDoc.performUndo, h]

theorem CanvasDoc.redo_empty (c : CanvasDoc) (h : c.redo = []) : c.performRedo = c := by
  simp [CanvasDoc.performRedo, h]

/-- Undo then redo returns the exact document when a step existed. -/
theorem CanvasDoc.undo_redo_exact (c : CanvasDoc) (u : List Shape) (us : List (List Shape))
    (h : c.undo = u :: us) : c.performUndo.performRedo = c := by
  obtain ⟨sh, un, re⟩ := c
  have h' : un = u :: us := h
  subst h'
  simp [CanvasDoc.performUndo, CanvasDoc.performRedo]

theorem CanvasDoc.redo_undo_exact (c : CanvasDoc) (r : List Shape) (rs : List (List Shape))
    (h : c.redo = r :: rs) : c.performRedo.performUndo = c := by
  obtain ⟨sh, un, re⟩ := c
  have h' : re = r :: rs := h
  subst h'
  simp [CanvasDoc.performUndo, CanvasDoc.performRedo]

/-! ### Fresh IDs across all reachable snapshots

`IdDoc` pairs a document with the next-ID counter. `Good n l` says a snapshot has distinct
IDs, all below `n`. Every snapshot (current list, undo and redo stacks) stays good, and the
counter only grows, so an issued ID never repeats even after undo. -/

inductive Distinct : List Nat → Prop
  | nil : Distinct []
  | cons {x : Nat} {xs : List Nat} : x ∉ xs → Distinct xs → Distinct (x :: xs)

theorem Distinct.append_fresh {l : List Nat} (h : Distinct l) :
    ∀ n, n ∉ l → Distinct (l ++ [n]) := by
  induction h with
  | nil =>
    intro n _
    exact Distinct.cons (by simp) Distinct.nil
  | @cons x xs hx _ ih =>
    intro n hn
    have hn' : n ∉ xs := fun hm => hn (List.mem_cons_of_mem x hm)
    have hxn : x ≠ n := fun heq => hn (by simp [heq])
    exact Distinct.cons (by simp [hx, hxn]) (ih n hn')

abbrev Good (n : Nat) (l : List Shape) : Prop :=
  Distinct (l.map (·.id)) ∧ ∀ s ∈ l, s.id < n

theorem Good.mono {n m : Nat} {l : List Shape} (h : Good n l) (hle : n ≤ m) : Good m l :=
  ⟨h.1, fun s hs => Nat.lt_of_lt_of_le (h.2 s hs) hle⟩

theorem good_filter (p : Shape → Bool) :
    ∀ (l : List Shape) (n : Nat), Good n l → Good n (l.filter p)
  | [], _, h => h
  | x :: xs, n, h => by
    have hd : Distinct (x.id :: xs.map (·.id)) := h.1
    have hb : ∀ s ∈ xs, s.id < n := fun s hs => h.2 s (List.mem_cons_of_mem x hs)
    have hxn : x.id < n := h.2 x (by simp)
    cases hd with
    | cons hx hd' =>
      have ih := good_filter p xs n ⟨hd', hb⟩
      by_cases hp : p x = true
      · have e : (x :: xs).filter p = x :: xs.filter p := by simp [List.filter, hp]
        rw [e]
        refine ⟨Distinct.cons ?_ ih.1, ?_⟩
        · intro hm
          obtain ⟨y, hy, hyid⟩ := List.mem_map.mp hm
          exact hx (List.mem_map.mpr ⟨y, (List.mem_filter.mp hy).1, hyid⟩)
        · intro s hs
          rcases List.mem_cons.mp hs with h1 | h1
          · rw [h1]; exact hxn
          · exact ih.2 s h1
      · have e : (x :: xs).filter p = xs.filter p := by simp [List.filter, hp]
        rw [e]
        exact ih

structure IdDoc where
  doc  : CanvasDoc
  next : Nat

abbrev IdDoc.Inv (d : IdDoc) : Prop :=
  Good d.next d.doc.shapes ∧
  (∀ l ∈ d.doc.undo, Good d.next l) ∧
  (∀ l ∈ d.doc.redo, Good d.next l)

def IdDoc.init : IdDoc := { doc := { shapes := [], undo := [], redo := [] }, next := 1 }

def IdDoc.add (d : IdDoc) (k : ShapeKind) (w : Nat) : IdDoc :=
  { doc := d.doc.addShape { id := d.next, kind := k, strokeWidth := w }, next := d.next + 1 }

def IdDoc.del (d : IdDoc) (id : Nat) : IdDoc := { d with doc := d.doc.deleteChecked id }

def IdDoc.clr (d : IdDoc) : IdDoc := { d with doc := d.doc.clear }

def IdDoc.undo (d : IdDoc) : IdDoc := { d with doc := d.doc.performUndo }

def IdDoc.redo (d : IdDoc) : IdDoc := { d with doc := d.doc.performRedo }

/-- Every existing shape has an ID different from the next one to be issued. -/
theorem IdDoc.next_fresh (d : IdDoc) (h : d.Inv) : ∀ s ∈ d.doc.shapes, s.id ≠ d.next := by
  intro s hs heq
  have := h.1.2 s hs
  omega

theorem IdDoc.add_next (d : IdDoc) (k : ShapeKind) (w : Nat) : (d.add k w).next = d.next + 1 :=
  rfl

theorem IdDoc.add_inv (d : IdDoc) (k : ShapeKind) (w : Nat) (h : d.Inv) : (d.add k w).Inv := by
  obtain ⟨g1, g2, g3⟩ := h
  refine ⟨?_, ?_, ?_⟩
  · show Good (d.next + 1) (d.doc.shapes ++ [{ id := d.next, kind := k, strokeWidth := w }])
    refine ⟨?_, ?_⟩
    · have hfresh : d.next ∉ d.doc.shapes.map (·.id) := by
        intro hm
        obtain ⟨t, ht, hid⟩ := List.mem_map.mp hm
        have h2 : t.id = d.next := hid
        have h3 := g1.2 t ht
        omega
      have hd := Distinct.append_fresh g1.1 d.next hfresh
      first
        | (rw [List.map_append]; exact hd)
        | simpa [List.map_append] using hd
    · intro s hs
      rcases List.mem_append.mp hs with h1 | h1
      · have h3 := g1.2 s h1
        omega
      · have h3 : s = { id := d.next, kind := k, strokeWidth := w } := List.mem_singleton.mp h1
        rw [h3]
        show d.next < d.next + 1
        omega
  · intro l hl
    have hl' : l ∈ d.doc.shapes :: d.doc.undo := hl
    rcases List.mem_cons.mp hl' with h1 | h1
    · rw [h1]
      exact Good.mono g1 (Nat.le_succ _)
    · exact Good.mono (g2 l h1) (Nat.le_succ _)
  · intro l hl
    have hl' : l ∈ ([] : List (List Shape)) := hl
    simp at hl'

theorem IdDoc.del_inv (d : IdDoc) (id : Nat) (h : d.Inv) : (d.del id).Inv := by
  obtain ⟨g1, g2, g3⟩ := h
  by_cases hm : id ∈ d.doc.shapes.map (·.id)
  · have e : d.doc.deleteChecked id = d.doc.deleteShape id := by
      rw [CanvasDoc.deleteChecked, ite_eq_left hm]
    show IdDoc.Inv { d with doc := d.doc.deleteChecked id }
    rw [e]
    refine ⟨?_, ?_, ?_⟩
    · exact good_filter (fun s => s.id != id) d.doc.shapes d.next g1
    · intro l hl
      have hl' : l ∈ d.doc.shapes :: d.doc.undo := hl
      rcases List.mem_cons.mp hl' with h1 | h1
      · rw [h1]; exact g1
      · exact g2 l h1
    · intro l hl
      have hl' : l ∈ ([] : List (List Shape)) := hl
      simp at hl'
  · have e : d.doc.deleteChecked id = d.doc := by
      rw [CanvasDoc.deleteChecked, ite_eq_right hm]
    show IdDoc.Inv { d with doc := d.doc.deleteChecked id }
    rw [e]
    exact ⟨g1, g2, g3⟩

theorem IdDoc.clr_inv (d : IdDoc) (h : d.Inv) : (d.clr).Inv := by
  obtain ⟨g1, g2, g3⟩ := h
  by_cases h0 : d.doc.shapes = []
  · have e : d.doc.clear = d.doc := by rw [CanvasDoc.clear, ite_eq_left h0]
    show IdDoc.Inv { d with doc := d.doc.clear }
    rw [e]
    exact ⟨g1, g2, g3⟩
  · have e : d.doc.clear = d.doc.clearAll := by rw [CanvasDoc.clear, ite_eq_right h0]
    show IdDoc.Inv { d with doc := d.doc.clear }
    rw [e]
    refine ⟨⟨Distinct.nil, fun s hs => by simp [CanvasDoc.clearAll] at hs⟩, ?_, ?_⟩
    · intro l hl
      have hl' : l ∈ d.doc.shapes :: d.doc.undo := hl
      rcases List.mem_cons.mp hl' with h1 | h1
      · rw [h1]; exact g1
      · exact g2 l h1
    · intro l hl
      have hl' : l ∈ ([] : List (List Shape)) := hl
      simp at hl'

theorem IdDoc.undo_inv (d : IdDoc) (h : d.Inv) : (d.undo).Inv := by
  obtain ⟨g1, g2, g3⟩ := h
  cases hu : d.doc.undo with
  | nil =>
    have e : d.doc.performUndo = d.doc := by simp [CanvasDoc.performUndo, hu]
    show IdDoc.Inv { d with doc := d.doc.performUndo }
    rw [e]
    exact ⟨g1, g2, g3⟩
  | cons u us =>
    have e : d.doc.performUndo =
        { shapes := u, undo := us, redo := d.doc.shapes :: d.doc.redo } := by
      simp [CanvasDoc.performUndo, hu]
    show IdDoc.Inv { d with doc := d.doc.performUndo }
    rw [e]
    have gu : Good d.next u := g2 u (by rw [hu]; simp)
    have gus : ∀ l ∈ us, Good d.next l :=
      fun l hl => g2 l (by rw [hu]; exact List.mem_cons_of_mem u hl)
    refine ⟨gu, gus, ?_⟩
    intro l hl
    have hl' : l ∈ d.doc.shapes :: d.doc.redo := hl
    rcases List.mem_cons.mp hl' with h1 | h1
    · rw [h1]; exact g1
    · exact g3 l h1

theorem IdDoc.redo_inv (d : IdDoc) (h : d.Inv) : (d.redo).Inv := by
  obtain ⟨g1, g2, g3⟩ := h
  cases hr : d.doc.redo with
  | nil =>
    have e : d.doc.performRedo = d.doc := by simp [CanvasDoc.performRedo, hr]
    show IdDoc.Inv { d with doc := d.doc.performRedo }
    rw [e]
    exact ⟨g1, g2, g3⟩
  | cons r rs =>
    have e : d.doc.performRedo =
        { shapes := r, undo := d.doc.shapes :: d.doc.undo, redo := rs } := by
      simp [CanvasDoc.performRedo, hr]
    show IdDoc.Inv { d with doc := d.doc.performRedo }
    rw [e]
    have gr : Good d.next r := g3 r (by rw [hr]; simp)
    have grs : ∀ l ∈ rs, Good d.next l :=
      fun l hl => g3 l (by rw [hr]; exact List.mem_cons_of_mem r hl)
    refine ⟨gr, ?_, grs⟩
    intro l hl
    have hl' : l ∈ d.doc.shapes :: d.doc.undo := hl
    rcases List.mem_cons.mp hl' with h1 | h1
    · rw [h1]; exact g1
    · exact g2 l h1

inductive Reachable : IdDoc → Prop
  | init : Reachable IdDoc.init
  | add {d : IdDoc} (k : ShapeKind) (w : Nat) : Reachable d → Reachable (d.add k w)
  | del {d : IdDoc} (id : Nat) : Reachable d → Reachable (d.del id)
  | clr {d : IdDoc} : Reachable d → Reachable d.clr
  | undo {d : IdDoc} : Reachable d → Reachable d.undo
  | redo {d : IdDoc} : Reachable d → Reachable d.redo

/-- Every reachable document keeps distinct IDs below the counter in all its snapshots. -/
theorem Reachable.inv {d : IdDoc} (h : Reachable d) : d.Inv := by
  induction h with
  | init =>
    refine ⟨⟨Distinct.nil, fun s hs => by simp [IdDoc.init] at hs⟩, ?_, ?_⟩
    · intro l hl
      simp [IdDoc.init] at hl
    · intro l hl
      simp [IdDoc.init] at hl
  | add k w _ ih => exact IdDoc.add_inv _ k w ih
  | del id _ ih => exact IdDoc.del_inv _ id ih
  | clr _ ih => exact IdDoc.clr_inv _ ih
  | undo _ ih => exact IdDoc.undo_inv _ ih
  | redo _ ih => exact IdDoc.redo_inv _ ih

end Emaki.Canvas
