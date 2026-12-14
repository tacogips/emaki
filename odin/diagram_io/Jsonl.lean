/-
  Jsonl.lean: exact models of the line and record bookkeeping and of the string escape codec
  behind `odin/diagram_io` (jsonl.odin: `parse_into`, `first_invalid_utf8`; value.odin:
  `parse_escape`; encode.odin: `print_string`, `emit_record`).

  Scope. Every statement is about unbounded `Nat` and `List` values, written as executable
  definitions that follow the Odin control flow:

    1. `nonblank`: enumerating physical rows and skipping blank ones yields strictly increasing
       one-based line numbers equal to the original positions, and nothing else.
    2. `scan`: the header/queue state machine. On success there is exactly one header, every other
       row is queued once in encounter order; a second header is reported at its own row; the
       missing-header sentinel appears exactly when no row is a header.
    3. `foldl_step`: appending queued rows kind by kind equals the inline prefix followed by the
       stable filter of the source order.
    4. `encodeScalar` / `decodeScalar`: decoding an encoded scalar followed by any suffix consumes
       exactly the encoding and returns the scalar and the suffix; lifted to lists; an encoded
       body never contains a raw LF or CR, so framing records with one LF per record is exact.
    5. `hiSur` / `loSur`: the UTF-16 split of a supplementary scalar lies in the two legal ranges
       and recombines to the original.

  NOT covered here (tested natively and differentially): UTF-8 byte encoding of scalars (the
  model treats a raw scalar as one unit), serde_json grammar, number syntax and spelling,
  floating point, allocation and ownership, sorting of records, depth limits.

  No `sorry`, no `axiom`, no admits.
-/

namespace Emaki.DiagramIo

/-! ## 1. Physical rows and blank skipping -/

/-- Line numbers (starting at `n`) of the rows that are not blank. `true` marks a blank row. -/
def nonblank : Nat → List Bool → List Nat
  | _, [] => []
  | n, b :: bs => if b = true then nonblank (n + 1) bs else n :: nonblank (n + 1) bs

theorem nonblank_cons_blank (n : Nat) (bs : List Bool) :
    nonblank n (true :: bs) = nonblank (n + 1) bs := by
  simp [nonblank]

theorem nonblank_cons_text (n : Nat) (bs : List Bool) :
    nonblank n (false :: bs) = n :: nonblank (n + 1) bs := by
  simp [nonblank]

/-- Every reported line number is at least the starting number. -/
theorem nonblank_ge : ∀ (rows : List Bool) (n x : Nat), x ∈ nonblank n rows → n ≤ x
  | [], n, x, h => by simp [nonblank] at h
  | true :: bs, n, x, h => by
      rw [nonblank_cons_blank] at h
      have := nonblank_ge bs (n + 1) x h
      omega
  | false :: bs, n, x, h => by
      rw [nonblank_cons_text, List.mem_cons] at h
      rcases h with h | h
      · omega
      · have := nonblank_ge bs (n + 1) x h
        omega

/-- The reported line numbers are strictly increasing. -/
theorem nonblank_sorted : ∀ (rows : List Bool) (n : Nat), List.Pairwise (· < ·) (nonblank n rows)
  | [], n => by simp [nonblank]
  | true :: bs, n => by
      rw [nonblank_cons_blank]
      exact nonblank_sorted bs (n + 1)
  | false :: bs, n => by
      rw [nonblank_cons_text, List.pairwise_cons]
      exact ⟨fun x hx => Nat.lt_of_succ_le (nonblank_ge bs (n + 1) x hx), nonblank_sorted bs (n + 1)⟩

