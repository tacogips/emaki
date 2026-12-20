/-
  Mathematical obligations of odin/pdf_source (see design.md, "Proof and lifecycle obligations").

  Scope. These are statements about exact integers (`Int`) and lists of natural numbers:
    1. validated interval intersection: it succeeds exactly when a positive common subinterval
       exists, is contained in both inputs and contains every common subinterval;
    2. the lift to two axes and the CropBox-or-MediaBox choice;
    3. the four quarter-turn display maps: bounds in the swapped extent, inverse round trip and
       preservation of the extents of a positive rectangle under ordered corner extrema;
    4. UTF-16 progress over scalar widths: prefix differences equal the consumed units, are
       bounded by the total and strictly increase on each legal nonempty step, termination by
       decreasing remaining scalars, disjoint emitted ranges and the empty-needle guard.

  Not covered (native tests in the *_test.odin files and the replay runner): floating point
  rounding and clamping, the FFI, checked arithmetic, framework behaviour, and the equivalence
  of the Odin code with these models. No proof is linked into the package.
  No `sorry`, `admit` or axiom is used.
-/
namespace Pdf

/-! ## 1. Interval intersection -/

/-- Validated intersection of the intervals [a0, a1] and [b0, b1]: max of lows, min of highs,
    present only when the result has positive length. -/
def inter (a0 a1 b0 b1 : Int) : Option (Int × Int) :=
  if max a0 b0 < min a1 b1 then some (max a0 b0, min a1 b1) else none

theorem inter_eq (a0 a1 b0 b1 x y : Int) (h : inter a0 a1 b0 b1 = some (x, y)) :
    x = max a0 b0 ∧ y = min a1 b1 ∧ x < y := by
  unfold inter at h
  split at h
  · rename_i hlt
    have h1 := Option.some.inj h
    have h2 := Prod.mk.inj h1
    omega
  · cases h

/-- Success iff a positive common subinterval exists. -/
theorem inter_some_iff (a0 a1 b0 b1 : Int) :
    (∃ r, inter a0 a1 b0 b1 = some r) ↔
      ∃ x y : Int, x < y ∧ a0 ≤ x ∧ y ≤ a1 ∧ b0 ≤ x ∧ y ≤ b1 := by
  constructor
  · rintro ⟨⟨x, y⟩, h⟩
    have h1 := inter_eq a0 a1 b0 b1 x y h
    exact ⟨x, y, by omega, by omega, by omega, by omega, by omega⟩
  · rintro ⟨x, y, hxy, h1, h2, h3, h4⟩
    have hlt : max a0 b0 < min a1 b1 := by omega
    unfold inter
    rw [ite_eq_left hlt]
    exact ⟨_, rfl⟩

/-- Absence iff no positive common subinterval exists. -/
theorem inter_none_iff (a0 a1 b0 b1 : Int) :
    inter a0 a1 b0 b1 = none ↔
      ¬ ∃ x y : Int, x < y ∧ a0 ≤ x ∧ y ≤ a1 ∧ b0 ≤ x ∧ y ≤ b1 := by
  rw [← inter_some_iff]
  constructor
  · rintro h ⟨r, hr⟩
    rw [h] at hr
    cases hr
  · intro h
    cases hc : inter a0 a1 b0 b1 with
    | none => rfl
    | some r => exact absurd ⟨r, hc⟩ h

/-- The result is contained in both inputs and has positive length. -/
theorem inter_contained (a0 a1 b0 b1 x y : Int) (h : inter a0 a1 b0 b1 = some (x, y)) :
    a0 ≤ x ∧ y ≤ a1 ∧ b0 ≤ x ∧ y ≤ b1 ∧ x < y := by
  have h1 := inter_eq a0 a1 b0 b1 x y h
  omega

/-- The result contains every common subinterval. -/
theorem inter_greatest (a0 a1 b0 b1 x y : Int) (h : inter a0 a1 b0 b1 = some (x, y))
    (u v : Int) (h1 : a0 ≤ u) (h2 : v ≤ a1) (h3 : b0 ≤ u) (h4 : v ≤ b1) :
    x ≤ u ∧ v ≤ y := by
  have h5 := inter_eq a0 a1 b0 b1 x y h
  omega

/-! ## 2. Two axes and the box choice -/

structure Box where
  x0 : Int
  x1 : Int
  y0 : Int
  y1 : Int

