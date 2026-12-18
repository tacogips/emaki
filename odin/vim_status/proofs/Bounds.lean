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

-- prepare_text emits either one badge or at most one prefix and one body.
-- advance_pixels limits each advance to i32.max, and at scale <= 64 the
-- rounded badge padding on each side is at most 256 pixels.  On 64-bit macOS,
-- either left-demand accumulation is therefore representable before bar_cells
-- saturates the demand to the drawable width.  This is an arithmetic contract;
-- it assumes the stated run cardinality and floating-point conversion bounds.
theorem left_demand_fits_i64 (first second pad : Nat)
    (hfirst : first ≤ 2147483647) (hsecond : second ≤ 2147483647)
    (hpad : pad ≤ 256) :
    first + second ≤ 9223372036854775807 ∧
    first + 2 * pad ≤ 9223372036854775807 := by
  omega

#print axioms left_demand_fits_i64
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

private theorem allocation_order (width outer left pending gap extra : Nat)
    (houter : 2 * outer ≤ width)
    (hl : left ≤ width - 2 * outer)
    (hp : pending ≤ width - 2 * outer - left)
    (hg : gap ≤ (width - 2 * outer - left - pending) / 2)
    (hx : extra ≤ width - 2 * outer - left - pending - 2 * gap) :
    outer ≤ outer + left + extra ∧
    outer + left + extra ≤ outer + left + extra + gap ∧
    outer + left + extra + gap ≤ width - outer - pending - gap ∧
    width - outer - pending - gap ≤ width - outer - pending ∧
    width - outer - pending ≤ width - outer ∧ width - outer ≤ width := by
  omega

theorem cells_ordered (width outer ld pd minLeft desiredGap : Nat)
    (houter : 2 * outer ≤ width) :
    let (a, b, c, d, e, f) := cellBounds width outer ld pd minLeft desiredGap
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ e ∧ e ≤ f ∧ f ≤ width := by
  simp only [cellBounds]
  apply allocation_order width outer _ _ _ _ houter
  · exact Nat.le_trans (Nat.min_le_left ..) (Nat.min_le_left ..)
  · exact Nat.min_le_left ..
  · exact Nat.min_le_left ..
  · exact Nat.min_le_left ..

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

namespace VimStatus

-- After clamping the border, a positive remainder always leaves at least one
-- text pixel. This combines the caller's clamp with the strict band bound.
theorem clamped_positive_text_band (seam height desiredBorder desiredPad : Nat)
    (hseam : seam ≤ height)
    (hremaining : min (height - seam) desiredBorder < height - seam) :
    let border := min (height - seam) desiredBorder
    seam + border + padding (height - seam - border) desiredPad <
      height - padding (height - seam - border) desiredPad := by
  have h : seam + min (height - seam) desiredBorder < height := by omega
  exact (positive_text_band seam (min (height - seam) desiredBorder) height desiredPad h).2.1

#print axioms clamped_positive_text_band
end VimStatus

namespace VimStatus

-- During output construction, every completed prefix fits the same byte
-- budget as the whole selected run. This is conditional on valid decoded
-- scalar widths and the stated source-width positivity assumption.
theorem sanitized_prefix_fits (budget : Nat) (xs pre rest : List (Nat × Nat))
    (positive : ∀ x ∈ xs, 0 < x.2)
    (split : selectScalars budget xs = pre ++ rest) :
    (pre.map (fun x => sanitizedWidth x.1 x.2)).sum ≤ budget := by
  have whole := selected_sanitized_fits budget xs positive
  rw [split, List.map_append, List.sum_append] at whole
  omega

theorem sanitized_suffix_prefix_fits (budget : Nat) (xs pre rest : List (Nat × Nat))
    (positive : ∀ x ∈ xs, 0 < x.2)
    (split : selectSuffixScalars budget xs = pre ++ rest) :
    (pre.map (fun x => sanitizedWidth x.1 x.2)).sum ≤ budget := by
  have whole := selected_suffix_sanitized_fits budget xs positive
  rw [split, List.map_append, List.sum_append] at whole
  omega

#print axioms sanitized_prefix_fits
#print axioms sanitized_suffix_prefix_fits
end VimStatus

