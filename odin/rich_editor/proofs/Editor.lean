/-
  Editor.lean: discrete offset and selection invariants of odin/rich_editor.

  Scope. Core Lean only (Nat, List, omega, simp); no Mathlib; no sorry, admit or new axiom.
  A document is a list of scalars, each a pair (byte width, UTF-16 width), both positive. The
  prefix lattice is the set of byte (or unit) totals of the first k scalars, including 0.

  Proved:
    A. The conversions `u2b` (unit -> byte) and `b2u` (byte -> unit) are monotone, bounded by
       the text length (oversized requests clamp at the end), and send 0 to 0.
    B. The greatest prefix at or below a request exists, is unique and is the one the
       conversions choose (`bFloor`, `uFloor`).
    C. Every scalar boundary round-trips exactly in both directions; converting a request to the
       other domain and back yields the floored request; flooring is idempotent, so endpoint
       normalization is stable.
    D. Selection: ordered min/max containment, anchor preservation on extension, collapse on an
       ordinary click, the head-only drag update, and the bounded cursor after
       prefix + insertion + suffix.
    E. Projection of one line of the document: translating a local offset by the segment base
       (and the unit counterpart through the prefix before the segment) is an inverse pair on
       bounded offsets.

  Not proved here (checked by the Odin tests, the replay and the offscreen Metal tests):
  UTF-8 decoding, 64-bit overflow guards (the Odin code checks every sum before it is formed),
  floating point geometry, native calls and GPU lifetime.
-/

namespace Emaki.Editor

abbrev Scalars := List (Nat × Nat)

/-- Every scalar has a positive byte width and a positive unit width. -/
abbrev Pos (ws : Scalars) : Prop := ∀ p ∈ ws, 0 < p.1 ∧ 0 < p.2

theorem pos_cons {b u : Nat} {ws : Scalars} (h : Pos ((b, u) :: ws)) :
    0 < b ∧ 0 < u ∧ Pos ws := by
  refine ⟨(h (b, u) (by simp)).1, (h (b, u) (by simp)).2, ?_⟩
  intro q hq
  exact h q (by simp [hq])

theorem pos_append {xs ys : Scalars} (hx : Pos xs) (hy : Pos ys) : Pos (xs ++ ys) := by
  intro p hp
  rcases List.mem_append.mp hp with h | h
  · exact hx p h
  · exact hy p h

def sumB : Scalars → Nat
  | [] => 0
  | (b, _) :: ws => b + sumB ws

def sumU : Scalars → Nat
  | [] => 0
  | (_, u) :: ws => u + sumU ws

/-- Bytes of the first `k` scalars. -/
def prefB : Scalars → Nat → Nat
  | [], _ => 0
  | _ :: _, 0 => 0
  | (b, _) :: ws, k + 1 => b + prefB ws k

/-- UTF-16 units of the first `k` scalars. -/
def prefU : Scalars → Nat → Nat
  | [], _ => 0
  | _ :: _, 0 => 0
  | (_, u) :: ws, k + 1 => u + prefU ws k

/-- `utf16_to_byte`: bytes of the greatest unit-prefix at or below `n`. -/
def u2b : Scalars → Nat → Nat
  | [], _ => 0
  | (b, u) :: ws, n => if n < u then 0 else b + u2b ws (n - u)

/-- `byte_to_utf16`: units of the greatest byte-prefix at or below `n`. -/
def b2u : Scalars → Nat → Nat
  | [], _ => 0
  | (b, u) :: ws, n => if n < b then 0 else u + b2u ws (n - b)

/-- The greatest byte total of a prefix at or below `n`. -/
def bFloor : Scalars → Nat → Nat
  | [], _ => 0
  | (b, _) :: ws, n => if n < b then 0 else b + bFloor ws (n - b)

/-- The greatest unit total of a prefix at or below `n`. -/
def uFloor : Scalars → Nat → Nat
  | [], _ => 0
  | (_, u) :: ws, n => if n < u then 0 else u + uFloor ws (n - u)

/-! ## A. Bounds, clamping, monotonicity -/

theorem u2b_le_sum : ∀ (ws : Scalars) (n : Nat), u2b ws n ≤ sumB ws
  | [], n => by simp [u2b, sumB]
  | (b, u) :: ws, n => by
    have ih := u2b_le_sum ws (n - u)
    simp only [u2b, sumB]
    split <;> omega

