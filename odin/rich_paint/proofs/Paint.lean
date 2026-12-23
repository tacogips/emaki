/-
  Paint.lean: exact models behind odin/rich_paint (geometry.odin, plan.odin, ledger.odin).

  Scope. Every statement is about unbounded `Int`, `Nat` and `List`. Logical quantities are
  exact signed integer ticks over one common positive denominator, so each comparison is
  the exact-arithmetic image of an Odin guard.

  1. Ordering (geometry.odin `span_append`, `span_expand`; plan.odin phases).
     Appending an operation by extending the last compatible span, or starting a new span,
     expands to the previous operation list followed by exactly that operation, for every
     capacity (including one). Folding it over a list of operations therefore expands to
     that list. Operations carry a per-kind index, so identical draws stay distinguishable.
     Stable removal of empty or fully clipped operations is `List.filter`; it distributes
     over phase and panel concatenation and yields a sublist, so equal keys never cross
     another draw.
  2. Intervals (geometry.odin `rect_intersect`, `box_intersect`). Membership in the half-open
     intersection is membership in every operand, touching intervals share no member,
     intersection is idempotent and contained in the target.
  3. Pixel mapping (Gekko `edge_to_pixel`, used by `rect_pixel_box`). The edge map is
     monotone, clamped to [0, N] and exact on pixel centers. Because it is monotone it
     commutes with max and min, so the quantized intersection of two masks is the
     intersection of the quantized masks. Adjacent masks that share an edge share the
     mapped edge, so they leave no gap and no overlap, in either axis.
  4. Pen quantization (geometry.odin `quantize_pen`): the whole pixel and the phase
     recombine exactly and the phase lies in [0, PHASES).
  5. Decoration strips (plan.odin `build_decorations`): merging touching or overlapping
     intervals is exactly their union.

  Not covered: floating point rounding, CoreText, allocation, ownership, Metal blending
  and rasterization. Those are separate test obligations (gpu_test.odin, pure_test.odin).
  The stateful ledger is modelled in paint.qnt and replayed on the production procedures.

  6. Atlas pages (shelf.odin `shelf_alloc`, atlas.odin `atlas_page_create`): granted
     regions stay inside the page, never overlap earlier regions, the shelf bands tile the
     page from the top and never pass `dim`, the page budget guard cannot overflow.
  7. Page lifetimes (ledger.odin `ledger_reset`): a pinned page is never reset.
  1b. Span capacity: every span built by `span_append` holds 1 .. limit operations.

  No `sorry`, no `axiom`, no placeholders.
-/

namespace Emaki.RichPaint

/-! ## 2. Half-open intervals -/

def In (lo hi x : Int) : Prop := lo ≤ x ∧ x < hi

/-- Membership in the intersection is membership in both operands. -/
theorem inter_mem (a0 a1 b0 b1 x : Int) :
    In (max a0 b0) (min a1 b1) x ↔ In a0 a1 x ∧ In b0 b1 x := by
  unfold In; omega

/-- Viewport, panel, ancestor clip and target: membership in the nested intersection is
    membership in all four. -/
theorem inter4_mem (a0 a1 b0 b1 c0 c1 d0 d1 x : Int) :
    In (max a0 (max b0 (max c0 d0))) (min a1 (min b1 (min c1 d1))) x ↔
      In a0 a1 x ∧ In b0 b1 x ∧ In c0 c1 x ∧ In d0 d1 x := by
  unfold In; omega

/-- Touching intervals (one ends where the other starts or earlier) share no member. -/
theorem inter_touching (a0 a1 b0 b1 x : Int) (h : a1 ≤ b0) :
    ¬ In (max a0 b0) (min a1 b1) x := by
  unfold In; omega

/-- An empty operand gives an empty intersection. -/
theorem inter_empty_operand (a0 a1 b0 b1 x : Int) (h : a1 ≤ a0) :
    ¬ In (max a0 b0) (min a1 b1) x := by
  unfold In; omega

theorem inter_idem (a0 a1 x : Int) : In (max a0 a0) (min a1 a1) x ↔ In a0 a1 x := by
  unfold In; omega

/-- The intersection with the target [0, L) is contained in the target. -/
theorem inter_in_target (a0 a1 L x : Int) (h : In (max a0 0) (min a1 L) x) : In 0 L x := by
  unfold In at *; omega

/-! ## 3. Pixel mapping -/

/-- Ceiling division by a positive divisor. -/
def cdiv (a b : Int) : Int := -((-a) / b)

theorem cdiv_le_iff (a b j : Int) (hb : 0 < b) : cdiv a b ≤ j ↔ a ≤ j * b := by
  have h : -j ≤ (-a) / b ↔ -j * b ≤ -a := Int.le_ediv_iff_mul_le hb
  have h2 : -j * b = -(j * b) := Int.neg_mul j b
  unfold cdiv
  generalize (-a) / b = q at h ⊢
  omega

