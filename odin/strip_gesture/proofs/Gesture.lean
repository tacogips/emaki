/-
  Gesture.lean: mathematical model of odin/strip_gesture with proofs.

  Scope. Quantities are integers standing for exact rationals in a common
  unit, so nothing here depends on floating point rounding. Positions that meet
  the glide law are scaled by 4 (`4 * p`), which makes the law linear:

      p' = p + v * (1 - d) / 4        v' = d * v        (0 <= d <= 1)

  becomes `4 * (p' - p) = v - v'` together with the decay bounds `Decay v v'`
  (v' lies between 0 and v), which is exactly what `0 <= d <= 1` means for the
  new velocity. A factor of exp(-4 * dt) with dt in [0, 1/30] is such a d.

  Proved:

    * clamp containment, idempotence and identity inside the bounds,
    * immediate reversal after rebasing at either bound (positive scale,
      in-range reverse displacement),
    * the speed filter yields zero or a magnitude in [50, 8000],
    * the dt clamp stays in [0, 1/30] (as a bound on any cap),
    * glide: conservation of the projected rest before clipping, monotone
      travel toward the rest, no overshoot of the unclipped rest, and equality
      of the clamped rest with the stopped bound after a directional overshoot,
    * the bounded ring: indices stay below 16 and the count never exceeds 16,
    * sticky placement movement under any suffix,
    * a valid replay implies both first hits are the same present ID,
    * single consumption of a claimed physical up, never during replay,
    * the trigger is present exactly in Pending/Panning and the glide exactly in
      Gliding in every state reachable through the transition relation.

  Not covered (checked by Odin tests, Quint replay and review): floating point
  rounding, exp, f32 overflow handling, storage and the correspondence between
  these definitions and the Odin source. No sorry, admit or axiom is used.
-/

namespace Emaki.StripGesture

/-! ## Clamp -/

/-- `clamp lo hi x` for `lo <= hi`, the Rust `Ord::clamp` on integers. -/
def clamp (lo hi x : Int) : Int := max lo (min x hi)

theorem clamp_ge (lo hi x : Int) (_h : lo ≤ hi) : lo ≤ clamp lo hi x := by
  unfold clamp
  omega

theorem clamp_le (lo hi x : Int) (h : lo ≤ hi) : clamp lo hi x ≤ hi := by
  unfold clamp
  omega

/-- Containment: the clamped value always lies in `[lo, hi]`. -/
theorem clamp_mem (lo hi x : Int) (h : lo ≤ hi) : lo ≤ clamp lo hi x ∧ clamp lo hi x ≤ hi :=
  ⟨clamp_ge lo hi x h, clamp_le lo hi x h⟩

theorem clamp_id (lo hi x : Int) (h1 : lo ≤ x) (h2 : x ≤ hi) : clamp lo hi x = x := by
  unfold clamp
  omega

theorem clamp_idem (lo hi x : Int) (h : lo ≤ hi) : clamp lo hi (clamp lo hi x) = clamp lo hi x :=
  clamp_id lo hi _ (clamp_ge lo hi x h) (clamp_le lo hi x h)

theorem clamp_of_gt (lo hi x : Int) (h : hi < x) (hl : lo ≤ hi) : clamp lo hi x = hi := by
  unfold clamp
  omega

theorem clamp_of_lt (lo hi x : Int) (h : x < lo) (_hl : lo ≤ hi) : clamp lo hi x = lo := by
  unfold clamp
  omega

/-! ## Tracking: raw camera, overshoot and immediate reversal

`disp` is the camera displacement `(anchor_x - x) * scale` of the move.
Positive scale and a pointer displacement `d` give `disp = -(d * scale)`. -/

/-- Camera for a move: `clamp 0 mx (anchorCam + disp)`. -/
def track (mx anchorCam disp : Int) : Int := clamp 0 mx (anchorCam + disp)

/-- After an overshoot both anchors move to the pointer and the clamped camera. -/
def rebase (mx anchorCam disp : Int) : Int := track mx anchorCam disp

theorem track_mem (mx a disp : Int) (h : 0 ≤ mx) : 0 ≤ track mx a disp ∧ track mx a disp ≤ mx :=
  clamp_mem 0 mx _ h

/-- With a pointer step of `d > 0` and positive scale the displacement is negative. -/
theorem displacement_sign (d s : Int) (hd : 0 < d) (hs : 0 < s) : -(d * s) < 0 := by
  have h := Int.mul_pos hd hs
  first
    | omega
    | exact Int.neg_neg_of_pos h

/-- Immediate reversal from the upper bound: after the anchors reset to `mx`,
a reverse move whose camera displacement `m` is in `(0, mx]` lands strictly below
the bound, at exactly `mx - m`. -/
theorem reverse_from_upper (mx m : Int) (hm : 0 < m) (hmx : m ≤ mx) :
    track mx mx (-m) = mx - m ∧ track mx mx (-m) < mx := by
  unfold track clamp
  omega

/-- Immediate reversal from the lower bound. -/
theorem reverse_from_lower (mx m : Int) (hm : 0 < m) (hmx : m ≤ mx) :
    track mx 0 m = m ∧ 0 < track mx 0 m := by
  unfold track clamp
  omega

/-- An overshoot is detected exactly when the raw value differs from the clamped one. -/
theorem overshoot_iff (mx a disp : Int) (h : 0 ≤ mx) :
    (a + disp ≠ track mx a disp) ↔ (a + disp < 0 ∨ mx < a + disp) := by
  unfold track clamp
  omega

/-- Resetting the anchors to the clamped camera is idempotent: a repeat move at
the same pointer position reproduces the camera. -/
theorem rebase_repeat (mx a disp : Int) (h : 0 ≤ mx) :
    track mx (rebase mx a disp) 0 = track mx a disp := by
  unfold rebase track clamp
  omega

/-! ## Velocity filter -/

/-- Speed cap of ±8000. -/
def capSpeed (v : Int) : Int := max (-8000) (min v 8000)

/-- Speeds strictly below 50 in magnitude become zero. -/
def floorSpeed (v : Int) : Int := if -50 < v ∧ v < 50 then 0 else v

def speed (v : Int) : Int := floorSpeed (capSpeed v)

theorem speed_zero_or_in_range (v : Int) :
    speed v = 0 ∨ (50 ≤ speed v ∧ speed v ≤ 8000) ∨ (-8000 ≤ speed v ∧ speed v ≤ -50) := by
  unfold speed floorSpeed capSpeed
  split <;> omega

theorem speed_edge_50 : speed 50 = 50 ∧ speed 49 = 0 ∧ speed (-50) = -50 ∧ speed (-49) = 0 := by
  first
    | decide
    | simp [speed, floorSpeed, capSpeed]

theorem speed_cap : speed 100000 = 8000 ∧ speed (-100000) = -8000 := by
  first
    | decide
    | simp [speed, floorSpeed, capSpeed]

/-- The dt clamp (for any nonnegative cap such as 1/30) stays in `[0, cap]`. -/
def dtClamp (dt cap : Int) : Int := max 0 (min dt cap)

theorem dtClamp_mem (dt cap : Int) (h : 0 ≤ cap) : 0 ≤ dtClamp dt cap ∧ dtClamp dt cap ≤ cap := by
  unfold dtClamp
  omega

/-! ## Glide

`GlideStep p v p' v'` relates one frame, with positions scaled by 4 so that the
law is linear: `4 * (p' - p) = v - v'`. `Decay v v'` says `v'` lies between 0 and
`v` (a decay factor in [0, 1]). -/

def GlideStep (p v p' v' : Int) : Prop := 4 * (p' - p) = v - v'

def Decay (v v' : Int) : Prop := (0 ≤ v → 0 ≤ v' ∧ v' ≤ v) ∧ (v ≤ 0 → v ≤ v' ∧ v' ≤ 0)

/-- The projected rest, scaled by 4 and before clipping. -/
def rest4 (p v : Int) : Int := 4 * p + v

/-- Conservation of the projected rest `p + v/4` before clipping. -/
theorem rest_conserved (p v p' v' : Int) (h : GlideStep p v p' v') : rest4 p' v' = rest4 p v := by
  unfold GlideStep at h
  unfold rest4
  omega

/-- Clamped rest is conserved too, so completing a glide anywhere equals the
projection taken at the release. -/
theorem clamped_rest_conserved (lo hi p v p' v' : Int) (h : GlideStep p v p' v') :
    clamp (4 * lo) (4 * hi) (rest4 p' v') = clamp (4 * lo) (4 * hi) (rest4 p v) := by
  rw [rest_conserved p v p' v' h]

/-- Forward travel (v >= 0): position does not move backward and never passes the rest. -/
theorem forward_travel (p v p' v' : Int) (h : GlideStep p v p' v') (d : Decay v v') (hv : 0 ≤ v) :
    p ≤ p' ∧ 4 * p' ≤ rest4 p v := by
  unfold GlideStep at h
  unfold Decay at d
  unfold rest4
  have := d.1 hv
  omega

/-- Backward travel (v <= 0), the mirror image. -/
theorem backward_travel (p v p' v' : Int) (h : GlideStep p v p' v') (d : Decay v v') (hv : v ≤ 0) :
    p' ≤ p ∧ rest4 p v ≤ 4 * p' := by
  unfold GlideStep at h
  unfold Decay at d
  unfold rest4
  have := d.2 hv
  omega

/-- A decay never reverses the velocity sign. -/
theorem decay_keeps_sign (v v' : Int) (d : Decay v v') (hv : 0 ≤ v) : 0 ≤ v' := by
  unfold Decay at d
  exact (d.1 hv).1

/-- Directional overshoot at the upper bound: if the step passes `hi` the clamped
projected rest is exactly `4 * hi`, which is where the glide stops. -/
theorem overshoot_upper (lo hi p v p' v' : Int) (hl : lo ≤ hi) (h : GlideStep p v p' v')
    (d : Decay v v') (hv : 0 ≤ v) (over : hi < p') :
    clamp (4 * lo) (4 * hi) (rest4 p v) = 4 * hi := by
  have t := forward_travel p v p' v' h d hv
  unfold rest4 at t
  unfold clamp rest4
  omega

/-- The same at the lower bound. -/
theorem overshoot_lower (lo hi p v p' v' : Int) (hl : lo ≤ hi) (h : GlideStep p v p' v')
    (d : Decay v v') (hv : v ≤ 0) (over : p' < lo) :
    clamp (4 * lo) (4 * hi) (rest4 p v) = 4 * lo := by
  have t := backward_travel p v p' v' h d hv
  unfold rest4 at t
  unfold clamp rest4
  omega

/-- A stopped glide (v = 0) projects to its own position. -/
theorem stopped_rest (lo hi p : Int) (h : lo ≤ p) (h2 : p ≤ hi) :
    clamp (4 * lo) (4 * hi) (rest4 p 0) = 4 * p := by
  unfold clamp rest4
  omega

/-! ## Sample ring -/

theorem ring_index_lt (head i : Nat) : (head + i) % 16 < 16 :=
  Nat.mod_lt _ (by decide)

/-- Count after appending: evict the oldest when full. -/
def appendCount (c : Nat) : Nat := if c = 16 then 16 else c + 1

theorem appendCount_le (c : Nat) (h : c ≤ 16) : appendCount c ≤ 16 := by
  unfold appendCount
  split <;> omega

theorem appendCount_pos (c : Nat) : 1 ≤ appendCount c := by
  unfold appendCount
  split <;> omega

/-- The oldest sample is evicted (head advances modulo 16) only when full. -/
def appendHead (head c : Nat) : Nat := if c = 16 then (head + 1) % 16 else head

theorem appendHead_lt (head c : Nat) (h : head < 16) : appendHead head c < 16 := by
  unfold appendHead
  split
  · exact Nat.mod_lt _ (by decide)
  · exact h

/-! ## Sticky movement -/

def movedStep (prev cause : Bool) : Bool := prev || cause

theorem sticky_step (c : Bool) : movedStep true c = true := by
  simp [movedStep]

/-- Once movement is recorded it stays recorded under any suffix of observations. -/
theorem sticky (xs : List Bool) : xs.foldl movedStep true = true := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    simp only [List.foldl_cons, sticky_step]
    exact ih

theorem moved_monotone (prev c : Bool) (h : prev = true) : movedStep prev c = true := by
  subst h
  exact sticky_step c

/-! ## Replay identity -/

/-- Valid click: a present press target and both release-time hits equal it. -/
def clickValid (target hit1 hit2 : Option Nat) : Prop :=
  target.isSome = true ∧ hit1 = target ∧ hit2 = target

theorem valid_same_id (t a b : Option Nat) (h : clickValid t a b) :
    a = b ∧ a.isSome = true := by
  unfold clickValid at h
  obtain ⟨hs, ha, hb⟩ := h
  exact ⟨ha.trans hb.symm, by rw [ha]; exact hs⟩

theorem no_target_never_valid (a b : Option Nat) : ¬ clickValid none a b := by
  intro h
  unfold clickValid at h
  obtain ⟨hs, _, _⟩ := h
  simp at hs

/-- Pane IDs zero and `2^64 - 1` are ordinary present IDs. -/
theorem zero_and_max_ids_valid :
    clickValid (some 0) (some 0) (some 0) ∧
    clickValid (some 18446744073709551615) (some 18446744073709551615) (some 18446744073709551615) := by
  simp [clickValid]

/-! ## Up ownership -/

/-- `onUp owned button replaying` returns the new ownership and whether the up was consumed. -/
def onUp (o b : Option Nat) (replaying : Bool) : Option Nat × Bool :=
  if replaying = false ∧ o.isSome = true ∧ o = b then (none, true) else (o, false)

theorem onUp_match (n : Nat) : onUp (some n) (some n) false = (none, true) := by
  simp [onUp]

theorem onUp_replay (o b : Option Nat) : onUp o b true = (o, false) := by
  simp [onUp]

theorem onUp_other (o b : Option Nat) (h : o ≠ b) : onUp o b false = (o, false) := by
  simp [onUp, h]

theorem onUp_absent (b : Option Nat) : onUp none b false = (none, false) := by
  simp [onUp]

/-- A claimed up is consumed once: the second matching up is not consumed. -/
theorem consume_once (n : Nat) :
    onUp (onUp (some n) (some n) false).1 (some n) false = (none, false) := by
  simp [onUp]

/-! ## Phase / trigger / glide invariant -/

inductive Phase where
  | idle
  | pending
  | panning
  | gliding
  deriving DecidableEq

structure S where
  phase : Phase
  trig : Bool
  glide : Bool

/-- The trigger exists exactly in Pending/Panning; the glide exactly in Gliding. -/
def inv (s : S) : Prop :=
  (s.trig = true ↔ (s.phase = Phase.pending ∨ s.phase = Phase.panning)) ∧
  (s.glide = true ↔ s.phase = Phase.gliding)

/-- States reachable through the transition relation of machine.odin. Cancel,
deactivation and a mismatching nothing-to-do release never keep a trigger or
glide; a wheel interruption and a completed glide return to Idle. -/
inductive Reach : S → Prop where
  | init : Reach ⟨Phase.idle, false, false⟩
  | begin : Reach ⟨Phase.idle, false, false⟩ → Reach ⟨Phase.pending, true, false⟩
  | cross : Reach ⟨Phase.pending, true, false⟩ → Reach ⟨Phase.panning, true, false⟩
  | click : Reach ⟨Phase.pending, true, false⟩ → Reach ⟨Phase.idle, false, false⟩
  | startGlide : Reach ⟨Phase.panning, true, false⟩ → Reach ⟨Phase.gliding, false, true⟩
  | settleFree : Reach ⟨Phase.panning, true, false⟩ → Reach ⟨Phase.idle, false, false⟩
  | cancel (s : S) : Reach s → Reach ⟨Phase.idle, false, false⟩
  | interrupt : Reach ⟨Phase.gliding, false, true⟩ → Reach ⟨Phase.idle, false, false⟩
  | finish : Reach ⟨Phase.gliding, false, true⟩ → Reach ⟨Phase.idle, false, false⟩

theorem reach_inv (s : S) (h : Reach s) : inv s := by
  cases h <;> simp [inv]

/-- Idle has neither a trigger nor a glide. -/
theorem idle_has_neither (t g : Bool) (h : Reach ⟨Phase.idle, t, g⟩) : t = false ∧ g = false := by
  simpa [inv] using reach_inv _ h

end Emaki.StripGesture
