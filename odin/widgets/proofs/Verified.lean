/- Independent integer geometry facts. Native conversion and painting are not
   covered by these statements. -/
namespace Widgets

structure Rect where
  left : Int
  top : Int
  right : Int
  bottom : Int

def contains (r : Rect) (x y : Int) : Prop :=
  r.left ≤ x ∧ x < r.right ∧ r.top ≤ y ∧ y < r.bottom

def intersect (a b : Rect) : Rect :=
  ⟨if a.left ≤ b.left then b.left else a.left,
   if a.top ≤ b.top then b.top else a.top,
   if a.right ≤ b.right then a.right else b.right,
   if a.bottom ≤ b.bottom then a.bottom else b.bottom⟩

theorem contains_intersect (a b : Rect) (x y : Int) :
    contains (intersect a b) x y ↔ contains a x y ∧ contains b x y := by
  simp only [contains, intersect]
  split <;> split <;> split <;> split <;> omega

theorem contains_three (a b c : Rect) (x y : Int) :
    contains (intersect (intersect a b) c) x y ↔
      contains a x y ∧ contains b x y ∧ contains c x y := by
  rw [contains_intersect, contains_intersect]
  exact ⟨fun ⟨⟨ha, hb⟩, hc⟩ => ⟨ha, hb, hc⟩,
         fun ⟨ha, hb, hc⟩ => ⟨⟨ha, hb⟩, hc⟩⟩

theorem upper_edge_excluded (r : Rect) (y : Int) :
    ¬ contains r r.right y := by
  simp [contains]

theorem separated_disjoint (a b : Rect) (x y : Int)
    (h : a.right ≤ b.left) : ¬ (contains a x y ∧ contains b x y) := by
  simp only [contains]
  omega

-- The padded width and nonnegative gap place every point of the first
-- button strictly before the next button's left edge, including at negative
-- origins and when the text advance is zero.
theorem adjacent_buttons_disjoint (origin advance padding gap x : Int)
    (hGap : 0 ≤ gap) :
    ¬ (origin ≤ x ∧ x < origin + advance + 2 * padding ∧
       origin + advance + 2 * padding + gap ≤ x) := by
  omega

-- Every intervening button and gap advances the cursor. This is independent
-- of a particular row length and applies equally to empty labels.
def rowAdvance (widths : List Int) (gap : Int) : Int :=
  match widths with
  | [] => 0
  | width :: rest => width + gap + rowAdvance rest gap

theorem row_advance_nonnegative (widths : List Int) (gap : Int)
    (hWidths : ∀ width ∈ widths, 0 ≤ width) (hGap : 0 ≤ gap) :
    0 ≤ rowAdvance widths gap := by
  induction widths with
  | nil => simp [rowAdvance]
  | cons width rest ih =>
    have hw : 0 ≤ width := hWidths width (by simp)
    have hr : ∀ w ∈ rest, 0 ≤ w := by
      intro w hw
      exact hWidths w (by simp [hw])
    have hrest := ih hr
    simp only [rowAdvance]
    omega

-- A later button starts after the first button and any intervening buttons.
-- Therefore their half-open horizontal intervals cannot share a point.
theorem row_buttons_separated (origin width gap x : Int) (between : List Int)
    (hGap : 0 ≤ gap) (hWidths : ∀ w ∈ between, 0 ≤ w) :
    ¬ (origin ≤ x ∧ x < origin + width ∧
       origin + width + gap + rowAdvance between gap ≤ x) := by
  have h := row_advance_nonnegative between gap hWidths hGap
  omega

theorem lower_corner_included (r : Rect)
    (hWidth : r.left < r.right) (hHeight : r.top < r.bottom) :
    contains r r.left r.top := by
  simp [contains, hWidth, hHeight]

-- A pixel is selected exactly when its center is at or beyond the edge.
-- Int division is floor division, including for negative coordinates.
def pixelEdge (tick scale : Int) : Int := (scale * tick + 31) / 64

theorem pixel_edge_center (tick scale k : Int) :
    pixelEdge tick scale ≤ k ↔ scale * tick ≤ 64 * k + 32 := by
  unfold pixelEdge
  omega

