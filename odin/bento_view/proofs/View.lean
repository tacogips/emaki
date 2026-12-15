/-
  View.lean: mathematical model of the Bento view clipping, scroll and frame accounting.

  Scope. Functions over `Int`/`Nat` that restate
    * odin/bento_view/interaction/geom.odin: `device_edge`, `device_box`, `scroll_clamp`;
    * odin/bento_view/interaction/lifetime.odin: the one-frame lifetime state machine.

  Clipping. A logical edge is the exact fixed-point rational n/d with a common positive
  denominator d. The device scale s is 1 or 2, so s*n is an exact integer numerator (the
  f64 product in Odin is exact for every f32 input at these scales). The device edge is
  `clamp(ceil(s*n/d - 1/2), 0, L)`. With v = s*n that equals
  `max 0 (min L (cdiv (2v - d) (2d)))` where `cdiv a b = -((-a)/b)` is the ceiling division
  by a positive divisor. Pixel i has its center at (2i+1)/2, i.e. scaled numerator
  c = (2i+1)*d against 2*v. Proven:
    * `pixel_iff_center`: i is in the half-open scissor [edge lo, edge hi) iff
      2*lo <= c < 2*hi (the pixel center lies in the transformed interval);
    * `scissor_iff_ancestors`: that scissor of the intersection of any list of ancestor
      intervals equals "the center lies in every ancestor interval";
    * emptiness, monotonicity, adjacent disjointness and coverage, and the lift to both axes.

  Scroll. `scrollClamp` is bounded by [0, max 0 (content - viewport)], idempotent, the
  identity on its range, and screen/content translation are mutual inverses on visible
  points, which land inside the content when the content is at least a viewport tall.

  Frame accounting. `Step` mirrors the transitions of lifetime.odin (phases as numbers:
  0 Idle, 1 Reserved, 2 Prepared, 3 Encoded, 4 Submitted, 5 Faulted). `Safe` mirrors
  `life_safe`; it holds for every reachable state, occupancy stays in {0,1}, and a frame
  that is encoded, submitted or faulted keeps its generation until retired by a completion,
  an abandonment proven by the submitted count, or a drained close.

  Not covered (tests, replay and review): f32/f64 rounding and conversion, allocation, event
  routing, GPU behavior and pixels. Generation counters are modeled as unbounded `Nat`; the
  Odin code refuses to wrap (`Overflow`). This is a mathematical contract with no runtime
  Lean dependency. No sorry, admit or axiom is used.
-/

namespace Emaki.BentoView

/-! ## Ceiling division and the device edge -/

/-- Ceiling division by a positive divisor. -/
def cdiv (a b : Int) : Int := -((-a) / b)

theorem cdiv_le_iff (a b i : Int) (hb : 0 < b) : cdiv a b ≤ i ↔ a ≤ i * b := by
  unfold cdiv
  have h : (-i ≤ -a / b ↔ -i * b ≤ -a) := Int.le_ediv_iff_mul_le hb
  rw [Int.neg_mul] at h
  omega

/-- `device_edge` over the scaled numerator `v = s*n`, denominator `d`, limit `L`. -/
def edge (v d L : Int) : Int := max 0 (min L (cdiv (2 * v - d) (2 * d)))

theorem edge_bounds (v d L : Int) (hL : 0 ≤ L) : 0 ≤ edge v d L ∧ edge v d L ≤ L := by
  unfold edge
  omega

/-- For an in-bounds pixel, the edge is at or left of the pixel iff the edge point is at or
left of the pixel center. -/
theorem edge_le_iff (v d L i : Int) (hd : 0 < d) (hi0 : 0 ≤ i) (hiL : i < L) :
    edge v d L ≤ i ↔ 2 * v ≤ (2 * i + 1) * d := by
  unfold edge
  have key := cdiv_le_iff (2 * v - d) (2 * d) i (by omega)
  have e : i * (2 * d) = (2 * i + 1) * d - d := by
    rw [Int.add_mul, Int.one_mul, ← Int.mul_assoc i, Int.mul_comm i 2]
    omega
  rw [e] at key
  generalize cdiv (2 * v - d) (2 * d) = q at key ⊢
  generalize (2 * i + 1) * d = c at key ⊢
  omega

