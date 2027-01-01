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
                    line number;
  * `romanValue`  - `roman_value` (odin/markup/marks.odin), digits read from the right;
  * `alt`, `continues` - `letter_reading` and `list_continues`.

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
    and a CR LF pair counts once;
  * `roman_step_safe`, `roman_step_bound`, `roman_fold_safe`: roman subtraction never underflows
    and the value is at most 1000 per digit; `alt_range`, `continues_agree`,
    `continues_decimal`: a letter reading is in 1..26, a continued list has one numbering and
    enclosure, and a decimal list is never reinterpreted.

  * `attrStep_apart`, `live_scans_le_three`: of the attribute scans started at every brace at most
    three are alive after any byte; `search_spec`: a repeated heading identifier takes the least free
    number from its cursor on, and each taken number is skipped at most once per name.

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

/-- `roman_digit`: value of a lower case roman digit byte, 0 for any other byte. -/
def romanDigit (b : Nat) : Nat :=
  if b = 105 then 1 else if b = 118 then 5 else if b = 120 then 10 else if b = 108 then 50
  else if b = 99 then 100 else if b = 100 then 500 else if b = 109 then 1000 else 0

/-- One digit, read from the right. State is (previous digit value, sum). -/
def romanStep (s : Nat × Nat) (v : Nat) : Nat × Nat :=
  if v < s.1 then (v, s.2 - v) else (v, s.2 + v)

/-- `roman_value` over the digits in right to left order. -/
def romanValue (rev : List Nat) : Nat := ((rev.map romanDigit).foldl romanStep (0, 0)).2

def isDigitValue (v : Nat) : Prop :=
  v = 1 ∨ v = 5 ∨ v = 10 ∨ v = 50 ∨ v = 100 ∨ v = 500 ∨ v = 1000

/-- The sum never falls below the previous digit, so the subtraction never underflows. -/
theorem roman_step_safe (p s v : Nat) (hp : p = 0 ∨ isDigitValue p) (hv : isDigitValue v)
    (h : p ≤ s) : (v < p → v ≤ s) ∧ (romanStep (p, s) v).1 ≤ (romanStep (p, s) v).2 := by
  unfold isDigitValue at *
  unfold romanStep
  constructor
  · intro; omega
  · split <;> simp_all <;> omega

theorem roman_step_bound (p s v n : Nat) (hv : isDigitValue v) (h : s ≤ 1000 * n) :
    (romanStep (p, s) v).2 ≤ 1000 * (n + 1) := by
  unfold isDigitValue at hv
  unfold romanStep
  split <;> simp_all <;> omega

theorem roman_fold_safe : ∀ (vs : List Nat) (st : Nat × Nat) (n : Nat), (∀ v ∈ vs, isDigitValue v) →
    (st.1 = 0 ∨ isDigitValue st.1) → st.1 ≤ st.2 → st.2 ≤ 1000 * n →
    (vs.foldl romanStep st).1 ≤ (vs.foldl romanStep st).2 ∧
      (vs.foldl romanStep st).2 ≤ 1000 * (n + vs.length)
  | [], st, n, _, _, h, hb => by simpa using ⟨h, hb⟩
  | v :: vs, (p, s), n, hall, hp, h, hb => by
      have hv : isDigitValue v := hall v (by simp)
      have h1 := (roman_step_safe p s v hp hv h).2
      have h2 := roman_step_bound p s v n hv hb
      have hf : (romanStep (p, s) v).1 = v := by unfold romanStep; split <;> rfl
      have ih := roman_fold_safe vs (romanStep (p, s) v) (n + 1)
        (fun w hw => hall w (by simp [hw])) (Or.inr (by rw [hf]; exact hv)) h1 h2
      simp only [List.foldl_cons, List.length_cons]
      refine ⟨ih.1, ?_⟩
      have := ih.2
      omega

/-- Numbering 0 decimal, 1 lower alpha, 2 upper alpha, 3 lower roman, 4 upper roman. -/
structure Ord where
  num : Nat
  enc : Nat
  val : Nat
deriving DecidableEq, Repr

/-- The alphabetic reading of a one letter roman numeral. -/
def alt (o : Ord) : Option Ord :=
  if o.num = 3 ∨ o.num = 4 then
    let mk := fun v => some { num := o.num - 2, enc := o.enc, val := v }
    if o.val = 1 then mk 9 else if o.val = 5 then mk 22 else if o.val = 10 then mk 24
    else if o.val = 50 then mk 12 else if o.val = 100 then mk 3 else if o.val = 500 then mk 4
    else if o.val = 1000 then mk 13 else none
  else none

