/-
  Contract of the inferred output rate (infer_rate in probe.odin).

  Operands are the u64 numerator and denominator of avg_frame_rate, modelled as
  Nat bounded by M. Parsing, processes and pixels are outside these theorems.
-/

namespace Emaki.FfmpegSource

def M : Nat := 18446744073709551615

def satAdd (a b : Nat) : Nat := min (a + b) M

def inferredRate (a b : Nat) : Nat :=
  if a = 0 ∨ b = 0 then 30 else max 1 (min 30 (satAdd a (b / 2) / b))

theorem rate_zero (a b : Nat) (h : a = 0 ∨ b = 0) : inferredRate a b = 30 := by
  unfold inferredRate
  rw [ite_eq_left h]

theorem rate_nonzero (a b : Nat) (ha : a ≠ 0) (hb : b ≠ 0) :
    inferredRate a b = max 1 (min 30 (min (a + b / 2) M / b)) := by
  have h : ¬(a = 0 ∨ b = 0) := by omega
  unfold inferredRate satAdd
  rw [ite_eq_right h]

theorem rate_lower (a b : Nat) : 1 ≤ inferredRate a b := by
  unfold inferredRate
  generalize satAdd a (b / 2) / b = q
  split <;> omega

theorem rate_upper (a b : Nat) : inferredRate a b ≤ 30 := by
  unfold inferredRate
  generalize satAdd a (b / 2) / b = q
  split <;> omega

/-- For interior thresholds without saturation, the result reaches k exactly
    when a / b is at least k - 1/2. -/
theorem rate_threshold (a b k : Nat) (ha : 0 < a) (hb : 0 < b) (hs : a + b / 2 ≤ M)
    (hk : 2 ≤ k) (hk30 : k ≤ 30) :
    k ≤ inferredRate a b ↔ (2 * k - 1) * b ≤ 2 * a := by
  have h0 : ¬(a = 0 ∨ b = 0) := by omega
  have hsat : satAdd a (b / 2) = a + b / 2 := by
    unfold satAdd
    exact Nat.min_eq_left hs
  have h1 : (2 * k - 1) * b = 2 * (k * b) - b := by
    rw [Nat.sub_mul, Nat.mul_assoc, Nat.one_mul]
  have h2 : k ≤ (a + b / 2) / b ↔ k * b ≤ a + b / 2 := Nat.le_div_iff_mul_le hb
  unfold inferredRate
  rw [ite_eq_right h0, hsat, h1]
  generalize (a + b / 2) / b = q at h2 ⊢
  generalize k * b = p at h2 ⊢
  constructor
  · intro h
    have hq : k ≤ q := by omega
    have hp := h2.mp hq
    omega
  · intro h
    have hp : p ≤ a + b / 2 := by omega
    have hq := h2.mpr hp
    omega

end Emaki.FfmpegSource

#print axioms Emaki.FfmpegSource.rate_zero
#print axioms Emaki.FfmpegSource.rate_nonzero
#print axioms Emaki.FfmpegSource.rate_lower
#print axioms Emaki.FfmpegSource.rate_upper
#print axioms Emaki.FfmpegSource.rate_threshold
