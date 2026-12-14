/-
  Commands.lean: model and proofs for the arithmetic and bookkeeping of
  odin/rich_commands, derived from crates/emaki-gpui/src/kit/{input.rs,
  rich_editor.rs,rich_editor/commands.rs} at commit 6937479.

  Scope. Core Lean only (Nat, List, omega, simp); no Mathlib; no sorry, admit
  or new axiom. Quantities are unbounded naturals: the Odin code additionally
  checks that every sum is representable in a 64-bit uint before it is used.

  Proved:
    A. UTF-16 and byte offsets over lists of scalar byte widths (width 4 is a
       supplementary scalar worth two units, anything else worth one):
       the unit -> byte conversion is a prefix floor, monotone, bounded by the
       text length, clamps oversized input at the end, round-trips every scalar
       boundary exactly, floors every offset strictly inside a surrogate pair
       (or a multibyte scalar) to the scalar start, and an offset converted
       inside an inserted string and added to the insertion start stays within
       the insertion; the byte -> unit conversion has the matching laws.
    B. Style intervals: a selection of two distinct in-bounds endpoints yields
       an ordered nonempty bounded interval; the whole-cover lookup skips
       partial covers and absent attributes and returns explicit false; the
       appended negation inverts the lookup and two toggles restore it; mapping
       a span through an edit under the After/Before end biases keeps a
       nonempty bounded survivor, Before <= After, and an interval inside the
       cut collapses to nothing.
    C. Tagged history stacks (rich entries oldest first, core stacks newest
       first as tag lists): the Rust-shaped front trim keeps a suffix, stops
       exactly at the bound and is the identity below it; capping is a suffix;
       pairing of the Text projection with the reachable core prefix survives
       suffix trimming, a Text push with arbitrary core eviction, a Format push
       (which leaves the core untouched), and the undo/redo exchange; a Text
       entry can never lack its core partner under the invariant; a push
       clears rich redo; push detection is the stated predicate.

  Not proved here (checked by the Odin tests, the Quint replay and the editor
  differential): UTF-8 decoding, f32 arithmetic of the paragraph stack,
  allocator behaviour, ownership and aliasing, JSON, and the claim that the
  Odin loop matches this model of the Rust loop.
-/

namespace Emaki.Commands

/-! ## A. UTF-16 and byte offsets -/

def units (w : Nat) : Nat := if w = 4 then 2 else 1

theorem units_pos (w : Nat) : 0 < units w := by
  unfold units
  split <;> omega

def sumB : List Nat → Nat
  | [] => 0
  | w :: ws => w + sumB ws

def sumU : List Nat → Nat
  | [] => 0
  | w :: ws => units w + sumU ws

/-- Bytes of the first `k` scalars. -/
def bytesTo : List Nat → Nat → Nat
  | [], _ => 0
  | _ :: _, 0 => 0
  | w :: ws, k + 1 => w + bytesTo ws k

/-- UTF-16 units of the first `k` scalars. -/
def unitsTo : List Nat → Nat → Nat
  | [], _ => 0
  | _ :: _, 0 => 0
  | w :: ws, k + 1 => units w + unitsTo ws k

/-- `utf16_to_byte`: byte offset of the scalar containing unit `n`, or the end. -/
def u16ToByte : List Nat → Nat → Nat
  | [], _ => 0
  | w :: ws, n => if n < units w then 0 else w + u16ToByte ws (n - units w)

/-- `byte_to_utf16`: units before the greatest boundary at or below byte `b`. -/
def byteToU16 : List Nat → Nat → Nat
  | [], _ => 0
  | w :: ws, b => if b < w then 0 else units w + byteToU16 ws (b - w)

theorem sumB_append (a b : List Nat) : sumB (a ++ b) = sumB a + sumB b := by
  induction a with
  | nil => simp [sumB]
  | cons w ws ih =>
    simp only [List.cons_append, sumB, ih]
    omega

theorem u16ToByte_le (ws : List Nat) : ∀ n, u16ToByte ws n ≤ sumB ws := by
  induction ws with
  | nil => intro n; simp [u16ToByte, sumB]
  | cons w ws ih =>
    intro n
    simp only [u16ToByte, sumB]
    by_cases hn : n < units w
    · rw [ite_eq_left hn]; omega
    · rw [ite_eq_right hn]
      have := ih (n - units w)
      omega