theorem cdiv_mono (a1 a2 b : Int) (hb : 0 < b) (h : a1 ≤ a2) : cdiv a1 b ≤ cdiv a2 b := by
  have h1 := cdiv_le_iff a2 b (cdiv a2 b) hb
  have h2 := cdiv_le_iff a1 b (cdiv a2 b) hb
  omega

/-- `edge_to_pixel`: the first pixel whose center is not left of edge `e` (ticks over `L`),
    `clamp (ceil (e * N / L - 1/2)) 0 N`, with the ceiling over the common denominator `2 L`. -/
def pixEdge (e L N : Int) : Int := min (max (cdiv (2 * e * N - L) (2 * L)) 0) N

/-- Numerator of the center of pixel `j` over the denominator `2 N`: `(2 j + 1) L`. -/
def ctrNum (L j : Int) : Int := j * (2 * L) + L

theorem pixEdge_range (e L N : Int) (hN : 0 ≤ N) : 0 ≤ pixEdge e L N ∧ pixEdge e L N ≤ N := by
  unfold pixEdge; omega

theorem pixEdge_le_iff (e L N j : Int) (hL : 0 < L) (hj0 : 0 ≤ j) (hjN : j < N) :
    pixEdge e L N ≤ j ↔ 2 * e * N ≤ ctrNum L j := by
  have h := cdiv_le_iff (2 * e * N - L) (2 * L) j (by omega)
  unfold pixEdge ctrNum
  omega

theorem pixEdge_mono (e1 e2 L N : Int) (hL : 0 < L) (hN : 0 ≤ N) (h : e1 ≤ e2) :
    pixEdge e1 L N ≤ pixEdge e2 L N := by
  have h1 : 2 * e1 * N ≤ 2 * e2 * N := Int.mul_le_mul_of_nonneg_right (by omega) hN
  have h2 := cdiv_mono (2 * e1 * N - L) (2 * e2 * N - L) (2 * L) (by omega) (by omega)
  unfold pixEdge
  omega

/-- The pixel `j` has its center inside the half-open interval `[lo, hi)` over `L`. -/
def Covered (lo hi L N j : Int) : Prop :=
  2 * lo * N ≤ ctrNum L j ∧ ctrNum L j < 2 * hi * N

/-- Mapping both edges covers exactly the pixels whose centers are covered. -/
theorem span_exact (lo hi L N j : Int) (hL : 0 < L) (hj0 : 0 ≤ j) (hjN : j < N) :
    (pixEdge lo L N ≤ j ∧ j < pixEdge hi L N) ↔ Covered lo hi L N j := by
  have h1 := pixEdge_le_iff lo L N j hL hj0 hjN
  have h2 := pixEdge_le_iff hi L N j hL hj0 hjN
  unfold Covered
  omega

/-- A monotone map commutes with `max`: the edge of the larger logical edge is the larger
    mapped edge. -/
theorem pixEdge_max (e1 e2 L N : Int) (hL : 0 < L) (hN : 0 ≤ N) :
    pixEdge (max e1 e2) L N = max (pixEdge e1 L N) (pixEdge e2 L N) := by
  rcases Int.le_total e1 e2 with h | h
  · have hm := pixEdge_mono e1 e2 L N hL hN h
    have hx : max e1 e2 = e2 := by omega
    rw [hx]; omega
  · have hm := pixEdge_mono e2 e1 L N hL hN h
    have hx : max e1 e2 = e1 := by omega
    rw [hx]; omega

theorem pixEdge_min (e1 e2 L N : Int) (hL : 0 < L) (hN : 0 ≤ N) :
    pixEdge (min e1 e2) L N = min (pixEdge e1 L N) (pixEdge e2 L N) := by
  rcases Int.le_total e1 e2 with h | h
  · have hm := pixEdge_mono e1 e2 L N hL hN h
    have hx : min e1 e2 = e1 := by omega
    rw [hx]; omega
  · have hm := pixEdge_mono e2 e1 L N hL hN h
    have hx : min e1 e2 = e2 := by omega
    rw [hx]; omega

/-- Quantized intersection: the pixel box of the intersection of two masks is the
    intersection of their pixel boxes (per axis; the two axes are independent). -/
theorem quantized_inter (a0 a1 b0 b1 L N x : Int) (hL : 0 < L) (hN : 0 ≤ N) :
    In (pixEdge (max a0 b0) L N) (pixEdge (min a1 b1) L N) x ↔
      In (pixEdge a0 L N) (pixEdge a1 L N) x ∧ In (pixEdge b0 L N) (pixEdge b1 L N) x := by
  rw [pixEdge_max a0 b0 L N hL hN, pixEdge_min a1 b1 L N hL hN]
  unfold In; omega

/-- Mapped boxes stay inside the target pixels [0, N). -/
theorem box_in_target (lo hi L N x : Int) (hN : 0 ≤ N) (h : In (pixEdge lo L N) (pixEdge hi L N) x) :
    In 0 N x := by
  have h1 := pixEdge_range lo L N hN
  have h2 := pixEdge_range hi L N hN
  unfold In at *; omega