namespace VimStatus

-- A projected seam in the drawable partitions its rows exactly, including
-- the empty editor or bar cases. The projection itself is a separate premise.
theorem projected_rows_disjoint (height seam : Nat) (h : seam ≤ height) :
    seam + (height - seam) = height ∧
    (∀ row : Nat, row < height → (row < seam ∨ seam ≤ row)) ∧
    (∀ row : Nat, row < seam → ¬ seam ≤ row) := by
  constructor
  · omega
  constructor
  · intro row _; omega
  · intro row; omega

#print axioms projected_rows_disjoint
end VimStatus


namespace VimStatus

-- Besides ordering, the allocation must not create glyph space beyond either
-- requested run. These are integer bounds after the pixel demands are rounded.
private theorem allocation_demand (width outer left pending extra ld pd : Nat)
    (hl : left ≤ ld) (hp : pending ≤ pd)
    (hx : extra ≤ ld - left) :
    (outer + left + extra) - outer ≤ ld ∧
    (width - outer) - (width - outer - pending) ≤ pd := by
  omega

theorem cell_demand_bounds (width outer ld pd minLeft desiredGap : Nat) :
    let (a, b, _, _, e, f) := cellBounds width outer ld pd minLeft desiredGap
    b - a ≤ min ld width ∧ f - e ≤ min pd width := by
  simp only [cellBounds]
  apply allocation_demand width outer _ _ _ _ _
  · exact Nat.le_trans (Nat.min_le_left ..) (Nat.min_le_right ..)
  · exact Nat.min_le_right ..
  · exact Nat.min_le_right ..

#print axioms cell_demand_bounds
end VimStatus

namespace VimStatus

-- The two separators consume the same number of pixels.  This also proves
-- the subtraction used for the right separator cannot saturate at zero.
private theorem gap_equality (leftEnd pendingStart gap desired : Nat)
    (h : leftEnd + gap ≤ pendingStart - gap) (hg : gap ≤ desired) :
    (leftEnd + gap) - leftEnd = pendingStart - (pendingStart - gap) ∧
    (leftEnd + gap) - leftEnd ≤ desired := by
  omega

theorem cell_gaps_equal (width outer ld pd minLeft desiredGap : Nat)
    (houter : 2 * outer ≤ width) :
    let (_, b, c, d, e, _) := cellBounds width outer ld pd minLeft desiredGap
    c - b = e - d ∧ c - b ≤ desiredGap := by
  have ordered := cells_ordered width outer ld pd minLeft desiredGap houter
  simp only [cellBounds] at ordered ⊢
  apply gap_equality _ _ _ _ ordered.2.2.1
  exact Nat.min_le_right ..

#print axioms cell_gaps_equal
end VimStatus

namespace VimStatus

-- The selector stops at the first scalar that does not fit. If the UTF-8
-- decoder reports widths in 1..4, even that final examined scalar keeps the
-- total source bytes inspected within budget + 4. This is conditional on the
-- decoder's width contract and does not prove the Odin decoder itself.
theorem examined_scalar_bound (budget used next : Nat)
    (hused : used ≤ budget) (hwidth : next ≤ 4) :
    used + next ≤ budget + 4 := by omega

#print axioms examined_scalar_bound
end VimStatus

namespace VimStatus

-- prepare_text reserves three bytes on each side of the sanitized label.
-- Under the selector's 506-byte bound, each delimiter and final length fits.
theorem badge_buffer_bounds (labelLength : Nat) (h : labelLength ≤ 506) :
    3 + labelLength < 512 ∧ 4 + labelLength < 512 ∧
    5 + labelLength < 512 ∧ labelLength + 6 ≤ 512 := by
  omega

#print axioms badge_buffer_bounds
end VimStatus

namespace VimStatus

-- Every ordinary Too_Large retry is at most half the previous byte length.
-- Nine such retries take any 512-byte candidate to at most one byte; the
-- subsequent attempt is the single fallback. This bounds retry work, assuming
-- the production selector obeys its existing byte-budget contract.
theorem retry_halving_bound (n a b c d e f g h i : Nat)
    (hn : n ≤ 512) (ha : a ≤ n / 2) (hb : b ≤ a / 2)
    (hc : c ≤ b / 2) (hd : d ≤ c / 2) (he : e ≤ d / 2)
    (hf : f ≤ e / 2) (hg : g ≤ f / 2) (hh : h ≤ g / 2)
    (hi : i ≤ h / 2) : i ≤ 1 := by
  omega

