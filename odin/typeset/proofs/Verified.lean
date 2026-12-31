/-
  odin/typeset proofs: the checked arithmetic and admission decisions of the typesetting provider.

  Scope. Each definition mirrors one pure helper of `limits.odin` or `model.odin`, stated over
  unbounded `Nat`. The native oracle test then shows that the unsigned 64-bit Odin procedures
  agree with these definitions on boundary vectors that include zero and the machine maximum, so
  no wrap occurs where the Nat model says none occurs.

  * `fits`          - `fits`: remaining capacity admission;
  * `mulCapped`     - `mul_capped`: the checked product guarded by a division;
  * `scalePx`       - `scale_px`: two pixels per point on an axis of at most 4096 points;
  * `dimsOk`        - `dims_ok`;
  * `rawSize`       - `raw_size` in product form (the Odin code performs two checked products);
  * `allocAdmit`    - `alloc_admit`;
  * `axisMatches`   - `axis_matches`;
  * `useFixedHeight`- `use_fixed_height`;
  * `admitPage`     - `admit_page`;
  * `foldCap`       - the repeated `fits` fold that the budget allocator, the emission buffer and
                      the node counter perform for each charge;
  * `consume`, `depthRun` - the abstract contracts of the parser cursor and the nesting counter;
  * `itemOrdinal`, `usableWidth`, `wrapLines` - `item_ordinal`, `usable_width`, `wrap_lines`.

  `itemOrdinal_range` keeps every admitted ordinal in 1..4096. `usableWidth_pos` and
  `wrapLines_sufficient` give a positive text width beside a gutter and enough charged lines for the
  estimated width. The glyph advance and gutter sizes are assumptions of the estimate.

  Proved (no `sorry`, no axiom, no admit):

  * `fits_iff`, `fits_no_wrap`: admission holds exactly when the sum stays within the cap;
  * `mulCapped_eq`: the checked product is the exact product when it is within the cap, else none;
  * `scalePx_eq`, `scalePx_bound`: the scale is exact and the result is at most 8192;
  * `rawSize_spec`, `rawSize_le`: the raw size is `w*c*h + h` and never exceeds the decode cap plus
    the filter bound;
  * `foldCap_sum`, `foldCap_cap`, `foldCap_complete`: the aggregate fold returns exactly the sum, is
    bounded by the cap and admits every charge sequence whose sum fits (the scanline, aggregate,
    emission and allocation folds are instances);
  * `admitPage_spec`, `admitPage_inv`, `admitPages_inv`: a page advances the three totals by exactly
    its own contribution and every reachable total stays within its cap;
  * `axisMatches_fixed`, `axisMatches_auto`, `useFixedHeight_*`: the exact fixed axis, the auto axis tolerance, and the
    monotone fixed height threshold;
  * `consume_progress`, `depthRun_bound`: a cursor that advances by at least one byte per step stays
    within the input and ends after at most `len` steps, and a nesting counter never exceeds 64.

  NOT proved here. The Lean statements describe the arithmetic contracts. That the Odin parser,
  emitter and process driver call them as described is covered by the native tests, the exhaustive
  flight walk and the Quint replay, not by these theorems. Odin memory safety, scheduling and the
  behavior of the external compiler are outside this file.
-/

namespace Emaki.Typeset

private theorem ite_t {α : Type} {c : Prop} [Decidable c] (h : c) (a b : α) :
    (if c then a else b) = a := by
  simp [h]

private theorem ite_f {α : Type} {c : Prop} [Decidable c] (h : ¬ c) (a b : α) :
    (if c then a else b) = b := by
  simp [h]

def maxAxis : Nat := 4096
def maxPageDim : Nat := 8192
def maxPixels : Nat := 16000000
def maxPngTotal : Nat := 67108864
def maxDecode : Nat := 64000000
def maxFilter : Nat := 8192
def maxAlloc : Nat := 167772160
def maxPages : Nat := 32
def maxNest : Nat := 64
def maxEmit : Nat := 1048576
def maxNodes : Nat := 65536
def autoBytes : Nat := 3000
def autoLines : Nat := 60

def fits (used cap amount : Nat) : Bool := decide (used ≤ cap ∧ amount ≤ cap - used)