theorem pixel_edge_monotone (a b scale : Int)
    (hs : 0 ≤ scale) (hab : a ≤ b) :
    pixelEdge a scale ≤ pixelEdge b scale := by
  have h : scale * a ≤ scale * b := Int.mul_le_mul_of_nonneg_left hab hs
  unfold pixelEdge
  omega

theorem pixel_interval (a b scale k : Int) :
    (pixelEdge a scale ≤ k ∧ k < pixelEdge b scale) ↔
      (scale * a ≤ 64 * k + 32 ∧ 64 * k + 32 < scale * b) := by
  rw [pixel_edge_center]
  have h := pixel_edge_center b scale k
  omega

-- Clamp edges to the target extent. The pixel index itself must be in the
-- target for the clamped and unclamped membership predicates to agree.
def clippedPixelEdge (tick scale extent : Int) : Int :=
  let edge := pixelEdge tick scale
  let upper := if edge ≤ extent then edge else extent
  if 0 ≤ upper then upper else 0

theorem clipped_pixel_interval (a b scale extent k : Int)
    (he : 0 ≤ extent) :
    (clippedPixelEdge a scale extent ≤ k ∧ k < clippedPixelEdge b scale extent) ↔
      (0 ≤ k ∧ k < extent ∧ scale * a ≤ 64 * k + 32 ∧
        64 * k + 32 < scale * b) := by
  have h := pixel_interval a b scale k
  simp only [clippedPixelEdge]
  all_goals try split
  all_goals try split
  all_goals try split
  all_goals try split
  all_goals omega

theorem clipped_pixel_edge_monotone (a b scale extent : Int)
    (hs : 0 ≤ scale) (hab : a ≤ b) :
    clippedPixelEdge a scale extent ≤ clippedPixelEdge b scale extent := by
  have h := pixel_edge_monotone a b scale hs hab
  simp only [clippedPixelEdge]
  all_goals try split
  all_goals try split
  all_goals try split
  all_goals try split
  all_goals omega

theorem separated_pixel_intervals (aRight bLeft scale extent k : Int)
    (hs : 0 ≤ scale) (hsep : aRight ≤ bLeft)
    (ha : k < clippedPixelEdge aRight scale extent)
    (hb : clippedPixelEdge bLeft scale extent ≤ k) : False := by
  have h := clipped_pixel_edge_monotone aRight bLeft scale extent hs hsep
  omega

def pixelContains (r : Rect) (scale width height x y : Int) : Prop :=
  clippedPixelEdge r.left scale width ≤ x ∧
  x < clippedPixelEdge r.right scale width ∧
  clippedPixelEdge r.top scale height ≤ y ∧
  y < clippedPixelEdge r.bottom scale height

-- The two-dimensional conversion selects exactly the target pixels whose
-- centers lie in the scaled half-open rectangle.
theorem pixel_box_center (r : Rect) (scale width height x y : Int)
    (hw : 0 ≤ width) (hh : 0 ≤ height) :
    pixelContains r scale width height x y ↔
      0 ≤ x ∧ x < width ∧ scale * r.left ≤ 64 * x + 32 ∧
      64 * x + 32 < scale * r.right ∧
      0 ≤ y ∧ y < height ∧ scale * r.top ≤ 64 * y + 32 ∧
      64 * y + 32 < scale * r.bottom := by
  simp only [pixelContains]
  have hx := clipped_pixel_interval r.left r.right scale width x hw
  have hy := clipped_pixel_interval r.top r.bottom scale height y hh
  constructor
  · intro ⟨xl, xr, yt, yb⟩
    exact ⟨(hx.mp ⟨xl, xr⟩).1, (hx.mp ⟨xl, xr⟩).2.1,
      (hx.mp ⟨xl, xr⟩).2.2.1, (hx.mp ⟨xl, xr⟩).2.2.2,
      (hy.mp ⟨yt, yb⟩).1, (hy.mp ⟨yt, yb⟩).2.1,
      (hy.mp ⟨yt, yb⟩).2.2.1, (hy.mp ⟨yt, yb⟩).2.2.2⟩
  · intro ⟨xl, xr, al, ar, yt, yb, atop, ab⟩
    exact ⟨(hx.mpr ⟨xl, xr, al, ar⟩).1, (hx.mpr ⟨xl, xr, al, ar⟩).2,
      (hy.mpr ⟨yt, yb, atop, ab⟩).1, (hy.mpr ⟨yt, yb, atop, ab⟩).2⟩