#print axioms retry_halving_bound
end VimStatus

namespace VimStatus

-- bar_cells clamps its outer margin to width / 4.  Consequently the
-- precondition used by the cell ordering and gap theorems follows from the
-- production margin rule for every integer width, including tiny windows.
theorem clamped_outer_fits (width desired : Nat) :
    2 * min desired (width / 4) ≤ width := by
  have h := Nat.min_le_right desired (width / 4)
  omega

theorem production_cells_ordered (width desiredOuter ld pd minLeft desiredGap : Nat) :
    let (a, b, c, d, e, f) :=
      cellBounds width (min desiredOuter (width / 4)) ld pd minLeft desiredGap
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ e ∧ e ≤ f ∧ f ≤ width := by
  exact cells_ordered width _ ld pd minLeft desiredGap (clamped_outer_fits width desiredOuter)

#print axioms clamped_outer_fits
#print axioms production_cells_ordered
end VimStatus

namespace VimStatus

-- Combine the actual clamped margin rule with the independent interval and
-- demand contracts. This removes the caller's margin precondition: the cells
-- remain ordered, their two separators agree, and neither outer text cell can
-- exceed its requested advance, even when the drawable is very narrow.
theorem production_cells_contract (width desiredOuter ld pd minLeft desiredGap : Nat) :
    let (a, b, c, d, e, f) :=
      cellBounds width (min desiredOuter (width / 4)) ld pd minLeft desiredGap
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ e ∧ e ≤ f ∧ f ≤ width ∧
    c - b = e - d ∧ c - b ≤ desiredGap ∧
    b - a ≤ min ld width ∧ f - e ≤ min pd width := by
  have order := production_cells_ordered width desiredOuter ld pd minLeft desiredGap
  have gaps := cell_gaps_equal width (min desiredOuter (width / 4)) ld pd minLeft desiredGap
    (clamped_outer_fits width desiredOuter)
  have demands := cell_demand_bounds width (min desiredOuter (width / 4)) ld pd minLeft desiredGap
  simp only at order gaps demands ⊢
  exact ⟨order.1, order.2.1, order.2.2.1, order.2.2.2.1,
    order.2.2.2.2.1, order.2.2.2.2.2, gaps.1, gaps.2, demands.1, demands.2⟩

#print axioms production_cells_contract
end VimStatus

namespace VimStatus

-- The production band calculation after pixel rounding: the border demand
-- and padding demand are the rounded point values production computes from
-- the vertical scale.  Returns (borderLo, borderHi, textLo, textHi).
def prodBands (seam height borderDesired padDesired : Nat) : Nat × Nat × Nat × Nat :=
  let border := min (height - seam) borderDesired
  let below := height - seam - border
  let pad := padding below padDesired
  (seam, seam + border, seam + border + pad, height - pad)

-- Ordered bands for every seam at or below the height, with no caller
-- precondition on the border demand: production clamps the border to the
-- available bar height exactly as modeled here.
theorem production_bands_ordered (seam height borderDesired padDesired : Nat)
    (h : seam ≤ height) :
    let (a, b, c, d) := prodBands seam height borderDesired padDesired
    a ≤ b ∧ b ≤ c ∧ c ≤ d ∧ d ≤ height := by
  simp only [prodBands]
  have hborder : min (height - seam) borderDesired ≤ height - seam := Nat.min_le_left ..
  by_cases hz : height - seam - min (height - seam) borderDesired = 0
  · have hp : padding (height - seam - min (height - seam) borderDesired) padDesired = 0 := by
      simp [padding, hz]
    omega
  · have hp := padding_fits (height - seam - min (height - seam) borderDesired) padDesired (by omega)
    omega