/-- Soundness: a reported number is its row's original position and that row is not blank. -/
theorem nonblank_sound : ∀ (rows : List Bool) (n x : Nat), x ∈ nonblank n rows →
    ∃ i, x = n + i ∧ rows[i]? = some false
  | [], n, x, h => by simp [nonblank] at h
  | true :: bs, n, x, h => by
      rw [nonblank_cons_blank] at h
      obtain ⟨i, hi, hr⟩ := nonblank_sound bs (n + 1) x h
      exact ⟨i + 1, by omega, by simpa using hr⟩
  | false :: bs, n, x, h => by
      rw [nonblank_cons_text, List.mem_cons] at h
      rcases h with h | h
      · exact ⟨0, by omega, by simp⟩
      · obtain ⟨i, hi, hr⟩ := nonblank_sound bs (n + 1) x h
        exact ⟨i + 1, by omega, by simpa using hr⟩

/-- Completeness: every non-blank row is reported at its original position. -/
theorem nonblank_complete : ∀ (rows : List Bool) (n i x : Nat), x = n + i → rows[i]? = some false →
    x ∈ nonblank n rows
  | [], n, i, x, _, h => by simp at h
  | true :: bs, n, 0, x, _, h => by simp at h
  | true :: bs, n, i + 1, x, hx, h => by
      rw [nonblank_cons_blank]
      exact nonblank_complete bs (n + 1) i x (by omega) (by simpa using h)
  | false :: bs, n, 0, x, hx, h => by
      rw [nonblank_cons_text, List.mem_cons]
      exact Or.inl (by omega)
  | false :: bs, n, i + 1, x, hx, h => by
      rw [nonblank_cons_text, List.mem_cons]
      exact Or.inr (nonblank_complete bs (n + 1) i x (by omega) (by simpa using h))

/-- Number of blank rows. -/
def blanks : List Bool → Nat
  | [] => 0
  | b :: bs => (if b = true then 1 else 0) + blanks bs

/-- Prefix accounting: every row is either skipped as blank or reported once. -/
theorem nonblank_count : ∀ (rows : List Bool) (n : Nat),
    (nonblank n rows).length + blanks rows = rows.length
  | [], n => by simp [nonblank, blanks]
  | true :: bs, n => by
      have ih := nonblank_count bs (n + 1)
      rw [nonblank_cons_blank]
      simp [blanks]
      omega
  | false :: bs, n => by
      have ih := nonblank_count bs (n + 1)
      rw [nonblank_cons_text]
      simp [blanks]
      omega

/-! ## 2. Header and queue scan -/

/-- Kind of a non-blank object row: the document header or any other record (its tag stands for
style, scene, el, conn or an unknown kind). -/
inductive Kind where
  | doc
  | other (tag : Nat)

structure Row where
  line : Nat
  kind : Kind

inductive Outcome where
  | ok (header : Nat) (queue : List (Nat × Nat))
  | dup (line : Nat)
  | missing

/-- The Odin loop in `parse_into`: `(header so far, queue so far, remaining rows)`. -/
def scan : Option Nat → List (Nat × Nat) → List Row → Outcome
  | none, _, [] => Outcome.missing
  | some h, q, [] => Outcome.ok h q
  | none, q, ⟨l, Kind.doc⟩ :: rest => scan (some l) q rest
  | some _, _, ⟨l, Kind.doc⟩ :: _ => Outcome.dup l
  | h, q, ⟨l, Kind.other t⟩ :: rest => scan h (q ++ [(l, t)]) rest

/-- Lines of the header rows, in source order. -/
def docLines : List Row → List Nat
  | [] => []
  | ⟨l, Kind.doc⟩ :: rest => l :: docLines rest
  | ⟨_, Kind.other _⟩ :: rest => docLines rest

/-- Queue entries of the other rows, in source order. -/
def otherEntries : List Row → List (Nat × Nat)
  | [] => []
  | ⟨_, Kind.doc⟩ :: rest => otherEntries rest
  | ⟨l, Kind.other t⟩ :: rest => (l, t) :: otherEntries rest

/-- Every row is a header or a queue entry, never both. -/
theorem classify_count : ∀ rows : List Row,
    (docLines rows).length + (otherEntries rows).length = rows.length
  | [] => by simp [docLines, otherEntries]
  | ⟨l, Kind.doc⟩ :: rest => by
      have ih := classify_count rest
      simp only [docLines, otherEntries, List.length_cons]
      omega
  | ⟨l, Kind.other t⟩ :: rest => by
      have ih := classify_count rest
      simp only [docLines, otherEntries, List.length_cons]
      omega

