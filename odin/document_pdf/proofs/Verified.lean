/-
  odin/document_pdf proofs: coordinate and lifetime rules of the mounted panel.

  Boxes are half open, like `Irect` in geometry.odin. The theorems state that
  translation commutes with intersection, that the inverse translation takes
  every admitted point back into the original full slot and published clip,
  that a generation advance is strict and never wraps, and that a newer
  generation or a terminal release excludes every earlier receipt.

  Covered by native tests and not by these theorems: binary floating point
  conversion, the empty box canonical form of the Odin intersection (only its
  membership is stated here), GPU completion and text extraction.
  No axioms, `sorry` or `native_decide`.
-/

namespace Emaki.DocumentPdf

structure Box where
  x0 : Int
  y0 : Int
  x1 : Int
  y1 : Int

def Box.mem (b : Box) (x y : Int) : Prop :=
  b.x0 ≤ x ∧ x < b.x1 ∧ b.y0 ≤ y ∧ y < b.y1

def inter (a b : Box) : Box :=
  ⟨max a.x0 b.x0, max a.y0 b.y0, min a.x1 b.x1, min a.y1 b.y1⟩

def shift (b : Box) (dx dy : Int) : Box :=
  ⟨b.x0 + dx, b.y0 + dy, b.x1 + dx, b.y1 + dy⟩

/-- The visible box of one slot: both translated by the panel origin once, then cut
by the pane and the target. -/
def clipAdmit (slot pub pane target : Box) (ox oy : Int) : Box :=
  inter (inter (shift slot ox oy) (shift pub ox oy)) (inter pane target)

theorem mem_inter (a b : Box) (x y : Int) :
    (inter a b).mem x y ↔ a.mem x y ∧ b.mem x y := by
  simp only [Box.mem, inter]
  constructor
  · intro h
    omega
  · intro h
    omega

theorem mem_shift (b : Box) (dx dy x y : Int) :
    (shift b dx dy).mem (x + dx) (y + dy) ↔ b.mem x y := by
  simp only [Box.mem, shift]
  constructor
  · intro h
    omega
  · intro h
    omega

theorem shift_inter (a b : Box) (dx dy : Int) :
    shift (inter a b) dx dy = inter (shift a dx dy) (shift b dx dy) := by
  cases a
  cases b
  simp only [shift, inter, Box.mk.injEq]
  refine ⟨?_, ?_, ?_, ?_⟩ <;> omega

theorem admit_inverse {slot pub pane target : Box} {ox oy x y : Int}
    (h : (clipAdmit slot pub pane target ox oy).mem x y) :
    slot.mem (x - ox) (y - oy) ∧ pub.mem (x - ox) (y - oy) := by
  unfold clipAdmit at h
  rw [mem_inter, mem_inter] at h
  obtain ⟨⟨hs, hp⟩, _⟩ := h
  have e1 : x = (x - ox) + ox := by omega
  have e2 : y = (y - oy) + oy := by omega
  rw [e1, e2] at hs hp
  exact ⟨(mem_shift slot ox oy (x - ox) (y - oy)).mp hs,
    (mem_shift pub ox oy (x - ox) (y - oy)).mp hp⟩

theorem admit_in_pane {slot pub pane target : Box} {ox oy x y : Int}
    (h : (clipAdmit slot pub pane target ox oy).mem x y) :
    pane.mem x y ∧ target.mem x y := by
  unfold clipAdmit at h
  rw [mem_inter] at h
  exact (mem_inter pane target x y).mp h.2

/-- Shared edges belong to exactly one side of a half open split. -/
theorem shared_edge_exclusive (a b : Box) (x y : Int) (h : a.x1 = b.x0) :
    ¬ (a.mem x y ∧ b.mem x y) := by
  unfold Box.mem
  omega

def maxU : Nat := 18446744073709551615

/-- The checked monotone counter. -/
def advance (g : Nat) : Option Nat :=
  if g = maxU then none else some (g + 1)

theorem advance_exhausted : advance maxU = none := by
  simp [advance]

theorem advance_strict {g g' : Nat} (hb : g ≤ maxU) (h : advance g = some g') :
    g < g' ∧ g' ≤ maxU := by
  unfold advance at h
  by_cases hg : g = maxU
  · simp [hg] at h
  · simp [hg] at h
    omega

theorem advance_ne {g g' : Nat} (h : advance g = some g') : g ≠ g' := by
  unfold advance at h
  by_cases hg : g = maxU
  · simp [hg] at h
  · simp [hg] at h
    omega

structure Receipt where
  gen : Nat
  released : Bool

/-- A receipt is accepted only for the exact generation of a live panel. -/
def valid (r cur : Receipt) : Prop :=
  r.released = false ∧ cur.released = false ∧ r.gen = cur.gen

theorem advance_excludes_prior {g g' : Nat} (h : advance g = some g') :
    ¬ valid ⟨g, false⟩ ⟨g', false⟩ := by
  intro hv
  unfold valid at hv
  have hne := advance_ne h
  exact hne hv.2.2

theorem release_excludes (r cur : Receipt) (h : cur.released = true) :
    ¬ valid r cur := by
  intro hv
  unfold valid at hv
  rw [h] at hv
  exact Bool.noConfusion hv.2.1

theorem released_receipt_never_valid (r cur : Receipt) (h : r.released = true) :
    ¬ valid r cur := by
  intro hv
  unfold valid at hv
  rw [h] at hv
  exact Bool.noConfusion hv.1

end Emaki.DocumentPdf
