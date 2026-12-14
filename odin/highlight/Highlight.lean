/-
  Highlight.lean: formal model of the incremental line-based highlighter
  implemented by `odin/highlight` (package `emaki_highlight`).

  Part 1 keeps the `Emaki.Highlight` baseline of
  `.raven/emaki-baseline/proofs/Emaki/Highlight.lean` (commit 6937479) verbatim:
  runLines_append, take_eq_of_prefix_eq, invalidateFrom_valid, take_split,
  advanceFrom_eq_full, incremental_tokens_eq_full and converge_checkpoint.

  Part 2 extends it with the properties the Odin implementation relies on:
    * restart safety after invalidation (retained slot selection, zero fallback),
    * exact-cursor preservation (sequential step, forward jump, restart,
      speculative batch),
    * convergence: equal full states at a common suffix start imply equal states
      and token rows for every later row, and the shifted old checkpoints are
      valid for the new document (paired natural indices cover deletions),
    * the shared-tail premise for a replaced row range,
    * the positive-budget distance bound for catch_up (exactly the budgeted
      advance toward the historical furthest row, no early stop) and eventual
      exact re-request,
    * the requested-row bookmark that keeps drain-then-rerequest from
      restarting at the checkpoint behind the viewport when `B < K`
      (MarkMove, MarkInv, drain_then_rerequest).

  Assumptions (separate from the proofs): the line lexer is a deterministic
  function (`LineLang.tokenizeLine`) and `sameState` is a sound equality test.
  Native UTF-8 scans, edit metadata, allocation, arithmetic and the real table
  operations are covered by the Odin tests and the Quint replay, not here.
  No `sorry`, no admits and no axioms are declared.
-/

namespace Emaki.Highlight

structure LineToken where
  fromCol : Nat
  toCol   : Nat
  tag     : String
  deriving Repr, DecidableEq

/-- A line-oriented language tokenizer with an equality predicate `sameState`. -/
structure LineLang (S : Type) where
  startState   : S
  tokenizeLine : String → S → List LineToken × S
  sameState    : S → S → Bool
  sameState_eq : ∀ a b, sameState a b = true → a = b

/-- Advance tokenizer state across a list of lines. -/
def runLines {S : Type} (lang : LineLang S) (state : S) : List String → S
  | []      => state
  | l :: ls => runLines lang (lang.tokenizeLine l state).2 ls

theorem runLines_append {S : Type} (lang : LineLang S) (state : S) (xs ys : List String) :
    runLines lang state (xs ++ ys) = runLines lang (runLines lang state xs) ys := by
  induction xs generalizing state with
  | nil => rfl
  | cons x xs ih =>
    simp [runLines, ih]

/-- Reference from-scratch state at line `n` (after tokenizing the first `n` lines). -/
def fullStateAt {S : Type} (lang : LineLang S) (lines : List String) (n : Nat) : S :=
  runLines lang lang.startState (lines.take n)

/-- Collect tokens across a slice of lines starting from a given state. -/
def tokenizeSlice {S : Type} (lang : LineLang S) (state : S) :
    List String → List (List LineToken)
  | []      => []
  | l :: ls =>
    let res := lang.tokenizeLine l state
    res.1 :: tokenizeSlice lang res.2 ls

/-- Reference from-scratch tokens for lines `[fromLine, toLine)`. -/
def fullTokensRange {S : Type} (lang : LineLang S) (lines : List String)
    (fromLine toLine : Nat) : List (List LineToken) :=
  let s := fullStateAt lang lines fromLine
  tokenizeSlice lang s ((lines.drop fromLine).take (toLine - fromLine))

/-- A checkpoint table mapping line numbers to tokenizer states. -/
abbrev Checkpoints (S : Type) := List (Nat × S)

/-- Every checkpoint in `cps` matches the reference from-scratch state at that line. -/
def CheckpointsValid {S : Type} (lang : LineLang S) (lines : List String)
    (cps : Checkpoints S) : Prop :=
  ∀ p ∈ cps, p.2 = fullStateAt lang lines p.1

/-- Invalidate checkpoints strictly after `firstChanged` when lines `< firstChanged` are unchanged. -/
def invalidateFrom {S : Type} (firstChanged : Nat) (cps : Checkpoints S) : Checkpoints S :=
  cps.filter (fun p => p.1 ≤ firstChanged)