/-- Success: exactly one header (so it is unique) and the queue holds all other rows in order. -/
theorem scan_ok : ∀ (rows : List Row) (h0 : Option Nat) (q0 : List (Nat × Nat)) (h : Nat)
    (q : List (Nat × Nat)), scan h0 q0 rows = Outcome.ok h q →
    h0.toList ++ docLines rows = [h] ∧ q = q0 ++ otherEntries rows
  | [], none, q0, h, q, e => by simp [scan] at e
  | [], some h1, q0, h, q, e => by
      simp only [scan, Outcome.ok.injEq] at e
      obtain ⟨e1, e2⟩ := e
      subst e1
      subst e2
      simp [docLines, otherEntries]
  | ⟨l, Kind.doc⟩ :: rest, none, q0, h, q, e => by
      have ih := scan_ok rest (some l) q0 h q (by simpa [scan] using e)
      simpa [docLines, otherEntries] using ih
  | ⟨l, Kind.doc⟩ :: rest, some a, q0, h, q, e => by simp [scan] at e
  | ⟨l, Kind.other t⟩ :: rest, h0, q0, h, q, e => by
      have ih := scan_ok rest h0 (q0 ++ [(l, t)]) h q (by simpa [scan] using e)
      simpa [docLines, otherEntries, List.append_assoc] using ih

/-- From the empty state: the only header is `h`, and the queue is exactly the other rows. -/
theorem scan_ok_initial (rows : List Row) (h : Nat) (q : List (Nat × Nat))
    (e : scan none [] rows = Outcome.ok h q) :
    docLines rows = [h] ∧ q = otherEntries rows := by
  have := scan_ok rows none [] h q e
  simpa using this

/-- A second header is reported at its own row: it is the second element of the header rows. -/
theorem scan_dup : ∀ (rows : List Row) (h0 : Option Nat) (q0 : List (Nat × Nat)) (l : Nat),
    scan h0 q0 rows = Outcome.dup l →
    ∃ a rest, h0.toList ++ docLines rows = a :: l :: rest
  | [], none, q0, l, e => by simp [scan] at e
  | [], some h1, q0, l, e => by simp [scan] at e
  | ⟨m, Kind.doc⟩ :: rest, none, q0, l, e => by
      obtain ⟨a, r, hr⟩ := scan_dup rest (some m) q0 l (by simpa [scan] using e)
      exact ⟨a, r, by simpa [docLines] using hr⟩
  | ⟨m, Kind.doc⟩ :: rest, some a, q0, l, e => by
      simp only [scan, Outcome.dup.injEq] at e
      subst e
      exact ⟨a, docLines rest, by simp [docLines]⟩
  | ⟨m, Kind.other t⟩ :: rest, h0, q0, l, e => by
      obtain ⟨a, r, hr⟩ := scan_dup rest h0 (q0 ++ [(m, t)]) l (by simpa [scan] using e)
      exact ⟨a, r, by simpa [docLines] using hr⟩

/-- The missing-header sentinel appears exactly when no row is a header. -/
theorem scan_missing_of_no_doc : ∀ (rows : List Row) (q0 : List (Nat × Nat)),
    docLines rows = [] → scan none q0 rows = Outcome.missing
  | [], q0, _ => by simp [scan]
  | ⟨l, Kind.doc⟩ :: rest, q0, h => by simp [docLines] at h
  | ⟨l, Kind.other t⟩ :: rest, q0, h => by
      have h' : docLines rest = [] := by simpa [docLines] using h
      simpa [scan] using scan_missing_of_no_doc rest (q0 ++ [(l, t)]) h'