theorem b2u_le_sum : ∀ (ws : Scalars) (n : Nat), b2u ws n ≤ sumU ws
  | [], n => by simp [b2u, sumU]
  | (b, u) :: ws, n => by
    have ih := b2u_le_sum ws (n - b)
    simp only [b2u, sumU]
    split <;> omega

theorem u2b_mono : ∀ (ws : Scalars) (n m : Nat), n ≤ m → u2b ws n ≤ u2b ws m
  | [], n, m, _ => by simp [u2b]
  | (b, u) :: ws, n, m, h => by
    have ih := u2b_mono ws (n - u) (m - u) (by omega)
    simp only [u2b]
    split <;> split <;> omega

theorem b2u_mono : ∀ (ws : Scalars) (n m : Nat), n ≤ m → b2u ws n ≤ b2u ws m
  | [], n, m, _ => by simp [b2u]
  | (b, u) :: ws, n, m, h => by
    have ih := b2u_mono ws (n - b) (m - b) (by omega)
    simp only [b2u]
    split <;> split <;> omega

/-- Oversized requests clamp at the end of the text. -/
theorem u2b_clamp (ws : Scalars) (hp : Pos ws) : ∀ n, sumU ws ≤ n → u2b ws n = sumB ws := by
  induction ws with
  | nil => intro n _; simp [u2b, sumB]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n hn
    simp only [sumU] at hn
    simp only [u2b, sumB]
    have h : ¬ n < u := by omega
    rw [ite_eq_right h, ih hws (n - u) (by omega)]

theorem b2u_clamp (ws : Scalars) (hp : Pos ws) : ∀ n, sumB ws ≤ n → b2u ws n = sumU ws := by
  induction ws with
  | nil => intro n _; simp [b2u, sumU]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n hn
    simp only [sumB] at hn
    simp only [b2u, sumU]
    have h : ¬ n < b := by omega
    rw [ite_eq_right h, ih hws (n - b) (by omega)]

theorem u2b_zero (ws : Scalars) (hp : Pos ws) : u2b ws 0 = 0 := by
  cases ws with
  | nil => simp [u2b]
  | cons p ws =>
    obtain ⟨b, u⟩ := p
    obtain ⟨_, hu, _⟩ := pos_cons hp
    simp only [u2b]
    rw [ite_eq_left hu]

theorem b2u_zero (ws : Scalars) (hp : Pos ws) : b2u ws 0 = 0 := by
  cases ws with
  | nil => simp [b2u]
  | cons p ws =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, _, _⟩ := pos_cons hp
    simp only [b2u]
    rw [ite_eq_left hb]

/-! ## B. The greatest prefix at or below a request -/

/-- `m` is the byte total of some prefix (including the empty one). -/
abbrev IsPrefB (ws : Scalars) (m : Nat) : Prop := ∃ k, k ≤ ws.length ∧ prefB ws k = m

theorem bFloor_le : ∀ (ws : Scalars) (n : Nat), bFloor ws n ≤ n
  | [], n => by simp [bFloor]
  | (b, u) :: ws, n => by
    have ih := bFloor_le ws (n - b)
    simp only [bFloor]
    split <;> omega

theorem bFloor_isPref : ∀ (ws : Scalars) (n : Nat), IsPrefB ws (bFloor ws n)
  | [], n => ⟨0, by simp, by simp [prefB, bFloor]⟩
  | (b, u) :: ws, n => by
    by_cases h : n < b
    · refine ⟨0, by simp, ?_⟩
      simp [bFloor, prefB, h]
    · obtain ⟨k, hk, hv⟩ := bFloor_isPref ws (n - b)
      refine ⟨k + 1, by simp only [List.length_cons]; omega, ?_⟩
      simp only [bFloor, prefB]
      rw [ite_eq_right h, hv]

theorem bFloor_greatest : ∀ (ws : Scalars) (n m : Nat), IsPrefB ws m → m ≤ n → m ≤ bFloor ws n
  | [], n, m, ⟨k, _, hv⟩, _ => by
    simp [prefB] at hv
    omega
  | (b, u) :: ws, n, m, ⟨k, hk, hv⟩, hmn => by
    cases k with
    | zero =>
      simp [prefB] at hv
      omega
    | succ k =>
      simp only [prefB] at hv
      have hk' : k ≤ ws.length := by simp at hk; omega
      have h : ¬ n < b := by omega
      have ih := bFloor_greatest ws (n - b) (prefB ws k) ⟨k, hk', rfl⟩ (by omega)
      simp only [bFloor]
      rw [ite_eq_right h]
      omega

