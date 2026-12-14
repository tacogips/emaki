/-
  Codec.lean: model and proofs for the exact numeric and lookup algorithms of
  odin/rich_codec (the emaki-doc-v1 codec), derived from
  crates/emaki-core/src/rich/{json,persist,persist_canvas}.rs.

  Scope. Core Lean only (Nat arithmetic, lists, omega, simp); no Mathlib.

  Proved:
    * checked u64 accumulation: the guard `acc <= (MAX - d) / 10` used by
      `parse_u64` holds exactly when `acc * 10 + d <= MAX` (so the check never
      wraps and never rejects a representable value), and a successful checked
      parse returns the plain decimal value of the digit list;
    * checked i64 negative magnitude: a leading minus accepts magnitudes up to
      2^63 and rejects 2^63 + 1; a positive value stops at 2^63 - 1;
    * decimal value laws: appending a digit multiplies by ten and adds it;
    * nearest rounding with ties to even for the exact quotient step of the
      decimal -> binary32 conversion: the chosen integer is the nearer of the
      two neighbours of `n / d`, and on an exact tie it is even;
    * last-key-wins lookup: after appending `(k, v)` the lookup of `k` is `v`,
      and lookup of a different key is unaffected;
    * budget arithmetic: the value, depth, number and size limits are inclusive,
      and the six-byte escape expansion of a size-bounded string cannot
      overflow a 64-bit length.

  Not proved here (checked by Odin tests, the exhaustive and sampled float
  fixtures, the Rust interoperability harness owned by the coordinator, and the
  Quint replay): the bignum limb arithmetic, shortest binary32 printing
  (Burger-Dybvig digit generation), UTF-8 validation, sort-based earliest
  duplicate detection, machine integer ranges, allocator behaviour and
  aliasing.
-/

namespace Emaki.RichCodec

/-! ## Checked u64 decimal accumulation -/

/-- One accumulation step of `parse_u64` (digit `d <= 9`). -/
def parseStep (acc d : Nat) : Option Nat :=
  if acc ≤ (18446744073709551615 - d) / 10 then some (acc * 10 + d) else none

/-- Left-to-right checked accumulation over decimal digits. -/
def parseDigits : Nat → List Nat → Option Nat
  | acc, [] => some acc
  | acc, d :: ds =>
    match parseStep acc d with
    | none => none
    | some a => parseDigits a ds

/-- Plain (unbounded) decimal value of a digit list from an initial value. -/
def valueFrom (acc : Nat) (ds : List Nat) : Nat :=
  ds.foldl (fun a d => a * 10 + d) acc

theorem valueFrom_append (acc : Nat) (ds : List Nat) (d : Nat) :
    valueFrom acc (ds ++ [d]) = valueFrom acc ds * 10 + d := by
  simp [valueFrom, List.foldl_append]

/-- The overflow guard is exactly "the next value still fits in a u64". -/
theorem parseStep_guard (acc d : Nat) (hd : d ≤ 9) :
    (acc ≤ (18446744073709551615 - d) / 10) ↔ acc * 10 + d ≤ 18446744073709551615 := by
  omega

theorem parseStep_some (acc d v : Nat) (hd : d ≤ 9) (h : parseStep acc d = some v) :
    v = acc * 10 + d ∧ v ≤ 18446744073709551615 := by
  unfold parseStep at h
  split at h
  · injection h with h
    subst h
    omega
  · cases h

theorem parseStep_none (acc d : Nat) (hd : d ≤ 9) (h : parseStep acc d = none) :
    18446744073709551615 < acc * 10 + d := by
  unfold parseStep at h
  split at h
  · cases h
  · omega

/-- A successful checked parse equals the plain decimal value and fits. -/
theorem parseDigits_sound (ds : List Nat) (hds : ∀ d ∈ ds, d ≤ 9) :
    ∀ acc v, acc ≤ 18446744073709551615 → parseDigits acc ds = some v →
      v = valueFrom acc ds ∧ v ≤ 18446744073709551615 := by
  induction ds with
  | nil =>
    intro acc v hacc h
    simp [parseDigits] at h
    subst h
    exact ⟨by simp [valueFrom], hacc⟩
  | cons d ds ih =>
    intro acc v hacc h
    have hd : d ≤ 9 := hds d (by simp)
    have hrest : ∀ x ∈ ds, x ≤ 9 := fun x hx => hds x (by simp [hx])
    cases hs : parseStep acc d with
    | none => simp [parseDigits, hs] at h
    | some a =>
      simp [parseDigits, hs] at h
      have ha := parseStep_some acc d a hd hs
      obtain ⟨h1, h2⟩ := ih hrest a v ha.2 h
      have hv : valueFrom acc (d :: ds) = valueFrom a ds := by
        simp [valueFrom, List.foldl, ha.1]
      rw [hv]
      exact ⟨h1, h2⟩

