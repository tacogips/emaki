/-
  Paint.lean: exact models behind `odin/diagram_view`.

  Scope. Every statement is about unbounded `Nat`, `Int` and `List` values.

  1. Draw ordering (frame.odin, view.odin). Items are ranked by their unique (z, id) rank,
     the spatial query returns them ascending, and visibility only removes items. Each
     kept item expands into a contiguous group of operations; the grid is a prefix and the
     previews a suffix. The theorems say filtering and expanding keep the lexicographic
     order of (phase, item rank, operation index), so grouped spans reproduce the sequence.
  2. Limits (types.odin `Limits`, frame.odin `charge`, `push_span`, view.odin
     `validate_frame`). A checked append and a checked product guard bound every prefix,
     range end and aggregate; a rejected candidate leaves the published sequence unchanged.
  3. Selection handle inverse (view.odin `pick_handle`, `handle_screen_centers`). Projecting
     a world coordinate with positive zoom and removing origin, dividing by zoom and adding
     the pan back is the identity, transposing a rotation recovers the local offset, and the
     rotate handle sits exactly the constant screen distance beyond north.

  4. Reconciliation with the Odin guards (round 2). `pushSp`/`flatSp`/`spansOf` model
     `push_span` with the three operation kinds: expanding the coalesced spans reproduces
     the exact flat sequence, every span is non-empty, there are never more spans than
     operations, and per-kind span totals equal per-kind operation counts (the tiling
     checked by `validate_frame`). `addOk`/`mulOk`/`chargeStep` are the guards of
     `checked_add`, `checked_mul` and `charge` (frame.odin; also used by `scene_build` and
     `sprite_acquire`; `build_grid` applies the `mulOk` form). `afterSpan`/`seen` model the
     scissor state of `view_encode`: with the restore after every sprite span, no later
     span, quads included, ever sees a narrow scissor. `handle_inverse` composes the whole
     handle chain, and `rotate_displacement` / `rotate_screen_distance_sq` include the
     rotation: the rotate handle is exactly 24 screen points from the north point.

  Not covered: floating point rounding, trigonometry, string ordering (bytewise ranks are
  modelled by `Nat`), allocation, ownership, the 4 x 4 coverage lattice and Metal state.
  Those are tested in cpu_test.odin and gpu_test.odin. Hypotheses that mention positive
  zoom, `c*c + s*s = 1` and `off * z = 24` are the exact-arithmetic images of the Odin
  guards (`validate_input` zoom range, unit rotation from `sin`/`cos`,
  `ROTATE_HANDLE_OFFSET_PX / zoom`).

  No `sorry`, no `axiom`, no placeholders. Arithmetic is closed by `omega`; nonlinear steps
  state their distributed form first.
-/

namespace Emaki.DiagramView

/-! ## 1. Ordering -/

/-- Strictly ascending list: every element is below all later ones. -/
inductive Asc : List Nat → Prop
  | nil : Asc []
  | cons (a : Nat) (l : List Nat) : (∀ b, b ∈ l → a < b) → Asc l → Asc (a :: l)

/-- Keeps the items a predicate accepts, in order (visibility filtering). -/
def keep (p : Nat → Bool) : List Nat → List Nat
  | [] => []
  | a :: l => if p a = true then a :: keep p l else keep p l

theorem mem_keep (p : Nat → Bool) (b : Nat) : ∀ l : List Nat, b ∈ keep p l → b ∈ l
  | [], h => absurd h (by simp [keep])
  | a :: l, h => by
    by_cases hp : p a = true
    · have e : keep p (a :: l) = a :: keep p l := by simp [keep, hp]
      rw [e] at h
      rcases List.mem_cons.mp h with h | h
      · exact List.mem_cons.mpr (Or.inl h)
      · exact List.mem_cons.mpr (Or.inr (mem_keep p b l h))
    · have e : keep p (a :: l) = keep p l := by simp [keep, hp]
      rw [e] at h
      exact List.mem_cons.mpr (Or.inr (mem_keep p b l h))

