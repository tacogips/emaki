namespace Machine

def issue (s : UInt64) : UInt64 := s + 1
def matchesToken (s token : UInt64) : Bool := s == token

theorem issued_current (s : UInt64) : matchesToken (issue s) (issue s) = true := by
  simp [matchesToken]

theorem previous_stale (s : UInt64) : matchesToken (issue s) s = false := by
  unfold matchesToken issue
  simp

theorem wraps : issue 18446744073709551615 = 0 := by decide

inductive Storage (α : Type) where
  | empty
  | single (a : α)
  | pair (a b : α)
  | spill (a b c : α) (tail : List α)

variable {α : Type}

def contents : Storage α → List α
  | .empty => []
  | .single a => [a]
  | .pair a b => [a, b]
  | .spill a b c tail => a :: b :: c :: tail

def pack : List α → Storage α
  | [] => .empty
  | [a] => .single a
  | [a,b] => .pair a b
  | a :: b :: c :: tail => .spill a b c tail

def inlineOnly : Storage α → Bool
  | .spill .. => false
  | _ => true

theorem storage_boundary (s : Storage α) :
    inlineOnly s = true ↔ (contents s).length ≤ 2 := by
  cases s <;> simp [inlineOnly, contents]

theorem preserves (xs : List α) : contents (pack xs) = xs := by
  match xs with
  | [] | [_] | [_,_] | _ :: _ :: _ :: _ => rfl

def extend (s : Storage α) (xs : List α) (granted : Bool) : Storage α :=
  if granted then pack (contents s ++ xs) else s

theorem append_order (s : Storage α) (xs : List α) :
    contents (extend s xs true) = contents s ++ xs := by
  simp [extend, preserves]

theorem rollback (s : Storage α) (xs : List α) : extend s xs false = s := by
  rfl

theorem combine (s : Storage α) (xs ys : List α) :
    extend (extend s xs true) ys true = extend s (xs ++ ys) true := by
  simp [extend, preserves, List.append_assoc]

end Machine