/-- Positive extent on both axes. -/
def positive (b : Box) : Prop := b.x0 < b.x1 ∧ b.y0 < b.y1

instance (b : Box) : Decidable (positive b) :=
  inferInstanceAs (Decidable (b.x0 < b.x1 ∧ b.y0 < b.y1))

/-- `c` lies inside `a`. -/
def Box.sub (c a : Box) : Prop := a.x0 ≤ c.x0 ∧ c.x1 ≤ a.x1 ∧ a.y0 ≤ c.y0 ∧ c.y1 ≤ a.y1

/-- Max of lows and min of highs on each axis, the same formula as `inter`. -/
def interBox (a b : Box) : Box :=
  ⟨max a.x0 b.x0, min a.x1 b.x1, max a.y0 b.y0, min a.y1 b.y1⟩

theorem positive_inter_iff (a b : Box) :
    positive (interBox a b) ↔ ∃ c : Box, positive c ∧ c.sub a ∧ c.sub b := by
  constructor
  · intro h
    refine ⟨interBox a b, h, ?_, ?_⟩
    · simp only [Box.sub, interBox]
      omega
    · simp only [Box.sub, interBox]
      omega
  · rintro ⟨c, hp, ha, hb⟩
    simp only [positive, Box.sub] at hp ha hb
    simp only [positive, interBox]
    omega

/-- The inter-box contains every common sub-box. -/
theorem interBox_greatest (a b c : Box) (ha : c.sub a) (hb : c.sub b) : c.sub (interBox a b) := by
  simp only [Box.sub] at ha hb
  simp only [Box.sub, interBox]
  omega

/-- The two-axis intersection is the pair of one-axis intersections. -/
theorem interBox_axes (a b : Box) (h : positive (interBox a b)) :
    inter a.x0 a.x1 b.x0 b.x1 = some ((interBox a b).x0, (interBox a b).x1) ∧
      inter a.y0 a.y1 b.y0 b.y1 = some ((interBox a b).y0, (interBox a b).y1) := by
  simp only [positive, interBox] at h
  obtain ⟨hx, hy⟩ := h
  constructor
  · unfold inter
    simp [hx, interBox]
  · unfold inter
    simp [hy, interBox]

inductive Kind where
  | media
  | crop

/-- CropBox limited to the MediaBox when that has positive area, otherwise the MediaBox. -/
def selectBox (crop media : Box) : Kind × Box :=
  if positive (interBox crop media) then (Kind.crop, interBox crop media) else (Kind.media, media)

theorem select_crop_iff (crop media : Box) :
    (selectBox crop media).1 = Kind.crop ↔ positive (interBox crop media) := by
  unfold selectBox
  split
  · rename_i h
    exact ⟨fun _ => h, fun _ => rfl⟩
  · rename_i h
    exact ⟨(fun hk => by cases hk), fun hp => absurd hp h⟩

theorem select_media_fallback (crop media : Box) (h : ¬ positive (interBox crop media)) :
    selectBox crop media = (Kind.media, media) := by
  unfold selectBox
  rw [ite_eq_right h]

/-- When the crop is chosen, the box is contained in both and contains every common sub-box. -/
theorem select_crop_box (crop media : Box) (h : positive (interBox crop media)) :
    (selectBox crop media).2 = interBox crop media ∧
      (interBox crop media).sub crop ∧ (interBox crop media).sub media := by
  unfold selectBox
  rw [ite_eq_left h]
  refine ⟨rfl, ?_, ?_⟩
  · simp only [Box.sub, interBox]
    omega
  · simp only [Box.sub, interBox]
    omega

/-! ## 3. Quarter-turn display maps -/

structure Pt where
  x : Int
  y : Int

/-- Crop-local bottom-left point (x, y) in a w by h box to the top-left display point, for the
    rotations 0, 90, 180 and 270 degrees. -/
def rot0 (_w h : Int) (p : Pt) : Pt := ⟨p.x, h - p.y⟩
def rot90 (_w _h : Int) (p : Pt) : Pt := ⟨p.y, p.x⟩
def rot180 (w _h : Int) (p : Pt) : Pt := ⟨w - p.x, p.y⟩
def rot270 (w h : Int) (p : Pt) : Pt := ⟨h - p.y, w - p.x⟩