-- The text band is nonempty exactly when pixels remain below the border.
theorem production_bands_text (seam height borderDesired padDesired : Nat)
    (h : seam ≤ height) :
    let (_, _, c, d) := prodBands seam height borderDesired padDesired
    (c < d ↔ height - seam - min (height - seam) borderDesired ≠ 0) ∧
    (height - seam - min (height - seam) borderDesired = 0 → c = d) := by
  simp only [prodBands]
  have hborder : min (height - seam) borderDesired ≤ height - seam := Nat.min_le_left ..
  constructor
  · constructor
    · intro hlt
      by_cases hz : height - seam - min (height - seam) borderDesired = 0
      · have hp : padding (height - seam - min (height - seam) borderDesired) padDesired = 0 := by
          simp [padding, hz]
        omega
      · exact hz
    · intro hne
      have hp := padding_fits (height - seam - min (height - seam) borderDesired) padDesired (by omega)
      omega
  · intro hz
    have hp : padding (height - seam - min (height - seam) borderDesired) padDesired = 0 := by
      simp [padding, hz]
    omega

-- Conversely, any pixel left below the border yields a positive text band.
theorem production_bands_positive (seam height borderDesired padDesired : Nat)
    (h : seam ≤ height)
    (hbelow : 0 < height - seam - min (height - seam) borderDesired) :
    let (_, _, c, d) := prodBands seam height borderDesired padDesired
    c < d := by
  have hband := production_bands_text seam height borderDesired padDesired h
  simp only at hband
  exact hband.1.mpr (by omega)

-- Concrete differential vectors.  Expected tuples are the frozen rows in
-- proofs/vectors.json (bar_bands / bar_cells sections), generated by
-- proofs/vectors.py from design.md; production must reproduce them.
example : prodBands 575 600 1 3 = (575, 576, 579, 597) := by decide
example : prodBands 10 11 1 3 = (10, 11, 11, 11) := by decide
example : prodBands 10 12 1 3 = (10, 11, 11, 12) := by decide
example : prodBands 10 14 1 3 = (10, 11, 12, 13) := by decide
example : prodBands 10 17 1 3 = (10, 11, 13, 15) := by decide
example : prodBands 0 100 2 6 = (0, 2, 8, 94) := by decide
example : cellBounds 100 8 70 20 24 8 = (8, 56, 64, 64, 72, 92) := by decide
example : cellBounds 16 4 70 20 24 8 = (4, 12, 12, 12, 12, 12) := by decide
example : cellBounds 100 8 0 0 24 8 = (8, 8, 16, 84, 92, 92) := by decide
example : cellBounds 33 8 5 5 24 8 = (8, 13, 16, 17, 20, 25) := by decide

#print axioms production_bands_ordered
#print axioms production_bands_text
#print axioms production_bands_positive
end VimStatus

namespace VimStatus

-- write_left checks total capacity by subtraction before writing anything:
-- it succeeds exactly when the three spans fit, and on failure the caller's
-- buffer is untouched (zero bytes written).  Modeled as a total predicate.
def leftFits (a b c cap : Nat) : Bool := a + b + c ≤ cap

theorem left_fits_iff (a b c cap : Nat) : leftFits a b c cap = true ↔ a + b + c ≤ cap := by
  simp [leftFits]

-- Rejection is atomic in the model: a non-fitting write has length zero.
def writeLength (a b c cap : Nat) : Nat := if leftFits a b c cap then a + b + c else 0

theorem write_length_reject (a b c cap : Nat) (h : ¬ a + b + c ≤ cap) :
    writeLength a b c cap = 0 ∧ ¬ leftFits a b c cap = true := by
  simp [writeLength, leftFits, h]

theorem write_length_accept (a b c cap : Nat) (h : a + b + c ≤ cap) :
    writeLength a b c cap = a + b + c ∧ writeLength a b c cap ≤ cap := by
  simp [writeLength, leftFits, h]

-- Differential rows for write_left (vectors.json write_left section).
example : writeLength 3 6 3 64 = 12 ∧ writeLength 3 6 3 11 = 0 := by decide
example : writeLength 1 2 0 3 = 3 ∧ writeLength 1 2 0 2 = 0 := by decide