/-- Uniqueness: any prefix total that is at or below the request and greatest among such totals
is the one the conversion chooses. -/
theorem bFloor_unique (ws : Scalars) (n m : Nat) (hm : IsPrefB ws m) (hle : m ≤ n)
    (hgreat : ∀ m', IsPrefB ws m' → m' ≤ n → m' ≤ m) : m = bFloor ws n := by
  have h1 := hgreat (bFloor ws n) (bFloor_isPref ws n) (bFloor_le ws n)
  have h2 := bFloor_greatest ws n m hm hle
  omega

theorem uFloor_le : ∀ (ws : Scalars) (n : Nat), uFloor ws n ≤ n
  | [], n => by simp [uFloor]
  | (b, u) :: ws, n => by
    have ih := uFloor_le ws (n - u)
    simp only [uFloor]
    split <;> omega

/-- `m` is the unit total of some prefix (including the empty one). -/
abbrev IsPrefU (ws : Scalars) (m : Nat) : Prop := ∃ k, k ≤ ws.length ∧ prefU ws k = m

theorem uFloor_isPref : ∀ (ws : Scalars) (n : Nat), IsPrefU ws (uFloor ws n)
  | [], n => ⟨0, by simp, by simp [prefU, uFloor]⟩
  | (b, u) :: ws, n => by
    by_cases h : n < u
    · refine ⟨0, by simp, ?_⟩
      simp [uFloor, prefU, h]
    · obtain ⟨k, hk, hv⟩ := uFloor_isPref ws (n - u)
      refine ⟨k + 1, by simp only [List.length_cons]; omega, ?_⟩
      simp only [uFloor, prefU]
      rw [ite_eq_right h, hv]

theorem uFloor_greatest : ∀ (ws : Scalars) (n m : Nat), IsPrefU ws m → m ≤ n → m ≤ uFloor ws n
  | [], n, m, ⟨k, _, hv⟩, _ => by
    simp [prefU] at hv
    omega
  | (b, u) :: ws, n, m, ⟨k, hk, hv⟩, hmn => by
    cases k with
    | zero =>
      simp [prefU] at hv
      omega
    | succ k =>
      simp only [prefU] at hv
      have hk' : k ≤ ws.length := by simp at hk; omega
      have h : ¬ n < u := by omega
      have ih := uFloor_greatest ws (n - u) (prefU ws k) ⟨k, hk', rfl⟩ (by omega)
      simp only [uFloor]
      rw [ite_eq_right h]
      omega

/-- Uniqueness, symmetric to `bFloor_unique`: the greatest unit prefix at or below the request
is the one the conversion chooses. -/
theorem uFloor_unique (ws : Scalars) (n m : Nat) (hm : IsPrefU ws m) (hle : m ≤ n)
    (hgreat : ∀ m', IsPrefU ws m' → m' ≤ n → m' ≤ m) : m = uFloor ws n := by
  have h1 := hgreat (uFloor ws n) (uFloor_isPref ws n) (uFloor_le ws n)
  have h2 := uFloor_greatest ws n m hm hle
  omega

/-- Flooring is monotone in the request, in both domains. -/
theorem bFloor_mono : ∀ (ws : Scalars) (n m : Nat), n ≤ m → bFloor ws n ≤ bFloor ws m
  | [], n, m, _ => by simp [bFloor]
  | (b, u) :: ws, n, m, h => by
    have ih := bFloor_mono ws (n - b) (m - b) (by omega)
    simp only [bFloor]
    split <;> split <;> omega

theorem uFloor_mono : ∀ (ws : Scalars) (n m : Nat), n ≤ m → uFloor ws n ≤ uFloor ws m
  | [], n, m, _ => by simp [uFloor]
  | (b, u) :: ws, n, m, h => by
    have ih := uFloor_mono ws (n - u) (m - u) (by omega)
    simp only [uFloor]
    split <;> split <;> omega

/-- A unit prefix total is its own floor. -/
theorem uFloor_of_pref (ws : Scalars) (m : Nat) (h : IsPrefU ws m) : uFloor ws m = m := by
  have h1 := uFloor_le ws m
  have h2 := uFloor_greatest ws m m h (Nat.le_refl m)
  omega

