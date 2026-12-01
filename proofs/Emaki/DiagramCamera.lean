/- Fixed-point camera operations for diagram documents. -/
namespace Emaki.DiagramCamera

def ZOOM_SCALE : Nat := 10000
def MIN_ZOOM : Nat := 500
def MAX_ZOOM : Nat := 160000

structure Pt where
  x : Int
  y : Int
  deriving Repr, DecidableEq

structure BBox where
  minX : Int
  minY : Int
  maxX : Int
  maxY : Int
  deriving Repr, DecidableEq

structure Camera where
  panX : Int
  panY : Int
  zoom : Nat
  deriving Repr, DecidableEq

def Camera.Wf (c : Camera) : Prop := MIN_ZOOM ≤ c.zoom ∧ c.zoom ≤ MAX_ZOOM

def clampZoom (z : Nat) : Nat := max MIN_ZOOM (min MAX_ZOOM z)

def worldToScreen (c : Camera) (p : Pt) : Pt :=
  ⟨Int.tdiv ((p.x - c.panX) * c.zoom) ZOOM_SCALE,
   Int.tdiv ((p.y - c.panY) * c.zoom) ZOOM_SCALE⟩

def screenToWorld (c : Camera) (s : Pt) : Pt :=
  ⟨Int.tdiv (s.x * ZOOM_SCALE) c.zoom + c.panX,
   Int.tdiv (s.y * ZOOM_SCALE) c.zoom + c.panY⟩

def zoomAt (c : Camera) (s : Pt) (z : Nat) : Camera :=
  let z' := clampZoom z
  let w := screenToWorld c s
  ⟨w.x - Int.tdiv (s.x * ZOOM_SCALE) z',
   w.y - Int.tdiv (s.y * ZOOM_SCALE) z', z'⟩

/-- Fit a bounding box into a viewport, centering it after zoom clamping. -/
def fitToBounds (b : BBox) (vw vh margin : Int) : Camera :=
  let width := max 1 (b.maxX - b.minX)
  let height := max 1 (b.maxY - b.minY)
  let usableW := max 0 (vw - 2 * margin)
  let usableH := max 0 (vh - 2 * margin)
  let z := clampZoom (min (Int.tdiv (usableW * ZOOM_SCALE) width).toNat
    (Int.tdiv (usableH * ZOOM_SCALE) height).toNat)
  ⟨Int.tdiv (b.minX + b.maxX) 2 - Int.tdiv (vw * ZOOM_SCALE) (2 * z),
   Int.tdiv (b.minY + b.maxY) 2 - Int.tdiv (vh * ZOOM_SCALE) (2 * z), z⟩

theorem clampZoom_wf (z : Nat) : MIN_ZOOM ≤ clampZoom z ∧ clampZoom z ≤ MAX_ZOOM := by
  unfold clampZoom MIN_ZOOM MAX_ZOOM
  omega

theorem zoomAt_wf (c : Camera) (s : Pt) (z : Nat) : (zoomAt c s z).Wf := by
  exact clampZoom_wf z

theorem fitToBounds_wf (b : BBox) (vw vh margin : Int) :
    (fitToBounds b vw vh margin).Wf := by
  exact clampZoom_wf _

theorem zoomAt_fixes_anchor (c : Camera) (s : Pt) (z : Nat) :
    screenToWorld (zoomAt c s z) s = screenToWorld c s := by
  cases s
  simp [screenToWorld, zoomAt]
  omega

end Emaki.DiagramCamera
