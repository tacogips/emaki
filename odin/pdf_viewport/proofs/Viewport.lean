/-
  Emaki/Viewport.lean: arithmetic model of the page window, retention pruning,
  page navigation, zoom/raster integer bounds and exact-arithmetic scroll
  clamping of `odin/pdf_viewport`.

  Scope: Nat/Int models of the integer and ordered-real behaviour. This file
  does NOT establish IEEE binary32 behaviour, heightmap representation, memory
  safety or equivalence with the Odin source. No sorry, admit or axiom.
-/

namespace Emaki.Viewport

/-- Largest u32. -/
def M : Nat := 4294967295

def satSub (a b : Nat) : Nat := a - b
def satAdd (a b : Nat) : Nat := min M (a + b)

/-! ## Zoom -/

def clampZoom (p : Nat) : Nat := max 25 (min 400 p)

theorem clampZoom_bounds (p : Nat) : 25 ≤ clampZoom p ∧ clampZoom p ≤ 400 := by
  unfold clampZoom; omega

theorem clampZoom_idem (p : Nat) : clampZoom (clampZoom p) = clampZoom p := by
  unfold clampZoom; omega

/-! ## Keep window: prefix extrema invariant -/

/-- One scan step: track the minimum and maximum of indices capped at `m`. -/
def step (m : Nat) (p : Nat × Nat) (x : Nat) : Nat × Nat :=
  (min p.1 (min m x), max p.2 (min m x))

def extrema (m v : Nat) (vs : List Nat) : Nat × Nat :=
  vs.foldl (step m) (min m v, min m v)

theorem fold_lo (m : Nat) : ∀ (l : List Nat) (p : Nat × Nat),
    (l.foldl (step m) p).1 ≤ p.1 ∧ ∀ x ∈ l, (l.foldl (step m) p).1 ≤ min m x := by
  intro l
  induction l with
  | nil => intro p; simp
  | cons y ys ih =>
    intro p
    have h := ih (step m p y)
    have e1 : (step m p y).1 = min p.1 (min m y) := rfl
    have h1 := h.1
    simp only [List.foldl_cons]
    refine ⟨by omega, ?_⟩
    intro x hx
    rcases List.mem_cons.mp hx with hxy | hxs
    · subst hxy; omega
    · exact h.2 x hxs

theorem fold_hi (m : Nat) : ∀ (l : List Nat) (p : Nat × Nat),
    p.2 ≤ (l.foldl (step m) p).2 ∧ ∀ x ∈ l, min m x ≤ (l.foldl (step m) p).2 := by
  intro l
  induction l with
  | nil => intro p; simp
  | cons y ys ih =>
    intro p
    have h := ih (step m p y)
    have e2 : (step m p y).2 = max p.2 (min m y) := rfl
    have h1 := h.1
    simp only [List.foldl_cons]
    refine ⟨by omega, ?_⟩
    intro x hx
    rcases List.mem_cons.mp hx with hxy | hxs
    · subst hxy; omega
    · exact h.2 x hxs

theorem fold_hi_le (m : Nat) : ∀ (l : List Nat) (p : Nat × Nat),
    p.2 ≤ m → (l.foldl (step m) p).2 ≤ m := by
  intro l
  induction l with
  | nil => intro p hp; simpa using hp
  | cons y ys ih =>
    intro p hp
    simp only [List.foldl_cons]
    apply ih
    show max p.2 (min m y) ≤ m
    omega

/-- Tightness: the minimum is attained by some capped element (or is the seed). -/
theorem fold_lo_attained (m : Nat) : ∀ (l : List Nat) (p : Nat × Nat),
    (l.foldl (step m) p).1 = p.1 ∨ ∃ x ∈ l, (l.foldl (step m) p).1 = min m x := by
  intro l
  induction l with
  | nil => intro p; simp
  | cons y ys ih =>
    intro p
    simp only [List.foldl_cons]
    have e1 : (step m p y).1 = min p.1 (min m y) := rfl
    rcases ih (step m p y) with h | ⟨x, hx, h⟩
    · by_cases hle : p.1 ≤ min m y
      · left; omega
      · right; exact ⟨y, by simp, by omega⟩
    · right; exact ⟨x, List.mem_cons_of_mem _ hx, h⟩