/-- Two masks that share the logical edge `m` (a ≤ m ≤ b) share the mapped edge: their
    pixel boxes never overlap and their union is the box of the union, so adjacent panels
    leave no seam and no double coverage. -/
theorem adjacent_masks (a m b L N x : Int) (hL : 0 < L) (hN : 0 ≤ N) (h1 : a ≤ m) (h2 : m ≤ b) :
    ¬ (In (pixEdge a L N) (pixEdge m L N) x ∧ In (pixEdge m L N) (pixEdge b L N) x) ∧
    ((In (pixEdge a L N) (pixEdge m L N) x ∨ In (pixEdge m L N) (pixEdge b L N) x) ↔
      In (pixEdge a L N) (pixEdge b L N) x) := by
  have e1 := pixEdge_mono a m L N hL hN h1
  have e2 := pixEdge_mono m b L N hL hN h2
  unfold In
  omega

/-- Empty and reversed intervals never reach Metal: a reversed mapped box has no member. -/
theorem reversed_box_empty (l r x : Int) (h : r ≤ l) : ¬ In l r x := by
  unfold In; omega

/-! ## 4. Pen quantization -/

/-- With the pen rounded to quarter pixels `q = floor (4 p + 1/2)`, the whole pixel `q / 4`
    and the phase `q % 4` recombine exactly and the phase lies in [0, 4). -/
theorem pen_quantization (q : Int) :
    0 ≤ q % 4 ∧ q % 4 < 4 ∧ (q / 4) * 4 + q % 4 = q := by
  omega

/-! ## 5. Decoration strips -/

/-- Merging two touching or overlapping strips is exactly their union. -/
theorem strip_merge (a z c w x : Int) (ht1 : c ≤ z) (ht2 : a ≤ w) :
    In (min a c) (max z w) x ↔ In a z x ∨ In c w x := by
  unfold In; omega

/-- A gap is never bridged by the merge condition: if the new strip starts after the
    running one ends, the condition fails, so a separate strip is started. -/
theorem gap_not_merged (z c : Int) (h : z < c) : ¬ (c ≤ z) := by
  omega

/-! ## 1. Ordering -/

inductive Kind where
  | quad
  | sprite
  | media
  deriving DecidableEq, Repr

/-- One operation: its kind and its index within the kind's slab. The index makes
    identical draws distinguishable. -/
structure Op where
  kind : Kind
  idx : Nat
  deriving DecidableEq, Repr

structure Span where
  kind : Kind
  first : Nat
  count : Nat
  deriving DecidableEq, Repr

def expandSpan (s : Span) : List Op :=
  (List.range s.count).map (fun k => ⟨s.kind, s.first + k⟩)

/-- The span list of one panel with its last span held apart. -/
structure Acc where
  done : List Span
  last : Option Span

def Acc.empty : Acc := ⟨[], none⟩

def Acc.expand (a : Acc) : List Op :=
  a.done.flatMap expandSpan ++ (match a.last with
    | some s => expandSpan s
    | none => [])

/-- `span_append`: extend the last span when it has the same kind, ends exactly at `i` and
    holds fewer than `limit` operations; otherwise start a new span. -/
def appendOp (a : Acc) (k : Kind) (i limit : Nat) : Acc :=
  match a.last with
  | none => { a with last := some ⟨k, i, 1⟩ }
  | some s =>
    if s.kind = k ∧ s.first + s.count = i ∧ s.count < limit then
      { a with last := some { s with count := s.count + 1 } }
    else
      ⟨a.done ++ [s], some ⟨k, i, 1⟩⟩

theorem expandSpan_snoc (s : Span) :
    expandSpan { s with count := s.count + 1 } = expandSpan s ++ [⟨s.kind, s.first + s.count⟩] := by
  simp [expandSpan, List.range_succ]

/-- The key lemma: appending expands to the previous list followed by exactly that operation. -/
theorem appendOp_expand (a : Acc) (k : Kind) (i limit : Nat) :
    (appendOp a k i limit).expand = a.expand ++ [⟨k, i⟩] := by
  unfold appendOp
  cases hl : a.last with
  | none =>
    simp [Acc.expand, hl, expandSpan]
  | some s =>
    dsimp only
    by_cases h : s.kind = k ∧ s.first + s.count = i ∧ s.count < limit
    · rw [ite_eq_left h]
      obtain ⟨h1, h2, _⟩ := h
      subst k
      subst i
      simp [Acc.expand, hl, expandSpan_snoc]
    · rw [ite_eq_right h]
      simp [Acc.expand, hl, expandSpan, List.flatMap_append, List.append_assoc]

def step (limit : Nat) (a : Acc) (o : Op) : Acc := appendOp a o.kind o.idx limit

theorem foldl_expand (limit : Nat) (ops : List Op) :
    ∀ a : Acc, (ops.foldl (step limit) a).expand = a.expand ++ ops := by
  induction ops with
  | nil => intro a; simp
  | cons o rest ih =>
    intro a
    obtain ⟨k, i⟩ := o
    simp [step, appendOp_expand, ih, List.append_assoc]

