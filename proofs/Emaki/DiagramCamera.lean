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

theorem roundtrip_axis (s : Int) (z : Nat) (hz : 0 < z) :
    (Int.tdiv (Int.tdiv (s * 10000) z * z) 10000 - s).natAbs ≤ (z + 9999) / 10000 := by
  have hp : (0 : Int) < z := by omega
  have hb : (z : Int) ≤ ((z + 9999) / 10000 : Nat) * 10000 := by omega
  have poscase : ∀ s : Int, 0 ≤ s →
      (Int.tdiv (Int.tdiv (s * 10000) z * z) 10000 - s).natAbs ≤ (z + 9999) / 10000 := by
    intro s hs
    have hq : 0 ≤ Int.tdiv (s * 10000) z := Int.tdiv_nonneg (by omega) (by omega)
    have ht : 0 ≤ Int.tdiv (s * 10000) z * z := Int.mul_nonneg hq (by omega)
    have h1 := Int.tmod_add_tdiv_mul (s * 10000) z
    have h2 := Int.tmod_add_tdiv_mul (Int.tdiv (s * 10000) z * z) 10000
    have r1 := Int.tmod_nonneg (z : Int) (show 0 ≤ s * 10000 by omega)
    have r1b := Int.tmod_lt_of_pos (s * 10000) hp
    have r2 := Int.tmod_nonneg 10000 ht
    have r2b := Int.tmod_lt_of_pos (Int.tdiv (s * 10000) z * z) (by decide : (0 : Int) < 10000)
    have hr : Int.tdiv (Int.tdiv (s * 10000) z * z) 10000 - s ≤ 0 := by omega
    have habs := Int.ofNat_natAbs_of_nonpos hr
    omega
  by_cases hs : 0 ≤ s
  · exact poscase s hs
  · have h := poscase (-s) (by omega)
    simp only [Int.neg_mul, Int.neg_tdiv] at h
    have he : -((s * 10000).tdiv ↑z * ↑z).tdiv 10000 - -s =
        -(((s * 10000).tdiv ↑z * ↑z).tdiv 10000 - s) := by omega
    rw [he, Int.natAbs_neg] at h
    exact h

theorem worldToScreen_screenToWorld_bound (c : Camera) (s : Pt) (h : c.Wf) :
    ((worldToScreen c (screenToWorld c s)).x - s.x).natAbs ≤ (c.zoom + 9999) / 10000 ∧
    ((worldToScreen c (screenToWorld c s)).y - s.y).natAbs ≤ (c.zoom + 9999) / 10000 := by
  have hz : 0 < c.zoom := by unfold Camera.Wf MIN_ZOOM at h; omega
  constructor <;> simp only [worldToScreen, screenToWorld, ZOOM_SCALE] <;>
    simpa using roundtrip_axis _ c.zoom hz

end Emaki.DiagramCamera
