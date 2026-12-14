/-
  Verified.lean: mathematical contract of the Hop label generator and reducer
  (odin/hop/labels.odin, odin/hop/session.odin).

  Scope. Theorems here are about functions on `Nat` and `List Nat`. They do NOT
  cover native `uint` arithmetic, UTF-8 validation of the key string, target
  enumeration over text, freshness, allocation, or GPU behavior. Those are checked
  by the Odin tests (independent rank decoding for every count 0..4096 at radix 2
  and the default radix, Unicode/byte round trips, failing allocators, Quint replay
  and Metal readback). No `sorry`, no `admit`, no added axioms; core Lean only.

  Model.
    enc k d i   the d-digit base-k code of rank i, most significant digit first,
                padded with digit zero (Odin `label_encode`).
    depth k n   the least d >= 1 with n <= k^d, computed by repeated division of
                n - 1 (Odin `label_depth`).
    step / run  the interval narrowing of `session.odin: narrow`, as a function of
                (consumed digits `used`, numeric prefix `pre`): the live rank
                interval is [pre * k^(d-used), min n ((pre+1) * k^(d-used))), a
                digit j < k extends the prefix to pre*k + j, and the step misses
                when the new interval starts at or beyond n.

  Round 2 adds (see the last sections): `interval_equiv` / `prefix_interval` (the
  O(1) interval equals the exact rank-ordered set of codes with the typed prefix, with
  suffixes of length d-u: `suffix_of`), `run_some` (what the reducer accepts),
  `jump_sound` / `jump_in_bounds` (a completed jump is a rank below n whose code is
  the typed keys, so it indexes the target vector in bounds), `missing_prefix`
  (no rank with the prefix => the reducer misses), and `alpha_labels_*` /
  `typed_label_selects` (injective alphabets and arbitrary target vectors).
-/

namespace Hop

/-! ### Code generation -/

def enc (k : Nat) : Nat → Nat → List Nat
  | 0, _ => []
  | d + 1, i => enc k d (i / k) ++ [i % k]

def dec (k : Nat) (ds : List Nat) : Nat :=
  ds.foldl (fun acc x => acc * k + x) 0

theorem enc_length (k : Nat) : ∀ d i, (enc k d i).length = d := by
  intro d
  induction d with
  | zero => intro i; rfl
  | succ d ih => intro i; simp [enc, ih]

/-- Every digit is a valid key index. -/
theorem enc_lt (k : Nat) (hk : 0 < k) : ∀ d i, ∀ x ∈ enc k d i, x < k := by
  intro d
  induction d with
  | zero => intro i x hx; simp [enc] at hx
  | succ d ih =>
    intro i x hx
    simp only [enc, List.mem_append, List.mem_singleton] at hx
    rcases hx with h | h
    · exact ih _ x h
    · subst h
      exact Nat.mod_lt _ hk

theorem dec_append_one (k : Nat) (ds : List Nat) (x : Nat) :
    dec k (ds ++ [x]) = dec k ds * k + x := by
  simp [dec, List.foldl_append]

/-- Decoding inverts encoding on every rank below k^d. -/
theorem dec_enc (k : Nat) (hk : 0 < k) : ∀ d i, i < k ^ d → dec k (enc k d i) = i := by
  intro d
  induction d with
  | zero =>
    intro i hi
    have h0 : i = 0 := by simpa using hi
    subst h0
    simp [enc, dec]
  | succ d ih =>
    intro i hi
    have h1 : i / k < k ^ d := by
      rw [Nat.div_lt_iff_lt_mul hk]
      simpa [Nat.pow_succ] using hi
    simp only [enc, dec_append_one]
    rw [ih _ h1]
    have h2 := Nat.div_add_mod i k
    rw [Nat.mul_comm] at h2
    exact h2

/-- Uniqueness: distinct ranks below k^d have distinct codes. -/
theorem enc_inj (k : Nat) (hk : 0 < k) (d i j : Nat) (hi : i < k ^ d) (hj : j < k ^ d)
    (h : enc k d i = enc k d j) : i = j := by
  have a := dec_enc k hk d i hi
  have b := dec_enc k hk d j hj
  rw [h] at a
  omega

/-! ### Prefix freedom -/

def Pre (a b : List Nat) : Prop := ∃ t, a ++ t = b

/-- A prefix of equal length is the whole list. -/
theorem pre_eq_of_length (a b : List Nat) (h : Pre a b) (hl : a.length = b.length) : a = b := by
  obtain ⟨t, ht⟩ := h
  subst ht
  cases t with
  | nil => simp
  | cons x xs =>
    have h2 : (a ++ x :: xs).length = a.length + (xs.length + 1) := by simp
    omega