theorem u16ToByte_mono (ws : List Nat) : ∀ n m, n ≤ m → u16ToByte ws n ≤ u16ToByte ws m := by
  induction ws with
  | nil => intro n m _; simp [u16ToByte]
  | cons w ws ih =>
    intro n m h
    simp only [u16ToByte]
    by_cases hn : n < units w
    · rw [ite_eq_left hn]; omega
    · have hm : ¬ m < units w := by omega
      rw [ite_eq_right hn, ite_eq_right hm]
      have := ih (n - units w) (m - units w) (by omega)
      omega

/-- Oversized requests clamp at the end of the text. -/
theorem u16ToByte_clamp (ws : List Nat) : ∀ n, sumU ws ≤ n → u16ToByte ws n = sumB ws := by
  induction ws with
  | nil => intro n _; simp [u16ToByte, sumB]
  | cons w ws ih =>
    intro n h
    simp only [sumU] at h
    have hu := units_pos w
    have hn : ¬ n < units w := by omega
    simp only [u16ToByte, sumB]
    rw [ite_eq_right hn]
    have := ih (n - units w) (by omega)
    omega

/-- Every scalar boundary round-trips exactly (units -> bytes). -/
theorem u16ToByte_boundary (ws : List Nat) : ∀ k, u16ToByte ws (unitsTo ws k) = bytesTo ws k := by
  induction ws with
  | nil => intro k; simp [u16ToByte, bytesTo]
  | cons w ws ih =>
    intro k
    have hu := units_pos w
    cases k with
    | zero =>
      simp only [unitsTo, bytesTo, u16ToByte]
      simp [hu]
    | succ k =>
      have hn : ¬ unitsTo (w :: ws) (k + 1) < units w := by
        simp only [unitsTo]; omega
      have e : unitsTo (w :: ws) (k + 1) - units w = unitsTo ws k := by
        simp only [unitsTo]; omega
      simp only [u16ToByte]
      rw [ite_eq_right hn, e, ih k]
      simp only [bytesTo]

/-- Every scalar boundary round-trips exactly (bytes -> units); widths are positive. -/
theorem byteToU16_boundary (ws : List Nat) (hpos : ∀ w, w ∈ ws → 0 < w) :
    ∀ k, byteToU16 ws (bytesTo ws k) = unitsTo ws k := by
  induction ws with
  | nil => intro k; simp [byteToU16, unitsTo]
  | cons w ws ih =>
    intro k
    have hw : 0 < w := hpos w (by simp)
    have hws : ∀ x, x ∈ ws → 0 < x := fun x hx => hpos x (by simp [hx])
    cases k with
    | zero =>
      simp only [unitsTo, bytesTo, byteToU16]
      simp [hw]
    | succ k =>
      have hn : ¬ bytesTo (w :: ws) (k + 1) < w := by
        simp only [bytesTo]; omega
      have e : bytesTo (w :: ws) (k + 1) - w = bytesTo ws k := by
        simp only [bytesTo]; omega
      simp only [byteToU16]
      rw [ite_eq_right hn, e, ih hws k]
      simp only [unitsTo]

/-- Converting past a prefix of whole scalars shifts the answer by the prefix. -/
theorem u16ToByte_append (pre rest : List Nat) :
    ∀ m, u16ToByte (pre ++ rest) (sumU pre + m) = sumB pre + u16ToByte rest m := by
  induction pre with
  | nil => intro m; simp [sumU, sumB]
  | cons w ps ih =>
    intro m
    have hu := units_pos w
    simp only [List.cons_append, u16ToByte, sumU, sumB]
    have hn : ¬ units w + sumU ps + m < units w := by omega
    have e : units w + sumU ps + m - units w = sumU ps + m := by omega
    rw [ite_eq_right hn, e, ih m]
    omega

/-- A unit offset strictly inside a surrogate pair floors to the scalar start. -/
theorem u16ToByte_surrogate_interior (pre post : List Nat) :
    u16ToByte (pre ++ 4 :: post) (sumU pre + 1) = sumB pre := by
  rw [u16ToByte_append]
  have h : u16ToByte (4 :: post) 1 = 0 := by simp [u16ToByte, units]
  omega