theorem take_eq_of_prefix_eq {α : Type} {xs ys : List α} {k n : Nat}
    (hpre : xs.take k = ys.take k) (hn : n ≤ k) :
    xs.take n = ys.take n := by
  have h1 : xs.take n = (xs.take k).take n := by
    rw [List.take_take, Nat.min_eq_left hn]
  have h2 : ys.take n = (ys.take k).take n := by
    rw [List.take_take, Nat.min_eq_left hn]
  rw [h1, h2, hpre]

/-- Preserved checkpoints `≤ firstChanged` remain valid for the edited document. -/
theorem invalidateFrom_valid {S : Type} (lang : LineLang S)
    (oldLines newLines : List String) (firstChanged : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hpre : oldLines.take firstChanged = newLines.take firstChanged) :
    CheckpointsValid lang newLines (invalidateFrom firstChanged cps) := by
  intro p hp
  have hmem := List.mem_filter.mp hp
  have hle : p.1 ≤ firstChanged := by simpa using hmem.2
  have hold := hvalid p hmem.1
  rw [hold]
  unfold fullStateAt
  rw [take_eq_of_prefix_eq hpre hle]

/-- Advance from a known checkpoint `(c, s)` to line `target` (`c ≤ target`). -/
def advanceFrom {S : Type} (lang : LineLang S) (lines : List String)
    (c : Nat) (s : S) (target : Nat) : S :=
  runLines lang s ((lines.drop c).take (target - c))

theorem take_split {α : Type} (xs : List α) {c t : Nat} (h : c ≤ t) :
    xs.take t = xs.take c ++ (xs.drop c).take (t - c) := by
  induction xs generalizing c t with
  | nil => simp
  | cons x xs ih =>
    cases c with
    | zero => simp
    | succ c' =>
      cases t with
      | zero => omega
      | succ t' =>
        simp only [List.take_succ_cons, List.drop_succ_cons, List.cons_append]
        have hsub : (t' + 1) - (c' + 1) = t' - c' := by omega
        rw [hsub]
        exact congrArg (List.cons x) (ih (by omega))

/-- Advancing from any valid checkpoint `(c, s)` with `c ≤ target` produces the exact
    same state as full from-scratch tokenization to `target`. -/
theorem advanceFrom_eq_full {S : Type} (lang : LineLang S) (lines : List String)
    (c target : Nat) (s : S) (hc : c ≤ target) (hs : s = fullStateAt lang lines c) :
    advanceFrom lang lines c s target = fullStateAt lang lines target := by
  unfold advanceFrom fullStateAt at *
  rw [hs, take_split lines hc, runLines_append]

/-- Tokenizing `[fromLine, toLine)` starting from a valid checkpoint `c ≤ fromLine`
    yields the exact same token stream as from-scratch highlighting. -/
theorem incremental_tokens_eq_full {S : Type} (lang : LineLang S) (lines : List String)
    (c fromLine toLine : Nat) (s : S)
    (hc : c ≤ fromLine) (hs : s = fullStateAt lang lines c) :
    let startState := advanceFrom lang lines c s fromLine
    tokenizeSlice lang startState ((lines.drop fromLine).take (toLine - fromLine)) =
      fullTokensRange lang lines fromLine toLine := by
  dsimp only [fullTokensRange]
  rw [advanceFrom_eq_full lang lines c fromLine s hc hs]

/-- Re-validating a stale checkpoint whose state matches the newly computed state. -/
theorem converge_checkpoint {S : Type} (lang : LineLang S) (lines : List String)
    (line : Nat) (staleState computedState : S)
    (hcomp : computedState = fullStateAt lang lines line)
    (hsame : lang.sameState staleState computedState = true) :
    staleState = fullStateAt lang lines line := by
  have heq := lang.sameState_eq staleState computedState hsame
  rw [heq, hcomp]

/- ========================================================================
   Part 2: restart safety
   ======================================================================== -/

/-- The start state is the reference state at line zero (the reserved zero slot). -/
theorem start_eq_full_zero {S : Type} (lang : LineLang S) (lines : List String) :
    lang.startState = fullStateAt lang lines 0 := by
  simp [fullStateAt, runLines]