/-- `list_continues`: the resolved (previous, next) pair, or none for a new list. -/
def continues (a b : Ord) : Option (Ord × Ord) :=
  if a.enc ≠ b.enc then none
  else if a.num = b.num then some (a, b)
  else match alt a with
    | some a' => if a'.num = b.num ∧ a'.val + 1 = b.val then some (a', b) else none
    | none => match alt b with
      | some b' => if a.num = b'.num ∧ a.val + 1 = b'.val then some (a, b') else none
      | none => none

theorem alt_range (o x : Ord) (h : alt o = some x) :
    x.enc = o.enc ∧ 1 ≤ x.val ∧ x.val ≤ 26 ∧ (x.num = 1 ∨ x.num = 2) := by
  unfold alt at h
  repeat' split at h
  all_goals simp_all
  all_goals (subst h; simp; omega)

/-- A continued list has one numbering and one enclosure after resolution. -/
theorem continues_agree (a b x y : Ord) (h : continues a b = some (x, y)) :
    x.num = y.num ∧ x.enc = a.enc ∧ y.enc = b.enc ∧ a.enc = b.enc := by
  unfold continues at h
  split at h
  · simp at h
  · rename_i he
    have he' : a.enc = b.enc := by simpa using he
    split at h
    · rename_i hn; simp at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨hn, rfl, rfl, he'⟩
    · split at h
      · rename_i a' ha
        have hr := alt_range a a' ha
        split at h
        · rename_i hc; simp at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨hc.1, hr.1, rfl, he'⟩
        · simp at h
      · split at h
        · rename_i b' hb
          have hr := alt_range b b' hb
          split at h
          · rename_i hc; simp at h; obtain ⟨rfl, rfl⟩ := h; exact ⟨hc.1, rfl, hr.1, he'⟩
          · simp at h
        · simp at h

/-- A decimal list is never reinterpreted. -/
theorem continues_decimal (a b x y : Ord) (hd : a.num = 0) (h : continues a b = some (x, y)) :
    x = a ∧ y = b := by
  have hg := continues_agree a b x y h
  have ha : alt a = none := by unfold alt; simp [hd]
  unfold continues at h
  split at h
  · simp at h
  · split at h
    · simp at h; exact ⟨h.1.symm, h.2.symm⟩
    · rw [ha] at h
      simp only at h
      split at h
      · rename_i b' hb
        have hr := alt_range b b' hb
        split at h
        · rename_i hc; omega
        · simp at h
      · simp at h

example : romanValue [118, 105, 99, 120, 99, 109, 109] = 2194 := by decide
example : continues ⟨3, 0, 1⟩ ⟨1, 0, 10⟩ = some (⟨1, 0, 9⟩, ⟨1, 0, 10⟩) := by decide

/-! ### Attribute sets (`attr_step`, odin/markup/attributes.odin)

The recognizer has no cursor of its own: the tokenizer starts one scan at each brace that no
earlier set consumed. `liveAfter` runs all of those scans side by side. At any byte at most three
are alive, so rejected sets cost linear work in total however the braces are arranged. -/

inductive Attr where
  | start | space | comment | nameFirst | name | key | valueFirst | quoted | escape | rest | done | invalid
  deriving DecidableEq, Repr

def Attr.all : List Attr :=
  [.start, .space, .comment, .nameFirst, .name, .key, .valueFirst, .quoted, .escape, .rest, .done, .invalid]

def attrName (c : Nat) : Bool :=
  (48 ≤ c && c ≤ 57) || (65 ≤ c && c ≤ 90) || (97 ≤ c && c ≤ 122) || c == 58 || c == 95 || c == 45

def attrSpace (c : Nat) : Bool := c == 32 || c == 9 || c == 10 || c == 12 || c == 13