/-! ## B'. Explicit 64-bit width preconditions

The Odin code stores offsets in 64-bit words. `Fits M ws` says both totals are at most the
largest representable word `M` (instantiate `M := 2^64 - 1`). Under it every prefix total, every
floor and every edited length stays representable, so none of the sums above can wrap. -/

def Fits (M : Nat) (ws : Scalars) : Prop := sumB ws ≤ M ∧ sumU ws ≤ M

theorem prefB_le_sum : ∀ (ws : Scalars) (k : Nat), prefB ws k ≤ sumB ws
  | [], k => by simp [prefB, sumB]
  | (b, u) :: ws, 0 => by simp [prefB]
  | (b, u) :: ws, k + 1 => by
    have ih := prefB_le_sum ws k
    simp only [prefB, sumB]
    omega

theorem prefU_le_sum : ∀ (ws : Scalars) (k : Nat), prefU ws k ≤ sumU ws
  | [], k => by simp [prefU, sumU]
  | (b, u) :: ws, 0 => by simp [prefU]
  | (b, u) :: ws, k + 1 => by
    have ih := prefU_le_sum ws k
    simp only [prefU, sumU]
    omega

theorem prefix_fits (M : Nat) (ws : Scalars) (h : Fits M ws) (k : Nat) :
    prefB ws k ≤ M ∧ prefU ws k ≤ M := by
  have h1 := prefB_le_sum ws k
  have h2 := prefU_le_sum ws k
  obtain ⟨h3, h4⟩ := h
  omega

/-- Converted offsets never exceed the totals, so they fit whenever the text does. -/
theorem conversions_fit (M : Nat) (ws : Scalars) (h : Fits M ws) (n : Nat) :
    u2b ws n ≤ M ∧ b2u ws n ≤ M := by
  have h1 := u2b_le_sum ws n
  have h2 := b2u_le_sum ws n
  obtain ⟨h3, h4⟩ := h
  omega

/-- An edit that replaces [from, to) of a text of length `n` by `m` bytes stays representable
when the checked sum `n - (to - from) + m` is at most `M`; the Odin code verifies this sum
before forming it. -/
theorem edit_fits (M n from_ to_ m : Nat) (h1 : from_ ≤ to_) (h2 : to_ ≤ n) (hn : n ≤ M)
    (hm : m ≤ M - n) : n - (to_ - from_) + m ≤ M := by
  omega

/-! ## C. Round trips and idempotence -/

theorem u2b_prefU (ws : Scalars) (hp : Pos ws) :
    ∀ k, k ≤ ws.length → u2b ws (prefU ws k) = prefB ws k := by
  induction ws with
  | nil => intro k _; simp [u2b, prefB]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro k hk
    cases k with
    | zero =>
      simp only [prefU, prefB, u2b]
      simp [hu]
    | succ k =>
      have hk' : k ≤ ws.length := by simp at hk; omega
      have h := ih hws k hk'
      simp only [prefU, prefB, u2b]
      have hn : ¬ (u + prefU ws k < u) := by omega
      have e : u + prefU ws k - u = prefU ws k := by omega
      simp only [hn, ↓reduceIte, e, h]

theorem b2u_prefB (ws : Scalars) (hp : Pos ws) :
    ∀ k, k ≤ ws.length → b2u ws (prefB ws k) = prefU ws k := by
  induction ws with
  | nil => intro k _; simp [b2u, prefU]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro k hk
    cases k with
    | zero =>
      simp only [prefU, prefB, b2u]
      simp [hb]
    | succ k =>
      have hk' : k ≤ ws.length := by simp at hk; omega
      have h := ih hws k hk'
      simp only [prefU, prefB, b2u]
      have hn : ¬ (b + prefB ws k < b) := by omega
      have e : b + prefB ws k - b = prefB ws k := by omega
      simp only [hn, ↓reduceIte, e, h]

/-- unit -> byte -> unit yields the floored unit request. -/
theorem b2u_u2b (ws : Scalars) (hp : Pos ws) : ∀ n, b2u ws (u2b ws n) = uFloor ws n := by
  induction ws with
  | nil => intro n; simp [b2u, uFloor]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n
    by_cases h : n < u
    · simp only [u2b, uFloor, ite_eq_left h]
      exact b2u_zero ((b, u) :: ws) hp
    · simp only [u2b, uFloor, ite_eq_right h]
      simp only [b2u]
      have hn : ¬ (b + u2b ws (n - u) < b) := by omega
      have e : b + u2b ws (n - u) - b = u2b ws (n - u) := by omega
      rw [ite_eq_right hn, e, ih hws (n - u)]

