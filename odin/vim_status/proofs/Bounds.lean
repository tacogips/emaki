import Std

namespace VimStatus

-- Integer pixel bands after the border; the caller bounds border by height.
def padding (below desired : Nat) : Nat :=
  if below = 0 then 0 else min desired ((below - 1) / 2)

theorem padding_fits (below desired : Nat) (h : 0 < below) :
    2 * padding below desired < below := by
  simp only [padding, Nat.ne_of_gt h, ↓reduceIte]
  have hm : min desired ((below - 1) / 2) ≤ (below - 1) / 2 := Nat.min_le_right ..
  omega

theorem band_order (seam border height desired : Nat)
    (h : seam + border ≤ height) :
    seam + border + padding (height - seam - border) desired ≤
      height - padding (height - seam - border) desired := by
  by_cases hz : height - seam - border = 0
  · simp [padding, hz]; omega
  · have hp := padding_fits (height - seam - border) desired (by omega)
    omega

-- A scalar is accepted only when its source width fits the remaining budget.
theorem text_budget (used width budget : Nat) (h : used ≤ budget)
    (fits : width ≤ budget - used) : used + width ≤ budget := by omega

theorem retry_decreases (n : Nat) (h : 1 < n) : n / 2 < n := by omega

#print axioms padding_fits
#print axioms band_order
#print axioms text_budget
#print axioms retry_decreases
end VimStatus

namespace VimStatus

-- Integer contract for bar_cells after pixel rounding.  The logical intervals
-- are [outer, leftEnd), [messageStart, messageEnd), and [pendingStart, right).
def cellBounds (width outer leftDemand pendingDemand minLeft desiredGap : Nat) :
    Nat × Nat × Nat × Nat × Nat × Nat :=
  let available := width - 2 * outer
  let ld := min leftDemand width
  let pd := min pendingDemand width
  let left := min (min available ld) minLeft
  let pending := min (available - left) pd
  let slack := available - left - pending
  let gap := min (slack / 2) desiredGap
  let extra := min (slack - 2 * gap) (ld - left)
  let leftEnd := outer + left + extra
  let pendingStart := width - outer - pending
  (outer, leftEnd, leftEnd + gap, pendingStart - gap, pendingStart, width - outer)

theorem cells_ordered (width outer ld pd minLeft desiredGap : Nat)
    (houter : 2 * outer ≤ width) :
    let (a, b, c, d, e, f) := cellBounds width outer ld pd minLeft desiredGap
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ e ∧ e ≤ f ∧ f ≤ width := by
  simp only [cellBounds]
  have hl₁ : min (min (width - 2 * outer) (min ld width)) minLeft ≤ width - 2 * outer :=
    Nat.le_trans (Nat.min_le_left ..) (Nat.min_le_left ..)
  have hp := Nat.min_le_left (width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft) (min pd width)
  have hg := Nat.min_le_left ((width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft - min (width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft) (min pd width)) / 2) desiredGap
  have hx := Nat.min_le_left (width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft - min (width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft) (min pd width) - 2 * min ((width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft - min (width - 2 * outer - min (min (width - 2 * outer) (min ld width)) minLeft) (min pd width)) / 2) desiredGap) (min ld width - min (min (width - 2 * outer) (min ld width)) minLeft)
  omega

-- A cut made at a scalar boundary is maximal when the next scalar does not fit.
theorem scalar_cut_maximal (used next budget : Nat)
    (hused : used ≤ budget) (hnext : budget - used < next) :
    budget < used + next := by omega

theorem delimiter_capacity (label : Nat) (h : label ≤ 506) : label + 6 ≤ 512 := by omega

theorem pixel_charge (width height limit : Nat)
    (h : width * height ≤ limit / 4) : width * height * 4 ≤ limit := by omega

#print axioms cells_ordered
#print axioms scalar_cut_maximal
#print axioms delimiter_capacity
#print axioms pixel_charge
end VimStatus

namespace VimStatus

