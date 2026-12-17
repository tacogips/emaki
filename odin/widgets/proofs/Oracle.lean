import Verified
open Widgets

instance (r : Rect) (x y : Int) : Decidable (contains r x y) := by
  unfold contains
  infer_instance

def vector (key : Nat) (x y : Int) (a b h n : Nat) (c : Rect)
    (scale px py : Int) (mode : Nat) : IO Unit := do
  let inputs := s!"{key} {x} {y} {a} {b} {h} {n} {c.left} {c.top} {c.right} {c.bottom} {scale} {px} {py} {mode}"
  let metrics : List Row.Metric := [⟨a, 0⟩, ⟨b, h⟩]
  let ms := metrics.take n
  if !(Row.checked x y [] ms) then
    IO.println s!"{inputs}|{key} Range"
    return
  let mut output := s!"{key} None {n}"
  let mut picked := 0
  for i in List.range n do
    let left := x + Row.next (ms.take i)
    let right := x + Row.extent (ms.take (i+1))
    let bottom := y + Row.height ms
    let r := intersect (intersect ⟨left, y, right, bottom⟩ c) ⟨0, 0, 4096, 2048⟩
    let visible := decide (r.left < r.right ∧ r.top < r.bottom)
    let v := if visible then r else (⟨0,0,0,0⟩ : Rect)
    let id := if i == 0 then 18446744073709551615 else 2
    if contains r px py then picked := id
    output := output ++ s!" {id} {left} {y} {right} {bottom} {visible} {v.left} {v.top} {v.right} {v.bottom}"
    output := output ++ s!" {clippedPixelEdge v.left scale (64*scale)} {clippedPixelEdge v.top scale (32*scale)} {clippedPixelEdge v.right scale (64*scale)} {clippedPixelEdge v.bottom scale (32*scale)}"
  let btn : History.Button := ⟨picked, if picked == 2 then 18446744073709551615 else 0⟩
  let pressed := History.run (if picked == 0 then [] else [.down btn])
  let prior := History.step pressed (match mode with
    | 1 => .cancel
    | 2 => .publish [{btn with action := 1}]
    | 4 => .failed
    | _ => .neutral)
  let arm := (prior.armed.map fun p => p.button.owner).getD 0
  let hit := if mode == 3 then 0 else picked
  let fired := History.emit prior picked hit true true
  let action := (fired.map fun p => p.button.action).getD 0
  let owner := (fired.map fun p => p.button.owner).getD 0
  IO.println s!"{inputs}|{output} {picked} {arm} {fired.isSome} {owner} {action}"

def main : IO Unit := do
  let mut key := 0
  let full : Rect := ⟨0,0,4096,2048⟩
  let clips : List Rect := [full, ⟨31,32,1503,513⟩, ⟨33,17,33,515⟩, ⟨-65,1,1025,511⟩]
  for scale in [1, 2] do
    for clip in clips do
      for x in [-33, 0, 17] do
        for pt in [(x, 0), (x-1, 0), (x+1024, 512), (x+1025, 512), (x+1281, 513),
                   (x+1281, 512), (x+2305, 1), (x+2304, 1), (31,32), (32,31),
                   (clip.left,clip.top), (clip.right,clip.top), (clip.left,clip.bottom)] do
          for mode in List.range 5 do
            vector key x 0 1 0 1 2 clip scale pt.1 pt.2 mode
            key := key + 1
    for m in [(0,0,0,0,0,0), (0,0,0,0,0,1), (-8388608,0,8387584,0,0,1),
              (0,0,8387585,0,0,1), (0,0,8386304,0,0,2), (0,0,8386305,0,0,2),
              (0,0,0,0,8388096,2), (0,0,0,0,8388097,2), (8387584,0,0,0,0,1),
              (8387585,0,0,0,0,1), (0,8388097,0,0,0,1), (0,0,8388608,0,0,1)] do
      let (x,y,a,b,h,n) := m
      vector key x y a b h n full scale 0 0 0
      key := key + 1