/-- Expanding the spans built by successive appends reproduces the original operation
    sequence exactly, for every capacity (including one operation per span). -/
theorem build_expand (limit : Nat) (ops : List Op) :
    (ops.foldl (step limit) Acc.empty).expand = ops := by
  have h := foldl_expand limit ops Acc.empty
  simpa [Acc.empty, Acc.expand] using h

/-- Distinguishable identities survive: operations with distinct identities expand to a
    duplicate-free sequence, so two identical draws are never confused or merged away. -/
theorem ids_distinct (limit : Nat) (ops : List Op) (h : ops.Nodup) :
    ((ops.foldl (step limit) Acc.empty).expand).Nodup := by
  rw [build_expand]; exact h

/-- Stable removal of empty or fully clipped operations distributes over the ordered
    phases of a panel (gutter, backgrounds, text, overlays, media). -/
theorem filter_phases (f : Op → Bool) (g b t o m : List Op) :
    (g ++ b ++ t ++ o ++ m).filter f =
      g.filter f ++ b.filter f ++ t.filter f ++ o.filter f ++ m.filter f := by
  simp [List.filter_append]

/-- ... and over the panels of a frame, in the order the parent encodes them. -/
theorem filter_panels (f : Op → Bool) :
    ∀ ps : List (List Op), (ps.flatten).filter f = (ps.map (fun p => p.filter f)).flatten
  | [] => by simp
  | p :: rest => by
    simp [List.filter_append, filter_panels f rest]

/-- Filtering never reorders: the kept operations are a sublist in the original order. -/
theorem filter_stable (f : Op → Bool) : ∀ xs : List Op, (xs.filter f).Sublist xs
  | [] => by simp
  | x :: xs => by
    simp only [List.filter_cons]
    split
    · exact (filter_stable f xs).cons_cons x
    · exact (filter_stable f xs).cons x

/-! ## 1b. Span capacity -/

/-- Every span of a built list holds between one and `limit` operations. -/
def AccOk (limit : Nat) (a : Acc) : Prop :=
  (∀ s ∈ a.done, 1 ≤ s.count ∧ s.count ≤ limit) ∧
  (∀ s, a.last = some s → 1 ≤ s.count ∧ s.count ≤ limit)

theorem appendOp_ok (a : Acc) (k : Kind) (i limit : Nat) (hl : 1 ≤ limit) (h : AccOk limit a) :
    AccOk limit (appendOp a k i limit) := by
  obtain ⟨hd, hla⟩ := h
  unfold appendOp
  cases hlast : a.last with
  | none =>
    refine And.intro (fun s hs => hd s hs) ?_
    intro s hs
    have e := Option.some.inj hs
    subst e
    exact ⟨Nat.le_refl 1, hl⟩
  | some s =>
    dsimp only
    by_cases hc : s.kind = k ∧ s.first + s.count = i ∧ s.count < limit
    · rw [ite_eq_left hc]
      refine And.intro (fun s' hs' => hd s' hs') ?_
      intro s' hs'
      have e := Option.some.inj hs'
      subst e
      have hs1 := hla s hlast
      show 1 ≤ s.count + 1 ∧ s.count + 1 ≤ limit
      omega
    · rw [ite_eq_right hc]
      refine And.intro ?_ ?_
      · intro s' hs'
        have hm : s' ∈ a.done ∨ s' = s := by
          have hs'' : s' ∈ a.done ++ [s] := hs'
          simpa using hs''
        rcases hm with hm | hm
        · exact hd s' hm
        · rw [hm]
          exact hla s hlast
      · intro s' hs'
        have e := Option.some.inj hs'
        subst e
        exact ⟨Nat.le_refl 1, hl⟩

/-- Lifting of `appendOp_ok` over a whole sequence of appends. -/
theorem foldl_ok (limit : Nat) (hl : 1 ≤ limit) (ops : List Op) :
    ∀ a : Acc, AccOk limit a → AccOk limit (ops.foldl (step limit) a) := by
  induction ops with
  | nil => intro a h; exact h
  | cons o rest ih =>
    intro a h
    exact ih (step limit a o) (appendOp_ok a o.kind o.idx limit hl h)

theorem accOk_empty (limit : Nat) : AccOk limit Acc.empty := by
  refine And.intro ?_ ?_
  · intro s hs
    simp [Acc.empty] at hs
  · intro s hs
    simp [Acc.empty] at hs

/-- Every span built from a whole operation sequence holds between one and `limit`
    operations (`max_span` in `span_append`). -/
theorem build_ok (limit : Nat) (hl : 1 ≤ limit) (ops : List Op) :
    AccOk limit (ops.foldl (step limit) Acc.empty) :=
  foldl_ok limit hl ops Acc.empty (accOk_empty limit)