/-- Filtering ranked, unique, ascending items keeps them ascending. -/
theorem asc_keep (p : Nat → Bool) : ∀ l : List Nat, Asc l → Asc (keep p l)
  | [], _ => Asc.nil
  | a :: l, h => by
    cases h with
    | cons _ _ h1 h2 =>
      have ih := asc_keep p l h2
      by_cases hp : p a = true
      · have e : keep p (a :: l) = a :: keep p l := by simp [keep, hp]
        rw [e]
        exact Asc.cons a (keep p l) (fun b hb => h1 b (mem_keep p b l hb)) ih
      · have e : keep p (a :: l) = keep p l := by simp [keep, hp]
        rw [e]
        exact ih

/-- A paint operation tag: phase (0 grid, 1 items, 2 previews), item rank, operation index. -/
structure K where
  ph : Nat
  r : Nat
  s : Nat

/-- Lexicographic order of tags. -/
def K.lt (a b : K) : Prop :=
  a.ph < b.ph ∨ (a.ph = b.ph ∧ (a.r < b.r ∨ (a.r = b.r ∧ a.s < b.s)))

/-- Strictly ascending list of tags. -/
inductive KAsc : List K → Prop
  | nil : KAsc []
  | cons (a : K) (l : List K) : (∀ b, b ∈ l → K.lt a b) → KAsc l → KAsc (a :: l)

/-- The `n` operations of one group, indices `i, i+1, ...`. -/
def grp (ph r i : Nat) : Nat → List K
  | 0 => []
  | n + 1 => ⟨ph, r, i⟩ :: grp ph r (i + 1) n

theorem mem_grp (ph r : Nat) (x : K) :
    ∀ (n i : Nat), x ∈ grp ph r i n → x.ph = ph ∧ x.r = r ∧ i ≤ x.s
  | 0, i, h => by simp [grp] at h
  | n + 1, i, h => by
    have e : grp ph r i (n + 1) = ⟨ph, r, i⟩ :: grp ph r (i + 1) n := rfl
    rw [e] at h
    rcases List.mem_cons.mp h with h | h
    · subst h
      exact And.intro rfl (And.intro rfl (Nat.le_refl i))
    · obtain ⟨h1, h2, h3⟩ := mem_grp ph r x n (i + 1) h
      exact And.intro h1 (And.intro h2 (by omega))

theorem kasc_grp (ph r : Nat) : ∀ (n i : Nat), KAsc (grp ph r i n)
  | 0, _ => KAsc.nil
  | n + 1, i => by
    have e : grp ph r i (n + 1) = ⟨ph, r, i⟩ :: grp ph r (i + 1) n := rfl
    rw [e]
    refine KAsc.cons ⟨ph, r, i⟩ (grp ph r (i + 1) n) ?_ (kasc_grp ph r n (i + 1))
    intro b hb
    obtain ⟨h1, h2, h3⟩ := mem_grp ph r b n (i + 1) hb
    exact Or.inr (And.intro h1.symm (Or.inr (And.intro h2.symm (Nat.lt_of_lt_of_le (Nat.lt_succ_self i) h3))))

/-- Appending ascending lists whose members are pairwise ordered stays ascending. -/
theorem kasc_append : ∀ (xs ys : List K), KAsc xs → KAsc ys →
    (∀ x, x ∈ xs → ∀ y, y ∈ ys → K.lt x y) → KAsc (xs ++ ys)
  | [], ys, _, hy, _ => by simpa using hy
  | x :: xs, ys, hx, hy, hc => by
    cases hx with
    | cons _ _ hx1 hx2 =>
      have e : (x :: xs) ++ ys = x :: (xs ++ ys) := rfl
      rw [e]
      refine KAsc.cons x (xs ++ ys) ?_
        (kasc_append xs ys hx2 hy (fun a ha y hy' => hc a (List.mem_cons.mpr (Or.inr ha)) y hy'))
      intro b hb
      rcases List.mem_append.mp hb with h | h
      · exact hx1 b h
      · exact hc x (List.mem_cons.mpr (Or.inl rfl)) b h

/-- Expansion of ranked items: item `r` becomes a contiguous group of `c r` operations. -/
def expand (c : Nat → Nat) : List Nat → List K
  | [] => []
  | r :: l => grp 1 r 0 (c r) ++ expand c l