/-- Equal widths turn any prefix relation into equality, so a code is never a
    prefix of another code (in either direction) unless the ranks are equal. -/
theorem prefix_free (k : Nat) (hk : 0 < k) (d i j : Nat) (hi : i < k ^ d) (hj : j < k ^ d)
    (hp : Pre (enc k d i) (enc k d j)) : i = j := by
  have h := pre_eq_of_length _ _ hp (by rw [enc_length, enc_length])
  exact enc_inj k hk d i j hi hj h

theorem no_proper_prefix (k : Nat) (hk : 0 < k) (d i j : Nat) (hi : i < k ^ d) (hj : j < k ^ d)
    (hne : i ≠ j) : ¬ Pre (enc k d i) (enc k d j) :=
  fun hp => hne (prefix_free k hk d i j hi hj hp)

/-- The generated list: exactly n entries in rank order; none for n = 0. -/
def labelsList (k d n : Nat) : List (List Nat) := (List.range n).map (enc k d)

theorem labelsList_length (k d n : Nat) : (labelsList k d n).length = n := by
  simp [labelsList]

theorem labelsList_zero (k d : Nat) : labelsList k d 0 = [] := by
  simp [labelsList]

/-! ### Depth -/

def depthLoop (k : Nat) (hk : 2 ≤ k) (m : Nat) : Nat :=
  if h : k ≤ m then 1 + depthLoop k hk (m / k) else 1
termination_by m
decreasing_by exact Nat.div_lt_self (by omega) (by omega)

/-- Odin `label_depth` for n >= 1: the loop on n - 1. -/
def depth (k : Nat) (hk : 2 ≤ k) (n : Nat) : Nat := depthLoop k hk (n - 1)

theorem loop_pos (k : Nat) (hk : 2 ≤ k) (m : Nat) : 1 ≤ depthLoop k hk m := by
  by_cases h : k ≤ m
  · have e : depthLoop k hk m = 1 + depthLoop k hk (m / k) := by
      rw [depthLoop]; simp [h]
    omega
  · have e : depthLoop k hk m = 1 := by
      rw [depthLoop]; simp [h]
    omega

theorem loop_cap (k : Nat) (hk : 2 ≤ k) : ∀ m, m < k ^ depthLoop k hk m := by
  intro m
  induction m using Nat.strongRecOn with
  | _ m ih =>
    by_cases h : k ≤ m
    · have e : depthLoop k hk m = 1 + depthLoop k hk (m / k) := by
        rw [depthLoop]; simp [h]
      have h1 : m / k < m := Nat.div_lt_self (by omega) (by omega)
      have h2 := ih (m / k) h1
      have h3 : m < k ^ depthLoop k hk (m / k) * k :=
        (Nat.div_lt_iff_lt_mul (by omega)).mp h2
      rw [e, Nat.pow_add, Nat.pow_one, Nat.mul_comm]
      exact h3
    · have e : depthLoop k hk m = 1 := by
        rw [depthLoop]; simp [h]
      rw [e, Nat.pow_one]
      omega

theorem loop_min (k : Nat) (hk : 2 ≤ k) :
    ∀ m e, 1 ≤ e → m < k ^ e → depthLoop k hk m ≤ e := by
  intro m
  induction m using Nat.strongRecOn with
  | _ m ih =>
    intro e he hm
    by_cases h : k ≤ m
    · have eq : depthLoop k hk m = 1 + depthLoop k hk (m / k) := by
        rw [depthLoop]; simp [h]
      have h1 : m / k < m := Nat.div_lt_self (by omega) (by omega)
      have hk0 : 0 < k := by omega
      obtain ⟨e', rfl⟩ : ∃ e', e = e' + 1 := ⟨e - 1, by omega⟩
      have h2 : m / k < k ^ e' := by
        rw [Nat.div_lt_iff_lt_mul hk0]
        simpa [Nat.pow_succ] using hm
      cases e' with
      | zero =>
        have h3 : m < k := by simpa using hm
        omega
      | succ e'' =>
        have h4 := ih (m / k) h1 (e'' + 1) (by omega) h2
        omega
    · have eq : depthLoop k hk m = 1 := by
        rw [depthLoop]; simp [h]
      omega

theorem depth_pos (k : Nat) (hk : 2 ≤ k) (n : Nat) : 1 ≤ depth k hk n :=
  loop_pos k hk (n - 1)