/-! ## 6. Atlas pages (shelf.odin, atlas.odin)

  A page is a `dim` x `dim` square cut into horizontal shelves stacked from the top.
  `shelf_alloc` carves a region either from the free end of an existing shelf (columns
  from its cursor `x`) or from a new shelf opened at `next_y`. The theorems below are the
  exact-arithmetic images of the guards in `shelf_alloc`:

  * `take_inside`, `new_shelf_inside`: a granted region lies inside the page;
  * `inshelf_sound`, `newshelf_sound`: it is disjoint from every region granted before
    (under the invariant that earlier regions lie in a shelf band, left of its cursor);
  * `Stacked`, `alloc_new_shelf_stacked`, `stacked_end`: the shelf bands tile the page
    from the top without gaps or overlaps and never exceed `dim`;
  * `pages_within_budget`: the page-creation guard keeps all pages inside the byte budget
    without overflow;
  * `reset_refused_when_pinned`: `ledger_reset` (hence every atlas reset) refuses a pinned
    page, so a page referenced by a pending frame keeps its contents and its epoch. -/

structure Shelf where
  y : Nat
  h : Nat
  x : Nat
  deriving DecidableEq, Repr

structure Reg where
  x : Nat
  y : Nat
  w : Nat
  h : Nat
  deriving DecidableEq, Repr

def RegIn (dim : Nat) (r : Reg) : Prop := r.x + r.w ≤ dim ∧ r.y + r.h ≤ dim

def RegDisjoint (a b : Reg) : Prop :=
  a.x + a.w ≤ b.x ∨ b.x + b.w ≤ a.x ∨ a.y + a.h ≤ b.y ∨ b.y + b.h ≤ a.y

/-- `shelf_round`: heights are rounded up to a multiple of `SHELF_ALIGN = 8`. -/
def shelfRound (h : Nat) : Nat := (h + 7) / 8 * 8

theorem shelfRound_spec (h : Nat) :
    h ≤ shelfRound h ∧ shelfRound h < h + 8 ∧ shelfRound h % 8 = 0 := by
  unfold shelfRound; omega

/-- The region granted from shelf `s`: at its cursor, on its top row. -/
def takeFromShelf (s : Shelf) (w h : Nat) : Reg := ⟨s.x, s.y, w, h⟩

/-- A new shelf opened at `nextY` for regions of height `h`. -/
def newShelf (nextY h : Nat) : Shelf := ⟨nextY, shelfRound h, 0⟩

theorem take_inside (dim : Nat) (s : Shelf) (w h : Nat)
    (hx : s.x + w ≤ dim) (hh : h ≤ s.h) (hy : s.y + s.h ≤ dim) :
    RegIn dim (takeFromShelf s w h) := by
  simp only [RegIn, takeFromShelf]; omega

theorem new_shelf_inside (dim nextY w h : Nat) (hw : w ≤ dim)
    (hfit : nextY + shelfRound h ≤ dim) :
    RegIn dim (takeFromShelf (newShelf nextY h) w h) := by
  have hr := (shelfRound_spec h).1
  simp only [RegIn, takeFromShelf, newShelf]; omega

theorem take_disjoint_taken (s : Shelf) (w h : Nat) (o : Reg) (ho : o.x + o.w ≤ s.x) :
    RegDisjoint o (takeFromShelf s w h) := by
  simp only [RegDisjoint, takeFromShelf]; omega

theorem new_shelf_above_all (nextY w h : Nat) (o : Reg) (ho : o.y + o.h ≤ nextY) :
    RegDisjoint o (takeFromShelf (newShelf nextY h) w h) := by
  simp only [RegDisjoint, takeFromShelf, newShelf]; omega

/-- Shelves stacked from `y`: each starts where the previous one ends. -/
def Stacked : Nat → List Shelf → Prop
  | _, [] => True
  | y, s :: rest => s.y = y ∧ 0 < s.h ∧ Stacked (y + s.h) rest

/-- Where the stack ends (`next_y`). -/
def stackEnd : Nat → List Shelf → Nat
  | y, [] => y
  | y, s :: rest => stackEnd (y + s.h) rest

theorem stackEnd_ge : ∀ (l : List Shelf) (y : Nat), y ≤ stackEnd y l
  | [], y => by simp [stackEnd]
  | s :: rest, y => by
    have := stackEnd_ge rest (y + s.h)
    simp only [stackEnd]; omega

theorem stackEnd_snoc : ∀ (l : List Shelf) (y : Nat) (s : Shelf),
    stackEnd y (l ++ [s]) = stackEnd y l + s.h
  | [], y, s => by simp [stackEnd]
  | t :: rest, y, s => by
    simp only [List.cons_append, stackEnd]
    exact stackEnd_snoc rest (y + t.h) s