/-- Pixel `i` lies in the half-open scissor `[edge lo, edge hi)`. -/
def Member (lo hi d L i : Int) : Prop := edge lo d L ≤ i ∧ i < edge hi d L

theorem member_bounds (lo hi d L i : Int) (hL : 0 ≤ L) (h : Member lo hi d L i) :
    0 ≤ i ∧ i < L := by
  have a := edge_bounds lo d L hL
  have b := edge_bounds hi d L hL
  unfold Member at h
  omega

/-- The clipping contract: membership in the clamped half-open scissor is exactly "the
pixel center lies in the transformed interval", for every integer pixel (pixels outside
`[0, L)` are never members). -/
theorem pixel_iff_center (lo hi d L i : Int) (hd : 0 < d) (hL : 0 ≤ L) :
    Member lo hi d L i ↔
      (0 ≤ i ∧ i < L) ∧ 2 * lo ≤ (2 * i + 1) * d ∧ (2 * i + 1) * d < 2 * hi := by
  constructor
  · intro h
    have hb := member_bounds lo hi d L i hL h
    have h1 := edge_le_iff lo d L i hd hb.1 hb.2
    have h2 := edge_le_iff hi d L i hd hb.1 hb.2
    unfold Member at h
    generalize edge lo d L = a at h1 h
    generalize edge hi d L = b at h2 h
    generalize (2 * i + 1) * d = c at h1 h2 ⊢
    omega
  · intro ⟨hb, hc1, hc2⟩
    have h1 := edge_le_iff lo d L i hd hb.1 hb.2
    have h2 := edge_le_iff hi d L i hd hb.1 hb.2
    unfold Member
    generalize edge lo d L = a at h1 ⊢
    generalize edge hi d L = b at h2 ⊢
    generalize (2 * i + 1) * d = c at h1 h2 hc1 hc2
    omega

/-! ## Intervals, intersection and ancestors -/

/-- The center `c` (scaled by `2d`) lies in the interval with numerators `p` at scale `s`. -/
def InI (s : Int) (p : Int × Int) (c : Int) : Prop := 2 * (s * p.1) ≤ c ∧ c < 2 * (s * p.2)

def inter (p q : Int × Int) : Int × Int := (max p.1 q.1, min p.2 q.2)

theorem inI_inter (s : Int) (hs : s = 1 ∨ s = 2) (p q : Int × Int) (c : Int) :
    InI s (inter p q) c ↔ InI s p c ∧ InI s q c := by
  unfold InI inter
  rcases hs with rfl | rfl <;> omega

/-- Intersection of a base interval with any list of ancestors. -/
def meet (base : Int × Int) : List (Int × Int) → Int × Int
  | [] => base
  | x :: xs => inter x (meet base xs)

theorem inI_meet (s : Int) (hs : s = 1 ∨ s = 2) (base : Int × Int) (l : List (Int × Int))
    (c : Int) : InI s (meet base l) c ↔ InI s base c ∧ ∀ x ∈ l, InI s x c := by
  induction l with
  | nil => simp [meet]
  | cons x xs ih =>
    show InI s (inter x (meet base xs)) c ↔ _
    rw [inI_inter s hs, ih]
    simp only [List.mem_cons, forall_eq_or_imp]
    exact and_left_comm

/-- Transformed ancestors: the scissor of the intersected rectangle contains exactly the
in-bounds pixels whose centers lie in the base interval and in every ancestor interval. -/
theorem scissor_iff_ancestors (s : Int) (hs : s = 1 ∨ s = 2) (base : Int × Int)
    (l : List (Int × Int)) (d L i : Int) (hd : 0 < d) (hL : 0 ≤ L) :
    Member (s * (meet base l).1) (s * (meet base l).2) d L i ↔
      (0 ≤ i ∧ i < L) ∧ InI s base ((2 * i + 1) * d) ∧
        ∀ x ∈ l, InI s x ((2 * i + 1) * d) := by
  rw [pixel_iff_center _ _ d L i hd hL]
  have h := inI_meet s hs base l ((2 * i + 1) * d)
  unfold InI at h ⊢
  constructor
  · intro ⟨hb, h1, h2⟩
    exact ⟨hb, h.mp ⟨h1, h2⟩⟩
  · intro ⟨hb, h3⟩
    have := h.mpr h3
    exact ⟨hb, this.1, this.2⟩