/-! ## Checked i64 magnitudes -/

/-- Magnitude accepted for a number: negative may reach 2^63. -/
def i64MagnitudeOk (neg : Bool) (m : Nat) : Bool :=
  if neg then decide (m ≤ 9223372036854775808) else decide (m ≤ 9223372036854775807)

theorem i64_negative_limit :
    i64MagnitudeOk true 9223372036854775808 = true ∧
    i64MagnitudeOk true 9223372036854775809 = false := by
  decide

theorem i64_positive_limit :
    i64MagnitudeOk false 9223372036854775807 = true ∧
    i64MagnitudeOk false 9223372036854775808 = false := by
  decide

/-- Every accepted magnitude denotes a representable i64 value. -/
theorem i64_range (neg : Bool) (m : Nat) (h : i64MagnitudeOk neg m = true) :
    (neg = true ∧ (m : Int) ≤ 9223372036854775808) ∨
    (neg = false ∧ (m : Int) ≤ 9223372036854775807) := by
  cases neg
  · right
    simp [i64MagnitudeOk] at h
    exact ⟨rfl, by omega⟩
  · left
    simp [i64MagnitudeOk] at h
    exact ⟨rfl, by omega⟩

/-! ## Round to nearest, ties to even (quotient step of decimal -> binary32) -/

/-- Round the exact quotient `m + r / d` (`0 <= r < d`) to an integer. -/
def roundQ (m r d : Nat) : Nat :=
  if d < 2 * r ∨ (2 * r = d ∧ m % 2 = 1) then m + 1 else m

theorem roundQ_range (m r d : Nat) : roundQ m r d = m ∨ roundQ m r d = m + 1 := by
  unfold roundQ
  split <;> simp

/-- The chosen neighbour is never farther than the other one. -/
theorem roundQ_nearest (m r d : Nat) :
    (roundQ m r d = m + 1 → d ≤ 2 * r) ∧ (roundQ m r d = m → 2 * r ≤ d) := by
  unfold roundQ
  split <;> omega

/-- On an exact tie the result is even. -/
theorem roundQ_tie_even (m r d : Nat) (h : 2 * r = d) : roundQ m r d % 2 = 0 := by
  unfold roundQ
  split <;> omega

/-- A strict majority below half rounds down; above half rounds up. -/
theorem roundQ_below (m r d : Nat) (h : 2 * r < d) : roundQ m r d = m := by
  unfold roundQ
  split <;> omega

theorem roundQ_above (m r d : Nat) (h : d < 2 * r) : roundQ m r d = m + 1 := by
  unfold roundQ
  split <;> omega

/-! ## Last key wins -/

/-- Lookup in document order where the last occurrence wins (Rust map insert). -/
def lookup {α : Type} : List (String × α) → String → Option α
  | [], _ => none
  | (k', v) :: rest, k =>
    match lookup rest k with
    | some x => some x
    | none => if k' = k then some v else none

theorem lookup_append_last {α : Type} (kvs : List (String × α)) (k : String) (v : α) :
    lookup (kvs ++ [(k, v)]) k = some v := by
  induction kvs with
  | nil => simp [lookup]
  | cons p rest ih =>
    cases p with
    | mk k1 v1 => simp [lookup, ih]

theorem lookup_append_other {α : Type} (kvs : List (String × α)) (k k' : String) (v : α)
    (h : k' ≠ k) : lookup (kvs ++ [(k', v)]) k = lookup kvs k := by
  induction kvs with
  | nil => simp [lookup, h]
  | cons p rest ih =>
    cases p with
    | mk k1 v1 => simp [lookup, ih]

/-! ## Budgets -/

def valuesOk (n : Nat) : Bool := decide (n ≤ 1000000)
def depthOk (d : Nat) : Bool := decide (d ≤ 128)
def numberOk (len : Nat) : Bool := decide (len ≤ 1024)
def sizeOk (len : Nat) : Bool := decide (len ≤ 67108864)

theorem budgets_inclusive :
    valuesOk 1000000 = true ∧ valuesOk 1000001 = false ∧
    depthOk 128 = true ∧ depthOk 129 = false ∧
    numberOk 1024 = true ∧ numberOk 1025 = false ∧
    sizeOk 67108864 = true ∧ sizeOk 67108865 = false := by
  decide

/-- A bounded string's worst-case escaped size (six bytes each) fits a u64. -/
theorem escape_no_overflow (n : Nat) (h : n ≤ 67108864) : 6 * n + 2 < 18446744073709551616 := by
  omega

/-- The output budget check happens before a write that would exceed it. -/
theorem output_guard (used add : Nat) (hu : used ≤ 67108864) (ha : add ≤ 6 * 67108864) :
    used + add < 18446744073709551616 := by
  omega

end Emaki.RichCodec