theorem fits_iff (used cap amount : Nat) : fits used cap amount = true ↔ (used ≤ cap ∧ used + amount ≤ cap) := by
  unfold fits
  simp only [decide_eq_true_eq]
  omega

theorem fits_no_wrap (used cap amount : Nat) (h : fits used cap amount = true) (hc : cap < 18446744073709551616) :
    used + amount < 18446744073709551616 := by
  have := (fits_iff used cap amount).mp h
  omega

def mulCapped (a b cap : Nat) : Option Nat :=
  if a = 0 ∨ b = 0 then some 0 else if a > cap / b then none else some (a * b)

theorem mulCapped_eq (a b cap : Nat) : mulCapped a b cap = if a * b ≤ cap then some (a * b) else none := by
  unfold mulCapped
  by_cases hz : a = 0 ∨ b = 0
  · rw [ite_t hz]
    rcases hz with h | h
    · subst h
      simp
    · subst h
      simp
  · rw [ite_f hz]
    have hb : 0 < b := Nat.pos_of_ne_zero (fun h => hz (Or.inr h))
    by_cases hle : a * b ≤ cap
    · have hnot : ¬ a > cap / b := Nat.not_lt.mpr ((Nat.le_div_iff_mul_le hb).mpr hle)
      rw [ite_f hnot, ite_t hle]
    · have hgt : a > cap / b := Nat.lt_of_not_le (fun h => hle ((Nat.le_div_iff_mul_le hb).mp h))
      rw [ite_t hgt, ite_f hle]

def scalePx (pt : Nat) : Option Nat := if pt > maxAxis then none else some (pt * 2)

theorem scalePx_eq (pt : Nat) : scalePx pt = if pt ≤ 4096 then some (pt * 2) else none := by
  unfold scalePx maxAxis
  by_cases h : pt ≤ 4096
  · have h2 : ¬ pt > 4096 := by omega
    rw [ite_f h2, ite_t h]
  · have h2 : pt > 4096 := by omega
    rw [ite_t h2, ite_f h]

theorem scalePx_bound (pt px : Nat) (h : scalePx pt = some px) : px = pt * 2 ∧ px ≤ 8192 := by
  rw [scalePx_eq] at h
  by_cases hp : pt ≤ 4096
  · rw [ite_t hp] at h
    injection h with h
    omega
  · rw [ite_f hp] at h
    simp at h

def dimsOk (w h : Nat) : Bool := decide (1 ≤ w ∧ w ≤ maxPageDim ∧ 1 ≤ h ∧ h ≤ maxPageDim)

/-- `raw_size` in product form. The two guarded products of the Odin code are `mulCapped_eq`. -/
def rawSize (w h c : Nat) : Option Nat :=
  if dimsOk w h = false ∨ c < 1 ∨ 4 < c ∨ maxFilter < h then none
  else if w * c ≤ maxDecode ∧ w * c * h ≤ maxDecode ∧ w * c * h + h ≤ maxDecode + maxFilter then
    some (w * c * h + h)
  else none

theorem rawSize_spec (w h c n : Nat) (hn : rawSize w h c = some n) :
    n = w * c * h + h ∧ dimsOk w h = true ∧ 1 ≤ c ∧ c ≤ 4 ∧ h ≤ maxFilter := by
  unfold rawSize at hn
  by_cases hg : dimsOk w h = false ∨ c < 1 ∨ 4 < c ∨ maxFilter < h
  · rw [ite_t hg] at hn
    simp at hn
  · rw [ite_f hg] at hn
    by_cases hc : w * c ≤ maxDecode ∧ w * c * h ≤ maxDecode ∧ w * c * h + h ≤ maxDecode + maxFilter
    · rw [ite_t hc] at hn
      injection hn with hn
      simp only [not_or] at hg
      obtain ⟨hd, g1, g2, g3⟩ := hg
      have hd' : dimsOk w h = true := by simpa using hd
      refine ⟨hn.symm, hd', ?_, ?_, ?_⟩
      · omega
      · omega
      · omega
    · rw [ite_f hc] at hn
      simp at hn

