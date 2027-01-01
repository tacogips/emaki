/-
  Layout.lean: discrete model obligations for odin/rich_layout (design.md,
  "Complexity and proof gates", obligations 1-5).

  Self-contained core Lean (Nat arithmetic, lists, omega; no Mathlib, no
  imports, no FFI, no sorry, admit or new axioms).

  Positions are byte offsets in a numeric model. The Odin functions are
  checked against the Rust originals by the tests and the coordinator's
  differential; this file only establishes the discrete laws they rely on.

  Obligation 1  `segs_chain`, `valid_pairwise`: checked marker containment
                (each marker occupies 3 bytes inside the paragraph, markers
                separated by at least 3 after stable first-wins dedup) gives
                a disjoint complete segmentation; marker ends and starts
                are separated so exactly one owner supplies each stop.
  Obligation 2  `psum_strict`, `fl_psum`, `psum_fl_le`, `lt_psum_fl_succ`,
                `floor_idem`: positive increments (tab expansion, UTF-16
                scalar widths) give strict prefix growth, exact round trip,
                floor bounds and idempotence.
  Obligation 3  `covered_parts`, `clipped_sum`, `clip_le`, `clip_contained`,
                `apply_last_wins`, `apply_absent`: ordered cuts partition
                the covered interval, clipping conserves length, the last
                present override wins and absent fields keep prior values.
  Obligation 4  `iter_progress`, `parts_chain`, `chain_starts_pairwise`:
                greedy choice advances within the remaining stops and
                terminates; increasing cuts give contiguous coverage with
                unique start owners.
  Obligation 5  `shift_succ`, `shift_total`, `shift_mono`, `psum_strict`
                (stack order), `clipLo_idem`, `clipHi_idem`,
                `first_match_minimal`: quotient/remainder prefix shifts, row
                stacking, clip containment and first-visible-match.

  Round 2 additions (section "Round 2" at the end):
  Obligation 1  `dd_strict`, `dd_mem` (stable first-wins dedup),
                `edge_owner_unique`, `non_edge_no_marker_stop` (exactly one
                owner supplies a stop at every marker edge).
  Obligation 4  `half_chain`, `caret_unique_owner`, `caret_no_owner_outside`
                (every caret point of [a, b], interior wrap boundaries and the
                final endpoint included, has exactly one owning row).
  Obligation 5  `isect_contained`, `isect_idem_x`, `isect_idem_w`
                (2D intersection with truncated extent).

  Not proved here: native shaping, allocator behaviour, font availability,
  f32 rounding and solver optimality.
-/

namespace Emaki.RichLayoutOdin

/-! ## Shared interval chains -/

/-- `Chain a l b`: `l` is a list of nonempty intervals covering `[a, b)`
    contiguously, in order. -/
inductive Chain : Nat → List (Nat × Nat) → Nat → Prop
  | nil (a : Nat) : Chain a [] a
  | cons (a b c : Nat) (rest : List (Nat × Nat)) :
      a < b → Chain b rest c → Chain a ((a, b) :: rest) c

theorem chain_le {a b : Nat} {l : List (Nat × Nat)} (h : Chain a l b) : a ≤ b := by
  induction h with
  | nil a => exact Nat.le_refl a
  | cons a b c rest hab _ ih => omega

theorem chain_starts_ge {a b : Nat} {l : List (Nat × Nat)} (h : Chain a l b) :
    ∀ q ∈ l, a ≤ q.1 := by
  induction h with
  | nil a => intro q hq; cases hq
  | cons a b c rest hab hc ih =>
    intro q hq
    cases hq with
    | head => exact Nat.le_refl _
    | tail _ hq' =>
      have := ih q hq'
      omega

/-- Interval starts are strictly increasing: every start has a unique owner. -/
theorem chain_starts_pairwise {a b : Nat} {l : List (Nat × Nat)} (h : Chain a l b) :
    l.Pairwise (fun p q => p.1 < q.1) := by
  induction h with
  | nil a => exact List.Pairwise.nil
  | cons a b c rest hab hc ih =>
    apply List.Pairwise.cons
    · intro q hq
      have := chain_starts_ge hc q hq
      show a < q.1
      omega
    · exact ih

/-! ## Obligation 1: marker segmentation -/

/-- Markers are placeholders of 3 bytes. `Valid s ms e`: the markers `ms`
    (increasing positions) fit in `[s, e]` with every marker at or after the
    end of the previous one. -/
