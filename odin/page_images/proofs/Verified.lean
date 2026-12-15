/-
  Verified.lean: pure arithmetic and ownership facts behind `odin/page_images`.

  Scope. Every statement is over unbounded `Nat`, with the machine bounds written out as
  explicit hypotheses or conclusions (`U32`, `U64`). The definitions mirror, case for case,
  these procedures of `arith.odin`: `target_admit`, `render_entry`, `pixel_offset`,
  `source_admit`, `capacity_ok`, `thumbnail_edge`, `unpremultiply`, `word_step`,
  `retain_decision` and `drop_decision`. `Oracle.lean` prints rows computed from these same
  definitions; the Odin package tests recompute every row with the production procedures.

  NOT proved here (covered by sampled Odin tests, native tests and the Quint model only):
  the Odin compiler, atomics and memory ordering, FFI and CoreFoundation/ImageIO behavior,
  decoder output, UTF-8 decoding and substring search (`find_bytes`), allocator behavior and
  scheduler fairness. The reference-count model below abstracts the deck slot, writer
  transit references and leases into counters; it proves conservation and non-resurrection
  of that abstract machine, not data-race freedom of the implementation.

  No `sorry`, no admits, no added axioms, no IO.
-/

namespace Emaki.PageImages

def U32 : Nat := 4294967296
def U64 : Nat := 18446744073709551616

/-! ## Size and offset checks -/

inductive Tag where
  | ok
  | cancelled
  | outOfRange
  | zeroAxis
  | overflow
  deriving DecidableEq, Repr

/-- `target_admit`: a zero axis first, then any limit (axis 16384, 16 Mi pixels). -/
def targetAdmit (w h : Nat) : Tag :=
  if w = 0 ∨ h = 0 then Tag.zeroAxis
  else if w > 16384 ∨ h > 16384 then Tag.overflow
  else if w * h > 16777216 then Tag.overflow
  else Tag.ok

/-- `render_entry`: cancellation, then page range, then target admission. -/
def renderEntry (cancelled pageOk : Bool) (w h : Nat) : Tag :=
  if cancelled = true then Tag.cancelled
  else if pageOk = false then Tag.outOfRange
  else targetAdmit w h

/-- `target_bytes` (only meaningful for an admitted target). -/
def targetBytes (w h : Nat) : Nat := 4 * (w * h)

/-- Widened cell product of two u32 values fits u64. -/
theorem cell_product_fits (w h : Nat) (hw : w < U32) (hh : h < U32) : w * h < U64 := by
  unfold U32 at hw hh
  unfold U64
  have h1 : w * h ≤ 4294967295 * 4294967295 :=
    Nat.mul_le_mul (by omega) (by omega)
  omega

theorem targetAdmit_zero_iff (w h : Nat) : targetAdmit w h = Tag.zeroAxis ↔ (w = 0 ∨ h = 0) := by
  unfold targetAdmit
  by_cases h1 : (w = 0 ∨ h = 0)
  · simp [h1]
  · by_cases h2 : (w > 16384 ∨ h > 16384)
    · simp [h1, h2] <;> omega
    · by_cases h3 : w * h > 16777216 <;> simp [h1, h2, h3] <;> omega

theorem targetAdmit_overflow_iff (w h : Nat) :
    targetAdmit w h = Tag.overflow ↔
      (0 < w ∧ 0 < h ∧ (w > 16384 ∨ h > 16384 ∨ w * h > 16777216)) := by
  unfold targetAdmit
  by_cases h1 : (w = 0 ∨ h = 0)
  · simp [h1] <;> omega
  · by_cases h2 : (w > 16384 ∨ h > 16384)
    · simp [h1, h2] <;> omega
    · by_cases h3 : w * h > 16777216 <;> simp [h1, h2, h3] <;> omega

theorem targetAdmit_ok_iff (w h : Nat) :
    targetAdmit w h = Tag.ok ↔
      (0 < w ∧ 0 < h ∧ w ≤ 16384 ∧ h ≤ 16384 ∧ w * h ≤ 16777216) := by
  unfold targetAdmit
  by_cases h1 : (w = 0 ∨ h = 0)
  · simp [h1] <;> omega
  · by_cases h2 : (w > 16384 ∨ h > 16384)
    · simp [h1, h2] <;> omega
    · by_cases h3 : w * h > 16777216 <;> simp [h1, h2, h3] <;> omega

