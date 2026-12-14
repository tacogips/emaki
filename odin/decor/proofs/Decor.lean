/-
  Decor.lean: mapping and precedence model of odin/decor (decor.odin).

  The baseline `Emaki/Decor.lean` models documents as `List Char`. This file
  specializes that length model to natural byte counts: an edit replaces the
  byte range `[fromPos, toPos)` by `ins` bytes and `len` is a byte length. It is
  self-contained and has no imports, so it checks without `RAVEN_LEAN_SRC`.

  Scope. These are statements about unbounded `Nat` offsets. They do NOT cover
  native `uint` overflow (the Odin code rejects it before mutation), UTF-8
  validity or scalar boundaries (enforced by `document_apply_edit`), f32
  arithmetic, owner ordering, revision counters, allocation, aliasing or the
  viewport index; the unit tests and the bounded Quint replay cover those.
-/

namespace Emaki.Decor

/-- Association bias when mapping a position through an edit. -/
inductive Assoc where
  | before
  | after
  deriving Repr, DecidableEq

/-- Replace bytes `[fromPos, toPos)` by `ins` bytes. -/
structure Edit where
  fromPos : Nat
  toPos   : Nat
  ins     : Nat
  deriving Repr, DecidableEq

def Edit.Wf (e : Edit) (len : Nat) : Prop :=
  e.fromPos ≤ e.toPos ∧ e.toPos ≤ len

/-- Document byte length after a well-formed edit. -/
def newLen (len : Nat) (e : Edit) : Nat :=
  len - (e.toPos - e.fromPos) + e.ins

/-- `document.edit_map_pos`. -/
def mapPos (e : Edit) (assoc : Assoc) (pos : Nat) : Nat :=
  if pos < e.fromPos then
    pos
  else if pos > e.toPos then
    pos - (e.toPos - e.fromPos) + e.ins
  else if e.fromPos < e.toPos then
    if pos = e.fromPos then e.fromPos
    else if pos = e.toPos then e.fromPos + e.ins
    else
      match assoc with
      | .before => e.fromPos
      | .after  => e.fromPos + e.ins
  else
    match assoc with
    | .before => e.fromPos
    | .after  => e.fromPos + e.ins

/-- Every valid position maps inside the new document, for both biases. -/
theorem mapPos_le_newLen (e : Edit) (assoc : Assoc) (len pos : Nat)
    (he : e.Wf len) (hp : pos ≤ len) :
    mapPos e assoc pos ≤ newLen len e := by
  rcases he with ⟨hft, htl⟩
  unfold newLen
  cases assoc <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-- Before never lands after After. -/
theorem mapPos_before_le_after (e : Edit) (pos : Nat) :
    mapPos e .before pos ≤ mapPos e .after pos := by
  dsimp only [mapPos]
  repeat (split <;> try omega)

/-- Positions before the edit stay fixed. -/
theorem mapPos_before_edit (e : Edit) (assoc : Assoc) (pos : Nat) (h : pos < e.fromPos) :
    mapPos e assoc pos = pos := by
  unfold mapPos
  rw [ite_eq_left h]

/-- Positions after the edit shift by the inserted minus the removed length. -/
theorem mapPos_after_edit (e : Edit) (assoc : Assoc) (pos : Nat) (h : pos > e.toPos)
    (hft : e.fromPos ≤ e.toPos) :
    mapPos e assoc pos = pos - (e.toPos - e.fromPos) + e.ins := by
  unfold mapPos
  have h1 : ¬ pos < e.fromPos := by omega
  rw [ite_eq_right h1, ite_eq_left h]

/-- A replacement (`fromPos < toPos`) maps its endpoints to `f` and `f + k` under both biases. -/
theorem mapPos_replace_endpoints (e : Edit) (assoc : Assoc) (h : e.fromPos < e.toPos) :
    mapPos e assoc e.fromPos = e.fromPos ∧ mapPos e assoc e.toPos = e.fromPos + e.ins := by
  constructor <;> cases assoc <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-- Strict interior points of a replacement use the bias. -/
theorem mapPos_interior (e : Edit) (pos : Nat) (h1 : e.fromPos < pos) (h2 : pos < e.toPos) :
    mapPos e .before pos = e.fromPos ∧ mapPos e .after pos = e.fromPos + e.ins := by
  constructor <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-- A pure insertion point uses the bias. -/
theorem mapPos_insertion_point (e : Edit) (h : e.fromPos = e.toPos) :
    mapPos e .before e.fromPos = e.fromPos ∧ mapPos e .after e.fromPos = e.fromPos + e.ins := by
  constructor <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-! ### Marks -/

/-- A mark over `[fromPos, toPos)`; `style` stands for every other field, which
mapping never touches; `hasMinWidth` is the presence of a minimum width. -/
structure Mark where
  fromPos     : Nat
  toPos       : Nat
  hasMinWidth : Bool
  style       : Nat
  deriving Repr, DecidableEq

def Mark.Wf (m : Mark) (len : Nat) : Prop :=
  m.fromPos ≤ m.toPos ∧ m.toPos ≤ len