-- Abstract the decoder as source widths and the sanitizer as output widths.
-- The latter never expands a scalar: replacing a control with one ASCII byte
-- can only shorten its encoding. This proves the aggregate capacity bound;
-- decoder correctness and correspondence with Odin are separate obligations.
inductive BoundedEncoding : List (Nat × Nat) → Nat → Nat → Prop
  | nil : BoundedEncoding [] 0 0
  | cons {source output tailSource tailOutput : Nat} {tail : List (Nat × Nat)} :
      output ≤ source → BoundedEncoding tail tailSource tailOutput →
      BoundedEncoding ((source, output) :: tail) (source + tailSource) (output + tailOutput)

theorem encoding_never_expands {xs : List (Nat × Nat)} {source output : Nat}
    (h : BoundedEncoding xs source output) : output ≤ source := by
  induction h with
  | nil => simp
  | cons hscalar _ ih => omega

theorem encoding_fits_buffer {xs : List (Nat × Nat)} {source output budget : Nat}
    (h : BoundedEncoding xs source output) (hbudget : source ≤ budget) :
    output ≤ budget := by
  exact Nat.le_trans (encoding_never_expands h) hbudget

#print axioms encoding_never_expands
#print axioms encoding_fits_buffer
end VimStatus

namespace VimStatus

-- Projected seams partition a pixel target exactly, including a one-pixel
-- target. This is conditional on the floating-point projection being checked.
theorem projected_partition (height seam : Nat) (h : seam ≤ height) :
    seam + (height - seam) = height := by omega

theorem projected_bar_nonempty (height seam : Nat) (h : seam < height) :
    0 < height - seam := by omega

-- Half-open clipping preserves ordering and cannot extend either endpoint
-- past the target. Intersection can be empty when its source is outside.
def clipInterval (lo hi limit : Nat) : Nat × Nat :=
  (min lo limit, min hi limit)

theorem clip_ordered (lo hi limit : Nat) (h : lo ≤ hi) :
    let (a, b) := clipInterval lo hi limit
    a ≤ b ∧ b ≤ limit := by
  simp only [clipInterval]
  exact ⟨Nat.le_min.mpr ⟨Nat.le_trans (Nat.min_le_left lo limit) h, Nat.min_le_right lo limit⟩, Nat.min_le_right hi limit⟩

-- A rejected append leaves a fixed caller buffer untouched; successful
-- appends require the sum to fit before writing any byte.
theorem append_fits (used added capacity : Nat)
    (hused : used ≤ capacity) (hadded : added ≤ capacity - used) :
    used + added ≤ capacity := by omega

theorem retry_strict (n next : Nat)
    (hnext : 0 < next) (hcut : next ≤ n / 2) :
    0 < next ∧ next < n := by omega

#print axioms projected_partition
#print axioms projected_bar_nonempty
#print axioms clip_ordered
#print axioms append_fits
#print axioms retry_strict
end VimStatus

namespace VimStatus

-- Once a positive region remains below the border, the selected text band
-- contains at least one pixel and lies entirely inside that region.
theorem positive_text_band (seam border height desired : Nat)
    (h : seam + border < height) :
    seam + border ≤ seam + border + padding (height - seam - border) desired ∧
    seam + border + padding (height - seam - border) desired <
      height - padding (height - seam - border) desired ∧
    height - padding (height - seam - border) desired ≤ height := by
  have hp := padding_fits (height - seam - border) desired (by omega)
  omega

-- When the border consumes the entire bar there is no text band, so no
-- shaping or glyph draw is needed.
theorem empty_text_band (seam border height desired : Nat)
    (h : seam + border = height) :
    seam + border + padding (height - seam - border) desired =
      height - padding (height - seam - border) desired := by
  have hz : height - seam - border = 0 := by omega
  simp [padding, hz, h]

#print axioms positive_text_band
#print axioms empty_text_band
end VimStatus

namespace VimStatus

-- Scalar widths are already decoded at the selected edge. Selection stops at
-- the first scalar that cannot fit; it never skips it to fill unused space.
def selectWidths : Nat → List Nat → List Nat
  | _, [] => []
  | budget, width :: rest =>
    if width ≤ budget ∧ 0 < budget then
      width :: selectWidths (budget - width) rest
    else []