theorem stacked_snoc : ∀ (l : List Shelf) (y : Nat) (s : Shelf),
    Stacked y l → s.y = stackEnd y l → 0 < s.h → Stacked y (l ++ [s])
  | [], y, s, _, h1, h2 => by
    show s.y = y ∧ 0 < s.h ∧ Stacked (y + s.h) []
    exact ⟨h1, h2, True.intro⟩
  | t :: rest, y, s, hs, h1, h2 => by
    have h' : t.y = y ∧ 0 < t.h ∧ Stacked (y + t.h) rest := hs
    show t.y = y ∧ 0 < t.h ∧ Stacked (y + t.h) (rest ++ [s])
    exact ⟨h'.1, h'.2.1, stacked_snoc rest (y + t.h) s h'.2.2 h1 h2⟩

/-- Every shelf starts at or below the stack start. -/
theorem stacked_start : ∀ (l : List Shelf) (y : Nat), Stacked y l → ∀ s ∈ l, y ≤ s.y
  | [], y, _, s, hs => by simp at hs
  | t :: rest, y, h, s, hs => by
    have h' : t.y = y ∧ 0 < t.h ∧ Stacked (y + t.h) rest := h
    rcases List.mem_cons.mp hs with e | hm
    · have e1 : s.y = t.y := by rw [e]
      omega
    · have := stacked_start rest (y + t.h) h'.2.2 s hm
      omega

/-- Every shelf ends at or above the end of the stack: no shelf exceeds `next_y`. -/
theorem stacked_end : ∀ (l : List Shelf) (y : Nat), Stacked y l →
    ∀ s ∈ l, s.y + s.h ≤ stackEnd y l
  | [], y, _, s, hs => by simp at hs
  | t :: rest, y, h, s, hs => by
    have h' : t.y = y ∧ 0 < t.h ∧ Stacked (y + t.h) rest := h
    have hge := stackEnd_ge rest (y + t.h)
    have e : stackEnd y (t :: rest) = stackEnd (y + t.h) rest := rfl
    rw [e]
    rcases List.mem_cons.mp hs with e2 | hm
    · have e1 : s.y = t.y := by rw [e2]
      have e3 : s.h = t.h := by rw [e2]
      omega
    · exact stacked_end rest (y + t.h) h'.2.2 s hm

/-- Two different shelves have disjoint bands. -/
theorem stacked_bands_disjoint : ∀ (l : List Shelf) (y : Nat), Stacked y l →
    ∀ s ∈ l, ∀ t ∈ l, s ≠ t → s.y + s.h ≤ t.y ∨ t.y + t.h ≤ s.y
  | [], y, _, s, hs, _, _, _ => by simp at hs
  | u :: rest, y, h, s, hs, t, ht, hne => by
    have h' : u.y = y ∧ 0 < u.h ∧ Stacked (y + u.h) rest := h
    rcases List.mem_cons.mp hs with e1 | m1 <;> rcases List.mem_cons.mp ht with e2 | m2
    · exact absurd (e1.trans e2.symm) hne
    · have hy := stacked_start rest (y + u.h) h'.2.2 t m2
      have a1 : s.y = u.y := by rw [e1]
      have a2 : s.h = u.h := by rw [e1]
      omega
    · have hy := stacked_start rest (y + u.h) h'.2.2 s m1
      have a1 : t.y = u.y := by rw [e2]
      have a2 : t.h = u.h := by rw [e2]
      omega
    · exact stacked_bands_disjoint rest (y + u.h) h'.2.2 s m1 t m2 hne

/-- Moving the cursor of any shelves (the in-shelf grant) keeps the bands untouched. -/
theorem stacked_map_x (g : Shelf → Nat) : ∀ (l : List Shelf) (y : Nat), Stacked y l →
    Stacked y (l.map (fun t => { t with x := g t }))
  | [], _, _ => True.intro
  | t :: rest, y, h => by
    have h' : t.y = y ∧ 0 < t.h ∧ Stacked (y + t.h) rest := h
    show t.y = y ∧ 0 < t.h ∧
      Stacked (y + t.h) (List.map (fun t => ({ t with x := g t } : Shelf)) rest)
    exact ⟨h'.1, h'.2.1, stacked_map_x g rest (y + t.h) h'.2.2⟩

/-- Opening a new shelf at `next_y` keeps the stack tiled and inside the page. -/
theorem alloc_new_shelf_stacked (l : List Shelf) (nextY h dim : Nat) (hl : Stacked 0 l)
    (hn : nextY = stackEnd 0 l) (hfit : nextY + shelfRound h ≤ dim) (hpos : 0 < h) :
    Stacked 0 (l ++ [newShelf nextY h]) ∧
      stackEnd 0 (l ++ [newShelf nextY h]) = nextY + shelfRound h ∧
      nextY + shelfRound h ≤ dim := by
  have hr := (shelfRound_spec h).1
  refine ⟨stacked_snoc l 0 (newShelf nextY h) hl ?_ ?_, ?_, hfit⟩
  · simpa [newShelf] using hn
  · simp only [newShelf]; omega
  · rw [stackEnd_snoc]; simp only [newShelf]; omega

/-- A grant from an existing shelf never overlaps an earlier region, provided every
    earlier region lies in the band of some shelf and left of that shelf's cursor. -/