/-- `Mark::map_through`: start with After, end with Before; drop iff the mapped
endpoints do not increase and no minimum width is present. -/
def mapMark (e : Edit) (m : Mark) : Option Mark :=
  if mapPos e .before m.toPos ≤ mapPos e .after m.fromPos ∧ m.hasMinWidth = false then
    none
  else
    some { m with
      fromPos := mapPos e .after m.fromPos
      toPos   := max (mapPos e .after m.fromPos) (mapPos e .before m.toPos) }

/-- Delete `[1, 6)` over `[2, 5)` leaves no mark (Rust fixture). -/
theorem rust_fixture_delete_drops :
    mapMark ⟨1, 6, 0⟩ ⟨2, 5, false, 0⟩ = none := by
  decide

/-- Collapse: mapped endpoints that do not increase drop a mark without width. -/
theorem mapMark_collapse (e : Edit) (m : Mark)
    (h : mapPos e .before m.toPos ≤ mapPos e .after m.fromPos)
    (hw : m.hasMinWidth = false) :
    mapMark e m = none := by
  unfold mapMark
  rw [ite_eq_left ⟨h, hw⟩]

/-- Minimum-width retention: a mark with a width is never dropped, and its style
and width flag are unchanged. -/
theorem mapMark_keeps_minWidth (e : Edit) (m : Mark) (hw : m.hasMinWidth = true) :
    ∃ m', mapMark e m = some m' ∧ m'.hasMinWidth = true ∧ m'.style = m.style := by
  have hn : ¬ (mapPos e .before m.toPos ≤ mapPos e .after m.fromPos ∧ m.hasMinWidth = false) := by
    intro h
    have h2 := h.2
    simp [hw] at h2
  unfold mapMark
  rw [ite_eq_right hn]
  exact ⟨_, rfl, hw, rfl⟩

