/-
  Vim.lean: mathematical model and invariants of the Vim modal controller
  (Rust `VimController` in crates/emaki-core/src/vim.rs at 6937479; Odin package
  odin/vim). The first part is the baseline `proofs/Emaki/Vim.lean` unchanged in
  meaning; the rest strengthens it.

  Scope. These theorems are about mathematical functions on `Nat` and small
  inductive types. They do NOT cover native `uint` arithmetic and saturation,
  UTF-8 and Unicode classification, allocation or ownership, the byte-level
  document, or the key-by-key reducer. Those are covered by the Odin tests and
  by the bounded Quint replay against the real controller (vim.qnt, replay/).

  The state projection is exactly the one the baseline proves about: mode,
  pending prefix, count, prompt kind and visual anchor. The Odin controller
  also holds a message, a register and a last search; the reset laws below say
  nothing about them (the Odin tests check that they survive).
-/

namespace Emaki.Vim

/-- Vim editing modes. -/
inductive VimMode where
  | normal
  | insert
  | replace
  | visual
  | visualLine
  | operatorPending
  deriving Repr, DecidableEq

/-- Cursor shape exposed in the snapshot. -/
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

/-- Mode to cursor shape: Insert is a bar, Replace and OperatorPending underline, the rest block. -/
def cursorShapeOf : VimMode → CursorShape
  | .insert          => .bar
  | .replace         => .underline
  | .operatorPending => .underline
  | .normal          => .block
  | .visual          => .block
  | .visualLine      => .block

/-- Whether the mode lets raw text through. -/
def allowsTextInput : VimMode → Bool
  | .insert  => true
  | .replace => true
  | _        => false

/-- The projection of the controller the baseline proves about. -/
structure VimState where
  mode         : VimMode
  pending      : List String
  count        : Option Nat
  prompt       : Option PromptKind
  visualAnchor : Option Nat
  deriving Repr, DecidableEq

def VimState.initial : VimState :=
  { mode := .normal, pending := [], count := none, prompt := none, visualAnchor := none }

/-- Escape: back to the initial projection. -/
def handleEscape (_s : VimState) : VimState :=
  VimState.initial

/-- Document boundary: the same projection reset (the Odin controller also drops the message). -/
def onDocumentBoundary (_s : VimState) : VimState :=
  VimState.initial

/-- Blur: clear pending and count; only operator-pending returns to normal. -/
def handleBlur (s : VimState) : VimState :=
  { s with
    mode := if s.mode = .operatorPending then .normal else s.mode
    pending := []
    count := none }

/-- Tap: identity while a prompt is open, otherwise reset and toggle Insert/Normal. -/
def tapMode (s : VimState) : VimState :=
  if s.prompt.isSome then s
  else
    match s.mode with
    | .insert => { VimState.initial with mode := .normal }
    | _       => { VimState.initial with mode := .insert }

/-- `0` for an empty row, otherwise `min col (len - 1)`. -/
def clampNormalCol (col lineLen : Nat) : Nat :=
  if lineLen = 0 then 0 else min col (lineLen - 1)

/-! ## Baseline theorems -/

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

/-! ## Reset laws: totality, idempotence, equality -/

/-- Escape ignores its argument: any two states reset to the same state. -/
theorem escape_total (s t : VimState) : handleEscape s = handleEscape t := rfl

theorem escape_eq_initial (s : VimState) : handleEscape s = VimState.initial := rfl

theorem escape_idempotent (s : VimState) : handleEscape (handleEscape s) = handleEscape s := rfl

/-- The document boundary resets the projection exactly like escape. -/
theorem docBoundary_eq_escape (s : VimState) : onDocumentBoundary s = handleEscape s := rfl

/-- After a reset every optional field is absent (the visual anchor included). -/
theorem escape_clears_all (s : VimState) :
    (handleEscape s).count = none ∧ (handleEscape s).visualAnchor = none ∧
    (handleEscape s).prompt = none ∧ (handleEscape s).pending = [] ∧
    (handleEscape s).mode = .normal :=
  ⟨rfl, rfl, rfl, rfl, rfl⟩

/-! ## Blur preserves exactly what it does not clear -/

theorem blur_preserves_prompt (s : VimState) : (handleBlur s).prompt = s.prompt := rfl

theorem blur_preserves_anchor (s : VimState) : (handleBlur s).visualAnchor = s.visualAnchor := rfl