/-- `attr_step`: 123 `{`, 125 `}`, 46 `.`, 35 `#`, 37 `%`, 61 `=`, 34 `"`, 92 backslash, 10 LF. -/
def attrStep (s : Attr) (c : Nat) : Attr :=
  match s with
  | .start => if c = 123 then .space else .invalid
  | .space =>
    if c = 125 then .done
    else if c = 46 ∨ c = 35 then .nameFirst
    else if c = 37 then .comment
    else if attrName c then .key
    else if attrSpace c then .space else .invalid
  | .comment => if c = 37 then .space else if c = 125 then .done else .comment
  | .nameFirst => if attrName c then .name else .invalid
  | .name =>
    if attrName c then .name else if attrSpace c then .space else if c = 125 then .done else .invalid
  | .key => if attrName c then .key else if c = 61 then .valueFirst else .invalid
  | .valueFirst => if attrName c then .name else if c = 34 then .quoted else .invalid
  | .quoted => if c = 34 then .space else if c = 10 then .rest else if c = 92 then .escape else .quoted
  | .escape => if c = 10 then .rest else .quoted
  | .rest => if c = 34 then .space else .rest
  | .done => .invalid
  | .invalid => .invalid

def Attr.live : Attr → Bool
  | .start | .done | .invalid => false
  | _ => true

inductive Zone where
  | outside | comment | quoted
  deriving DecidableEq, Repr

def Attr.zone : Attr → Zone
  | .comment => .comment
  | .quoted | .escape | .rest => .quoted
  | _ => .outside

/-- Two live scans differ in zone, and none is outside while another is just after a backslash:
    the backslash ended every outside scan. Without the second part an escaped quote could bring two
    scans into the same quoted zone. -/
def Attr.apart (s t : Attr) : Prop :=
  s.zone ≠ t.zone ∧ ¬ (s = .escape ∧ t.zone = .outside) ∧ ¬ (t = .escape ∧ s.zone = .outside)

theorem attrStep_apart (s t : Attr) (c : Nat) (hs : s.live) (ht : t.live)
    (hs' : (attrStep s c).live) (ht' : (attrStep t c).live) (h : s.apart t) :
    (attrStep s c).apart (attrStep t c) := by
  cases s <;> cases t <;>
    first
    | (simp [Attr.live] at hs; done)
    | (simp [Attr.live] at ht; done)
    | (simp [Attr.apart, Attr.zone] at h; done)
    | (simp only [attrStep] at hs' ht' ⊢
       repeat' split at hs'
       all_goals repeat' split at ht'
       all_goals first
         | (simp_all [Attr.live, Attr.apart, Attr.zone]; done)
         | (simp_all [Attr.live, Attr.apart, Attr.zone, attrName, attrSpace]; done))

/-- A brace ends every scan outside comments and quotes, so a new one starts alone in its zone. -/
theorem attr_brace_apart (s : Attr) (hs : s.live) (h : (attrStep s 123).live) :
    Attr.space.apart (attrStep s 123) := by
  cases s <;> simp_all [attrStep, Attr.zone, Attr.live, Attr.apart, attrName, attrSpace]

/-- All live scans after one more byte, a new one starting at every brace. -/
def scansStep (l : List Attr) (c : Nat) : List Attr :=
  (if c = 123 then [Attr.space] else []) ++ (l.map (attrStep · c)).filter Attr.live

def scansAfter (cs : List Nat) : List Attr := cs.foldl scansStep []

def Apart (l : List Attr) : Prop := (∀ s ∈ l, s.live = true) ∧ l.Pairwise Attr.apart

theorem scansStep_apart (l : List Attr) (c : Nat) (h : Apart l) : Apart (scansStep l c) := by
  obtain ⟨hl, hp⟩ := h
  have hq : ((l.map (attrStep · c)).filter Attr.live).Pairwise Attr.apart := by
    rw [List.pairwise_filter, List.pairwise_map]
    exact hp.imp_of_mem (fun ha hb hz h1 h2 => attrStep_apart _ _ c (hl _ ha) (hl _ hb) h1 h2 hz)
  refine ⟨?_, ?_⟩
  · intro s hs
    unfold scansStep at hs
    split at hs <;> simp at hs
    · rcases hs with rfl | hs
      · rfl
      · exact hs.2
    · exact hs.2
  · unfold scansStep
    split
    · rename_i hc
      subst hc
      simp only [List.singleton_append, List.pairwise_cons]
      refine ⟨?_, hq⟩
      intro b hb
      simp only [List.mem_filter, List.mem_map] at hb
      obtain ⟨⟨s, hs, rfl⟩, hlive⟩ := hb
      exact attr_brace_apart s (hl s hs) hlive
    · simpa using hq