def Valid : Nat → List Nat → Nat → Prop
  | s, [], e => s ≤ e
  | s, m :: ms, e => s ≤ m ∧ Valid (m + 3) ms e

def segs : Nat → List Nat → Nat → List (Nat × Nat)
  | s, [], e => if s < e then [(s, e)] else []
  | s, m :: ms, e =>
    if s < m then (s, m) :: (m, m + 3) :: segs (m + 3) ms e
    else (m, m + 3) :: segs (m + 3) ms e

/-- Disjoint complete segmentation of `[s, e)` into nonempty text and marker
    segments. -/
theorem segs_chain : ∀ (ms : List Nat) (s e : Nat), Valid s ms e → Chain s (segs s ms e) e := by
  intro ms
  induction ms with
  | nil =>
    intro s e h
    simp only [Valid] at h
    simp only [segs]
    by_cases hs : s < e
    · rw [ite_eq_left hs]
      exact Chain.cons s e e [] hs (Chain.nil e)
    · rw [ite_eq_right hs]
      have : s = e := by omega
      subst this
      exact Chain.nil s
  | cons m ms ih =>
    intro s e h
    simp only [Valid] at h
    obtain ⟨hsm, hv⟩ := h
    have tail := ih (m + 3) e hv
    have mid : Chain m ((m, m + 3) :: segs (m + 3) ms e) e :=
      Chain.cons m (m + 3) e _ (by omega) tail
    simp only [segs]
    by_cases hs : s < m
    · rw [ite_eq_left hs]
      exact Chain.cons s m e _ hs mid
    · rw [ite_eq_right hs]
      have : s = m := by omega
      subst this
      exact mid

/-- Every later marker starts at least 3 after an earlier one, so an end
    (start + 3) can coincide only with the next start, never with two starts. -/
theorem valid_ge : ∀ (ms : List Nat) (s e : Nat), Valid s ms e → ∀ x ∈ ms, s ≤ x := by
  intro ms
  induction ms with
  | nil => intro s e h x hx; cases hx
  | cons m ms ih =>
    intro s e h x hx
    simp only [Valid] at h
    obtain ⟨hsm, hv⟩ := h
    cases hx with
    | head => exact hsm
    | tail _ hx' =>
      have := ih (m + 3) e hv x hx'
      omega

theorem valid_pairwise : ∀ (ms : List Nat) (s e : Nat), Valid s ms e →
    ms.Pairwise (fun a b => a + 3 ≤ b) := by
  intro ms
  induction ms with
  | nil => intro s e h; exact List.Pairwise.nil
  | cons m ms ih =>
    intro s e h
    simp only [Valid] at h
    obtain ⟨hsm, hv⟩ := h
    apply List.Pairwise.cons
    · intro x hx
      exact valid_ge ms (m + 3) e hv x hx
    · exact ih (m + 3) e hv

/-! ## Obligation 2: positive increments -/

/-- Prefix sum of the first `i` increments. -/
def psum : List Nat → Nat → Nat
  | _, 0 => 0
  | [], _ + 1 => 0
  | x :: xs, i + 1 => x + psum xs i

/-- Floor index of offset `u`: the number of whole increments that fit. -/
def fl : List Nat → Nat → Nat
  | [], _ => 0
  | x :: xs, u => if x ≤ u then fl xs (u - x) + 1 else 0

theorem psum_strict : ∀ (xs : List Nat), (∀ x ∈ xs, 0 < x) → ∀ i, i < xs.length →
    psum xs i < psum xs (i + 1) := by
  intro xs
  induction xs with
  | nil => intro _ i hi; simp at hi
  | cons x xs ih =>
    intro hpos i hi
    have hx : 0 < x := hpos x (List.Mem.head _)
    cases i with
    | zero => simp only [psum]; omega
    | succ i =>
      have hxs : ∀ y ∈ xs, 0 < y := fun y hy => hpos y (List.Mem.tail _ hy)
      have hi' : i < xs.length := by simp at hi; omega
      have := ih hxs i hi'
      simp only [psum]
      omega

theorem fl_le_length : ∀ (xs : List Nat) (u : Nat), fl xs u ≤ xs.length := by
  intro xs
  induction xs with
  | nil => intro u; simp [fl]
  | cons x xs ih =>
    intro u
    simp only [fl]
    by_cases h : x ≤ u
    · rw [ite_eq_left h]
      have := ih (u - x)
      simp
      omega
    · rw [ite_eq_right h]
      simp