/-! ## Emptiness, monotonicity, adjacency -/

/-- A logically empty interval has no member pixel (the device box is empty). -/
theorem member_empty (lo hi d L i : Int) (hd : 0 < d) (hL : 0 ≤ L) (h : hi ≤ lo) :
    ¬ Member lo hi d L i := by
  intro hm
  have := (pixel_iff_center lo hi d L i hd hL).mp hm
  obtain ⟨_, h1, h2⟩ := this
  omega

/-- An empty device scissor has no member. -/
theorem member_empty_box (lo hi d L i : Int) (h : edge hi d L ≤ edge lo d L) :
    ¬ Member lo hi d L i := by
  unfold Member
  omega

/-- Widening the interval never removes a pixel. -/
theorem member_mono (lo1 hi1 lo2 hi2 d L i : Int) (hd : 0 < d) (hL : 0 ≤ L)
    (h1 : lo2 ≤ lo1) (h2 : hi1 ≤ hi2) (hm : Member lo1 hi1 d L i) : Member lo2 hi2 d L i := by
  have := (pixel_iff_center lo1 hi1 d L i hd hL).mp hm
  obtain ⟨hb, c1, c2⟩ := this
  exact (pixel_iff_center lo2 hi2 d L i hd hL).mpr ⟨hb, by omega, by omega⟩

/-- Adjacent clips share the same exact edge: no pixel belongs to both. -/
theorem adjacent_disjoint (lo m hi d L i : Int) :
    ¬ (Member lo m d L i ∧ Member m hi d L i) := by
  intro h
  obtain ⟨h1, h2⟩ := h
  unfold Member at h1 h2
  omega

/-- Adjacent clips cover exactly the union clip. -/
theorem adjacent_cover (lo m hi d L i : Int) (hd : 0 < d) (hL : 0 ≤ L) (h1 : lo ≤ m)
    (h2 : m ≤ hi) :
    Member lo hi d L i ↔ Member lo m d L i ∨ Member m hi d L i := by
  constructor
  · intro h
    have := (pixel_iff_center lo hi d L i hd hL).mp h
    obtain ⟨hb, c1, c2⟩ := this
    by_cases hc : (2 * i + 1) * d < 2 * m
    · left
      exact (pixel_iff_center lo m d L i hd hL).mpr ⟨hb, c1, hc⟩
    · right
      exact (pixel_iff_center m hi d L i hd hL).mpr ⟨hb, by omega, c2⟩
  · intro h
    rcases h with h | h
    · exact member_mono lo m lo hi d L i hd hL (Int.le_refl lo) h2 h
    · exact member_mono m hi lo hi d L i hd hL h1 (Int.le_refl hi) h

/-! ## Both axes -/

/-- A pixel `(i, j)` lies in the 2D scissor iff it lies in both axis scissors. -/
def Member2 (xlo xhi dx Lx i ylo yhi dy Ly j : Int) : Prop :=
  Member xlo xhi dx Lx i ∧ Member ylo yhi dy Ly j

theorem pixel2_iff_centers (xlo xhi dx Lx i ylo yhi dy Ly j : Int) (hdx : 0 < dx)
    (hLx : 0 ≤ Lx) (hdy : 0 < dy) (hLy : 0 ≤ Ly) :
    Member2 xlo xhi dx Lx i ylo yhi dy Ly j ↔
      ((0 ≤ i ∧ i < Lx) ∧ 2 * xlo ≤ (2 * i + 1) * dx ∧ (2 * i + 1) * dx < 2 * xhi) ∧
      ((0 ≤ j ∧ j < Ly) ∧ 2 * ylo ≤ (2 * j + 1) * dy ∧ (2 * j + 1) * dy < 2 * yhi) := by
  unfold Member2
  rw [pixel_iff_center xlo xhi dx Lx i hdx hLx, pixel_iff_center ylo yhi dy Ly j hdy hLy]