theorem apart_length (l : List Attr) (h : l.Pairwise Attr.apart) : l.length ≤ 3 := by
  match l, h with
  | [], _ | [_], _ | [_, _], _ | [_, _, _], _ => simp
  | a :: b :: c :: d :: r, h =>
    exfalso
    simp only [List.pairwise_cons, List.mem_cons] at h
    obtain ⟨h1, h2, h3, _⟩ := h
    have ab := (h1 b (by simp)).1
    have ac := (h1 c (by simp)).1
    have ad := (h1 d (by simp)).1
    have bc := (h2 c (by simp)).1
    have bd := (h2 d (by simp)).1
    have cd := (h3 d (by simp)).1
    generalize a.zone = x at *
    generalize b.zone = y at *
    generalize c.zone = z at *
    generalize d.zone = w at *
    cases x <;> cases y <;> cases z <;> cases w <;> simp_all

/-- Whatever the text, at most three attribute scans are alive after each byte. -/
theorem live_scans_le_three (cs : List Nat) : (scansAfter cs).length ≤ 3 := by
  have key : ∀ (cs : List Nat) (l : List Attr), Apart l → Apart (cs.foldl scansStep l) := by
    intro cs
    induction cs with
    | nil => exact fun _ h => h
    | cons c cs ih => exact fun l h => ih _ (scansStep_apart l c h)
  exact apart_length _ (key cs [] ⟨by simp, by simp⟩).2

/-! ### Numbers of repeated heading identifiers (`name_headings`, odin/markup/headings.odin)

`taken` holds the numbers n for which `name-n` is already an identifier. Each name keeps its own
cursor. `search` is the production loop: it returns the number used, the next cursor is one more. -/

def above (taken : List Nat) (n : Nat) : Nat := (taken.filter (n ≤ ·)).length

theorem above_lt (taken : List Nat) (n : Nat) (h : n ∈ taken) : above taken (n + 1) < above taken n := by
  unfold above
  induction taken with
  | nil => simp at h
  | cons a r ih =>
    have mono : (r.filter (n + 1 ≤ ·)).length ≤ (r.filter (n ≤ ·)).length := by
      clear ih h
      induction r with
      | nil => simp
      | cons b r ih => simp only [List.filter_cons]; split <;> split <;> simp_all <;> omega
    rcases List.mem_cons.mp h with rfl | h
    · have h1 : ¬ (n + 1 ≤ n) := by omega
      simp only [List.filter_cons, h1, decide_false, Nat.le_refl, decide_true, ite_true, List.length_cons]
      simp only [Bool.false_eq_true, ite_false]
      omega
    · have := ih h
      simp only [List.filter_cons]
      split <;> split <;> simp_all <;> omega

def search (taken : List Nat) (n : Nat) : Nat :=
  if h : n ∈ taken then search taken (n + 1) else n
termination_by above taken n
decreasing_by exact above_lt taken n h

/-- The number is free, it is the least free one from the cursor on, and every skipped number leaves
    the cursor's range for good: skips are paid by taken numbers, once each. -/
theorem search_spec (taken : List Nat) (n : Nat) :
    search taken n ∉ taken ∧ n ≤ search taken n ∧ (∀ k, n ≤ k → k < search taken n → k ∈ taken) ∧
      (search taken n - n) + above taken (search taken n) ≤ above taken n := by
  induction n using search.induct taken with
  | case1 n h ih =>
    rw [search, dite_eq_left h]
    have hlt := above_lt taken n h
    refine ⟨ih.1, by omega, ?_, by omega⟩
    intro k h1 h2
    by_cases hk : k = n
    · exact hk ▸ h
    · exact ih.2.2.1 k (by omega) h2
  | case2 n h =>
    rw [search, dite_eq_right h]
    exact ⟨h, by omega, fun k h1 h2 => by omega, by omega⟩

example : (scansAfter [123, 97, 61, 34, 123, 37, 123]).length = 3 := by decide

def pipeByte : Nat := 124
def pipeBackslash : Nat := 92

/-- Positions of the pipes that split a row. `esc` tells that an unpaired pipeBackslash precedes. -/
def pipeCuts (esc : Bool) (pos : Nat) : List Nat → List Nat
  | [] => []
  | c :: cs =>
    if c = pipeByte ∧ esc = false then pos :: pipeCuts false (pos + 1) cs
    else pipeCuts (c == pipeBackslash && !esc) (pos + 1) cs