/-- byte -> unit -> byte yields the floored byte request. -/
theorem u2b_b2u (ws : Scalars) (hp : Pos ws) : ∀ n, u2b ws (b2u ws n) = bFloor ws n := by
  induction ws with
  | nil => intro n; simp [u2b, bFloor]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n
    by_cases h : n < b
    · simp only [b2u, bFloor, ite_eq_left h]
      exact u2b_zero ((b, u) :: ws) hp
    · simp only [b2u, bFloor, ite_eq_right h]
      simp only [u2b]
      have hn : ¬ (u + b2u ws (n - b) < u) := by omega
      have e : u + b2u ws (n - b) - u = b2u ws (n - b) := by omega
      rw [ite_eq_right hn, e, ih hws (n - b)]

/-- Flooring is idempotent: normalizing an endpoint twice changes nothing. -/
theorem uFloor_idem (ws : Scalars) (hp : Pos ws) : ∀ n, uFloor ws (uFloor ws n) = uFloor ws n := by
  induction ws with
  | nil => intro n; simp [uFloor]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n
    by_cases h : n < u
    · simp [uFloor, h, hu]
    · simp only [uFloor, ite_eq_right h]
      have hn : ¬ (u + uFloor ws (n - u) < u) := by omega
      have e : u + uFloor ws (n - u) - u = uFloor ws (n - u) := by omega
      rw [ite_eq_right hn, e, ih hws (n - u)]

theorem bFloor_idem (ws : Scalars) (hp : Pos ws) : ∀ n, bFloor ws (bFloor ws n) = bFloor ws n := by
  induction ws with
  | nil => intro n; simp [bFloor]
  | cons p ws ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hws⟩ := pos_cons hp
    intro n
    by_cases h : n < b
    · simp [bFloor, h, hb]
    · simp only [bFloor, ite_eq_right h]
      have hn : ¬ (b + bFloor ws (n - b) < b) := by omega
      have e : b + bFloor ws (n - b) - b = bFloor ws (n - b) := by omega
      rw [ite_eq_right hn, e, ih hws (n - b)]

/-- The unit-to-byte image is itself a prefix total. -/
theorem u2b_isPref : ∀ (ws : Scalars) (n : Nat), IsPrefB ws (u2b ws n)
  | [], n => ⟨0, by simp, by simp [prefB, u2b]⟩
  | (b, u) :: ws, n => by
    by_cases h : n < u
    · refine ⟨0, by simp, ?_⟩
      simp [u2b, prefB, h]
    · obtain ⟨k, hk, hv⟩ := u2b_isPref ws (n - u)
      refine ⟨k + 1, by simp only [List.length_cons]; omega, ?_⟩
      simp only [u2b, prefB]
      rw [ite_eq_right h, hv]

/-- A prefix total is its own floor. -/
theorem bFloor_of_pref (ws : Scalars) (m : Nat) (h : IsPrefB ws m) : bFloor ws m = m := by
  have h1 := bFloor_le ws m
  have h2 := bFloor_greatest ws m m h (Nat.le_refl m)
  omega

/-- Converting back and forth never moves an already converted endpoint. -/
theorem u2b_stable (ws : Scalars) (hp : Pos ws) (n : Nat) :
    u2b ws (b2u ws (u2b ws n)) = u2b ws n := by
  rw [u2b_b2u ws hp (u2b ws n)]
  exact bFloor_of_pref ws _ (u2b_isPref ws n)

/-! ## D. Selection, click, drag and the cursor after an edit -/

/-- A directed selection: the anchor stays, the head moves. -/
structure Sel where
  anchor : Nat
  head : Nat

def lo (a h : Nat) : Nat := if a ≤ h then a else h
def hi (a h : Nat) : Nat := if a ≤ h then h else a

theorem lo_le_hi (a h : Nat) : lo a h ≤ hi a h := by
  by_cases c : a ≤ h <;> simp [lo, hi, c] <;> omega