theorem byteToU16_append (pre rest : List Nat) :
    ∀ m, byteToU16 (pre ++ rest) (sumB pre + m) = sumU pre + byteToU16 rest m := by
  induction pre with
  | nil => intro m; simp [sumU, sumB]
  | cons w ps ih =>
    intro m
    simp only [List.cons_append, byteToU16, sumU, sumB]
    have hn : ¬ w + sumB ps + m < w := by omega
    have e : w + sumB ps + m - w = sumB ps + m := by omega
    rw [ite_eq_right hn, e, ih m]
    omega

/-- A byte offset inside a scalar floors to that scalar's start. -/
theorem byteToU16_interior (pre post : List Nat) (w j : Nat) (hj : j < w) :
    byteToU16 (pre ++ w :: post) (sumB pre + j) = sumU pre := by
  rw [byteToU16_append]
  have h : byteToU16 (w :: post) j = 0 := by simp [byteToU16, hj]
  omega

theorem byteToU16_le (ws : List Nat) : ∀ b, byteToU16 ws b ≤ sumU ws := by
  induction ws with
  | nil => intro b; simp [byteToU16, sumU]
  | cons w ws ih =>
    intro b
    simp only [byteToU16, sumU]
    by_cases hb : b < w
    · rw [ite_eq_left hb]; omega
    · rw [ite_eq_right hb]
      have := ih (b - w)
      omega

theorem byteToU16_mono (ws : List Nat) : ∀ n m, n ≤ m → byteToU16 ws n ≤ byteToU16 ws m := by
  induction ws with
  | nil => intro n m _; simp [byteToU16]
  | cons w ws ih =>
    intro n m h
    simp only [byteToU16]
    by_cases hn : n < w
    · rw [ite_eq_left hn]; omega
    · have hm : ¬ m < w := by omega
      rw [ite_eq_right hn, ite_eq_right hm]
      have := ih (n - w) (m - w) (by omega)
      omega

/-- Oversized byte offsets clamp at the end. -/
theorem byteToU16_clamp (ws : List Nat) : ∀ b, sumB ws ≤ b → byteToU16 ws b = sumU ws := by
  induction ws with
  | nil => intro b _; simp [byteToU16, sumU]
  | cons w ws ih =>
    intro b h
    simp only [sumB] at h
    have hn : ¬ b < w := by omega
    simp only [byteToU16, sumU]
    rw [ite_eq_right hn]
    have := ih (b - w) (by omega)
    omega

/-- A relative offset converted inside the inserted string, added to the
    insertion start, stays inside the insertion. -/
theorem relative_in_bounds (ws : List Nat) (start n : Nat) :
    start + u16ToByte ws n ≤ start + sumB ws := by
  have := u16ToByte_le ws n
  omega

/-- `text_for_range` raises a reversed end to the start. -/
theorem range_end_after_start (s e : Nat) : s ≤ max e s := by omega

/-! ## B. Style intervals -/

structure Sp where
  f : Nat
  t : Nat
  v : Option Bool

def findCover (a b : Nat) : List Sp → Option Bool
  | [] => none
  | s :: rest =>
    if s.f ≤ a ∧ b ≤ s.t then
      (match s.v with
        | some x => some x
        | none => findCover a b rest)
    else findCover a b rest

/-- Spans are stored oldest first and scanned newest first. -/
def current (spans : List Sp) (a b : Nat) : Bool := (findCover a b spans.reverse).getD false

def toggled (spans : List Sp) (a b : Nat) : List Sp :=
  spans ++ [{ f := a, t := b, v := some (!current spans a b) }]

theorem selection_interval (x y n : Nat) (hx : x ≤ n) (hy : y ≤ n) (hne : x ≠ y) :
    min x y < max x y ∧ max x y ≤ n := by omega

theorem partial_cover_skipped (a b : Nat) (s : Sp) (rest : List Sp)
    (h : ¬ (s.f ≤ a ∧ b ≤ s.t)) : findCover a b (s :: rest) = findCover a b rest := by
  simp [findCover, h]

theorem absent_attribute_skipped (a b : Nat) (s : Sp) (rest : List Sp)
    (h : s.f ≤ a ∧ b ≤ s.t) (hv : s.v = none) : findCover a b (s :: rest) = findCover a b rest := by
  simp [findCover, h, hv]

