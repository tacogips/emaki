/-
  Verified.lean: integer facts behind `odin/page_catalog`.

  Scope. Universal statements about `Nat` and `Int`:
    * canonical documents, checked absolute/local page translation (range.odin:
      `document`, `absolute_page`, `local_page`) and the inverse,
    * row counts `ceil (n / c)`: bounds, coverage and minimality (`rows_of`),
    * page spans of row spans (`pages_for_rows`, `row_pages`): ordered, inside
      the range, endpoint products at most M^2, clipped additions at most M,
    * visibility: the overscan expansion (`expand_rows`) encloses the visible
      rows, stays inside [0, rows] and adds at most two rows; every row that
      intersects the viewport lies inside the visible span (integral
      scroll, height and stride),
    * normalized-coordinate saturation `sat z = max 0 (min 10000 z)` and the
      signed floor `floor (k * 10000 / 1024)` used by the dyadic test points.
  M = 2^32 - 1 is the largest page count, id and row endpoint.

  Not covered here (tested separately in native Odin): binary64 and binary32
  rounding, float-to-integer conversion, nonfinite handling, centered fit, the
  gesture transitions, ownership and allocation. The bridge between this model
  and the production procedures is the evaluated comparison on a boundary
  corpus (proofs/Oracle.lean against compare/main.odin).

  Pure: no IO, no `main`, no `#eval`, no `sorry`, no admits, no new axioms.
-/

namespace PageCatalog

/-- Largest u32. -/
def M : Nat := 4294967295

/-! ## Documents and translation -/

/-- A document: `count` pages, half-open range `[start, stop)`. -/
structure Doc where
  count : Nat
  start : Nat
  stop : Nat

/-- Well-formed: `start ≤ stop ≤ count ≤ M`. -/
def Doc.Valid (d : Doc) : Prop := d.start ≤ d.stop ∧ d.stop ≤ d.count ∧ d.count ≤ M

instance (d : Doc) : Decidable d.Valid := by
  unfold Doc.Valid
  infer_instance

/-- `document`: end is `min requested.end count`, start is `min requested.start end`. -/
def canon (count s e : Nat) : Doc :=
  { count := count, start := min s (min e count), stop := min e count }

theorem canon_valid (count s e : Nat) (h : count ≤ M) : (canon count s e).Valid := by
  unfold canon Doc.Valid
  dsimp only
  omega

/-- `absolute_page`: succeeds exactly for a valid document and `i < stop - start`. -/
def absolutePage (d : Doc) (i : Nat) : Option Nat :=
  if d.Valid ∧ i < d.stop - d.start then some (d.start + i) else none

/-- `local_page`: succeeds exactly for a valid document and a member of the range. -/
def localPage (d : Doc) (id : Nat) : Option Nat :=
  if d.Valid ∧ d.start ≤ id ∧ id < d.stop then some (id - d.start) else none

theorem absolute_isSome_iff (d : Doc) (hv : d.Valid) (i : Nat) :
    (absolutePage d i).isSome = true ↔ i < d.stop - d.start := by
  unfold absolutePage
  split
  · rename_i h
    constructor
    · intro _
      exact h.2
    · intro _
      rfl
  · rename_i h
    constructor
    · intro hs
      simp at hs
    · intro hlt
      exact absurd ⟨hv, hlt⟩ h

theorem absolute_in_range (d : Doc) (i p : Nat) (h : absolutePage d i = some p) :
    d.start ≤ p ∧ p < d.stop ∧ d.stop ≤ d.count ∧ d.count ≤ M := by
  unfold absolutePage at h
  split at h
  · rename_i hc
    have hp : d.start + i = p := Option.some.inj h
    obtain ⟨hv, hlt⟩ := hc
    unfold Doc.Valid at hv
    obtain ⟨h1, h2, h3⟩ := hv
    omega
  · cases h

