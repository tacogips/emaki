import Emaki.DiagramFormula

namespace Emaki.DiagramPort

open Emaki.DiagramFormula

def POS_SCALE : Nat := 10000

def lerpSpan (x1 y1 x2 y2 : Int) (posFp : Nat) : Int × Int :=
  (x1 + Int.tdiv ((x2 - x1) * posFp) POS_SCALE,
   y1 + Int.tdiv ((y2 - y1) * posFp) POS_SCALE)

def flipLocal (w h : Int) (flipX flipY : Bool) (lx ly : Int) : Int × Int :=
  let cx := Int.tdiv w 2
  let cy := Int.tdiv h 2
  (if flipX then 2 * cx - lx else lx, if flipY then 2 * cy - ly else ly)

def transformPort (ex ey w h rot : Int) (flipX flipY : Bool) (lx ly : Int) : Int × Int :=
  let cx := Int.tdiv w 2
  let cy := Int.tdiv h 2
  let (lx1, ly1) := flipLocal w h flipX flipY lx ly
  let dx := lx1 - cx
  let dy := ly1 - cy
  (ex + cx + Int.tdiv (dx * cosFixed rot - dy * sinFixed rot) TRIG_SCALE,
   ey + cy + Int.tdiv (dx * sinFixed rot + dy * cosFixed rot) TRIG_SCALE)

def transformDir (dir rot : Int) (flipX flipY : Bool) : Int :=
  let d := if flipX then 10800000 - dir else dir
  let d := if flipY then -d else d
  (d + rot) % 21600000

theorem lerpSpan_zero (x1 y1 x2 y2 : Int) :
    lerpSpan x1 y1 x2 y2 0 = (x1, y1) := by
  simp [lerpSpan, POS_SCALE, Int.tdiv]

theorem lerpSpan_one (x1 y1 x2 y2 : Int) :
    lerpSpan x1 y1 x2 y2 10000 = (x2, y2) := by
  simp [lerpSpan, POS_SCALE]
  omega

private theorem lerp_axis_bounds (x y : Int) (p : Nat) (hp : p ≤ 10000) :
    min x y ≤ x + Int.tdiv ((y - x) * p) 10000 ∧
    x + Int.tdiv ((y - x) * p) 10000 ≤ max x y := by
  have pp : (p : Int) ≤ 10000 := by omega
  have p0 : (0 : Int) ≤ p := by omega
  by_cases h : x ≤ y
  · have d0 : 0 ≤ y - x := by omega
    have mul0 : 0 ≤ (y - x) * p := Int.mul_nonneg d0 p0
    have mulhi : (y - x) * p ≤ (y - x) * 10000 :=
      Int.mul_le_mul_of_nonneg_left pp d0
    have q0 : 0 ≤ Int.tdiv ((y - x) * p) 10000 := Int.tdiv_nonneg mul0 (by omega)
    have qhi := Int.tdiv_le_tdiv (show (0 : Int) < 10000 by omega) mulhi
    simp only [Int.mul_tdiv_cancel _ (show (10000 : Int) ≠ 0 by decide)] at qhi
    simp only [Int.min_eq_left h, Int.max_eq_right h]
    omega
  · have d0 : 0 ≤ x - y := by omega
    have mul0 : 0 ≤ (x - y) * p := Int.mul_nonneg d0 p0
    have mulhi : (x - y) * p ≤ (x - y) * 10000 :=
      Int.mul_le_mul_of_nonneg_left pp d0
    have q0 : 0 ≤ Int.tdiv ((x - y) * p) 10000 := Int.tdiv_nonneg mul0 (by omega)
    have qhi := Int.tdiv_le_tdiv (show (0 : Int) < 10000 by omega) mulhi
    simp only [Int.mul_tdiv_cancel _ (show (10000 : Int) ≠ 0 by decide)] at qhi
    have neg : (y - x) * (p : Int) = -((x - y) * p) := by
      rw [← Int.neg_mul]; congr 1 <;> omega
    rw [neg, Int.neg_tdiv]
    simp only [Int.min_eq_right (by omega : y ≤ x), Int.max_eq_left (by omega : y ≤ x)]
    omega

theorem lerpSpan_bounds (x1 y1 x2 y2 : Int) (posFp : Nat) (h : posFp ≤ POS_SCALE) :
    min x1 x2 ≤ (lerpSpan x1 y1 x2 y2 posFp).1 ∧
    (lerpSpan x1 y1 x2 y2 posFp).1 ≤ max x1 x2 ∧
    min y1 y2 ≤ (lerpSpan x1 y1 x2 y2 posFp).2 ∧
    (lerpSpan x1 y1 x2 y2 posFp).2 ≤ max y1 y2 := by
  exact ⟨(lerp_axis_bounds x1 x2 posFp h).1, (lerp_axis_bounds x1 x2 posFp h).2,
    (lerp_axis_bounds y1 y2 posFp h).1, (lerp_axis_bounds y1 y2 posFp h).2⟩

