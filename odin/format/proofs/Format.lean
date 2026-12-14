/-
  Format.lean: standalone proofs about the algebra behind `odin/format`
  (package `emaki_format`), a port of crates/emaki-core/src/format.rs at 6937479.

  Scope (what is proved, and nothing more):
    1. Horizontal trimming of one line: nonexpanding, idempotent, preserves the
       ordered non-horizontal characters (baseline lemmas kept verbatim).
    2. Lifting to LF-separated fields (PlainText): the field count, the LF
       separator count and the ordered non-horizontal characters are preserved,
       the output never grows and a second pass changes nothing.
    3. Markdown blank-run compression on trimmed rows: nonblank rows survive in
       order, no two adjacent blank rows remain, output never has more rows.
    4. Rust/TypeScript level arithmetic with natural subtraction: the row
       indentation never exceeds the current level, the next level is bounded by
       level + opens, and opens/closes are accounted exactly unless the level
       saturates at zero.
    5. JSON layout over structural tokens and opaque lexemes with explicit
       whitespace events: erasing layout recovers the exact token sequence for
       every depth and pending state, reformatting a laid-out document is
       stable, and the depth counter that selects the plain-trim fallback is
       bounded by opens and closes.

  Assumptions, stated separately from the proofs: the Odin byte scanner splits
  text into the fields, rows and tokens used here (lexemes are opaque, so
  strings, escapes and numbers are copied verbatim by construction); the
  strict validator is tested and replayed, not proved. UTF-8 decoding, native
  arithmetic, allocation, the checked-size sink and the CLI are covered by the
  Odin tests and the Quint replay, not by this file.
  No `sorry`, no admits and no axioms are declared.
-/

namespace EmakiFormat

/-! ## 1. Horizontal trimming (baseline lemmas) -/

/-- Trim trailing spaces and tabs from a single line. -/
def trimTrailingWs (line : List Char) : List Char :=
  (line.reverse.dropWhile (fun c => c == ' ' || c == '\t')).reverse

theorem dropWhile_length_le {α : Type} (p : α → Bool) (l : List α) :
    (l.dropWhile p).length ≤ l.length := by
  induction l with
  | nil => simp
  | cons x xs ih =>
    simp only [List.dropWhile_cons]
    split <;> simp <;> omega

theorem trimTrailingWs_length_le (line : List Char) :
    (trimTrailingWs line).length ≤ line.length := by
  unfold trimTrailingWs
  rw [List.length_reverse]
  have h := dropWhile_length_le (fun c => c == ' ' || c == '\t') line.reverse
  rw [List.length_reverse] at h
  exact h

theorem dropWhile_idempotent {α : Type} (p : α → Bool) (l : List α) :
    (l.dropWhile p).dropWhile p = l.dropWhile p := by
  induction l with
  | nil => rfl
  | cons x xs ih =>
    simp only [List.dropWhile_cons]
    cases hp : p x with
    | true => simp [ih]
    | false => simp [hp]

theorem trimTrailingWs_idempotent (line : List Char) :
    trimTrailingWs (trimTrailingWs line) = trimTrailingWs line := by
  unfold trimTrailingWs
  rw [List.reverse_reverse, dropWhile_idempotent]

/-- The characters other than horizontal whitespace, in order. -/
def nonWsChars (line : List Char) : List Char :=
  line.filter (fun c => !(c == ' ' || c == '\t'))

theorem filter_dropWhile_eq {α : Type} (p : α → Bool) (l : List α) :
    (l.dropWhile p).filter (fun x => !p x) = l.filter (fun x => !p x) := by
  induction l with
  | nil => rfl
  | cons x xs ih =>
    simp only [List.dropWhile_cons, List.filter_cons]
    cases hp : p x with
    | true => simpa [hp] using ih
    | false => simp [hp]

theorem trimTrailingWs_preserves_nonWs (line : List Char) :
    nonWsChars (trimTrailingWs line) = nonWsChars line := by
  unfold nonWsChars trimTrailingWs
  rw [List.filter_reverse, filter_dropWhile_eq, ← List.filter_reverse, List.reverse_reverse]

/-! ## 2. LF fields (PlainText) -/

