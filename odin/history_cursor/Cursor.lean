-- Logical positions count applied edits. Array indexes start at zero.
namespace Emaki.HistoryCursor

def slot (n first i : Nat) := if i < n - first then first + i else i - (n - first)

theorem bounded (n first i : Nat) (a : first < n) (b : i < n) :
    slot n first i < n := by
  unfold slot
  split <;> omega

theorem unique (n first i j : Nat) (a : first < n) (b : i < n) (c : j < n)
    (h : slot n first i = slot n first j) : i = j := by
  unfold slot at h
  split at h <;> split at h <;> omega

-- Appending at capacity removes only index zero. The same physical slot
-- becomes the new last entry. All retained payloads stay in place.
def advance (n first : Nat) := if first + 1 = n then 0 else first + 1

theorem rotate (n first : Nat) (a : first < n) :
    advance n first < n ∧ slot n (advance n first) (n-1) = first ∧
    ∀ i, i + 1 < n → slot n (advance n first) i = slot n first (i+1) := by
  unfold advance
  split <;> refine ⟨by omega, ?_, ?_⟩
  all_goals
    intros
    unfold slot
    repeat' first | omega | split

def seek (pos count : Nat) (back : Bool) : Option (Nat × Nat) :=
  if back then if pos = 0 then none else some (pos-1,pos-1)
  else if pos = count then none else some (pos,pos+1)

theorem inverse (pos count : Nat) (h : pos ≤ count) (back : Bool) (i next : Nat)
    (s : seek pos count back = some (i,next)) :
    i < count ∧ next ≤ count ∧ seek next count (!back) = some (i,pos) := by
  cases back <;> simp [seek] at s ⊢ <;> omega

theorem swapTwice {α : Type} (x y : α) : Prod.swap (Prod.swap (x,y)) = (x,y) := rfl
-- Prefer undo, then retain the closest redo entries up to the new limit.
theorem resize (pos count limit : Nat) (h : pos ≤ count) :
    let drop := pos - min pos limit
    let kept := min count limit
    drop + min pos limit = pos ∧ min pos limit ≤ kept ∧
    drop + kept ≤ count ∧ kept ≤ limit ∧
    kept - min pos limit = min (count - pos) (limit - min pos limit) := by
  dsimp
  omega

-- Removing a prefix only advances the origin. Logical indexes still address
-- the same retained payloads, including across a wrap.
theorem trim (n first drop i : Nat) (a : first < n) (h : drop + i < n) :
    slot n (slot n first drop) i = slot n first (drop + i) := by
  unfold slot
  repeat' first | omega | split
end Emaki.HistoryCursor