def widthsSum : List Nat → Nat
  | [] => 0
  | x :: xs => x + widthsSum xs

theorem selected_widths_fit (budget : Nat) (xs : List Nat) :
    widthsSum (selectWidths budget xs) ≤ budget := by
  induction xs generalizing budget with
  | nil => simp [selectWidths, widthsSum]
  | cons x xs ih =>
    simp only [selectWidths]
    split
    · rename_i h
      simp only [widthsSum]
      have ht := ih (budget - x)
      omega
    · simp [widthsSum]

theorem selected_widths_prefix (budget : Nat) (xs : List Nat) :
    ∃ rest, xs = selectWidths budget xs ++ rest := by
  induction xs generalizing budget with
  | nil => exact ⟨[], rfl⟩
  | cons x xs ih =>
    simp only [selectWidths]
    split
    · obtain ⟨rest, hr⟩ := ih (budget - x)
      exact ⟨rest, congrArg (List.cons x) hr⟩
    · exact ⟨x :: xs, rfl⟩

theorem selection_stops_at_zero (xs : List Nat) : selectWidths 0 xs = [] := by
  cases xs <;> simp [selectWidths]

#print axioms selected_widths_fit
#print axioms selected_widths_prefix
#print axioms selection_stops_at_zero
end VimStatus

namespace VimStatus

-- bar_bands clamps the rounded border to the bar's height before calculating
-- the padding.  This discharges the integer precondition of band_order for
-- every valid seam, including a zero-height bar and an oversized border.
theorem clamped_band_order (seam height desiredBorder desiredPad : Nat)
    (h : seam ≤ height) :
    let border := min (height - seam) desiredBorder
    seam ≤ seam + border ∧
    seam + border ≤ seam + border + padding (height - seam - border) desiredPad ∧
    seam + border + padding (height - seam - border) desiredPad ≤
      height - padding (height - seam - border) desiredPad ∧
    height - padding (height - seam - border) desiredPad ≤ height := by
  have hb := Nat.min_le_left (height - seam) desiredBorder
  have ho := band_order seam (min (height - seam) desiredBorder) height desiredPad (by omega)
  simp only
  omega

#print axioms clamped_band_order
end VimStatus

namespace VimStatus

-- If selection stops before the input ends, the next scalar did not fit in
-- the remaining budget (or the budget was exhausted). No later scalar may be
-- selected in its place.
theorem selection_next_does_not_fit (budget : Nat) (xs : List Nat) :
    ∀ rest, xs = selectWidths budget xs ++ rest → rest ≠ [] →
      budget - widthsSum (selectWidths budget xs) = 0 ∨
        budget - widthsSum (selectWidths budget xs) < rest.head! := by
  induction xs generalizing budget with
  | nil =>
    intro rest h hr
    simp [selectWidths] at h
    exact (hr h).elim
  | cons x xs ih =>
    intro rest h hr
    by_cases fit : x ≤ budget ∧ 0 < budget
    · simp only [selectWidths, ite_eq_left fit] at h ⊢
      simp only [List.cons_append, List.cons.injEq] at h
      have tail := ih (budget - x) rest h.2 hr
      simp only [widthsSum]
      omega
    · simp only [selectWidths, ite_eq_right fit] at h ⊢
      simp only [List.nil_append] at h
      subst rest
      simp only [widthsSum, Nat.sub_zero, List.head!]
      omega

#print axioms selection_next_does_not_fit
end VimStatus

namespace VimStatus

-- Each ordinary Too_Large retry has at most half the previous byte length.
-- Ten consecutive such reductions cannot all remain nonempty from a 512-byte
-- candidate; the separate single-byte fallback is therefore bounded as well.
theorem retry_chain_bounded (n0 n1 n2 n3 n4 n5 n6 n7 n8 n9 n10 : Nat)
    (h0 : n0 ≤ 512)
    (h1 : n1 ≤ n0 / 2) (h2 : n2 ≤ n1 / 2)
    (h3 : n3 ≤ n2 / 2) (h4 : n4 ≤ n3 / 2)
    (h5 : n5 ≤ n4 / 2) (h6 : n6 ≤ n5 / 2)
    (h7 : n7 ≤ n6 / 2) (h8 : n8 ≤ n7 / 2)
    (h9 : n9 ≤ n8 / 2) (h10 : n10 ≤ n9 / 2) : n10 = 0 := by
  omega