theorem blur_clears_count (s : VimState) : (handleBlur s).count = none := rfl

theorem blur_clears_pending (s : VimState) : (handleBlur s).pending = [] := rfl

theorem blur_op_to_normal (s : VimState) (h : s.mode = .operatorPending) :
    (handleBlur s).mode = .normal := by
  show (if s.mode = .operatorPending then VimMode.normal else s.mode) = VimMode.normal
  rw [ite_eq_left h]

theorem blur_mode_of_ne (s : VimState) (h : s.mode ≠ .operatorPending) :
    (handleBlur s).mode = s.mode := by
  show (if s.mode = .operatorPending then VimMode.normal else s.mode) = s.mode
  rw [ite_eq_right h]

/-- A second blur changes nothing observable (field by field). -/
theorem blur_idempotent_mode (s : VimState) :
    (handleBlur (handleBlur s)).mode = (handleBlur s).mode :=
  blur_mode_of_ne (handleBlur s) (blur_clears_operator_pending s).1

theorem blur_idempotent_pending (s : VimState) :
    (handleBlur (handleBlur s)).pending = (handleBlur s).pending := rfl

theorem blur_idempotent_count (s : VimState) :
    (handleBlur (handleBlur s)).count = (handleBlur s).count := rfl

/-! ## Tap -/

/-- Without a prompt a tap resets everything it does not set: pending, count, prompt and anchor. -/
theorem tapMode_resets (m : VimMode) (p : List String) (c : Option Nat) (a : Option Nat) :
    (tapMode ⟨m, p, c, none, a⟩).pending = [] ∧
    (tapMode ⟨m, p, c, none, a⟩).count = none ∧
    (tapMode ⟨m, p, c, none, a⟩).prompt = none ∧
    (tapMode ⟨m, p, c, none, a⟩).visualAnchor = none := by
  cases m <;> simp [tapMode, VimState.initial]

/-- Tap from Insert goes to Normal; from every other mode (no prompt) it goes to Insert. -/
theorem tapMode_target (m : VimMode) (p : List String) (c : Option Nat) (a : Option Nat) :
    (tapMode ⟨m, p, c, none, a⟩).mode = (if m = .insert then VimMode.normal else VimMode.insert) := by
  cases m <;> simp [tapMode, VimState.initial]

/-! ## Modes: shape and permission -/

theorem cursorShape_block_iff (m : VimMode) :
    cursorShapeOf m = .block ↔ (m = .normal ∨ m = .visual ∨ m = .visualLine) := by
  cases m <;> decide

theorem cursorShape_underline_iff (m : VimMode) :
    cursorShapeOf m = .underline ↔ (m = .replace ∨ m = .operatorPending) := by
  cases m <;> decide

theorem cursorShape_bar_iff (m : VimMode) : cursorShapeOf m = .bar ↔ m = .insert := by
  cases m <;> decide

theorem allowsTextInput_iff (m : VimMode) :
    allowsTextInput m = true ↔ (m = .insert ∨ m = .replace) := by
  cases m <;> decide

/-- Controller permission: no prompt open and the mode permits text. -/
def controllerAllows (m : VimMode) (p : Option PromptKind) : Bool :=
  p.isNone && allowsTextInput m

theorem controllerAllows_false_with_prompt (m : VimMode) (k : PromptKind) :
    controllerAllows m (some k) = false := by
  simp [controllerAllows]

theorem controllerAllows_of_no_prompt (m : VimMode) :
    controllerAllows m none = allowsTextInput m := by
  simp [controllerAllows]

/-! ## Visual anchor invariant -/

/-- Visual modes always carry an anchor. -/
def VisualInv (s : VimState) : Prop :=
  (s.mode = .visual ∨ s.mode = .visualLine) → s.visualAnchor.isSome = true

def enterVisual (s : VimState) (head : Nat) : VimState :=
  { s with mode := .visual, visualAnchor := some head }

def enterVisualLine (s : VimState) (head : Nat) : VimState :=
  { s with mode := .visualLine, visualAnchor := some head }

theorem enterVisual_inv (s : VimState) (head : Nat) : VisualInv (enterVisual s head) := by
  intro _
  rfl

theorem enterVisualLine_inv (s : VimState) (head : Nat) : VisualInv (enterVisualLine s head) := by
  intro _
  rfl