-- A separating logical axis remains separating after conversion and clamp.
-- This applies even when either converted box has zero area.
theorem separated_pixel_boxes (a b : Rect) (scale width height x y : Int)
    (hs : 0 ≤ scale)
    (hsep : a.right ≤ b.left ∨ b.right ≤ a.left ∨
      a.bottom ≤ b.top ∨ b.bottom ≤ a.top) :
    ¬ (pixelContains a scale width height x y ∧
       pixelContains b scale width height x y) := by
  intro ⟨ha, hb⟩
  rcases hsep with h | h | h | h
  · exact separated_pixel_intervals a.right b.left scale width x hs h ha.2.1 hb.1
  · exact separated_pixel_intervals b.right a.left scale width x hs h hb.2.1 ha.1
  · exact separated_pixel_intervals a.bottom b.top scale height y hs h ha.2.2.2 hb.2.2.1
  · exact separated_pixel_intervals b.bottom a.top scale height y hs h hb.2.2.2 ha.2.2.1

-- The release decision consumes the arm whether or not the guard succeeds.
-- This model intentionally says nothing about Gekko's delivery of events.
def release (arm picked : Option Nat) (active enabled sameAction : Bool) :
    Option Nat × Option Nat :=
  (none, if active && enabled && sameAction && arm.isSome && arm == picked
    then arm else none)

theorem release_consumes_arm (arm picked : Option Nat) (active enabled sameAction : Bool) :
    (release arm picked active enabled sameAction).1 = none := by
  rfl

theorem release_requires_matching_arm (arm picked : Option Nat)
    (active enabled sameAction : Bool) (id : Nat)
    (h : (release arm picked active enabled sameAction).2 = some id) :
    arm = some id ∧ picked = some id ∧ active = true ∧ enabled = true ∧ sameAction = true := by
  cases arm <;> cases picked <;> cases active <;> cases enabled <;> cases sameAction <;>
    simp_all [release]

-- A matching eligible release produces exactly the armed identifier.
theorem eligible_release_activates (id : Nat) :
    (release (some id) (some id) true true true).2 = some id := by
  simp [release]

theorem second_release_cannot_activate (arm picked nextPicked : Option Nat)
    (active enabled sameAction nextActive nextEnabled nextSameAction : Bool) :
    (release (release arm picked active enabled sameAction).1 nextPicked
      nextActive nextEnabled nextSameAction).2 = none := by
  simp [release]

-- A run of releases without a new press can emit at most once, regardless
-- of subsequent picks or eligibility flags. This is a decision-model fact;
-- event delivery and rearming still require a separate trace proof.
def releaseRun (arm : Option Nat) : List (Option Nat × Bool × Bool × Bool) → Nat
  | [] => 0
  | (picked, active, enabled, sameAction) :: rest =>
    (if (release arm picked active enabled sameAction).2 |>.isSome then 1 else 0) +
      releaseRun (release arm picked active enabled sameAction).1 rest

theorem release_run_without_arm (events : List (Option Nat × Bool × Bool × Bool)) :
    releaseRun none events = 0 := by
  induction events with
  | nil => rfl
  | cons event rest ih =>
    rcases event with ⟨picked, active, enabled, sameAction⟩
    simp [releaseRun, release, ih]

theorem release_run_at_most_one (arm : Option Nat)
    (events : List (Option Nat × Bool × Bool × Bool)) :
    releaseRun arm events ≤ 1 := by
  cases events with
  | nil => simp [releaseRun]
  | cons event rest =>
    rcases event with ⟨picked, active, enabled, sameAction⟩
    simp only [releaseRun, release_consumes_arm, release_run_without_arm, Nat.add_zero]
    split <;> omega

-- Count accepted presses as the only operation that can introduce an arm.
-- A release always consumes it, including an ineligible release. Cancellation
-- removes it without producing an activation. This models decisions rather
-- than Gekko event delivery or the identity of a physical gesture.
inductive GestureOp where
  | press (id : Nat)
  | up (picked : Option Nat) (active enabled sameAction : Bool)
  | cancel

