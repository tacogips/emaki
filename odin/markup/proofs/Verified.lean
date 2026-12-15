/-
  odin/markup proofs: the arithmetic and sequence decisions shared by the inline tokenizer and the builders.

  Scope. Each definition below mirrors one production decision exactly:

  * `stepWidth`   - `step_width` (odin/markup/markup.odin): the width of the next cursor advance,
                    used by the main loop of the inline tokenizer. The line scanner advances by
                    whole physical lines and maximal runs instead; it is not covered by this
                    theorem and is checked by the native progress, bounds and line tests;
  * `admitD`      - `admit`: subtraction-first budget admission (`amount <= cap - used`);
  * `pieceMerges` - `piece_merges`: a cooked fragment extends the previous run only when it is
                    contiguous with it;
  * `addLastLo`, `addCount`, `addHi` - the bookkeeping of one appended fragment (merge extends the
                    last interval, otherwise a new interval starts at the old end);
  * `lfCount`     - `lf_count`: LF bytes in a chunk, summed over disjoint consumed chunks to give a
                    line number.

  Proved (no `sorry`, no axiom, no admit):

  * `advance_strict`, `advance_bounded`, `remaining_decreases`, `eof_stable`, `cursor_bounded`:
    for any proposed token width and any scalar width, an advance at i < n is positive and at most
    n - i, the remaining count strictly decreases and the cursor never passes n; at or past the end
    the width is zero;
  * `run_le`, `run_ge`, `run_reaches`: iterating the advance over any proposals never leaves
    [i, n] and reaches n within n - i steps (termination of the loops that advance through `step_width`, i.e. the inline tokenizer);
  * `budget_iff`, `admit_implies`, `no_wrap`: admission is exactly `used + amount <= cap` for
    used <= cap, and a signed 64-bit cap cannot be exceeded or wrapped;
  * `pieceMerges_iff`, `partition_merge`, `partition_split`: a merge needs contiguity and keeps the
    interval count and start, a split starts the new interval at the old end, and in both cases the
    last interval is nonempty and the end grows by exactly the appended length;
  * `lfCount_append`, `line_prefix`, `lfCount_le_length`, `crlf_once`: the line of an offset is the
    LF count of the whole consumed prefix, built from disjoint chunks, at most the offset itself,
    and a CR LF pair counts once.

  NOT proved here, and covered by native tests, the Raven oracle comparison and the Quint replay
  instead: UTF-8 validation, which token the scanners recognize, allocator behaviour, the string
  contents of blocks and the machine-level behaviour of Odin integers. Inputs are the Nat values the
  production code uses after its sign checks (`i >= 0`, `amount >= 0`); Odin's `int` is 64 bits, so
  `no_wrap` states the bound explicitly. `lean --run Oracle.lean` prints vectors generated from
  exactly these definitions for odin/markup/oracle to compare with the production helpers.
-/

namespace Emaki.Markup

/-- `step_width`: the proposed width when it fits in 1..n-i, else the scalar width when it fits,
    else one byte; zero at or past the end. -/
def stepWidth (i n p s : Nat) : Nat :=
  if i < n then
    (if 1 ≤ p ∧ p ≤ n - i then p
     else if 1 ≤ s ∧ s ≤ n - i then s else 1)
  else 0

theorem advance_strict (i n p s : Nat) (h : i < n) : 1 ≤ stepWidth i n p s := by
  unfold stepWidth
  repeat' (first | split | omega)

theorem advance_bounded (i n p s : Nat) : stepWidth i n p s ≤ n - i := by
  unfold stepWidth
  repeat' (first | split | omega)

theorem eof_stable (i n p s : Nat) (h : n ≤ i) : stepWidth i n p s = 0 := by
  unfold stepWidth
  repeat' (first | split | omega)

theorem remaining_decreases (i n p s : Nat) (h : i < n) :
    n - (i + stepWidth i n p s) < n - i := by
  have h1 := advance_strict i n p s h
  have h2 := advance_bounded i n p s
  omega

theorem cursor_bounded (i n p s : Nat) (h : i ≤ n) : i + stepWidth i n p s ≤ n := by
  have h2 := advance_bounded i n p s
  omega

/-- Iterating the advance over any list of proposals. -/
def run (n : Nat) : List (Nat × Nat) → Nat → Nat
  | [], i => i
  | (p, s) :: rest, i => run n rest (i + stepWidth i n p s)

theorem run_le (n : Nat) : ∀ (ps : List (Nat × Nat)) (i : Nat), i ≤ n → run n ps i ≤ n
  | [], i, h => h
  | (p, s) :: rest, i, h => by
      have hstep : run n ((p, s) :: rest) i = run n rest (i + stepWidth i n p s) := rfl
      have hb := cursor_bounded i n p s h
      have ih := run_le n rest (i + stepWidth i n p s) hb
      omega

theorem run_ge (n : Nat) : ∀ (ps : List (Nat × Nat)) (i : Nat), i ≤ run n ps i
  | [], i => Nat.le_refl i
  | (p, s) :: rest, i => by
      have hstep : run n ((p, s) :: rest) i = run n rest (i + stepWidth i n p s) := rfl
      have ih := run_ge n rest (i + stepWidth i n p s)
      omega