/-- Target admission never yields the two entry tags that precede it. -/
theorem targetAdmit_not_entry (w h : Nat) :
    targetAdmit w h ≠ Tag.cancelled ∧ targetAdmit w h ≠ Tag.outOfRange := by
  unfold targetAdmit
  by_cases h1 : (w = 0 ∨ h = 0)
  · simp [h1]
  · by_cases h2 : (w > 16384 ∨ h > 16384)
    · simp [h1, h2]
    · by_cases h3 : w * h > 16777216 <;> simp [h1, h2, h3]

/-- An admitted target: byte count, stride and total fit, also in a signed 63-bit size. -/
theorem admitted_sizes_fit (w h : Nat) (h0 : targetAdmit w h = Tag.ok) :
    4 * w ≤ 65536 ∧ targetBytes w h ≤ 67108864 ∧ targetBytes w h < 9223372036854775808 := by
  have := (targetAdmit_ok_iff w h).mp h0
  unfold targetBytes
  omega

/-- The first two outcomes of the entry check, exactly as the precedence table says. -/
theorem renderEntry_cancelled_iff (c p : Bool) (w h : Nat) :
    renderEntry c p w h = Tag.cancelled ↔ c = true := by
  obtain ⟨n1, _⟩ := targetAdmit_not_entry w h
  unfold renderEntry
  cases c <;> cases p <;> simp [n1]

theorem renderEntry_range_iff (c p : Bool) (w h : Nat) :
    renderEntry c p w h = Tag.outOfRange ↔ (c = false ∧ p = false) := by
  obtain ⟨_, n2⟩ := targetAdmit_not_entry w h
  unfold renderEntry
  cases c <;> cases p <;> simp [n2]

/-- For a valid, uncancelled page the target decides the remaining tags. -/
theorem renderEntry_valid (w h : Nat) : renderEntry false true w h = targetAdmit w h := by
  simp [renderEntry]

/-- The last byte of every in-range pixel lies inside the buffer. -/
theorem offset_last_lt (w h x y : Nat) (hx : x < w) (hy : y < h) :
    4 * (y * w + x) + 3 < 4 * (w * h) := by
  have h1 : (y + 1) * w ≤ h * w := Nat.mul_le_mul_right w hy
  have h2 : (y + 1) * w = y * w + w := by rw [Nat.add_mul, Nat.one_mul]
  have h3 : h * w = w * h := Nat.mul_comm h w
  omega

/-- Source properties: admission is positivity plus the axis and pixel limits. -/
def sourceAdmit (w h : Nat) : Prop :=
  0 < w ∧ 0 < h ∧ w ≤ 32768 ∧ h ≤ 32768 ∧ w * h ≤ 67108864

theorem sourceAdmit_fits (w h : Nat) (hs : sourceAdmit w h) :
    w < U32 ∧ h < U32 ∧ w * h < U64 := by
  unfold sourceAdmit at hs
  unfold U32 U64
  omega

/-- `capacity_ok`: the subtraction form is the exact sum test and never underflows. -/
def capacityOk (used add limit : Nat) : Prop := used ≤ limit ∧ add ≤ limit - used

theorem capacityOk_iff (used add limit : Nat) :
    capacityOk used add limit ↔ used + add ≤ limit := by
  unfold capacityOk
  omega

/-! ## Thumbnail edge -/

/-- `thumbnail_edge` for positive displayed axes `d`, `e` and target axes `w`, `h`:
    `clamp (max req_w req_h) 1 (max d e)` with proportional ceilings. -/
def thumbEdge (d e w h : Nat) : Nat :=
  max 1 (min (max d e) (max ((min w d * max d e + d - 1) / d) ((min h e * max d e + e - 1) / e)))

theorem ceilDiv_mul_ge (a d : Nat) (hd : 0 < d) : a ≤ d * ((a + d - 1) / d) := by
  have h := Nat.div_add_mod (a + d - 1) d
  have h2 := Nat.mod_lt (a + d - 1) hd
  omega

theorem ceilDiv_le (a d k : Nat) (hd : 0 < d) (hk : a ≤ d * k) : (a + d - 1) / d ≤ k := by
  apply Nat.le_of_not_lt
  intro hc
  have hlt : k + 1 ≤ (a + d - 1) / d := by omega
  have h1 : d * (k + 1) ≤ d * ((a + d - 1) / d) := Nat.mul_le_mul_left d hlt
  have h2 := Nat.div_add_mod (a + d - 1) d
  have h3 : d * (k + 1) = d * k + d := by rw [Nat.mul_add, Nat.mul_one]
  omega