theorem lo_le_anchor (a h : Nat) : lo a h ≤ a := by
  by_cases c : a ≤ h <;> simp [lo, c] <;> omega

theorem lo_le_head (a h : Nat) : lo a h ≤ h := by
  by_cases c : a ≤ h <;> simp [lo, c] <;> omega

theorem anchor_le_hi (a h : Nat) : a ≤ hi a h := by
  by_cases c : a ≤ h <;> simp [hi, c] <;> omega

theorem head_le_hi (a h : Nat) : h ≤ hi a h := by
  by_cases c : a ≤ h <;> simp [hi, c] <;> omega

/-- Ordering never leaves the document: both endpoints at most `n` bound the ordered pair. -/
theorem hi_le_of_bounded (a h n : Nat) (ha : a ≤ n) (hh : h ≤ n) : hi a h ≤ n := by
  by_cases c : a ≤ h <;> simp [hi, c] <;> omega

/-- Ordering is value preserving: the two endpoints are exactly lo and hi in some order. -/
theorem lo_hi_sum (a h : Nat) : lo a h + hi a h = a + h := by
  by_cases c : a ≤ h <;> simp [lo, hi, c] <;> omega

def extend (s : Sel) (pos : Nat) : Sel := ⟨s.anchor, pos⟩
def click (pos : Nat) : Sel := ⟨pos, pos⟩

/-- Extension (Shift-click, drag) keeps the anchor and moves only the head. -/
theorem extend_keeps_anchor (s : Sel) (pos : Nat) : (extend s pos).anchor = s.anchor := rfl

theorem extend_moves_head (s : Sel) (pos : Nat) : (extend s pos).head = pos := rfl

/-- An ordinary click collapses the selection. -/
theorem click_collapses (pos : Nat) : (click pos).anchor = (click pos).head := rfl

/-- Dragging twice is the same as dragging once to the last position. -/
theorem extend_extend (s : Sel) (p q : Nat) : extend (extend s p) q = extend s q := rfl

/-- After replacing [from, to) of a text of length `n` by `m` bytes, the cursor after the
insertion lies inside the new text (prefix + insertion + suffix). -/
theorem edit_cursor_bounded (n from_ to_ m : Nat) (h1 : from_ ≤ to_) (h2 : to_ ≤ n) :
    from_ + m ≤ n - (to_ - from_) + m := by
  omega

theorem edit_length (n from_ to_ m : Nat) (h1 : from_ ≤ to_) (h2 : to_ ≤ n) :
    (from_) + m + (n - to_) = n - (to_ - from_) + m := by
  omega

/-! ## E. Projection of one line -/

/-- Local offsets inside a projected segment translate to document offsets and back. -/
theorem local_to_doc_to_local (base len l : Nat) (_h : l ≤ len) : (base + l) - base = l := by
  omega

theorem doc_to_local_to_doc (base len d : Nat) (h1 : base ≤ d) (_h2 : d ≤ base + len) :
    base + (d - base) = d := by
  omega

theorem projection_bounded (base len total l : Nat) (hseg : base + len ≤ total) (h : l ≤ len) :
    base + l ≤ total := by
  omega

/-- Document UTF-16 offsets add the units before the segment to the local units: the
byte-to-unit conversion of `pre ++ ws` at `sumB pre + n` splits at the segment base. -/
theorem b2u_append (pre ws : Scalars) (hp : Pos pre) :
    ∀ n, b2u (pre ++ ws) (sumB pre + n) = sumU pre + b2u ws n := by
  induction pre with
  | nil => intro n; simp [sumB, sumU]
  | cons p pre ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hpre⟩ := pos_cons hp
    intro n
    simp only [List.cons_append, b2u, sumB, sumU]
    have hn : ¬ (b + sumB pre + n < b) := by omega
    have e : b + sumB pre + n - b = sumB pre + n := by omega
    rw [ite_eq_right hn, e, ih hpre n]
    omega

theorem u2b_append (pre ws : Scalars) (hp : Pos pre) :
    ∀ n, u2b (pre ++ ws) (sumU pre + n) = sumB pre + u2b ws n := by
  induction pre with
  | nil => intro n; simp [sumB, sumU]
  | cons p pre ih =>
    obtain ⟨b, u⟩ := p
    obtain ⟨hb, hu, hpre⟩ := pos_cons hp
    intro n
    simp only [List.cons_append, u2b, sumB, sumU]
    have hn : ¬ (u + sumU pre + n < u) := by omega
    have e : u + sumU pre + n - u = sumU pre + n := by omega
    rw [ite_eq_right hn, e, ih hpre n]
    omega