/-- Termination: n - i proposals always suffice to consume the input. -/
theorem run_reaches (n : Nat) :
    ∀ (ps : List (Nat × Nat)) (i : Nat), i ≤ n → n - i ≤ ps.length → run n ps i = n
  | [], i, h, hl => by
      have hbase : run n [] i = i := rfl
      have hl' : n - i ≤ 0 := hl
      omega
  | (p, s) :: rest, i, h, hl => by
      have hstep : run n ((p, s) :: rest) i = run n rest (i + stepWidth i n p s) := rfl
      have hb := cursor_bounded i n p s h
      have hlen : ((p, s) :: rest).length = rest.length + 1 := rfl
      by_cases hi : i < n
      · have hs := advance_strict i n p s hi
        have ih := run_reaches n rest (i + stepWidth i n p s) hb (by omega)
        omega
      · have hw : stepWidth i n p s = 0 := eof_stable i n p s (by omega)
        have ih := run_reaches n rest (i + stepWidth i n p s) hb (by omega)
        omega

/-- `admit`: subtraction first, after checking `used <= cap`. -/
def admitD (used cap amount : Nat) : Bool :=
  decide (used ≤ cap ∧ amount ≤ cap - used)

theorem budget_iff (used cap amount : Nat) (h : used ≤ cap) :
    admitD used cap amount = true ↔ used + amount ≤ cap := by
  unfold admitD
  simp only [decide_eq_true_eq]
  omega

theorem admit_implies (used cap amount : Nat) (h : admitD used cap amount = true) :
    used ≤ cap ∧ used + amount ≤ cap := by
  unfold admitD at h
  simp only [decide_eq_true_eq] at h
  omega

/-- A signed 64-bit cap is never exceeded, so the sum cannot wrap. -/
theorem no_wrap (used cap amount : Nat) (hcap : cap ≤ 9223372036854775807)
    (h : admitD used cap amount = true) : used + amount ≤ 9223372036854775807 := by
  have h2 := admit_implies used cap amount h
  omega

/-- `piece_merges`. -/
def pieceMerges (have_ : Bool) (lastHi at_ : Nat) : Bool :=
  have_ && decide (lastHi = at_)

theorem pieceMerges_iff (h : Bool) (l a : Nat) :
    pieceMerges h l a = true ↔ (h = true ∧ l = a) := by
  simp [pieceMerges]

/-- Bookkeeping of one appended fragment of positive length: `same` is the style and link
    decision, `count`/`lastLo`/`hi` describe the intervals so far (the last one is
    [lastLo, hi)). -/
def addLastLo (same : Bool) (count lastLo hi : Nat) : Nat :=
  if same = true ∧ 0 < count then lastLo else hi

def addCount (same : Bool) (count : Nat) : Nat :=
  if same = true ∧ 0 < count then count else count + 1

def addHi (hi len : Nat) : Nat := hi + len

theorem partition_merge (same : Bool) (count lastLo hi len : Nat)
    (hs : same = true) (hc : 0 < count) (hl : lastLo < hi) (hlen : 0 < len) :
    addLastLo same count lastLo hi = lastLo ∧ addCount same count = count ∧
      addLastLo same count lastLo hi < addHi hi len := by
  have hcond : same = true ∧ 0 < count := ⟨hs, hc⟩
  unfold addLastLo addCount addHi
  first
    | (simp [hcond] <;> omega)
    | (simp only [hcond, and_self, ↓reduceIte] <;> omega)
    | (split <;> simp_all <;> omega)

theorem partition_split (same : Bool) (count lastLo hi len : Nat)
    (hn : ¬(same = true ∧ 0 < count)) (hlen : 0 < len) :
    addLastLo same count lastLo hi = hi ∧ addCount same count = count + 1 ∧
      addLastLo same count lastLo hi < addHi hi len := by
  unfold addLastLo addCount addHi
  first
    | (simp only [hn, ↓reduceIte] <;> omega)
    | (simp [hn] <;> omega)
    | (split
       · next h => exact absurd h hn
       · omega)

/-- LF bytes of a chunk. -/
def lfCount (bs : List Nat) : Nat := (bs.filter (fun b => b == 10)).length

theorem lfCount_append (a b : List Nat) : lfCount (a ++ b) = lfCount a + lfCount b := by
  simp [lfCount, List.filter_append]

theorem lfCount_le_length (bs : List Nat) : lfCount bs ≤ bs.length := by
  unfold lfCount
  exact List.length_filter_le _ _

/-- The line reached after consuming disjoint chunks in order. -/
def lines (acc : Nat) : List (List Nat) → Nat
  | [] => acc
  | c :: cs => lines (acc + lfCount c) cs

theorem line_prefix : ∀ (cs : List (List Nat)) (acc : Nat),
    lines acc cs = acc + lfCount cs.flatten
  | [], acc => by simp [lines, lfCount]
  | c :: cs, acc => by
      have ih := line_prefix cs (acc + lfCount c)
      have hstep : lines acc (c :: cs) = lines (acc + lfCount c) cs := rfl
      have hflat : lfCount (c :: cs).flatten = lfCount c + lfCount cs.flatten := by
        simp only [List.flatten_cons, lfCount_append]
      omega

theorem crlf_once (r : List Nat) : lfCount ([13, 10] ++ r) = 1 + lfCount r := by
  have h : lfCount [13, 10] = 1 := by decide
  rw [lfCount_append, h]

end Emaki.Markup