def gestureRun (arm : Option Nat) : List GestureOp → Nat × Nat
  | [] => (0, 0)
  | .press id :: rest =>
    let accepted := arm.isNone
    let tail := gestureRun (if accepted then some id else arm) rest
    (tail.1 + if accepted then 1 else 0, tail.2)
  | .up picked active enabled sameAction :: rest =>
    let result := release arm picked active enabled sameAction
    let tail := gestureRun result.1 rest
    (tail.1, tail.2 + if result.2.isSome then 1 else 0)
  | .cancel :: rest => gestureRun none rest

theorem gesture_run_bound (ops : List GestureOp) (arm : Option Nat) :
    (gestureRun arm ops).2 ≤ (gestureRun arm ops).1 + (if arm.isSome then 1 else 0) := by
  induction ops generalizing arm with
  | nil => simp [gestureRun]
  | cons op rest ih =>
    cases op with
    | press id =>
      cases arm with
      | none =>
        have h := ih (some id)
        simp [gestureRun] at h ⊢
        omega
      | some old =>
        have h := ih (some old)
        simp [gestureRun] at h ⊢
        omega
    | up picked active enabled sameAction =>
      have h := ih none
      cases arm <;> cases picked <;> cases active <;> cases enabled <;> cases sameAction <;>
        simp_all [gestureRun, release] <;> try split
      all_goals omega
    | cancel =>
      have h := ih none
      cases arm <;> simp_all [gestureRun] <;> omega

theorem gesture_run_from_empty (ops : List GestureOp) :
    (gestureRun none ops).2 ≤ (gestureRun none ops).1 := by
  simpa using gesture_run_bound ops none

#print axioms contains_intersect
#print axioms contains_three
#print axioms upper_edge_excluded
#print axioms separated_disjoint
#print axioms adjacent_buttons_disjoint
#print axioms row_advance_nonnegative
#print axioms row_buttons_separated
#print axioms lower_corner_included
#print axioms pixel_edge_center
#print axioms pixel_edge_monotone
#print axioms pixel_interval
#print axioms clipped_pixel_interval
#print axioms clipped_pixel_edge_monotone
#print axioms separated_pixel_intervals
#print axioms pixel_box_center
#print axioms separated_pixel_boxes
#print axioms release_consumes_arm
#print axioms release_requires_matching_arm
#print axioms eligible_release_activates
#print axioms second_release_cannot_activate
#print axioms release_run_without_arm
#print axioms release_run_at_most_one
#print axioms gesture_run_bound
#print axioms gesture_run_from_empty
end Widgets

namespace Widgets.History

-- Newest effect first. Assume Gekko delivers Down only after acquisition
-- (never for a duplicate), reports the captured owner on positional Up,
-- and orders cancellation before blur, deactivation or close. The pick is
-- the authoritative hit at release. Replacement rows have unique owners.
-- Moves, leave/reentry and focus-only effects do not change the arm.
structure Button where
  owner : Nat
  action : Nat
  deriving DecidableEq

structure Press where
  button : Button
  serial : Nat
  deriving DecidableEq

inductive Effect where
  | down (b : Button)
  | publish (enabledVisible : List Button)
  | failed
  | neutral
  | cancel
  | close
  | up (captured picked : Nat) (positional active : Bool)

structure State where
  issued : Nat
  armed : Option Press

def step (s : State) : Effect → State
  | .down b => ⟨s.issued + 1, some ⟨b, s.issued + 1⟩⟩
  | .publish rows => {s with armed := s.armed.filter (fun p => decide (p.button ∈ rows))}
  | .neutral | .failed => s
  | .cancel | .close | .up .. => ⟨s.issued, none⟩

def run : List Effect → State
  | [] => ⟨0, none⟩
  | e :: rest => step (run rest) e

-- A history witness ends at the last delivered Down. Publication
-- preserves it precisely while the same enabled, visible action remains.
def continuous (b : Button) : List Effect → Prop
  | [] => False
  | .down other :: _ => b = other
  | .publish rows :: rest => b ∈ rows ∧ continuous b rest
  | .neutral :: rest | .failed :: rest => continuous b rest
  | _ => False

theorem live (history : List Effect) (p : Press) :
    (run history).armed = some p ↔
      continuous p.button history ∧ p.serial = (run history).issued := by
  induction history with
  | nil => simp [run, continuous]
  | cons e rest ih =>
    cases e with
    | down b =>
      cases p
      simp [run, step, continuous, eq_comm]
    | publish rows =>
      simp [run, step, continuous, Option.filter_eq_some_iff, ih, and_comm, and_assoc]
    | _ => simp [run, step, continuous, ih]

