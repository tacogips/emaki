/-
  Rich.lean: mathematical model and proofs for odin/rich, derived from
  crates/emaki-core/src/rich.rs, rich/playback.rs and
  .raven/emaki-baseline/proofs/Emaki/Rich.lean.

  Self-contained core Lean (Nat arithmetic and omega; no Mathlib, no imports,
  no native Lean runtime or FFI, no sorry, admit or new axioms).

  Positions are byte offsets in a numeric model, so interior-byte spans are
  covered. The original List Char / Nat theorems count scalars; for a scalar
  boundary i, translate by the encoded byte length of the first i scalars of
  the corresponding old or new document. Prefix and suffix splits commute with
  encoding at those boundaries; the native tests check the UTF-8 refinement.

  Proved:
    * clamps: metrics, font size, block layout (Nat, integral inputs only),
      explicit-false override;
    * the edit position map (document's replacement endpoint branches) with a
      complete case specification, bounds, and for f <= t the exact values;
    * span mapping: strict order of survivors, bound by the new length;
    * element mapping: survivors stay inside the new text, never land in the
      inserted interval [f, f + k), and distinct survivors stay distinct;
    * placeholder slice preservation for edits outside the anchor;
    * registered ID freshness and the bound that keeps the next ID above all IDs;
    * append laws for an arbitrary inserted length k (the code uses k = 3):
      anchors do not move, only an inclusive span ending exactly at n grows,
      and the closed-prefix condition survives tail growth;
    * playback: ceil(P/1000) - 1 = floor((P-1)/1000) for P > 0, the zero case,
      saturation, position and seek bounds, and that u64 * u32 + 999 and
      u64 * 1000 fit in u128.

  Not proved here (reported separately): f32 behaviour (NaN, signed zero,
  infinities), machine integer overflow of the unsigned map (the code uses
  checked arithmetic and returns Overflow), memory safety, allocator failure
  atomicity, implementation fidelity of the Odin code, stable survivor order
  of the compaction loop, and finite trace coverage. Those are covered by the
  native tests, the Quint model and its replay.
-/

namespace Emaki.RichOdin

/-! ## Clamps -/

def clampW (w : Nat) : Nat := max 1 (min w 4000)
def clampH (h : Nat) : Nat := max 1 (min h 10000)
def clampAscent (h a : Nat) : Nat := min a (clampH h)

theorem clampMetrics_wf (w h a : Nat) :
    1 ≤ clampW w ∧ clampW w ≤ 4000 ∧
    1 ≤ clampH h ∧ clampH h ≤ 10000 ∧
    clampAscent h a ≤ clampH h := by
  unfold clampAscent clampW clampH
  omega

def clampFontSize (sz : Nat) : Nat := max 1 (min sz 400)

theorem clampFontSize_bounds (sz : Nat) :
    1 ≤ clampFontSize sz ∧ clampFontSize sz ≤ 400 := by
  unfold clampFontSize
  omega

/-- Block layout numeric lanes: indent, space before, space after, heading level. -/
def clampBlock (indent before after level : Nat) : Nat × Nat × Nat × Nat :=
  (min indent 4000, min before 4000, min after 4000, min level 6)

theorem clampBlock_wf (indent before after level : Nat) :
    (clampBlock indent before after level).1 ≤ 4000 ∧
    (clampBlock indent before after level).2.1 ≤ 4000 ∧
    (clampBlock indent before after level).2.2.1 ≤ 4000 ∧
    (clampBlock indent before after level).2.2.2 ≤ 6 := by
  simp only [clampBlock]
  omega

/-- An explicit override wins, including an explicit false. -/
def resolveOptBool (inherited override : Option Bool) : Option Bool :=
  match override with
  | some v => some v
  | none => inherited

theorem resolveOptBool_explicit_false (inherited : Option Bool) :
    resolveOptBool inherited (some false) = some false := rfl

theorem resolveOptBool_absent (inherited : Option Bool) :
    resolveOptBool inherited none = inherited := rfl

/-! ### Canonical absence

Odin's `Opt(T)` is `{present, value}`. Absent means the zero value; every
absent input is ignored and canonicalized to zero. `OptB` models `Opt(bool)`. -/

structure OptB where
  present : Bool
  value   : Bool
  deriving Repr, DecidableEq

def canonOpt : OptB → OptB
  | ⟨true, v⟩ => ⟨true, v⟩
  | ⟨false, _⟩ => ⟨false, false⟩

/-- Odin `resolve_opt_bool`: an explicit override wins, otherwise the
canonicalized inherited value. -/
def resolveOpt (inherited override : OptB) : OptB :=
  match override with
  | ⟨true, v⟩ => ⟨true, v⟩
  | ⟨false, _⟩ => canonOpt inherited

theorem canonOpt_absent (v : Bool) : canonOpt ⟨false, v⟩ = ⟨false, false⟩ := rfl

theorem canonOpt_idem (o : OptB) : canonOpt (canonOpt o) = canonOpt o := by
  rcases o with ⟨_ | _, v⟩ <;> rfl

theorem resolveOpt_both_absent (iv ov : Bool) :
    resolveOpt ⟨false, iv⟩ ⟨false, ov⟩ = ⟨false, false⟩ := rfl

theorem resolveOpt_explicit (i : OptB) (v : Bool) :
    resolveOpt i ⟨true, v⟩ = ⟨true, v⟩ := rfl

theorem resolveOpt_inherits_present (v ov : Bool) :
    resolveOpt ⟨true, v⟩ ⟨false, ov⟩ = ⟨true, v⟩ := rfl

/-! ## Position map

`mapPosGen f t k e p` is the edit `[f, t) -> k bytes` applied to offset `p`, with
`e` the value in the strict interior of a replacement and for a pure insertion
(`e = f + k` for association After, `e = f` for Before). -/

def mapPosGen (f t k e p : Nat) : Nat :=
  if p < f then p
  else if t < p then p - (t - f) + k
  else if f < t ∧ p = f then f
  else if f < t ∧ p = t then f + k
  else e

def mapAfter (f t k p : Nat) : Nat := mapPosGen f t k (f + k) p
def mapBefore (f t k p : Nat) : Nat := mapPosGen f t k f p

theorem mapPosGen_spec (f t k e p : Nat) :
    (p < f ∧ mapPosGen f t k e p = p) ∨
    (t < p ∧ mapPosGen f t k e p = p - (t - f) + k) ∨
    (f ≤ p ∧ p ≤ t ∧ f < t ∧ p = f ∧ mapPosGen f t k e p = f) ∨
    (f ≤ p ∧ p ≤ t ∧ f < t ∧ p = t ∧ mapPosGen f t k e p = f + k) ∨
    (f ≤ p ∧ p ≤ t ∧ ¬ (f < t ∧ p = f) ∧ ¬ (f < t ∧ p = t) ∧ mapPosGen f t k e p = e) := by
  unfold mapPosGen
  by_cases h1 : p < f
  · rw [ite_eq_left h1]
    omega
  · rw [ite_eq_right h1]
    by_cases h2 : t < p
    · rw [ite_eq_left h2]
      omega
    · rw [ite_eq_right h2]
      by_cases h3 : f < t ∧ p = f
      · rw [ite_eq_left h3]
        omega
      · rw [ite_eq_right h3]
        by_cases h4 : f < t ∧ p = t
        · rw [ite_eq_left h4]
          omega
        · rw [ite_eq_right h4]
          omega

theorem mapAfter_le (f t k n p : Nat) (hft : f ≤ t) (htn : t ≤ n) (hp : p ≤ n) :
    mapAfter f t k p ≤ n - (t - f) + k := by
  have h := mapPosGen_spec f t k (f + k) p
  unfold mapAfter
  omega

theorem mapBefore_le (f t k n p : Nat) (hft : f ≤ t) (htn : t ≤ n) (hp : p ≤ n) :
    mapBefore f t k p ≤ n - (t - f) + k := by
  have h := mapPosGen_spec f t k f p
  unfold mapBefore
  omega

theorem mapAfter_lt (f t k p : Nat) (hft : f ≤ t) (h : p < f) :
    mapAfter f t k p = p := by
  have hs := mapPosGen_spec f t k (f + k) p
  unfold mapAfter
  omega

theorem mapBefore_lt (f t k p : Nat) (hft : f ≤ t) (h : p < f) :
    mapBefore f t k p = p := by
  have hs := mapPosGen_spec f t k f p
  unfold mapBefore
  omega

/-- At or after the end of the replaced range, After shifts by the size change. -/
theorem mapAfter_ge (f t k p : Nat) (hft : f ≤ t) (h : t ≤ p) :
    mapAfter f t k p = p - (t - f) + k := by
  have hs := mapPosGen_spec f t k (f + k) p
  unfold mapAfter
  omega

theorem mapAfter_at_insertion (n k : Nat) : mapAfter n n k n = n + k := by
  have hs := mapPosGen_spec n n k (n + k) n
  unfold mapAfter
  omega

theorem mapBefore_at_insertion (n k : Nat) : mapBefore n n k n = n := by
  have hs := mapPosGen_spec n n k n n
  unfold mapBefore
  omega

theorem mapBefore_le_self (n k p : Nat) (h : p ≤ n) : mapBefore n n k p = p := by
  by_cases hl : p < n
  · exact mapBefore_lt n n k p (Nat.le_refl n) hl
  · have hp : p = n := by omega
    rw [hp]
    exact mapBefore_at_insertion n k

/-! ## Spans -/

def endMap (f t k : Nat) (incl : Bool) (p : Nat) : Nat :=
  if incl then mapAfter f t k p else mapBefore f t k p

/-- Span `[lo, hi)`: start After, end After if inclusive else Before; drop iff
the mapped start is not below the mapped end. -/
def mapSpan (f t k : Nat) (incl : Bool) (lo hi : Nat) : Option (Nat × Nat) :=
  if mapAfter f t k lo ≥ endMap f t k incl hi then none
  else some (mapAfter f t k lo, endMap f t k incl hi)

theorem endMap_le (f t k n : Nat) (incl : Bool) (hi : Nat)
    (hft : f ≤ t) (htn : t ≤ n) (hhi : hi ≤ n) :
    endMap f t k incl hi ≤ n - (t - f) + k := by
  unfold endMap
  by_cases hb : incl = true
  · rw [ite_eq_left hb]
    exact mapAfter_le f t k n hi hft htn hhi
  · rw [ite_eq_right hb]
    exact mapBefore_le f t k n hi hft htn hhi

/-- Survivors are strictly ordered and inside the new text. -/
theorem mapSpan_wf (f t k n : Nat) (incl : Bool) (lo hi lo' hi' : Nat)
    (hft : f ≤ t) (htn : t ≤ n) (hhi : hi ≤ n)
    (h : mapSpan f t k incl lo hi = some (lo', hi')) :
    lo' < hi' ∧ hi' ≤ n - (t - f) + k := by
  have hb := endMap_le f t k n incl hi hft htn hhi
  unfold mapSpan at h
  by_cases hc : mapAfter f t k lo ≥ endMap f t k incl hi
  · rw [ite_eq_left hc] at h
    cases h
  · rw [ite_eq_right hc] at h
    have h2 := Option.some.inj h
    have h3 := Prod.mk.inj h2
    obtain ⟨e1, e2⟩ := h3
    omega

theorem mapSpan_append_grow (n k lo hi : Nat) (hlo : lo < hi) (hhi : hi = n) :
    mapSpan n n k true lo hi = some (lo, n + k) := by
  have h1 : mapAfter n n k lo = lo := mapAfter_lt n n k lo (Nat.le_refl n) (by omega)
  have h2 : endMap n n k true hi = n + k := by
    unfold endMap
    rw [ite_eq_left rfl, hhi]
    exact mapAfter_at_insertion n k
  unfold mapSpan
  rw [h2, h1]
  have hn : ¬ (lo ≥ n + k) := by omega
  rw [ite_eq_right hn]

theorem mapSpan_append_keep (n k lo hi : Nat) (incl : Bool) (hlo : lo < hi) (hhi : hi ≤ n)
    (hc : incl = false ∨ hi < n) :
    mapSpan n n k incl lo hi = some (lo, hi) := by
  have h1 : mapAfter n n k lo = lo := mapAfter_lt n n k lo (Nat.le_refl n) (by omega)
  have h2 : endMap n n k incl hi = hi := by
    unfold endMap
    by_cases hb : incl = true
    · rw [ite_eq_left hb]
      have hlt : hi < n := by
        rcases hc with hc | hc
        · rw [hb] at hc
          exact absurd hc (by decide)
        · exact hc
      exact mapAfter_lt n n k hi (Nat.le_refl n) hlt
    · rw [ite_eq_right hb]
      exact mapBefore_le_self n k hi hhi
  unfold mapSpan
  rw [h2, h1]
  have hn : ¬ (lo ≥ hi) := by omega
  rw [ite_eq_right hn]

/-- The closed-prefix condition: a span below the prefix can never grow on an
append, because it is not inclusive or already ends before the current end. -/
def Closed (n : Nat) (incl : Bool) (hi : Nat) : Prop := incl = false ∨ hi < n

theorem closed_after_append (n k : Nat) (incl : Bool) (hi : Nat) (h : Closed n incl hi) :
    Closed (n + k) incl hi := by
  unfold Closed at h ⊢
  rcases h with h | h
  · exact Or.inl h
  · exact Or.inr (by omega)

/-- A span that is not inclusive-at-the-end is untouched by an append and stays
closed for every later append. -/
theorem closed_span_append (n k lo hi : Nat) (incl : Bool) (hlo : lo < hi) (hhi : hi ≤ n)
    (h : Closed n incl hi) :
    mapSpan n n k incl lo hi = some (lo, hi) ∧ Closed (n + k) incl hi :=
  ⟨mapSpan_append_keep n k lo hi incl hlo hhi h, closed_after_append n k incl hi h⟩

/-- The object replacement character is three UTF-8 bytes (`k = 3`). -/
theorem mapSpan_append_grow_three (n lo hi : Nat) (hlo : lo < hi) (hhi : hi = n) :
    mapSpan n n 3 true lo hi = some (lo, n + 3) :=
  mapSpan_append_grow n 3 lo hi hlo hhi

theorem mapSpan_append_keep_three (n lo hi : Nat) (incl : Bool) (hlo : lo < hi) (hhi : hi ≤ n)
    (hc : incl = false ∨ hi < n) :
    mapSpan n n 3 incl lo hi = some (lo, hi) :=
  mapSpan_append_keep n 3 lo hi incl hlo hhi hc

/-! ## Elements -/

def mapElemPos (f t k pos : Nat) : Option Nat :=
  if f ≤ pos ∧ pos < t then none else some (mapAfter f t k pos)

theorem mapElemPos_some (f t k pos p' : Nat) (h : mapElemPos f t k pos = some p') :
    ¬ (f ≤ pos ∧ pos < t) ∧ mapAfter f t k pos = p' := by
  unfold mapElemPos at h
  by_cases hc : f ≤ pos ∧ pos < t
  · rw [ite_eq_left hc] at h
    cases h
  · rw [ite_eq_right hc] at h
    exact ⟨hc, Option.some.inj h⟩

theorem mapElem_wf (f t k n pos p' : Nat) (hft : f ≤ t) (htn : t ≤ n) (hpos : pos < n)
    (h : mapElemPos f t k pos = some p') : p' < n - (t - f) + k := by
  obtain ⟨hs, hm⟩ := mapElemPos_some f t k pos p' h
  have hspec := mapPosGen_spec f t k (f + k) pos
  unfold mapAfter at hm
  omega

/-- A survivor lands outside the inserted interval `[f, f + k)`. -/
theorem mapElem_outside (f t k pos p' : Nat) (hft : f ≤ t)
    (h : mapElemPos f t k pos = some p') : p' < f ∨ f + k ≤ p' := by
  obtain ⟨hs, hm⟩ := mapElemPos_some f t k pos p' h
  have hspec := mapPosGen_spec f t k (f + k) pos
  unfold mapAfter at hm
  omega

/-- Distinct survivors keep distinct positions. -/
theorem mapElem_injective (f t k a b x : Nat) (hft : f ≤ t)
    (ha : mapElemPos f t k a = some x) (hb : mapElemPos f t k b = some x) : a = b := by
  obtain ⟨hsa, hma⟩ := mapElemPos_some f t k a x ha
  obtain ⟨hsb, hmb⟩ := mapElemPos_some f t k b x hb
  have sa := mapPosGen_spec f t k (f + k) a
  have sb := mapPosGen_spec f t k (f + k) b
  unfold mapAfter at hma hmb
  omega

/-- An append at `n` (any inserted length) leaves every anchor `pos < n` alone. -/
theorem mapElem_append (n k pos : Nat) (h : pos < n) :
    mapElemPos n n k pos = some pos := by
  have hn : ¬ (n ≤ pos ∧ pos < n) := by omega
  have hm : mapAfter n n k pos = pos := mapAfter_lt n n k pos (Nat.le_refl n) h
  unfold mapElemPos
  rw [ite_eq_right hn, hm]

/-! ## Placeholder bytes -/

/-- The new text after replacing `[f, t)` by `k` bytes of `ins`. -/
def newText (old ins : Nat → Nat) (f t k i : Nat) : Nat :=
  if i < f then old i
  else if i < f + k then ins (i - f)
  else old (i - f - k + t)

/-- An anchor entirely before the edit keeps its three bytes where it was. -/
theorem anchor_preserved_before (old ins ph : Nat → Nat) (f t k p : Nat) (hft : f ≤ t)
    (hs : ∀ j, j < 3 → old (p + j) = ph j) (hb : p + 3 ≤ f) :
    ∀ j, j < 3 → newText old ins f t k (mapAfter f t k p + j) = ph j := by
  intro j hj
  have hm : mapAfter f t k p = p := mapAfter_lt f t k p hft (by omega)
  rw [hm]
  unfold newText
  have c1 : p + j < f := by omega
  rw [ite_eq_left c1]
  exact hs j hj

/-- An anchor at or after the end of the replaced range keeps its three bytes
at the shifted position. -/
theorem anchor_preserved_after (old ins ph : Nat → Nat) (f t k p : Nat) (hft : f ≤ t)
    (hs : ∀ j, j < 3 → old (p + j) = ph j) (ha : t ≤ p) :
    ∀ j, j < 3 → newText old ins f t k (mapAfter f t k p + j) = ph j := by
  intro j hj
  have hm : mapAfter f t k p = p - (t - f) + k := mapAfter_ge f t k p hft ha
  rw [hm]
  unfold newText
  have c1 : ¬ (p - (t - f) + k + j < f) := by omega
  have c2 : ¬ (p - (t - f) + k + j < f + k) := by omega
  rw [ite_eq_right c1, ite_eq_right c2]
  have hi : p - (t - f) + k + j - f - k + t = p + j := by omega
  rw [hi]
  exact hs j hj

/-! ## IDs -/

/-- The registered ID is fresh. -/
theorem register_fresh (ids : List Nat) (n : Nat) (h : ∀ i ∈ ids, i < n) : n ∉ ids := by
  intro hm
  have := h n hm
  omega

/-- After registering `n`, the next ID `n + 1` is above every ID. -/
theorem register_bound (ids : List Nat) (n : Nat) (h : ∀ i ∈ ids, i < n) :
    ∀ i ∈ ids ++ [n], i < n + 1 := by
  intro i hi
  rcases List.mem_append.mp hi with h1 | h2
  · have := h i h1
    omega
  · have h3 : i = n := List.mem_singleton.mp h2
    omega

/-! ## Playback arithmetic -/

def U64MAX : Nat := 2 ^ 64 - 1

def positionMs (rate slot : Nat) : Nat :=
  if rate = 0 then 0 else min U64MAX (slot * 1000 / rate)

def slotForMs (last rate t : Nat) : Nat := min last (t * rate / 1000)

/-- The last-slot estimate from the product `P = duration * rate`. -/
def lastSlotOf (P : Nat) : Nat := min U64MAX ((P + 999) / 1000 - 1)

def lastSlot (d r : Nat) : Nat := lastSlotOf (d * r)

/-- ceil(P/1000) - 1 = floor((P-1)/1000) for P > 0. -/
theorem last_slot_identity (P : Nat) (hP : 0 < P) :
    (P + 999) / 1000 - 1 = (P - 1) / 1000 := by
  omega

theorem last_slot_zero : lastSlotOf 0 = 0 := by
  unfold lastSlotOf U64MAX
  omega

theorem last_slot_le_max (P : Nat) : lastSlotOf P ≤ U64MAX := by
  unfold lastSlotOf
  exact Nat.min_le_left _ _

theorem last_slot_saturates (P : Nat) (h : U64MAX ≤ (P + 999) / 1000 - 1) :
    lastSlotOf P = U64MAX := by
  unfold lastSlotOf
  omega

theorem last_slot_unsaturated (P : Nat) (h : (P + 999) / 1000 - 1 ≤ U64MAX) :
    lastSlotOf P = (P + 999) / 1000 - 1 := by
  unfold lastSlotOf
  omega

theorem seek_bound (last rate t : Nat) : slotForMs last rate t ≤ last := by
  unfold slotForMs
  exact Nat.min_le_left _ _

theorem position_le_max (rate slot : Nat) : positionMs rate slot ≤ U64MAX := by
  unfold positionMs
  by_cases h : rate = 0
  · rw [ite_eq_left h]
    exact Nat.zero_le _
  · rw [ite_eq_right h]
    exact Nat.min_le_left _ _

theorem position_zero_rate (slot : Nat) : positionMs 0 slot = 0 := by
  unfold positionMs
  rw [ite_eq_left rfl]

/-- After a seek the position is at most the last slot. -/
theorem seek_position_le_last (last rate t : Nat) :
    slotForMs last rate t ≤ last := seek_bound last rate t

/-- u64 * u32 + 999 fits in u128 (so the ceiling division is exact). -/
theorem product_plus_round_fits (d r : Nat) (hd : d < 2 ^ 64) (hr : r < 2 ^ 32) :
    d * r + 999 < 2 ^ 128 := by
  have h1 : d * r ≤ (2 ^ 64 - 1) * (2 ^ 32 - 1) := Nat.mul_le_mul (by omega) (by omega)
  have h2 : (2 ^ 64 - 1) * (2 ^ 32 - 1) + 999 < 2 ^ 128 := by decide
  omega

/-- u64 * 1000 fits in u128. -/
theorem slot_times_thousand_fits (x : Nat) (hx : x < 2 ^ 64) : x * 1000 < 2 ^ 128 := by
  omega

end Emaki.RichOdin