/-- Any 2D scissor is inside the attachment. -/
theorem member2_inbounds (xlo xhi dx Lx i ylo yhi dy Ly j : Int) (hLx : 0 ≤ Lx)
    (hLy : 0 ≤ Ly) (h : Member2 xlo xhi dx Lx i ylo yhi dy Ly j) :
    (0 ≤ i ∧ i < Lx) ∧ (0 ≤ j ∧ j < Ly) :=
  ⟨member_bounds _ _ _ _ _ hLx h.1, member_bounds _ _ _ _ _ hLy h.2⟩

/-! ## Scroll clamp -/

/-- `scroll_clamp`: the offset bounded to `[0, max 0 (content - viewport)]`. -/
def scrollClamp (off content vp : Int) : Int :=
  if off ≤ 0 then 0
  else if max (content - vp) 0 < off then max (content - vp) 0
  else off

theorem scrollClamp_bounds (off content vp : Int) :
    0 ≤ scrollClamp off content vp ∧ scrollClamp off content vp ≤ max (content - vp) 0 := by
  unfold scrollClamp
  split <;> (try split) <;> omega

theorem scrollClamp_idem (off content vp : Int) :
    scrollClamp (scrollClamp off content vp) content vp = scrollClamp off content vp := by
  unfold scrollClamp
  split <;> (try split) <;> omega

theorem scrollClamp_id (off content vp : Int) (h0 : 0 ≤ off) (h1 : off ≤ max (content - vp) 0) :
    scrollClamp off content vp = off := by
  unfold scrollClamp
  split <;> (try split) <;> omega

/-- Screen position of a content coordinate under origin `top` and scroll offset `off`. -/
def toScreen (top off y : Int) : Int := top - off + y

def toContent (top off s : Int) : Int := s - top + off

theorem toContent_toScreen (top off y : Int) : toContent top off (toScreen top off y) = y := by
  unfold toContent toScreen
  omega

theorem toScreen_toContent (top off s : Int) : toScreen top off (toContent top off s) = s := by
  unfold toContent toScreen
  omega

/-- A point inside the viewport `[top, top + vp)` maps, under the clamped offset, to content
coordinates in `[off, off + vp)`; when the content is at least one viewport tall it is a
valid content coordinate in `[0, content)`. -/
theorem visible_point (top off0 content vp s : Int) (_hv : 0 ≤ vp) (hs0 : top ≤ s)
    (hs1 : s < top + vp) :
    let off := scrollClamp off0 content vp
    off ≤ toContent top off s ∧ toContent top off s < off + vp ∧
      (vp ≤ content → 0 ≤ toContent top off s ∧ toContent top off s < content) := by
  intro off
  have hb := scrollClamp_bounds off0 content vp
  unfold toContent
  omega

/-! ## Frame accounting -/

/-- Lifetime record: phase 0 Idle, 1 Reserved, 2 Prepared, 3 Encoded, 4 Submitted,
5 Faulted; `gen`, `acq`, `ret` mirror `gen`, `acquired`, `retired`; `seq` the encoded
submission number. -/
structure St where
  phase : Nat
  gen : Nat
  acq : Nat
  ret : Nat
  seq : Nat
  closed : Bool

def init : St := { phase := 0, gen := 0, acq := 0, ret := 0, seq := 0, closed := false }

/-- One legal transition of lifetime.odin. -/
inductive Step : St → St → Prop
  | reserve (s : St) (hc : s.closed = false) (hp : s.phase = 0) :
      Step s { s with gen := s.gen + 1, acq := s.acq + 1, phase := 1 }
  | stageFailed (s : St) (hp : s.phase = 1) : Step s { s with ret := s.ret + 1, phase := 0 }
  | staged (s : St) (hp : s.phase = 1) : Step s { s with phase := 2 }
  | discard (s : St) (hp : s.phase = 2) : Step s { s with ret := s.ret + 1, phase := 0 }
  | encodeAborted (s : St) (hp : s.phase = 2) :
      Step s { s with ret := s.ret + 1, phase := 0 }
  | encoded (s : St) (q : Nat) (hp : s.phase = 2) (hq : 1 ≤ q) :
      Step s { s with phase := 3, seq := q }
  /-- Reconcile with `submitted = seq - 1`: the attempt never committed. -/
  | abandon (s : St) (n : Nat) (hp : s.phase = 3) (hn : n + 1 = s.seq) :
      Step s { s with ret := s.ret + 1, phase := 0 }
  /-- Reconcile with `submitted = seq`. -/
  | submit (s : St) (hp : s.phase = 3) : Step s { s with phase := 4 }
  /-- Protocol error, GPU failure or timeout. -/
  | fault (s : St) (hp : s.phase = 3 ∨ s.phase = 4) : Step s { s with phase := 5 }
  /-- Settled evidence or `life_complete`. -/
  | complete (s : St) (hp : s.phase = 3 ∨ s.phase = 4) :
      Step s { s with ret := s.ret + 1, phase := 0 }
  | closeIdle (s : St) (hp : s.phase = 0) : Step s { s with closed := true }
  | closeUnsubmitted (s : St) (hp : s.phase = 1 ∨ s.phase = 2) :
      Step s { s with ret := s.ret + 1, phase := 0, closed := true }
  | closeDrained (s : St) (hp : s.phase = 3 ∨ s.phase = 4 ∨ s.phase = 5) :
      Step s { s with ret := s.ret + 1, phase := 0, closed := true }
  | closeUndrained (s : St) (hp : s.phase = 3 ∨ s.phase = 4 ∨ s.phase = 5) :
      Step s { s with closed := true }