theorem explicit_false_counts (a b : Nat) (s : Sp) (rest : List Sp)
    (h : s.f ≤ a ∧ b ≤ s.t) (hv : s.v = some false) : findCover a b (s :: rest) = some false := by
  simp [findCover, h, hv]

theorem toggle_inverts (spans : List Sp) (a b : Nat) :
    current (toggled spans a b) a b = !current spans a b := by
  simp [current, toggled, findCover]

theorem toggle_twice (spans : List Sp) (a b : Nat) :
    current (toggled (toggled spans a b) a b) a b = current spans a b := by
  rw [toggle_inverts, toggle_inverts]
  simp

/-- Position mapping through the cut [f, t) replaced by k bytes (document
    `edit_map_pos`); `tie` is the result for a position strictly inside the cut
    or at an empty cut: f for Before, f + k for After. -/
def mapCore (f t k p tie : Nat) : Nat :=
  if p < f then p
  else if t < p then p - (t - f) + k
  else if f < t ∧ p = f then f
  else if f < t ∧ p = t then f + k
  else tie

def mapAfter (f t k p : Nat) : Nat := mapCore f t k p (f + k)

def mapBefore (f t k p : Nat) : Nat := mapCore f t k p f

/-- A noninclusive span survives iff its mapped start is below its mapped end. -/
def keepSpan (f t k a b : Nat) : Prop := mapAfter f t k a < mapBefore f t k b

/-- An inclusive span maps its end with After as well. -/
def keepSpanIncl (f t k a b : Nat) : Prop := mapAfter f t k a < mapAfter f t k b

theorem mapAfter_le (f t k n p : Nat) (hft : f ≤ t) (htn : t ≤ n) (hp : p ≤ n) :
    mapAfter f t k p ≤ n - (t - f) + k := by
  unfold mapAfter mapCore
  repeat' split
  all_goals omega

theorem mapBefore_le (f t k n p : Nat) (hft : f ≤ t) (htn : t ≤ n) (hp : p ≤ n) :
    mapBefore f t k p ≤ n - (t - f) + k := by
  unfold mapBefore mapCore
  repeat' split
  all_goals omega

theorem mapBefore_le_mapAfter (f t k p : Nat) : mapBefore f t k p ≤ mapAfter f t k p := by
  unfold mapBefore mapAfter mapCore
  repeat' split
  all_goals omega

/-- A survivor is nonempty and bounded by the new text length. -/
theorem survivor_bounded (f t k n a b : Nat) (hft : f ≤ t) (htn : t ≤ n) (hb : b ≤ n)
    (h : keepSpan f t k a b) :
    mapAfter f t k a < mapBefore f t k b ∧ mapBefore f t k b ≤ n - (t - f) + k :=
  ⟨h, mapBefore_le f t k n b hft htn hb⟩

/-- Inclusive survivors are bounded too. -/
theorem survivor_incl_bounded (f t k n a b : Nat) (hft : f ≤ t) (htn : t ≤ n) (hb : b ≤ n)
    (h : keepSpanIncl f t k a b) :
    mapAfter f t k a < mapAfter f t k b ∧ mapAfter f t k b ≤ n - (t - f) + k :=
  ⟨h, mapAfter_le f t k n b hft htn hb⟩

/-- A span lying inside a nonempty cut that is replaced by nothing collapses. -/
theorem collapse_removed (f t k a b : Nat) (h1 : f ≤ a) (h2 : a < b) (h3 : b ≤ t)
    (_h4 : f < t) (hk : k = 0) : ¬ keepSpan f t k a b := by
  unfold keepSpan mapAfter mapBefore mapCore
  repeat' split
  all_goals omega

/-! ## C. Tagged history stacks -/

structure Ent where
  isText : Bool
  tag : Nat

/-- Text entries of a rich stack. -/
def textCount : List Ent → Nat
  | [] => 0
  | e :: es => (if e.isText then 1 else 0) + textCount es

/-- Tags of the Text entries, newest first, for a stack stored oldest first. -/
def tagsNew : List Ent → List Nat
  | [] => []
  | e :: es => tagsNew es ++ (if e.isText then [e.tag] else [])