/-- A kept mark is ordered, within the new document, and keeps its style. -/
theorem mapMark_wf (len : Nat) (e : Edit) (m m' : Mark)
    (he : e.Wf len) (hm : m.Wf len) (hmap : mapMark e m = some m') :
    m'.Wf (newLen len e) := by
  rcases hm with ⟨h1, h2⟩
  unfold mapMark at hmap
  split at hmap
  · cases hmap
  · injection hmap with heq
    subst heq
    refine ⟨Nat.le_max_left _ _, ?_⟩
    have hf := mapPos_le_newLen e .after len m.fromPos he (by omega)
    have ht := mapPos_le_newLen e .before len m.toPos he h2
    exact Nat.max_le.mpr ⟨hf, ht⟩

theorem mapMark_style (e : Edit) (m m' : Mark) (hmap : mapMark e m = some m') :
    m'.style = m.style ∧ m'.hasMinWidth = m.hasMinWidth := by
  unfold mapMark at hmap
  split at hmap
  · cases hmap
  · injection hmap with heq
    subst heq
    exact ⟨rfl, rfl⟩

/-! ### Line anchors -/

/-- Drop iff strictly inside the replaced range; survivors map with Before. -/
def mapAnchor (e : Edit) (pos : Nat) : Option Nat :=
  if e.fromPos < pos ∧ pos < e.toPos then none else some (mapPos e .before pos)

theorem mapAnchor_drop (e : Edit) (pos : Nat) (h : e.fromPos < pos ∧ pos < e.toPos) :
    mapAnchor e pos = none := by
  unfold mapAnchor
  rw [ite_eq_left h]

theorem mapAnchor_survives (e : Edit) (pos : Nat) (h : ¬ (e.fromPos < pos ∧ pos < e.toPos)) :
    mapAnchor e pos = some (mapPos e .before pos) := by
  unfold mapAnchor
  rw [ite_eq_right h]

/-- Anchors at or outside either end of the edit survive (including both ends of a replacement). -/
theorem mapAnchor_boundary_survives (e : Edit) (pos : Nat)
    (h : pos ≤ e.fromPos ∨ e.toPos ≤ pos) :
    ∃ q, mapAnchor e pos = some q := by
  refine ⟨mapPos e .before pos, mapAnchor_survives e pos ?_⟩
  omega

theorem mapAnchor_wf (len : Nat) (e : Edit) (pos q : Nat)
    (he : e.Wf len) (hp : pos ≤ len) (hmap : mapAnchor e pos = some q) :
    q ≤ newLen len e := by
  unfold mapAnchor at hmap
  split at hmap
  · cases hmap
  · injection hmap with heq
    subst heq
    exact mapPos_le_newLen e .before len pos he hp

/-! ### Precedence: the last present value wins, starting from a required default -/

/-- Rust `mark.or(line).or(syntax).unwrap_or(default)`. -/
def resolvePlain {α : Type} (d : α) (syn line mark : Option α) : α :=
  match mark with
  | some c => c
  | none =>
    match line with
    | some c => c
    | none =>
      match syn with
      | some c => c
      | none => d

/-- Rust `mark.or(line).or(inline).or(block).or(syntax).unwrap_or(default)`. -/
def resolveRich {α : Type} (d : α) (syn blk inl line mark : Option α) : α :=
  match mark with
  | some c => c
  | none =>
    match line with
    | some c => c
    | none =>
      match inl with
      | some c => c
      | none =>
        match blk with
        | some c => c
        | none =>
          match syn with
          | some c => c
          | none => d

/-- The reference semantics: scan the chain in increasing priority. -/
def lastPresent {α : Type} (d : α) : List (Option α) → α
  | [] => d
  | x :: xs =>
    lastPresent (match x with
      | some v => v
      | none => d) xs

theorem resolvePlain_eq_lastPresent {α : Type} (d : α) (s l m : Option α) :
    resolvePlain d s l m = lastPresent d [s, l, m] := by
  cases s <;> cases l <;> cases m <;> rfl

theorem resolveRich_eq_lastPresent {α : Type} (d : α) (s b i l m : Option α) :
    resolveRich d s b i l m = lastPresent d [s, b, i, l, m] := by
  cases s <;> cases b <;> cases i <;> cases l <;> cases m <;> rfl

/-- Plain weight (default, line, mark) is the same chain without the syntax slot. -/
def resolvePlainWeight {α : Type} (d : α) (line mark : Option α) : α :=
  resolvePlain d none line mark

theorem resolvePlainWeight_eq_lastPresent {α : Type} (d : α) (l m : Option α) :
    resolvePlainWeight d l m = lastPresent d [l, m] := by
  cases l <;> cases m <;> rfl

theorem resolvePlain_mark_wins {α : Type} (d : α) (s l : Option α) (c : α) :
    resolvePlain d s l (some c) = c := rfl

theorem resolvePlain_line_over_syntax {α : Type} (d : α) (s : Option α) (c : α) :
    resolvePlain d s (some c) none = c := rfl

theorem resolvePlain_syntax_over_default {α : Type} (d : α) (c : α) :
    resolvePlain d (some c) none none = c := rfl

theorem resolvePlain_fallback {α : Type} (d : α) :
    resolvePlain d none none none = d := rfl

theorem resolveRich_mark_wins {α : Type} (d : α) (s b i l : Option α) (c : α) :
    resolveRich d s b i l (some c) = c := rfl

theorem resolveRich_line_over_inline {α : Type} (d : α) (s b i : Option α) (c : α) :
    resolveRich d s b i (some c) none = c := rfl

theorem resolveRich_inline_over_block {α : Type} (d : α) (s b : Option α) (c : α) :
    resolveRich d s b (some c) none none = c := rfl

theorem resolveRich_block_over_syntax {α : Type} (d : α) (s : Option α) (c : α) :
    resolveRich d s (some c) none none none = c := rfl

theorem resolveRich_syntax_over_default {α : Type} (d : α) (c : α) :
    resolveRich d (some c) none none none none = c := rfl

theorem resolveRich_fallback {α : Type} (d : α) :
    resolveRich d none none none none none = d := rfl

theorem resolvePlainWeight_mark_wins {α : Type} (d : α) (l : Option α) (c : α) :
    resolvePlainWeight d l (some c) = c := rfl

theorem resolvePlainWeight_line_over_default {α : Type} (d : α) (c : α) :
    resolvePlainWeight d (some c) none = c := rfl

theorem resolvePlainWeight_fallback {α : Type} (d : α) :
    resolvePlainWeight d none none = d := rfl

/-! ### Fixed-point opacity (1000 = 1.0) -/

def combineOpacity (a b : Nat) : Nat :=
  (a * b) / 1000

/-- Inputs are clamped to the unit interval first. -/
def combineClamped (a b : Nat) : Nat :=
  combineOpacity (min a 1000) (min b 1000)

theorem combineOpacity_le (a b : Nat) (ha : a ≤ 1000) (hb : b ≤ 1000) :
    combineOpacity a b ≤ 1000 := by
  unfold combineOpacity
  have hmul : a * b ≤ 1000 * 1000 := Nat.mul_le_mul ha hb
  omega

theorem combineOpacity_comm (a b : Nat) :
    combineOpacity a b = combineOpacity b a := by
  simp [combineOpacity, Nat.mul_comm]

theorem combineOpacity_one (a : Nat) :
    combineOpacity a 1000 = a := by
  simp [combineOpacity]

theorem combineClamped_le (a b : Nat) : combineClamped a b ≤ 1000 :=
  combineOpacity_le (min a 1000) (min b 1000) (Nat.min_le_right _ _) (Nat.min_le_right _ _)

theorem combineClamped_comm (a b : Nat) : combineClamped a b = combineClamped b a :=
  combineOpacity_comm (min a 1000) (min b 1000)

theorem combineClamped_one (a : Nat) (ha : a ≤ 1000) : combineClamped a 1000 = a := by
  unfold combineClamped
  have h : min a 1000 = a := Nat.min_eq_left ha
  have h2 : min (1000 : Nat) 1000 = 1000 := Nat.min_self 1000
  rw [h, h2]
  exact combineOpacity_one a

end Emaki.Decor
