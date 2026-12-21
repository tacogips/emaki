/-
  odin/markup_cache proofs: admission, byte accounting and eviction bounds of the ready FIFO.

  Scope. Each definition mirrors one production decision of `budget.odin`:

  * `chargeOf`  - `charge_of`: the checked fold over the exact PNG lengths of one result
                  (`n <= limit - sum` before every addition);
  * `drops`/`plan` - `plan_admit`: the number of head entries to evict before a candidate fits, or
                  rejection with the queue unchanged. The loop runs while the remaining count would
                  reach the cap or the candidate does not fit in `total - bytes`.

  Proved (no `sorry`, no axiom, no admit):

  * `chargeOf_some`, `chargeOf_none`, `charge_admits_iff`: the fold admits exactly when the sum of
    the lengths is at most the limit, and then returns that sum (no wrap: every step is a
    subtraction guarded by a prior comparison);
  * `drops_spec`: for a queue whose recorded bytes equal the sum of its charges, `drops` succeeds
    with a count k <= length, the retained suffix leaves room (fewer than `count` entries and the
    candidate fits), and every shorter prefix would not (minimality);
  * `plan_admits_valid`: a valid queue and a candidate not larger than the entry limit are always
    admitted; the new queue (retained suffix then the candidate) is valid (count <= N, every
    charge <= E, sum <= T) and its byte count is exactly the old bytes minus the dropped sum plus
    the candidate;
  * `plan_rejects_oversize`, `plan_rejects_inconsistent`: a candidate over E, or a recorded byte
    count different from the sum, is rejected without eviction;
  * `no_wrap`: with a total below 2^63 every sum is representable as an Odin `int`;
  * `drops_le_length`, `zero_cost_full_queue_evicts_exactly_one`, `clear_is_empty`: bounds on
    the number of evictions, the zero-cost full queue and clearing.

  NOT proved here, covered by native tests, the Raven oracle comparison and the thread tests:
  Odin memory safety, scheduling, allocation, the concurrent protocol and the 64-bit machine
  behavior of intermediate values other than those named above. `lean --run Oracle.lean` prints
  vectors generated from exactly these definitions for the production planner and FIFO.
-/

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Emaki.MarkupCache

structure Limits where
  count : Nat
  entry : Nat
  total : Nat

def maxEntries : Nat := 32

def sumL : List Nat → Nat
  | [] => 0
  | c :: cs => c + sumL cs

theorem sumL_append (xs ys : List Nat) : sumL (xs ++ ys) = sumL xs + sumL ys := by
  induction xs with
  | nil => simp [sumL]
  | cons x xs ih => simp [sumL, ih, Nat.add_assoc]

theorem sumL_split (cs : List Nat) (k : Nat) : sumL cs = sumL (cs.take k) + sumL (cs.drop k) := by
  rw [← sumL_append, List.take_append_drop]

/-- `charge_of`: the checked fold, `n <= limit - acc` before each addition. -/
def chargeOf (limit : Nat) : List Nat → Nat → Option Nat
  | [], acc => some acc
  | n :: ns, acc => if n ≤ limit - acc then chargeOf limit ns (acc + n) else none

theorem chargeOf_some (limit : Nat) :
    ∀ (ns : List Nat) (acc : Nat), acc + sumL ns ≤ limit → chargeOf limit ns acc = some (acc + sumL ns) := by
  intro ns
  induction ns with
  | nil =>
    intro acc _
    simp [chargeOf, sumL]
  | cons n ns ih =>
    intro acc h
    have h1 : n ≤ limit - acc := by
      simp only [sumL] at h
      omega
    have h2 : acc + n + sumL ns ≤ limit := by
      simp only [sumL] at h
      omega
    have h3 := ih (acc + n) h2
    simp only [chargeOf, sumL]
    simp only [h1, ↓reduceIte, h3]
    have e : acc + n + sumL ns = acc + (n + sumL ns) := by omega
    rw [e]

theorem chargeOf_none (limit : Nat) :
    ∀ (ns : List Nat) (acc : Nat), acc ≤ limit → limit < acc + sumL ns → chargeOf limit ns acc = none := by
  intro ns
  induction ns with
  | nil =>
    intro acc h1 h2
    simp only [sumL] at h2
    omega
  | cons n ns ih =>
    intro acc h1 h2
    simp only [chargeOf]
    by_cases h : n ≤ limit - acc
    · simp only [h, ↓reduceIte]
      apply ih (acc + n)
      · omega
      · simp only [sumL] at h2
        omega
    · simp only [h, ↓reduceIte]

