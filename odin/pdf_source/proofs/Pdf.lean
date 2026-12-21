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
       decreasing remaining scalars, disjoint emitted ranges and the empty-needle guard;
    4b. paragraph byte translation: a word of a run copied after the prior text and a separator
       keeps its length, stays nonempty, starts after the prior text and ends within the run,
       also at the scalar prefixes of item 4;
    5. the staged outline contract: rejection precedence, distinct failure classes per stage,
       publication iff admitted and Ok, exact row and destination preservation, the work
       budget clamp (zero, monotone, never above the ceiling) and retained ownership.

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

/-! ## 4b. Paragraph byte translation

  A run whose source starts at byte B is copied to destination byte D, which is the prior
  length plus the separator length. A source offset s maps to D + (s - B). -/

def dest (prior sep : Nat) : Nat := prior + sep

def tr (D B s : Nat) : Nat := D + (s - B)

/-- A word of the copied run starts at or after the end of the prior text. -/
theorem translate_after_prior (prior sep B s : Nat) :
    prior ≤ tr (dest prior sep) B s := by
  simp only [tr, dest]
  omega

/-- A nonempty source interval stays nonempty. -/
theorem translate_positive (D B s e : Nat) (hBs : B ≤ s) (hse : s < e) :
    tr D B s < tr D B e := by
  simp only [tr]
  omega

/-- The translation preserves the length of the interval. -/
theorem translate_length (D B s e : Nat) (hBs : B ≤ s) (hse : s ≤ e) :
    tr D B e - tr D B s = e - s := by
  simp only [tr]
  omega

/-- A word ending inside the run ends no later than the copied run does. -/
theorem translate_end_le (D B s e E : Nat) (hBs : B ≤ s) (hse : s < e) (heE : e ≤ E) :
    tr D B e ≤ D + (E - B) := by
  simp only [tr]
  omega

/-- The same facts at scalar prefixes of the existing UTF-16 model. The run starts at scalar b,
    the word covers scalars i to j and the run ends at scalar n, all inside the text. The
    translated word starts after the prior text, is strictly positive and ends within the run. -/
theorem translate_prefix (ws : List Nat) (hw : ∀ w ∈ ws, 1 ≤ w) (prior sep b i j n : Nat)
    (hb : b ≤ i) (hij : i < j) (hjn : j ≤ n) (hn : n ≤ ws.length) :
    prior + sep ≤ tr (dest prior sep) (pre ws b) (pre ws i) ∧
      tr (dest prior sep) (pre ws b) (pre ws i) < tr (dest prior sep) (pre ws b) (pre ws j) ∧
      tr (dest prior sep) (pre ws b) (pre ws j) ≤ dest prior sep + (pre ws n - pre ws b) := by
  have h1 : pre ws b ≤ pre ws i := pre_mono ws b i hb
  have h2 : pre ws i < pre ws j := by
    have h := step_strict ws hw i (j - i) (by omega) (by omega)
    have e : i + (j - i) = j := by omega
    rw [e] at h
    exact h
  have h3 : pre ws j ≤ pre ws n := pre_mono ws j n hjn
  simp only [tr, dest]
  refine ⟨by omega, by omega, by omega⟩

/-! ## 5. Read-only outline contract

  A staged decision. Admission (a zero Source, or the load status of caller bytes) comes first;
  only an admitted document is walked. The vendor guarantees (rows are valid for the page count,
  the walk status describes only the walk) are premises, never proved here. The budget model
  states the clamp: a request may lower the upstream ceiling but never raise it. -/

/-- Vendor walk outcomes. -/
inductive Walk where
  | ok | invalid | noMemory | entryLimit | byteLimit | workLimit | overflow
  deriving DecidableEq

/-- Vendor load outcomes of the bytes path. -/
inductive Load where
  | ok | invalid | encrypted | noMemory
  deriving DecidableEq

/-- Emaki outline statuses. -/
inductive Status where
  | ok | invalidDocument | locked | backend | outOfMemory | overflow
  | entryLimit | byteLimit | workLimit
  deriving DecidableEq

/-- Exhaustive walk-stage mapping. -/
def walkStatus : Walk → Status
  | .ok => .ok
  | .invalid => .invalidDocument
  | .noMemory => .outOfMemory
  | .entryLimit => .entryLimit
  | .byteLimit => .byteLimit
  | .workLimit => .workLimit
  | .overflow => .overflow