/-- Capacity: k^depth covers every count n >= 1. -/
theorem depth_capacity (k : Nat) (hk : 2 ≤ k) (n : Nat) (h1 : 1 ≤ n) :
    n ≤ k ^ depth k hk n := by
  have h := loop_cap k hk (n - 1)
  unfold depth
  omega

/-- Minimality: no shallower depth e >= 1 can hold n labels. -/
theorem depth_min (k : Nat) (hk : 2 ≤ k) (n e : Nat) (he : 1 ≤ e) (h1 : 1 ≤ n)
    (hn : n ≤ k ^ e) : depth k hk n ≤ e :=
  loop_min k hk (n - 1) e he (by omega)

/-- The singleton count needs exactly one key. -/
theorem depth_one (k : Nat) (hk : 2 ≤ k) : depth k hk 1 = 1 := by
  have h1 : depth k hk 1 ≤ 1 :=
    depth_min k hk 1 1 (by omega) (by omega) (by rw [Nat.pow_one]; omega)
  have h2 := depth_pos k hk 1
  omega

/-- At the smallest radix, 4096 labels need at most 12 keys. -/
theorem depth_le_twelve (k : Nat) (hk : 2 ≤ k) (n : Nat) (h1 : 1 ≤ n) (hn : n ≤ 4096) :
    depth k hk n ≤ 12 := by
  apply depth_min k hk n 12 (by omega) h1
  have h2 : 2 ^ 12 ≤ k ^ 12 := Nat.pow_le_pow_left hk 12
  have h3 : (2 : Nat) ^ 12 = 4096 := by decide
  omega

/-- With sixteen or more keys (the default alphabet has 26), at most 3 keys. -/
theorem depth_le_three (k : Nat) (hk : 2 ≤ k) (hk16 : 16 ≤ k) (n : Nat) (h1 : 1 ≤ n)
    (hn : n ≤ 4096) : depth k hk n ≤ 3 := by
  apply depth_min k hk n 3 (by omega) h1
  have h2 : 16 ^ 3 ≤ k ^ 3 := Nat.pow_le_pow_left hk16 3
  have h3 : (16 : Nat) ^ 3 = 4096 := by decide
  omega

/-! ### Reducer: narrowing and traversal -/

/-- One narrowing step (session.odin `narrow`). `none` is a miss. -/
def step (k d n used pre j : Nat) : Option (Nat × Nat) :=
  if j < k ∧ used < d ∧ (pre * k + j) * k ^ (d - used - 1) < n then
    some (used + 1, pre * k + j)
  else none

/-- A digit outside the alphabet always misses. -/
theorem step_invalid_digit (k d n u p j : Nat) (hj : k ≤ j) : step k d n u p j = none := by
  unfold step
  rw [ite_eq_right]
  intro h
  exact absurd h.1 (Nat.not_lt.mpr hj)

def run (k d n : Nat) : Nat × Nat → List Nat → Option (Nat × Nat)
  | s, [] => some s
  | s, j :: js =>
    match step k d n s.1 s.2 j with
    | none => none
    | some s' => run k d n s' js

theorem div_step (r k w : Nat) : r / k ^ (w + 1) * k + r / k ^ w % k = r / k ^ w := by
  have h : r / k ^ (w + 1) = r / k ^ w / k := by
    rw [Nat.pow_succ, Nat.div_div_eq_div_mul]
  rw [h]
  have h2 := Nat.div_add_mod (r / k ^ w) k
  rw [Nat.mul_comm] at h2
  exact h2

/-- The leading digit of a (w+1)-digit code is the digit at weight k^w. -/
theorem enc_front (k : Nat) : ∀ w x, enc k (w + 1) x = (x / k ^ w % k) :: enc k w x := by
  intro w
  induction w with
  | zero => intro x; simp [enc]
  | succ w ih =>
    intro x
    have e1 : enc k (w + 1 + 1) x = enc k (w + 1) (x / k) ++ [x % k] := rfl
    have e2 : enc k (w + 1) x = enc k w (x / k) ++ [x % k] := rfl
    have e3 : x / k / k ^ w = x / k ^ (w + 1) := by
      rw [Nat.div_div_eq_div_mul, Nat.pow_succ, Nat.mul_comm]
    rw [e1, ih (x / k), e2, e3]
    simp

/-- Typing the last w digits of rank r from a state whose prefix is r / k^w reaches
    the completed state (d, r) without ever missing. -/