/-- Products and sums before the subtraction of one fit u64 for u32 inputs. -/
theorem thumbEdge_u64 (d e w h : Nat) (hd : 0 < d) (he : 0 < e)
    (hd32 : d < U32) (he32 : e < U32) (hw32 : w < U32) (hh32 : h < U32) :
    min w d * max d e + d < U64 ∧ min h e * max d e + e < U64 := by
  unfold U32 at hd32 he32 hw32 hh32
  unfold U64
  have hm : max d e ≤ 4294967295 := by omega
  have h1 : min w d * max d e ≤ 4294967295 * 4294967295 :=
    Nat.mul_le_mul (by omega) hm
  have h2 : min h e * max d e ≤ 4294967295 * 4294967295 :=
    Nat.mul_le_mul (by omega) hm
  omega

theorem thumbEdge_bounds (d e w h : Nat) (hd : 0 < d) (he : 0 < e) :
    1 ≤ thumbEdge d e w h ∧ thumbEdge d e w h ≤ max d e := by
  unfold thumbEdge
  omega

/-- Sufficiency: the edge scales each capped target axis up to at least the target. -/
theorem thumbEdge_sufficient (d e w h : Nat) (hd : 0 < d) (he : 0 < e) :
    min w d * max d e ≤ thumbEdge d e w h * d ∧
    min h e * max d e ≤ thumbEdge d e w h * e := by
  have a1 := ceilDiv_mul_ge (min w d * max d e) d hd
  have a2 := ceilDiv_mul_ge (min h e * max d e) e he
  have c1 : (min w d * max d e + d - 1) / d ≤ max d e :=
    ceilDiv_le _ d _ hd (Nat.mul_le_mul_right (max d e) (Nat.min_le_right w d))
  have c2 : (min h e * max d e + e - 1) / e ≤ max d e :=
    ceilDiv_le _ e _ he (Nat.mul_le_mul_right (max d e) (Nat.min_le_right h e))
  have g1 : (min w d * max d e + d - 1) / d ≤ thumbEdge d e w h := by
    unfold thumbEdge
    omega
  have g2 : (min h e * max d e + e - 1) / e ≤ thumbEdge d e w h := by
    unfold thumbEdge
    omega
  have p1 := Nat.mul_le_mul_right d g1
  have p2 := Nat.mul_le_mul_right e g2
  have m1 := Nat.mul_comm d ((min w d * max d e + d - 1) / d)
  have m2 := Nat.mul_comm e ((min h e * max d e + e - 1) / e)
  constructor <;> omega

/-- Leastness: any positive edge that is sufficient for both axes is at least the edge. -/
theorem thumbEdge_least (d e w h k : Nat) (hd : 0 < d) (he : 0 < e) (hk : 0 < k)
    (k1 : min w d * max d e ≤ k * d) (k2 : min h e * max d e ≤ k * e) :
    thumbEdge d e w h ≤ k := by
  have c1 := Nat.mul_comm d k
  have c2 := Nat.mul_comm e k
  have r1 := ceilDiv_le (min w d * max d e) d k hd (by omega)
  have r2 := ceilDiv_le (min h e * max d e) e k he (by omega)
  unfold thumbEdge
  omega

/-! ## Unpremultiply -/

/-- `unpremultiply` for a channel byte `p` and alpha byte `a`. -/
def unpremul (p a : Nat) : Nat :=
  if a = 0 then 0 else min 255 ((255 * p + a / 2) / a)

theorem unpremul_zero_alpha (p : Nat) : unpremul p 0 = 0 := by
  simp [unpremul]

theorem unpremul_le (p a : Nat) : unpremul p a ≤ 255 := by
  unfold unpremul
  split <;> omega

/-- The numerator fits u32 for bytes (65152 at most). -/
theorem unpremul_numerator_fits (p a : Nat) (hp : p ≤ 255) (ha : a ≤ 255) :
    255 * p + a / 2 ≤ 65152 ∧ 255 * p + a / 2 < U32 := by
  unfold U32
  omega

theorem unpremul_opaque (p : Nat) (hp : p ≤ 255) : unpremul p 255 = p := by
  unfold unpremul
  rw [ite_eq_right (by decide)]
  omega

/-! ## Word placement -/

/-- `word_step`: a hit (absolute index, `none` for a miss) is accepted only when the word
    is nonempty, the cursor is inside the text, and `[s, s + wl)` starts at or after the
    cursor and ends inside the text. -/
def wordStep (len c : Nat) : Option Nat → Nat → Option (Nat × Nat × Nat)
  | none, _ => none
  | some s, wl =>
    if 0 < wl ∧ c ≤ len ∧ wl ≤ len ∧ c ≤ s ∧ s ≤ len - wl then some (s, s + wl, s + wl) else none

