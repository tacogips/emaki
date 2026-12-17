/-
  odin/document_host proofs: the integer decisions behind UTF-16 range checks, slot fitting,
  stack accumulation, the Vim count cap and prefix flooring.

  Each definition mirrors one production helper:

  * `checkedOk`, `checkedEnd` - `checked_end` in ranges.odin;
  * `fitW`, `fitH`            - `fit_slot` in geometry.odin (natural sizes are positive integers);
  * `stackOk`                 - `stack_step` in geometry.odin;
  * `capCount`                - the `COUNT_MAX` clamp in `vim_step` (vim.odin);
  * `floorPos`                - `floor_prefix` in ranges.odin over a strictly increasing unit list.

  NOT proved here: Unicode segmentation, native text metrics, float to lattice conversion, memory
  safety and pixels. The Oracle vectors compare the Odin helpers on those inputs.
-/

namespace Emaki.DocumentHost

def checkedOk (start len limit : Nat) : Bool := decide (start ≤ limit ∧ len ≤ limit - start)
def checkedEnd (start len : Nat) : Nat := start + len

theorem checkedOk_iff (start len limit : Nat) :
    checkedOk start len limit = true ↔ start + len ≤ limit := by
  unfold checkedOk
  rw [decide_eq_true_iff]
  constructor
  · intro h
    omega
  · intro h
    omega

theorem checkedEnd_contained (start len limit : Nat) (h : checkedOk start len limit = true) :
    start ≤ checkedEnd start len ∧ checkedEnd start len ≤ limit := by
  have := (checkedOk_iff start len limit).mp h
  unfold checkedEnd
  omega

def fitW (w avail : Nat) (fit : Bool) : Nat := if fit then min w avail else w

def fitH (h w w' : Nat) : Nat := if w' = w then h else max 1 (h * w' / w)

theorem fitW_le (w avail : Nat) (fit : Bool) : fitW w avail fit ≤ w := by
  unfold fitW
  split
  · exact Nat.min_le_left _ _
  · exact Nat.le_refl _

theorem fitW_pos (w avail : Nat) (fit : Bool) (hw : 1 ≤ w) (ha : 1 ≤ avail) :
    1 ≤ fitW w avail fit := by
  unfold fitW
  split
  · exact Nat.le_min.mpr ⟨hw, ha⟩
  · exact hw

theorem fitH_pos (h w w' : Nat) (hh : 1 ≤ h) : 1 ≤ fitH h w w' := by
  unfold fitH
  split
  · exact hh
  · omega

theorem fitH_le (h w w' : Nat) (hh : 1 ≤ h) (hw : w' ≤ w) : fitH h w w' ≤ h := by
  unfold fitH
  split
  · exact Nat.le_refl _
  · have hq : h * w' / w ≤ h := by
      apply Nat.div_le_of_le_mul
      rw [Nat.mul_comm w h]
      exact Nat.mul_le_mul_left h hw
    omega

def stackOk (total h limit : Nat) : Bool := decide (1 ≤ h ∧ total + h ≤ limit)

theorem stackOk_iff (total h limit : Nat) :
    stackOk total h limit = true ↔ (1 ≤ h ∧ total + h ≤ limit) := by
  unfold stackOk
  rw [decide_eq_true_iff]

theorem stackOk_grows (total h limit : Nat) (ok : stackOk total h limit = true) :
    total < total + h ∧ total + h ≤ limit := by
  have := (stackOk_iff total h limit).mp ok
  omega

def capCount (c d : Nat) : Nat := min (c * 10 + d) 10000

theorem capCount_le (c d : Nat) : capCount c d ≤ 10000 := by
  unfold capCount
  exact Nat.min_le_right _ _

/-- Each axis of `visible_intersection` is contained in both input intervals.
    This is a containment property even when the intersection has no area; the
    caller must separately require the lower endpoint to be strictly smaller. -/
theorem intersection_axis_contained (a0 a1 b0 b1 : Int) :
    a0 ≤ max a0 b0 ∧ b0 ≤ max a0 b0 ∧
    min a1 b1 ≤ a1 ∧ min a1 b1 ≤ b1 := by
  omega

/-- The identity fields used by the publication admission helper. -/
structure PublicationIdentity where
  lifetime : Nat
  sourceEpoch : Nat
  generation : Nat
  geometry : Nat
  textRevision : Nat
  serial : Nat
  deriving DecidableEq

def admission (current candidate : PublicationIdentity) (latest : Nat) (used : Bool) : Bool :=
  decide (used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0)

/-- Admission cannot accept a used, stale, or zero-serial ticket. -/
theorem admission_sound (current candidate : PublicationIdentity) (latest : Nat) (used : Bool)
    (h : admission current candidate latest used = true) :
    used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0 := by
  unfold admission at h
  rw [decide_eq_true_iff] at h
  exact h

/-- A current, unused, newest nonzero ticket is admitted. -/
theorem admission_complete (current candidate : PublicationIdentity) (latest : Nat) (used : Bool)
    (h : used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0) :
    admission current candidate latest used = true := by
  unfold admission
  rw [decide_eq_true_iff]
  exact h

/-- Number of prefix positions whose unit count is at most the request, minus one. For a list
    that starts with 0 and is strictly increasing this is the greatest such position. -/
def floorPos (us : List Nat) (want : Nat) : Nat := (us.filter (fun u => decide (u ≤ want))).length - 1

theorem floorPos_zero (us : List Nat) : floorPos us 0 ≤ us.length := by
  unfold floorPos
  have := List.length_filter_le (fun u => decide (u ≤ 0)) us
  omega

/-- The returned index is bounded for every request, not just zero. This does
    not establish greatest-prefix correctness, which also needs ordering and a
    zero sentinel. -/
theorem floorPos_bounded (us : List Nat) (want : Nat) : floorPos us want ≤ us.length := by
  unfold floorPos
  have := List.length_filter_le (fun u => decide (u ≤ want)) us
  omega

end Emaki.DocumentHost
