/- Abstract terminal contracts. Lists of scalars give valid splice boundaries.
   Pixel intervals are half-open, after device rounding. Native input, shaping
   and host ownership require separate production replay. -/
namespace Parity

def splice (doc : List Char) (start stop : Nat) (inserted : List Char) :=
  doc.take start ++ inserted ++ doc.drop stop

theorem reconstruct (protectedText pre old next post : List Char) :
    splice (protectedText ++ pre ++ old ++ post) (protectedText ++ pre).length
      (protectedText ++ pre ++ old).length next = protectedText ++ pre ++ next ++ post := by
  generalize protectedText ++ pre = front
  simp only [splice, List.append_assoc]
  simp

theorem safeSplit (n p s : Nat) (hp : p ≤ n) (hs : s ≤ n - p) :
    p ≤ n - s ∧ p + s ≤ n := by omega

theorem twoRevisions (rev cap : Nat) (h : 2 ≤ cap) :
    rev + 1 + 1 ≤ cap ↔ rev ≤ cap - 2 := by omega

structure Ticket where
  generation : Nat
  revision : Nat
  deriving DecidableEq

def consume (live : Option Ticket) (t : Ticket) :=
  if live = some t then none else live

theorem singleUse (live : Option Ticket) (t : Ticket) :
    consume live t ≠ some t := by
  unfold consume
  split <;> simp_all

theorem restore (saved limit : Nat) :
    min saved limit ≤ limit ∧ (saved ≤ limit → min saved limit = saved) := by omega

theorem rebase (a b origin width x : Nat) :
    (x < width ∧ a - origin ≤ x ∧ x < b - origin) ↔
      (origin ≤ origin + x ∧ origin + x < origin + width ∧
       a ≤ origin + x ∧ origin + x < b) := by omega

theorem partition (l mid r x : Nat) (hl : l ≤ mid) (hr : mid ≤ r) :
    ((l ≤ x ∧ x < r) ↔ ((l ≤ x ∧ x < mid) ∨ (mid ≤ x ∧ x < r))) ∧
    ¬ ((l ≤ x ∧ x < mid) ∧ (mid ≤ x ∧ x < r)) := by omega

-- Glyphs carry their already classified UTF-8 byte width and cell advance.
inductive Atom where
  | tab
  | replacement
  | glyph (bytes cells : Nat)

def advance (column : Nat) : Atom → Nat × Nat
  | .tab => (4 - column % 4, 4 - column % 4)
  | .replacement => (3, 1)
  | .glyph b w => (b, w)

def expand (column : Nat) : List Atom → List Unit
  | [] => []
  | x :: xs => List.replicate (advance column x).1 () ++
      expand (column + (advance column x).2) xs

def count (s : Nat × Nat) (x : Atom) : Nat × Nat :=
  let a := advance s.2 x
  (s.1 + a.1, s.2 + a.2)

theorem countExact (xs : List Atom) (b c : Nat) :
    (xs.foldl count (b,c)).1 = b + (expand c xs).length := by
  induction xs generalizing b c with
  | nil => simp [expand]
  | cons x xs ih =>
    simp only [List.foldl_cons, count, ih, expand, List.length_append, List.length_replicate]
    omega

theorem fourSegments (prompt left inserted right : List Atom) :
    (right.foldl count (inserted.foldl count (left.foldl count
      (prompt.foldl count (0,0))))).1 =
    (expand 0 (prompt ++ left ++ inserted ++ right)).length := by
  simpa only [List.foldl_append, Nat.zero_add] using
    countExact (prompt ++ left ++ inserted ++ right) 0 0

end Parity

namespace Parity

def shared : List Char → List Char → List Char
  | x :: xs, y :: ys => if x = y then x :: shared xs ys else []
  | _, _ => []

theorem sharedLeft (a b : List Char) : shared a b ++ a.drop (shared a b).length = a := by
  induction a generalizing b with
  | nil => simp [shared]
  | cons x xs ih =>
    cases b with
    | nil => simp [shared]
    | cons y ys =>
      by_cases h : x = y
      · subst y
        simp [shared, ih]
      · simp [shared, h]

theorem symmetric (a b : List Char) : shared a b = shared b a := by
  induction a generalizing b with
  | nil => cases b <;> simp [shared]
  | cons x xs ih =>
    cases b with
    | nil => simp [shared]
    | cons y ys =>
      by_cases h : x = y
      · subst y
        simp only [shared, ↓reduceIte, ih ys]
      · simp [shared, h, Ne.symm h]

def bytes (s : List Char) := (String.ofList s).utf8ByteSize

def vectors : IO Unit := do
  let parts := ["", "a", "é", "ê", "日", "本", "😀", "😁", "́"]
  let words := parts.flatMap fun a => parts.map fun b => a ++ b
  for (a,i) in words.zipIdx do
    for (b,j) in words.zipIdx do
      let pre := shared a.toList b.toList
      let post := shared (a.toList.drop pre.length).reverse (b.toList.drop pre.length).reverse
      IO.println s!"splice {i} {j} {bytes pre} {a.utf8ByteSize - bytes post} {b.utf8ByteSize - bytes post}"

end Parity