theorem run_enc (k d n r : Nat) (hk : 0 < k) (hr : r < n) :
    ∀ w u p, u + w = d → p = r / k ^ w → run k d n (u, p) (enc k w r) = some (d, r) := by
  intro w
  induction w with
  | zero =>
    intro u p hu hp
    have hu' : u = d := by omega
    have hp' : p = r := by simpa using hp
    subst hu'
    subst hp'
    simp [enc, run]
  | succ w ih =>
    intro u p hu hp
    have hud : u < d := by omega
    have hj : r / k ^ w % k < k := Nat.mod_lt _ hk
    have e : p * k + r / k ^ w % k = r / k ^ w := by
      rw [hp]
      exact div_step r k w
    have e2 : d - u - 1 = w := by omega
    have hlt : (p * k + r / k ^ w % k) * k ^ (d - u - 1) < n := by
      rw [e, e2]
      exact Nat.lt_of_le_of_lt (Nat.div_mul_le_self r (k ^ w)) hr
    have hc : r / k ^ w % k < k ∧ u < d ∧ (p * k + r / k ^ w % k) * k ^ (d - u - 1) < n :=
      ⟨hj, hud, hlt⟩
    have hstep : step k d n u p (r / k ^ w % k) = some (u + 1, r / k ^ w) := by
      unfold step
      rw [ite_eq_left hc, e]
    rw [enc_front]
    simp only [run, hstep]
    exact ih (u + 1) (r / k ^ w) (by omega) rfl

/-- Reachability: from the initial state every rank r < n <= k^d is reached by typing
    its own code, ends in state (d, r) (a jump to target r), and never misses. -/
theorem reach (k d n r : Nat) (hk : 0 < k) (hn : n ≤ k ^ d) (hr : r < n) :
    run k d n (0, 0) (enc k d r) = some (d, r) := by
  apply run_enc k d n r hk hr d 0 0 (by omega)
  symm
  exact Nat.div_eq_of_lt (Nat.lt_of_lt_of_le hr hn)

/-! ### Every supported count -/

/-- For every count 1 <= n <= 4096 and every radix k >= 2: capacity, the depth
    bound, uniqueness, prefix freedom and reachability of all n labels. -/
theorem supported (k : Nat) (hk : 2 ≤ k) (n : Nat) (h1 : 1 ≤ n) (hn : n ≤ 4096) :
    n ≤ k ^ depth k hk n ∧ depth k hk n ≤ 12 ∧ 1 ≤ depth k hk n ∧
    (∀ i j, i < n → j < n →
      enc k (depth k hk n) i = enc k (depth k hk n) j → i = j) ∧
    (∀ i j, i < n → j < n → i ≠ j →
      ¬ Pre (enc k (depth k hk n) i) (enc k (depth k hk n) j)) ∧
    (∀ r, r < n →
      run k (depth k hk n) n (0, 0) (enc k (depth k hk n) r) = some (depth k hk n, r)) := by
  have hcap := depth_capacity k hk n h1
  have hk0 : 0 < k := by omega
  refine ⟨hcap, depth_le_twelve k hk n h1 hn, depth_pos k hk n, ?_, ?_, ?_⟩
  · intro i j hi hj h
    exact enc_inj k hk0 _ i j (Nat.lt_of_lt_of_le hi hcap) (Nat.lt_of_lt_of_le hj hcap) h
  · intro i j hi hj hne hp
    exact hne (prefix_free k hk0 _ i j (Nat.lt_of_lt_of_le hi hcap)
      (Nat.lt_of_lt_of_le hj hcap) hp)
  · intro r hr
    exact reach k _ n r hk0 hcap hr

/-! ### Round 2: digits, interval equivalence, converse soundness, missing prefixes -/

theorem kpow_pos (k : Nat) (hk : 0 < k) : ∀ e, 0 < k ^ e := by
  intro e
  induction e with
  | zero => simp
  | succ e ih =>
    rw [Nat.pow_succ]
    exact Nat.mul_pos ih hk

theorem snoc_exists : ∀ (ds : List Nat), ds ≠ [] → ∃ L b, ds = L ++ [b] := by
  intro ds
  induction ds with
  | nil => intro h; exact absurd rfl h
  | cons x xs ih =>
    intro _
    cases xs with
    | nil => exact ⟨[], x, rfl⟩
    | cons y ys =>
      obtain ⟨L, b, h⟩ := ih (by simp)
      exact ⟨x :: L, b, by simp [h]⟩