theorem local_of_absolute (d : Doc) (i p : Nat) (h : absolutePage d i = some p) :
    localPage d p = some i := by
  unfold absolutePage at h
  split at h
  · rename_i hc
    have hp : d.start + i = p := Option.some.inj h
    obtain ⟨hv, hlt⟩ := hc
    have hv' := hv
    unfold Doc.Valid at hv'
    obtain ⟨h1, -, -⟩ := hv'
    have hcond : d.Valid ∧ d.start ≤ p ∧ p < d.stop := ⟨hv, by omega, by omega⟩
    unfold localPage
    have hi : p - d.start = i := by omega
    split
    case isFalse hn => exact absurd hcond hn
    rw [hi]
  · cases h

theorem absolute_of_local (d : Doc) (i p : Nat) (h : localPage d p = some i) :
    absolutePage d i = some p := by
  unfold localPage at h
  split at h
  · rename_i hc
    have hi : p - d.start = i := Option.some.inj h
    obtain ⟨hv, hge, hlt⟩ := hc
    have hcond : d.Valid ∧ i < d.stop - d.start := ⟨hv, by omega⟩
    unfold absolutePage
    have hp : d.start + i = p := by omega
    split
    case isFalse hn => exact absurd hcond hn
    rw [hp]
  · cases h

theorem absolute_none_beyond (d : Doc) (i : Nat) (h : d.stop - d.start ≤ i) :
    absolutePage d i = none := by
  unfold absolutePage
  split
  case isTrue hc => exact absurd hc.2 (by omega)
  rfl

theorem local_none_outside (d : Doc) (id : Nat) (h : ¬ (d.start ≤ id ∧ id < d.stop)) :
    localPage d id = none := by
  unfold localPage
  split
  case isTrue hc => exact absurd hc.2 h
  rfl

/-- An empty range rejects every index and every id. -/
theorem empty_rejects (d : Doc) (he : d.start = d.stop) (i id : Nat) :
    absolutePage d i = none ∧ localPage d id = none := by
  constructor
  · exact absolute_none_beyond d i (by omega)
  · exact local_none_outside d id (by intro hh; omega)

/-- A product of two row or column endpoints is at most M^2 (so it fits u64). -/
theorem endpoint_product_le (a c : Nat) (ha : a ≤ M) (hc : c ≤ M) : a * c ≤ M * M :=
  Nat.mul_le_mul ha hc

/-- A clipped addition `start + min n x` stays at most M for a valid document. -/
theorem clipped_add_le (d : Doc) (hv : d.Valid) (x : Nat) :
    d.start + min (d.stop - d.start) x ≤ M := by
  unfold Doc.Valid at hv
  omega

/-! ## Row counts -/

/-- `rows_of`: `ceil (n / c)` written `(n + c - 1) / c`. -/
def rowsOf (n c : Nat) : Nat := (n + c - 1) / c

theorem div_facts (m d : Nat) (hd : 0 < d) : d * (m / d) ≤ m ∧ m < d * (m / d) + d := by
  have h1 := Nat.div_add_mod m d
  have h2 := Nat.mod_lt m hd
  constructor <;> omega

/-- Coverage: `n ≤ c * R`. -/
theorem rowsOf_cover (n c : Nat) (hc : 0 < c) : n ≤ c * rowsOf n c := by
  unfold rowsOf
  have := div_facts (n + c - 1) c hc
  omega

/-- Minimality: `(R - 1) * c < n` for `R > 0`, written `c * R < n + c`. -/
theorem rowsOf_minimal (n c : Nat) (hc : 0 < c) : c * rowsOf n c < n + c := by
  unfold rowsOf
  have := div_facts (n + c - 1) c hc
  omega

/-- There are never more rows than pages. -/
theorem rowsOf_le (n c : Nat) (hc : 0 < c) : rowsOf n c ≤ n := by
  refine Classical.byContradiction fun hlt => ?_
  have hc1 : 1 ≤ c := by omega
  have hlt' : n + 1 ≤ rowsOf n c := by omega
  have h1 := rowsOf_minimal n c hc
  have h2 : c * (n + 1) ≤ c * rowsOf n c := Nat.mul_le_mul_left c hlt'
  have h3 : c * (n + 1) = c * n + c := by rw [Nat.mul_add, Nat.mul_one]
  have h4 : 1 * n ≤ c * n := Nat.mul_le_mul_right n hc1
  omega

