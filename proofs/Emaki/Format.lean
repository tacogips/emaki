/-
  Emaki/Format.lean: Formal specification of Emaki syntax formatting:
  document validity preservation, indentation normalization, and formatter idempotency.
-/

import Emaki.Doc

namespace Emaki.Format

open Emaki.Doc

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

/-- Concrete formatter idempotency: trimming trailing whitespace twice equals trimming once. -/
theorem trimTrailingWs_idempotent (line : List Char) :
    trimTrailingWs (trimTrailingWs line) = trimTrailingWs line := by
  unfold trimTrailingWs
  rw [List.reverse_reverse, dropWhile_idempotent]

/-- Extract non-horizontal-whitespace characters from a line. -/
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

/-- Semantic preservation: `trimTrailingWs` never drops or reorders any non-whitespace character. -/
theorem trimTrailingWs_preserves_nonWs (line : List Char) :
    nonWsChars (trimTrailingWs line) = nonWsChars line := by
  unfold nonWsChars trimTrailingWs
  rw [List.filter_reverse, filter_dropWhile_eq, ← List.filter_reverse, List.reverse_reverse]

/-- A pure document formatter maps a document to a formatted document. -/
structure Formatter where
  name   : String
  format : List Char → List Char

/-- Semantic preservation contract for syntax-aware formatters:
    a formatter preserves the parsed AST/token stream on every valid input,
    and returns the input unchanged on invalid input. -/
def Formatter.PreservesSemantics {AST : Type} (parse : List Char → Option AST) (f : Formatter) : Prop :=
  ∀ doc,
    match parse doc with
    | some ast => parse (f.format doc) = some ast
    | none     => f.format doc = doc

/-- A formatter is idempotent if formatting twice equals formatting once. -/
def Formatter.IsIdempotent (f : Formatter) : Prop :=
  ∀ doc, f.format (f.format doc) = f.format doc

/-- Every formatted document still has at least 1 line (`Emaki.Doc.lineCount_pos`). -/
theorem format_preserves_lineCount_pos (f : Formatter) (doc : List Char) :
    0 < lineCount (f.format doc) :=
  lineCount_pos (f.format doc)

/-- Formatting preserves clamped cursor validity. -/
theorem format_selection_clamp_wf (f : Formatter) (doc : List Char) (sel : Selection) :
    (sel.clamp (f.format doc).length).Wf (f.format doc).length :=
  Selection.clamp_wf sel (f.format doc).length

/-- Identity formatter (plaintext fallback) is trivially idempotent. -/
def identityFormatter : Formatter :=
  { name := "plaintext", format := id }

theorem identityFormatter_idempotent : identityFormatter.IsIdempotent := by
  intro doc; rfl

end Emaki.Format