theorem rawSize_le (w h c n : Nat) (hn : rawSize w h c = some n) : n ≤ maxDecode + maxFilter := by
  unfold rawSize at hn
  by_cases hg : dimsOk w h = false ∨ c < 1 ∨ 4 < c ∨ maxFilter < h
  · rw [ite_t hg] at hn
    simp at hn
  · rw [ite_f hg] at hn
    by_cases hc : w * c ≤ maxDecode ∧ w * c * h ≤ maxDecode ∧ w * c * h + h ≤ maxDecode + maxFilter
    · rw [ite_t hc] at hn
      injection hn with hn
      omega
    · rw [ite_f hc] at hn
      simp at hn

def allocAdmit (live request : Nat) : Bool := fits live maxAlloc request

/-- The repeated remaining capacity fold. A charge that does not fit refuses the whole sequence. -/
def foldCap (cap : Nat) : Nat → List Nat → Option Nat
  | live, [] => some live
  | live, n :: ns => if fits live cap n then foldCap cap (live + n) ns else none

theorem foldCap_sum (cap : Nat) : ∀ (ns : List Nat) (live t : Nat), foldCap cap live ns = some t → t = live + ns.sum := by
  intro ns
  induction ns with
  | nil =>
    intro live t h
    simp [foldCap] at h
    subst h
    simp
  | cons n ns ih =>
    intro live t h
    unfold foldCap at h
    by_cases hf : fits live cap n = true
    · rw [ite_t hf] at h
      have := ih _ _ h
      rw [List.sum_cons]
      omega
    · rw [ite_f hf] at h
      simp at h

theorem foldCap_cap (cap : Nat) : ∀ (ns : List Nat) (live t : Nat), live ≤ cap → foldCap cap live ns = some t → t ≤ cap := by
  intro ns
  induction ns with
  | nil =>
    intro live t hl h
    simp [foldCap] at h
    omega
  | cons n ns ih =>
    intro live t hl h
    unfold foldCap at h
    by_cases hf : fits live cap n = true
    · rw [ite_t hf] at h
      have hi := (fits_iff live cap n).mp hf
      exact ih (live + n) t hi.2 h
    · rw [ite_f hf] at h
      simp at h

theorem foldCap_complete (cap : Nat) : ∀ (ns : List Nat) (live : Nat), live + ns.sum ≤ cap →
    foldCap cap live ns = some (live + ns.sum) := by
  intro ns
  induction ns with
  | nil =>
    intro live _
    simp [foldCap]
  | cons n ns ih =>
    intro live h
    rw [List.sum_cons] at h
    have hf : fits live cap n = true := (fits_iff live cap n).mpr ⟨by omega, by omega⟩
    have hi := ih (live + n) (by omega)
    unfold foldCap
    rw [ite_t hf, hi, List.sum_cons, Nat.add_assoc]

structure Totals where
  pages : Nat
  pixels : Nat
  bytes : Nat

def admitPage (t : Totals) (w h encoded : Nat) : Option Totals :=
  if dimsOk w h = true ∧ 1 ≤ encoded ∧ t.pages < maxPages ∧ w * h ≤ maxPixels ∧
      fits t.pixels maxPixels (w * h) = true ∧ fits t.bytes maxPngTotal encoded = true then
    some ⟨t.pages + 1, t.pixels + w * h, t.bytes + encoded⟩
  else none

theorem admitPage_spec (t t' : Totals) (w h e : Nat) (hn : admitPage t w h e = some t') :
    t'.pages = t.pages + 1 ∧ t'.pixels = t.pixels + w * h ∧ t'.bytes = t.bytes + e ∧
      dimsOk w h = true ∧ t.pages < maxPages ∧ 1 ≤ e := by
  unfold admitPage at hn
  by_cases hc : dimsOk w h = true ∧ 1 ≤ e ∧ t.pages < maxPages ∧ w * h ≤ maxPixels ∧
      fits t.pixels maxPixels (w * h) = true ∧ fits t.bytes maxPngTotal e = true
  · rw [ite_t hc] at hn
    injection hn with hn
    subst hn
    exact ⟨rfl, rfl, rfl, hc.1, hc.2.2.1, hc.2.1⟩
  · rw [ite_f hc] at hn
    simp at hn

def Inv (t : Totals) : Prop := t.pages ≤ maxPages ∧ t.pixels ≤ maxPixels ∧ t.bytes ≤ maxPngTotal