/-- The zero slot alone is a valid table for every document. -/
theorem zero_slot_valid {S : Type} (lang : LineLang S) (lines : List String) :
    CheckpointsValid lang lines [(0, lang.startState)] := by
  intro p hp
  have hp' : p = (0, lang.startState) := by simpa using hp
  subst hp'
  exact start_eq_full_zero lang lines

/-- Zero fallback: advancing from the start state is the full fold. -/
theorem zero_fallback {S : Type} (lang : LineLang S) (lines : List String) (target : Nat) :
    advanceFrom lang lines 0 lang.startState target = fullStateAt lang lines target :=
  advanceFrom_eq_full lang lines 0 target lang.startState (Nat.zero_le target)
    (start_eq_full_zero lang lines)

/-- Entries at or before the first changed line survive invalidation. -/
theorem mem_invalidateFrom {S : Type} (f : Nat) (cps : Checkpoints S) (p : Nat × S)
    (hp : p ∈ cps) (hle : p.1 ≤ f) : p ∈ invalidateFrom f cps := by
  unfold invalidateFrom
  exact List.mem_filter.mpr ⟨hp, by simpa using hle⟩

/-- The restart slot `⌊f/K⌋·K` is never past `f`, so a live slot is retained. -/
theorem restart_slot_retained {S : Type} (f K : Nat) (cps : Checkpoints S) (s : S)
    (hmem : (f / K * K, s) ∈ cps) : (f / K * K, s) ∈ invalidateFrom f cps :=
  mem_invalidateFrom f cps (f / K * K, s) hmem (Nat.div_mul_le_self f K)

/-- Restart safety: after invalidation (rows before `f` unchanged, live table valid for the
    old document) *any* retained checkpoint `c ≤ target` is a valid restart point. -/
