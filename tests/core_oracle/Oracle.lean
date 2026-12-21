import Format
import Vim
import Diff
import Rich
import Canvas

/-
  Lean side of the seeded format, vim, diff, rich and canvas rows. Each function
  has the grammar and the arithmetic of the `run*` function of proofs/Main.lean
  at 6937479. The definitions come from the reviewed proofs under odin/*/proofs
  (EmakiFormat, Emaki.Vim, Emaki.DiffOdin, Emaki.RichOdin and Emaki.Canvas). An
  empty result marks a malformed row and stops the run.
-/

def nats (line : String) : List Nat := (line.splitOn " ").map String.toNat!
def ints (line : String) : List Int := (line.splitOn " ").map String.toInt!
def bit (b : Bool) : String := if b then "1" else "0"

/-- `length scalar...` in and out. Trailing spaces and tabs are trimmed. -/
def runFormat (line : String) : String :=
  match nats line with
  | n :: rest =>
    if rest.length != n then "" else
      let result := EmakiFormat.trimTrailingWs (rest.map Char.ofNat)
      " ".intercalate ((result.length :: result.map Char.toNat).map toString)
  | [] => ""

def modeCode (m : Emaki.Vim.VimMode) : Nat :=
  match m with
  | .normal => 0 | .insert => 1 | .replace => 2
  | .visual => 3 | .visualLine => 4 | .operatorPending => 5

/-- `mode col lineLen` to `shape clampedCol escapeMode escapePending blurMode blurPending`.
Replace is entered from normal, as in the Rust test. -/
def runVim (line : String) : String :=
  match nats line with
  | [m, col, len] =>
    let mode : Emaki.Vim.VimMode := match m with
      | 1 => .insert | 2 => .replace | 3 => .visual | 4 => .visualLine
      | 5 => .operatorPending | _ => .normal
    let shape := match Emaki.Vim.cursorShapeOf mode with
      | .bar => 0 | .block => 1 | .underline => 2
    let state : Emaki.Vim.VimState :=
      { Emaki.Vim.VimState.initial with
        mode := if m == 2 then .normal else mode,
        pending := if m == 5 then ["d"] else [] }
    let esc := Emaki.Vim.handleEscape state
    let blur := Emaki.Vim.handleBlur state
    s!"{shape} {Emaki.Vim.clampNormalCol col len} {modeCode esc.mode} {bit (!esc.pending.isEmpty)} {modeCode blur.mode} {bit (!blur.pending.isEmpty)}"
  | _ => ""

/-- `aFrom aTo bFrom bTo` to the five alignment counts and `0` or `1 length values...`. -/
def runDiff (line : String) : String :=
  match nats line with
  | [af, aEnd, bf, bt] =>
    let a := Emaki.DiffOdin.alignHunk { aFrom := af, aTo := aEnd, bFrom := bf, bTo := bt }
    let script : List (Emaki.DiffOdin.DiffOp Nat) :=
      [.equal af, .delete aEnd, .insert bf]
    let encoded := match Emaki.DiffOdin.applyDiff script [bt, aEnd] with
      | none => "0"
      | some xs => " ".intercalate ((1 :: xs.length :: xs).map toString)
    s!"{a.paired} {a.removed} {a.added} {a.aFillers} {a.bFillers} {encoded}"
  | _ => ""

/-- `width height ascent indent before after heading` to the clamped values and the mapped span. -/
def runRich (line : String) : String :=
  match nats line with
  | [w, h, a, i, b, c, level] =>
    let (indent, before, after, heading) := Emaki.RichOdin.clampBlock i b c level
    let f := min (w % 5) (h % 5)
    let t := max (w % 5) (h % 5)
    let lo := min (a % 5) (i % 5)
    let hi := max (a % 5) (i % 5)
    let mapped := match Emaki.RichOdin.mapSpan f t 1 (level % 2 == 1) lo hi with
      | none => "0"
      | some (x, y) => s!"1 {x} {y}"
    s!"{Emaki.RichOdin.clampW w} {Emaki.RichOdin.clampH h} {Emaki.RichOdin.clampAscent h a} {indent} {before} {after} {heading} {mapped}"
  | _ => ""

/-- Signed `ax ay bx by px py zoomPct` to the box, hit, clamped zoom and both projections. -/
def runCanvas (line : String) : String :=
  match ints line with
  | [ax, ay, bx, y2, px, py, zoom] =>
    let a : Emaki.Canvas.Pt := { x := ax, y := ay }
    let b : Emaki.Canvas.Pt := { x := bx, y := y2 }
    let box := Emaki.Canvas.BBox.fromCorners a b
    let shape : Emaki.Canvas.Shape := { id := 1, kind := .rect a b, strokeWidth := 1 }
    let hit := (Emaki.Canvas.hitTest [shape] { x := px, y := py }).getD 0
    let camera : Emaki.Canvas.Camera := { panX := ax, panY := ay, zoomPct := 100 }
    let clamped := ({ camera with zoomPct := zoom.toNat } : Emaki.Canvas.Camera).clamp
    let world := camera.screenToWorld { x := px, y := py }
    let screen := camera.worldToScreen { x := px, y := py }
    s!"{box.minX} {box.minY} {box.maxX} {box.maxY} {hit} {clamped.zoomPct} {world.x} {world.y} {screen.x} {screen.y}"
  | _ => ""

partial def loop (f : String → String) (input : IO.FS.Stream) : IO Unit := do
  let line ← input.getLine
  if line.isEmpty then return
  let result := f line.trimAscii.toString
  if result.isEmpty then throw (IO.userError s!"invalid oracle row: {line.trimAscii.toString}")
  IO.println result
  loop f input

def main (args : List String) : IO UInt32 := do
  let input ← IO.getStdin
  match args with
  | ["format"] => loop runFormat input; return 0
  | ["vim"] => loop runVim input; return 0
  | ["diff"] => loop runDiff input; return 0
  | ["rich"] => loop runRich input; return 0
  | ["canvas"] => loop runCanvas input; return 0
  | _ => IO.eprintln "usage: Oracle.lean format|vim|diff|rich|canvas"; return 2