theorem inshelf_sound (l : List Shelf) (s : Shelf) (w h : Nat) (rs : List Reg)
    (hst : Stacked 0 l) (hs : s ∈ l) (hh : h ≤ s.h)
    (hA : ∀ o ∈ rs, ∃ t ∈ l, t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x) :
    ∀ o ∈ rs, RegDisjoint o (takeFromShelf s w h) := by
  intro o ho
  obtain ⟨t, ht, h1, h2, h3⟩ := hA o ho
  by_cases hts : t = s
  · have e1 : t.x = s.x := by rw [hts]
    simp only [RegDisjoint, takeFromShelf]; omega
  · have hb := stacked_bands_disjoint l 0 hst t ht s hs hts
    simp only [RegDisjoint, takeFromShelf]; omega

/-- A grant from a new shelf at `next_y = stackEnd` never overlaps an earlier region. -/
theorem newshelf_sound (l : List Shelf) (nextY w h : Nat) (rs : List Reg)
    (hst : Stacked 0 l) (hn : nextY = stackEnd 0 l)
    (hA : ∀ o ∈ rs, ∃ t ∈ l, t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x) :
    ∀ o ∈ rs, RegDisjoint o (takeFromShelf (newShelf nextY h) w h) := by
  intro o ho
  obtain ⟨t, ht, h1, h2, h3⟩ := hA o ho
  have hend := stacked_end l 0 hst t ht
  apply new_shelf_above_all
  omega

/-- The shelf after an in-shelf grant of width `w` from `s`: only `s` moves its cursor. -/
def advance (s : Shelf) (w : Nat) (t : Shelf) : Shelf :=
  { t with x := if t = s then t.x + w else t.x }

/-- An in-shelf grant preserves the containment invariant `hA`: the new region sits in the
    band of `s` left of its advanced cursor, and every earlier region stays left of its
    (possibly advanced) shelf cursor. Together with `inshelf_sound` this makes the
    invariant inductive over any sequence of grants. -/
theorem inshelf_preserves (l : List Shelf) (s : Shelf) (w h : Nat) (rs : List Reg)
    (hs : s ∈ l) (hh : h ≤ s.h)
    (hA : ∀ o ∈ rs, ∃ t ∈ l, t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x) :
    ∀ o ∈ takeFromShelf s w h :: rs,
      ∃ t ∈ l.map (advance s w), t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x := by
  have hx : ∀ t : Shelf, t.x ≤ (advance s w t).x := by
    intro t
    show t.x ≤ (if t = s then t.x + w else t.x)
    split <;> omega
  have hxs : (advance s w s).x = s.x + w := by
    show (if s = s then s.x + w else s.x) = s.x + w
    exact ite_eq_left rfl
  intro o ho
  rcases List.mem_cons.mp ho with e | hm
  · subst e
    refine ⟨advance s w s, List.mem_map.mpr ⟨s, hs, rfl⟩, ?_⟩
    have hy : (advance s w s).y = s.y := rfl
    have hhh : (advance s w s).h = s.h := rfl
    simp only [takeFromShelf]
    omega
  · obtain ⟨t, ht, h1, h2, h3⟩ := hA o hm
    have hxt := hx t
    refine ⟨advance s w t, List.mem_map.mpr ⟨t, ht, rfl⟩, ?_⟩
    have hy : (advance s w t).y = t.y := rfl
    have hhh : (advance s w t).h = t.h := rfl
    omega

/-- Opening a new shelf for a grant of width `w` preserves `hA` as well: the new shelf is
    appended with its cursor advanced to `w`, and the older shelves are untouched. -/
theorem newshelf_preserves (l : List Shelf) (nextY w h : Nat) (rs : List Reg)
    (hA : ∀ o ∈ rs, ∃ t ∈ l, t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x) :
    ∀ o ∈ takeFromShelf (newShelf nextY h) w h :: rs,
      ∃ t ∈ l ++ [{ newShelf nextY h with x := w }],
        t.y ≤ o.y ∧ o.y + o.h ≤ t.y + t.h ∧ o.x + o.w ≤ t.x := by
  intro o ho
  rcases List.mem_cons.mp ho with e | hm
  · have hr := (shelfRound_spec h).1
    subst e
    refine ⟨{ newShelf nextY h with x := w }, List.mem_append.mpr (Or.inr (List.mem_singleton.mpr rfl)), ?_⟩
    simp only [takeFromShelf, newShelf]
    omega
  · obtain ⟨t, ht, h1, h2, h3⟩ := hA o hm
    exact ⟨t, List.mem_append.mpr (Or.inl ht), h1, h2, h3⟩

/-- The page-creation guard `live + 1 <= budget / page_bytes` (no multiplication, so no
    overflow) keeps every page inside the byte budget. -/
theorem pages_within_budget (n pageBytes budget : Nat) (h : n ≤ budget / pageBytes) :
    n * pageBytes ≤ budget :=
  Nat.le_trans (Nat.mul_le_mul_right pageBytes h) (Nat.div_mul_le_self budget pageBytes)