theorem charge_admits_iff (limit : Nat) (ns : List Nat) :
    (∃ s, chargeOf limit ns 0 = some s) ↔ sumL ns ≤ limit := by
  constructor
  · rintro ⟨s, hs⟩
    by_cases hlt : sumL ns ≤ limit
    · exact hlt
    · have h := chargeOf_none limit ns 0 (by omega) (by omega)
      rw [h] at hs
      simp at hs
  · intro h
    exact ⟨0 + sumL ns, chargeOf_some limit ns 0 (by omega)⟩

/-- The eviction count of `plan_admit`: while the remaining count would reach the cap or the
    candidate does not fit, drop the head and subtract its charge from the bytes. -/
def drops (l : Limits) : List Nat → Nat → Nat → Option Nat
  | [], bytes, charge =>
      if l.count ≤ 0 ∨ l.total - bytes < charge then none else some 0
  | c :: cs, bytes, charge =>
      if l.count ≤ cs.length + 1 ∨ l.total - bytes < charge then
        match drops l cs (bytes - c) charge with
        | none => none
        | some k => some (k + 1)
      else some 0

/-- `plan_admit`: all the preconditions, then the eviction count. -/
def plan (l : Limits) (cs : List Nat) (used charge : Nat) : Option Nat :=
  if 0 < l.count ∧ l.count ≤ maxEntries ∧ l.entry ≤ l.total ∧ charge ≤ l.entry ∧
      used ≤ l.total ∧ cs.length ≤ l.count ∧ sumL cs = used then
    drops l cs used charge
  else none

def Valid (l : Limits) (cs : List Nat) : Prop :=
  cs.length ≤ l.count ∧ sumL cs ≤ l.total ∧ ∀ c ∈ cs, c ≤ l.entry