end Emaki.Editor

namespace Emaki.Source
-- Only a focused, settled source buffer can request persistence. `marked` is what is still
-- marked after the save key tried to commit the preview.
def request (focused marked command extra saveKey : Bool) : Bool :=
  focused && !marked && command && !extra && saveKey

theorem request_iff (f m c x k : Bool) :
    request f m c x k = true ↔
      f = true ∧ m = false ∧ c = true ∧ x = false ∧ k = true := by
  simp [request, and_assoc]

theorem preview_never_saved (f c x k : Bool) :
    request f true c x k = false := by
  simp [request]
-- Formatting remains a separate policy from persistence key delivery.
def saveEnabled (plain optIn : Bool) := plain || optIn

theorem rich_save_opt_in (optIn : Bool) :
    saveEnabled false optIn = optIn := rfl

-- What is still marked after the save key tried to commit the preview.
def unsettled (marked commits : Bool) : Bool := marked && !commits

def saveKeyRequest (plain optIn focused marked commits command extra key : Bool) : Bool :=
  saveEnabled plain optIn && request focused (unsettled marked commits) command extra key

-- A preview that cannot be committed is never saved.
theorem failed_commit_blocks (plain optIn focused command extra key : Bool) :
    saveKeyRequest plain optIn focused true false command extra key = false := by
  simp [saveKeyRequest, unsettled, preview_never_saved]

-- A preview that is committed first saves exactly as unmarked text does.
theorem committed_preview_saves (plain optIn focused command extra key : Bool) :
    saveKeyRequest plain optIn focused true true command extra key =
      saveKeyRequest plain optIn focused false true command extra key := rfl
end Emaki.Source

namespace Emaki.Completion
-- A live command has a nonzero identity. A successful claim replaces
-- that identity with zero before publishing either terminal status.
def claim (pending incoming : Nat) : Nat × Bool :=
  if incoming ≠ 0 ∧ pending = incoming then (0, true) else (pending, false)

theorem unrelated_preserves (pending incoming : Nat) (h : pending ≠ incoming) :
    claim pending incoming = (pending, false) := by simp [claim, h]

theorem empty_ignores (incoming : Nat) : claim 0 incoming = (0, false) := by
  unfold claim
  split
  · omega
  · rfl

theorem cannot_claim_twice (cmd later : Nat) (h : cmd ≠ 0) :
    claim cmd cmd = (0, true) ∧ claim (claim cmd cmd).1 later = (0, false) := by
  have first : claim cmd cmd = (0, true) := by simp [claim, h]
  exact ⟨first, by rw [first]; exact empty_ignores later⟩

theorem late_after_reuse (previous current : Nat)
    (live : current ≠ 0) (distinct : current ≠ previous) :
    claim current previous = (current, false) ∧
    claim (claim current previous).1 current = (0, true) := by
  rw [unrelated_preserves current previous distinct]
  simp [claim, live]
end Emaki.Completion

namespace SourcePreview

structure Line where
  bytes : Nat
  units : Nat
  height : Nat

def reserve (row : Line) (extra : Nat) : Line :=
  {row with height := row.height + extra}

def totals : List Line → Nat × Nat × Nat
  | [] => (0,0,0)
  | r :: rs => let tail := totals rs
               (r.bytes + tail.1, r.units + tail.2.1, r.height + tail.2.2)

theorem source_offsets_stable (prior suffix : List Line) (row : Line) (extra : Nat) :
    let before := totals (prior ++ row :: suffix)
    totals (prior ++ reserve row extra :: suffix) =
      (before.1, before.2.1, before.2.2 + extra) := by
  induction prior with
  | nil => simp [totals, reserve, Nat.add_assoc, Nat.add_comm]
  | cons r rs ih =>
    dsimp only at ih
    simp only [List.cons_append, totals, ih, Nat.add_assoc]

end SourcePreview

namespace Emaki.Blocks
-- Model of the editable canvas gesture in blocks.odin. `held` is the live
-- capture (zero while idle), `taken` and `live` are document identities.
-- Executable tests, not this model, bind it to production.
def release (held taken live incoming : Nat) : Nat × Bool :=
  if incoming ≠ 0 ∧ held = incoming ∧ taken = live then (0, true) else (held, false)