def emit (s : State) (captured picked : Nat) (positional active : Bool) :=
  s.armed.filter fun p =>
    positional && active && captured == p.button.owner && picked == p.button.owner

theorem eligible (h : List Effect) (p : Press) (c k : Nat) (pos active : Bool) :
    emit (run h) c k pos active = some p ↔
    continuous p.button h ∧ p.serial = (run h).issued ∧
    pos = true ∧ active = true ∧ c = p.button.owner ∧ k = p.button.owner := by
  simp [emit, Option.filter_eq_some_iff, live, and_assoc]

theorem failed_stutters (h : List Effect) : run (.failed :: h) = run h := rfl

theorem reorder (h : List Effect) (a b : List Button) (perm : a.Perm b) (p : Press) :
    (run (.publish a :: h)).armed = some p ↔ (run (.publish b :: h)).armed = some p := by
  rw [live, live]
  simp [continuous, run, step, perm.mem_iff]

theorem replaced (h : List Effect) (b : Button) (n : Nat) (different : n ≠ b.action) :
    ¬ continuous b (.publish [⟨b.owner,n⟩] :: h) := by
  cases b
  simp_all [continuous, Ne.symm different]

-- After any release, no live serial is as old as the consumed serial.
theorem since_up (later h : List Effect) (c k : Nat) (pos active : Bool) :
    let t := run (later ++ .up c k pos active :: h)
    (run h).issued ≤ t.issued ∧ ∀ p, t.armed = some p → (run h).issued < p.serial := by
  induction later with
  | nil => simp [run, step]
  | cons e rest ih =>
    dsimp only at ih ⊢
    simp only [List.cons_append, run]
    cases e with
    | down b =>
      simp only [step, Option.some.injEq]
      exact ⟨Nat.le.step ih.1, fun p hp => hp ▸ Nat.lt_succ_of_le ih.1⟩
    | publish rows =>
      exact ⟨ih.1, fun p hp => ih.2 p (Option.filter_eq_some_iff.mp hp).1⟩
    | failed | neutral => exact ih
    | _ => exact ⟨ih.1, by simp [step]⟩

theorem distinct_emissions (later h : List Effect) (a b : Press)
    (c k c' k' : Nat) (pos active pos' active' : Bool)
    (first : emit (run h) c k pos active = some a)
    (second : emit (run (later ++ .up c k pos active :: h)) c' k' pos' active' = some b) :
    a.serial < b.serial := by
  rw [((eligible ..).mp first).2.1]
  exact (since_up later h c k pos active).2 b (Option.filter_eq_some_iff.mp second).1

theorem restored_action_stays_cancelled (h : List Effect) (b : Button)
    (replacement : List Button) (absent : b ∉ replacement) (p : Press)
    (same : p.button = b) :
    (run (.publish [b] :: .publish replacement :: h)).armed ≠ some p := by
  rw [Ne, live]
  simp [continuous, same, absent]

#print axioms live
#print axioms eligible
#print axioms failed_stutters
#print axioms reorder
#print axioms replaced
#print axioms restored_action_stays_cancelled
#print axioms since_up
#print axioms distinct_emissions
end Widgets.History

namespace Widgets.Row

-- Integer stage after the host checked the finite raw metrics and rounded
-- upwards. x and y are signed origins, widths and heights are ticks.
structure Metric where
  advance : Nat
  height : Nat

def width (m : Metric) := m.advance + 1024
def gap : Nat := 256

def next (xs : List Metric) : Nat :=
  match xs with
  | [] => 0
  | m :: rest => width m + gap + next rest

def extent (xs : List Metric) := next xs - gap

def tallest (xs : List Metric) : Nat :=
  match xs with
  | [] => 0
  | m :: rest => max m.height (tallest rest)

def height (xs : List Metric) := if xs.isEmpty then 0 else tallest xs + 512

theorem next_append (a b : List Metric) : next (a ++ b) = next a + next b := by
  induction a with
  | nil => simp [next]
  | cons m ms ih => simp [next, ih, Nat.add_assoc]

theorem next_sum (xs : List Metric) :
    next xs = (xs.map width).sum + 256 * xs.length := by
  induction xs with
  | nil => rfl
  | cons m rest ih =>
    simp only [next, gap, List.map_cons, List.sum_cons, List.length_cons]
    omega

