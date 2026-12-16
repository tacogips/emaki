import Std

-- Mathematical contract for the integer seek mapping. Floating point
-- quantization and the native u128 implementation are outside this theorem.
def seek (duration units : Nat) : Nat := duration * min units 1000000 / 1000000

theorem seek_zero (duration : Nat) : seek duration 0 = 0 := by
  simp [seek]

theorem seek_endpoint (duration units : Nat) (h : 1000000 ≤ units) :
    seek duration units = duration := by
  simp [seek, Nat.min_eq_right h]

theorem seek_bound (duration units : Nat) : seek duration units ≤ duration := by
  apply Nat.div_le_of_le_mul
  simpa [Nat.mul_comm] using Nat.mul_le_mul_left duration (Nat.min_le_right units 1000000)

theorem seek_monotone (duration a b : Nat) (h : a ≤ b) :
    seek duration a ≤ seek duration b := by
  apply Nat.div_le_div_right
  have hm : min a 1000000 ≤ min b 1000000 := by omega
  exact Nat.mul_le_mul_left duration hm

theorem seek_product_fits_u128 (duration units : Nat)
    (hd : duration < 2^64) : duration * min units 1000000 < 2^128 := by
  have hu : min units 1000000 ≤ 1000000 := Nat.min_le_right ..
  have hp : duration * min units 1000000 ≤ duration * 1000000 :=
    Nat.mul_le_mul_left duration hu
  omega

#print axioms seek_zero
#print axioms seek_endpoint
#print axioms seek_bound
#print axioms seek_monotone
#print axioms seek_product_fits_u128