/-- Tightness: the maximum is attained by some capped element (or is the seed). -/
theorem fold_hi_attained (m : Nat) : ∀ (l : List Nat) (p : Nat × Nat),
    (l.foldl (step m) p).2 = p.2 ∨ ∃ x ∈ l, (l.foldl (step m) p).2 = min m x := by
  intro l
  induction l with
  | nil => intro p; simp
  | cons y ys ih =>
    intro p
    simp only [List.foldl_cons]
    have e1 : (step m p y).2 = max p.2 (min m y) := rfl
    rcases ih (step m p y) with h | ⟨x, hx, h⟩
    · by_cases hle : min m y ≤ p.2
      · left; omega
      · right; exact ⟨y, by simp, by omega⟩
    · right; exact ⟨x, List.mem_cons_of_mem _ hx, h⟩

theorem extrema_spec (m v : Nat) (vs : List Nat) :
    (∀ x ∈ v :: vs, (extrema m v vs).1 ≤ min m x ∧ min m x ≤ (extrema m v vs).2) ∧
    (extrema m v vs).2 ≤ m ∧ (extrema m v vs).1 ≤ (extrema m v vs).2 := by
  have hl := fold_lo m vs (min m v, min m v)
  have hh := fold_hi m vs (min m v, min m v)
  have hm := fold_hi_le m vs (min m v, min m v) (by show min m v ≤ m; omega)
  unfold extrema
  refine ⟨?_, hm, ?_⟩
  · intro x hx
    rcases List.mem_cons.mp hx with hxv | hxs
    · subst hxv
      have a := hl.1
      have b := hh.1
      simp only at a b
      omega
    · exact ⟨hl.2 x hxs, hh.2 x hxs⟩
  · have a := hl.1
    have b := hh.1
    simp only at a b
    omega

def keepWindow (vis : List Nat) (n : Nat) : Option (Nat × Nat) :=
  match vis with
  | [] => none
  | v :: vs =>
    if n = 0 then none
    else some (satSub (extrema (n - 1) v vs).1 1, min (n - 1) (satAdd (extrema (n - 1) v vs).2 1))

theorem keepWindow_none_iff (vis : List Nat) (n : Nat) :
    keepWindow vis n = none ↔ vis = [] ∨ n = 0 := by
  cases vis with
  | nil => simp [keepWindow]
  | cons v vs => by_cases h : n = 0 <;> simp [keepWindow, h]

/-- Present windows are ordered, end below `n`, cover every capped visible page
and each valid immediate neighbour (gaps are included). -/
theorem keepWindow_spec (vis : List Nat) (n s e : Nat) (hn32 : n ≤ M)
    (h : keepWindow vis n = some (s, e)) :
    0 < n ∧ s ≤ e ∧ e < n ∧
    ∀ x ∈ vis, s ≤ min (n - 1) x - 1 ∧ min (n - 1) x ≤ e ∧
      (min (n - 1) x + 1 ≤ n - 1 → min (n - 1) x + 1 ≤ e) := by
  cases vis with
  | nil => simp [keepWindow] at h
  | cons v vs =>
    by_cases hn : n = 0
    · simp [keepWindow, hn] at h
    · simp only [keepWindow, ite_eq_right hn] at h
      obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Option.some.inj h)
      obtain ⟨hall, hmax, hord⟩ := extrema_spec (n - 1) v vs
      have hv := hall v (by simp)
      unfold satSub satAdd
      refine ⟨by omega, by omega, by omega, ?_⟩
      intro x hx
      have hx' := hall x hx
      refine ⟨by omega, by omega, by omega⟩

/-- Tightness: both ends are attained by some visible page, so the window is the
clipped one-page expansion of the capped extrema. -/
theorem keepWindow_tight (vis : List Nat) (n s e : Nat)
    (h : keepWindow vis n = some (s, e)) :
    (∃ x ∈ vis, s = satSub (min (n - 1) x) 1) ∧
    (∃ x ∈ vis, e = min (n - 1) (satAdd (min (n - 1) x) 1)) := by
  cases vis with
  | nil => simp [keepWindow] at h
  | cons v vs =>
    by_cases hn : n = 0
    · simp [keepWindow, hn] at h
    · simp only [keepWindow, ite_eq_right hn] at h
      obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Option.some.inj h)
      constructor
      · rcases fold_lo_attained (n - 1) vs (min (n - 1) v, min (n - 1) v) with h1 | ⟨x, hx, h1⟩
        · exact ⟨v, by simp, by unfold extrema; rw [h1]⟩
        · exact ⟨x, List.mem_cons_of_mem _ hx, by unfold extrema; rw [h1]⟩
      · rcases fold_hi_attained (n - 1) vs (min (n - 1) v, min (n - 1) v) with h1 | ⟨x, hx, h1⟩
        · exact ⟨v, by simp, by unfold extrema; rw [h1]⟩
        · exact ⟨x, List.mem_cons_of_mem _ hx, by unfold extrema; rw [h1]⟩