/-- Weight of one character in the LF count. -/
def lfW (c : Char) : Nat := if c = '\n' then 1 else 0

def lfCount : List Char → Nat
  | [] => 0
  | c :: cs => lfW c + lfCount cs

theorem lfW_nl : lfW '\n' = 1 := by simp [lfW]

theorem lfCount_append (a b : List Char) : lfCount (a ++ b) = lfCount a + lfCount b := by
  induction a with
  | nil => simp [lfCount]
  | cons c cs ih => simp [lfCount, ih] <;> omega

theorem lfCount_reverse (l : List Char) : lfCount l.reverse = lfCount l := by
  induction l with
  | nil => simp [lfCount]
  | cons c cs ih => simp [lfCount, List.reverse_cons, lfCount_append, ih] <;> omega

theorem lfCount_dropWhile_le (p : Char → Bool) (l : List Char) :
    lfCount (l.dropWhile p) ≤ lfCount l := by
  induction l with
  | nil => simp [lfCount]
  | cons x xs ih =>
    simp only [List.dropWhile_cons]
    cases p x with
    | true => simp [lfCount] <;> omega
    | false => simp

/-- Trimming never creates an LF. -/
theorem trimTrailingWs_lfCount_le (line : List Char) :
    lfCount (trimTrailingWs line) ≤ lfCount line := by
  unfold trimTrailingWs
  rw [lfCount_reverse]
  have h := lfCount_dropWhile_le (fun c => c == ' ' || c == '\t') line.reverse
  rw [lfCount_reverse] at h
  exact h

/-- Fields joined with LF: every field after the first is preceded by one LF. -/
def prefixed : List (List Char) → List Char
  | [] => []
  | g :: gs => '\n' :: (g ++ prefixed gs)

def joinLF : List (List Char) → List Char
  | [] => []
  | f :: fs => f ++ prefixed fs

/-- PlainText formatter on fields. -/
def plainFields : List (List Char) → List (List Char)
  | [] => []
  | f :: fs => trimTrailingWs f :: plainFields fs

/-- Every field is free of LF (they come from splitting on LF). -/
def AllNoLF : List (List Char) → Prop
  | [] => True
  | f :: fs => lfCount f = 0 ∧ AllNoLF fs

theorem plainFields_length (fs : List (List Char)) :
    (plainFields fs).length = fs.length := by
  induction fs with
  | nil => rfl
  | cons f fs ih => simp [plainFields, ih]

theorem plainFields_idempotent (fs : List (List Char)) :
    plainFields (plainFields fs) = plainFields fs := by
  induction fs with
  | nil => rfl
  | cons f fs ih => simp [plainFields, trimTrailingWs_idempotent, ih]

theorem plainFields_noLF (fs : List (List Char)) (h : AllNoLF fs) :
    AllNoLF (plainFields fs) := by
  induction fs with
  | nil => simp [plainFields, AllNoLF]
  | cons f fs ih =>
    simp only [AllNoLF] at h
    obtain ⟨h1, h2⟩ := h
    have h3 := trimTrailingWs_lfCount_le f
    simp only [plainFields, AllNoLF]
    exact ⟨by omega, ih h2⟩

theorem prefixed_lfCount (gs : List (List Char)) (h : AllNoLF gs) :
    lfCount (prefixed gs) = gs.length := by
  induction gs with
  | nil => rfl
  | cons g gs ih =>
    simp only [AllNoLF] at h
    obtain ⟨h1, h2⟩ := h
    have h3 := ih h2
    simp [prefixed, lfCount, lfCount_append, lfW_nl, h1, h3] <;> omega

/-- The LF count of the joined text is the number of fields minus one, so the
    PlainText formatter preserves every separator. -/
theorem joinLF_lfCount (f : List Char) (fs : List (List Char)) (h : AllNoLF (f :: fs)) :
    lfCount (joinLF (f :: fs)) = fs.length := by
  simp only [AllNoLF] at h
  obtain ⟨h1, h2⟩ := h
  simp [joinLF, lfCount_append, h1, prefixed_lfCount fs h2]

