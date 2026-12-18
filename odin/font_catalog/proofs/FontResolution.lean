-- Keys represent equivalence classes after parsing and lowercase conversion.
-- The value is the first canonical spelling's one-based source position.
namespace FontResolution

abbrev Catalog := List Nat
abbrev Answer := Option Nat  -- none continues, some 0 stops at system

def lookup (k : Nat) : Catalog → Nat → Answer
  | [], _ => none
  | h :: t, i => if h = k then some i else lookup k t (i + 1)

def first {α : Type} (probe : α → Answer) : List α → Answer
  | [] => none
  | h :: t => match probe h with
    | none => first probe t
    | some i => some i

inductive Token where
  | system
  | named (key : Nat)
  | generic (order : List Nat)
  | sf (key : Nat)

def classify (c : Catalog) : Token → Answer
  | .system => some 0
  | .named k => lookup k c 1
  | .generic ks => first (fun k => lookup k c 1) ks
  | .sf k => some ((lookup k c 1).getD 0)

def resolve (c : Catalog) (ts : List Token) : Nat :=
  (first (classify c) ts).getD 0

theorem canonical (k : Nat) (xs ys : Catalog) (absent : k ∉ xs) (i : Nat) :
    lookup k (xs ++ k :: ys) i = some (i + xs.length) := by
  induction xs generalizing i with
  | nil => simp [lookup]
  | cons h t ih =>
    have ne : h ≠ k := fun eq => absent (by simp [eq])
    have nt : k ∉ t := fun mem => absent (List.mem_cons_of_mem h mem)
    simp only [List.cons_append, lookup, ite_eq_right ne, List.length_cons, ih nt]
    rw [show i + 1 + t.length = i + (t.length + 1) by omega]

theorem ordered {α : Type} (p : α → Answer) (xs ys : List α)
    (miss : ∀ x ∈ xs, p x = none) :
    first p (xs ++ ys) = first p ys := by
  induction xs with
  | nil => rfl
  | cons h t ih =>
    have headMiss := miss h (by simp)
    have tailMiss : ∀ x ∈ t, p x = none :=
      fun x hx => miss x (List.mem_cons_of_mem h hx)
    simp [first, headMiss, ih tailMiss]

theorem earliest {α : Type} (p : α → Answer) (xs ys : List α) (x : α) (i : Nat)
    (miss : ∀ a ∈ xs, p a = none) (hit : p x = some i) :
    first p (xs ++ x :: ys) = some i := by
  rw [ordered p xs (x :: ys) miss]
  simp [first, hit]

theorem genericOrder (c xs ys : List Nat) (k i : Nat)
    (miss : ∀ a ∈ xs, lookup a c 1 = none) (hit : lookup k c 1 = some i) :
    classify c (.generic (xs ++ k :: ys)) = some i :=
  earliest (fun a => lookup a c 1) xs ys k i miss hit

theorem candidateOrder (c : Catalog) (xs ys : List Token) (x : Token) (i : Nat)
    (miss : ∀ a ∈ xs, classify c a = none) (hit : classify c x = some i) :
    resolve c (xs ++ x :: ys) = i := by
  unfold resolve
  rw [earliest (classify c) xs ys x i miss hit]
  rfl

theorem systemStops (c : Catalog) (xs ys : List Token)
    (miss : ∀ a ∈ xs, classify c a = none) :
    resolve c (xs ++ .system :: ys) = 0 :=
  candidateOrder c xs ys .system 0 miss rfl

theorem exhausted (c : Catalog) (xs : List Token)
    (miss : ∀ a ∈ xs, classify c a = none) : resolve c xs = 0 := by
  have h := ordered (classify c) xs [] miss
  rw [List.append_nil] at h
  unfold resolve
  rw [h]
  rfl

-- Fixture key dictionary and exact CSS inputs are in design.md.
def mono : Token := .generic [2, 1, 3, 4, 5, 6, 7]
def sans : Token := .generic [8, 9, 10, 11]
def serif : Token := .generic [12, 13, 14, 15]

def vectors : List Nat := [
  resolve [1] [.system, .named 1],
  resolve [1] [.named 99, .named 1],
  resolve [1] [mono],
  resolve [1, 2] [mono],
  resolve [10, 9] [sans],
  resolve [14, 12] [serif],
  resolve [16] [mono, .named 16],
  resolve [1, 1] [.named 1],
  resolve [1] [.sf 17, .named 1],
  resolve [1, 17] [.sf 17, .named 1],
  resolve [1] [.named 99],
  resolve [1] [.named 1, .system],
  resolve [] [],
  resolve [1] [.named 99, .system, .named 1]
]

theorem differential : vectors = [0, 1, 1, 2, 2, 2, 1, 1, 0, 2, 0, 1, 0, 0] := by
  rfl

end FontResolution

def main : IO Unit := IO.println (reprStr FontResolution.vectors)