/-- An empty document has no rows. -/
theorem rowsOf_zero (c : Nat) (hc : 0 < c) : rowsOf 0 c = 0 := by
  unfold rowsOf
  exact Nat.div_eq_of_lt (by omega)

/-! ## Pages of rows -/

/-- Number of rows of a document. -/
def nrows (d : Doc) (c : Nat) : Nat := rowsOf (d.stop - d.start) c

/-- `pages_for_rows`: endpoint `r` maps to `start + min n (r * c)`. -/
def pagesForRows (d : Doc) (c a b : Nat) : Option (Nat × Nat) :=
  if d.Valid ∧ 0 < c ∧ a ≤ b ∧ b ≤ nrows d c then
    some (d.start + min (d.stop - d.start) (a * c), d.start + min (d.stop - d.start) (b * c))
  else none

/-- `row_pages`: the span of one existing row. -/
def rowPages (d : Doc) (c r : Nat) : Option (Nat × Nat) :=
  if d.Valid ∧ 0 < c ∧ r < nrows d c then
    some (d.start + min (d.stop - d.start) (r * c), d.start + min (d.stop - d.start) ((r + 1) * c))
  else none

theorem pagesForRows_bounds (d : Doc) (c a b lo hi : Nat)
    (h : pagesForRows d c a b = some (lo, hi)) :
    d.start ≤ lo ∧ lo ≤ hi ∧ hi ≤ d.stop ∧ d.stop ≤ M := by
  unfold pagesForRows at h
  split at h
  · rename_i hc
    obtain ⟨hv, -, hab, -⟩ := hc
    unfold Doc.Valid at hv
    have hmul : a * c ≤ b * c := Nat.mul_le_mul_right c hab
    have heq := Option.some.inj h
    have h1 : d.start + min (d.stop - d.start) (a * c) = lo := congrArg Prod.fst heq
    have h2 : d.start + min (d.stop - d.start) (b * c) = hi := congrArg Prod.snd heq
    omega
  · cases h

theorem rowPages_bounds (d : Doc) (c r lo hi : Nat) (h : rowPages d c r = some (lo, hi)) :
    d.start ≤ lo ∧ lo ≤ hi ∧ hi ≤ d.stop ∧ d.stop ≤ M := by
  unfold rowPages at h
  split at h
  · rename_i hc
    obtain ⟨hv, -, -⟩ := hc
    unfold Doc.Valid at hv
    have hr1 : r ≤ r + 1 := by omega
    have hmul : r * c ≤ (r + 1) * c := Nat.mul_le_mul_right c hr1
    have heq := Option.some.inj h
    have h1 : d.start + min (d.stop - d.start) (r * c) = lo := congrArg Prod.fst heq
    have h2 : d.start + min (d.stop - d.start) ((r + 1) * c) = hi := congrArg Prod.snd heq
    omega
  · cases h

/-- The last row ends exactly at the end of the range (a partial last row is clipped). -/
theorem rowPages_last (d : Doc) (c : Nat) (hv : d.Valid) (hc : 0 < c) (hR : 0 < nrows d c) :
    ∃ lo, rowPages d c (nrows d c - 1) = some (lo, d.stop) := by
  refine ⟨d.start + min (d.stop - d.start) ((nrows d c - 1) * c), ?_⟩
  have hlt : nrows d c - 1 < nrows d c := by omega
  have hcond : d.Valid ∧ 0 < c ∧ nrows d c - 1 < nrows d c := ⟨hv, hc, hlt⟩
  unfold rowPages
  split
  case isFalse hn => exact absurd hcond hn
  have hcov : d.stop - d.start ≤ c * nrows d c := rowsOf_cover _ _ hc
  have e : nrows d c - 1 + 1 = nrows d c := by omega
  have hcomm : nrows d c * c = c * nrows d c := Nat.mul_comm _ _
  unfold Doc.Valid at hv
  have hhi : d.start + min (d.stop - d.start) ((nrows d c - 1 + 1) * c) = d.stop := by
    rw [e]
    omega
  rw [hhi]