theorem wordStep_spec {len c : Nat} {hit : Option Nat} {wl s e n : Nat}
    (h : wordStep len c hit wl = some (s, e, n)) :
    c ≤ s ∧ s < e ∧ e ≤ len ∧ n = e := by
  cases hit with
  | none => simp [wordStep] at h
  | some t =>
    simp only [wordStep] at h
    split at h
    · simp at h
      omega
    · simp at h

theorem wordStep_miss (len c wl : Nat) : wordStep len c none wl = none := by
  simp [wordStep]

/-- Place a list of (hit, word length) candidates, threading the cursor. -/
def place (len : Nat) : List (Option Nat × Nat) → Nat → List (Nat × Nat)
  | [], _ => []
  | (hit, wl) :: rest, c =>
    match wordStep len c hit wl with
    | none => place len rest c
    | some (s, e, n) => (s, e) :: place len rest n

/-- Spans are nonempty, ordered, disjoint, start at or after `c` and end inside the text. -/
def Spans (len : Nat) : Nat → List (Nat × Nat) → Prop
  | _, [] => True
  | c, (s, e) :: rest => c ≤ s ∧ s < e ∧ e ≤ len ∧ Spans len e rest

theorem place_spans (len : Nat) (ws : List (Option Nat × Nat)) :
    ∀ c, c ≤ len → Spans len c (place len ws c) := by
  induction ws with
  | nil => intro c _; simp [place, Spans]
  | cons x rest ih =>
    intro c hc
    obtain ⟨hit, wl⟩ := x
    cases hw : wordStep len c hit wl with
    | none =>
      simp only [place, hw]
      exact ih c hc
    | some r =>
      obtain ⟨s, e, n⟩ := r
      obtain ⟨hc1, hc2, hc3, hc4⟩ := wordStep_spec hw
      simp only [place, hw, Spans]
      refine ⟨hc1, hc2, hc3, ?_⟩
      have h5 := ih n (by omega)
      rw [← hc4]
      exact h5

/-! ## Reference counts -/

/-- `retain_decision`: a retired (zero) or saturated count is never incremented. -/
def retainDecision (old : Nat) : Option Nat :=
  if old = 0 ∨ U64 - 1 ≤ old then none else some (old + 1)

/-- `drop_decision`: only a positive count is decremented; the last drop reports it. -/
def dropDecision (old : Nat) : Option (Nat × Bool) :=
  if old = 0 then none else some (old - 1, decide (old = 1))

/-- Extend the u64 guard to Nat by rejecting every out-of-range input. -/
theorem retain_rejects_saturated (old : Nat) (h : U64 - 1 ≤ old) :
    retainDecision old = none := by
  simp [retainDecision, h]

theorem retain_no_wrap (old nv : Nat) (h : retainDecision old = some nv) :
    nv = old + 1 ∧ nv < U64 ∧ 0 < old := by
  unfold retainDecision at h
  split at h
  · simp at h
  · have h' : old + 1 = nv := Option.some.inj h
    unfold U64 at *
    omega

theorem retain_never_revives : retainDecision 0 = none := by
  simp [retainDecision]

theorem drop_positive (old nv : Nat) (last : Bool) (h : dropDecision old = some (nv, last)) :
    0 < old ∧ nv + 1 = old ∧ (last = true ↔ old = 1) := by
  unfold dropDecision at h
  split at h
  · simp at h
  · have h' := Option.some.inj h
    have h1 : old - 1 = nv := congrArg Prod.fst h'
    have h2 : decide (old = 1) = last := congrArg Prod.snd h'
    subst h1
    subst h2
    refine ⟨by omega, by omega, by simp⟩

theorem drop_zero_is_rejected : dropDecision 0 = none := by
  simp [dropDecision]

/-- Abstract ownership of one snapshot generation: the slot reference (0 or 1), references
    in transit with a builder or a retiring writer, and outstanding leases. -/
structure Gen where
  refs : Nat
  slot : Nat
  tmp : Nat
  leases : Nat

/-- A new generation is owned by its builder alone. -/
def Gen.fresh : Gen := { refs := 1, slot := 0, tmp := 1, leases := 0 }