theorem replaced_document_cannot_publish (held taken live incoming : Nat)
    (h : taken ≠ live) : (release held taken live incoming).2 = false := by
  simp [release, h]

theorem revoked_capture_cannot_publish (taken live incoming : Nat) :
    release 0 taken live incoming = (0, false) := by
  unfold release
  split
  · omega
  · rfl

theorem capture_commits_once (capture document : Nat) (h : capture ≠ 0) :
    release capture document document capture = (0, true) ∧
    release (release capture document document capture).1 document document capture =
      (0, false) := by
  have first : release capture document document capture = (0, true) := by
    simp [release, h]
  exact ⟨first, by rw [first]; exact revoked_capture_cannot_publish _ _ _⟩
end Emaki.Blocks

namespace Emaki.CanvasAuthority
-- The stamped press of canvas.odin. `eligible` stands for the drawing producing a change.
-- Issuance is assumed checked and fresh. Pixels and native ordering are outside this model.
structure Stamp where
  attachment : Nat
  document : Nat
  layout : Nat
  element : Nat
  canvas : Nat
  press : Nat
  token : Nat
  deriving DecidableEq

structure Owner where
  attachment : Nat
  document : Nat
  layout : Nat

structure State where
  owner : Owner
  held : Option Stamp
  published : Nat

def current (o : Owner) (s : Stamp) : Bool :=
  s.attachment == o.attachment && s.document == o.document && s.layout == o.layout

def release (s : State) (incoming : Stamp) (eligible : Bool) : State × Bool :=
  if s.held = some incoming then
    if current s.owner incoming = true ∧ eligible = true then
      ({ s with held := none, published := s.published + 1 }, true)
    else ({ s with held := none }, false)
  else (s, false)

theorem publishes_only_matching (s : State) (i : Stamp) (e : Bool)
    (h : (release s i e).2 = true) :
    s.held = some i ∧ current s.owner i = true ∧ e = true := by
  unfold release at h
  split at h
  · rename_i hm
    split at h
    · rename_i hc
      exact ⟨hm, hc.1, hc.2⟩
    · cases h
  · cases h

theorem mismatch_keeps_successor (s : State) (i : Stamp) (e : Bool) (h : s.held ≠ some i) :
    release s i e = (s, false) := by
  unfold release
  split
  · contradiction
  · rfl

theorem match_consumes (s : State) (i : Stamp) (e : Bool) (h : s.held = some i) :
    (release s i e).1.held = none := by
  unfold release
  split
  · split <;> rfl
  · contradiction

theorem publishes_at_most_once (s : State) (i j : Stamp) (e f : Bool)
    (h : (release s i e).2 = true) : (release (release s i e).1 j f).2 = false := by
  have gone := match_consumes s i e (publishes_only_matching s i e h).1
  have miss : (release s i e).1.held ≠ some j := by
    rw [gone]
    intro x
    cases x
  rw [mismatch_keeps_successor _ j f miss]

-- Equal canvas, element and token values do not revive an older generation.
theorem older_generation_excluded (s : State) (i : Stamp) (e : Bool)
    (h : i.attachment < s.owner.attachment ∨ i.document < s.owner.document ∨
      i.layout < s.owner.layout) : (release s i e).2 = false := by
  cases hr : (release s i e).2
  · rfl
  · have c := (publishes_only_matching s i e hr).2.1
    simp only [current, Bool.and_eq_true, beq_iff_eq] at c
    omega

def issue (last ceiling : Nat) : Option Nat :=
  if last < ceiling then some (last + 1) else none

theorem issued_is_fresh (last ceiling k : Nat) (h : issue last ceiling = some k) :
    last < k ∧ k ≤ ceiling := by
  unfold issue at h
  split at h
  · cases h
    omega
  · cases h

theorem exhausted_issues_nothing (ceiling : Nat) : issue ceiling ceiling = none := by
  unfold issue
  split
  · omega
  · rfl

theorem earlier_press_cannot_consume (s : State) (old held : Stamp) (e : Bool)
    (live : s.held = some held) (older : old.press < held.press) :
    release s old e = (s, false) := by
  apply mismatch_keeps_successor
  intro h
  have same : held = old := Option.some.inj (live.symm.trans h)
  rw [same] at older
  omega
end Emaki.CanvasAuthority