theorem flipLocal_flipX_involutive (w h lx ly : Int) :
    let p := flipLocal w h true false lx ly
    flipLocal w h true false p.1 p.2 = (lx, ly) := by
  simp [flipLocal]
  omega

theorem flipLocal_flipY_involutive (w h lx ly : Int) :
    let p := flipLocal w h false true lx ly
    flipLocal w h false true p.1 p.2 = (lx, ly) := by
  simp [flipLocal]
  omega

theorem transformPort_identity (ex ey w h lx ly : Int) :
    transformPort ex ey w h 0 false false lx ly = (ex + lx, ey + ly) := by
  simp [transformPort, flipLocal, cosFixed, sinFixed, quarterInterpolated,
    ANGLE_UNIT, FULL_CIRCLE, sinQuarter, sinValues, TRIG_SCALE]
  omega

theorem transformPort_center_fixed (ex ey w h rot : Int) (fx fy : Bool) :
    transformPort ex ey w h rot fx fy (Int.tdiv w 2) (Int.tdiv h 2) =
      (ex + Int.tdiv w 2, ey + Int.tdiv h 2) := by
  cases fx <;> cases fy <;> simp [transformPort, flipLocal, show ∀ a : Int, 2 * a - a - a = 0 by intro a; omega, Int.zero_tdiv]

theorem transformPort_cardinal_isometry (ex ey w h rot lx ly : Int) (fx fy : Bool)
    (hr : rot = 0 ∨ rot = 5400000 ∨ rot = 10800000 ∨ rot = 16200000) :
    let q := transformPort ex ey w h rot fx fy lx ly
    let dx := q.1 - (ex + Int.tdiv w 2)
    let dy := q.2 - (ey + Int.tdiv h 2)
    dx * dx + dy * dy = (lx - Int.tdiv w 2) * (lx - Int.tdiv w 2) +
      (ly - Int.tdiv h 2) * (ly - Int.tdiv h 2) := by
  rcases hr with rfl | rfl | rfl | rfl <;> cases fx <;> cases fy <;>
    simp [transformPort, flipLocal, cosFixed, sinFixed, quarterInterpolated,
      ANGLE_UNIT, FULL_CIRCLE, sinQuarter, sinValues, TRIG_SCALE,
      show ∀ a b : Int, a + b - a = b by intro a b; omega,
      show ∀ a b : Int, 2 * a - b - a = -(b - a) by intro a b; omega,
      show ∀ a : Int, Int.tdiv (a * (-1000000)) 1000000 = -a by
        intro a; rw [show a * (-1000000) = -(a * 1000000) by omega, Int.neg_tdiv]; simp,
      Int.neg_mul_neg] <;> omega

private theorem trunc_bound (a : Int) :
    ((Int.tdiv a TRIG_SCALE) * TRIG_SCALE - a).natAbs < TRIG_SCALE := by
  have he : Int.tdiv a TRIG_SCALE * TRIG_SCALE - a = -Int.tmod a TRIG_SCALE := by
    have h := Int.tdiv_mul_add_tmod a TRIG_SCALE
    omega
  rw [he, Int.natAbs_neg, Int.natAbs_tmod]
  exact Nat.mod_lt _ (by decide)

theorem transformPort_rot_trunc_bound (ex ey w h rot lx ly : Int) (fx fy : Bool) :
    let p := flipLocal w h fx fy lx ly
    let dx1 := p.1 - Int.tdiv w 2
    let dy1 := p.2 - Int.tdiv h 2
    let q := transformPort ex ey w h rot fx fy lx ly
    let dx2 := q.1 - (ex + Int.tdiv w 2)
    let dy2 := q.2 - (ey + Int.tdiv h 2)
    (dx2 * TRIG_SCALE - (dx1 * cosFixed rot - dy1 * sinFixed rot)).natAbs < TRIG_SCALE ∧
    (dy2 * TRIG_SCALE - (dx1 * sinFixed rot + dy1 * cosFixed rot)).natAbs < TRIG_SCALE := by
  simp only [transformPort, show ∀ a b : Int, a + b - a = b by intro a b; omega]
  constructor <;> apply trunc_bound

theorem transformDir_in_range (dir rot : Int) (fx fy : Bool) :
    0 ≤ transformDir dir rot fx fy ∧ transformDir dir rot fx fy < 21600000 := by
  simp only [transformDir]
  exact ⟨Int.emod_nonneg _ (by decide), Int.emod_lt_of_pos _ (by decide)⟩

theorem transformPort_rot360 (ex ey w h rot : Int) (fx fy : Bool) (lx ly : Int) :
    transformPort ex ey w h (rot + 21600000) fx fy lx ly =
      transformPort ex ey w h rot fx fy lx ly := by
  simp [transformPort, cosFixed, sinFixed_period, show rot + 21600000 + 5400000 =
    (rot + 5400000) + 21600000 by omega]

end Emaki.DiagramPort