theorem admitPage_inv (t t' : Totals) (w h e : Nat) (hi : Inv t) (hn : admitPage t w h e = some t') : Inv t' := by
  have hs := admitPage_spec t t' w h e hn
  unfold admitPage at hn
  by_cases hc : dimsOk w h = true ∧ 1 ≤ e ∧ t.pages < maxPages ∧ w * h ≤ maxPixels ∧
      fits t.pixels maxPixels (w * h) = true ∧ fits t.bytes maxPngTotal e = true
  · have h1 := (fits_iff _ _ _).mp hc.2.2.2.2.1
    have h2 := (fits_iff _ _ _).mp hc.2.2.2.2.2
    obtain ⟨a, b, c, _, _, _⟩ := hs
    unfold Inv at hi ⊢
    obtain ⟨hi1, hi2, hi3⟩ := hi
    have h0 := hc.2.2.1
    have h4 := hc.2.2.2.1
    rw [a, b, c]
    refine ⟨?_, ?_, ?_⟩
    · omega
    · omega
    · omega
  · rw [ite_f hc] at hn
    simp at hn

/-- A sequence of page admissions. The first refused page refuses the whole flight. -/
def admitPages : Totals → List (Nat × Nat × Nat) → Option Totals
  | t, [] => some t
  | t, (w, h, e) :: ps =>
    match admitPage t w h e with
    | none => none
    | some t' => admitPages t' ps

theorem admitPages_inv : ∀ (ps : List (Nat × Nat × Nat)) (t t' : Totals), Inv t → admitPages t ps = some t' → Inv t' := by
  intro ps
  induction ps with
  | nil =>
    intro t t' hi h
    simp [admitPages] at h
    subst h
    exact hi
  | cons p ps ih =>
    intro t t' hi h
    obtain ⟨w, hh, e⟩ := p
    unfold admitPages at h
    cases ha : admitPage t w hh e with
    | none =>
      rw [ha] at h
      simp at h
    | some t2 =>
      rw [ha] at h
      exact ih t2 t' (admitPage_inv t t2 w hh e hi ha) h

def axisMatches (fixed : Bool) (expected actual : Nat) : Bool :=
  decide (expected ≤ maxAxis) &&
    (if fixed then decide (actual = expected * 2) else decide (1 ≤ actual ∧ actual ≤ expected * 2 + 2))

theorem axisMatches_fixed (e a : Nat) : axisMatches true e a = true ↔ (e ≤ 4096 ∧ a = e * 2) := by
  have hx : axisMatches true e a = (decide (e ≤ 4096) && decide (a = e * 2)) := rfl
  rw [hx]
  simp only [Bool.and_eq_true, decide_eq_true_eq]

theorem axisMatches_auto (e a : Nat) : axisMatches false e a = true ↔ (e ≤ 4096 ∧ 1 ≤ a ∧ a ≤ e * 2 + 2) := by
  have hx : axisMatches false e a = (decide (e ≤ 4096) && decide (1 ≤ a ∧ a ≤ e * 2 + 2)) := rfl
  rw [hx]
  simp only [Bool.and_eq_true, decide_eq_true_eq]

def useFixedHeight (bytes lines : Nat) : Bool := decide (autoBytes < bytes ∨ autoLines < lines)

theorem useFixedHeight_mono (b b' l l' : Nat) (hb : b ≤ b') (hl : l ≤ l') (h : useFixedHeight b l = true) :
    useFixedHeight b' l' = true := by
  unfold useFixedHeight at h ⊢
  have h' : autoBytes < b ∨ autoLines < l := of_decide_eq_true h
  apply decide_eq_true
  rcases h' with h1 | h1
  · exact Or.inl (Nat.lt_of_lt_of_le h1 hb)
  · exact Or.inr (Nat.lt_of_lt_of_le h1 hl)

theorem useFixedHeight_boundary :
    useFixedHeight 3000 60 = false ∧ useFixedHeight 3001 0 = true ∧ useFixedHeight 0 61 = true ∧
      useFixedHeight 0 0 = false := by
  decide

def maxOrdinal : Nat := 4096

/-- `item_ordinal`: an automatic item follows `prev`, an explicit one carries its own number. -/
def itemOrdinal : Bool → Nat → Nat → Option Nat
  | true, prev, _ => if prev < maxOrdinal then some (prev + 1) else none
  | false, _, number => if 1 ≤ number ∧ number ≤ maxOrdinal then some number else none

theorem itemOrdinal_range (auto : Bool) (prev number r : Nat) (h : itemOrdinal auto prev number = some r) :
    1 ≤ r ∧ r ≤ maxOrdinal := by
  cases auto
  · simp only [itemOrdinal] at h
    by_cases hc : 1 ≤ number ∧ number ≤ maxOrdinal
    · rw [ite_t hc] at h
      injection h with h
      omega
    · rw [ite_f hc] at h
      simp at h
  · simp only [itemOrdinal] at h
    by_cases hc : prev < maxOrdinal
    · rw [ite_t hc] at h
      injection h with h
      omega
    · rw [ite_f hc] at h
      simp at h

/-- `usable_width`: the text width of an item beside its reserved gutter. -/
def usableWidth (content gutter : Nat) : Option Nat :=
  if gutter < content then some (content - gutter) else none

theorem usableWidth_pos (content gutter u : Nat) (h : usableWidth content gutter = some u) :
    0 < u ∧ u + gutter = content := by
  unfold usableWidth at h
  by_cases hc : gutter < content
  · rw [ite_t hc] at h
    injection h with h
    omega
  · rw [ite_f hc] at h
    simp at h

/-- `wrap_lines`: lines charged for an unwrapped width. -/
def wrapLines (width avail : Nat) : Option Nat :=
  if avail = 0 then none else if width = 0 then some 1 else some ((width - 1) / avail + 1)

theorem wrapLines_sufficient (width avail lines : Nat) (h : wrapLines width avail = some lines) :
    1 ≤ lines ∧ width ≤ lines * avail := by
  unfold wrapLines at h
  by_cases ha : avail = 0
  · rw [ite_t ha] at h
    simp at h
  · rw [ite_f ha] at h
    by_cases hw : width = 0
    · rw [ite_t hw] at h
      injection h with h
      subst h
      subst hw
      exact ⟨Nat.le_refl 1, Nat.zero_le _⟩
    · rw [ite_f hw] at h
      injection h with h
      subst h
      have hd := Nat.div_add_mod (width - 1) avail
      have hm := Nat.mod_lt (width - 1) (Nat.pos_of_ne_zero ha)
      generalize (width - 1) % avail = r at hd hm
      generalize (width - 1) / avail = q at hd ⊢
      rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm q avail]
      generalize avail * q = p at hd ⊢
      exact ⟨Nat.le_add_left 1 q, by omega⟩