/-! ## Retention window and pruning -/

def retainWindow (k : Nat × Nat) : Nat × Nat := (satSub k.1 2, satAdd k.2 2)

/-- Retained iff inside the inclusive widened window. -/
def retained (page : Nat) (k : Nat × Nat) : Prop :=
  satSub k.1 2 ≤ page ∧ page ≤ satAdd k.2 2

def prune (page : Nat) (keep : Option (Nat × Nat)) : Bool :=
  match keep with
  | none => true
  | some k => decide (page < satSub k.1 2 ∨ satAdd k.2 2 < page)

theorem prune_none (page : Nat) : prune page none = true := rfl

theorem prune_iff (page : Nat) (keep : Option (Nat × Nat)) :
    prune page keep = true ↔ (keep = none ∨ ∃ k, keep = some k ∧ ¬ retained page k) := by
  cases keep with
  | none => simp [prune]
  | some k =>
    simp [prune, retained]
    omega

/-- Saturation: widened endpoints stay within u32. -/
theorem retain_bounds (k : Nat × Nat) :
    (retainWindow k).1 ≤ k.1 ∧ (retainWindow k).2 ≤ M := by
  unfold retainWindow satSub satAdd M; omega

/-- Ordered windows are contained in their retention (no document cap needed). -/
theorem retain_contains (k : Nat × Nat) (page : Nat)
    (h1 : k.1 ≤ page) (h2 : page ≤ k.2) (hM : k.2 ≤ M) : retained page k := by
  unfold retained satSub satAdd M at *; omega

/-- Stable filtering by a predicate. -/
def keepIf (p : Nat → Bool) : List Nat → List Nat
  | [] => []
  | x :: xs => if p x then x :: keepIf p xs else keepIf p xs

theorem mem_keepIf (p : Nat → Bool) : ∀ (l : List Nat) (a : Nat),
    a ∈ keepIf p l ↔ a ∈ l ∧ p a = true := by
  intro l
  induction l with
  | nil => intro a; simp [keepIf]
  | cons y ys ih =>
    intro a
    by_cases ha : a = y
    · subst a
      by_cases hp : p y = true <;> simp [keepIf, hp, ih]
    · by_cases hp : p y = true <;> simp [keepIf, hp, ih, ha]

/-- Each key occurrence lands in exactly one of the two outputs. -/
theorem keepIf_partition (p : Nat → Bool) : ∀ (l : List Nat),
    (keepIf p l).length + (keepIf (fun x => !p x) l).length = l.length := by
  intro l
  induction l with
  | nil => rfl
  | cons y ys ih =>
    by_cases hp : p y = true
    · simp [keepIf, hp]; omega
    · simp [keepIf, hp]; omega

/-- Ascending order is preserved by filtering. -/
theorem keepIf_sorted (p : Nat → Bool) : ∀ (l : List Nat),
    List.Pairwise (· < ·) l → List.Pairwise (· < ·) (keepIf p l) := by
  intro l
  induction l with
  | nil => intro _; simp [keepIf]
  | cons y ys ih =>
    intro h
    have h' := List.pairwise_cons.mp h
    by_cases hp : p y = true
    · simp only [keepIf, hp, ite_true]
      refine List.pairwise_cons.mpr ⟨?_, ih h'.2⟩
      intro a ha
      exact h'.1 a ((mem_keepIf p ys a).mp ha).1
    · simp only [keepIf, hp]
      exact ih h'.2

/-! ## Page navigation -/

def keyPageUp (page : Nat) : Option Nat :=
  if 0 < page then some (page - 1) else none

def keyPageDown (page n : Nat) : Option Nat :=
  if page < M ∧ page + 1 < n then some (page + 1) else none

theorem keyPageUp_some (page t : Nat) :
    keyPageUp page = some t ↔ 0 < page ∧ t = page - 1 := by
  unfold keyPageUp
  by_cases h : 0 < page
  · simp only [ite_eq_left h]
    constructor
    · intro e; have := Option.some.inj e; omega
    · intro e; rw [e.2]
  · simp only [ite_eq_right h]
    constructor
    · intro e; exact absurd e (by simp)
    · intro e; exact absurd e.1 h

theorem keyPageDown_some (page n t : Nat) :
    keyPageDown page n = some t ↔ (page < M ∧ page + 1 < n) ∧ t = page + 1 := by
  unfold keyPageDown
  by_cases h : page < M ∧ page + 1 < n
  · simp only [ite_eq_left h]
    constructor
    · intro e; have := Option.some.inj e; exact ⟨h, by omega⟩
    · intro e; rw [e.2]
  · simp only [ite_eq_right h]
    constructor
    · intro e; exact absurd e (by simp)
    · intro e; exact absurd e.1 h

