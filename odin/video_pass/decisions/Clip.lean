import Std.Tactic

/- Integer-only contract for one half-open destination axis. This does not
   cover floating-point conversion or the native region implementation. -/
namespace Emaki.VideoPass.Clip

def limit : Int := 2^52
def upper (a b : Int) : Int := if a ≤ b then b else a
def lower (a b : Int) : Int := if a ≤ b then a else b

theorem destination_bounds (lo hi : Int)
    (hlo : -limit ≤ lo) (hhi : hi ≤ limit) (ordered : lo < hi) :
    0 < hi - lo ∧ hi - lo ≤ 2^53 ∧ lo + (hi - lo) = hi ∧
    lo ≤ (2^63 - 1) - (hi - lo) := by
  simp only [limit] at hlo hhi
  omega

theorem intersection_membership (dlo dhi plo phi pixel : Int) :
    upper dlo plo ≤ pixel ∧ pixel < lower dhi phi ↔
      (dlo ≤ pixel ∧ pixel < dhi) ∧ (plo ≤ pixel ∧ pixel < phi) := by
  simp only [upper, lower]
  split <;> split <;> omega

-- Integer half-open intervals contain a common pixel exactly when their
-- intersection is nonempty.  No ordering assumptions on either input are
-- needed, so reversed and degenerate intervals are covered as well.
theorem intersection_nonempty_iff (dlo dhi plo phi : Int) :
    upper dlo plo < lower dhi phi ↔
      ∃ pixel : Int, (dlo ≤ pixel ∧ pixel < dhi) ∧
        (plo ≤ pixel ∧ pixel < phi) := by
  constructor
  · intro h
    have self : upper dlo plo ≤ upper dlo plo := by omega
    exact ⟨upper dlo plo, (intersection_membership _ _ _ _ _).mp ⟨self, h⟩⟩
  · rintro ⟨pixel, h⟩
    have bounds := (intersection_membership _ _ _ _ _).mpr h
    omega

theorem clipped_bounds (dlo dhi plo phi target : Int)
    (parentLo : 0 ≤ plo) (parentHi : phi ≤ target)
    (targetBound : target ≤ 16384)
    (_nonempty : upper dlo plo < lower dhi phi) :
    0 ≤ upper dlo plo ∧ lower dhi phi ≤ target ∧
    upper dlo plo ≤ (2^63 - 1) - (lower dhi phi - upper dlo plo) := by
  simp only [upper, lower] at *
  split at * <;> split at * <;> omega

-- The intersection remains inside both original intervals, and its width
-- reconstructs the original upper edge.  This is an integer contract only;
-- it does not assert that the native conversion implements it.
theorem clipped_containment_and_reconstruction (dlo dhi plo phi : Int)
    (nonempty : upper dlo plo < lower dhi phi) :
    dlo ≤ upper dlo plo ∧ plo ≤ upper dlo plo ∧
    lower dhi phi ≤ dhi ∧ lower dhi phi ≤ phi ∧
    0 < lower dhi phi - upper dlo plo ∧
    upper dlo plo + (lower dhi phi - upper dlo plo) = lower dhi phi := by
  simp only [upper, lower] at *
  split at * <;> split at * <;> omega

end Emaki.VideoPass.Clip
