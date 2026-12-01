/-
  Emaki/Vim.lean: Formal specification of the Emaki Vim modal state machine,
  cursor shape mapping, Escape/document-boundary/blur invariants, and normal-mode cursor clamping
  (`src/vim/types.ts`, `src/vim/controller.ts`, README §emaki/vim).
-/

namespace Emaki.Vim

/-- Vim editing modes matching `src/vim/types.ts`. -/
inductive VimMode where
  | normal
  | insert
  | replace
  | visual
  | visualLine
  | operatorPending
  deriving Repr, DecidableEq

/-- Cursor shape exposed in `VimSnapshot`. -/
inductive CursorShape where
  | bar
  | block
  | underline
  deriving Repr, DecidableEq

/-- Prompt kind for `:`, `/`, `?`. -/
inductive PromptKind where
  | ex
  | searchForward
  | searchBackward
  deriving Repr, DecidableEq

/-- Map `VimMode` to `VimSnapshot.cursorShape` (`src/vim/controller.ts:860`):
    Insert uses `bar`, Replace and OperatorPending use `underline`, Normal/Visual use `block`. -/
def cursorShapeOf : VimMode → CursorShape
  | .insert          => .bar
  | .replace         => .underline
  | .operatorPending => .underline
  | .normal          => .block
  | .visual          => .block
  | .visualLine      => .block

/-- Whether raw text insertion is allowed in the current mode. -/
def allowsTextInput : VimMode → Bool
  | .insert  => true
  | .replace => true
  | _        => false

/-- Core Vim controller state. -/
structure VimState where
  mode         : VimMode
  pending      : List String
  count        : Option Nat
  prompt       : Option PromptKind
  visualAnchor : Option Nat
  deriving Repr, DecidableEq

def VimState.initial : VimState :=
  { mode := .normal, pending := [], count := none, prompt := none, visualAnchor := none }

/-- Handle `<Esc>`: always returns to normal mode and clears pending keys, count, prompt, visual anchor. -/
def handleEscape (_s : VimState) : VimState :=
  VimState.initial

/-- Handle a document boundary transaction (`hooks.isDocumentBoundary`): resets to normal mode. -/
def onDocumentBoundary (_s : VimState) : VimState :=
  VimState.initial

/-- Handle `blur()`: clears pending input and returns `operatorPending` to `normal`. -/
def handleBlur (s : VimState) : VimState :=
  { s with
    mode := if s.mode = .operatorPending then .normal else s.mode
    pending := []
    count := none }

/-- Handle `tapMode()`: toggles between `insert` and `normal` (no-op while prompt is open). -/
def tapMode (s : VimState) : VimState :=
  if s.prompt.isSome then s
  else
    match s.mode with
    | .insert => { VimState.initial with mode := .normal }
    | _       => { VimState.initial with mode := .insert }

/-- Clamp a column index to a valid normal-mode position on a line of length `lineLen`:
    `0` when `lineLen = 0`, otherwise `< lineLen`. -/
def clampNormalCol (col lineLen : Nat) : Nat :=
  if lineLen = 0 then 0 else min col (lineLen - 1)

theorem escape_returns_normal (s : VimState) :
    (handleEscape s).mode = .normal ∧
    (handleEscape s).pending = [] ∧
    (handleEscape s).prompt = none := by
  simp [handleEscape, VimState.initial]

theorem docBoundary_returns_normal (s : VimState) :
    (onDocumentBoundary s).mode = .normal ∧
    (onDocumentBoundary s).pending = [] ∧
    (onDocumentBoundary s).prompt = none ∧
    (onDocumentBoundary s).visualAnchor = none := by
  simp [onDocumentBoundary, VimState.initial]

theorem blur_clears_operator_pending (s : VimState) :
    (handleBlur s).mode ≠ .operatorPending ∧ (handleBlur s).pending = [] := by
  unfold handleBlur
  split <;> simp_all

theorem tapMode_noop_with_prompt (s : VimState) (p : PromptKind) (h : s.prompt = some p) :
    tapMode s = s := by
  simp [tapMode, h]

theorem tapMode_toggles_normal_insert :
    (tapMode VimState.initial).mode = .insert ∧
    (tapMode (tapMode VimState.initial)).mode = .normal := by
  simp [tapMode, VimState.initial]

theorem cursorShape_insert_bar : cursorShapeOf .insert = .bar := rfl
theorem cursorShape_replace_underline : cursorShapeOf .replace = .underline := rfl
theorem cursorShape_op_underline : cursorShapeOf .operatorPending = .underline := rfl
theorem cursorShape_normal_block : cursorShapeOf .normal = .block := rfl

theorem clampNormalCol_wf (col lineLen : Nat) :
    (lineLen = 0 → clampNormalCol col lineLen = 0) ∧
    (0 < lineLen → clampNormalCol col lineLen < lineLen) := by
  unfold clampNormalCol
  constructor
  · intro h; simp [h]
  · intro h
    have hne : lineLen ≠ 0 := by omega
    simp [hne]
    omega

end Emaki.Vim
