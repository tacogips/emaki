/-
  Emaki/Highlight.lean: Formal specification of incremental line-based syntax highlighting
  with checkpoints, edit invalidation, and equivalence to full from-scratch tokenization
  (`src/language/incremental.ts`).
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

end Emaki.Highlight