/-- Abstract parser cursor. Every step consumes at least one byte and stays inside the input. -/
def consume (len : Nat) : Nat → List Nat → Option Nat
  | pos, [] => some pos
  | pos, k :: ks => if 1 ≤ k ∧ pos + k ≤ len then consume len (pos + k) ks else none

theorem consume_progress (len : Nat) : ∀ (ks : List Nat) (pos e : Nat), pos ≤ len → consume len pos ks = some e →
    pos + ks.length ≤ e ∧ e ≤ len := by
  intro ks
  induction ks with
  | nil =>
    intro pos e hp h
    simp [consume] at h
    subst h
    simp only [List.length_nil]
    omega
  | cons k ks ih =>
    intro pos e hp h
    unfold consume at h
    by_cases hc : 1 ≤ k ∧ pos + k ≤ len
    · rw [ite_t hc] at h
      have hi := ih (pos + k) e hc.2 h
      rw [List.length_cons]
      omega
    · rw [ite_f hc] at h
      simp at h

/-- Abstract nesting counter. `true` enters a level and `false` leaves one. -/
def depthRun : Nat → List Bool → Option Nat
  | d, [] => some d
  | d, true :: bs => if d < maxNest then depthRun (d + 1) bs else none
  | d, false :: bs => if 0 < d then depthRun (d - 1) bs else none

theorem depthRun_bound : ∀ (bs : List Bool) (d e : Nat), d ≤ maxNest → depthRun d bs = some e → e ≤ maxNest := by
  intro bs
  induction bs with
  | nil =>
    intro d e hd h
    simp [depthRun] at h
    omega
  | cons b bs ih =>
    intro d e hd h
    cases b
    · unfold depthRun at h
      by_cases hc : 0 < d
      · rw [ite_t hc] at h
        exact ih (d - 1) e (by omega) h
      · rw [ite_f hc] at h
        simp at h
    · unfold depthRun at h
      by_cases hc : d < maxNest
      · rw [ite_t hc] at h
        exact ih (d + 1) e (by omega) h
      · rw [ite_f hc] at h
        simp at h

