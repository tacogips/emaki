import Emaki.DiagramFormula

namespace Emaki.DiagramPort

open Emaki.DiagramFormula

def POS_SCALE : Nat := 10000

def lerpSpan (x1 y1 x2 y2 : Int) (posFp : Nat) : Int × Int :=
  (x1 + Int.tdiv ((x2 - x1) * posFp) POS_SCALE,
   y1 + Int.tdiv ((y2 - y1) * posFp) POS_SCALE)

def transformPort (ex ey w h rot : Int) (flipX flipY : Bool) (lx ly : Int) : Int × Int :=
  let cx := Int.tdiv w 2
  let cy := Int.tdiv h 2
  let dx := if flipX then -(lx - cx) else lx - cx
  let dy := if flipY then -(ly - cy) else ly - cy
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

theorem transformPort_center_fixed (ex ey w h rot : Int) (fx fy : Bool) :
    transformPort ex ey w h rot fx fy (Int.tdiv w 2) (Int.tdiv h 2) =
      (ex + Int.tdiv w 2, ey + Int.tdiv h 2) := by
  cases fx <;> cases fy <;> simp [transformPort, Int.tdiv]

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