#print axioms retry_chain_bounded
end VimStatus

namespace VimStatus

-- The sanitizer in bounded_text replaces the listed control scalars by one
-- ASCII space and copies all other encoded scalars.  Width is the source UTF-8
-- encoding width; valid scalar encodings have a positive width.
def sanitizedWidth (scalar width : Nat) : Nat :=
  if scalar ≤ 0x1f ∨ (0x7f ≤ scalar ∧ scalar ≤ 0x9f) ∨
      scalar = 0x2028 ∨ scalar = 0x2029 then 1 else width

theorem sanitized_scalar_never_expands (scalar width : Nat) (h : 0 < width) :
    sanitizedWidth scalar width ≤ width := by
  unfold sanitizedWidth
  split <;> omega

-- Replacing a control scalar cannot make a selected sequence exceed its
-- source-byte budget. Decoder validity and the selection loop remain separate.
theorem sanitized_sequence_fits (xs : List (Nat × Nat)) (budget : Nat)
    (positive : ∀ x ∈ xs, 0 < x.2)
    (fits : (xs.map Prod.snd).sum ≤ budget) :
    (xs.map (fun x => sanitizedWidth x.1 x.2)).sum ≤ budget := by
  have bounded : (xs.map (fun x => sanitizedWidth x.1 x.2)).sum ≤
      (xs.map Prod.snd).sum := by
    clear fits
    induction xs with
    | nil => simp
    | cons x rest ih =>
      have hp : 0 < x.2 := positive x (by simp)
      have hr : ∀ y ∈ rest, 0 < y.2 := by
        intro y hy
        exact positive y (by simp [hy])
      simp only [List.map_cons, List.sum_cons]
      have hs := sanitized_scalar_never_expands x.1 x.2 hp
      have ht := ih hr
      omega
  exact Nat.le_trans bounded fits

-- Model selection and sanitization together over the same scalar-width pairs.
-- This is still conditional on the decoder supplying these pairs correctly.
def selectScalars : Nat → List (Nat × Nat) → List (Nat × Nat)
  | _, [] => []
  | budget, x :: rest =>
    if x.2 ≤ budget ∧ 0 < budget then
      x :: selectScalars (budget - x.2) rest
    else []

theorem selected_sanitized_fits (budget : Nat) (xs : List (Nat × Nat))
    (positive : ∀ x ∈ xs, 0 < x.2) :
    ((selectScalars budget xs).map (fun x => sanitizedWidth x.1 x.2)).sum ≤ budget := by
  induction xs generalizing budget with
  | nil => simp [selectScalars]
  | cons x rest ih =>
    have hp : 0 < x.2 := positive x (by simp)
    have hr : ∀ y ∈ rest, 0 < y.2 := by
      intro y hy
      exact positive y (by simp [hy])
    simp only [selectScalars]
    split
    next h =>
      simp only [List.map_cons, List.sum_cons]
      have hw := sanitized_scalar_never_expands x.1 x.2 hp
      have ht := ih (budget - x.2) hr
      omega
    next => simp

#print axioms sanitized_scalar_never_expands
#print axioms sanitized_sequence_fits
#print axioms selected_sanitized_fits
end VimStatus

namespace VimStatus

-- The selected source widths fit the byte budget, and sanitization does not
-- expand them. This composes the two abstract bounds without assuming that
-- the UTF-8 decoder or Odin loop has already been verified.
theorem selected_encoding_fits (budget : Nat) (widths : List Nat)
    (encoding : List (Nat × Nat)) (output : Nat)
    (h : BoundedEncoding encoding (widthsSum (selectWidths budget widths)) output) :
    output ≤ budget := by
  exact encoding_fits_buffer h (selected_widths_fit budget widths)

#print axioms selected_encoding_fits
end VimStatus


namespace VimStatus