/-- Exact round trip: the floor of a prefix is its index. -/
theorem fl_psum : ∀ (xs : List Nat), (∀ x ∈ xs, 0 < x) → ∀ i, i ≤ xs.length →
    fl xs (psum xs i) = i := by
  intro xs
  induction xs with
  | nil => intro _ i hi; simp at hi; subst hi; simp [fl]
  | cons x xs ih =>
    intro hpos i hi
    have hx : 0 < x := hpos x (List.Mem.head _)
    cases i with
    | zero =>
      rw [psum, fl]
      rw [ite_eq_right (show ¬ x ≤ 0 by omega)]
    | succ i =>
      have hxs : ∀ y ∈ xs, 0 < y := fun y hy => hpos y (List.Mem.tail _ hy)
      have hi' : i ≤ xs.length := by simp at hi; omega
      rw [psum, fl]
      rw [ite_eq_left (show x ≤ x + psum xs i by omega)]
      have e : x + psum xs i - x = psum xs i := by omega
      rw [e, ih hxs i hi']

/-- Floor bound: the prefix at the floor index never exceeds the offset. -/
theorem psum_fl_le : ∀ (xs : List Nat) (u : Nat), psum xs (fl xs u) ≤ u := by
  intro xs
  induction xs with
  | nil => intro u; simp [fl, psum]
  | cons x xs ih =>
    intro u
    simp only [fl]
    by_cases h : x ≤ u
    · rw [ite_eq_left h]
      simp only [psum]
      have := ih (u - x)
      omega
    · rw [ite_eq_right h]
      simp [psum]

/-- Upper bound: below the last stop the offset lies before the next prefix. -/
theorem lt_psum_fl_succ : ∀ (xs : List Nat) (u : Nat), fl xs u < xs.length →
    u < psum xs (fl xs u + 1) := by
  intro xs
  induction xs with
  | nil => intro u h; simp at h
  | cons x xs ih =>
    intro u h
    simp only [fl] at h ⊢
    by_cases hx : x ≤ u
    · rw [ite_eq_left hx] at h ⊢
      have h' : fl xs (u - x) < xs.length := by simp at h; omega
      have := ih (u - x) h'
      simp only [psum]
      omega
    · rw [ite_eq_right hx] at h ⊢
      simp only [psum]
      omega

/-- Floor idempotence for the projection `u ↦ psum xs (fl xs u)`. -/
theorem floor_idem (xs : List Nat) (hpos : ∀ x ∈ xs, 0 < x) (u : Nat) :
    psum xs (fl xs (psum xs (fl xs u))) = psum xs (fl xs u) := by
  rw [fl_psum xs hpos (fl xs u) (fl_le_length xs u)]

/-! ## Obligation 3: ordered cuts, clipping, overrides -/

def Sorted : Nat → List Nat → Prop
  | _, [] => True
  | p, c :: cs => p ≤ c ∧ Sorted c cs

def parts : Nat → List Nat → List (Nat × Nat)
  | _, [] => []
  | p, c :: cs => (p, c) :: parts c cs

def endOf : Nat → List Nat → Nat
  | p, [] => p
  | _, c :: cs => endOf c cs

def covered : List (Nat × Nat) → Nat
  | [] => 0
  | (a, b) :: r => (b - a) + covered r

theorem endOf_ge : ∀ (cs : List Nat) (p : Nat), Sorted p cs → p ≤ endOf p cs := by
  intro cs
  induction cs with
  | nil => intro p _; simp [endOf]
  | cons c cs ih =>
    intro p h
    simp only [Sorted] at h
    obtain ⟨hpc, hs⟩ := h
    have := ih c hs
    simp only [endOf]
    omega

/-- Ordered cuts partition the covered interval exactly. -/
theorem covered_parts : ∀ (cs : List Nat) (p : Nat), Sorted p cs →
    covered (parts p cs) + p = endOf p cs := by
  intro cs
  induction cs with
  | nil => intro p _; simp [parts, covered, endOf]
  | cons c cs ih =>
    intro p h
    simp only [Sorted] at h
    obtain ⟨hpc, hs⟩ := h
    have := ih c hs
    simp only [parts, covered, endOf]
    omega

def clipLen (a b lo hi : Nat) : Nat := min b hi - max a lo

theorem clip_le (a b lo hi : Nat) : clipLen a b lo hi ≤ b - a := by
  unfold clipLen
  omega

theorem clip_contained (a b lo hi : Nat) (h1 : lo ≤ a) (h2 : b ≤ hi) :
    clipLen a b lo hi = b - a := by
  unfold clipLen
  omega

def clippedSum (lo hi : Nat) : List (Nat × Nat) → Nat
  | [] => 0
  | (a, b) :: r => clipLen a b lo hi + clippedSum lo hi r

/-- Clipping conserves covered length: clipping every cut piece and adding
    equals clipping the whole interval. -/
theorem clipped_sum (lo hi : Nat) : ∀ (cs : List Nat) (p : Nat), Sorted p cs →
    clippedSum lo hi (parts p cs) = clipLen p (endOf p cs) lo hi := by
  intro cs
  induction cs with
  | nil => intro p _; simp [parts, clippedSum, endOf, clipLen]; omega
  | cons c cs ih =>
    intro p h
    simp only [Sorted] at h
    obtain ⟨hpc, hs⟩ := h
    have hge := endOf_ge cs c hs
    have := ih c hs
    simp only [parts, clippedSum, endOf]
    rw [this]
    unfold clipLen
    omega

/-- Field override: a present write replaces, an absent one preserves. -/
def override (prev : Option Nat) (w : Option Nat) : Option Nat :=
  match w with
  | some v => some v
  | none => prev

def applyAll (prev : Option Nat) (ws : List (Option Nat)) : Option Nat :=
  ws.foldl override prev

theorem apply_absent (prev : Option Nat) : ∀ n : Nat,
    applyAll prev (List.replicate n none) = prev := by
  intro n
  induction n with
  | zero => rfl
  | succ n ih =>
    simp only [applyAll, List.replicate_succ, List.foldl_cons, override] at ih ⊢
    exact ih

/-- The last present write wins over everything before it; trailing absent
    writes do not disturb it. -/
theorem apply_last_wins (prev : Option Nat) (ws : List (Option Nat)) (v n : Nat) :
    applyAll prev (ws ++ some v :: List.replicate n none) = some v := by
  unfold applyAll
  rw [List.foldl_append, List.foldl_cons]
  have h : override (ws.foldl override prev) (some v) = some v := rfl
  rw [h]
  exact apply_absent (some v) n

/-! ## Obligation 4: greedy progress, total-fit coverage -/

/-- One greedy step over stop indices `0..n`: always advances by at least one
    stop and never passes the final stop. `g` is the fitting choice. -/
def adv (n : Nat) (g : Nat → Nat) (i : Nat) : Nat :=
  if n ≤ i then n else min n (max (i + 1) (g i))

def iter (n : Nat) (g : Nat → Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => adv n g (iter n g k)

theorem adv_progress (n : Nat) (g : Nat → Nat) (i : Nat) (h : i < n) :
    i < adv n g i ∧ adv n g i ≤ n := by
  unfold adv
  split <;> omega

/-- After k steps at least min k n stops are consumed, and never more than n,
    so the loop terminates within n rows. -/
theorem iter_progress (n : Nat) (g : Nat → Nat) : ∀ k : Nat,
    min k n ≤ iter n g k ∧ iter n g k ≤ n := by
  intro k
  induction k with
  | zero => simp [iter]
  | succ k ih =>
    simp only [iter]
    generalize iter n g k = x at ih ⊢
    unfold adv
    split <;> omega

theorem iter_done (n : Nat) (g : Nat → Nat) : iter n g n = n := by
  have := iter_progress n g n
  omega

/-- Strictly increasing word cuts give contiguous, nonempty rows. -/
def Strict : Nat → List Nat → Prop
  | _, [] => True
  | p, c :: cs => p < c ∧ Strict c cs

theorem parts_chain : ∀ (cs : List Nat) (p : Nat), Strict p cs →
    Chain p (parts p cs) (endOf p cs) := by
  intro cs
  induction cs with
  | nil => intro p _; simp only [parts, endOf]; exact Chain.nil p
  | cons c cs ih =>
    intro p h
    simp only [Strict] at h
    obtain ⟨hpc, hs⟩ := h
    simp only [parts, endOf]
    exact Chain.cons p c _ _ hpc (ih c hs)

/-! ## Obligation 5: justification shifts, stacking, clipping, first match -/

/-- Prefix shift of the first `k` gaps for extra width `S` over `g` gaps:
    quotient to each gap plus one extra for the first `S mod g` gaps. -/
def shift (S g k : Nat) : Nat := k * (S / g) + min k (S % g)

theorem shift_succ (S g k : Nat) :
    shift S g (k + 1) = shift S g k + S / g + (if k < S % g then 1 else 0) := by
  unfold shift
  have h : (k + 1) * (S / g) = k * (S / g) + S / g := Nat.succ_mul k (S / g)
  split <;> omega

theorem shift_mono (S g k : Nat) : shift S g k ≤ shift S g (k + 1) := by
  have := shift_succ S g k
  rw [this]; exact Nat.le_trans (Nat.le_add_right _ _) (Nat.le_add_right _ _)

/-- Gap widths differ by at most one. -/
theorem shift_gap_bounds (S g k : Nat) :
    S / g ≤ shift S g (k + 1) - shift S g k ∧ shift S g (k + 1) - shift S g k ≤ S / g + 1 := by
  have := shift_succ S g k
  rw [this, Nat.add_assoc, Nat.add_sub_cancel_left]; split <;> omega

/-- The shifts sum to S over all `g > 0` gaps. -/
theorem shift_total (S g : Nat) (hg : 0 < g) : shift S g g = S := by
  unfold shift
  have h1 : g * (S / g) + S % g = S := Nat.div_add_mod S g
  have h2 : S % g < g := Nat.mod_lt S hg
  have h3 : g * (S / g) = g * (S / g) := rfl
  have : min g (S % g) = S % g := by omega
  rw [this]
  have h4 : g * (S / g) = (S / g) * g := Nat.mul_comm _ _
  omega

/-- Positive row heights keep the stack strictly ordered (see `psum_strict`):
    row i starts at `psum heights i`. -/
theorem stack_order (hs : List Nat) (hpos : ∀ x ∈ hs, 0 < x) (i : Nat) (hi : i < hs.length) :
    psum hs i < psum hs (i + 1) :=
  psum_strict hs hpos i hi

theorem clipLo_idem (a lo : Nat) : max (max a lo) lo = max a lo := by omega

theorem clipHi_idem (b hi : Nat) : min (min b hi) hi = min b hi := by omega

theorem clip_contained_valid (a b lo hi : Nat) :
    lo ≤ max a lo ∧ min b hi ≤ hi := by omega

/-- First eligible row index. -/
def fidx : List Bool → Option Nat
  | [] => none
  | b :: bs => if b then some 0 else (fidx bs).map (· + 1)

/-- The first match is eligible and every earlier row is not. -/
theorem first_match_minimal : ∀ (l : List Bool) (i : Nat), fidx l = some i →
    l[i]? = some true ∧ ∀ j, j < i → l[j]? = some false := by
  intro l
  induction l with
  | nil => intro i h; simp [fidx] at h
  | cons b bs ih =>
    intro i h
    cases b with
    | true =>
      simp only [fidx, ite_true] at h
      have : i = 0 := by
        cases h
        rfl
      subst this
      exact ⟨rfl, fun j hj => absurd hj (Nat.not_lt_zero j)⟩
    | false =>
      simp only [fidx] at h
      cases hb : fidx bs with
      | none => rw [hb] at h; simp at h
      | some i' =>
        rw [hb] at h
        simp at h
        subst h
        have hih := ih i' hb
        refine ⟨hih.1, ?_⟩
        intro j hj
        cases j with
        | zero => rfl
        | succ j' => exact hih.2 j' (by omega)

/-- Searching for the first top at least `viewportTop - maxHeight` may
    skip the earlier placed rows. Saturating an upper endpoint can only
    bring it closer to the top. -/
theorem viewport_row_can_skip (top height bottom maxHeight viewportTop : Int)
    (height_ok : height ≤ maxHeight) (bottom_ok : bottom ≤ top + height)
    (before : top < viewportTop - maxHeight) : bottom ≤ viewportTop := by
  omega

/-! ## Round 2: stop ownership, row ownership, stable dedup, rectangles

These close the model gaps of the first review: stable first-wins deduplication
(`dd`), marker-edge stop supply (`cntStart`, `cntEnd`, `supplies`), unique row
ownership of every caret point (`half`, `ownCount`) and 2D rectangle
intersection (`isectX`, `isectW`). -/

/-- Stable first-wins deduplication of `(position, ordinal)` candidates sorted by
    position then ordinal. `lo` is the smallest position still allowed: a
    candidate is kept only if it starts at or after `lo`, and then `lo` moves
    just past it. Odin: `segment_paragraph` skips a candidate whose position
    equals the previous kept one. -/
def dd : Nat → List (Nat × Nat) → List (Nat × Nat)
  | _, [] => []
  | lo, p :: ps => if lo ≤ p.1 then p :: dd (p.1 + 1) ps else dd lo ps

theorem dd_ge : ∀ (ps : List (Nat × Nat)) (lo : Nat), ∀ q ∈ dd lo ps, lo ≤ q.1 := by
  intro ps
  induction ps with
  | nil => intro lo q hq; simp [dd] at hq
  | cons p ps ih =>
    intro lo q hq
    by_cases h : lo ≤ p.1
    · simp only [dd] at hq
      rw [ite_eq_left h] at hq
      cases hq with
      | head => exact h
      | tail _ hq' =>
        have := ih (p.1 + 1) q hq'
        omega
    · simp only [dd] at hq
      rw [ite_eq_right h] at hq
      exact ih lo q hq

/-- Kept candidates have strictly increasing positions: no two markers share a
    start. -/
theorem dd_strict : ∀ (ps : List (Nat × Nat)) (lo : Nat),
    (dd lo ps).Pairwise (fun p q => p.1 < q.1) := by
  intro ps
  induction ps with
  | nil => intro lo; simp [dd]
  | cons p ps ih =>
    intro lo
    by_cases h : lo ≤ p.1
    · simp only [dd]
      rw [ite_eq_left h]
      apply List.Pairwise.cons
      · intro q hq
        have := dd_ge ps (p.1 + 1) q hq
        show p.1 < q.1
        omega
      · exact ih (p.1 + 1)
    · simp only [dd]
      rw [ite_eq_right h]
      exact ih lo

/-- Deduplication only drops candidates; it never invents one. -/
theorem dd_mem : ∀ (ps : List (Nat × Nat)) (lo : Nat), ∀ q ∈ dd lo ps, q ∈ ps := by
  intro ps
  induction ps with
  | nil => intro lo q hq; simp [dd] at hq
  | cons p ps ih =>
    intro lo q hq
    by_cases h : lo ≤ p.1
    · simp only [dd] at hq
      rw [ite_eq_left h] at hq
      cases hq with
      | head => exact List.Mem.head _
      | tail _ hq' => exact List.Mem.tail _ (ih (p.1 + 1) q hq')
    · simp only [dd] at hq
      rw [ite_eq_right h] at hq
      exact List.Mem.tail _ (ih lo q hq)

/-- Marker starts equal to `h`, and marker ends (`start + 3`) equal to `h`. -/
def cntStart : List Nat → Nat → Nat
  | [], _ => 0
  | m :: ms, h => (if m = h then 1 else 0) + cntStart ms h

def cntEnd : List Nat → Nat → Nat
  | [], _ => 0
  | m :: ms, h => (if m + 3 = h then 1 else 0) + cntEnd ms h

theorem cntStart_zero (h : Nat) : ∀ (ms : List Nat), (∀ x ∈ ms, h < x) → cntStart ms h = 0 := by
  intro ms
  induction ms with
  | nil => intro _; rfl
  | cons m ms ih =>
    intro hall
    have hm : h < m := hall m (List.Mem.head _)
    have hrest : ∀ x ∈ ms, h < x := fun x hx => hall x (List.Mem.tail _ hx)
    have := ih hrest
    simp only [cntStart]
    rw [ite_eq_right (show ¬ m = h by omega)]
    omega

theorem cntEnd_zero (h : Nat) : ∀ (ms : List Nat), (∀ x ∈ ms, h < x + 3) → cntEnd ms h = 0 := by
  intro ms
  induction ms with
  | nil => intro _; rfl
  | cons m ms ih =>
    intro hall
    have hm : h < m + 3 := hall m (List.Mem.head _)
    have hrest : ∀ x ∈ ms, h < x + 3 := fun x hx => hall x (List.Mem.tail _ hx)
    have := ih hrest
    simp only [cntEnd]
    rw [ite_eq_right (show ¬ m + 3 = h by omega)]
    omega

/-- Markers separated by at least 3 have distinct starts: at most one marker
    starts at any position. -/
theorem cntStart_le_one : ∀ (ms : List Nat), ms.Pairwise (fun a b => a + 3 ≤ b) →
    ∀ h, cntStart ms h ≤ 1 := by
  intro ms
  induction ms with
  | nil => intro _ h; simp [cntStart]
  | cons m ms ih =>
    intro hp h
    cases hp with
    | cons hall hrest =>
      have ih' := ih hrest h
      by_cases hm : m = h
      · have hz : cntStart ms h = 0 :=
          cntStart_zero h ms (fun x hx => by have := hall x hx; omega)
        simp only [cntStart]
        rw [ite_eq_left hm]
        omega
      · simp only [cntStart]
        rw [ite_eq_right hm]
        omega

/-- ... and distinct ends: at most one marker ends at any position. -/
theorem cntEnd_le_one : ∀ (ms : List Nat), ms.Pairwise (fun a b => a + 3 ≤ b) →
    ∀ h, cntEnd ms h ≤ 1 := by
  intro ms
  induction ms with
  | nil => intro _ h; simp [cntEnd]
  | cons m ms ih =>
    intro hp h
    cases hp with
    | cons hall hrest =>
      have ih' := ih hrest h
      by_cases hm : m + 3 = h
      · have hz : cntEnd ms h = 0 :=
          cntEnd_zero h ms (fun x hx => by have := hall x hx; omega)
        simp only [cntEnd]
        rw [ite_eq_left hm]
        omega
      · simp only [cntEnd]
        rw [ite_eq_right hm]
        omega

/-- Stops supplied at `h`: a marker start supplies its own; an end stop is
    supplied only when no marker starts at `h` (`caret_owner`: start beats end)
    and then by the first marker ending there. Text rows supply none at a
    marker edge (`marker_edges`). -/
def supplies (ms : List Nat) (h : Nat) : Nat :=
  cntStart ms h + (if cntStart ms h = 0 then cntEnd ms h else 0)

/-- At every marker edge exactly one owner supplies exactly one stop. -/
theorem edge_owner_unique (ms : List Nat) (hp : ms.Pairwise (fun a b => a + 3 ≤ b)) (h : Nat)
    (hedge : 0 < cntStart ms h + cntEnd ms h) : supplies ms h = 1 := by
  have hs := cntStart_le_one ms hp h
  have he := cntEnd_le_one ms hp h
  unfold supplies
  by_cases hz : cntStart ms h = 0
  · rw [ite_eq_left hz]
    omega
  · rw [ite_eq_right hz]
    omega

/-- Away from every marker edge nothing is supplied by a marker. -/
theorem non_edge_no_marker_stop (ms : List Nat) (h : Nat) (hs : cntStart ms h = 0)
    (he : cntEnd ms h = 0) : supplies ms h = 0 := by
  unfold supplies
  rw [ite_eq_left hs]
  omega

/-- Rows own half-open `[s, e)`; `half` counts the rows of a list owning `h`. -/
def half : List (Nat × Nat) → Nat → Nat
  | [], _ => 0
  | (s, e) :: rest, h => (if s ≤ h ∧ h < e then 1 else 0) + half rest h

theorem half_chain {a b : Nat} {l : List (Nat × Nat)} (hc : Chain a l b) : ∀ h,
    (a ≤ h → h < b → half l h = 1) ∧ ((h < a ∨ b ≤ h) → half l h = 0) := by
  induction hc with
  | nil a =>
    intro h
    constructor
    · intro h1 h2
      omega
    · intro _
      simp [half]
  | cons a b c rest hab hc ih =>
    intro h
    have ih' := ih h
    have hbc := chain_le hc
    simp only [half]
    constructor
    · intro h1 h2
      by_cases hb : h < b
      · rw [ite_eq_left (show a ≤ h ∧ h < b from ⟨h1, hb⟩)]
        have := ih'.2 (Or.inl hb)
        omega
      · rw [ite_eq_right (show ¬ (a ≤ h ∧ h < b) by omega)]
        have := ih'.1 (by omega) h2
        omega
    · intro h1
      rw [ite_eq_right (show ¬ (a ≤ h ∧ h < b) by omega)]
      have := ih'.2 (by omega)
      omega

/-- `caret_in_row`: every row owns `[s, e)`, and the last row also owns its end
    `b` (`last && shown == row.to`). -/
def ownCount (l : List (Nat × Nat)) (b h : Nat) : Nat :=
  half l h + (if h = b then 1 else 0)

/-- Every caret point of `[a, b]`, interior wrap boundaries and the final
    endpoint included, has exactly one owning row. -/
theorem caret_unique_owner {a b : Nat} {l : List (Nat × Nat)} (hc : Chain a l b) (h : Nat)
    (h1 : a ≤ h) (h2 : h ≤ b) : ownCount l b h = 1 := by
  have key := half_chain hc h
  unfold ownCount
  by_cases hb : h = b
  · rw [ite_eq_left hb]
    have := key.2 (Or.inr (by omega))
    omega
  · rw [ite_eq_right hb]
    have := key.1 h1 (by omega)
    omega

/-- Points outside `[a, b]` have no owner. -/
theorem caret_no_owner_outside {a b : Nat} {l : List (Nat × Nat)} (hc : Chain a l b) (h : Nat)
    (hh : h < a ∨ b < h) : ownCount l b h = 0 := by
  have key := half_chain hc h
  unfold ownCount
  have hz := key.2 (by omega)
  have hab := chain_le hc
  rw [ite_eq_right (show ¬ h = b by omega)]
  omega

/-- 2D clipping (`intersect`): the axes are independent, so one axis suffices.
    Origin is `max`, extent is the truncated difference of the nearer edges. -/
def isectX (x1 x2 : Nat) : Nat := max x1 x2

def isectW (x1 w1 x2 w2 : Nat) : Nat := min (x1 + w1) (x2 + w2) - max x1 x2

/-- A positive clipped extent lies inside both boxes. -/
theorem isect_contained (x1 w1 x2 w2 : Nat) (h : 0 < isectW x1 w1 x2 w2) :
    x1 ≤ isectX x1 x2 ∧ x2 ≤ isectX x1 x2 ∧
    isectX x1 x2 + isectW x1 w1 x2 w2 ≤ x1 + w1 ∧
    isectX x1 x2 + isectW x1 w1 x2 w2 ≤ x2 + w2 := by
  unfold isectW at h ⊢
  unfold isectX
  omega

/-- Clipping twice against the same box changes nothing (empty results
    included, which is why the extent is a truncated subtraction). -/
theorem isect_idem_x (x1 x2 : Nat) : isectX (isectX x1 x2) x2 = isectX x1 x2 := by
  unfold isectX
  omega

theorem isect_idem_w (x1 w1 x2 w2 : Nat) :
    isectW (isectX x1 x2) (isectW x1 w1 x2 w2) x2 w2 = isectW x1 w1 x2 w2 := by
  unfold isectW isectX
  omega

/-! ## Surface publication (frame-design.md)

`build_with`, `invalidate` and `is_revision_current`: a counter bounded by
`m` (`max(u64)` in Odin) and a validity flag. Arithmetic and freshness
decisions only, under the assumption that staging succeeds. Input equality,
storage and borrows are covered by the Odin tests. -/

/-- The checked successor of a stamp. -/
def successor (m n : Nat) : Option Nat := if n < m then some (n + 1) else none

/-- A successor is strictly later and never passes the limit. -/
theorem successor_strict (m n k : Nat) (h : successor m n = some k) : n < k ∧ k ≤ m := by
  unfold successor at h
  split at h
  · simp only [Option.some.injEq] at h
    omega
  · simp at h

structure Surface where
  stamp : Nat
  valid : Bool

def publish (m : Nat) (s : Surface) : Surface :=
  match successor m s.stamp with
  | some k => ⟨k, true⟩
  | none => s

def revoke (s : Surface) : Surface := ⟨s.stamp, false⟩

def fresh (s : Surface) (r : Nat) : Prop := s.valid = true ∧ r = s.stamp

theorem publish_advances (m : Nat) (s : Surface) (h : s.stamp < m) :
    publish m s = ⟨s.stamp + 1, true⟩ := by
  have hz : successor m s.stamp = some (s.stamp + 1) := by
    unfold successor
    rw [ite_eq_left h]
  unfold publish
  rw [hz]

/-- An exhausted owner keeps its stamp and validity, revoked or not. -/
theorem publish_exhausted (m : Nat) (s : Surface) (h : m ≤ s.stamp) : publish m s = s := by
  have hz : successor m s.stamp = none := by
    unfold successor
    rw [ite_eq_right (show ¬ s.stamp < m by omega)]
  unfold publish
  rw [hz]

/-- After a successful publication no earlier stamp is current. -/
theorem earlier_excluded (m : Nat) (s : Surface) (r : Nat) (h : s.stamp < m)
    (hr : r ≤ s.stamp) : ¬ fresh (publish m s) r := by
  rw [publish_advances m s h]
  intro hf
  have he : r = s.stamp + 1 := hf.2
  omega

/-- Revocation removes every stamp and does not reset the counter. -/
theorem revoked_never_fresh (s : Surface) (r : Nat) : ¬ fresh (revoke s) r := by
  intro hf
  exact Bool.false_ne_true hf.1

theorem revoke_keeps_stamp (s : Surface) : (revoke s).stamp = s.stamp := rfl

end Emaki.RichLayoutOdin