/-- Raw pieces between the pipeCuts: half-open ranges. -/
def pipeSpans (lo hi : Nat) : List Nat → List (Nat × Nat)
  | [] => [(lo, hi)]
  | c :: cs => (lo, c) :: pipeSpans (c + 1) hi cs

theorem pipe_cuts_bounds (s : List Nat) : ∀ esc pos p, p ∈ pipeCuts esc pos s → pos ≤ p ∧ p < pos + s.length := by
  induction s with
  | nil => intro e pos p h; simp [pipeCuts] at h
  | cons c cs ih =>
    intro e pos p h
    unfold pipeCuts at h
    split at h
    · rcases List.mem_cons.mp h with h | h
      · subst h; simp
      · have := ih _ _ _ h; simp only [List.length_cons]; omega
    · have := ih _ _ _ h; simp only [List.length_cons]; omega

theorem pipe_cuts_ascend (s : List Nat) : ∀ esc pos, (pipeCuts esc pos s).Pairwise (· < ·) := by
  induction s with
  | nil => intro e pos; simp [pipeCuts]
  | cons c cs ih =>
    intro e pos
    unfold pipeCuts
    split
    · refine List.pairwise_cons.mpr ⟨?_, ih _ _⟩
      intro p hp; have := pipe_cuts_bounds cs _ _ _ hp; omega
    · exact ih _ _

/-- Every cut is a pipe of the row. -/
theorem pipe_cut_is_pipe (s : List Nat) : ∀ esc pos p, p ∈ pipeCuts esc pos s → s[p - pos]? = some pipeByte := by
  induction s with
  | nil => intro e pos p h; simp [pipeCuts] at h
  | cons c cs ih =>
    intro e pos p h
    unfold pipeCuts at h
    split at h
    · rename_i hc
      rcases List.mem_cons.mp h with h | h
      · subst h; simp [hc.1]
      · have hb := pipe_cuts_bounds cs _ _ _ h
        have := ih _ _ _ h
        rw [show p - pos = (p - (pos + 1)) + 1 by omega]; simpa using this
    · have hb := pipe_cuts_bounds cs _ _ _ h
      have := ih _ _ _ h
      rw [show p - pos = (p - (pos + 1)) + 1 by omega]; simpa using this

/-- Whether an unpaired pipeBackslash stands directly before the rest after reading `s`. -/
def pipeEscAfter (esc : Bool) : List Nat → Bool
  | [] => esc
  | c :: cs => pipeEscAfter (c == pipeBackslash && !esc) cs

/-- A pipe splits exactly when no unpaired pipeBackslash precedes it. -/
theorem pipe_cut_iff (a b : List Nat) : ∀ esc pos,
    (pos + a.length ∈ pipeCuts esc pos (a ++ pipeByte :: b)) ↔ pipeEscAfter esc a = false := by
  induction a with
  | nil =>
    intro esc pos
    cases esc
    · simp [pipeCuts, pipeEscAfter]
    · simp only [List.nil_append, List.length_nil, Nat.add_zero, pipeEscAfter, pipeCuts]
      constructor
      · intro h
        simp at h
        have := pipe_cuts_bounds b _ _ _ h; omega
      · intro h; cases h
  | cons c cs ih =>
    intro esc pos
    simp only [List.cons_append, List.length_cons, pipeEscAfter]
    have e : pos + (cs.length + 1) = (pos + 1) + cs.length := by omega
    rw [e]
    by_cases h : c = pipeByte ∧ esc = false
    · rw [pipeCuts, ite_eq_left h]
      have hb : (c == pipeBackslash && !esc) = false := by rw [h.1]; rfl
      rw [hb, ← ih false (pos + 1)]
      simp only [List.mem_cons]
      constructor
      · rintro (x | x)
        · omega
        · exact x
      · exact Or.inr
    · rw [pipeCuts, ite_eq_right h]; exact ih _ _

/-- How many pieces hold byte `i`. -/
def pipeOwners (i : Nat) (r : List (Nat × Nat)) : Nat := (r.filter fun p => decide (p.1 ≤ i ∧ i < p.2)).length