/-! ## Visibility -/

/-- `expand_rows`: one row of overscan on each side, clipped to `[0, rows]`. -/
def expand (a b rows : Nat) : Nat × Nat := (a - min 1 a, b + min 1 (rows - b))

theorem expand_encloses (a b rows : Nat) (hab : a ≤ b) (hb : b ≤ rows) :
    (expand a b rows).1 ≤ a ∧ b ≤ (expand a b rows).2 ∧
      (expand a b rows).1 ≤ (expand a b rows).2 ∧ (expand a b rows).2 ≤ rows := by
  unfold expand
  dsimp only
  omega

/-- The expanded span adds at most two rows, including the empty branch `a = b`. -/
theorem expand_length (a b rows : Nat) :
    (expand a b rows).2 - (expand a b rows).1 ≤ (b - a) + 2 := by
  unfold expand
  dsimp only
  omega

/-- Visible rows for integral `scroll`, `height` and stride `dy` (`rows_of` of the
document, `a = floor (scroll / dy)` and `b = ceil ((scroll + height) / dy)` clipped
to `[0, rows]`). Zero height or no rows give the explicit empty span. -/
def visibleRows (n c scroll height dy : Nat) : Nat × Nat :=
  if height = 0 ∨ rowsOf n c = 0 then (0, 0)
  else expand (min (rowsOf n c) (scroll / dy)) (min (rowsOf n c) ((scroll + height + dy - 1) / dy)) (rowsOf n c)

theorem visibleRows_empty (n c scroll height dy : Nat) (h : height = 0 ∨ rowsOf n c = 0) :
    visibleRows n c scroll height dy = (0, 0) := by
  unfold visibleRows
  split
  case isFalse hn => exact absurd h hn
  rfl

theorem visibleRows_bounds (n c scroll height dy : Nat) (hdy : 0 < dy) :
    (visibleRows n c scroll height dy).1 ≤ (visibleRows n c scroll height dy).2 ∧
      (visibleRows n c scroll height dy).2 ≤ rowsOf n c := by
  unfold visibleRows
  split
  · exact ⟨Nat.le_refl 0, Nat.zero_le _⟩
  · have hq : scroll / dy ≤ (scroll + height + dy - 1) / dy := Nat.div_le_div_right (by omega)
    have hab : min (rowsOf n c) (scroll / dy) ≤ min (rowsOf n c) ((scroll + height + dy - 1) / dy) := by
      omega
    have := expand_encloses (min (rowsOf n c) (scroll / dy))
      (min (rowsOf n c) ((scroll + height + dy - 1) / dy)) (rowsOf n c) hab (by omega)
    omega

/-- Every row `r` that intersects the viewport (`r * dy < scroll + height` and
`scroll < (r + 1) * dy`) lies inside the visible span. -/
theorem visibleRows_covers (n c scroll height dy r : Nat) (hdy : 0 < dy) (hh : 0 < height)
    (hr : r < rowsOf n c) (h1 : r * dy < scroll + height) (h2 : scroll < (r + 1) * dy) :
    (visibleRows n c scroll height dy).1 ≤ r ∧ r < (visibleRows n c scroll height dy).2 := by
  have hne : ¬ (height = 0 ∨ rowsOf n c = 0) := by omega
  unfold visibleRows
  split
  case isTrue h => exact absurd h hne
  have ha : scroll / dy ≤ r := by
    refine Classical.byContradiction fun hc => ?_
    have hc' : r + 1 ≤ scroll / dy := by omega
    have e1 := (div_facts scroll dy hdy).1
    have e2 : dy * (r + 1) ≤ dy * (scroll / dy) := Nat.mul_le_mul_left dy hc'
    have e3 : dy * (r + 1) = (r + 1) * dy := Nat.mul_comm _ _
    omega
  have hb : r < (scroll + height + dy - 1) / dy := by
    refine Classical.byContradiction fun hc => ?_
    have hc' : (scroll + height + dy - 1) / dy ≤ r := by omega
    have e1 := (div_facts (scroll + height + dy - 1) dy hdy).2
    have e2 : dy * ((scroll + height + dy - 1) / dy) ≤ dy * r := Nat.mul_le_mul_left dy hc'
    have e3 : r * dy = dy * r := Nat.mul_comm _ _
    omega
  have hab : min (rowsOf n c) (scroll / dy) ≤ min (rowsOf n c) ((scroll + height + dy - 1) / dy) := by
    omega
  have := expand_encloses (min (rowsOf n c) (scroll / dy))
    (min (rowsOf n c) ((scroll + height + dy - 1) / dy)) (rowsOf n c) hab (by omega)
  omega

