import Std

-- Mathematical contract for the integer seek mapping. Floating point
-- quantization and the native u128 implementation are outside this theorem.
def seek (duration units : Nat) : Nat := duration * min units 1000000 / 1000000

theorem seek_zero (duration : Nat) : seek duration 0 = 0 := by
  simp [seek]

-- An empty timeline cannot produce a nonzero target at any track position.
theorem seek_empty_duration (units : Nat) : seek 0 units = 0 := by
  simp [seek]

theorem seek_endpoint (duration units : Nat) (h : 1000000 ≤ units) :
    seek duration units = duration := by
  simp [seek, Nat.min_eq_right h]

theorem seek_bound (duration units : Nat) : seek duration units ≤ duration := by
  apply Nat.div_le_of_le_mul
  simpa [Nat.mul_comm] using Nat.mul_le_mul_left duration (Nat.min_le_right units 1000000)

-- Integer division rounds down by less than one timeline millisecond.
theorem seek_rounding (duration units : Nat) :
    duration * min units 1000000 - seek duration units * 1000000 < 1000000 := by
  let product := duration * min units 1000000
  have h := Nat.mod_add_div product 1000000
  have bound := Nat.mod_lt product (by decide : 0 < 1000000)
  simp only [seek]
  change product - product / 1000000 * 1000000 < 1000000
  omega

-- If the scaled target is integral, the mapping loses no precision.
theorem seek_exact (duration units : Nat)
    (h : duration * min units 1000000 % 1000000 = 0) :
    seek duration units * 1000000 = duration * min units 1000000 := by
  have divmod := Nat.mod_add_div (duration * min units 1000000) 1000000
  simp only [seek]
  omega

theorem seek_monotone (duration a b : Nat) (h : a ≤ b) :
    seek duration a ≤ seek duration b := by
  apply Nat.div_le_div_right
  have hm : min a 1000000 ≤ min b 1000000 := by omega
  exact Nat.mul_le_mul_left duration hm

-- A longer duration cannot move a fixed fractional seek backward.
theorem seek_duration_monotone (a b units : Nat) (h : a ≤ b) :
    seek a units ≤ seek b units := by
  apply Nat.div_le_div_right
  exact Nat.mul_le_mul_right (min units 1000000) h

theorem seek_product_fits_u128 (duration units : Nat)
    (hd : duration < 2^64) : duration * min units 1000000 < 2^128 := by
  have hu : min units 1000000 ≤ 1000000 := Nat.min_le_right ..
  have hp : duration * min units 1000000 ≤ duration * 1000000 :=
    Nat.mul_le_mul_left duration hu
  omega

#print axioms seek_zero
#print axioms seek_empty_duration
#print axioms seek_endpoint
#print axioms seek_bound
#print axioms seek_rounding
#print axioms seek_exact
#print axioms seek_monotone
#print axioms seek_duration_monotone
#print axioms seek_product_fits_u128
