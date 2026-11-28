import Emaki.Screen

/-
SGR (select graphic rendition): how `CSI … m` changes the pen. Mirrored by `applySgr` in
`src/term/sgr.ts`.
-/
namespace Emaki.Sgr

def bold : Nat := 1
def dim : Nat := 2
def italic : Nat := 4
def underline : Nat := 8
def blink : Nat := 16
def inverse : Nat := 32
def invisible : Nat := 64
def strike : Nat := 128

/-- `flags ||| bit` for a single-bit `bit`. -/
def setBit (flags bit : Nat) : Nat := if flags / bit % 2 = 1 then flags else flags + bit
/-- `flags &&& ~~~bit` for a single-bit `bit`. -/
def clearBit (flags bit : Nat) : Nat := if flags / bit % 2 = 1 then flags - bit else flags

/-- Colours: 0 is the default, `0x1000000 + n` a palette entry, `0x2000000 + rgb` a direct colour. -/
def indexed (n : Nat) : Nat := 0x1000000 + n % 256
def rgb (r g b : Nat) : Nat := 0x2000000 + (r % 256) * 65536 + (g % 256) * 256 + b % 256

/-- The colour that follows `38` or `48`, and the parameters left after it. -/
def extended (rest : List (Nat × Bool)) : Option Nat × List (Nat × Bool) :=
  match rest with
  | (_, true) :: _ =>
    -- Colon form: `38:5:n`, `38:2:r:g:b` or `38:2:<colourspace>:r:g:b`.
    let subs := (rest.takeWhile (·.2)).map (·.1)
    let color :=
      match subs with
      | 5 :: n :: _ => some (indexed n)
      | [2, r, g, b] => some (rgb r g b)
      | 2 :: _ :: r :: g :: b :: _ => some (rgb r g b)
      | _ => none
    (color, rest.dropWhile (·.2))
  | (5, false) :: (n, false) :: tail => (some (indexed n), tail)
  | (2, false) :: (r, false) :: (g, false) :: (b, false) :: tail => (some (rgb r g b), tail)
  | _ => (none, rest)

/-- One attribute code; `sub` is its first colon sub-parameter (as in `4:0`). -/
def one (pen : Pen) (code : Nat) (sub : Option Nat) : Pen :=
  let set (bit : Nat) : Pen := { pen with flags := setBit pen.flags bit }
  let clear (bit : Nat) : Pen := { pen with flags := clearBit pen.flags bit }
  if code = 0 then {}
  else if code = 1 then set bold
  else if code = 2 then set dim
  else if code = 3 then set italic
  else if code = 4 then (if sub = some 0 then clear underline else set underline)
  else if code = 5 ∨ code = 6 then set blink
  else if code = 7 then set inverse
  else if code = 8 then set invisible
  else if code = 9 then set strike
  else if code = 21 then set underline
  else if code = 22 then { pen with flags := clearBit (clearBit pen.flags bold) dim }
  else if code = 23 then clear italic
  else if code = 24 then clear underline
  else if code = 25 then clear blink
  else if code = 27 then clear inverse
  else if code = 28 then clear invisible
  else if code = 29 then clear strike
  else if 30 ≤ code ∧ code ≤ 37 then { pen with fg := indexed (code - 30) }
  else if code = 39 then { pen with fg := 0 }
  else if 40 ≤ code ∧ code ≤ 47 then { pen with bg := indexed (code - 40) }
  else if code = 49 then { pen with bg := 0 }
  else if 90 ≤ code ∧ code ≤ 97 then { pen with fg := indexed (code - 90 + 8) }
  else if 100 ≤ code ∧ code ≤ 107 then { pen with bg := indexed (code - 100 + 8) }
  else pen

/-- `fuel` bounds the loop; each round consumes at least one parameter. -/
def loop : Nat → Pen → List (Nat × Bool) → Pen
  | 0, pen, _ => pen
  | _, pen, [] => pen
  | fuel + 1, pen, (code, _) :: rest =>
    if code = 38 ∨ code = 48 then
      let r := extended rest
      let pen :=
        match r.1 with
        | some c => if code = 38 then { pen with fg := c } else { pen with bg := c }
        | none => pen
      loop fuel pen r.2
    else
      let subs := rest.takeWhile (·.2)
      loop fuel (one pen code (subs.head?.map (·.1))) (rest.dropWhile (·.2))

def apply (pen : Pen) (params : List (Nat × Bool)) : Pen :=
  loop (params.length + 1) pen (if params.isEmpty then [(0, false)] else params)

end Emaki.Sgr