theorem no_doc_of_scan_missing : ∀ (rows : List Row) (h0 : Option Nat) (q0 : List (Nat × Nat)),
    scan h0 q0 rows = Outcome.missing → h0 = none ∧ docLines rows = []
  | [], none, q0, e => by simp [docLines]
  | [], some h1, q0, e => by simp [scan] at e
  | ⟨l, Kind.doc⟩ :: rest, none, q0, e => by
      have ih := no_doc_of_scan_missing rest (some l) q0 (by simpa [scan] using e)
      simp at ih
  | ⟨l, Kind.doc⟩ :: rest, some a, q0, e => by simp [scan] at e
  | ⟨l, Kind.other t⟩ :: rest, h0, q0, e => by
      have ih := no_doc_of_scan_missing rest h0 (q0 ++ [(l, t)]) (by simpa [scan] using e)
      simpa [docLines] using ih

/-! ## 3. Per-kind append -/

/-- Append the entry's payload when its tag is `tag` (one step of the per-kind append loops). -/
def step {α : Type} (tag : Nat) (acc : List α) (e : Nat × α) : List α :=
  if e.1 = tag then acc ++ [e.2] else acc

/-- Appending in source order equals the inline prefix followed by the stable filter. -/
theorem foldl_step {α : Type} (tag : Nat) : ∀ (q : List (Nat × α)) (acc : List α),
    q.foldl (step tag) acc = acc ++ (q.filter (fun e => e.1 = tag)).map (fun e => e.2)
  | [], acc => by simp
  | e :: rest, acc => by
      by_cases h : e.1 = tag
      · simp [List.foldl_cons, step, h, foldl_step tag rest]
      · simp [List.foldl_cons, step, h, foldl_step tag rest]

/-! ## 4. String escapes -/

/-- Lower-case hexadecimal digit of `0 ≤ n < 16`, as an ASCII code. -/
def hexDigit (n : Nat) : Nat := if n < 10 then 48 + n else 87 + n

/-- Value of an ASCII hexadecimal digit (either case). -/
def unhex (d : Nat) : Option Nat :=
  if 48 ≤ d ∧ d ≤ 57 then some (d - 48)
  else if 97 ≤ d ∧ d ≤ 102 then some (d - 87)
  else if 65 ≤ d ∧ d ≤ 70 then some (d - 55)
  else none

/-- `print_string` for one scalar (a raw scalar is one unit; UTF-8 is not modelled). -/
def encodeScalar (c : Nat) : List Nat :=
  if c = 34 then [92, 34]
  else if c = 92 then [92, 92]
  else if c = 8 then [92, 98]
  else if c = 12 then [92, 102]
  else if c = 10 then [92, 110]
  else if c = 13 then [92, 114]
  else if c = 9 then [92, 116]
  else if c < 32 then [92, 117, 48, 48, hexDigit (c / 16), hexDigit (c % 16)]
  else [c]

/-- The four hex digits of a `\u` escape. -/
def decodeHex4 : List Nat → Option (Nat × List Nat)
  | a :: b :: c :: d :: r =>
    match unhex a, unhex b, unhex c, unhex d with
    | some x, some y, some z, some w => some (((x * 16 + y) * 16 + z) * 16 + w, r)
    | _, _, _, _ => none
  | _ => none

/-- `parse_escape` plus the plain-character case of `parse_string`, for one scalar (surrogate
pairs are handled by `decodePair` below). -/
def decodeScalar : List Nat → Option (Nat × List Nat)
  | [] => none
  | c :: r =>
    if c = 92 then
      match r with
      | [] => none
      | e :: r2 =>
        if e = 34 then some (34, r2)
        else if e = 92 then some (92, r2)
        else if e = 47 then some (47, r2)
        else if e = 98 then some (8, r2)
        else if e = 102 then some (12, r2)
        else if e = 110 then some (10, r2)
        else if e = 114 then some (13, r2)
        else if e = 116 then some (9, r2)
        else if e = 117 then decodeHex4 r2
        else none
    else if c = 34 ∨ c < 32 then none
    else some (c, r)