-- bar_cells chooses the outer margin by clamping its rounded demand to a
-- quarter of the target width. This establishes cells_ordered's precondition
-- for every natural width, including tiny windows.
theorem clamped_cells_ordered (width outerDemand ld pd minLeft desiredGap : Nat) :
    let (a, b, c, d, e, f) := cellBounds width (min outerDemand (width / 4)) ld pd minLeft desiredGap
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ e ∧ e ≤ f ∧ f ≤ width := by
  apply cells_ordered
  have h := Nat.min_le_right outerDemand (width / 4)
  omega

-- Suffix selection examines scalars from the right. Reversing their widths
-- lets the same stopping rule apply; restoring the original order cannot
-- change the byte charge. This abstracts decoding, not its implementation.
def selectSuffixWidths (budget : Nat) (xs : List Nat) : List Nat :=
  (selectWidths budget xs.reverse).reverse

theorem selected_suffix_fits (budget : Nat) (xs : List Nat) :
    widthsSum (selectSuffixWidths budget xs) ≤ budget := by
  have sum_eq : ∀ ys : List Nat, widthsSum ys = ys.sum := by
    intro ys
    induction ys with
    | nil => rfl
    | cons x rest ih => simp [widthsSum, ih]
  simp only [selectSuffixWidths, sum_eq, List.sum_reverse]
  simpa [sum_eq] using selected_widths_fit budget xs.reverse

theorem selected_suffix_is_suffix (budget : Nat) (xs : List Nat) :
    ∃ before, xs = before ++ selectSuffixWidths budget xs := by
  obtain ⟨rest, h⟩ := selected_widths_prefix budget xs.reverse
  refine ⟨rest.reverse, ?_⟩
  have hr := congrArg List.reverse h
  simpa [selectSuffixWidths] using hr

-- The next width examined from the right cannot fit in the remaining budget.
-- This is a property of decoded widths; it does not prove UTF-8 decoding.
theorem suffix_next_does_not_fit (budget : Nat) (xs before : List Nat)
    (h : xs = before ++ selectSuffixWidths budget xs) (hne : before ≠ []) :
    budget - widthsSum (selectSuffixWidths budget xs) = 0 ∨
      budget - widthsSum (selectSuffixWidths budget xs) < before.reverse.head! := by
  have reversed := congrArg List.reverse h
  have decomposition : xs.reverse = selectWidths budget xs.reverse ++ before.reverse := by
    simpa [selectSuffixWidths] using reversed
  have nonempty : before.reverse ≠ [] := by simpa using hne
  have stop := selection_next_does_not_fit budget xs.reverse before.reverse decomposition nonempty
  have sum_reverse : ∀ ys : List Nat, widthsSum ys.reverse = widthsSum ys := by
    intro ys
    have sum_eq : ∀ zs : List Nat, widthsSum zs = zs.sum := by
      intro zs
      induction zs with
      | nil => rfl
      | cons x rest ih => simp [widthsSum, ih]
    simp [sum_eq]
  simpa [selectSuffixWidths, sum_reverse] using stop

#print axioms selected_suffix_fits
#print axioms selected_suffix_is_suffix
#print axioms suffix_next_does_not_fit

#print axioms clamped_cells_ordered
end VimStatus

namespace VimStatus

-- Suffix selection uses the same scalar budget as prefix selection, with the
-- scalar order reversed before selection. Sanitization is applied only after
-- restoring the original order; reversing does not change the byte charge.
def selectSuffixScalars (budget : Nat) (xs : List (Nat × Nat)) : List (Nat × Nat) :=
  (selectScalars budget xs.reverse).reverse

theorem selected_suffix_sanitized_fits (budget : Nat) (xs : List (Nat × Nat))
    (positive : ∀ x ∈ xs, 0 < x.2) :
    ((selectSuffixScalars budget xs).map (fun x => sanitizedWidth x.1 x.2)).sum ≤ budget := by
  have hp : ∀ x ∈ xs.reverse, 0 < x.2 := by
    intro x hx
    exact positive x (by simpa using hx)
  have h := selected_sanitized_fits budget xs.reverse hp
  simpa [selectSuffixScalars, List.map_reverse, List.sum_reverse] using h

#print axioms selected_suffix_sanitized_fits
end VimStatus