/-- Their inverses. -/
def unrot0 (_w h : Int) (q : Pt) : Pt := ⟨q.x, h - q.y⟩
def unrot90 (_w _h : Int) (q : Pt) : Pt := ⟨q.y, q.x⟩
def unrot180 (w _h : Int) (q : Pt) : Pt := ⟨w - q.x, q.y⟩
def unrot270 (w h : Int) (q : Pt) : Pt := ⟨w - q.y, h - q.x⟩

/-- Bounds: points of the w by h box land in the display extent (w by h, or h by w). -/
theorem rot0_bounds (w h : Int) (p : Pt) (h1 : 0 ≤ p.x) (h2 : p.x ≤ w) (h3 : 0 ≤ p.y) (h4 : p.y ≤ h) :
    0 ≤ (rot0 w h p).x ∧ (rot0 w h p).x ≤ w ∧ 0 ≤ (rot0 w h p).y ∧ (rot0 w h p).y ≤ h := by
  show 0 ≤ p.x ∧ p.x ≤ w ∧ 0 ≤ h - p.y ∧ h - p.y ≤ h
  omega

theorem rot90_bounds (w h : Int) (p : Pt) (h1 : 0 ≤ p.x) (h2 : p.x ≤ w) (h3 : 0 ≤ p.y) (h4 : p.y ≤ h) :
    0 ≤ (rot90 w h p).x ∧ (rot90 w h p).x ≤ h ∧ 0 ≤ (rot90 w h p).y ∧ (rot90 w h p).y ≤ w := by
  show 0 ≤ p.y ∧ p.y ≤ h ∧ 0 ≤ p.x ∧ p.x ≤ w
  omega

theorem rot180_bounds (w h : Int) (p : Pt) (h1 : 0 ≤ p.x) (h2 : p.x ≤ w) (h3 : 0 ≤ p.y) (h4 : p.y ≤ h) :
    0 ≤ (rot180 w h p).x ∧ (rot180 w h p).x ≤ w ∧ 0 ≤ (rot180 w h p).y ∧ (rot180 w h p).y ≤ h := by
  show 0 ≤ w - p.x ∧ w - p.x ≤ w ∧ 0 ≤ p.y ∧ p.y ≤ h
  omega

theorem rot270_bounds (w h : Int) (p : Pt) (h1 : 0 ≤ p.x) (h2 : p.x ≤ w) (h3 : 0 ≤ p.y) (h4 : p.y ≤ h) :
    0 ≤ (rot270 w h p).x ∧ (rot270 w h p).x ≤ h ∧ 0 ≤ (rot270 w h p).y ∧ (rot270 w h p).y ≤ w := by
  show 0 ≤ h - p.y ∧ h - p.y ≤ h ∧ 0 ≤ w - p.x ∧ w - p.x ≤ w
  omega

/-- Inverse round trips, componentwise, in both directions. -/
theorem rot0_inv (w h : Int) (p : Pt) :
    (unrot0 w h (rot0 w h p)).x = p.x ∧ (unrot0 w h (rot0 w h p)).y = p.y := by
  show p.x = p.x ∧ h - (h - p.y) = p.y
  omega

theorem rot0_inv' (w h : Int) (q : Pt) :
    (rot0 w h (unrot0 w h q)).x = q.x ∧ (rot0 w h (unrot0 w h q)).y = q.y := by
  show q.x = q.x ∧ h - (h - q.y) = q.y
  omega

theorem rot90_inv (w h : Int) (p : Pt) :
    (unrot90 w h (rot90 w h p)).x = p.x ∧ (unrot90 w h (rot90 w h p)).y = p.y := by
  show p.x = p.x ∧ p.y = p.y
  omega

theorem rot90_inv' (w h : Int) (q : Pt) :
    (rot90 w h (unrot90 w h q)).x = q.x ∧ (rot90 w h (unrot90 w h q)).y = q.y := by
  show q.x = q.x ∧ q.y = q.y
  omega

theorem rot180_inv (w h : Int) (p : Pt) :
    (unrot180 w h (rot180 w h p)).x = p.x ∧ (unrot180 w h (rot180 w h p)).y = p.y := by
  show w - (w - p.x) = p.x ∧ p.y = p.y
  omega

theorem rot180_inv' (w h : Int) (q : Pt) :
    (rot180 w h (unrot180 w h q)).x = q.x ∧ (rot180 w h (unrot180 w h q)).y = q.y := by
  show w - (w - q.x) = q.x ∧ q.y = q.y
  omega