/-- Decoding an encoded scalar followed by any suffix consumes exactly the encoding. -/
theorem decode_encode (c : Nat) (r : List Nat) :
    decodeScalar (encodeScalar c ++ r) = some (c, r) := by
  by_cases h32 : c < 32
  · have cases32 : c = 0 ∨ c = 1 ∨ c = 2 ∨ c = 3 ∨ c = 4 ∨ c = 5 ∨ c = 6 ∨ c = 7 ∨ c = 8 ∨ c = 9 ∨ c = 10 ∨ c = 11 ∨ c = 12 ∨ c = 13 ∨ c = 14 ∨ c = 15 ∨ c = 16 ∨ c = 17 ∨ c = 18 ∨ c = 19 ∨ c = 20 ∨ c = 21 ∨ c = 22 ∨ c = 23 ∨ c = 24 ∨ c = 25 ∨ c = 26 ∨ c = 27 ∨ c = 28 ∨ c = 29 ∨ c = 30 ∨ c = 31 := by omega
    rcases cases32 with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;> rfl
  · by_cases h34 : c = 34
    · subst h34
      simp [encodeScalar, decodeScalar]
    · by_cases h92 : c = 92
      · subst h92
        simp [encodeScalar, decodeScalar]
      · have n8 : ¬ c = 8 := by omega
        have n9 : ¬ c = 9 := by omega
        have n10 : ¬ c = 10 := by omega
        have n12 : ¬ c = 12 := by omega
        have n13 : ¬ c = 13 := by omega
        simp [encodeScalar, decodeScalar, h32, h34, h92, n8, n9, n10, n12, n13]

/-- The encoding of a list of scalars. -/
def encodeString : List Nat → List Nat
  | [] => []
  | c :: cs => encodeScalar c ++ encodeString cs

/-- Read exactly `n` scalars. -/
def decodeN : Nat → List Nat → Option (List Nat × List Nat)
  | 0, l => some ([], l)
  | n + 1, l =>
    match decodeScalar l with
    | none => none
    | some (c, r) =>
      match decodeN n r with
      | none => none
      | some (cs, r') => some (c :: cs, r')

/-- Lifted to lists: the decoder returns the contents and exactly the untouched suffix. -/
theorem decodeN_encode : ∀ (cs r : List Nat),
    decodeN cs.length (encodeString cs ++ r) = some (cs, r)
  | [], r => by simp [decodeN, encodeString]
  | c :: cs, r => by
      have ih := decodeN_encode cs r
      simp only [List.length_cons, encodeString, List.append_assoc, decodeN]
      rw [decode_encode c (encodeString cs ++ r)]
      simp [ih]

theorem hexDigit_ge (n : Nat) : 48 ≤ hexDigit n := by
  unfold hexDigit
  split <;> omega

/-- An encoded scalar never contains a raw LF or CR. -/
theorem encodeScalar_no_newline (c : Nat) : ∀ x ∈ encodeScalar c, x ≠ 10 ∧ x ≠ 13 := by
  intro x hx
  have h1 := hexDigit_ge (c / 16)
  have h2 := hexDigit_ge (c % 16)
  unfold encodeScalar at hx
  repeat' split at hx
  all_goals simp at hx <;> omega

/-- Hence neither does an encoded body. -/
theorem encodeString_no_newline : ∀ cs : List Nat, ∀ x ∈ encodeString cs, x ≠ 10 ∧ x ≠ 13
  | [] => by simp [encodeString]
  | c :: cs => by
      intro x hx
      simp only [encodeString, List.mem_append] at hx
      rcases hx with hx | hx
      · exact encodeScalar_no_newline c x hx
      · exact encodeString_no_newline cs x hx

/-- One record line: the body followed by the line feed. -/
def frame (body : List Nat) : List Nat := body ++ [10]

def framed : List (List Nat) → List Nat
  | [] => []
  | b :: bs => frame b ++ framed bs

def lfCount : List Nat → Nat
  | [] => 0
  | x :: xs => (if x = 10 then 1 else 0) + lfCount xs

