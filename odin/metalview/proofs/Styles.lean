/-
  Styles.lean: arithmetic and scheduling certificates for the engine-backed Metal styles
  migration (odin/metalview/syntax.odin, frame.odin, input.odin).

  Proved (core Lean only; no Mathlib, no sorry, no admit, no new axiom):
    * Revision headroom. With M = max(u64) and engine revision r:
        `bind_ok_iff`        a direct bind (one increment) fits iff r + 1 ≤ M
        `load_ok_iff`        a path load (document then language) fits iff r + 2 ≤ M
        `load_preflight_sufficient` the preflight r + 2 ≤ M leaves one increment for the
                             language after the document increment (so no install can fail)
        `load_implies_bind`  a load headroom implies a bind headroom
    * One engine advance per scheduled pass. `step` is the pass table of
      `syntax_begin` (hold, committed phase, engine `done`, requery `approx`):
        `step_adv_le_one`    every pass spends at most one advance
        `step_hold`          hold keeps phase and spends zero
        `step_exact_idle`    an exact phase spends zero
        `catching_done_requery` / `requery_exact` the convergence edges
        `catchup_decreases`  a positive remaining distance strictly decreases per
                             uninterrupted catch-up (budget > 0)
    * Boundary projection. For a monotone display map `f`:
        `project_sorted`     projected boundaries stay sorted
        `kept_nonempty`      an interval kept after dropping collapsed spans is nonempty
        `adjacent_disjoint`  neighbouring projected intervals never overlap
    * Equal-run merging. `merge_cover` two touching runs cover exactly the merged interval
      (pointwise ink is preserved because both carry one color); `merge_disjoint_left`.

  Not proved (native tests in styles_test.odin and the replay): UTF-8 decoding, f32 alpha
  arithmetic, allocation, Core Text shaping, Metal output, the engine progress contract
  (assumed: a successful catch-up with positive remaining distance decreases it by
  min(distance, budget)).
-/

namespace Emaki.MetalStyles

/-! ## Revision headroom -/

/-- A direct bind needs one revision increment. -/
theorem bind_ok_iff (r M : Nat) : r + 1 ≤ M ↔ r ≤ M - 1 ∧ 1 ≤ M := by
  omega

/-- A path load needs two increments (document, then language). -/
theorem load_ok_iff (r M : Nat) : r + 2 ≤ M ↔ r ≤ M - 2 ∧ 2 ≤ M := by
  omega

/-- After the document increment, one increment remains for the language. -/
theorem load_preflight_sufficient (r M : Nat) (h : r + 2 ≤ M) :
    r + 1 ≤ M ∧ (r + 1) + 1 ≤ M := by
  omega

theorem load_implies_bind (r M : Nat) (h : r + 2 ≤ M) : r + 1 ≤ M := by
  omega

/-- At M - 1 a load is refused but a bind is accepted; at M both are refused. -/
theorem boundary_cases (M : Nat) (h : 2 ≤ M) :
    ¬ ((M - 1) + 2 ≤ M) ∧ (M - 1) + 1 ≤ M ∧ ¬ (M + 1 ≤ M) := by
  omega

/-! ## One advance per pass -/

inductive Phase where
  | exact
  | catching
  | requery
  deriving DecidableEq, Repr

/-- The pass table: result phase and engine advances spent. `hold` is a focus-only retry,
    `done` the engine's catch-up result, `approx` the approximation flag of a fetch. -/
def step (p : Phase) (hold done approx : Bool) : Phase × Nat :=
  if hold then (p, 0)
  else
    match p with
    | Phase.exact => (Phase.exact, 0)
    | Phase.catching => if done then (Phase.requery, 1) else (Phase.catching, 1)
    | Phase.requery => if approx then (Phase.catching, 1) else (Phase.exact, 1)

theorem step_adv_le_one (p : Phase) (hold done approx : Bool) :
    (step p hold done approx).2 ≤ 1 := by
  cases hold <;> cases p <;> cases done <;> cases approx <;> simp [step]

theorem step_hold (p : Phase) (done approx : Bool) :
    step p true done approx = (p, 0) := by
  simp [step]

theorem step_exact_idle (done approx : Bool) :
    step Phase.exact false done approx = (Phase.exact, 0) := by
  simp [step]

theorem catching_done_requery (approx : Bool) :
    step Phase.catching false true approx = (Phase.requery, 1) := by
  simp [step]

theorem catching_pending (approx : Bool) :
    step Phase.catching false false approx = (Phase.catching, 1) := by
  simp [step]

theorem requery_exact (done : Bool) :
    step Phase.requery false done false = (Phase.exact, 1) := by
  simp [step]

/-- With a positive budget a positive remaining distance strictly decreases. -/
theorem catchup_decreases (d b : Nat) (hd : 0 < d) (hb : 0 < b) :
    d - min d b < d := by
  omega

/-- The remaining distance never grows. -/
theorem catchup_monotone (d b : Nat) : d - min d b ≤ d := by
  omega

/-! ## Boundary projection and collapsed spans -/

theorem project_sorted (f : Nat → Nat) (hf : ∀ {a b : Nat}, a ≤ b → f a ≤ f b) (bs : List Nat)
    (h : List.Pairwise (· ≤ ·) bs) : List.Pairwise (· ≤ ·) (bs.map f) := by
  rw [List.pairwise_map]
  exact h.imp (fun hab => hf hab)

/-- An interval whose projection is nonempty was nonempty. -/
theorem kept_nonempty (f : Nat → Nat) (hf : ∀ {a b : Nat}, a ≤ b → f a ≤ f b) (a b : Nat)
    (h : f a < f b) : a < b := by
  exact Nat.lt_of_not_ge (fun hba => Nat.not_le_of_lt h (hf hba))

/-- Neighbouring boundaries a ≤ b ≤ c project to [f a, f b) and [f b, f c): the second
    never starts before the first ends. -/
theorem adjacent_disjoint (f : Nat → Nat) (hf : ∀ {a b : Nat}, a ≤ b → f a ≤ f b) (a b c : Nat)
    (hab : a ≤ b) (hbc : b ≤ c) : f a ≤ f b ∧ f b ≤ f c := by
  exact ⟨hf hab, hf hbc⟩

/-! ## Equal-run merging -/

/-- Two touching runs of one color cover exactly the merged interval. -/
theorem merge_cover (lo mid hi x : Nat) (h1 : lo ≤ mid) (h2 : mid ≤ hi) :
    ((lo ≤ x ∧ x < mid) ∨ (mid ≤ x ∧ x < hi)) ↔ (lo ≤ x ∧ x < hi) := by
  omega

/-- The merged run does not cover bytes outside either source run. -/
theorem merge_disjoint_left (lo hi x : Nat) (h : x < lo) :
    ¬ (lo ≤ x ∧ x < hi) := by
  omega

end Emaki.MetalStyles