theorem drops_spec (l : Limits) (charge : Nat) (hc : charge ≤ l.entry) (he : l.entry ≤ l.total)
    (hn : 0 < l.count) :
    ∀ cs : List Nat, ∃ k, drops l cs (sumL cs) charge = some k ∧ k ≤ cs.length ∧
      ¬ (l.count ≤ cs.length - k ∨ l.total - sumL (cs.drop k) < charge) ∧
      ∀ j, j < k → (l.count ≤ cs.length - j ∨ l.total - sumL (cs.drop j) < charge) := by
  intro cs
  induction cs with
  | nil =>
    refine ⟨0, ?_, ?_, ?_, ?_⟩
    · have h0 : ¬ (l.count ≤ 0 ∨ l.total - 0 < charge) := by omega
      show drops l [] 0 charge = some 0
      simp only [drops]
      simp only [h0, ↓reduceIte]
    · simp
    · simp only [sumL, List.length_nil, List.drop_nil]
      omega
    · intro j hj
      omega
  | cons c cs ih =>
    obtain ⟨k, hk, hle, hnot, hmin⟩ := ih
    by_cases hP : l.count ≤ cs.length + 1 ∨ l.total - (c + sumL cs) < charge
    · refine ⟨k + 1, ?_, ?_, ?_, ?_⟩
      · simp only [drops, sumL]
        simp only [hP, ↓reduceIte]
        have h2 : c + sumL cs - c = sumL cs := by omega
        rw [h2, hk]
        try rfl
      · simp only [List.length_cons]
        omega
      · simp only [List.length_cons, List.drop_succ_cons]
        have e : cs.length + 1 - (k + 1) = cs.length - k := by omega
        rw [e]
        exact hnot
      · intro j hj
        cases j with
        | zero =>
          simp only [List.length_cons, List.drop_zero, sumL]
          omega
        | succ j' =>
          have h5 := hmin j' (by omega)
          simp only [List.length_cons, List.drop_succ_cons]
          have e : cs.length + 1 - (j' + 1) = cs.length - j' := by omega
          rw [e]
          exact h5
    · refine ⟨0, ?_, ?_, ?_, ?_⟩
      · simp only [drops, sumL]
        simp only [hP, ↓reduceIte]
      · simp
      · simp only [List.length_cons, List.drop_zero, sumL, Nat.sub_zero]
        exact hP
      · intro j hj
        omega

theorem drops_le_length (l : Limits) (charge : Nat) (hc : charge ≤ l.entry) (he : l.entry ≤ l.total)
    (hn : 0 < l.count) (cs : List Nat) :
    ∃ k, drops l cs (sumL cs) charge = some k ∧ k ≤ cs.length := by
  obtain ⟨k, hk, hle, _, _⟩ := drops_spec l charge hc he hn cs
  exact ⟨k, hk, hle⟩

theorem plan_admits_valid (l : Limits) (cs : List Nat) (charge : Nat)
    (hv : Valid l cs) (h0 : 0 < l.count) (h32 : l.count ≤ maxEntries) (he : l.entry ≤ l.total)
    (hc : charge ≤ l.entry) :
    ∃ k, plan l cs (sumL cs) charge = some k ∧ k ≤ cs.length ∧
      Valid l (cs.drop k ++ [charge]) ∧
      sumL (cs.drop k ++ [charge]) = sumL cs - sumL (cs.take k) + charge ∧
      (∀ j, j < k → (l.count ≤ cs.length - j ∨ l.total - sumL (cs.drop j) < charge)) := by
  unfold Valid at hv
  obtain ⟨hlen, hsum, hall⟩ := hv
  obtain ⟨k, hk, hle, hnot, hmin⟩ := drops_spec l charge hc he h0 cs
  refine ⟨k, ?_, hle, ?_, ?_, hmin⟩
  · have hcond : 0 < l.count ∧ l.count ≤ maxEntries ∧ l.entry ≤ l.total ∧ charge ≤ l.entry ∧
        sumL cs ≤ l.total ∧ cs.length ≤ l.count ∧ sumL cs = sumL cs := by
      exact ⟨h0, h32, he, hc, hsum, hlen, rfl⟩
    simp only [plan]
    simp only [hcond, ↓reduceIte]
    exact hk
  · unfold Valid
    refine ⟨?_, ?_, ?_⟩
    · simp only [List.length_append, List.length_drop, List.length_cons, List.length_nil]
      omega
    · have hs := sumL_split cs k
      rw [sumL_append]
      simp only [sumL]
      omega
    · intro c hc'
      rw [List.mem_append] at hc'
      cases hc' with
      | inl h => exact hall c (List.mem_of_mem_drop h)
      | inr h =>
        simp at h
        omega
  · have hs := sumL_split cs k
    rw [sumL_append]
    simp only [sumL]
    omega

theorem plan_rejects_oversize (l : Limits) (cs : List Nat) (used charge : Nat) (h : l.entry < charge) :
    plan l cs used charge = none := by
  simp only [plan]
  have hn : ¬ (0 < l.count ∧ l.count ≤ maxEntries ∧ l.entry ≤ l.total ∧ charge ≤ l.entry ∧
      used ≤ l.total ∧ cs.length ≤ l.count ∧ sumL cs = used) := by omega
  simp [hn]

theorem plan_rejects_inconsistent (l : Limits) (cs : List Nat) (used charge : Nat)
    (h : sumL cs ≠ used) : plan l cs used charge = none := by
  simp only [plan]
  have hn : ¬ (0 < l.count ∧ l.count ≤ maxEntries ∧ l.entry ≤ l.total ∧ charge ≤ l.entry ∧
      used ≤ l.total ∧ cs.length ≤ l.count ∧ sumL cs = used) := by omega
  simp [hn]

theorem no_wrap (l : Limits) (cs : List Nat) (hv : Valid l cs) (hb : l.total ≤ 9223372036854775807) :
    sumL cs ≤ 9223372036854775807 := by
  unfold Valid at hv
  obtain ⟨_, hsum, _⟩ := hv
  omega

/-- A full queue of zero-cost entries evicts exactly its head for a zero-cost candidate. -/
theorem zero_cost_full_queue_evicts_exactly_one (l : Limits) (he : l.entry ≤ l.total)
    (hn : 0 < l.count) (cs : List Nat) (hlen : cs.length = l.count) :
    drops l cs (sumL cs) 0 = some 1 := by
  obtain ⟨k, hk, hle, hnot, hmin⟩ := drops_spec l 0 (by omega) he hn cs
  have h1 : 1 ≤ k := by
    by_cases h : 1 ≤ k
    · exact h
    · have hk0 : k = 0 := by omega
      subst hk0
      exfalso
      apply hnot
      left
      omega
  have h2 : k ≤ 1 := by
    by_cases h : k ≤ 1
    · exact h
    · have h3 := hmin 1 (by omega)
      omega
  have h4 : k = 1 := by omega
  subst h4
  exact hk

/-- Clearing leaves no entry and no bytes. -/
theorem clear_is_empty : ([] : List Nat).length = 0 ∧ sumL ([] : List Nat) = 0 := by
  simp [sumL]

end Emaki.MarkupCache