theorem rot270_inv (w h : Int) (p : Pt) :
    (unrot270 w h (rot270 w h p)).x = p.x ∧ (unrot270 w h (rot270 w h p)).y = p.y := by
  show w - (w - p.x) = p.x ∧ h - (h - p.y) = p.y
  omega

theorem rot270_inv' (w h : Int) (q : Pt) :
    (rot270 w h (unrot270 w h q)).x = q.x ∧ (rot270 w h (unrot270 w h q)).y = q.y := by
  show h - (h - q.x) = q.x ∧ w - (w - q.y) = q.y
  omega

def lo4 (a b c d : Int) : Int := min (min a b) (min c d)
def hi4 (a b c d : Int) : Int := max (max a b) (max c d)

/-- Bounds of the images of the four corners (x0,y0), (x1,y0), (x1,y1), (x0,y1). -/
def img (f : Pt → Pt) (x0 y0 x1 y1 : Int) : Box :=
  ⟨lo4 (f ⟨x0, y0⟩).x (f ⟨x1, y0⟩).x (f ⟨x1, y1⟩).x (f ⟨x0, y1⟩).x,
   hi4 (f ⟨x0, y0⟩).x (f ⟨x1, y0⟩).x (f ⟨x1, y1⟩).x (f ⟨x0, y1⟩).x,
   lo4 (f ⟨x0, y0⟩).y (f ⟨x1, y0⟩).y (f ⟨x1, y1⟩).y (f ⟨x0, y1⟩).y,
   hi4 (f ⟨x0, y0⟩).y (f ⟨x1, y0⟩).y (f ⟨x1, y1⟩).y (f ⟨x0, y1⟩).y⟩

/-- A positive rectangle keeps both extents (swapped for quarter turns), so its area is
    preserved and stays positive. -/
theorem rot0_extent (w h x0 y0 x1 y1 : Int) (hx : x0 < x1) (hy : y0 < y1) :
    (img (rot0 w h) x0 y0 x1 y1).x1 - (img (rot0 w h) x0 y0 x1 y1).x0 = x1 - x0 ∧
      (img (rot0 w h) x0 y0 x1 y1).y1 - (img (rot0 w h) x0 y0 x1 y1).y0 = y1 - y0 := by
  simp only [img, rot0, lo4, hi4]
  omega

theorem rot90_extent (w h x0 y0 x1 y1 : Int) (hx : x0 < x1) (hy : y0 < y1) :
    (img (rot90 w h) x0 y0 x1 y1).x1 - (img (rot90 w h) x0 y0 x1 y1).x0 = y1 - y0 ∧
      (img (rot90 w h) x0 y0 x1 y1).y1 - (img (rot90 w h) x0 y0 x1 y1).y0 = x1 - x0 := by
  simp only [img, rot90, lo4, hi4]
  omega

theorem rot180_extent (w h x0 y0 x1 y1 : Int) (hx : x0 < x1) (hy : y0 < y1) :
    (img (rot180 w h) x0 y0 x1 y1).x1 - (img (rot180 w h) x0 y0 x1 y1).x0 = x1 - x0 ∧
      (img (rot180 w h) x0 y0 x1 y1).y1 - (img (rot180 w h) x0 y0 x1 y1).y0 = y1 - y0 := by
  simp only [img, rot180, lo4, hi4]
  omega

theorem rot270_extent (w h x0 y0 x1 y1 : Int) (hx : x0 < x1) (hy : y0 < y1) :
    (img (rot270 w h) x0 y0 x1 y1).x1 - (img (rot270 w h) x0 y0 x1 y1).x0 = y1 - y0 ∧
      (img (rot270 w h) x0 y0 x1 y1).y1 - (img (rot270 w h) x0 y0 x1 y1).y0 = x1 - x0 := by
  simp only [img, rot270, lo4, hi4]
  omega

/-! ## 4. UTF-16 progress -/

/-- UTF-16 units before scalar index n, for scalar widths ws (1 for the BMP, 2 for a
    supplementary scalar). Past the end the prefix stops growing. -/
def pre : List Nat → Nat → Nat
  | _, 0 => 0
  | [], _ + 1 => 0
  | w :: ws, n + 1 => w + pre ws n

theorem pre_zero (ws : List Nat) : pre ws 0 = 0 := by
  cases ws <;> rfl

theorem pre_nil (n : Nat) : pre [] n = 0 := by
  cases n <;> rfl

theorem pre_cons (w : Nat) (ws : List Nat) (n : Nat) : pre (w :: ws) (n + 1) = w + pre ws n := rfl