/-- A digit string over the alphabet decodes below k^length. -/
theorem dec_lt (k : Nat) (_hk : 0 < k) :
    ∀ u (p : List Nat), p.length = u → (∀ x ∈ p, x < k) → dec k p < k ^ u := by
  intro u
  induction u with
  | zero =>
    intro p hl _
    cases p with
    | nil => simp [dec]
    | cons x xs => simp at hl
  | succ u ih =>
    intro p hl hx
    obtain ⟨L, b, rfl⟩ := snoc_exists p (by intro h; subst h; simp at hl)
    have hL : L.length = u := by simp at hl; omega
    have hb : b < k := hx b (by simp)
    have hLx : ∀ x ∈ L, x < k := fun x h => hx x (by simp [h])
    have h1 := ih L hL hLx
    rw [dec_append_one, Nat.pow_succ]
    have h2 : dec k L * k + k ≤ k ^ u * k := by
      have h3 := Nat.mul_le_mul_right k (Nat.succ_le_of_lt h1)
      rw [Nat.succ_mul] at h3
      exact h3
    first
      | exact Nat.lt_of_lt_of_le (Nat.add_lt_add_left hb _) h2
      | omega

/-- Encoding inverts decoding on digit strings over the alphabet. -/
theorem enc_dec (k : Nat) (hk : 0 < k) :
    ∀ u (p : List Nat), p.length = u → (∀ x ∈ p, x < k) → enc k u (dec k p) = p := by
  intro u
  induction u with
  | zero =>
    intro p hl _
    cases p with
    | nil => rfl
    | cons x xs => simp at hl
  | succ u ih =>
    intro p hl hx
    obtain ⟨L, b, rfl⟩ := snoc_exists p (by intro h; subst h; simp at hl)
    have hL : L.length = u := by simp at hl; omega
    have hb : b < k := hx b (by simp)
    have hLx : ∀ x ∈ L, x < k := fun x h => hx x (by simp [h])
    rw [dec_append_one]
    have e : enc k (u + 1) (dec k L * k + b)
        = enc k u ((dec k L * k + b) / k) ++ [(dec k L * k + b) % k] := rfl
    have d1 : (dec k L * k + b) / k = dec k L := by
      rw [Nat.add_comm, Nat.add_mul_div_right _ _ hk, Nat.div_eq_of_lt hb] <;> simp
    have d2 : (dec k L * k + b) % k = b := by
      rw [Nat.add_comm, Nat.add_mul_mod_self_right, Nat.mod_eq_of_lt hb]
    rw [e, d1, d2, ih L hL hLx]

/-- The first u digits of a (u+w)-digit code encode the quotient by k^w; the last
    w digits are the code of the rank itself. -/
theorem enc_split (k : Nat) : ∀ w u r, enc k (u + w) r = enc k u (r / k ^ w) ++ enc k w r := by
  intro w
  induction w with
  | zero => intro u r; simp [enc]
  | succ w ih =>
    intro u r
    have e1 : enc k (u + (w + 1)) r = enc k (u + w) (r / k) ++ [r % k] := rfl
    have e2 : enc k (w + 1) r = enc k w (r / k) ++ [r % k] := rfl
    have e3 : r / k / k ^ w = r / k ^ (w + 1) := by
      rw [Nat.div_div_eq_div_mul, Nat.pow_succ, Nat.mul_comm]
    rw [e1, ih u (r / k), e2, e3, List.append_assoc]

/-- A typed digit string p of length u is a prefix of the code of rank r exactly when
    it is the code of r / k^w, w = d - u. -/
theorem pre_split (k : Nat) (p : List Nat) (u : Nat) (hlen : p.length = u) (w r : Nat) :
    Pre p (enc k (u + w) r) ↔ p = enc k u (r / k ^ w) := by
  rw [enc_split k w u r]
  constructor
  · rintro ⟨t, ht⟩
    have hl : p.length = (enc k u (r / k ^ w)).length := by
      rw [enc_length]; exact hlen
    exact (List.append_inj ht hl).1
  · intro h
    exact Exists.intro (enc k w r) (by rw [h])

/-- The remaining suffix after a typed prefix is exactly the last w digits of the
    rank's code, so it has length w (nonempty while u < d). -/
theorem suffix_of (k : Nat) (p t : List Nat) (u : Nat) (hlen : p.length = u) (w r : Nat)
    (h : p ++ t = enc k (u + w) r) : t = enc k w r ∧ t.length = w := by
  rw [enc_split k w u r] at h
  have hl : p.length = (enc k u (r / k ^ w)).length := by
    rw [enc_length]; exact hlen
  have h2 := (List.append_inj h hl).2
  exact ⟨h2, by rw [h2, enc_length]⟩

/-- Live set = rank interval. For a typed prefix p of u digits, the ranks whose code
    starts with p are exactly [dec p * k^w, dec p * k^w + k^w), w = d - u. -/