theorem tagsNew_append (a b : List Ent) : tagsNew (a ++ b) = tagsNew b ++ tagsNew a := by
  induction a with
  | nil => simp [tagsNew]
  | cons e es ih =>
    simp only [List.cons_append, tagsNew, ih, List.append_assoc]

theorem tagsNew_length (l : List Ent) : (tagsNew l).length = textCount l := by
  induction l with
  | nil => simp [tagsNew, textCount]
  | cons e es ih =>
    simp only [tagsNew, textCount, List.length_append, ih]
    split <;> simp [Nat.add_comm]

/-- `trim d`: Rust's `while count(Text) > d { pop_front }` over an oldest-first stack. -/
def trim (d : Nat) : List Ent → List Ent
  | [] => []
  | e :: es => if d < textCount (e :: es) then trim d es else e :: es

theorem trim_suffix (d : Nat) : ∀ l : List Ent, ∃ p, p ++ trim d l = l := by
  intro l
  induction l with
  | nil => exact ⟨[], by simp [trim]⟩
  | cons e es ih =>
    by_cases h : d < textCount (e :: es)
    · obtain ⟨p, hp⟩ := ih
      refine ⟨e :: p, ?_⟩
      simp only [trim, ite_eq_left h, List.cons_append, hp]
    · refine ⟨[], ?_⟩
      simp only [trim, ite_eq_right h, List.nil_append]

theorem trim_noop (d : Nat) : ∀ l : List Ent, textCount l ≤ d → trim d l = l := by
  intro l
  cases l with
  | nil => intro _; simp [trim]
  | cons e es =>
    intro h
    have hn : ¬ d < textCount (e :: es) := by omega
    simp only [trim, ite_eq_right hn]

theorem textCount_trim_le (d : Nat) : ∀ l : List Ent, textCount (trim d l) ≤ d := by
  intro l
  induction l with
  | nil => simp [trim, textCount]
  | cons e es ih =>
    by_cases h : d < textCount (e :: es)
    · simp only [trim, ite_eq_left h]; exact ih
    · simp only [trim, ite_eq_right h]; omega

/-- Trimming stops immediately at the bound. -/
theorem trim_exact (d : Nat) : ∀ l : List Ent, d < textCount l → textCount (trim d l) = d := by
  intro l
  induction l with
  | nil => intro h; simp [textCount] at h
  | cons e es ih =>
    intro hd
    simp only [trim, ite_eq_left hd]
    by_cases h2 : d < textCount es
    · exact ih h2
    · rw [trim_noop d es (by omega)]
      simp only [textCount] at hd
      split at hd <;> omega

/-- Capping to the newest `n` entries drops from the front. -/
def capFront (n : Nat) (l : List Ent) : List Ent := l.drop (l.length - n)

theorem capFront_suffix (n : Nat) (l : List Ent) : ∃ p, p ++ capFront n l = l :=
  ⟨l.take (l.length - n), List.take_append_drop _ _⟩

theorem capFront_length (n : Nat) (l : List Ent) : (capFront n l).length ≤ n := by
  simp only [capFront, List.length_drop]
  omega

/-- `Pre a c`: `a` is a prefix of the newest-first core tag list `c`. -/
def Pre : List Nat → List Nat → Prop
  | [], _ => True
  | _ :: _, [] => False
  | a :: as, b :: bs => a = b ∧ Pre as bs

theorem Pre_append (a b : List Nat) : Pre a (a ++ b) := by
  induction a with
  | nil => simp [Pre]
  | cons x xs ih => simp only [List.cons_append]; exact ⟨rfl, ih⟩

theorem Pre_cons (x : Nat) (a c : List Nat) (h : Pre a c) : Pre (x :: a) (x :: c) := by
  exact ⟨rfl, h⟩

theorem Pre_trans : ∀ (a b c : List Nat), Pre a b → Pre b c → Pre a c := by
  intro a
  induction a with
  | nil => intro b c _ _; simp [Pre]
  | cons x xs ih =>
    intro b c hab hbc
    cases b with
    | nil => simp [Pre] at hab
    | cons y ys =>
      cases c with
      | nil => simp [Pre] at hbc
      | cons z zs =>
        simp only [Pre] at hab hbc ⊢
        exact ⟨hab.1.trans hbc.1, ih ys zs hab.2 hbc.2⟩