-- Checked pixel-byte charge in division form, as production validates a
-- bitmap: width ≤ limit/4/high implies width*height ≤ limit/4 when the
-- product is formed without overflow in the stated bound.
theorem pixel_charge_division (width height : Nat)
    (_hheight : 0 < height) (h : width ≤ (2 * 1024 * 1024) / 4 / height) :
    width * height * 4 ≤ 2 * 1024 * 1024 := by
  have h1 : width * height ≤ ((2 * 1024 * 1024) / 4 / height) * height :=
    Nat.mul_le_mul_right height h
  have h2 : ((2 * 1024 * 1024) / 4 / height) * height ≤ (2 * 1024 * 1024) / 4 :=
    Nat.div_mul_le_self _ _
  omega

#print axioms left_fits_iff
#print axioms write_length_reject
#print axioms write_length_accept
#print axioms pixel_charge_division
end VimStatus

namespace VimStatus

/-- Exact-arithmetic shadow of `edge_to_pixel(e, L, N) =
    clamp(ceil((e / L) * N - 1 / 2), 0, N)` for natural `e`, `L`, `N`.
    `ceil((2eN - L) / (2L))` is `0` after clamping when `2eN ≤ L`, and the
    positive ceiling `(2eN + L - 1) / (2L)` otherwise.  This is the exact
    rational projection; evaluating it in f64 and narrowing the logical edge
    to f32 in `split` are IEEE behaviors kept outside the theorems and are
    covered independently by the differential vectors. -/
def projEdge (e L N : Nat) : Nat :=
  min N (if 2 * e * N ≤ L then 0 else (2 * e * N + L - 1) / (2 * L))

theorem projEdge_le (e L N : Nat) : projEdge e L N ≤ N := Nat.min_le_left ..

theorem projEdge_mono (e₁ e₂ L N : Nat) (h : e₁ ≤ e₂) :
    projEdge e₁ L N ≤ projEdge e₂ L N := by
  have hmul : 2 * e₁ * N ≤ 2 * e₂ * N :=
    Nat.mul_le_mul_right N (Nat.mul_le_mul_left 2 h)
  unfold projEdge
  by_cases h₂ : 2 * e₂ * N ≤ L
  · have h₁ : 2 * e₁ * N ≤ L := by omega
    simp [h₁, h₂]
  · by_cases h₁ : 2 * e₁ * N ≤ L
    · simp only [h₁, h₂, ↓reduceIte]
      have h0 : min N 0 = 0 := by omega
      rw [h0]
      exact Nat.zero_le _
    · simp only [h₁, h₂, ↓reduceIte]
      have hdiv : (2 * e₁ * N + L - 1) / (2 * L) ≤ (2 * e₂ * N + L - 1) / (2 * L) :=
        Nat.div_le_div_right (by omega)
      omega

/-- The split clamp `edge ≤ L * (N - 1) / N` keeps the projected seam below
    the last pixel row, so the bar retains at least one pixel row. -/
theorem projEdge_lt_of_split_clamp (e L N : Nat) (hL : 0 < L) (hN : 0 < N)
    (hclamp : e * N ≤ (N - 1) * L) : projEdge e L N < N := by
  unfold projEdge
  by_cases hsmall : 2 * e * N ≤ L
  · simp only [hsmall, ↓reduceIte]
    omega
  · simp only [hsmall, ↓reduceIte]
    have hdiv : (2 * e * N + L - 1) / (2 * L) < N := by
      apply Nat.div_lt_of_lt_mul
      have h2 : 2 * e * N ≤ 2 * ((N - 1) * L) := by
        rw [Nat.mul_assoc 2 e N]
        exact Nat.mul_le_mul_left 2 hclamp
      have hNL : N * L = (N - 1) * L + L := by
        calc N * L = ((N - 1) + 1) * L := by rw [Nat.sub_add_cancel hN]
          _ = (N - 1) * L + L := by rw [Nat.add_mul, Nat.one_mul]
      have hN2 : (2 * L) * N = 2 * ((N - 1) * L) + 2 * L := by
        calc (2 * L) * N = 2 * (L * N) := Nat.mul_assoc 2 L N
          _ = 2 * (N * L) := by rw [Nat.mul_comm L N]
          _ = 2 * ((N - 1) * L + L) := by rw [hNL]
          _ = 2 * ((N - 1) * L) + 2 * L := Nat.mul_add 2 _ _
      rw [hN2]
      omega
    exact Nat.lt_of_le_of_lt (Nat.min_le_right N _) hdiv