inductive Step : Gen → Gen → Prop where
  /-- Publish: the builder's reference becomes the slot reference. -/
  | publish (g : Gen) : g.tmp > 0 → g.slot = 0 →
      Step g { g with slot := 1, tmp := g.tmp - 1 }
  /-- Acquire a lease: only a generation still in the slot, retained before unlock. -/
  | acquire (g : Gen) : g.slot = 1 → g.refs + 1 < U64 →
      Step g { g with refs := g.refs + 1, leases := g.leases + 1 }
  /-- Release one lease. -/
  | release (g : Gen) : g.leases > 0 →
      Step g { g with refs := g.refs - 1, leases := g.leases - 1 }
  /-- Replacement swaps the slot reference out to the writer. -/
  | retire (g : Gen) : g.slot = 1 →
      Step g { g with slot := 0, tmp := g.tmp + 1 }
  /-- The writer drops its transit reference. -/
  | dropTmp (g : Gen) : g.tmp > 0 →
      Step g { g with refs := g.refs - 1, tmp := g.tmp - 1 }
  /-- A failed attachment leaves the generation (slot and leases) untouched. -/
  | failedAttach (g : Gen) : Step g g

inductive Reach : Gen → Prop where
  | init : Reach Gen.fresh
  | step (g g' : Gen) : Reach g → Step g g' → Reach g'

/-- Conservation: the count equals slot + transit + leases at every reachable state. -/
theorem reach_conserved (g : Gen) (hg : Reach g) :
    g.refs = g.slot + g.tmp + g.leases ∧ g.slot ≤ 1 := by
  induction hg with
  | init => simp [Gen.fresh]
  | step g g' _ hs ih =>
    obtain ⟨i1, i2⟩ := ih
    cases hs <;> first | omega | (simp <;> omega) | (simp_all <;> omega)

/-- The count is zero exactly when the slot, writers and leases have all let go. -/
theorem freed_iff_unowned (g : Gen) (hg : Reach g) :
    g.refs = 0 ↔ (g.slot = 0 ∧ g.tmp = 0 ∧ g.leases = 0) := by
  have := (reach_conserved g hg).1
  omega

/-- A generation with outstanding leases is never freed. -/
theorem leased_not_freed (g : Gen) (hg : Reach g) (hl : g.leases > 0) : g.refs > 0 := by
  have := (reach_conserved g hg).1
  omega

/-- A freed generation cannot be acquired or retired again: both guards require a held
    slot reference, which would make the count positive. No resurrection. -/
theorem freed_guards_false (g : Gen) (hg : Reach g) (h0 : g.refs = 0) :
    g.slot ≠ 1 ∧ g.leases = 0 := by
  have := (reach_conserved g hg).1
  omega

end Emaki.PageImages

#print axioms Emaki.PageImages.cell_product_fits
#print axioms Emaki.PageImages.targetAdmit_zero_iff
#print axioms Emaki.PageImages.targetAdmit_overflow_iff
#print axioms Emaki.PageImages.targetAdmit_ok_iff
#print axioms Emaki.PageImages.targetAdmit_not_entry
#print axioms Emaki.PageImages.admitted_sizes_fit
#print axioms Emaki.PageImages.renderEntry_cancelled_iff
#print axioms Emaki.PageImages.renderEntry_range_iff
#print axioms Emaki.PageImages.renderEntry_valid
#print axioms Emaki.PageImages.offset_last_lt
#print axioms Emaki.PageImages.sourceAdmit_fits
#print axioms Emaki.PageImages.capacityOk_iff
#print axioms Emaki.PageImages.thumbEdge_u64
#print axioms Emaki.PageImages.thumbEdge_bounds
#print axioms Emaki.PageImages.thumbEdge_sufficient
#print axioms Emaki.PageImages.thumbEdge_least
#print axioms Emaki.PageImages.unpremul_zero_alpha
#print axioms Emaki.PageImages.unpremul_le
#print axioms Emaki.PageImages.unpremul_numerator_fits
#print axioms Emaki.PageImages.unpremul_opaque
#print axioms Emaki.PageImages.wordStep_spec
#print axioms Emaki.PageImages.wordStep_miss
#print axioms Emaki.PageImages.place_spans
#print axioms Emaki.PageImages.retain_no_wrap
#print axioms Emaki.PageImages.retain_never_revives
#print axioms Emaki.PageImages.drop_positive
#print axioms Emaki.PageImages.drop_zero_is_rejected
#print axioms Emaki.PageImages.reach_conserved
#print axioms Emaki.PageImages.freed_iff_unowned
#print axioms Emaki.PageImages.leased_not_freed
#print axioms Emaki.PageImages.freed_guards_false
#print axioms Emaki.PageImages.ceilDiv_le
#print axioms Emaki.PageImages.ceilDiv_mul_ge
#print axioms Emaki.PageImages.retain_rejects_saturated