/-- Exhaustive load-stage mapping. -/
def loadStatus : Load → Status
  | .ok => .ok
  | .invalid => .invalidDocument
  | .encrypted => .locked
  | .noMemory => .backend

/-- A document is either admitted to the walk or rejected with its final status. -/
inductive Admission where
  | admitted
  | rejected (s : Status)

def admitLoad : Load → Admission
  | .ok => .admitted
  | .invalid => .rejected .invalidDocument
  | .encrypted => .rejected .locked
  | .noMemory => .rejected .backend

/-- A live Source is admitted; a zero or cleared one is invalid. -/
def admitSource (live : Bool) : Admission :=
  if live then .admitted else .rejected .invalidDocument

/-- One outline row: depth, whether the destination resolved, and its page. -/
structure Row where
  depth : Nat
  hasPage : Bool
  page : Nat
  deriving DecidableEq

/-- Rows of a document with `n` pages: a resolved destination is one-based and in range, an
    unresolved one has page zero. -/
def Row.valid (n : Nat) (r : Row) : Prop :=
  (r.hasPage = true → 1 ≤ r.page ∧ r.page ≤ n) ∧ (r.hasPage = false → r.page = 0)

/-- The staged result: rejection precedes the walk, and rows exist only for an admitted walk
    that is Ok. -/
def publish (adm : Admission) (w : Walk) (rows : List Row) : Status × List Row :=
  match adm with
  | .rejected s => (s, [])
  | .admitted => (walkStatus w, if w = Walk.ok then rows else [])

/-- Rejection precedence for arbitrary walk outcomes and rows. -/
theorem rejected_precedes_walk (s : Status) (w : Walk) (rows : List Row) :
    publish (.rejected s) w rows = (s, []) := rfl

/-- Walk-stage failure classes are pairwise distinct. -/
theorem walkStatus_injective (a b : Walk) (h : walkStatus a = walkStatus b) : a = b := by
  cases a <;> cases b <;> first | rfl | (revert h; decide)

/-- Load-stage classes are pairwise distinct. -/
theorem loadStatus_injective (a b : Load) (h : loadStatus a = loadStatus b) : a = b := by
  cases a <;> cases b <;> first | rfl | (revert h; decide)

/-- Locked and Backend belong only to the load stage, so no walk outcome can masquerade as
    them. -/
theorem walk_never_load_class (w : Walk) :
    walkStatus w ≠ Status.locked ∧ walkStatus w ≠ Status.backend := by
  cases w <;> decide

/-- A load failure is never Ok, so rejection never looks like success. -/
theorem load_failure_not_ok (l : Load) (h : l ≠ Load.ok) : loadStatus l ≠ Status.ok := by
  cases l <;> first | exact absurd rfl h | decide

/-- Admission rejects with exactly the load-stage mapping. -/
theorem admitLoad_matches_loadStatus (l : Load) (h : l ≠ Load.ok) :
    admitLoad l = Admission.rejected (loadStatus l) := by
  cases l <;> first | exact absurd rfl h | rfl

/-- A load is rejected exactly when it is not Ok. -/
theorem admitLoad_rejects_iff (l : Load) :
    (∃ s, admitLoad l = Admission.rejected s) ↔ l ≠ Load.ok := by
  cases l <;> simp [admitLoad]

/-- Publication happens iff the document is admitted and the walk is Ok. -/
theorem load_publishes_iff (l : Load) (w : Walk) (rows : List Row) :
    (publish (admitLoad l) w rows).1 = Status.ok ↔ l = Load.ok ∧ w = Walk.ok := by
  cases l <;> cases w <;> simp [publish, admitLoad, walkStatus]

theorem source_publishes_iff (live : Bool) (w : Walk) (rows : List Row) :
    (publish (admitSource live) w rows).1 = Status.ok ↔ live = true ∧ w = Walk.ok := by
  cases live <;> cases w <;> simp [publish, admitSource, walkStatus]

/-- Rows exist only with status Ok. -/
theorem rows_only_on_ok (adm : Admission) (w : Walk) (rows : List Row)
    (h : (publish adm w rows).2 ≠ []) : (publish adm w rows).1 = Status.ok := by
  cases adm with
  | rejected s => simp [publish] at h
  | admitted => cases w <;> simp_all [publish, walkStatus]

/-- Every failure publishes an empty row list. -/
theorem failure_publishes_nothing (adm : Admission) (w : Walk) (rows : List Row)
    (h : (publish adm w rows).1 ≠ Status.ok) : (publish adm w rows).2 = [] := by
  exact Classical.byContradiction fun hne => h (rows_only_on_ok adm w rows hne)