/-- Targets stay in range: pagedown always, pageup when the start page is valid. -/
theorem keyPageDown_lt (page n t : Nat) (h : keyPageDown page n = some t) : t < n ∧ t ≤ M := by
  have := (keyPageDown_some page n t).mp h
  unfold M at *; omega

theorem keyPageUp_lt (page n t : Nat) (hp : page < n) (h : keyPageUp page = some t) : t < n := by
  have := (keyPageUp_some page t).mp h
  omega

/-! ## Retina integer result -/

theorem retina_range (lod cap : Nat) (hl : lod ≤ 4096) (hc1 : 1 ≤ cap) (hc2 : cap ≤ 4096) :
    1 ≤ max 1 (min lod cap) ∧ max 1 (min lod cap) ≤ 4096 := by
  omega

/-! ## Exact-arithmetic scroll limits (ordered reals modelled by Int) -/

def high (startEnd v low : Int) : Int := max (startEnd - v) low

theorem high_ge_low (s v low : Int) : low ≤ high s v low := by
  unfold high; omega

def scrolled (y d low hi : Int) : Int :=
  if 0 < d then max (y - d) low else max (min (y - d) hi) y

/-- Scrolling down (d ≤ 0) never moves backwards. -/
theorem scrolled_down_monotone (y d low hi : Int) (h : d ≤ 0) : y ≤ scrolled y d low hi := by
  unfold scrolled; split <;> omega

/-- Scrolling down stays at or below the larger of the start and `hi`. -/
theorem scrolled_down_bound (y d low hi : Int) (h : d ≤ 0) :
    scrolled y d low hi ≤ max y hi := by
  unfold scrolled; split <;> omega

/-- From inside [low, hi], any wheel delta stays inside [low, hi]. -/
theorem scrolled_inside (y d low hi : Int) (h1 : low ≤ y) (h2 : y ≤ hi) :
    low ≤ scrolled y d low hi ∧ scrolled y d low hi ≤ hi := by
  unfold scrolled; split <;> omega

/-- Upward scrolling never goes below `low` and never increases past `max y low`. -/
theorem scrolled_up_bound (y d low hi : Int) (h : 0 < d) :
    low ≤ scrolled y d low hi ∧ scrolled y d low hi ≤ max y low := by
  unfold scrolled; split <;> omega

/-! ## Horizontal clamp (limit `L` is `max ((page - viewport) / 2) 0`) -/

def clampX (x L : Int) : Int := if L = 0 then 0 else max (-L) (min L x)

theorem clampX_bounds (x L : Int) (h : 0 ≤ L) : -L ≤ clampX x L ∧ clampX x L ≤ L := by
  unfold clampX; split <;> omega

theorem clampX_inside (x L : Int) (h : -L ≤ x ∧ x ≤ L) : clampX x L = x ∨ L = 0 := by
  unfold clampX; split <;> omega

def limitX (pw vw : Int) : Int := max ((pw - vw) / 2) 0

theorem limitX_fit (pw vw : Int) (h : pw ≤ vw) : limitX pw vw = 0 := by
  unfold limitX; omega

theorem limitX_nonneg (pw vw : Int) : 0 ≤ limitX pw vw := by
  unfold limitX; omega

/-- A page that fits is centred inside the view with no scroll offset. -/
theorem fit_centered (x vx vw w : Int) (h : w ≤ vw) :
    vx ≤ vx + (vw - w) / 2 - clampX x (limitX w vw) ∧
    vx + (vw - w) / 2 - clampX x (limitX w vw) + w ≤ vx + vw := by
  have hz : limitX w vw = 0 := limitX_fit w vw h
  rw [hz]
  unfold clampX
  simp only [ite_true]
  omega

/-- A page wider than the view, clamped: with both sides scaled by 2 (avoiding
odd-parity division), the page covers the view. `c2` is twice the clamped
offset, bounded by the doubled limit `w - vw`. -/
theorem overflow_covers (vx vw w c2 : Int) (hc : -(w - vw) ≤ c2 ∧ c2 ≤ w - vw) :
    let left2 := 2 * vx + (vw - w) - c2
    left2 ≤ 2 * vx ∧ 2 * vx + 2 * vw ≤ left2 + 2 * w := by
  intro left2
  obtain ⟨h1, h2⟩ := hc
  constructor <;> omega

end Emaki.Viewport