/-- Integer shadow of the `split` edge clamp: at least a quarter of the
    height survives the `height - 25` alternative, and the upper clamp is
    the exact `(N - 1) / N` share used by production for `N ≥ 2`. -/
def splitEdge (L N : Nat) : Nat :=
  min (max (L - 25) (L / 4)) ((N - 1) * L / N)

theorem splitEdge_positive (L N : Nat)
    (hlower : 0 < max (L - 25) (L / 4)) (hup : (N - 1) * L / N ≠ 0) :
    0 < splitEdge L N := by
  unfold splitEdge
  exact Nat.lt_min.mpr ⟨hlower, Nat.pos_of_ne_zero hup⟩

theorem splitEdge_clamp (L N : Nat) :
    splitEdge L N * N ≤ (N - 1) * L := by
  unfold splitEdge
  have hle : min (max (L - 25) (L / 4)) ((N - 1) * L / N) ≤ (N - 1) * L / N :=
    Nat.min_le_right ..
  have hmul := Nat.mul_le_mul_right N hle
  exact Nat.le_trans hmul (Nat.div_mul_le_self _ _)

theorem splitEdge_quarter (L N : Nat) :
    L / 4 ≤ max (L - 25) (L / 4) ∧ splitEdge L N ≤ max (L - 25) (L / 4) :=
  ⟨Nat.le_max_right .., Nat.min_le_left ..⟩

/-- With the production clamp the exact seam stays inside the target and
    the bar keeps a positive pixel height, for every positive logical
    height and pixel height. -/
theorem split_seam_inside (L N : Nat) (hL : 0 < L) (hN : 0 < N) :
    projEdge (splitEdge L N) L N < N ∧ 0 < N - projEdge (splitEdge L N) L N := by
  have h := projEdge_lt_of_split_clamp (splitEdge L N) L N hL hN
    (splitEdge_clamp L N)
  exact ⟨h, by omega⟩

/-- Monotone projection, as `edge_to_pixel` requires: a larger logical edge
    never projects to a smaller pixel, and both split edges partition the
    pixel target (editor rows plus bar rows). -/
theorem projEdge_partition (e L N : Nat) : projEdge e L N + (N - projEdge e L N) = N := by
  have h := projEdge_le e L N
  omega

#print axioms projEdge_le
#print axioms projEdge_mono
#print axioms projEdge_lt_of_split_clamp
#print axioms splitEdge_positive
#print axioms splitEdge_clamp
#print axioms splitEdge_quarter
#print axioms split_seam_inside
#print axioms projEdge_partition
end VimStatus

namespace VimStatus

/-- UTF-8 encoding width of a code point by its range, and scalar validity
    (below `0x110000`, excluding surrogates).  The Odin decoder is kept
    outside the theorems; these width facts are the contract the sanitizer
    and budget selection rely on for decoded scalars. -/
def utf8Width (cp : Nat) : Nat :=
  if cp < 0x80 then 1
  else if cp < 0x800 then 2
  else if cp < 0x10000 then 3
  else if cp < 0x110000 then 4
  else 0

def validScalar (cp : Nat) : Prop :=
  cp < 0x110000 ∧ ¬ (0xD800 ≤ cp ∧ cp ≤ 0xDFFF)