theorem mem_expand (c : Nat → Nat) (x : K) :
    ∀ l : List Nat, x ∈ expand c l → x.ph = 1 ∧ x.r ∈ l
  | [], h => by simp [expand] at h
  | r :: l, h => by
    have e : expand c (r :: l) = grp 1 r 0 (c r) ++ expand c l := rfl
    rw [e] at h
    rcases List.mem_append.mp h with h | h
    · obtain ⟨h1, h2, _⟩ := mem_grp 1 r x (c r) 0 h
      refine And.intro h1 ?_
      rw [h2]
      exact List.mem_cons.mpr (Or.inl rfl)
    · obtain ⟨h1, h2⟩ := mem_expand c x l h
      exact And.intro h1 (List.mem_cons.mpr (Or.inr h2))

/-- Expanding ascending ranks yields tags in lexicographic order. -/
theorem kasc_expand (c : Nat → Nat) : ∀ l : List Nat, Asc l → KAsc (expand c l)
  | [], _ => KAsc.nil
  | r :: l, h => by
    cases h with
    | cons _ _ h1 h2 =>
      have e : expand c (r :: l) = grp 1 r 0 (c r) ++ expand c l := rfl
      rw [e]
      apply kasc_append
      · exact kasc_grp 1 r (c r) 0
      · exact kasc_expand c l h2
      · intro x hx y hy
        obtain ⟨hx1, hx2, _⟩ := mem_grp 1 r x (c r) 0 hx
        obtain ⟨hy1, hy2⟩ := mem_expand c y l hy
        have h5 := h1 y.r hy2
        unfold K.lt
        omega

/-- The whole sequence: a grid prefix (phase 0), the items, then a preview suffix (phase 2).
    Visibility keeps ranks ascending, so the concatenation stays ascending. -/
theorem sequence_ordered (c : Nat → Nat) (p : Nat → Bool) (l : List Nat)
    (grid pre : List K) (hl : Asc l)
    (hg : KAsc grid) (hgp : ∀ x, x ∈ grid → x.ph = 0)
    (hs : KAsc pre) (hsp : ∀ x, x ∈ pre → x.ph = 2) :
    KAsc (grid ++ (expand c (keep p l) ++ pre)) := by
  have hitems : KAsc (expand c (keep p l)) := kasc_expand c (keep p l) (asc_keep p l hl)
  have hmid : KAsc (expand c (keep p l) ++ pre) := by
    apply kasc_append _ _ hitems hs
    intro x hx y hy
    have h1 := (mem_expand c x (keep p l) hx).1
    have h2 := hsp y hy
    unfold K.lt
    omega
  apply kasc_append _ _ hg hmid
  intro x hx y hy
  have hx0 := hgp x hx
  rcases List.mem_append.mp hy with h | h
  · have h1 := (mem_expand c y (keep p l) h).1
    unfold K.lt
    omega
  · have h2 := hsp y h
    unfold K.lt
    omega

/-! ## 2. Limits -/

/-- Checked append: the result is accepted only when it stays within the ceiling. -/
def checkedAdd (cap a b : Nat) : Option Nat :=
  if a + b ≤ cap then some (a + b) else none

theorem checkedAdd_bound (cap a b r : Nat) (h : checkedAdd cap a b = some r) :
    r = a + b ∧ r ≤ cap := by
  unfold checkedAdd at h
  by_cases hc : a + b ≤ cap
  · simp [hc] at h
    omega
  · simp [hc] at h

/-- Accumulates sizes with the checked append, as `charge` does for every pushed record. -/
def accum (cap : Nat) : Nat → List Nat → Option Nat
  | acc, [] => some acc
  | acc, x :: l => if acc + x ≤ cap then accum cap (acc + x) l else none

/-- Success implies the aggregate equals the sum and never exceeds the ceiling. -/
theorem accum_sound (cap : Nat) : ∀ (l : List Nat) (acc t : Nat), acc ≤ cap →
    accum cap acc l = some t → t = acc + l.sum ∧ t ≤ cap
  | [], acc, t, hacc, h => by
    simp [accum] at h
    subst h
    simp [hacc]
  | x :: l, acc, t, hacc, h => by
    by_cases hc : acc + x ≤ cap
    · have e : accum cap acc (x :: l) = accum cap (acc + x) l := by simp [accum, hc]
      rw [e] at h
      obtain ⟨h1, h2⟩ := accum_sound cap l (acc + x) t hc h
      refine And.intro ?_ h2
      rw [List.sum_cons]
      omega
    · have e : accum cap acc (x :: l) = none := by simp [accum, hc]
      rw [e] at h
      simp at h