/-- A successful admitted walk publishes the exact sequence, so order, depth and every
    destination are preserved. -/
theorem ok_publishes_exact (rows : List Row) :
    publish Admission.admitted Walk.ok rows = (Status.ok, rows) := by
  simp [publish, walkStatus]

/-- For arbitrary valid rows every published row is one of them and is still valid: resolved
    pages stay one-based and in range, unresolved ones stay at page zero. -/
theorem published_rows_valid (n : Nat) (rows : List Row) (hv : ∀ r ∈ rows, r.valid n)
    (adm : Admission) (w : Walk) :
    ∀ r ∈ (publish adm w rows).2, r.valid n ∧ r ∈ rows := by
  intro r hr
  cases adm with
  | rejected s => simp [publish] at hr
  | admitted =>
    by_cases hw : w = Walk.ok
    · subst hw
      simp [publish] at hr
      exact ⟨hv r hr, hr⟩
    · simp [publish, hw] at hr

/-- The upstream ceiling. -/
def MAX_WORK : Nat := 64000000

/-- The request is clamped to the ceiling; callers may lower but never raise it. -/
def effective (b : Nat) : Nat := min b MAX_WORK

/-- A walk with measured cost `cost` under request `b`. -/
def budgeted (cost b : Nat) : Walk :=
  if cost ≤ effective b then Walk.ok else Walk.workLimit

theorem effective_never_raises (b : Nat) : effective b ≤ MAX_WORK := by
  unfold effective; omega

theorem effective_never_exceeds_request (b : Nat) : effective b ≤ b := by
  unfold effective; omega

theorem effective_clamps (b : Nat) (h : MAX_WORK ≤ b) : effective b = MAX_WORK := by
  unfold effective; omega

/-- The maximum u64 request is above the ceiling, so omission is exactly the default. -/
theorem unlimited_above_ceiling : MAX_WORK < 2 ^ 64 := by
  unfold MAX_WORK; decide

theorem request_above_ceiling_is_default (cost b : Nat) (h : MAX_WORK ≤ b) :
    budgeted cost b = budgeted cost MAX_WORK := by
  unfold budgeted
  rw [effective_clamps b h, effective_clamps MAX_WORK (Nat.le_refl _)]

/-- Success exactly when the cost fits both the request and the upstream ceiling. -/
theorem budget_exact (cost b : Nat) :
    budgeted cost b = Walk.ok ↔ cost ≤ b ∧ cost ≤ MAX_WORK := by
  unfold budgeted effective
  split
  · rename_i hc
    exact ⟨fun _ => by omega, fun _ => rfl⟩
  · rename_i hc
    constructor
    · intro hh
      cases hh
    · intro hh
      exfalso
      apply hc
      omega

/-- Zero allows no positive debit. -/
theorem zero_budget_fails (cost : Nat) (h : 0 < cost) : budgeted cost 0 = Walk.workLimit := by
  unfold budgeted
  split
  · rename_i hc
    exfalso
    unfold effective at hc
    omega
  · rfl

/-- A larger request never turns success into failure and a smaller one never the reverse. -/
theorem budget_monotone (cost b1 b2 : Nat) (h : b1 ≤ b2) :
    budgeted cost b1 = Walk.ok → budgeted cost b2 = Walk.ok := by
  intro h1
  have h2 := (budget_exact cost b1).1 h1
  exact (budget_exact cost b2).2 ⟨by omega, h2.2⟩

/-- A cost above the ceiling fails at every request, so no request relaxes the bound. -/
theorem over_ceiling_always_fails (cost b : Nat) (h : MAX_WORK < cost) :
    budgeted cost b = Walk.workLimit := by
  unfold budgeted
  split
  · rename_i hc
    exfalso
    unfold effective at hc
    omega
  · rfl

/-- Retained outline ownership is independent of the source's lifetime. -/
structure Held where
  live : Bool
  rows : List Row

def closeSource (h : Held) : Held := { h with live := false }
def releaseRows (h : Held) : Held := { h with rows := [] }

theorem close_keeps_rows (h : Held) : (closeSource h).rows = h.rows := rfl

theorem release_keeps_source (h : Held) : (releaseRows h).live = h.live := rfl

theorem release_idempotent (h : Held) : releaseRows (releaseRows h) = releaseRows h := rfl

end Pdf