theorem Pre_take (a : List Nat) : ∀ (l : List Nat) (m : Nat), Pre a l → a.length ≤ m → Pre a (l.take m) := by
  induction a with
  | nil => intro l m _ _; simp [Pre]
  | cons x xs ih =>
    intro l m h hm
    cases l with
    | nil => simp [Pre] at h
    | cons y ys =>
      cases m with
      | zero => simp at hm
      | succ m' =>
        simp only [Pre] at h
        simp only [List.take_succ_cons, Pre]
        simp only [List.length_cons] at hm
        exact ⟨h.1, ih ys m' h.2 (by omega)⟩

/-- The Text projection of a rich stack pairs with the reachable core prefix. -/
def Paired (r : List Ent) (c : List Nat) : Prop := Pre (tagsNew r) c

theorem paired_suffix {p s r : List Ent} {c : List Nat} (h : p ++ s = r) (hp : Paired r c) :
    Paired s c := by
  subst h
  unfold Paired at hp ⊢
  rw [tagsNew_append] at hp
  exact Pre_trans _ _ _ (Pre_append _ _) hp

theorem paired_push_text {r : List Ent} {c : List Nat} (x : Nat) (h : Paired r c) :
    Paired (r ++ [⟨true, x⟩]) (x :: c) := by
  unfold Paired at h ⊢
  have e : tagsNew [(⟨true, x⟩ : Ent)] = [x] := by simp [tagsNew]
  rw [tagsNew_append, e]
  exact Pre_cons x _ _ h

theorem paired_push_format {r : List Ent} {c : List Nat} (y : Nat) (h : Paired r c) :
    Paired (r ++ [⟨false, y⟩]) c := by
  unfold Paired at h ⊢
  have e : tagsNew [(⟨false, y⟩ : Ent)] = [] := by simp [tagsNew]
  rw [tagsNew_append, e]
  simpa using h

theorem paired_core_evict {r : List Ent} {c : List Nat} (m : Nat) (h : Paired r c)
    (hm : textCount r ≤ m) : Paired r (c.take m) := by
  unfold Paired at h ⊢
  exact Pre_take _ _ _ h (by rw [tagsNew_length]; exact hm)

/-- An undo of the newest Text entry finds its partner at the core top. -/
theorem undo_text_step {ru : List Ent} {x : Nat} {cu : List Nat}
    (h : Paired (ru ++ [⟨true, x⟩]) cu) : ∃ cu', cu = x :: cu' ∧ Paired ru cu' := by
  unfold Paired at h
  have e : tagsNew [(⟨true, x⟩ : Ent)] = [x] := by simp [tagsNew]
  rw [tagsNew_append, e] at h
  cases cu with
  | nil => simp [Pre] at h
  | cons y ys =>
    simp only [List.singleton_append, Pre] at h
    obtain ⟨h1, h2⟩ := h
    exact ⟨ys, by rw [h1], h2⟩

/-- Under the invariant a Text entry never lacks a core partner. -/
theorem no_missing_partner {r : List Ent} {x : Nat} (h : Paired (r ++ [⟨true, x⟩]) []) : False := by
  obtain ⟨cu', hc, _⟩ := undo_text_step h
  exact absurd hc (by simp)

/-- Reachable undo of a Text entry: the core entry popped from undo is exactly
    the one the redo stack then holds, and both sides stay paired. Redo is the
    same statement with the roles of the stacks exchanged. -/
theorem exchange_text {ru rr : List Ent} {cu cr : List Nat} {x : Nat}
    (hu : Paired (ru ++ [⟨true, x⟩]) cu) (hr : Paired rr cr) :
    ∃ cu', cu = x :: cu' ∧ Paired ru cu' ∧ Paired (rr ++ [⟨true, x⟩]) (x :: cr) := by
  obtain ⟨cu', hc, hp⟩ := undo_text_step hu
  exact ⟨cu', hc, hp, paired_push_text x hr⟩

/-- Moving a Format entry between stacks changes neither core stack. -/
theorem exchange_format {ru rr : List Ent} {cu cr : List Nat} {y : Nat}
    (hu : Paired (ru ++ [⟨false, y⟩]) cu) (hr : Paired rr cr) :
    Paired ru cu ∧ Paired (rr ++ [⟨false, y⟩]) cr := by
  refine ⟨?_, paired_push_format y hr⟩
  unfold Paired at hu ⊢
  have e : tagsNew [(⟨false, y⟩ : Ent)] = [] := by simp [tagsNew]
  rw [tagsNew_append, e] at hu
  simpa using hu