/-! ## Normalization -/

/-- Saturation to the normalized range. -/
def sat (z : Int) : Int := max 0 (min 10000 z)

/-- Scaled floor used by the dyadic test points `k / 1024` (floor division by a positive
divisor, which is `Int.ediv`). -/
def norm (k : Int) : Int := sat (k * 10000 / 1024)

theorem sat_bounds (z : Int) : 0 ≤ sat z ∧ sat z ≤ 10000 := by
  unfold sat
  omega

theorem sat_id (z : Int) (h0 : 0 ≤ z) (h1 : z ≤ 10000) : sat z = z := by
  unfold sat
  omega

theorem sat_low (z : Int) (h : z < 0) : sat z = 0 := by
  unfold sat
  omega

theorem sat_high (z : Int) (h : 10000 < z) : sat z = 10000 := by
  unfold sat
  omega

/-- Lift to a point: both components are saturated. -/
def satPt (p : Int × Int) : Int × Int := (sat p.1, sat p.2)

theorem satPt_bounds (p : Int × Int) :
    0 ≤ (satPt p).1 ∧ (satPt p).1 ≤ 10000 ∧ 0 ≤ (satPt p).2 ∧ (satPt p).2 ≤ 10000 := by
  unfold satPt
  dsimp only
  have h1 := sat_bounds p.1
  have h2 := sat_bounds p.2
  omega

/-- `k * 10000 / 1024` is the floor. -/
theorem norm_floor (k : Int) :
    1024 * (k * 10000 / 1024) ≤ k * 10000 ∧ k * 10000 < 1024 * (k * 10000 / 1024) + 1024 := by
  omega

theorem norm_bounds (k : Int) : 0 ≤ norm k ∧ norm k ≤ 10000 := by
  unfold norm
  exact sat_bounds _

/-- Witnesses for both saturation branches and the interior (nonvacuity). -/
theorem norm_witness_low : norm (-1024) = 0 ∧ norm (-1) = 0 := by
  unfold norm sat
  omega

theorem norm_witness_interior : norm 0 = 0 ∧ norm 1 = 9 ∧ norm 512 = 5000 ∧ norm 1023 = 9990 := by
  unfold norm sat
  omega

theorem norm_witness_endpoint : norm 1024 = 10000 := by
  unfold norm sat
  omega

theorem norm_witness_high : norm 1025 = 10000 ∧ norm 2048 = 10000 := by
  unfold norm sat
  omega

/-- Mixed signs: `(-1024, 2048)` saturates to `(0, 10000)` componentwise. -/
theorem satPt_witness_mixed : satPt (-1024 * 10000 / 1024, 2048 * 10000 / 1024) = (0, 10000) := by
  have h1 : sat (-1024 * 10000 / 1024) = 0 := by
    unfold sat
    omega
  have h2 : sat (2048 * 10000 / 1024) = 10000 := by
    unfold sat
    omega
  show (sat (-1024 * 10000 / 1024), sat (2048 * 10000 / 1024)) = (0, 10000)
  rw [h1, h2]

end PageCatalog
