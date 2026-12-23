/-! Routing decisions of ../keymap.odin, ../apply.odin and the Hop badge gate of
../../code_editor/hop.odin. This is a model. The Odin tests and the replay of
../../code_editor/code_editor.qnt tie the production procedures to it. -/
namespace Emaki.CodeInput.Keymap

structure Mods where
  cmd : Bool
  ctrl : Bool
  alt : Bool
  shift : Bool

/-- `char` is one printable scalar. Enter, Tab and Escape are named keys. -/
inductive Key where
  | char (scalar : Nat)
  | enter
  | tab
  | escape

inductive Command where
  | insert (scalar : Nat)
  | newline
  | indent
  | vimEscape
  | vimKey (key : Key)
  | plainEscape
  | readline
  | shortcut

/-- The scalar of `[`, the Ctrl spelling of Escape. -/
def bracket : Nat := 91

def isReadlineLetter (c : Nat) : Bool :=
  c == 97 || c == 101 || c == 102 || c == 98 || c == 112 || c == 110 ||
  c == 104 || c == 100 || c == 107 || c == 117 || c == 119

def isShortcutLetter (c : Nat) : Bool :=
  c == 97 || c == 122 || c == 99 || c == 120 || c == 118

def isVimEscape (key : Key) (m : Mods) : Bool :=
  match key with
  | .escape => true
  | .char c => m.ctrl && c == bracket
  | _ => false

def plain (key : Key) (m : Mods) (text : Bool) : Option Command :=
  match key with
  | .escape => some .plainEscape
  | .enter => if text then some .newline else none
  | .tab => if text then some .indent else none
  | .char c => if text && !m.ctrl && !m.alt then some (.insert c) else none

def mapKeystroke (key : Key) (m : Mods) (vim text : Bool) : Option Command :=
  if m.cmd then
    match key with
    | .char c => if isShortcutLetter c || (c == 102 && m.shift) then some .shortcut else none
    | _ => none
  else if vim && !text then some (.vimKey key)
  else if text && m.ctrl && !m.alt then
    match key with
    | .char c => if isReadlineLetter c then some .readline else plain key m text
    | _ => plain key m text
  else plain key m text

def suppress (m : Mods) (text : Bool) : Option Command → Option Command
  | some (.insert c) => if text && !m.cmd && !m.ctrl && !m.alt then none else some (.insert c)
  | some .plainEscape => none
  | other => other

def keyDownCommand (key : Key) (m : Mods) (vim text : Bool) : Option Command :=
  if vim && !m.cmd && isVimEscape key m then some .vimEscape
  else suppress m text (mapKeystroke key m vim text)

theorem printable_defers_to_ime (c : Nat) (shift vim : Bool) :
    keyDownCommand (.char c) ⟨false, false, false, shift⟩ vim true = none := by
  cases vim <;> rfl

theorem vim_escape_routes_to_vim (ctrl alt shift text : Bool) :
    keyDownCommand .escape ⟨false, ctrl, alt, shift⟩ true text = some .vimEscape ∧
    keyDownCommand (.char bracket) ⟨false, true, alt, shift⟩ true text = some .vimEscape :=
  ⟨rfl, rfl⟩

inductive Kind where
  | insert | backspace | delete | killToLineEnd | killToLineStart | deleteWordBackward
  | left | right | up | down | home | «end» | selectAll | undo | redo | copy | cut
  | paste | format | escape | vimKey

def mutating : Kind → Bool
  | .insert | .backspace | .delete | .killToLineEnd | .killToLineStart | .deleteWordBackward
  | .undo | .redo | .cut | .paste | .format => true
  | .left | .right | .up | .down | .home | .«end» | .selectAll | .copy | .escape | .vimKey => false

def admitted (readOnly : Bool) (kind : Kind) : Bool :=
  !(readOnly && mutating kind)

theorem read_only_blocks_mutations (kind : Kind) :
    (mutating kind = true → admitted true kind = false) ∧
    (mutating kind = false → admitted true kind = true) ∧
    admitted true .copy = true ∧ admitted true .selectAll = true ∧ admitted true .left = true := by
  cases kind <;> decide

def hopVisible (active choosing : Bool) (hopGeneration engineRevision : Nat)
    (focused composing : Bool) : Bool :=
  active && choosing && (hopGeneration == engineRevision) && focused && !composing

theorem hop_badge_visibility_exact (active choosing focused composing : Bool)
    (hopGeneration engineRevision : Nat) :
    hopVisible active choosing hopGeneration engineRevision focused composing = true ↔
      active = true ∧ choosing = true ∧ hopGeneration = engineRevision ∧ focused = true ∧
        composing = false := by
  unfold hopVisible
  cases active <;> cases choosing <;> cases focused <;> cases composing <;> simp

end Emaki.CodeInput.Keymap