theorem interval_equiv (k : Nat) (hk : 0 < k) (p : List Nat) (hp : ∀ x ∈ p, x < k) (u : Nat)
    (hlen : p.length = u) (w r : Nat) (hr : r < k ^ (u + w)) :
    Pre p (enc k (u + w) r) ↔ dec k p * k ^ w ≤ r ∧ r < dec k p * k ^ w + k ^ w := by
  have hpos := kpow_pos k hk w
  have hq : r / k ^ w < k ^ u := by
    rw [Nat.div_lt_iff_lt_mul hpos]
    rw [Nat.pow_add] at hr
    exact hr
  rw [pre_split k p u hlen w r]
  constructor
  · intro h
    have h2 := congrArg (dec k) h
    rw [dec_enc k hk u (r / k ^ w) hq] at h2
    have e := Nat.div_add_mod r (k ^ w)
    have hm := Nat.mod_lt r hpos
    have e' : r / k ^ w * k ^ w + r % k ^ w = r := by
      rw [Nat.mul_comm]; exact e
    rw [h2]
    refine ⟨Nat.div_mul_le_self r (k ^ w), ?_⟩
    first
      | (have h6 := Nat.add_lt_add_left hm (r / k ^ w * k ^ w)
         rw [e'] at h6
         exact h6)
      | omega
  · rintro ⟨hl, hu⟩
    have hd : dec k p = r / k ^ w := by
      apply Nat.le_antisymm
      · exact (Nat.le_div_iff_mul_le hpos).mpr hl
      · have h5 : r < (dec k p + 1) * k ^ w := by
          rw [Nat.add_mul, Nat.one_mul]; exact hu
        exact Nat.le_of_lt_succ ((Nat.div_lt_iff_lt_mul hpos).mpr h5)
    rw [← hd]
    exact (enc_dec k hk u p hlen hp).symm

/-! #### Reducer exactness -/

def decFrom (k pre : Nat) (ks : List Nat) : Nat := ks.foldl (fun acc x => acc * k + x) pre

theorem step_some (k d n u pre j u' p' : Nat) (h : step k d n u pre j = some (u', p')) :
    j < k ∧ u < d ∧ (pre * k + j) * k ^ (d - u - 1) < n ∧ u' = u + 1 ∧ p' = pre * k + j := by
  unfold step at h
  by_cases hc : j < k ∧ u < d ∧ (pre * k + j) * k ^ (d - u - 1) < n
  · rw [ite_eq_left hc] at h
    injection h with h1
    injection h1 with a b
    exact ⟨hc.1, hc.2.1, hc.2.2, a.symm, b.symm⟩
  · rw [ite_eq_right hc] at h
    cases h

/-- Whatever `run` accepts: the end state is (consumed, decoded prefix), every typed
    digit is in the alphabet, the depth is not exceeded, and a nonempty prefix leaves
    a nonempty rank interval (its first rank is below n). -/
theorem run_some (k d n : Nat) :
    ∀ (ks : List Nat) (u pre : Nat) (s : Nat × Nat), u ≤ d →
      run k d n (u, pre) ks = some s →
      s = (u + ks.length, decFrom k pre ks) ∧ u + ks.length ≤ d ∧ (∀ x ∈ ks, x < k) ∧
        (ks ≠ [] → decFrom k pre ks * k ^ (d - (u + ks.length)) < n) := by
  intro ks
  induction ks with
  | nil =>
    intro u pre s hud h
    have hs : (u, pre) = s := by simpa [run] using h
    subst hs
    refine ⟨by simp [decFrom], by simpa using hud, by simp, ?_⟩
    intro hne
    exact absurd rfl hne
  | cons j js ih =>
    intro u pre s hud h
    cases hs : step k d n u pre j with
    | none => simp [run, hs] at h
    | some s' =>
      obtain ⟨u', p'⟩ := s'
      obtain ⟨hj, hu, hlive, e1, e2⟩ := step_some k d n u pre j u' p' hs
      subst e1
      subst e2
      have h2 : run k d n (u + 1, pre * k + j) js = some s := by
        simpa [run, hs] using h
      obtain ⟨r1, r2, r3, r4⟩ := ih (u + 1) (pre * k + j) s (by omega) h2
      have hl : u + 1 + js.length = u + (js.length + 1) := by omega
      refine ⟨?_, ?_, ?_, ?_⟩
      · rw [r1, hl] <;> rfl
      · show u + (js.length + 1) ≤ d
        omega
      · intro x hx
        rcases List.mem_cons.mp hx with h' | h'
        · rw [h']; exact hj
        · exact r3 x h'
      · intro _
        by_cases hjs : js = []
        · subst hjs
          show (pre * k + j) * k ^ (d - (u + 1)) < n
          have e : d - (u + 1) = d - u - 1 := by omega
          rw [e]
          exact hlive
        · have h7 := r4 hjs
          have e2 : d - (u + (j :: js).length) = d - (u + 1 + js.length) := by
            simp only [List.length_cons]; omega
          rw [e2]
          exact h7

/-- Converse jump soundness: a completed traversal (depth d >= 1) selected a rank below
    n whose code is exactly the typed digits. Hence a jump indexes the original target
    vector in bounds and inherits any bound on its elements. -/
theorem jump_sound (k d n : Nat) (hd : 1 ≤ d) (hk : 0 < k) (keys : List Nat) (r : Nat)
    (h : run k d n (0, 0) keys = some (d, r)) : r < n ∧ keys = enc k d r := by
  obtain ⟨r1, r2, r3, r4⟩ := run_some k d n keys 0 0 (d, r) (Nat.zero_le _) h
  injection r1 with e1 e2
  have hlen : keys.length = d := by omega
  have hne : keys ≠ [] := by
    intro h0
    have h00 : keys.length = 0 := by simp [h0]
    omega
  have hlive := r4 hne
  have e0 : d - (0 + keys.length) = 0 := by omega
  rw [e0, Nat.pow_zero, Nat.mul_one] at hlive
  have hdec := enc_dec k hk keys.length keys rfl r3
  rw [hlen] at hdec
  constructor
  · rw [e2]; exact hlive
  · rw [e2]; exact hdec.symm

theorem jump_in_bounds (k d n : Nat) (hd : 1 ≤ d) (hk : 0 < k) (keys : List Nat) (r : Nat)
    (tgt : Nat → Nat) (bound : Nat) (hb : ∀ i, i < n → tgt i ≤ bound)
    (h : run k d n (0, 0) keys = some (d, r)) : r < n ∧ tgt r ≤ bound :=
  ⟨(jump_sound k d n hd hk keys r h).1, hb r (jump_sound k d n hd hk keys r h).1⟩

/-- Interval equivalence for any prefix the reducer accepts: the live ranks are exactly
    those below n whose code starts with the typed prefix, namely
    [pre * k^(d-u), min n (pre * k^(d-u) + k^(d-u))), in rank order. -/
theorem prefix_interval (k d n : Nat) (hk : 2 ≤ k) (hnk : n ≤ k ^ d)
    (p : List Nat) (u pre : Nat) (h : run k d n (0, 0) p = some (u, pre)) :
    u = p.length ∧ pre = dec k p ∧ u ≤ d ∧ (∀ x ∈ p, x < k) ∧
    ∀ r, r < n → (Pre p (enc k d r) ↔
      pre * k ^ (d - u) ≤ r ∧ r < min n (pre * k ^ (d - u) + k ^ (d - u))) := by
  have hk0 : 0 < k := by omega
  obtain ⟨hs, hle, hdig, _⟩ := run_some k d n p 0 0 (u, pre) (Nat.zero_le _) h
  injection hs with e1 e2
  have e2' : pre = dec k p := e2
  have hu : u = p.length := by omega
  refine ⟨hu, e2', by omega, hdig, ?_⟩
  intro r hr
  have hd : u + (d - u) = d := by omega
  have hr' : r < k ^ (u + (d - u)) := by
    rw [hd]; exact Nat.lt_of_lt_of_le hr hnk
  have hiff := interval_equiv k hk0 p hdig u hu.symm (d - u) r hr'
  rw [hd] at hiff
  rw [hiff, e2']
  constructor
  · rintro ⟨a, b⟩
    exact ⟨a, Nat.lt_min.mpr ⟨hr, b⟩⟩
  · rintro ⟨a, b⟩
    exact ⟨a, (Nat.lt_min.mp b).2⟩

/-- Missing-prefix cancellation: if no rank below n has the typed digits as a prefix
    of its code, the reducer misses. -/
theorem missing_prefix (k d n : Nat) (hk : 0 < k) (hn1 : 1 ≤ n) (hnk : n ≤ k ^ d)
    (keys : List Nat) (hmiss : ∀ r, r < n → ¬ Pre keys (enc k d r)) :
    run k d n (0, 0) keys = none := by
  cases hr : run k d n (0, 0) keys with
  | none => rfl
  | some s =>
    exfalso
    obtain ⟨u, pre⟩ := s
    obtain ⟨hs, hle, hdig, hlive⟩ := run_some k d n keys 0 0 (u, pre) (Nat.zero_le _) hr
    by_cases hne : keys = []
    · subst hne
      exact hmiss 0 hn1 (Exists.intro (enc k d 0) rfl)
    · have hl := hlive hne
      obtain ⟨w, hw⟩ : ∃ w, d = keys.length + w := ⟨d - keys.length, by omega⟩
      have hdw : d - (0 + keys.length) = w := by omega
      rw [hdw] at hl
      have hpos := kpow_pos k hk w
      have hl' : dec k keys * k ^ w < n := hl
      have hlt : dec k keys * k ^ w < k ^ (keys.length + w) := by
        rw [← hw]; exact Nat.lt_of_lt_of_le hl' hnk
      have hiff := interval_equiv k hk keys hdig keys.length rfl w (dec k keys * k ^ w) hlt
      have hP : Pre keys (enc k (keys.length + w) (dec k keys * k ^ w)) := by
        apply hiff.mpr
        refine ⟨Nat.le_refl _, ?_⟩
        first
          | exact Nat.lt_add_of_pos_right hpos
          | omega
      rw [← hw] at hP
      exact hmiss _ hl' hP

/-! #### Arbitrary injective alphabets and target vectors -/

def PreG {α : Type} (a b : List α) : Prop := ∃ t, a ++ t = b

theorem preG_eq_of_length {α : Type} (a b : List α) (h : PreG a b) (hl : a.length = b.length) :
    a = b := by
  obtain ⟨t, ht⟩ := h
  subst ht
  cases t with
  | nil => simp
  | cons x xs =>
    have h2 : (a ++ x :: xs).length = a.length + (xs.length + 1) := by simp
    omega

theorem map_inj_on {α : Type} (k : Nat) (alpha : Nat → α)
    (hinj : ∀ a b, a < k → b < k → alpha a = alpha b → a = b) :
    ∀ (l1 l2 : List Nat), (∀ x ∈ l1, x < k) → (∀ x ∈ l2, x < k) →
      l1.map alpha = l2.map alpha → l1 = l2 := by
  intro l1
  induction l1 with
  | nil =>
    intro l2 _ _ h
    cases l2 with
    | nil => rfl
    | cons y ys => simp at h
  | cons x xs ih =>
    intro l2 h1 h2 h
    cases l2 with
    | nil => simp at h
    | cons y ys =>
      simp only [List.map_cons, List.cons.injEq] at h
      have hx : x = y := hinj x y (h1 x (by simp)) (h2 y (by simp)) h.1
      have hr : xs = ys :=
        ih ys (fun z hz => h1 z (by simp [hz])) (fun z hz => h2 z (by simp [hz])) h.2
      subst hx
      subst hr
      rfl

/-- With any alphabet injective on [0, k): displayed labels are unique and no label is a
    prefix of another (equal widths). -/
theorem alpha_labels_unique {α : Type} (k : Nat) (hk : 0 < k) (alpha : Nat → α)
    (hinj : ∀ a b, a < k → b < k → alpha a = alpha b → a = b) (d i j : Nat)
    (hi : i < k ^ d) (hj : j < k ^ d)
    (h : (enc k d i).map alpha = (enc k d j).map alpha) : i = j :=
  enc_inj k hk d i j hi hj
    (map_inj_on k alpha hinj _ _ (enc_lt k hk d i) (enc_lt k hk d j) h)

theorem alpha_labels_prefix_free {α : Type} (k : Nat) (hk : 0 < k) (alpha : Nat → α)
    (hinj : ∀ a b, a < k → b < k → alpha a = alpha b → a = b) (d i j : Nat)
    (hi : i < k ^ d) (hj : j < k ^ d)
    (hp : PreG ((enc k d i).map alpha) ((enc k d j).map alpha)) : i = j := by
  have hl : ((enc k d i).map alpha).length = ((enc k d j).map alpha).length := by
    rw [List.length_map, List.length_map, enc_length, enc_length]
  exact alpha_labels_unique k hk alpha hinj d i j hi hj (preG_eq_of_length _ _ hp hl)

/-- Typing the code of target i of an arbitrary target vector selects exactly that
    target; every completed jump is a member of the vector and inherits its bound. -/
theorem typed_label_selects {β : Type} (k d n : Nat) (hk : 2 ≤ k) (hn : n ≤ k ^ d)
    (tgt : Nat → β) (i : Nat) (hi : i < n) :
    ∃ r, run k d n (0, 0) (enc k d i) = some (d, r) ∧ tgt r = tgt i :=
  ⟨i, reach k d n i (by omega) hn hi, rfl⟩

end Hop