theorem utf8Width_ranges (cp : Nat) :
    (cp < 0x80 → utf8Width cp = 1) ∧
    (0x80 ≤ cp ∧ cp < 0x800 → utf8Width cp = 2) ∧
    (0x800 ≤ cp ∧ cp < 0x10000 → utf8Width cp = 3) ∧
    (0x10000 ≤ cp ∧ cp < 0x110000 → utf8Width cp = 4) ∧
    (0x110000 ≤ cp → utf8Width cp = 0) := by
  refine ⟨fun h => ?_, fun h => ?_, fun h => ?_, fun h => ?_, fun h => ?_⟩
  · unfold utf8Width
    simp only [h, ↓reduceIte]
  · obtain ⟨h1, h2⟩ := h
    unfold utf8Width
    have hn1 : ¬ cp < 0x80 := by omega
    simp only [hn1, h2, ↓reduceIte]
  · obtain ⟨h1, h2⟩ := h
    unfold utf8Width
    have hn1 : ¬ cp < 0x80 := by omega
    have hn2 : ¬ cp < 0x800 := by omega
    simp only [hn1, hn2, h2, ↓reduceIte]
  · obtain ⟨h1, h2⟩ := h
    unfold utf8Width
    have hn1 : ¬ cp < 0x80 := by omega
    have hn2 : ¬ cp < 0x800 := by omega
    have hn3 : ¬ cp < 0x10000 := by omega
    simp only [hn1, hn2, hn3, h2, ↓reduceIte]
  · unfold utf8Width
    have hn1 : ¬ cp < 0x80 := by omega
    have hn2 : ¬ cp < 0x800 := by omega
    have hn3 : ¬ cp < 0x10000 := by omega
    have hn4 : ¬ cp < 0x110000 := by omega
    simp only [hn1, hn2, hn3, hn4, ↓reduceIte]

theorem utf8Width_pos_of_valid (cp : Nat) (h : validScalar cp) :
    1 ≤ utf8Width cp ∧ utf8Width cp ≤ 4 := by
  unfold validScalar at h
  obtain ⟨hlo, _hsur⟩ := h
  have hr := utf8Width_ranges cp
  by_cases c1 : cp < 0x80
  · rw [hr.1 c1]; omega
  · by_cases c2 : cp < 0x800
    · rw [hr.2.1 ⟨by omega, c2⟩]; omega
    · by_cases c3 : cp < 0x10000
      · rw [hr.2.2.1 ⟨by omega, c3⟩]; omega
      · by_cases c4 : cp < 0x110000
        · rw [hr.2.2.2.1 ⟨by omega, c4⟩]; omega
        · omega

theorem utf8Width_one_iff (cp : Nat) (h : validScalar cp) :
    utf8Width cp = 1 ↔ cp < 0x80 := by
  have hr := utf8Width_ranges cp
  unfold validScalar at h
  obtain ⟨hlo, _hsur⟩ := h
  constructor
  · intro hw
    by_cases hlt : cp < 0x80
    · exact hlt
    · exfalso
      have hge : 0x80 ≤ cp := by omega
      by_cases c2 : cp < 0x800
      · rw [hr.2.1 ⟨hge, c2⟩] at hw; omega
      · by_cases c3 : cp < 0x10000
        · rw [hr.2.2.1 ⟨by omega, c3⟩] at hw; omega
        · by_cases c4 : cp < 0x110000
          · rw [hr.2.2.2.1 ⟨by omega, c4⟩] at hw; omega
          · omega
  · exact fun hlt => hr.1 hlt

/-- Sanitizing a decoded scalar (control scalars become one space width)
    never expands its UTF-8 encoding, for every valid scalar. -/
theorem sanitized_utf8_never_expands (cp : Nat) (h : validScalar cp) :
    sanitizedWidth cp (utf8Width cp) ≤ utf8Width cp := by
  have hw := utf8Width_pos_of_valid cp h
  unfold sanitizedWidth
  split <;> omega

/-- Control scalars in the sanitizer ranges are exactly the code points
    whose sanitized width is one byte, regardless of encoding width. -/
theorem sanitized_control_width (cp : Nat)
    (hc : cp ≤ 0x1f ∨ (0x7f ≤ cp ∧ cp ≤ 0x9f) ∨ cp = 0x2028 ∨ cp = 0x2029) :
    sanitizedWidth cp (utf8Width cp) = 1 := by
  unfold sanitizedWidth
  by_cases hc' : cp ≤ 0x1f ∨ (0x7f ≤ cp ∧ cp ≤ 0x9f) ∨ cp = 0x2028 ∨ cp = 0x2029
  · simp only [hc', ↓reduceIte]
  · exact absurd hc hc'

#print axioms utf8Width_ranges
#print axioms utf8Width_pos_of_valid
#print axioms utf8Width_one_iff
#print axioms sanitized_utf8_never_expands
#print axioms sanitized_control_width
end VimStatus