theorem restart_safe {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (f : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hpre : oldLines.take f = newLines.take f)
    (target : Nat) (p : Nat × S) (hp : p ∈ invalidateFrom f cps) (hle : p.1 ≤ target) :
    advanceFrom lang newLines p.1 p.2 target = fullStateAt lang newLines target :=
  advanceFrom_eq_full lang newLines p.1 target p.2 hle
    (invalidateFrom_valid lang oldLines newLines f cps hvalid hpre p hp)

/-- A checkpoint `c ≤ from` followed by `[from, to)` is the full token range
    (the nearest-checkpoint selection for a request). -/
theorem restart_tokens_eq_full {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (f : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hpre : oldLines.take f = newLines.take f)
    (src toLine : Nat) (p : Nat × S) (hp : p ∈ invalidateFrom f cps) (hle : p.1 ≤ src) :
    tokenizeSlice lang (advanceFrom lang newLines p.1 p.2 src)
        ((newLines.drop src).take (toLine - src)) =
      fullTokensRange lang newLines src toLine :=
  incremental_tokens_eq_full lang newLines p.1 src toLine p.2 hle
    (invalidateFrom_valid lang oldLines newLines f cps hvalid hpre p hp)

/- ========================================================================
   Part 2: the exact cursor
   ======================================================================== -/

structure Cursor (S : Type) where
  line  : Nat
  state : S

/-- The cursor state is the reference state at its line. -/
def CursorExact {S : Type} (lang : LineLang S) (lines : List String) (c : Cursor S) : Prop :=
  c.state = fullStateAt lang lines c.line

/-- One row transition preserves exactness. `hdrop` says row `c` exists. -/
theorem step_exact {S : Type} (lang : LineLang S) (lines : List String) (c : Nat) (s : S)
    (l : String) (rest : List String)
    (hdrop : lines.drop c = l :: rest)
    (hs : s = fullStateAt lang lines c) :
    (lang.tokenizeLine l s).2 = fullStateAt lang lines (c + 1) := by
  have h := advanceFrom_eq_full lang lines c (c + 1) s (by omega) hs
  rw [← h]
  unfold advanceFrom
  have h1 : c + 1 - c = 1 := by omega
  rw [h1, hdrop]
  simp [runLines]

/-- Cursor transitions of `advance` and `tokens_for_lines`:
    a sequential row, a forward jump to a live checkpoint, a restart to a live
    checkpoint, and a speculative request that leaves the cursor alone. -/
inductive CursorStep {S : Type} (lang : LineLang S) (lines : List String) (c : Cursor S) :
    Cursor S → Prop
  | row (l : String) (rest : List String)
      (h : lines.drop c.line = l :: rest) :
      CursorStep lang lines c ⟨c.line + 1, (lang.tokenizeLine l c.state).2⟩
  | jump (j : Nat) (s : S) (hj : c.line ≤ j)
      (hs : s = fullStateAt lang lines j) :
      CursorStep lang lines c ⟨j, s⟩
  | restart (j : Nat) (s : S)
      (hs : s = fullStateAt lang lines j) :
      CursorStep lang lines c ⟨j, s⟩
  | speculative :
      CursorStep lang lines c c

theorem cursorStep_exact {S : Type} (lang : LineLang S) (lines : List String)
    (c c' : Cursor S) (hc : CursorExact lang lines c)
    (hstep : CursorStep lang lines c c') : CursorExact lang lines c' := by
  cases hstep with
  | row l rest h => exact step_exact lang lines c.line c.state l rest h hc
  | jump j s _ hs => exact hs
  | restart j s hs => exact hs
  | speculative => exact hc

/-- Any sequence of cursor transitions. -/
inductive CursorSteps {S : Type} (lang : LineLang S) (lines : List String) (c : Cursor S) :
    Cursor S → Prop
  | refl : CursorSteps lang lines c c
  | tail (mid next : Cursor S) :
      CursorSteps lang lines c mid → CursorStep lang lines mid next →
        CursorSteps lang lines c next

theorem cursorSteps_exact {S : Type} (lang : LineLang S) (lines : List String)
    (c c' : Cursor S) (hc : CursorExact lang lines c)
    (hsteps : CursorSteps lang lines c c') : CursorExact lang lines c' := by
  induction hsteps with
  | refl => exact hc
  | tail mid _ _ hstep ih => exact cursorStep_exact lang lines mid _ ih hstep

/-- The restart cursor after invalidation is exact for the new document. -/
theorem restart_cursor_exact {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (f : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hpre : oldLines.take f = newLines.take f)
    (p : Nat × S) (hp : p ∈ invalidateFrom f cps) :
    CursorExact lang newLines ⟨p.1, p.2⟩ :=
  invalidateFrom_valid lang oldLines newLines f cps hvalid hpre p hp

/-- The zero-fallback cursor is exact for every document. -/
theorem zero_cursor_exact {S : Type} (lang : LineLang S) (lines : List String) :
    CursorExact lang lines ⟨0, lang.startState⟩ :=
  start_eq_full_zero lang lines

theorem advanceFrom_self {S : Type} (lang : LineLang S) (lines : List String) (c : Nat) (s : S) :
    advanceFrom lang lines c s c = s := by
  simp [advanceFrom, runLines]

/-- A speculative batch (cursor short of the first row) is exact whenever the cursor
    happens to sit on the first row; otherwise it only ever reads a copy of the state. -/
theorem speculative_exact_at_cursor {S : Type} (lang : LineLang S) (lines : List String)
    (c : Cursor S) (toLine : Nat) (hc : CursorExact lang lines c) :
    tokenizeSlice lang c.state ((lines.drop c.line).take (toLine - c.line)) =
      fullTokensRange lang lines c.line toLine := by
  have h := incremental_tokens_eq_full lang lines c.line c.line toLine c.state (Nat.le_refl _) hc
  simpa [advanceFrom_self] using h

/-- Committing an exact batch: the local state after folding `[from, to)` from the exact
    state at `from` is the exact state at `to`, so the cursor may move to `to`. -/
theorem exact_batch_commit {S : Type} (lang : LineLang S) (lines : List String)
    (src toLine : Nat) (hle : src ≤ toLine) :
    runLines lang (fullStateAt lang lines src) ((lines.drop src).take (toLine - src)) =
      fullStateAt lang lines toLine :=
  advanceFrom_eq_full lang lines src toLine (fullStateAt lang lines src) hle rfl

/- ========================================================================
   Part 2: convergence across an edit
   ======================================================================== -/

/-- Equal full states at the start of identical suffixes (`j` in the old document, `i` in the
    new one) give equal full states `k` rows later, for every `k`. `j` and `i` are independent
    naturals, so a deletion (`i < j`) and an insertion (`j < i`) are the same statement. -/
theorem converge_shift {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (j i : Nat) (hdrop : oldLines.drop j = newLines.drop i)
    (hstate : fullStateAt lang oldLines j = fullStateAt lang newLines i) (k : Nat) :
    fullStateAt lang oldLines (j + k) = fullStateAt lang newLines (i + k) := by
  have h1 := advanceFrom_eq_full lang oldLines j (j + k) (fullStateAt lang oldLines j)
    (by omega) rfl
  have h2 := advanceFrom_eq_full lang newLines i (i + k) (fullStateAt lang newLines i)
    (by omega) rfl
  rw [← h1, ← h2]
  unfold advanceFrom
  have e1 : j + k - j = k := by omega
  have e2 : i + k - i = k := by omega
  rw [e1, e2, hdrop, hstate]

/-- The next `k` token rows also agree. -/
theorem converge_tokens {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (j i : Nat) (hdrop : oldLines.drop j = newLines.drop i)
    (hstate : fullStateAt lang oldLines j = fullStateAt lang newLines i) (k : Nat) :
    tokenizeSlice lang (fullStateAt lang oldLines j) ((oldLines.drop j).take k) =
      tokenizeSlice lang (fullStateAt lang newLines i) ((newLines.drop i).take k) := by
  rw [hdrop, hstate]

/-- A later valid old checkpoint `(m, s)` with `j ≤ m` is valid at `m - j + i` for the new
    document (the same shift). -/
theorem shifted_checkpoint_valid {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (j i : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hdrop : oldLines.drop j = newLines.drop i)
    (hstate : fullStateAt lang oldLines j = fullStateAt lang newLines i)
    (m : Nat) (s : S) (hmem : (m, s) ∈ cps) (hm : j ≤ m) :
    s = fullStateAt lang newLines (m - j + i) := by
  have hold : s = fullStateAt lang oldLines m := hvalid (m, s) hmem
  have hk := converge_shift lang oldLines newLines j i hdrop hstate (m - j)
  have e : j + (m - j) = m := by omega
  rw [e] at hk
  have e' : m - j + i = i + (m - j) := Nat.add_comm _ _
  rw [e', ← hk]
  exact hold

/-- Shift every old entry at or after `j` to its new line `m - j + i`. -/
def shiftCps {S : Type} (j i : Nat) (cps : Checkpoints S) : Checkpoints S :=
  (cps.filter (fun p => j ≤ p.1)).map (fun p => (p.1 - j + i, p.2))

theorem shiftCps_valid {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (j i : Nat) (cps : Checkpoints S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hdrop : oldLines.drop j = newLines.drop i)
    (hstate : fullStateAt lang oldLines j = fullStateAt lang newLines i) :
    CheckpointsValid lang newLines (shiftCps j i cps) := by
  intro p hp
  unfold shiftCps at hp
  obtain ⟨q, hq, hqp⟩ := List.mem_map.mp hp
  have hq' := List.mem_filter.mp hq
  have hjq : j ≤ q.1 := by simpa using hq'.2
  subst hqp
  exact shifted_checkpoint_valid lang oldLines newLines j i cps hvalid hdrop hstate
    q.1 q.2 hq'.1 hjq

/-- Promotion soundness: if a stale candidate `(j, s)` at the common suffix start agrees with
    the freshly computed exact state at `i`, then *all* later shifted candidates are valid. -/
theorem promote_sound {S : Type} (lang : LineLang S) (oldLines newLines : List String)
    (j i : Nat) (cps : Checkpoints S) (s computed : S)
    (hvalid : CheckpointsValid lang oldLines cps)
    (hmem : (j, s) ∈ cps)
    (hdrop : oldLines.drop j = newLines.drop i)
    (hcomp : computed = fullStateAt lang newLines i)
    (hsame : lang.sameState s computed = true) :
    CheckpointsValid lang newLines (shiftCps j i cps) := by
  have hsj : s = fullStateAt lang oldLines j := hvalid (j, s) hmem
  have hseq := lang.sameState_eq s computed hsame
  have hstate : fullStateAt lang oldLines j = fullStateAt lang newLines i :=
    hsj.symm.trans (hseq.trans hcomp)
  exact shiftCps_valid lang oldLines newLines j i cps hvalid hdrop hstate

/- Shared-tail premise: if both documents are `pre ++ mid ++ tail` with the same prefix and
   tail, the dropped suffixes after the replaced ranges are identical and the prefixes agree. -/

theorem drop_length_append {α : Type} (xs ys : List α) :
    (xs ++ ys).drop xs.length = ys := by
  induction xs with
  | nil => simp
  | cons x xs ih => first | exact ih | simpa using ih

theorem take_length_append {α : Type} (xs ys : List α) :
    (xs ++ ys).take xs.length = xs := by
  induction xs with
  | nil => simp
  | cons x xs ih => first | exact congrArg (List.cons x) ih | simpa using ih

/-- Common suffix from a shared tail: `j = |pre ++ oldMid|`, `i = |pre ++ newMid|`. -/
theorem shared_tail_drop {α : Type} (pre oldMid newMid tail : List α) :
    ((pre ++ oldMid) ++ tail).drop (pre ++ oldMid).length =
      ((pre ++ newMid) ++ tail).drop (pre ++ newMid).length := by
  rw [drop_length_append, drop_length_append]

/-- Common prefix from a shared head: rows before the replaced range are identical. -/
theorem shared_head_take {α : Type} (pre oldMid newMid tail : List α) :
    ((pre ++ oldMid) ++ tail).take pre.length = ((pre ++ newMid) ++ tail).take pre.length := by
  rw [List.append_assoc, List.append_assoc, take_length_append, take_length_append]

/-- Edit-level convergence: both documents share `pre` and `tail`; if the exact states agree
    where the tails start, every later row agrees as well. -/
theorem edit_converges {S : Type} (lang : LineLang S) (pre oldMid newMid tail : List String)
    (hstate : fullStateAt lang ((pre ++ oldMid) ++ tail) (pre ++ oldMid).length =
      fullStateAt lang ((pre ++ newMid) ++ tail) (pre ++ newMid).length) (k : Nat) :
    fullStateAt lang ((pre ++ oldMid) ++ tail) ((pre ++ oldMid).length + k) =
      fullStateAt lang ((pre ++ newMid) ++ tail) ((pre ++ newMid).length + k) :=
  converge_shift lang _ _ _ _ (shared_tail_drop pre oldMid newMid tail) hstate k

/- ========================================================================
   Part 2: the budgeted advance
   ======================================================================== -/

/-- One uninterrupted `advance` call from cursor `c` toward `target` with budget `B`:
    at least `min B (target - c)` rows are consumed (jumps only move further, never past
    `target`), and the cursor never passes `max c target`. -/
def AdvanceOk (B c target c' : Nat) : Prop :=
  c + min B (target - c) ≤ c' ∧ c' ≤ max c target

theorem advance_progress {B c target c' : Nat} (h : AdvanceOk B c target c') :
    target - c' + min B (target - c) ≤ target - c := by
  unfold AdvanceOk at h
  omega

/-- With a positive budget a call with remaining distance moves the cursor. -/
theorem advance_moves {B c target c' : Nat} (hB : 0 < B) (hc : c < target)
    (h : AdvanceOk B c target c') : c < c' := by
  unfold AdvanceOk at h
  omega

theorem advance_iter {B target : Nat} (cs : Nat → Nat)
    (hstep : ∀ n, AdvanceOk B (cs n) target (cs (n + 1))) :
    ∀ n, min target (cs 0 + n * B) ≤ cs n := by
  intro n
  induction n with
  | zero => omega
  | succ n ih =>
    have hs := hstep n
    unfold AdvanceOk at hs
    have hm : (n + 1) * B = n * B + B := by rw [Nat.add_mul, Nat.one_mul]
    omega

/-- `ceil(distance / B)` calls suffice: any `n` with `n · B ≥ target - c₀` reaches the target. -/
theorem advance_converges {B target : Nat} (cs : Nat → Nat)
    (hstep : ∀ n, AdvanceOk B (cs n) target (cs (n + 1))) (n : Nat)
    (hn : target ≤ cs 0 + n * B) : target ≤ cs n := by
  have h := advance_iter cs hstep n
  omega

/-- In particular `target - c₀` calls always suffice for a positive budget. -/
theorem advance_converges_by_distance {B target : Nat} (hB : 0 < B) (cs : Nat → Nat)
    (hstep : ∀ n, AdvanceOk B (cs n) target (cs (n + 1))) :
    target ≤ cs (target - cs 0) := by
  have h1 : (target - cs 0) * 1 ≤ (target - cs 0) * B :=
    Nat.mul_le_mul_left (target - cs 0) (by omega)
  apply advance_converges cs hstep
  omega

theorem advance_le {B target : Nat} (cs : Nat → Nat)
    (hstep : ∀ n, AdvanceOk B (cs n) target (cs (n + 1))) :
    ∀ n, cs n ≤ max (cs 0) target := by
  intro n
  induction n with
  | zero => omega
  | succ n ih =>
    have hs := hstep n
    unfold AdvanceOk at hs
    omega

/-- `tokens_for_lines` restarts when the cursor is past the request or a closer live slot exists. -/
def NeedsRestart (cursor slot src : Nat) : Prop := src < cursor ∨ cursor < slot

/-- Eventual exact re-request. With the document and target fixed (no intervening edit or
    backward seek), catch-up from a cursor at or before the target reaches the target after
    `n` calls whenever `n · B ≥ target - c₀`; the cursor then sits exactly on the requested
    row, no restart is needed for any live slot `≤ target`, and the next `advance` has no
    remaining distance, so the re-request is exact. -/
theorem eventual_exact_rerequest {B target c0 : Nat} (cs : Nat → Nat)
    (hstep : ∀ n, AdvanceOk B (cs n) target (cs (n + 1)))
    (h0 : cs 0 = c0) (hle : c0 ≤ target) (n : Nat) (hn : target ≤ c0 + n * B)
    (slot : Nat) (hslot : slot ≤ target) :
    cs n = target ∧ ¬ NeedsRestart (cs n) slot target := by
  have h1 := advance_converges cs hstep n (by rw [h0]; exact hn)
  have h2 := advance_le cs hstep n
  rw [h0] at h2
  refine ⟨by omega, ?_⟩
  intro hr
  unfold NeedsRestart at hr
  omega

/- ========================================================================
   Part 2: the requested-row bookmark (drain, then re-request)
   ======================================================================== -/

/- After an approximate request for row `m` with `B < K`, `catch_up` keeps the exact state at
   `m` (the bookmark) the moment its cursor sits on `m`, and a forward checkpoint jump may not
   skip over `m` before that. A request for exactly `m` then resumes from the bookmark instead
   of restarting at the checkpoint behind `m`, so it is exact once the cursor has crossed `m`,
   even if `catch_up` has been drained to a historical `furthest` far beyond `m`.

   `AdvanceOk` above is unchanged: holding adds no tokenizer step and never shortens a call.
   `MarkMove` models only *where* the cursor lands and when the bookmark is kept; the count of
   sequential rows per call stays in `AdvanceOk`. Their conjunction per call is checked by the
   Quint invariant `inv_catch` and by the Odin replay on the real highlighter. -/

/-- Cursor position plus whether the bookmark for the requested row `m` is held. -/
structure MarkState where
  c  : Nat
  bm : Prop

/-- One cursor move of `advance`. A sequential row lands on `c + 1`; a forward checkpoint jump
    lands on `j > c`, and while the cursor is still before `m` it must not pass `m`
    (`aligned ≤ hold ∨ cursor ≥ hold` in the implementation). Landing on `m` keeps the bookmark. -/
inductive MarkMove (m : Nat) : MarkState → MarkState → Prop
  | step (c : Nat) (bm : Prop) :
      MarkMove m ⟨c, bm⟩ ⟨c + 1, bm ∨ c + 1 = m⟩
  | jump (c j : Nat) (bm : Prop) (hj : c < j) (hcross : c < m → j ≤ m) :
      MarkMove m ⟨c, bm⟩ ⟨j, bm ∨ j = m⟩

inductive MarkMoves (m : Nat) (s : MarkState) : MarkState → Prop
  | refl : MarkMoves m s s
  | tail (mid next : MarkState) :
      MarkMoves m s mid → MarkMove m mid next → MarkMoves m s next

/-- Either the cursor is still strictly before `m` or the bookmark is held. -/
def MarkInv (m : Nat) (s : MarkState) : Prop := s.c < m ∨ s.bm

theorem markMove_inv {m : Nat} {s s' : MarkState} (hi : MarkInv m s)
    (hmove : MarkMove m s s') : MarkInv m s' := by
  cases hmove with
  | step c bm =>
    have hi' : c < m ∨ bm := hi
    show c + 1 < m ∨ (bm ∨ c + 1 = m)
    rcases hi' with h | h
    · by_cases h2 : c + 1 < m
      · exact Or.inl h2
      · exact Or.inr (Or.inr (by omega))
    · exact Or.inr (Or.inl h)
  | jump c j bm hj hcross =>
    have hi' : c < m ∨ bm := hi
    show j < m ∨ (bm ∨ j = m)
    rcases hi' with h | h
    · have hjm : j ≤ m := hcross h
      by_cases h2 : j < m
      · exact Or.inl h2
      · exact Or.inr (Or.inr (by omega))
    · exact Or.inr (Or.inl h)

theorem markMoves_inv {m : Nat} {s s' : MarkState} (hi : MarkInv m s)
    (hmoves : MarkMoves m s s') : MarkInv m s' := by
  induction hmoves with
  | refl => exact hi
  | tail mid next _ hmove ih => exact markMove_inv ih hmove

/-- A cursor at or past `m` that started before `m` holds the bookmark. -/
theorem mark_ready {m : Nat} {s : MarkState} (hi : MarkInv m s) (hle : m ≤ s.c) : s.bm := by
  have hi' : s.c < m ∨ s.bm := hi
  rcases hi' with h | h
  · omega
  · exact h

/-- The bookmark value is the exact state at its row, so installing it is a valid cursor
    restart (`CursorStep.restart`). -/
theorem bookmark_exact {S : Type} (lang : LineLang S) (lines : List String) (m : Nat) :
    CursorExact lang lines ⟨m, fullStateAt lang lines m⟩ := rfl

theorem bookmark_restore_step {S : Type} (lang : LineLang S) (lines : List String)
    (c : Cursor S) (m : Nat) :
    CursorStep lang lines c ⟨m, fullStateAt lang lines m⟩ :=
  CursorStep.restart m (fullStateAt lang lines m) rfl

/-- Re-requesting row `m` from the bookmark has no distance to cover (no sequential step) and
    yields exactly the full tokens of `[m, toLine)`. -/
theorem bookmark_rerequest_exact {S : Type} (lang : LineLang S) (lines : List String)
    (m toLine : Nat) :
    tokenizeSlice lang (fullStateAt lang lines m) ((lines.drop m).take (toLine - m)) =
      fullTokensRange lang lines m toLine := by
  have h := incremental_tokens_eq_full lang lines m m toLine (fullStateAt lang lines m)
    (Nat.le_refl _) rfl
  simpa [advanceFrom_self] using h

/-- Drain, then re-request. Let each `catch_up` call satisfy the budgeted `AdvanceOk` toward the
    historical target and the `MarkMoves` landing rule for the requested row `m ≤ target`, starting
    at or before `m`. After `n` calls with `n · B ≥ target - c₀` the cursor is at the target, the
    bookmark is held, and a request for `m` (resumed from the bookmark, cursor exactly `m`) needs no
    restart for any live slot at or before `m`. `m < target` is the backward-scroll case that used
    to loop: the unaided restart would again start at a slot `≤ m` with fewer than `m - slot`
    rows of budget. `B = 5`, `K = 8`, `m = 86`, `target = 87` is an instance. -/
theorem drain_then_rerequest {B target m c0 : Nat} (ms : Nat → MarkState)
    (hstep : ∀ n, AdvanceOk B (ms n).c target (ms (n + 1)).c ∧ MarkMoves m (ms n) (ms (n + 1)))
    (h0 : (ms 0).c = c0) (hinv : MarkInv m (ms 0))
    (hle : c0 ≤ target) (hm : m ≤ target) (n : Nat) (hn : target ≤ c0 + n * B) :
    (ms n).c = target ∧ (ms n).bm ∧ ∀ slot, slot ≤ m → ¬ NeedsRestart m slot m := by
  have h1 : target ≤ (ms n).c :=
    advance_converges (fun k => (ms k).c) (fun k => (hstep k).1) n
      (by show target ≤ (ms 0).c + n * B; omega)
  have h2 : (ms n).c ≤ max (ms 0).c target :=
    advance_le (fun k => (ms k).c) (fun k => (hstep k).1) n
  have hinvn : ∀ k, MarkInv m (ms k) := by
    intro k
    induction k with
    | zero => exact hinv
    | succ k ih => exact markMoves_inv ih (hstep k).2
  refine ⟨by omega, mark_ready (hinvn n) (by omega), ?_⟩
  intro slot hslot hr
  unfold NeedsRestart at hr
  omega

end Emaki.Highlight