theorem escape_inv (s : VimState) : VisualInv (handleEscape s) := by
  intro h
  have hm : (handleEscape s).mode = VimMode.normal := rfl
  rw [hm] at h
  exact absurd h (by decide)

theorem blur_inv (s : VimState) (hs : VisualInv s) : VisualInv (handleBlur s) := by
  intro h
  by_cases hop : s.mode = .operatorPending
  · rw [blur_op_to_normal s hop] at h
    exact absurd h (by decide)
  · rw [blur_mode_of_ne s hop] at h
    exact hs h

/-- Tap preserves the visual-anchor invariant: with a prompt it is the identity, without one it
lands in Normal or Insert, neither of which is a visual mode. -/
theorem tapMode_inv (s : VimState) (hs : VisualInv s) : VisualInv (tapMode s) := by
  intro h
  cases hpr : s.prompt with
  | some p =>
    have e := tapMode_noop_with_prompt s p hpr
    rw [e] at h
    rw [e]
    exact hs h
  | none =>
    have hm : (tapMode s).mode = VimMode.normal ∨ (tapMode s).mode = VimMode.insert := by
      cases hmode : s.mode <;> simp [tapMode, hpr, hmode, VimState.initial]
    rcases hm with h1 | h1
    · rw [h1] at h
      exact absurd h (by decide)
    · rw [h1] at h
      exact absurd h (by decide)

/-! ## Count accumulation: positive and bounded by induction -/

/-- The next count after accepting digit `d`: `min 10000 (10 * old + d)`, an absent count being 0. -/
def accum : Option Nat → Nat → Nat
  | none,   d => min 10000 d
  | some n, d => min 10000 (n * 10 + d)

theorem accum_le_max (old : Option Nat) (d : Nat) : accum old d ≤ 10000 := by
  cases old <;> simp only [accum] <;> omega

/-- Counts reachable from "absent" by accepted digits. A `0` is accepted only when a count is present. -/
inductive Reach : Option Nat → Prop
  | start : Reach none
  | step (old : Option Nat) (d : Nat) :
      Reach old → d ≤ 9 → (old = none → 1 ≤ d) → Reach (some (accum old d))