/-- The first-fit scan prefers a shelf at most twice as tall as the rounded request, so a
    region keeps at least about half of the shelf height. -/
theorem preferred_shelf_waste (h sh : Nat) (_hfit : h ≤ sh) (hpref : sh ≤ 2 * shelfRound h) :
    sh < 2 * h + 16 := by
  have hr := (shelfRound_spec h).2.1
  omega

/-! ## 7. Page lifetimes -/

/-- `ledger_reset`: a page is reset (its contents overwritten later) only while no pending
    panel pins it; the epoch then advances. -/
def resetPage (pins epoch : Nat) : Option Nat :=
  if pins = 0 then some (epoch + 1) else none

theorem reset_refused_when_pinned (pins epoch : Nat) (h : pins ≠ 0) :
    resetPage pins epoch = none := by
  simp [resetPage, h]

theorem reset_raises_epoch (epoch : Nat) : resetPage 0 epoch = some (epoch + 1) := by
  simp [resetPage]

/-- A pinned page keeps its epoch through any reset attempt. -/
theorem pinned_epoch_stable (pins epoch e : Nat) (h : pins ≠ 0)
    (hr : resetPage pins epoch = some e) : False := by
  rw [reset_refused_when_pinned pins epoch h] at hr
  cases hr

/-! ## 8. CPU writes into submitted pages -/

/-- `atlas_write` / `atlas_place` gate (`ledger_writable`): the CPU writes texels only
    while no submitted frame references the page. -/
def writeGate (subPins : Nat) : Bool := decide (subPins = 0)

theorem write_refused_when_submitted (n : Nat) (h : n ≠ 0) : writeGate n = false := by
  simp [writeGate, h]

theorem write_allowed_when_not_submitted : writeGate 0 = true := by
  simp [writeGate]

/-- Submitted pins are a part of the pins, so a page that may be reset (no pins at all)
    is always writable: placement after a reset never trips the write gate. -/
theorem reset_implies_writable (pins sub epoch : Nat) (hle : sub ≤ pins)
    (h : resetPage pins epoch ≠ none) : writeGate sub = true := by
  have hp : pins = 0 := by
    exact Classical.byContradiction (fun hne => h (reset_refused_when_pinned pins epoch hne))
  have hs : sub = 0 := by omega
  simp [writeGate, hs]

/-! ## 9. Exact face identity (weight-identity.md)

`value` stands for the exact bits of a validated finite coordinate. Native
extraction and reconstruction are outside this model. -/

structure AdvertisedAxis where
  id : Nat
  default : Int

structure FaceAxis where
  id : Nat
  value : Int
  deriving DecidableEq

structure FaceKey where
  name : Nat
  size : Nat
  slant : Bool
  trait : Option Int
  axes : List FaceAxis
  deriving DecidableEq

/-- Every advertised axis appears, an omitted coordinate at its default. -/
def normalizeAxes (axes : List AdvertisedAxis) (present : Nat → Option Int) : List FaceAxis :=
  axes.map (fun a => ⟨a.id, (present a.id).getD a.default⟩)

theorem omitted_equals_default (i : Nat) (d : Int) :
    normalizeAxes [⟨i, d⟩] (fun _ => none) = normalizeAxes [⟨i, d⟩] (fun _ => some d) := rfl

theorem present_value_kept (i : Nat) (d v : Int) :
    normalizeAxes [⟨i, d⟩] (fun _ => some v) = [⟨i, v⟩] := rfl

theorem absent_axis_distinct (n s : Nat) (sl : Bool) (t : Option Int) (a : FaceAxis) :
    (⟨n, s, sl, t, []⟩ : FaceKey) ≠ ⟨n, s, sl, t, [a]⟩ := by
  intro h
  cases h

theorem distinct_coordinates_distinct_keys (n s i : Nat) (sl : Bool) (t : Option Int)
    (v w : Int) (h : v ≠ w) :
    (⟨n, s, sl, t, [⟨i, v⟩]⟩ : FaceKey) ≠ ⟨n, s, sl, t, [⟨i, w⟩]⟩ := by
  intro e
  cases e
  exact h rfl

/-- The painter's linear lookup over resident faces. -/
def findFace : List FaceKey → FaceKey → Option Nat
  | [], _ => none
  | f :: rest, k => if f = k then some 0 else (findFace rest k).map (· + 1)

theorem face_hit_is_equal (l : List FaceKey) (k : FaceKey) (i : Nat)
    (h : findFace l k = some i) : l[i]? = some k := by
  induction l generalizing i with
  | nil => cases h
  | cons f rest ih =>
    unfold findFace at h
    split at h
    · rename_i same
      cases h
      exact congrArg some same
    · cases found : findFace rest k with
      | none =>
        rw [found] at h
        cases h
      | some j =>
        rw [found] at h
        cases h
        exact ih j found

end Emaki.RichPaint