/-- The executable invariant `life_safe`. -/
def Safe (s : St) : Prop :=
  s.gen = s.acq ∧ s.ret ≤ s.acq ∧ s.acq ≤ s.ret + 1 ∧ (s.phase = 0 ↔ s.acq = s.ret) ∧
    ((s.phase = 3 ∨ s.phase = 4) → 1 ≤ s.seq)

theorem init_safe : Safe init := by
  simp [Safe, init]

theorem step_safe (s s' : St) (h : Step s s') (hs : Safe s) : Safe s' := by
  unfold Safe at hs ⊢
  cases h <;> dsimp only <;> omega

/-- Reachable states from a fresh owner. -/
inductive Reach : St → Prop
  | init : Reach init
  | step (s s' : St) : Reach s → Step s s' → Reach s'

theorem reach_safe (s : St) (h : Reach s) : Safe s := by
  induction h with
  | init => exact init_safe
  | step s s' _ hst ih => exact step_safe s s' hst ih

/-- Occupancy `acquired - retired` stays in {0, 1} (and `retired <= acquired`). -/
theorem occupancy_bounded (s : St) (h : Reach s) :
    s.ret ≤ s.acq ∧ s.acq - s.ret ≤ 1 := by
  have := reach_safe s h
  unfold Safe at this
  omega

/-- A generation is reserved only from Idle with admissions open, so only after the
previous generation was retired (occupancy 0). -/
theorem reserve_requires_retired (s s' : St) (hr : Reach s) (h : Step s s')
    (hg : s'.gen ≠ s.gen) : s.phase = 0 ∧ s.acq = s.ret ∧ s.closed = false := by
  have hsafe := reach_safe s hr
  unfold Safe at hsafe
  cases h <;> first | (exfalso; apply hg; rfl) | skip
  rename_i hc hp
  exact ⟨hp, by omega, hc⟩

/-- An encoded, submitted or faulted generation is never replaced: every step from such a
state keeps `gen`, and the only steps that retire it are completion, abandonment (proved by
the submitted count) or a drained close. -/
theorem inflight_keeps_gen (s s' : St) (h : Step s s') (hp : 3 ≤ s.phase) : s'.gen = s.gen := by
  cases h <;> dsimp only <;> omega

/-- A faulted frame retires only through a drained close, which also stops admissions. -/
theorem faulted_retire_closes (s s' : St) (h : Step s s') (hp : s.phase = 5)
    (hr : s'.ret = s.ret + 1) : s'.phase = 0 ∧ s'.closed = true := by
  cases h <;> dsimp only at hr ⊢ <;> first | omega | simp_all

/-- No premature retirement: from Encoded or Submitted, retiring needs completion or an
abandonment whose submitted count shows the attempt never committed (`n + 1 = seq`); it
is never a consequence of a finished count alone. A faulted frame keeps its record until the
drained close. -/
theorem no_premature_retire (s s' : St) (h : Step s s') (hp : s.phase = 4)
    (hr : s'.ret = s.ret + 1) : s'.phase = 0 := by
  cases h <;> dsimp only at hr ⊢ <;> first | omega | simp_all

end Emaki.BentoView