/-- Every reachable present count is in 1…10000. -/
theorem reach_bounded {o : Option Nat} (h : Reach o) :
    ∀ n, o = some n → 1 ≤ n ∧ n ≤ 10000 := by
  induction h with
  | start =>
    intro n hn
    cases hn
  | step old d hr hd hs ih =>
    intro n hn
    injection hn with hn'
    rw [← hn']
    cases old with
    | none =>
      have h1 := hs rfl
      simp only [accum]
      omega
    | some k =>
      have h2 := ih k rfl
      simp only [accum]
      omega

/-- The count never exceeds the cap even for arbitrarily many digits. -/
theorem reach_le_cap {o : Option Nat} (h : Reach o) :
    ∀ n, o = some n → n ≤ 10000 :=
  fun n hn => (reach_bounded h n hn).2

/-- A present count at the cap stays at the cap under any digit (saturation). -/
theorem accum_saturates (d : Nat) : accum (some 10000) d = 10000 := by
  simp only [accum]
  omega

/-! ## Column clamping -/

theorem clampNormalCol_zero (col : Nat) : clampNormalCol col 0 = 0 := by
  simp [clampNormalCol]

theorem clampNormalCol_eq (col n : Nat) (h : n ≠ 0) : clampNormalCol col n = min col (n - 1) := by
  unfold clampNormalCol
  rw [ite_eq_right h]

theorem clampNormalCol_idempotent (col n : Nat) :
    clampNormalCol (clampNormalCol col n) n = clampNormalCol col n := by
  by_cases h : n = 0
  · subst h
    rw [clampNormalCol_zero, clampNormalCol_zero]
  · rw [clampNormalCol_eq (clampNormalCol col n) n h, clampNormalCol_eq col n h]
    omega

/-- A column already inside the row is unchanged. -/
theorem clampNormalCol_of_lt (col n : Nat) (h : col < n) : clampNormalCol col n = col := by
  have hn : n ≠ 0 := by omega
  rw [clampNormalCol_eq col n hn]
  omega

theorem clampNormalCol_le (col n : Nat) : clampNormalCol col n ≤ col := by
  by_cases h : n = 0
  · subst h
    rw [clampNormalCol_zero]
    omega
  · rw [clampNormalCol_eq col n h]
    omega

/-- Insert escape: one scalar left (floored at zero), then clamped to the row. -/
def insertEscapeCol (col lineLen : Nat) : Nat :=
  clampNormalCol (col - 1) lineLen

theorem insertEscapeCol_le (col lineLen : Nat) : insertEscapeCol col lineLen ≤ col := by
  unfold insertEscapeCol
  have := clampNormalCol_le (col - 1) lineLen
  omega

theorem insertEscapeCol_lt (col lineLen : Nat) (h : 0 < lineLen) :
    insertEscapeCol col lineLen < lineLen := by
  unfold insertEscapeCol
  exact (clampNormalCol_wf (col - 1) lineLen).2 h

theorem insertEscapeCol_zero_row (col : Nat) : insertEscapeCol col 0 = 0 := by
  unfold insertEscapeCol
  exact clampNormalCol_zero (col - 1)

/-! ## Ordered, in-bounds range normalization -/

/-- Operator spans: order two endpoints bounded by the document length. -/
theorem range_ordered_in_bounds (a b n : Nat) (ha : a ≤ n) (hb : b ≤ n) :
    min a b ≤ max a b ∧ max a b ≤ n := by
  omega

/-- A characterwise visual end: the next boundary capped at the length stays in bounds. -/
theorem visual_end_in_bounds (nextB n : Nat) : min nextB n ≤ n := by
  omega

/-- The guard of a range operator: a non-empty ordered span inside the document. -/
def validSpan (a b n : Nat) : Prop := a < b ∧ b ≤ n

theorem validSpan_ordered (a b n : Nat) (h : validSpan a b n) : a ≤ b ∧ b ≤ n := by
  unfold validSpan at h
  omega

/-- Endpoints bounded by `n` normalize to a valid span exactly when they differ. -/
theorem normalized_valid_iff (a b n : Nat) (ha : a ≤ n) (hb : b ≤ n) :
    validSpan (min a b) (max a b) n ↔ a ≠ b := by
  unfold validSpan
  omega

/-! ## Paste cursor and growth bounds -/

/-- Characterwise paste cursor: the last inserted BYTE (not necessarily a scalar start), floored at the insertion point. -/
def pasteCursor (p k : Nat) : Nat := max (p + k - 1) p

/-- The raw cursor is inside the prospective text `n + k`; no UTF-8 alignment is claimed. -/
theorem pasteCursor_bounds (p k n : Nat) (hp : p ≤ n) :
    p ≤ pasteCursor p k ∧ pasteCursor p k ≤ n + k := by
  unfold pasteCursor
  omega

theorem pasteCursor_last_byte (p k : Nat) (hk : 1 ≤ k) :
    pasteCursor p k = p + k - 1 ∧ p + k - 1 < p + k := by
  unfold pasteCursor
  omega

theorem pasteCursor_empty (p : Nat) : pasteCursor p 0 = p := by
  unfold pasteCursor
  omega

/-- Linewise paste: LF plus the trimmed register of `t` bytes at the row end `e`; the cursor is `e + 1`. -/
theorem linewise_cursor_bounds (e n t : Nat) (he : e ≤ n) : e + 1 ≤ n + (1 + t) := by
  omega

/-- `o` inserts one LF at the row end and puts the cursor just after it. -/
theorem open_line_cursor_bounds (e n : Nat) (he : e ≤ n) : e + 1 ≤ n + 1 := by
  omega

/-- The growth guard: ordered span inside the text, text within the limit, insertion within the remaining room. -/
def fitsLimit (limit n a b k : Nat) : Prop :=
  a ≤ b ∧ b ≤ n ∧ n ≤ limit ∧ k ≤ limit - (n - (b - a))

/-- When the guard holds the edited text still fits the limit (no representable-size overflow). -/
theorem fitsLimit_new_length (limit n a b k : Nat) (h : fitsLimit limit n a b k) :
    (n - (b - a)) + k ≤ limit := by
  unfold fitsLimit at h
  omega

/-- A deletion (`k = 0`) always satisfies the guard for a well-formed span. -/
theorem fitsLimit_delete (limit n a b : Nat) (hab : a ≤ b) (hb : b ≤ n) (hn : n ≤ limit) :
    fitsLimit limit n a b 0 := by
  unfold fitsLimit
  omega

end Emaki.Vim