theorem extent_formula (xs : List Metric) :
    extent xs = (xs.map width).sum + 256 * (xs.length - 1) := by
  unfold extent
  rw [next_sum]
  cases xs with
  | nil => rfl
  | cons m ms => simp only [List.length_cons, gap]; omega

theorem uniform_height (xs : List Metric) (m : Metric) (member : m ∈ xs) :
    m.height + 512 ≤ height xs := by
  have h : m.height ≤ tallest xs := by
    induction xs with
    | nil => simp at member
    | cons a rest ih =>
      rcases List.mem_cons.mp member with rfl | hr
      · exact Nat.le_max_left ..
      · exact Nat.le_trans (ih hr) (Nat.le_max_right ..)
  cases xs with
  | nil => simp at member
  | cons a rest => simp [height]; exact h

def fits (x y : Int) (xs : List Metric) : Prop :=
  -8388608 ≤ x ∧ -8388608 ≤ y ∧ extent xs ≤ 8388608 ∧ height xs ≤ 8388608 ∧
  x + extent xs ≤ 8388608 ∧ y + height xs ≤ 8388608

instance (x y : Int) (xs : List Metric) : Decidable (fits x y xs) := by
  unfold fits
  infer_instance

-- Check one further prior on every iteration, including the empty row.
def checked (x y : Int) (prior : List Metric) : List Metric → Bool
  | [] => decide (fits x y prior)
  | m :: rest => decide (fits x y prior) && checked x y (prior ++ [m]) rest

theorem prefixes (x y : Int) (prior xs : List Metric) :
    checked x y prior xs = true ↔
      ∀ a b, xs = a ++ b → fits x y (prior ++ a) := by
  induction xs generalizing prior with
  | nil => simp [checked]
  | cons m rest ih =>
    rw [checked, Bool.and_eq_true, decide_eq_true_eq, ih]
    constructor
    · rintro ⟨here, later⟩ a b eq
      cases a with
      | nil => simpa using here
      | cons a tail =>
        simp only [List.cons_append, List.cons.injEq] at eq
        obtain ⟨rfl, h⟩ := eq
        simpa using later tail b h
    · intro all
      constructor
      · simpa using all [] (m :: rest) rfl
      · intro a b eq
        simpa using all (m :: a) b (by simp [eq])

theorem contained (x y : Int) (pre post : List Metric) (m : Metric)
    (ok : fits x y (pre ++ m :: post)) :
    x ≤ x + next pre ∧ x + next pre + width m ≤ x + extent (pre ++ m :: post) ∧
    x + next pre + width m ≤ 8388608 ∧ m.advance ≤ 8388608 ∧ m.height ≤ 8388608 := by
  have h := uniform_height (pre ++ m :: post) m (by simp)
  unfold fits extent at ok
  unfold extent
  rw [next_append, next] at ok ⊢
  unfold width at *
  omega

theorem gap_exact (x : Int) (pre : List Metric) (m : Metric) :
    x + next (pre ++ [m]) = x + next pre + width m + 256 := by
  rw [next_append]
  simp only [next, gap]
  omega

-- Picking through any clip implies picking inside the full button.
-- Two distinct positions cannot both contain the same coordinate.
theorem unique_hit (x hit : Int) (pre middle : List Metric) (m : Metric)
    (first : hit < x + next pre + width m)
    (later : x + next ((pre ++ [m]) ++ middle) ≤ hit) : False := by
  rw [next_append] at later
  have h := gap_exact x pre m
  omega

theorem intermediate (x y : Int) (w advance : Nat)
    (ox : -8388608 ≤ x ∧ x ≤ 8388608) (oy : -8388608 ≤ y ∧ y ≤ 8388608)
    (acc : w ≤ 8388608) (metric : advance ≤ 8388608) :
    -9223372036854775808 ≤ x-y ∧ x-y < 9223372036854775808 ∧
    -9223372036854775808 ≤ x+w+256+advance+1024 ∧
    x+w+256+advance+1024 < 9223372036854775808 := by omega

#print axioms next_append
#print axioms next_sum
#print axioms extent_formula
#print axioms uniform_height
#print axioms prefixes
#print axioms contained
#print axioms gap_exact
#print axioms unique_hit
#print axioms intermediate

end Widgets.Row