/-- Every prefix of an accepted accumulation stays within the ceiling. -/
theorem accum_prefix (cap : Nat) : ∀ (l : List Nat) (acc t : Nat), acc ≤ cap →
    accum cap acc l = some t → ∀ k, acc + (l.take k).sum ≤ cap
  | [], acc, t, hacc, _, k => by simp [hacc]
  | x :: l, acc, t, hacc, h, k => by
    by_cases hc : acc + x ≤ cap
    · have e : accum cap acc (x :: l) = accum cap (acc + x) l := by simp [accum, hc]
      rw [e] at h
      cases k with
      | zero => simpa using hacc
      | succ k =>
        have ih := accum_prefix cap l (acc + x) t hc h k
        rw [List.take_succ_cons, List.sum_cons]
        omega
    · have e : accum cap acc (x :: l) = none := by simp [accum, hc]
      rw [e] at h
      simp at h

/-- The product guard used before narrowing counts: `b = 0 ∨ a ≤ cap / b`. -/
def mulOk (cap a b : Nat) : Bool := b == 0 || decide (a ≤ cap / b)

theorem mulOk_bound (cap a b : Nat) (h : mulOk cap a b = true) : a * b ≤ cap := by
  unfold mulOk at h
  by_cases hb : b = 0
  · subst hb
    simp
  · have hb' : (b == 0) = false := by simp [hb]
    rw [hb'] at h
    simp only [Bool.false_or, decide_eq_true_eq] at h
    calc a * b ≤ (cap / b) * b := Nat.mul_le_mul_right b h
      _ ≤ cap := Nat.div_mul_le_self cap b

/-- A rejected candidate leaves the published sequence as it was. -/
def publish {α : Type} (cur : List α) : Option (List α) → List α
  | none => cur
  | some c => c

theorem rejection_preserves {α : Type} (cur : List α) : publish cur none = cur := rfl

theorem acceptance_replaces {α : Type} (cur c : List α) : publish cur (some c) = c := rfl

/-- Span ranges tile the arrays: contiguous spans with consistent starts end at the sum of
    their counts, so no range end exceeds the array (the `validate_frame` check). -/
def spanEnd : Nat → List Nat → Nat
  | first, [] => first
  | first, c :: cs => spanEnd (first + c) cs

theorem spanEnd_eq (cs : List Nat) : ∀ first, spanEnd first cs = first + cs.sum := by
  induction cs with
  | nil => intro first; simp [spanEnd]
  | cons c cs ih =>
    intro first
    simp only [spanEnd, ih, List.sum_cons]
    omega

/-! ## 3. Selection handle inverse -/

/-- Logical position of a world coordinate: origin + (world - pan) * zoom. -/
def toScreen (o p z w : Int) : Int := o + (w - p) * z

/-- Pointer inversion: remove the origin, divide by zoom, restore the pan. -/
def toWorld (o p z s : Int) : Int := (s - o) / z + p

/-- With positive zoom the inversion recovers every world coordinate exactly. -/
theorem toWorld_toScreen (o p z w : Int) (hz : 0 < z) :
    toWorld o p z (toScreen o p z w) = w := by
  unfold toWorld toScreen
  have h1 : o + (w - p) * z - o = (w - p) * z := by omega
  rw [h1, Int.mul_ediv_cancel (w - p) (by omega : z ≠ 0)]
  omega

/-- Rotating a local offset (x, y) by the pair (c, s). -/
def rotX (x y c s : Int) : Int := x * c - y * s
def rotY (x y c s : Int) : Int := x * s + y * c

/-- The transpose rotation recovers x scaled by `c*c + s*s`. -/
theorem unrot_x (x y c s : Int) :
    rotX x y c s * c + rotY x y c s * s = x * (c * c + s * s) := by
  unfold rotX rotY
  have h1 : (x * c - y * s) * c = x * (c * c) - y * (s * c) := by
    rw [Int.sub_mul, Int.mul_assoc, Int.mul_assoc]
  have h2 : (x * s + y * c) * s = x * (s * s) + y * (c * s) := by
    rw [Int.add_mul, Int.mul_assoc, Int.mul_assoc]
  have h3 : x * (c * c + s * s) = x * (c * c) + x * (s * s) := Int.mul_add _ _ _
  have h4 : s * c = c * s := Int.mul_comm _ _
  rw [h1, h2, h3, h4]
  omega

/-- ... and y scaled by the same factor. -/
theorem unrot_y (x y c s : Int) :
    rotY x y c s * c - rotX x y c s * s = y * (c * c + s * s) := by
  unfold rotX rotY
  have h1 : (x * s + y * c) * c = x * (s * c) + y * (c * c) := by
    rw [Int.add_mul, Int.mul_assoc, Int.mul_assoc]
  have h2 : (x * c - y * s) * s = x * (c * s) - y * (s * s) := by
    rw [Int.sub_mul, Int.mul_assoc, Int.mul_assoc]
  have h3 : y * (c * c + s * s) = y * (c * c) + y * (s * s) := Int.mul_add _ _ _
  have h4 : s * c = c * s := Int.mul_comm _ _
  rw [h1, h2, h3, h4]
  omega

/-- For a unit pair the transpose recovers the local offset itself. -/
theorem unrot_unit (x y c s : Int) (hu : c * c + s * s = 1) :
    rotX x y c s * c + rotY x y c s * s = x ∧ rotY x y c s * c - rotX x y c s * s = y := by
  constructor
  · rw [unrot_x, hu]
    omega
  · rw [unrot_y, hu]
    omega

/-- Displacement of the rotate handle: moving the world coordinate by `off`, where the
    painted offset satisfies `off * z = 24` (the 24 point constant divided by zoom), moves the
    screen coordinate by exactly 24. -/
theorem rotate_offset_constant (o p z a off : Int) (h : off * z = 24) :
    toScreen o p z (a + off) - toScreen o p z a = 24 := by
  unfold toScreen
  have h1 : a + off - p = (a - p) + off := by omega
  rw [h1, Int.add_mul]
  omega

/-- A handle square of nine points centered on its projected center covers the center. -/
theorem square_covers_center (c : Int) : c - 4 ≤ c ∧ c ≤ c + 5 := by omega

/-- End to end handle inverse (`handle_screen_centers` then `pick_handle`). A handle sits at
    `center + rot(lx, ly)` in the world. Projecting it with `toScreen`, inverting with
    `toWorld`, subtracting the center and applying the transpose rotation recovers the local
    offset `(lx, ly)` exactly, for every origin, pan, positive zoom and unit rotation. -/
theorem handle_inverse (ox oy px py z cx cy lx ly c s : Int) (hz : 0 < z)
    (hu : c * c + s * s = 1) :
    (toWorld ox px z (toScreen ox px z (cx + rotX lx ly c s)) - cx) * c
        + (toWorld oy py z (toScreen oy py z (cy + rotY lx ly c s)) - cy) * s = lx ∧
    (toWorld oy py z (toScreen oy py z (cy + rotY lx ly c s)) - cy) * c
        - (toWorld ox px z (toScreen ox px z (cx + rotX lx ly c s)) - cx) * s = ly := by
  rw [toWorld_toScreen ox px z _ hz, toWorld_toScreen oy py z _ hz]
  have h1 : cx + rotX lx ly c s - cx = rotX lx ly c s := by omega
  have h2 : cy + rotY lx ly c s - cy = rotY lx ly c s := by omega
  rw [h1, h2]
  exact unrot_unit lx ly c s hu

/-- Moving a world coordinate by `d` moves its screen coordinate by `d * z`. -/
theorem toScreen_delta (o p z a d : Int) :
    toScreen o p z (a + d) - toScreen o p z a = d * z := by
  unfold toScreen
  have h1 : a + d - p = (a - p) + d := by omega
  rw [h1, Int.add_mul]
  omega

/-- The rotate handle is the north point moved by local `(0, -off)`. -/
theorem rotX_up (off c s : Int) : rotX 0 (-off) c s = off * s := by
  unfold rotX
  have h1 : (0 : Int) * c = 0 := Int.zero_mul c
  have h2 : -off * s = -(off * s) := Int.neg_mul off s
  omega

theorem rotY_up (off c s : Int) : rotY 0 (-off) c s = -(off * c) := by
  unfold rotY
  have h1 : (0 : Int) * s = 0 := Int.zero_mul s
  have h2 : -off * c = -(off * c) := Int.neg_mul off c
  omega

/-- With rotation: the rotate handle's screen displacement from the north point is
    `(24 s, -24 c)` whenever `off * z = 24` (`ROTATE_HANDLE_OFFSET_PX / zoom`). -/
theorem rotate_displacement (o p z a off c s : Int) (h : off * z = 24) :
    toScreen o p z (a + rotX 0 (-off) c s) - toScreen o p z a = 24 * s ∧
    toScreen o p z (a + rotY 0 (-off) c s) - toScreen o p z a = -(24 * c) := by
  constructor
  · rw [toScreen_delta, rotX_up]
    have h1 : off * s * z = off * z * s := Int.mul_right_comm off s z
    rw [h1, h]
  · rw [toScreen_delta, rotY_up]
    have h1 : -(off * c) * z = -(off * z * c) := by
      rw [Int.neg_mul, Int.mul_right_comm off c z]
    rw [h1, h]

/-- Squared screen distance of that displacement: `(24 s)^2 + (24 c)^2 = 576` for a unit
    rotation, i.e. exactly 24 points whatever the zoom and rotation. -/
theorem rotate_screen_distance_sq (c s : Int) (hu : c * c + s * s = 1) :
    (24 * s) * (24 * s) + (24 * c) * (24 * c) = 576 := by
  have h1 : (24 * s) * (24 * s) = 24 * (24 * (s * s)) := by
    rw [Int.mul_assoc, Int.mul_left_comm s 24 s]
  have h2 : (24 * c) * (24 * c) = 24 * (24 * (c * c)) := by
    rw [Int.mul_assoc, Int.mul_left_comm c 24 c]
  omega

/-! ## 4. Coalesced spans, checked guards and scissor state -/

/-- A coalesced span: operation kind (0 quads, 1 paths, 2 sprites) and run length. -/
structure Sp where
  kind : Nat
  count : Nat

/-- Spans are stored newest first. Pushing one operation extends the newest span of the same
    kind or opens a new one (`push_span` in frame.odin). -/
def pushSp : List Sp → Nat → List Sp
  | [], k => [Sp.mk k 1]
  | s :: rest, k => if s.kind = k then Sp.mk k (s.count + 1) :: rest else Sp.mk k 1 :: s :: rest

/-- Expansion of spans into the flat operation kinds, newest first. -/
def flatSp : List Sp → List Nat
  | [] => []
  | s :: rest => List.replicate s.count s.kind ++ flatSp rest

/-- Spans built by pushing the operations of `l` oldest to newest (`l` is newest first). -/
def spansOf : List Nat → List Sp
  | [] => []
  | k :: l => pushSp (spansOf l) k

theorem flatSp_push : ∀ (sp : List Sp) (k : Nat), flatSp (pushSp sp k) = k :: flatSp sp
  | [], k => rfl
  | s :: rest, k => by
    have e1 : pushSp (s :: rest) k =
        (if s.kind = k then Sp.mk k (s.count + 1) :: rest else Sp.mk k 1 :: s :: rest) := rfl
    rw [e1]
    by_cases hk : s.kind = k
    · rw [ite_eq_left hk]
      show List.replicate (s.count + 1) k ++ flatSp rest
        = k :: (List.replicate s.count s.kind ++ flatSp rest)
      rw [hk, List.replicate_succ]
      try rfl
    · rw [ite_eq_right hk]
      show List.replicate 1 k ++ (List.replicate s.count s.kind ++ flatSp rest)
        = k :: (List.replicate s.count s.kind ++ flatSp rest)
      rfl

/-- Expanding the coalesced spans reproduces the exact flat operation sequence. -/
theorem flat_spansOf : ∀ l : List Nat, flatSp (spansOf l) = l
  | [] => rfl
  | k :: l => by
    have e : spansOf (k :: l) = pushSp (spansOf l) k := rfl
    rw [e, flatSp_push, flat_spansOf l]

/-- Every span is non-empty (the `validate_frame` check `sp.count < 1`). -/
def AllPos : List Sp → Prop
  | [] => True
  | s :: rest => 1 ≤ s.count ∧ AllPos rest

theorem allPos_push : ∀ (sp : List Sp) (k : Nat), AllPos sp → AllPos (pushSp sp k)
  | [], k, _ => by
    show 1 ≤ 1 ∧ True
    exact And.intro (Nat.le_refl 1) True.intro
  | s :: rest, k, h => by
    have h' : 1 ≤ s.count ∧ AllPos rest := h
    have e1 : pushSp (s :: rest) k =
        (if s.kind = k then Sp.mk k (s.count + 1) :: rest else Sp.mk k 1 :: s :: rest) := rfl
    rw [e1]
    by_cases hk : s.kind = k
    · rw [ite_eq_left hk]
      show 1 ≤ s.count + 1 ∧ AllPos rest
      exact And.intro (Nat.le_add_left 1 s.count) h'.2
    · rw [ite_eq_right hk]
      show 1 ≤ 1 ∧ (1 ≤ s.count ∧ AllPos rest)
      exact And.intro (Nat.le_refl 1) h'

theorem allPos_spansOf : ∀ l : List Nat, AllPos (spansOf l)
  | [] => True.intro
  | k :: l => allPos_push (spansOf l) k (allPos_spansOf l)

/-- Coalescing never creates more spans than operations (the `limits.spans` ceiling is
    reached no earlier than the operation count). -/
theorem length_push : ∀ (sp : List Sp) (k : Nat), (pushSp sp k).length ≤ sp.length + 1
  | [], k => by
    show 1 ≤ 0 + 1
    omega
  | s :: rest, k => by
    have e1 : pushSp (s :: rest) k =
        (if s.kind = k then Sp.mk k (s.count + 1) :: rest else Sp.mk k 1 :: s :: rest) := rfl
    rw [e1]
    by_cases hk : s.kind = k
    · rw [ite_eq_left hk]
      show rest.length + 1 ≤ rest.length + 1 + 1
      omega
    · rw [ite_eq_right hk]
      show rest.length + 1 + 1 ≤ rest.length + 1 + 1
      omega

theorem length_spansOf : ∀ l : List Nat, (spansOf l).length ≤ l.length
  | [] => Nat.le_refl 0
  | k :: l => by
    have e : spansOf (k :: l) = pushSp (spansOf l) k := rfl
    rw [e]
    have h1 := length_push (spansOf l) k
    have h2 := length_spansOf l
    have h3 : (k :: l).length = l.length + 1 := rfl
    omega

/-- Operations of one kind in a flat sequence, and in a span list. -/
def cnt (kd : Nat) : List Nat → Nat
  | [] => 0
  | k :: l => (if k = kd then 1 else 0) + cnt kd l

def sumKind (kd : Nat) : List Sp → Nat
  | [] => 0
  | s :: rest => (if s.kind = kd then s.count else 0) + sumKind kd rest

theorem sumKind_push (kd : Nat) : ∀ (sp : List Sp) (k : Nat),
    sumKind kd (pushSp sp k) = (if k = kd then 1 else 0) + sumKind kd sp
  | [], k => rfl
  | s :: rest, k => by
    have e1 : pushSp (s :: rest) k =
        (if s.kind = k then Sp.mk k (s.count + 1) :: rest else Sp.mk k 1 :: s :: rest) := rfl
    have e2 : sumKind kd (s :: rest) = (if s.kind = kd then s.count else 0) + sumKind kd rest := rfl
    rw [e1, e2]
    by_cases hk : s.kind = k
    · rw [ite_eq_left hk]
      have e3 : sumKind kd (Sp.mk k (s.count + 1) :: rest)
          = (if k = kd then s.count + 1 else 0) + sumKind kd rest := rfl
      rw [e3, hk]
      by_cases hd : k = kd
      · simp only [ite_eq_left hd] <;> omega
      · simp only [ite_eq_right hd] <;> omega
    · rw [ite_eq_right hk]
      have e3 : sumKind kd (Sp.mk k 1 :: s :: rest)
          = (if k = kd then 1 else 0) + sumKind kd (s :: rest) := rfl
      rw [e3, e2]

/-- The per-kind span totals equal the per-kind operation counts, so the three typed arrays
    are tiled exactly by their spans (`q`, `d`, `s` in `validate_frame`). -/
theorem sumKind_spansOf (kd : Nat) : ∀ l : List Nat, sumKind kd (spansOf l) = cnt kd l
  | [] => rfl
  | k :: l => by
    have e : spansOf (k :: l) = pushSp (spansOf l) k := rfl
    have e2 : cnt kd (k :: l) = (if k = kd then 1 else 0) + cnt kd l := rfl
    rw [e, sumKind_push, e2, sumKind_spansOf kd l]

/-- Overflow guard of `checked_add` in frame.odin: `a > max - b` fails. -/
-- Both Odin operands are u64. Bound b before using truncated Nat subtraction.
def addOk (cap a b : Nat) : Bool := decide (b ≤ cap ∧ a ≤ cap - b)

theorem addOk_bound (cap a b : Nat) (h : addOk cap a b = true) : a + b ≤ cap := by
  unfold addOk at h
  simp only [decide_eq_true_eq] at h
  omega

/-- One `charge`: the overflow guard first, then the budget comparison. Success implies the
    exact sum within the budget; any failure leaves the candidate rejected. -/
def chargeStep (U cap acc x : Nat) : Option Nat :=
  if addOk U acc x = true then (if acc + x ≤ cap then some (acc + x) else none) else none

theorem chargeStep_sound (U cap acc x r : Nat) (h : chargeStep U cap acc x = some r) :
    r = acc + x ∧ r ≤ cap ∧ r ≤ U := by
  unfold chargeStep at h
  by_cases h1 : addOk U acc x = true
  · rw [ite_eq_left h1] at h
    by_cases h2 : acc + x ≤ cap
    · rw [ite_eq_left h2] at h
      have hU := addOk_bound U acc x h1
      have hr : acc + x = r := Option.some.inj h
      omega
    · rw [ite_eq_right h2] at h
      simp at h
  · rw [ite_eq_right h1] at h
    simp at h

/-- `frame_fill` charges the candidate once with zero extra bytes before drawing anything, so
    a candidate that draws nothing (empty clip, empty scene, all off-screen) still satisfies
    the retained budget: `candidate_total(b, 0) ≤ retained_bytes`. -/
theorem empty_candidate_within_budget (U cap acc r : Nat)
    (h : chargeStep U cap acc 0 = some r) : acc ≤ cap := by
  obtain ⟨h1, h2, _⟩ := chargeStep_sound U cap acc 0 r h
  omega

/-- `build_previews` checks every preview coordinate (`x y w h rot`, the marquee and the
    preview connector) for finiteness before evaluating any preview. One nonfinite value
    rejects the whole candidate, including pathless shapes. -/
def previewsFinite (fs : List Bool) : Bool := fs.all id

theorem previewsFinite_reject (fs : List Bool) (h : false ∈ fs) : previewsFinite fs = false := by
  unfold previewsFinite
  cases hh : fs.all id with
  | false => rfl
  | true =>
    have := List.all_eq_true.mp hh false h
    simp at this

/-- Scissor state seen by each span in `view_encode`. `true` means a narrow sprite scissor is
    active. Quads never set a scissor. A path span restores the full scissor only when some
    draw is visible. A sprite span ends by restoring the full scissor (the R1 fix), so a
    narrow scissor never reaches a later span. Kinds: 0 quads, 1 paths, 2 sprites. -/
def afterSpan (vis narrow : Bool) : Nat → Bool
  | 0 => narrow
  | 1 => if vis = true then false else narrow
  | _ => false

def seen : Bool → List (Nat × Bool) → List Bool
  | _, [] => []
  | n, (k, v) :: rest => n :: seen (afterSpan v n k) rest

theorem afterSpan_full (v : Bool) (k : Nat) : afterSpan v false k = false := by
  cases k with
  | zero => rfl
  | succ k =>
    cases k with
    | zero => cases v <;> rfl
    | succ _ => rfl

/-- Starting from the full scissor, every span, quads included, sees the full scissor. -/
theorem seen_full : ∀ (l : List (Nat × Bool)) (b : Bool), b ∈ seen false l → b = false
  | [], b, h => by simp [seen] at h
  | (k, v) :: rest, b, h => by
    have e : seen false ((k, v) :: rest) = false :: seen false rest := by
      show false :: seen (afterSpan v false k) rest = false :: seen false rest
      rw [afterSpan_full]
    rw [e] at h
    rcases List.mem_cons.mp h with h | h
    · exact h
    · exact seen_full rest b h

end Emaki.DiagramView