theorem plain_preserves_separators (f : List Char) (fs : List (List Char))
    (h : AllNoLF (f :: fs)) :
    lfCount (joinLF (plainFields (f :: fs))) = lfCount (joinLF (f :: fs)) := by
  have h' : AllNoLF (plainFields (f :: fs)) := plainFields_noLF _ h
  have e1 := joinLF_lfCount f fs h
  have e2 : (plainFields (f :: fs)) = trimTrailingWs f :: plainFields fs := rfl
  rw [e2] at h' ⊢
  rw [joinLF_lfCount _ _ h', e1, plainFields_length]

theorem prefixed_length_le (gs : List (List Char)) :
    (prefixed (plainFields gs)).length ≤ (prefixed gs).length := by
  induction gs with
  | nil => simp [plainFields, prefixed]
  | cons g gs ih =>
    have h := trimTrailingWs_length_le g
    simp [prefixed, plainFields, List.length_append] <;> omega

/-- The PlainText output never grows. -/
theorem plain_length_le (fs : List (List Char)) :
    (joinLF (plainFields fs)).length ≤ (joinLF fs).length := by
  cases fs with
  | nil => simp [plainFields, joinLF]
  | cons f fs =>
    have h1 := trimTrailingWs_length_le f
    have h2 := prefixed_length_le fs
    simp [plainFields, joinLF, List.length_append] <;> omega

theorem nonWsChars_append (a b : List Char) :
    nonWsChars (a ++ b) = nonWsChars a ++ nonWsChars b := by
  simp [nonWsChars, List.filter_append]

theorem nonWsChars_nl (l : List Char) : nonWsChars ('\n' :: l) = '\n' :: nonWsChars l := by
  first
    | rfl
    | simp [nonWsChars, List.filter]
    | (unfold nonWsChars; simp [List.filter_cons]; decide)

theorem prefixed_nonWs (gs : List (List Char)) :
    nonWsChars (prefixed (plainFields gs)) = nonWsChars (prefixed gs) := by
  induction gs with
  | nil => rfl
  | cons g gs ih =>
    simp [prefixed, plainFields, nonWsChars_nl, nonWsChars_append,
      trimTrailingWs_preserves_nonWs, ih]

/-- Only horizontal whitespace is removed, in order, across the whole text. -/
theorem plain_preserves_nonWs (fs : List (List Char)) :
    nonWsChars (joinLF (plainFields fs)) = nonWsChars (joinLF fs) := by
  cases fs with
  | nil => rfl
  | cons f fs =>
    simp [plainFields, joinLF, nonWsChars_append, trimTrailingWs_preserves_nonWs,
      prefixed_nonWs]

/-! ## 3. Markdown blank-run compression on trimmed rows -/

/-- `pb` records that the previous original row was blank (Rust `blank_run > 1`
    skips exactly the blank rows that follow a blank row). -/
def mdRows : Bool → List (List Char) → List (List Char)
  | _, [] => []
  | pb, r :: rs =>
    match (trimTrailingWs r).isEmpty, pb with
    | true, true => mdRows true rs
    | true, false => trimTrailingWs r :: mdRows true rs
    | false, _ => trimTrailingWs r :: mdRows false rs

def headBlank : List (List Char) → Bool
  | [] => false
  | a :: _ => a.isEmpty

/-- No two adjacent blank rows. -/
def noAdj : List (List Char) → Bool
  | [] => true
  | a :: rest => !(a.isEmpty && headBlank rest) && noAdj rest

theorem mdRows_good (rs : List (List Char)) :
    ∀ pb : Bool, noAdj (mdRows pb rs) = true ∧ (pb = true → headBlank (mdRows pb rs) = false) := by
  induction rs with
  | nil => intro pb; simp [mdRows, noAdj, headBlank]
  | cons r rs ih =>
    intro pb
    obtain ⟨a0, _⟩ := ih false
    obtain ⟨a1, b1⟩ := ih true
    have b1' := b1 rfl
    simp [headBlank] at b1'
    cases ht : (trimTrailingWs r).isEmpty <;> cases pb <;>
      simp [mdRows, ht, noAdj, headBlank, a0, a1, b1']

theorem mdRows_noAdj (pb : Bool) (rs : List (List Char)) : noAdj (mdRows pb rs) = true :=
  (mdRows_good rs pb).1

/-- Nonblank rows of a list, in order. -/
def nonBlank : List (List Char) → List (List Char)
  | [] => []
  | r :: rs => if r.isEmpty then nonBlank rs else r :: nonBlank rs

/-- Nonblank trimmed rows of the input, in order. -/
def nonBlankTrimmed : List (List Char) → List (List Char)
  | [] => []
  | r :: rs =>
    if (trimTrailingWs r).isEmpty then nonBlankTrimmed rs
    else trimTrailingWs r :: nonBlankTrimmed rs

theorem mdRows_preserves_nonBlank (rs : List (List Char)) :
    ∀ pb : Bool, nonBlank (mdRows pb rs) = nonBlankTrimmed rs := by
  induction rs with
  | nil => intro pb; rfl
  | cons r rs ih =>
    intro pb
    have a0 := ih false
    have a1 := ih true
    cases ht : (trimTrailingWs r).isEmpty <;> cases pb <;>
      simp [mdRows, ht, nonBlank, nonBlankTrimmed, a0, a1]

theorem mdRows_length_le (rs : List (List Char)) :
    ∀ pb : Bool, (mdRows pb rs).length ≤ rs.length := by
  induction rs with
  | nil => intro pb; simp [mdRows]
  | cons r rs ih =>
    intro pb
    have a0 := ih false
    have a1 := ih true
    cases ht : (trimTrailingWs r).isEmpty <;> cases pb <;>
      simp [mdRows, ht] <;> omega

/-- The first row is kept whether or not it is blank when no blank precedes it. -/
theorem mdRows_first_kept (r : List Char) (rs : List (List Char)) :
    mdRows false (r :: rs) ≠ [] := by
  cases ht : (trimTrailingWs r).isEmpty <;> simp [mdRows, ht]

/-! ## 4. Rust and TypeScript level arithmetic -/

/-- Number of initial closing brackets, bounded by the row length. -/
def leadingCloses : List Char → Nat
  | [] => 0
  | c :: cs => if c = '}' ∨ c = ']' ∨ c = ')' then leadingCloses cs + 1 else 0

theorem leadingCloses_le (row : List Char) : leadingCloses row ≤ row.length := by
  induction row with
  | nil => simp [leadingCloses]
  | cons c cs ih =>
    unfold leadingCloses
    split <;> simp <;> omega

/-- Level of the current row: `level - leading` with natural subtraction. -/
def rowLevel (level lead : Nat) : Nat := level - lead

/-- Level after the row: `level + opens - closes` with natural subtraction. -/
def nextLevel (level opens closes : Nat) : Nat := level + opens - closes

theorem rowLevel_le (level lead : Nat) : rowLevel level lead ≤ level := by
  unfold rowLevel; omega

theorem rowLevel_add (level lead : Nat) (h : lead ≤ level) :
    rowLevel level lead + lead = level := by
  unfold rowLevel; omega

theorem rowLevel_zero_of_le (level lead : Nat) (h : level ≤ lead) : rowLevel level lead = 0 := by
  unfold rowLevel; omega

/-- The indentation in spaces is bounded by the level times the width. -/
theorem indent_le (level lead width : Nat) :
    rowLevel level lead * width ≤ level * width :=
  Nat.mul_le_mul_right _ (rowLevel_le level lead)

theorem nextLevel_le (level opens closes : Nat) : nextLevel level opens closes ≤ level + opens := by
  unfold nextLevel; omega

theorem nextLevel_account (level opens closes : Nat) :
    nextLevel level opens closes = 0 ∨ nextLevel level opens closes + closes = level + opens := by
  unfold nextLevel; omega

theorem nextLevel_exact (level opens closes : Nat) (h : closes ≤ level + opens) :
    nextLevel level opens closes + closes = level + opens := by
  unfold nextLevel; omega

/-- Level after a list of rows given as (opens, closes) pairs. -/
def runLevel : Nat → List (Nat × Nat) → Nat
  | l, [] => l
  | l, (o, c) :: rs => runLevel (nextLevel l o c) rs

def opensSum : List (Nat × Nat) → Nat
  | [] => 0
  | (o, _) :: rs => o + opensSum rs

theorem runLevel_le (rs : List (Nat × Nat)) : ∀ l, runLevel l rs ≤ l + opensSum rs := by
  induction rs with
  | nil => intro l; simp [runLevel, opensSum]
  | cons p rs ih =>
    intro l
    obtain ⟨o, c⟩ := p
    have h := ih (nextLevel l o c)
    have h2 := nextLevel_le l o c
    simp only [runLevel, opensSum]
    omega

/-- A row of only closers at level zero stays at zero. -/
theorem closers_at_zero (closes : Nat) : nextLevel 0 0 closes = 0 := by
  unfold nextLevel; omega

/-! ## 5. JSON layout over tokens -/

/-- Structural tokens and opaque lexemes (strings, numbers and literals are
    copied byte for byte by the Odin scanner, so only their identity matters). -/
inductive Tok where
  | opn (obj : Bool)
  | cls (obj : Bool)
  | comma
  | colon
  | lex (id : Nat)
  deriving DecidableEq, Repr

/-- Layout events: a token, a newline plus indentation level, or one space. -/
inductive Out where
  | tok (t : Tok)
  | nl (indent : Nat)
  | sp
  deriving DecidableEq, Repr

/-- Emission of one token at depth `d`; returns the events and the new depth.
    Closers saturate at depth zero. -/
def emitTok (d : Nat) : Tok → List Out × Nat
  | .opn o => ([.tok (.opn o)], d)
  | .cls c => ([.nl (d - 1), .tok (.cls c)], d - 1)
  | .comma => ([.tok .comma, .nl d], d)
  | .colon => ([.tok .colon, .sp], d)
  | .lex n => ([.tok (.lex n)], d)

def pendOf : Tok → Option Bool
  | .opn o => some o
  | _ => none

/-- Layout with a pending opener (`some o`): the newline after an opener is
    deferred until the next token shows whether the pair is empty. -/
def layout : Nat → Option Bool → List Tok → List Out
  | _, none, [] => []
  | d, some _, [] => [.nl (d + 1)]
  | d, none, t :: ts => (emitTok d t).1 ++ layout (emitTok d t).2 (pendOf t) ts
  | d, some o, t :: ts =>
    if t = .cls o then .tok t :: layout d none ts
    else .nl (d + 1) :: ((emitTok (d + 1) t).1 ++ layout (emitTok (d + 1) t).2 (pendOf t) ts)

/-- Removes layout whitespace, leaving the token sequence. -/
def eraseOut : List Out → List Tok
  | [] => []
  | .tok t :: os => t :: eraseOut os
  | .nl _ :: os => eraseOut os
  | .sp :: os => eraseOut os

theorem eraseOut_append (a b : List Out) : eraseOut (a ++ b) = eraseOut a ++ eraseOut b := by
  induction a with
  | nil => simp [eraseOut]
  | cons x xs ih => cases x <;> simp [eraseOut, ih]

theorem emitTok_erase (d : Nat) (t : Tok) : eraseOut (emitTok d t).1 = [t] := by
  cases t <;> simp [emitTok, eraseOut]

/-- Erasing layout whitespace recovers the exact token sequence, for every
    starting depth and pending state. -/
theorem erase_layout (ts : List Tok) :
    ∀ (d : Nat) (p : Option Bool), eraseOut (layout d p ts) = ts := by
  induction ts with
  | nil => intro d p; cases p <;> simp [layout, eraseOut]
  | cons t ts ih =>
    intro d p
    cases p with
    | none => simp [layout, eraseOut_append, emitTok_erase, ih]
    | some o =>
      by_cases h : t = Tok.cls o
      · simp [layout, h, eraseOut, ih]
      · simp [layout, h, eraseOut, eraseOut_append, emitTok_erase, ih]

/-- The document formatter at the model level. -/
def formatTokens (ts : List Tok) : List Out := layout 0 none ts

/-- Reformatting is formatting the tokens recovered from the layout. -/
def reformat (os : List Out) : List Out := formatTokens (eraseOut os)

/-- Formatting twice gives the same layout (the tokenization of formatted text
    is the erasure, by assumption of the byte scanner). -/
theorem format_stable (ts : List Tok) : reformat (formatTokens ts) = formatTokens ts := by
  unfold reformat formatTokens
  rw [erase_layout]

theorem layout_stable_any (ts : List Tok) (d : Nat) (p : Option Bool) :
    layout d p (eraseOut (layout d p ts)) = layout d p ts := by
  rw [erase_layout]

/-- Whitespace between tokens in the input never matters: two inputs with the
    same tokens lay out identically. -/
theorem layout_depends_on_tokens (a b : List Out) (h : eraseOut a = eraseOut b) :
    reformat a = reformat b := by
  unfold reformat
  rw [h]

/-- Concrete check from the acceptance matrix: `[{},[]]` becomes
    `[`, LF, 2 spaces, `{}`, `,`, LF, 2 spaces, `[]`, LF, `]`. -/
example :
    formatTokens [.opn false, .opn true, .cls true, .comma, .opn false, .cls false, .cls false] =
      [.tok (.opn false), .nl 1, .tok (.opn true), .tok (.cls true), .tok .comma, .nl 1,
       .tok (.opn false), .tok (.cls false), .nl 0, .tok (.cls false)] := by
  decide

/-- An empty pair is compact. -/
example : formatTokens [.opn true, .cls true] = [.tok (.opn true), .tok (.cls true)] := by
  decide

/-- A stray closer saturates at depth zero. -/
example : formatTokens [.cls false] = [.nl 0, .tok (.cls false)] := by
  decide

/-- The depth counter that decides the plain-trim fallback. -/
def depthStep (d : Nat) : Tok → Nat
  | .opn _ => d + 1
  | .cls _ => d - 1
  | .comma => d
  | .colon => d
  | .lex _ => d

def depthRun : Nat → List Tok → Nat
  | d, [] => d
  | d, t :: ts => depthRun (depthStep d t) ts

def opens : List Tok → Nat
  | [] => 0
  | .opn _ :: ts => opens ts + 1
  | .cls _ :: ts => opens ts
  | .comma :: ts => opens ts
  | .colon :: ts => opens ts
  | .lex _ :: ts => opens ts

def closes : List Tok → Nat
  | [] => 0
  | .opn _ :: ts => closes ts
  | .cls _ :: ts => closes ts + 1
  | .comma :: ts => closes ts
  | .colon :: ts => closes ts
  | .lex _ :: ts => closes ts

theorem depthRun_append (a b : List Tok) :
    ∀ d, depthRun d (a ++ b) = depthRun (depthRun d a) b := by
  induction a with
  | nil => intro d; rfl
  | cons t ts ih => intro d; simp [depthRun, ih]

theorem depthRun_bounds (ts : List Tok) :
    ∀ d, depthRun d ts ≤ d + opens ts ∧ d + opens ts ≤ depthRun d ts + closes ts := by
  induction ts with
  | nil => intro d; simp [depthRun, opens, closes]
  | cons t ts ih =>
    intro d
    cases t with
    | opn o =>
      have h := ih (d + 1)
      simp only [depthRun, depthStep, opens, closes]
      omega
    | cls c =>
      have h := ih (d - 1)
      simp only [depthRun, depthStep, opens, closes]
      omega
    | comma =>
      have h := ih d
      simp only [depthRun, depthStep, opens, closes]
      omega
    | colon =>
      have h := ih d
      simp only [depthRun, depthStep, opens, closes]
      omega
    | lex n =>
      have h := ih d
      simp only [depthRun, depthStep, opens, closes]
      omega

/-- Nonzero final depth selects the fallback whenever openers outnumber closers. -/
theorem unbalanced_falls_back (ts : List Tok) (h : closes ts < opens ts) :
    depthRun 0 ts ≠ 0 := by
  have b := (depthRun_bounds ts 0).2
  omega

/-- If the final depth is zero (no fallback), every opener has a closer. -/
theorem no_fallback_closes_cover (ts : List Tok) (h : depthRun 0 ts = 0) :
    opens ts ≤ closes ts := by
  have b := (depthRun_bounds ts 0).2
  omega

end EmakiFormat