theorem lfCount_append : ∀ (a b : List Nat), lfCount (a ++ b) = lfCount a + lfCount b
  | [], b => by simp [lfCount]
  | x :: xs, b => by
      have ih := lfCount_append xs b
      simp only [List.cons_append, lfCount, ih]
      exact (Nat.add_assoc _ _ _).symm

theorem lfCount_no_lf : ∀ (b : List Nat), (∀ x ∈ b, x ≠ 10) → lfCount b = 0
  | [], _ => by simp [lfCount]
  | x :: xs, h => by
      have hx : x ≠ 10 := h x (by simp)
      have ih := lfCount_no_lf xs (fun y hy => h y (by simp [hy]))
      simp [lfCount, hx, ih]

/-- Given newline-free bodies there is exactly one LF per record (and the text ends with one). -/
theorem lfCount_framed : ∀ bodies : List (List Nat), (∀ b ∈ bodies, ∀ x ∈ b, x ≠ 10) →
    lfCount (framed bodies) = bodies.length
  | [], _ => by simp [framed, lfCount]
  | b :: bs, h => by
      have hb : lfCount b = 0 := lfCount_no_lf b (h b (by simp))
      have ih := lfCount_framed bs (fun y hy => h y (by simp [hy]))
      simp only [framed, frame, List.append_assoc, lfCount_append, List.length_cons]
      simp [lfCount, hb, ih]
      omega

/-- The encoded string body of a document field is a valid record body: no LF, so a framed
record is exactly one line. -/
theorem encoded_bodies_one_line (cs : List Nat) : lfCount (frame (encodeString cs)) = 1 := by
  have hb : lfCount (encodeString cs) = 0 :=
    lfCount_no_lf _ (fun x hx => (encodeString_no_newline cs x hx).1)
  simp [frame, lfCount_append, hb, lfCount]

/-! ## 5. UTF-16 surrogate pairs -/

def hiSur (c : Nat) : Nat := 0xD800 + (c - 0x10000) / 1024
def loSur (c : Nat) : Nat := 0xDC00 + (c - 0x10000) % 1024
def combine (hi lo : Nat) : Nat := (hi - 0xD800) * 1024 + (lo - 0xDC00) + 0x10000

/-- `parse_escape`: a high surrogate must be followed by a low one, and they combine. -/
def decodePair (hi lo : Nat) : Option Nat :=
  if 0xD800 ≤ hi ∧ hi ≤ 0xDBFF ∧ 0xDC00 ≤ lo ∧ lo ≤ 0xDFFF then some (combine hi lo) else none

theorem hiSur_range (c : Nat) (h1 : 0x10000 ≤ c) (h2 : c ≤ 0x10FFFF) :
    0xD800 ≤ hiSur c ∧ hiSur c ≤ 0xDBFF := by
  unfold hiSur
  omega

theorem loSur_range (c : Nat) (_h1 : 0x10000 ≤ c) (_h2 : c ≤ 0x10FFFF) :
    0xDC00 ≤ loSur c ∧ loSur c ≤ 0xDFFF := by
  unfold loSur
  omega

theorem combine_split (c : Nat) (h1 : 0x10000 ≤ c) (h2 : c ≤ 0x10FFFF) :
    combine (hiSur c) (loSur c) = c := by
  unfold combine hiSur loSur
  omega

/-- A supplementary scalar split into the two legal ranges recombines to itself. -/
theorem decodePair_split (c : Nat) (h1 : 0x10000 ≤ c) (h2 : c ≤ 0x10FFFF) :
    decodePair (hiSur c) (loSur c) = some c := by
  have a := hiSur_range c h1 h2
  have b := loSur_range c h1 h2
  have e := combine_split c h1 h2
  simp [decodePair, a.1, a.2, b.1, b.2, e]

/-- A lone high surrogate, a lone low surrogate or a reversed pair is rejected. -/
theorem decodePair_rejects_reversed (hi lo : Nat) (h : ¬ (0xDC00 ≤ lo ∧ lo ≤ 0xDFFF)) :
    decodePair hi lo = none := by
  unfold decodePair
  rw [ite_eq_right]
  omega

end Emaki.DiagramIo