/-- Every byte of the row is a cut or lies in exactly one piece, never both. -/
theorem pipe_covered_once (cs : List Nat) : ∀ lo hi i, cs.Pairwise (· < ·) → (∀ c ∈ cs, lo ≤ c ∧ c < hi) →
    lo ≤ i → i < hi → pipeOwners i (pipeSpans lo hi cs) = if i ∈ cs then 0 else 1 := by
  induction cs with
  | nil => intro lo hi i _ _ h1 h2; simp [pipeOwners, pipeSpans, h1, h2]
  | cons c cs ih =>
    intro lo hi i hp hb h1 h2
    have hc := hb c (by simp)
    have hp' := List.pairwise_cons.mp hp
    have hb' : ∀ d ∈ cs, c + 1 ≤ d ∧ d < hi := fun d hd => ⟨hp'.1 d hd, (hb d (by simp [hd])).2⟩
    have low : ∀ (cs : List Nat) (lo : Nat), (∀ d ∈ cs, lo ≤ d) → cs.Pairwise (· < ·) → i < lo → pipeOwners i (pipeSpans lo hi cs) = 0 := by
      intro cs
      induction cs with
      | nil => intro lo _ _ h; simp [pipeOwners, pipeSpans]; omega
      | cons d ds ih2 =>
        intro lo hl hp h
        have hd := hl d (by simp)
        have hq := List.pairwise_cons.mp hp
        have := ih2 (d + 1) (fun e he => hq.1 e he) hq.2 (by omega)
        simp only [pipeOwners, pipeSpans, List.filter_cons] at this ⊢
        rw [ite_eq_right (by simp; omega)]; exact this
    rcases Nat.lt_trichotomy i c with h | h | h
    · have z := low cs (c + 1) (fun d hd => (hb' d hd).1) hp'.2 (by omega)
      have n : i ∉ c :: cs := by
        intro m; rcases List.mem_cons.mp m with m | m
        · omega
        · have := (hb' i m).1; omega
      rw [ite_eq_right n]
      simp only [pipeOwners, pipeSpans, List.filter_cons] at z ⊢
      rw [ite_eq_left (by simp; omega), List.length_cons, z]
    · have z := low cs (c + 1) (fun d hd => (hb' d hd).1) hp'.2 (by omega)
      rw [ite_eq_left (by simp [h])]
      simp only [pipeOwners, pipeSpans, List.filter_cons] at z ⊢
      rw [ite_eq_right (by simp; omega)]; exact z
    · have z := ih (c + 1) hi i hp'.2 hb' (by omega) h2
      have e : (i ∈ c :: cs) ↔ i ∈ cs := by simp; omega
      simp only [pipeOwners, pipeSpans, List.filter_cons, e] at z ⊢
      rw [ite_eq_right (by simp; omega)]; exact z

/-- The pieces of a row: ordered, inside the row. -/
theorem pipe_spans_ordered (cs : List Nat) : ∀ lo hi, lo ≤ hi → cs.Pairwise (· < ·) → (∀ c ∈ cs, lo ≤ c ∧ c < hi) →
    (∀ p ∈ pipeSpans lo hi cs, lo ≤ p.1 ∧ p.1 ≤ p.2 ∧ p.2 ≤ hi) ∧
    (pipeSpans lo hi cs).Pairwise (fun p q => p.2 < q.1) := by
  induction cs with
  | nil => intro lo hi h _ _; simp [pipeSpans, h]
  | cons c cs ih =>
    intro lo hi h hp hb
    have hc := hb c (by simp)
    have hp' := List.pairwise_cons.mp hp
    have hb' : ∀ d ∈ cs, c + 1 ≤ d ∧ d < hi := fun d hd => ⟨hp'.1 d hd, (hb d (by simp [hd])).2⟩
    have z := ih (c + 1) hi (by omega) hp'.2 hb'
    refine ⟨?_, List.pairwise_cons.mpr ⟨?_, z.2⟩⟩
    · intro p hp
      rcases List.mem_cons.mp hp with rfl | hp
      · simp; omega
      · have := z.1 p hp; omega
    · intro q hq; have := (z.1 q hq).1; simp; omega

theorem pipe_row_covered (s : List Nat) (i : Nat) (h : i < s.length) :
    pipeOwners i (pipeSpans 0 s.length (pipeCuts false 0 s)) = if i ∈ pipeCuts false 0 s then 0 else 1 :=
  pipe_covered_once _ _ _ _ (pipe_cuts_ascend _ _ _) (fun c hc => by have := pipe_cuts_bounds s _ _ _ hc; omega) (by omega) h

end Emaki.Markup