theorem pre_eq_take_sum : ∀ (ws : List Nat) (n : Nat), pre ws n = (ws.take n).sum
  | _, 0 => by rw [pre_zero]; simp
  | [], _ + 1 => by rw [pre_nil]; simp
  | w :: ws, n + 1 => by rw [pre_cons, pre_eq_take_sum ws n]; simp

/-- The difference of two prefixes is exactly the sum of the consumed widths. -/
theorem pre_add (ws : List Nat) (i k : Nat) :
    pre ws (i + k) = pre ws i + ((ws.drop i).take k).sum := by
  rw [pre_eq_take_sum, pre_eq_take_sum, List.take_add, List.sum_append]

theorem pre_mono : ∀ (ws : List Nat) (i j : Nat), i ≤ j → pre ws i ≤ pre ws j
  | _, 0, _, _ => by rw [pre_zero]; exact Nat.zero_le _
  | [], _ + 1, _, _ => by simp [pre_nil]
  | _ :: ws, i + 1, j + 1, h => by
      rw [pre_cons, pre_cons]
      have h1 := pre_mono ws i j (by omega)
      omega
  | _ :: _, i + 1, 0, h => by omega

/-- A legal prefix never exceeds the total. -/
theorem pre_le_total (ws : List Nat) (i : Nat) (h : i ≤ ws.length) : pre ws i ≤ pre ws ws.length :=
  pre_mono ws i ws.length h

/-- One legal scalar (width at least one) strictly advances the unit count. -/
theorem pre_lt_succ : ∀ (ws : List Nat) (i : Nat), (∀ w ∈ ws, 1 ≤ w) → i < ws.length →
    pre ws i < pre ws (i + 1)
  | [], i, _, h => absurd h (Nat.not_lt_zero i)
  | w :: _, 0, hw, _ => by
      rw [pre_zero, pre_cons]
      have h1 := hw w (List.mem_cons_self ..)
      omega
  | _ :: ws, i + 1, hw, h => by
      rw [pre_cons, pre_cons]
      have h1 := pre_lt_succ ws i (fun x hx => hw x (List.mem_cons_of_mem _ hx)) (Nat.lt_of_succ_lt_succ h)
      omega

/-- Every legal nonempty step (k >= 1 scalars inside the text) strictly increases the prefix. -/
theorem step_strict (ws : List Nat) (hw : ∀ w ∈ ws, 1 ≤ w) (i k : Nat) (hk : 0 < k)
    (hb : i + k ≤ ws.length) : pre ws i < pre ws (i + k) := by
  have h1 := pre_lt_succ ws i hw (by omega)
  have h2 := pre_mono ws (i + 1) (i + k) (by omega)
  omega

/-- Scalar index after one scan step: a whole-needle jump on a hit, one scalar on a miss. -/
def nextIdx (i n : Nat) (hit : Bool) : Nat := if hit then i + n else i + 1

/-- With a nonempty needle every step makes progress. -/
theorem nextIdx_gt (i n : Nat) (hit : Bool) (hn : 0 < n) : i < nextIdx i n hit := by
  unfold nextIdx
  split <;> omega

/-- Termination: the remaining scalar count strictly decreases. -/
theorem nextIdx_remaining (i n len : Nat) (hit : Bool) (hn : 0 < n) (hi : i < len) :
    len - nextIdx i n hit < len - i := by
  have h1 := nextIdx_gt i n hit hn
  omega

/-- The empty-needle guard is necessary: an empty hit would not advance. -/
theorem empty_needle_stalls (i : Nat) : nextIdx i 0 true = i := by
  unfold nextIdx
  simp

/-- A hit emits the unit range [pre i, pre (i + n)); the next range starts at or after its
    end, so emitted ranges of successive steps are disjoint. A miss emits nothing. -/
theorem emitted_disjoint (ws : List Nat) (i n j : Nat) (h : i + n ≤ j) :
    pre ws (i + n) ≤ pre ws j :=
  pre_mono ws (i + n) j h

/-- A hit range is nonempty when widths are legal and the match lies inside the text. -/
theorem hit_nonempty (ws : List Nat) (hw : ∀ w ∈ ws, 1 ≤ w) (i n : Nat) (hn : 0 < n)
    (hb : i + n ≤ ws.length) : pre ws i < pre ws (i + n) :=
  step_strict ws hw i n hn hb

end Pdf