structure St where
  ru : List Ent
  rr : List Ent
  cu : List Nat
  cr : List Nat

@[irreducible] def RICH_MAX : Nat := 1000

/-- `record_format`: push to undo, clear redo, cap at the front; the core is not touched. -/
def formatStep (s : St) (y : Nat) : St :=
  { s with ru := capFront RICH_MAX (s.ru ++ [⟨false, y⟩]), rr := [] }

theorem formatStep_core (s : St) (y : Nat) :
    (formatStep s y).cu = s.cu ∧ (formatStep s y).cr = s.cr := ⟨rfl, rfl⟩

theorem formatStep_clears_redo (s : St) (y : Nat) : (formatStep s y).rr = [] := rfl

theorem formatStep_cap (s : St) (y : Nat) : (formatStep s y).ru.length ≤ RICH_MAX :=
  capFront_length _ _

theorem formatStep_paired (s : St) (y : Nat) (h : Paired s.ru s.cu) :
    Paired (formatStep s y).ru (formatStep s y).cu ∧ Paired (formatStep s y).rr (formatStep s y).cr := by
  refine ⟨?_, by simp [formatStep, Paired, tagsNew, Pre]⟩
  obtain ⟨p, hp⟩ := capFront_suffix RICH_MAX (s.ru ++ [⟨false, y⟩])
  exact paired_suffix hp (paired_push_format y h)

/-- A core push of tag `x` keeping at most `m` entries (arbitrary eviction of the
    oldest), a rich Text push, the cap and the reconcile of the undo side; both
    redo sides are cleared. -/
def textStep (s : St) (x m : Nat) : St :=
  { ru := trim ((x :: s.cu).take m).length (capFront RICH_MAX (s.ru ++ [⟨true, x⟩]))
    rr := []
    cu := (x :: s.cu).take m
    cr := [] }

theorem textStep_paired (s : St) (x m : Nat) (h : Paired s.ru s.cu) :
    Paired (textStep s x m).ru (textStep s x m).cu ∧ Paired (textStep s x m).rr (textStep s x m).cr := by
  refine ⟨?_, by simp [textStep, Paired, tagsNew, Pre]⟩
  have h1 : Paired (s.ru ++ [⟨true, x⟩]) (x :: s.cu) := paired_push_text x h
  obtain ⟨p1, hp1⟩ := capFront_suffix RICH_MAX (s.ru ++ [⟨true, x⟩])
  have h2 := paired_suffix hp1 h1
  obtain ⟨p2, hp2⟩ := trim_suffix ((x :: s.cu).take m).length (capFront RICH_MAX (s.ru ++ [⟨true, x⟩]))
  have h3 := paired_suffix hp2 h2
  have hle : textCount (trim ((x :: s.cu).take m).length (capFront RICH_MAX (s.ru ++ [⟨true, x⟩]))) ≤ m := by
    have a := textCount_trim_le ((x :: s.cu).take m).length (capFront RICH_MAX (s.ru ++ [⟨true, x⟩]))
    have b := List.length_take_le m (x :: s.cu)
    omega
  exact paired_core_evict m h3 hle

theorem textStep_clears_redo (s : St) (x m : Nat) :
    (textStep s x m).rr = [] ∧ (textStep s x m).cr = [] := ⟨rfl, rfl⟩

/-- Push detection (`edit_pushes_history`). -/
def pushes (returned record : Bool) (f t k : Nat) : Bool :=
  returned && record && (decide (f ≠ t) || decide (k ≠ 0))

theorem pushes_iff (returned record : Bool) (f t k : Nat) :
    pushes returned record f t k = true ↔ returned = true ∧ record = true ∧ (f ≠ t ∨ k ≠ 0) := by
  simp [pushes, Bool.and_eq_true, Bool.or_eq_true, and_assoc]

theorem pushes_empty_edit (returned record : Bool) (f : Nat) :
    pushes returned record f f 0 = false := by
  simp [pushes]

end Emaki.Commands