def pageSet (files : List (Nat × Nat)) (total : Nat) : Bool :=
  decide (1 ≤ total ∧ total ≤ maxPages ∧ files.length = total ∧
    (∀ f ∈ files, f.2 = total ∧ 1 ≤ f.1 ∧ f.1 ≤ total) ∧ (files.map Prod.fst).Nodup)

private theorem pigeon : ∀ (t : Nat) (l : List Nat), l.Nodup → (∀ x ∈ l, 1 ≤ x ∧ x ≤ t) → l.length ≤ t := by
  intro t
  induction t with
  | zero =>
    intro l _ h
    cases l with
    | nil => simp
    | cons a l => have := h a (by simp); omega
  | succ t ih =>
    intro l hn h
    have hb : (l.erase (t + 1)).length ≤ t := by
      apply ih _ (hn.erase _)
      intro x hx
      have hm := (List.Nodup.mem_erase_iff hn).mp hx
      have := h x hm.2
      have := hm.1
      omega
    by_cases hm : (t + 1) ∈ l
    · have := List.length_erase_of_mem hm; omega
    · rw [List.erase_of_not_mem hm] at hb; omega

theorem pageSet_complete (files : List (Nat × Nat)) (t : Nat) (h : pageSet files t = true) :
    1 ≤ t ∧ t ≤ 32 ∧ files.length = t ∧ (∀ f ∈ files, f.2 = t) ∧ ∀ i, 1 ≤ i → i ≤ t → (i, t) ∈ files := by
  unfold pageSet maxPages at h
  have h := of_decide_eq_true h
  obtain ⟨h1, h2, h3, h4, h5⟩ := h
  refine ⟨h1, h2, h3, fun f hf => (h4 f hf).1, ?_⟩
  intro i hi ht
  by_cases hm : i ∈ files.map Prod.fst
  · obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hm
    have he := (h4 f hf).1
    have : f = (f.1, t) := by rw [← he]
    rw [← this]; exact hf
  · exfalso
    have hp := pigeon t (i :: files.map Prod.fst) (List.nodup_cons.mpr ⟨hm, h5⟩) (by
      intro x hx
      rcases List.mem_cons.mp hx with rfl | hx
      · exact ⟨hi, ht⟩
      · obtain ⟨f, hf, rfl⟩ := List.mem_map.mp hx
        exact (h4 f hf).2)
    simp at hp; omega

theorem pageSet_missing (files : List (Nat × Nat)) (t i : Nat) (hi : 1 ≤ i) (ht : i ≤ t) (hm : (i, t) ∉ files) :
    pageSet files t = false := by
  cases h : pageSet files t with
  | false => rfl
  | true => exact absurd ((pageSet_complete files t h).2.2.2.2 i hi ht) hm

def rerun (old new : Nat) : Bool := decide (old * 2 < new)
def reruns : Nat → List Nat → Bool
  | _, [] => true
  | a, b :: l => rerun a b && reruns b l

theorem reruns_cost (d : Nat) : ∀ (l : List Nat) (a : Nat), a ≤ d → (∀ x ∈ l, x ≤ d) → reruns a l = true →
    a + (a + l.sum) ≤ 2 * d := by
  intro l
  induction l with
  | nil => intro a ha _ _; simp; omega
  | cons b l ih =>
    intro a _ hl h
    simp only [reruns, rerun, Bool.and_eq_true, decide_eq_true_eq] at h
    have := ih b (hl b (by simp)) (fun x hx => hl x (by simp [hx])) h.2
    simp only [List.sum_cons]; omega

def allowance (deadline limit spent : Nat) : Nat := if spent ≥ limit then 0 else min deadline (limit - spent)
theorem allowance_fits (deadline limit spent : Nat) (h : spent ≤ limit) :
    spent + allowance deadline limit spent ≤ limit ∧ allowance deadline limit spent ≤ deadline := by
  unfold allowance; split <;> omega

end Emaki.Typeset
