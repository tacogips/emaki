/-
  Interleave.lean: exact model of filtered range coalescing, per-kind cursor tiling,
  bounded batch chunking, and ticket-emptiness preservation for `odin/drawing_view`
  (`build.odin`, `frame.odin`).

  Scope. Every statement is about pure inductive lists and natural numbers.
  1. Filtered range coalescing (`pushRange`, `buildFiltered`): given an ordered stream of
     tagged operations (`Op Q P S`) and a boolean survival predicate `keep` (modeling
     culling of provably invisible rectangle fills and post-raster sprites), building the
     typed arrays `(quads, paths, sprites)` and coalesced `Range` list by `pushRange`
     satisfies:
     - Every range has positive `count ≥ 1`.
     - Per-kind cursors `(q, p, s)` tile the typed arrays strictly in order from `0` to
       `len` with no gaps, overlaps, or out-of-bounds slices (`RangesTile`).
     - Expanding all ranges in order reproduces the exact stable filtered input
       `ops.filter keep` without reordering across kinds.
  2. Emptiness and ticket preservation (`hasOmitted`): tracking whether any formerly
     retained operation was omitted ensures `(ranges.isEmpty ∧ !hasOmitted) ↔ ops.isEmpty`,
     preserving exact reducer emptiness and ticket issuance independently of pixel culling.
  3. Capacity chunking (`chunk`): splitting any slice of surviving quads or sprites into
     batches of capacity `cap > 0` (127 in Gekko `metal` / `text`) preserves exact list
     concatenation across empty, below-capacity, exact-capacity, and overflow inputs, and
     every emitted batch has length in `1..cap`.

  Not covered: IEEE-754 floating-point visibility predicates (`rect_fill_disjoint`,
  `bitmap_draw_invisible`), CoreText rasterization, Metal API validation, pixel blend
  parity, allocator/GPU resource lifetimes. Those are verified natively in
  `interleave_test.odin` and `bench_interleave`.

  No `sorry`, no custom `axiom`.
-/

namespace Emaki.DrawingView.Interleave

inductive Kind where
  | quads
  | paths
  | sprites
  deriving DecidableEq, Repr

inductive Op (Q P S : Type) where
  | quad   : Q → Op Q P S
  | path   : P → Op Q P S
  | sprite : S → Op Q P S
  deriving DecidableEq, Repr

def Op.kind {Q P S : Type} : Op Q P S → Kind
  | .quad _   => .quads
  | .path _   => .paths
  | .sprite _ => .sprites

structure Range where
  kind  : Kind
  first : Nat
  count : Nat
  deriving DecidableEq, Repr

structure BuildState (Q P S : Type) where
  quads      : List Q
  paths      : List P
  sprites    : List S
  ranges     : List Range
  hasOmitted : Bool

def BuildState.empty {Q P S : Type} : BuildState Q P S :=
  { quads := [], paths := [], sprites := [], ranges := [], hasOmitted := false }

/-- Exact model of `push_range` in `build.odin`: coalesces with the trailing range when
    kinds match, otherwise appends a new singleton range starting at `first`. -/
def pushRange (rs : List Range) (k : Kind) (first : Nat) : List Range :=
  match rs.reverse with
  | [] => [{ kind := k, first := first, count := 1 }]
  | last :: initRev =>
      if last.kind = k then
        ({ last with count := last.count + 1 } :: initRev).reverse
      else
        rs ++ [{ kind := k, first := first, count := 1 }]

def pushOp {Q P S : Type} (st : BuildState Q P S) (op : Op Q P S) : BuildState Q P S :=
  match op with
  | .quad q =>
      { st with
        quads  := st.quads ++ [q]
        ranges := pushRange st.ranges .quads st.quads.length }
  | .path p =>
      { st with
        paths  := st.paths ++ [p]
        ranges := pushRange st.ranges .paths st.paths.length }
  | .sprite s =>
      { st with
        sprites := st.sprites ++ [s]
        ranges  := pushRange st.ranges .sprites st.sprites.length }

def stepFiltered {Q P S : Type} (keep : Op Q P S → Bool)
    (st : BuildState Q P S) (op : Op Q P S) : BuildState Q P S :=
  if keep op then
    pushOp st op
  else
    { st with hasOmitted := true }

def buildFiltered {Q P S : Type} (keep : Op Q P S → Bool) (ops : List (Op Q P S)) :
    BuildState Q P S :=
  ops.foldl (stepFiltered keep) BuildState.empty

/-- Slice of a list `[first, first + count)`. -/
def sliceRange {α : Type} (xs : List α) (first count : Nat) : List α :=
  (xs.drop first).take count

/-- Expand one range into tagged operations from the typed arrays. -/
def expandRange {Q P S : Type} (qs : List Q) (ps : List P) (ss : List S) (rg : Range) :
    List (Op Q P S) :=
  match rg.kind with
  | .quads   => (sliceRange qs rg.first rg.count).map Op.quad
  | .paths   => (sliceRange ps rg.first rg.count).map Op.path
  | .sprites => (sliceRange ss rg.first rg.count).map Op.sprite

/-- Expand all ranges in submission order. -/
def expandAll {Q P S : Type} (qs : List Q) (ps : List P) (ss : List S) (rs : List Range) :
    List (Op Q P S) :=
  rs.flatMap (expandRange qs ps ss)

/-- Exact mirror of `preflight`'s per-kind cursor check in `frame.odin`. -/
def cursorsWalk (q p s : Nat) : List Range → Option (Nat × Nat × Nat)
  | [] => some (q, p, s)
  | rg :: rest =>
      if rg.count < 1 then none
      else
        match rg.kind with
        | .quads   => if rg.first = q then cursorsWalk (q + rg.count) p s rest else none
        | .paths   => if rg.first = p then cursorsWalk q (p + rg.count) s rest else none
        | .sprites => if rg.first = s then cursorsWalk q p (s + rg.count) rest else none

def RangesTile {Q P S : Type} (st : BuildState Q P S) : Prop :=
  cursorsWalk 0 0 0 st.ranges = some (st.quads.length, st.paths.length, st.sprites.length)

/-! ## Helper lemmas on `sliceRange`, `cursorsWalk`, and `expandAll` -/

theorem sliceRange_append_right {α : Type} (xs ys : List α) (first count : Nat)
    (h : first + count ≤ xs.length) :
    sliceRange (xs ++ ys) first count = sliceRange xs first count := by
  unfold sliceRange
  rw [List.drop_append_of_le_length (by omega)]
  rw [List.take_append_of_le_length (by rw [List.length_drop]; omega)]

theorem sliceRange_append_last {α : Type} (xs : List α) (x : α) (first count : Nat)
    (h : first + count = xs.length) :
    sliceRange (xs ++ [x]) first (count + 1) = sliceRange xs first count ++ [x] := by
  unfold sliceRange
  rw [List.drop_append_of_le_length (by omega)]
  have hlen : (xs.drop first).length = count := by rw [List.length_drop]; omega
  rw [show count + 1 = (xs.drop first).length + 1 by omega]
  rw [List.take_append]
  simp [hlen]

theorem sliceRange_singleton_end {α : Type} (xs : List α) (x : α) :
    sliceRange (xs ++ [x]) xs.length 1 = [x] := by
  unfold sliceRange
  rw [List.drop_append_of_le_length (Nat.le_refl _), List.drop_length]
  simp

theorem cursorsWalk_append (q0 p0 s0 q1 p1 s1 : Nat) (rs1 rs2 : List Range)
    (h : cursorsWalk q0 p0 s0 rs1 = some (q1, p1, s1)) :
    cursorsWalk q0 p0 s0 (rs1 ++ rs2) = cursorsWalk q1 p1 s1 rs2 := by
  induction rs1 generalizing q0 p0 s0 with
  | nil =>
      simp only [cursorsWalk, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      rfl
  | cons rg rest ih =>
      simp only [List.cons_append, cursorsWalk] at h ⊢
      by_cases hcnt : rg.count < 1
      · simp [hcnt] at h
      · simp only [hcnt, ↓reduceIte] at h ⊢
        cases hkind : rg.kind <;> simp only [hkind] at h ⊢
        · by_cases hf : rg.first = q0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h
        · by_cases hf : rg.first = p0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h
        · by_cases hf : rg.first = s0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h

theorem cursorsWalk_mono_bound (q0 p0 s0 q1 p1 s1 : Nat) (rs : List Range)
    (h : cursorsWalk q0 p0 s0 rs = some (q1, p1, s1)) :
    q0 ≤ q1 ∧ p0 ≤ p1 ∧ s0 ≤ s1 ∧
    ∀ rg ∈ rs,
      rg.count ≥ 1 ∧
      (rg.kind = .quads → rg.first + rg.count ≤ q1) ∧
      (rg.kind = .paths → rg.first + rg.count ≤ p1) ∧
      (rg.kind = .sprites → rg.first + rg.count ≤ s1) := by
  induction rs generalizing q0 p0 s0 with
  | nil =>
      simp only [cursorsWalk, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      exact ⟨Nat.le_refl _, Nat.le_refl _, Nat.le_refl _, by intro rg hmem; cases hmem⟩
  | cons rg rest ih =>
      simp only [cursorsWalk] at h
      by_cases hcnt : rg.count < 1
      · simp [hcnt] at h
      · simp only [hcnt, ↓reduceIte] at h
        cases hkind : rg.kind <;> simp only [hkind] at h
        · by_cases hf : rg.first = q0
          · simp only [hf, ↓reduceIte] at h
            obtain ⟨hq, hp, hs, hall⟩ := ih _ _ _ h
            refine ⟨by omega, hp, hs, ?_⟩
            intro r hr
            rcases List.mem_cons.mp hr with rfl | hmem
            · refine ⟨by omega, ?_, ?_, ?_⟩
              · intro _; omega
              · intro hk; rw [hkind] at hk; cases hk
              · intro hk; rw [hkind] at hk; cases hk
            · exact hall r hmem
          · simp [hf] at h
        · by_cases hf : rg.first = p0
          · simp only [hf, ↓reduceIte] at h
            obtain ⟨hq, hp, hs, hall⟩ := ih _ _ _ h
            refine ⟨hq, by omega, hs, ?_⟩
            intro r hr
            rcases List.mem_cons.mp hr with rfl | hmem
            · refine ⟨by omega, ?_, ?_, ?_⟩
              · intro hk; rw [hkind] at hk; cases hk
              · intro _; omega
              · intro hk; rw [hkind] at hk; cases hk
            · exact hall r hmem
          · simp [hf] at h
        · by_cases hf : rg.first = s0
          · simp only [hf, ↓reduceIte] at h
            obtain ⟨hq, hp, hs, hall⟩ := ih _ _ _ h
            refine ⟨hq, hp, by omega, ?_⟩
            intro r hr
            rcases List.mem_cons.mp hr with rfl | hmem
            · refine ⟨by omega, ?_, ?_, ?_⟩
              · intro hk; rw [hkind] at hk; cases hk
              · intro hk; rw [hkind] at hk; cases hk
              · intro _; omega
            · exact hall r hmem
          · simp [hf] at h

theorem expandAll_append_quad {Q P S : Type} (qs : List Q) (ps : List P) (ss : List S)
    (rs : List Range) (q : Q)
    (hb : ∀ rg ∈ rs, rg.kind = .quads → rg.first + rg.count ≤ qs.length) :
    expandAll (qs ++ [q]) ps ss rs = expandAll qs ps ss rs := by
  induction rs with
  | nil => rfl
  | cons rg rest ih =>
      unfold expandAll at ih ⊢
      simp only [List.flatMap_cons]
      have h1 : expandRange (qs ++ [q]) ps ss rg = expandRange qs ps ss rg := by
        unfold expandRange
        cases hk : rg.kind
        · rw [sliceRange_append_right qs [q] rg.first rg.count (hb rg (List.mem_cons_self ..) hk)]
        · rfl
        · rfl
      rw [h1, ih (fun r hr => hb r (List.mem_cons_of_mem _ hr))]

theorem expandAll_append_path {Q P S : Type} (qs : List Q) (ps : List P) (ss : List S)
    (rs : List Range) (p : P)
    (hb : ∀ rg ∈ rs, rg.kind = .paths → rg.first + rg.count ≤ ps.length) :
    expandAll qs (ps ++ [p]) ss rs = expandAll qs ps ss rs := by
  induction rs with
  | nil => rfl
  | cons rg rest ih =>
      unfold expandAll at ih ⊢
      simp only [List.flatMap_cons]
      have h1 : expandRange qs (ps ++ [p]) ss rg = expandRange qs ps ss rg := by
        unfold expandRange
        cases hk : rg.kind
        · rfl
        · rw [sliceRange_append_right ps [p] rg.first rg.count (hb rg (List.mem_cons_self ..) hk)]
        · rfl
      rw [h1, ih (fun r hr => hb r (List.mem_cons_of_mem _ hr))]

theorem expandAll_append_sprite {Q P S : Type} (qs : List Q) (ps : List P) (ss : List S)
    (rs : List Range) (s : S)
    (hb : ∀ rg ∈ rs, rg.kind = .sprites → rg.first + rg.count ≤ ss.length) :
    expandAll qs ps (ss ++ [s]) rs = expandAll qs ps ss rs := by
  induction rs with
  | nil => rfl
  | cons rg rest ih =>
      unfold expandAll at ih ⊢
      simp only [List.flatMap_cons]
      have h1 : expandRange qs ps (ss ++ [s]) rg = expandRange qs ps ss rg := by
        unfold expandRange
        cases hk : rg.kind
        · rfl
        · rfl
        · rw [sliceRange_append_right ss [s] rg.first rg.count (hb rg (List.mem_cons_self ..) hk)]
      rw [h1, ih (fun r hr => hb r (List.mem_cons_of_mem _ hr))]

/-! ## Step invariant for `pushOp` -/

theorem cursorsWalk_split_last (q0 p0 s0 q1 p1 s1 : Nat) (init : List Range) (last : Range)
    (h : cursorsWalk q0 p0 s0 (init ++ [last]) = some (q1, p1, s1)) :
    ∃ qi pi si,
      cursorsWalk q0 p0 s0 init = some (qi, pi, si) ∧
      cursorsWalk qi pi si [last] = some (q1, p1, s1) := by
  induction init generalizing q0 p0 s0 with
  | nil =>
      exact ⟨q0, p0, s0, rfl, h⟩
  | cons rg rest ih =>
      simp only [List.cons_append, cursorsWalk] at h ⊢
      by_cases hcnt : rg.count < 1
      · simp [hcnt] at h
      · simp only [hcnt, ↓reduceIte] at h ⊢
        cases hkind : rg.kind <;> simp only [hkind] at h ⊢
        · by_cases hf : rg.first = q0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h
        · by_cases hf : rg.first = p0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h
        · by_cases hf : rg.first = s0
          · simp only [hf, ↓reduceIte] at h ⊢; exact ih _ _ _ h
          · simp [hf] at h

theorem pushOp_preserves {Q P S : Type} (st : BuildState Q P S) (op : Op Q P S)
    (htile : RangesTile st) :
    RangesTile (pushOp st op) ∧
    expandAll (pushOp st op).quads (pushOp st op).paths (pushOp st op).sprites (pushOp st op).ranges =
      expandAll st.quads st.paths st.sprites st.ranges ++ [op] ∧
    (pushOp st op).ranges.length ≥ 1 ∧
    (pushOp st op).hasOmitted = st.hasOmitted := by
  unfold RangesTile at htile ⊢
  have hbounds := (cursorsWalk_mono_bound 0 0 0 st.quads.length st.paths.length st.sprites.length st.ranges htile).2.2.2
  cases op with
  | quad q =>
      simp only [pushOp, pushRange, List.length_append, List.length_singleton]
      cases hrev : st.ranges.reverse with
      | nil =>
          have hnil : st.ranges = [] := List.reverse_eq_nil_iff.mp hrev
          rw [hnil] at htile ⊢
          simp only [cursorsWalk, Option.some.injEq, Prod.mk.injEq] at htile
          obtain ⟨hq0, hp0, hs0⟩ := htile
          have hqnil : st.quads = [] := List.eq_nil_of_length_eq_zero hq0.symm
          refine ⟨?_, ?_, by simp, trivial⟩
          · simp [cursorsWalk, ← hq0, ← hp0, ← hs0]
          · simp [expandAll, expandRange, sliceRange, hqnil]
      | cons last initRev =>
          have hsplit : st.ranges = initRev.reverse ++ [last] := by
            have := congrArg List.reverse hrev
            simpa using this
          rw [hsplit] at htile
          obtain ⟨qi, pi, si, hinit, hlast⟩ := cursorsWalk_split_last 0 0 0 _ _ _ initRev.reverse last htile
          have hib := (cursorsWalk_mono_bound 0 0 0 qi pi si initRev.reverse hinit).2.2.2
          by_cases hk : last.kind = .quads
          · simp only [hk, ↓reduceIte, List.reverse_cons]
            simp only [cursorsWalk, hk] at hlast
            by_cases hcnt : last.count < 1
            · simp [hcnt] at hlast
            · simp only [hcnt, ↓reduceIte] at hlast
              by_cases hf : last.first = qi
              · simp only [hf, ↓reduceIte, Option.some.injEq, Prod.mk.injEq] at hlast
                obtain ⟨hqeq, hpeq, hseq⟩ := hlast
                refine ⟨?_, ?_, by simp, trivial⟩
                · rw [cursorsWalk_append 0 0 0 qi pi si _ _ hinit]
                  simp only [cursorsWalk]
                  have h1 : ¬ (last.count + 1 < 1) := by omega
                  simp only [h1, ↓reduceIte, hf, Option.some.injEq, Prod.mk.injEq]
                  omega
                · rw [hsplit]
                  have hinit_eq : expandAll (st.quads ++ [q]) st.paths st.sprites initRev.reverse =
                      expandAll st.quads st.paths st.sprites initRev.reverse :=
                    expandAll_append_quad st.quads st.paths st.sprites initRev.reverse q
                      (fun r hr hrk => by have := (hib r hr).2.1 hrk; omega)
                  have hlast_eq : expandRange (st.quads ++ [q]) st.paths st.sprites
                      { kind := .quads, first := last.first, count := last.count + 1 } =
                      expandRange st.quads st.paths st.sprites last ++ [Op.quad q] := by
                    unfold expandRange
                    simp only [hk]
                    rw [sliceRange_append_last st.quads q last.first last.count (by omega)]
                    simp [List.map_append]
                  simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
                  change expandAll (st.quads ++ [q]) st.paths st.sprites initRev.reverse ++
                      expandRange (st.quads ++ [q]) st.paths st.sprites
                        { kind := .quads, first := last.first, count := last.count + 1 } =
                      expandAll st.quads st.paths st.sprites initRev.reverse ++
                      expandRange st.quads st.paths st.sprites last ++ [Op.quad q]
                  rw [hinit_eq, hlast_eq, List.append_assoc]
              · simp [hf] at hlast
          · simp only [hk, ↓reduceIte]
            rw [← hsplit] at htile
            refine ⟨?_, ?_, by simp, trivial⟩
            · rw [cursorsWalk_append 0 0 0 _ _ _ _ _ htile]
              simp [cursorsWalk]
            · have hpre : expandAll (st.quads ++ [q]) st.paths st.sprites st.ranges =
                  expandAll st.quads st.paths st.sprites st.ranges :=
                expandAll_append_quad st.quads st.paths st.sprites st.ranges q (fun r hr => (hbounds r hr).2.1)
              have hnew : expandRange (st.quads ++ [q]) st.paths st.sprites { kind := .quads, first := st.quads.length, count := 1 } =
                  [Op.quad q] := by
                unfold expandRange
                simp [sliceRange_singleton_end]
              simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
              change expandAll (st.quads ++ [q]) st.paths st.sprites st.ranges ++
                  expandRange (st.quads ++ [q]) st.paths st.sprites { kind := .quads, first := st.quads.length, count := 1 } =
                  expandAll st.quads st.paths st.sprites st.ranges ++ [Op.quad q]
              rw [hpre, hnew]
  | path p =>
      simp only [pushOp, pushRange, List.length_append, List.length_singleton]
      cases hrev : st.ranges.reverse with
      | nil =>
          have hnil : st.ranges = [] := List.reverse_eq_nil_iff.mp hrev
          rw [hnil] at htile ⊢
          simp only [cursorsWalk, Option.some.injEq, Prod.mk.injEq] at htile
          obtain ⟨hq0, hp0, hs0⟩ := htile
          have hpnil : st.paths = [] := List.eq_nil_of_length_eq_zero hp0.symm
          refine ⟨?_, ?_, by simp, trivial⟩
          · simp [cursorsWalk, ← hq0, ← hp0, ← hs0]
          · simp [expandAll, expandRange, sliceRange, hpnil]
      | cons last initRev =>
          have hsplit : st.ranges = initRev.reverse ++ [last] := by
            have := congrArg List.reverse hrev
            simpa using this
          rw [hsplit] at htile
          obtain ⟨qi, pi, si, hinit, hlast⟩ := cursorsWalk_split_last 0 0 0 _ _ _ initRev.reverse last htile
          have hib := (cursorsWalk_mono_bound 0 0 0 qi pi si initRev.reverse hinit).2.2.2
          by_cases hk : last.kind = .paths
          · simp only [hk, ↓reduceIte, List.reverse_cons]
            simp only [cursorsWalk, hk] at hlast
            by_cases hcnt : last.count < 1
            · simp [hcnt] at hlast
            · simp only [hcnt, ↓reduceIte] at hlast
              by_cases hf : last.first = pi
              · simp only [hf, ↓reduceIte, Option.some.injEq, Prod.mk.injEq] at hlast
                obtain ⟨hqeq, hpeq, hseq⟩ := hlast
                refine ⟨?_, ?_, by simp, trivial⟩
                · rw [cursorsWalk_append 0 0 0 qi pi si _ _ hinit]
                  simp only [cursorsWalk]
                  have h1 : ¬ (last.count + 1 < 1) := by omega
                  simp only [h1, ↓reduceIte, hf, Option.some.injEq, Prod.mk.injEq]
                  omega
                · rw [hsplit]
                  have hinit_eq : expandAll st.quads (st.paths ++ [p]) st.sprites initRev.reverse =
                      expandAll st.quads st.paths st.sprites initRev.reverse :=
                    expandAll_append_path st.quads st.paths st.sprites initRev.reverse p
                      (fun r hr hrk => by have := (hib r hr).2.2.1 hrk; omega)
                  have hlast_eq : expandRange st.quads (st.paths ++ [p]) st.sprites
                      { kind := .paths, first := last.first, count := last.count + 1 } =
                      expandRange st.quads st.paths st.sprites last ++ [Op.path p] := by
                    unfold expandRange
                    simp only [hk]
                    rw [sliceRange_append_last st.paths p last.first last.count (by omega)]
                    simp [List.map_append]
                  simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
                  change expandAll st.quads (st.paths ++ [p]) st.sprites initRev.reverse ++
                      expandRange st.quads (st.paths ++ [p]) st.sprites
                        { kind := .paths, first := last.first, count := last.count + 1 } =
                      expandAll st.quads st.paths st.sprites initRev.reverse ++
                      expandRange st.quads st.paths st.sprites last ++ [Op.path p]
                  rw [hinit_eq, hlast_eq, List.append_assoc]
              · simp [hf] at hlast
          · simp only [hk, ↓reduceIte]
            rw [← hsplit] at htile
            refine ⟨?_, ?_, by simp, trivial⟩
            · rw [cursorsWalk_append 0 0 0 _ _ _ _ _ htile]
              simp [cursorsWalk]
            · have hpre : expandAll st.quads (st.paths ++ [p]) st.sprites st.ranges =
                  expandAll st.quads st.paths st.sprites st.ranges :=
                expandAll_append_path st.quads st.paths st.sprites st.ranges p (fun r hr => (hbounds r hr).2.2.1)
              have hnew : expandRange st.quads (st.paths ++ [p]) st.sprites { kind := .paths, first := st.paths.length, count := 1 } =
                  [Op.path p] := by
                unfold expandRange
                simp [sliceRange_singleton_end]
              simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
              change expandAll st.quads (st.paths ++ [p]) st.sprites st.ranges ++
                  expandRange st.quads (st.paths ++ [p]) st.sprites { kind := .paths, first := st.paths.length, count := 1 } =
                  expandAll st.quads st.paths st.sprites st.ranges ++ [Op.path p]
              rw [hpre, hnew]
  | sprite s =>
      simp only [pushOp, pushRange, List.length_append, List.length_singleton]
      cases hrev : st.ranges.reverse with
      | nil =>
          have hnil : st.ranges = [] := List.reverse_eq_nil_iff.mp hrev
          rw [hnil] at htile ⊢
          simp only [cursorsWalk, Option.some.injEq, Prod.mk.injEq] at htile
          obtain ⟨hq0, hp0, hs0⟩ := htile
          have hsnil : st.sprites = [] := List.eq_nil_of_length_eq_zero hs0.symm
          refine ⟨?_, ?_, by simp, trivial⟩
          · simp [cursorsWalk, ← hq0, ← hp0, ← hs0]
          · simp [expandAll, expandRange, sliceRange, hsnil]
      | cons last initRev =>
          have hsplit : st.ranges = initRev.reverse ++ [last] := by
            have := congrArg List.reverse hrev
            simpa using this
          rw [hsplit] at htile
          obtain ⟨qi, pi, si, hinit, hlast⟩ := cursorsWalk_split_last 0 0 0 _ _ _ initRev.reverse last htile
          have hib := (cursorsWalk_mono_bound 0 0 0 qi pi si initRev.reverse hinit).2.2.2
          by_cases hk : last.kind = .sprites
          · simp only [hk, ↓reduceIte, List.reverse_cons]
            simp only [cursorsWalk, hk] at hlast
            by_cases hcnt : last.count < 1
            · simp [hcnt] at hlast
            · simp only [hcnt, ↓reduceIte] at hlast
              by_cases hf : last.first = si
              · simp only [hf, ↓reduceIte, Option.some.injEq, Prod.mk.injEq] at hlast
                obtain ⟨hqeq, hpeq, hseq⟩ := hlast
                refine ⟨?_, ?_, by simp, trivial⟩
                · rw [cursorsWalk_append 0 0 0 qi pi si _ _ hinit]
                  simp only [cursorsWalk]
                  have h1 : ¬ (last.count + 1 < 1) := by omega
                  simp only [h1, ↓reduceIte, hf, Option.some.injEq, Prod.mk.injEq]
                  omega
                · rw [hsplit]
                  have hinit_eq : expandAll st.quads st.paths (st.sprites ++ [s]) initRev.reverse =
                      expandAll st.quads st.paths st.sprites initRev.reverse :=
                    expandAll_append_sprite st.quads st.paths st.sprites initRev.reverse s
                      (fun r hr hrk => by have := (hib r hr).2.2.2 hrk; omega)
                  have hlast_eq : expandRange st.quads st.paths (st.sprites ++ [s])
                      { kind := .sprites, first := last.first, count := last.count + 1 } =
                      expandRange st.quads st.paths st.sprites last ++ [Op.sprite s] := by
                    unfold expandRange
                    simp only [hk]
                    rw [sliceRange_append_last st.sprites s last.first last.count (by omega)]
                    simp [List.map_append]
                  simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
                  change expandAll st.quads st.paths (st.sprites ++ [s]) initRev.reverse ++
                      expandRange st.quads st.paths (st.sprites ++ [s])
                        { kind := .sprites, first := last.first, count := last.count + 1 } =
                      expandAll st.quads st.paths st.sprites initRev.reverse ++
                      expandRange st.quads st.paths st.sprites last ++ [Op.sprite s]
                  rw [hinit_eq, hlast_eq, List.append_assoc]
              · simp [hf] at hlast
          · simp only [hk, ↓reduceIte]
            rw [← hsplit] at htile
            refine ⟨?_, ?_, by simp, trivial⟩
            · rw [cursorsWalk_append 0 0 0 _ _ _ _ _ htile]
              simp [cursorsWalk]
            · have hpre : expandAll st.quads st.paths (st.sprites ++ [s]) st.ranges =
                  expandAll st.quads st.paths st.sprites st.ranges :=
                expandAll_append_sprite st.quads st.paths st.sprites st.ranges s (fun r hr => (hbounds r hr).2.2.2)
              have hnew : expandRange st.quads st.paths (st.sprites ++ [s]) { kind := .sprites, first := st.sprites.length, count := 1 } =
                  [Op.sprite s] := by
                unfold expandRange
                simp [sliceRange_singleton_end]
              simp only [expandAll, List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil]
              change expandAll st.quads st.paths (st.sprites ++ [s]) st.ranges ++
                  expandRange st.quads st.paths (st.sprites ++ [s]) { kind := .sprites, first := st.sprites.length, count := 1 } =
                  expandAll st.quads st.paths st.sprites st.ranges ++ [Op.sprite s]
              rw [hpre, hnew]

/-! ## Main theorems: filtered expansion, exact tiling, and emptiness preservation -/

theorem foldl_filtered_invariant {Q P S : Type} (keep : Op Q P S → Bool)
    (ops : List (Op Q P S)) (st : BuildState Q P S)
    (htile : RangesTile st) :
    let fin := ops.foldl (stepFiltered keep) st
    RangesTile fin ∧
    expandAll fin.quads fin.paths fin.sprites fin.ranges =
      expandAll st.quads st.paths st.sprites st.ranges ++ ops.filter keep ∧
    (fin.ranges.isEmpty && !fin.hasOmitted) =
      (st.ranges.isEmpty && !st.hasOmitted && ops.isEmpty) := by
  induction ops generalizing st with
  | nil =>
      simp [List.foldl, List.filter, htile]
  | cons op rest ih =>
      simp only [List.foldl, List.filter, List.isEmpty_cons, Bool.and_false]
      cases hkeep : keep op
      · have hstep : stepFiltered keep st op = { st with hasOmitted := true } := by
          simp [stepFiltered, hkeep]
        rw [hstep]
        have hst' : RangesTile { st with hasOmitted := true } := htile
        have ⟨h1, h2, h3⟩ := ih { st with hasOmitted := true } hst'
        refine ⟨h1, h2, ?_⟩
        simpa using h3
      · have hstep : stepFiltered keep st op = pushOp st op := by
          simp [stepFiltered, hkeep]
        rw [hstep]
        obtain ⟨h1, h2, hlen, _⟩ := pushOp_preserves st op htile
        have ⟨h3, h4, h5⟩ := ih (pushOp st op) h1
        refine ⟨h3, ?_, ?_⟩
        · rw [h4, h2, List.append_assoc, List.singleton_append]
        · have hne : (pushOp st op).ranges.isEmpty = false := by
            cases hrg : (pushOp st op).ranges with
            | nil => rw [hrg] at hlen; simp at hlen
            | cons _ _ => rfl
          simpa [hne] using h5

/-- Main Theorem 1: Expanding the coalesced ranges built from any filtered input equals
    the exact stable filtered input `ops.filter keep`, and per-kind cursors tile every
    typed array exactly from 0 to length with positive range counts. -/
theorem buildFiltered_correct {Q P S : Type} (keep : Op Q P S → Bool) (ops : List (Op Q P S)) :
    let st := buildFiltered keep ops
    RangesTile st ∧
    expandAll st.quads st.paths st.sprites st.ranges = ops.filter keep := by
  have h := foldl_filtered_invariant keep ops BuildState.empty rfl
  simpa [buildFiltered, BuildState.empty, expandAll] using ⟨h.1, h.2.1⟩

/-- Main Theorem 2: Reducer emptiness (`ranges.isEmpty && !hasOmitted`) is identical to
    whether the unfiltered input was empty (`ops.isEmpty`), preserving exact ticket
    issuance even when every operation was culled. -/
theorem buildFiltered_empty_iff {Q P S : Type} (keep : Op Q P S → Bool) (ops : List (Op Q P S)) :
    let st := buildFiltered keep ops
    (st.ranges.isEmpty && !st.hasOmitted) = ops.isEmpty := by
  have h := foldl_filtered_invariant keep ops BuildState.empty rfl
  simpa [buildFiltered, BuildState.empty] using h.2.2

/-- Every range produced by `buildFiltered` has positive count (no zero-length ranges). -/
theorem buildFiltered_counts_pos {Q P S : Type} (keep : Op Q P S → Bool) (ops : List (Op Q P S)) :
    ∀ rg ∈ (buildFiltered keep ops).ranges, rg.count ≥ 1 := by
  have htile := (buildFiltered_correct keep ops).1
  have hb := (cursorsWalk_mono_bound 0 0 0 _ _ _ _ htile).2.2.2
  intro rg hmem
  exact (hb rg hmem).1

/-! ## Part 3: Bounded capacity chunking (empty, exact-capacity, overflow) -/

/-- Splits `xs` into non-empty chunks of at most `cap` items (`cap > 0`). -/
def chunk {α : Type} (cap : Nat) (hcap : 0 < cap) (xs : List α) : List (List α) :=
  match xs with
  | [] => []
  | x :: rest =>
      (x :: rest).take cap :: chunk cap hcap ((x :: rest).drop cap)
termination_by xs.length
decreasing_by
  simp only [List.length_drop, List.length_cons]
  omega

theorem chunk_nil {α : Type} (cap : Nat) (hcap : 0 < cap) :
    chunk cap hcap ([] : List α) = [] := by
  rw [chunk]

theorem chunk_cons {α : Type} (cap : Nat) (hcap : 0 < cap) (x : α) (rest : List α) :
    chunk cap hcap (x :: rest) = (x :: rest).take cap :: chunk cap hcap ((x :: rest).drop cap) := by
  rw [chunk]

/-- Concatenating all chunks recovers the exact input list. -/
theorem chunk_flatten {α : Type} (cap : Nat) (hcap : 0 < cap) (xs : List α) :
    (chunk cap hcap xs).flatten = xs := by
  match xs with
  | [] => rw [chunk_nil]; rfl
  | x :: rest =>
      rw [chunk_cons, List.flatten_cons, chunk_flatten cap hcap ((x :: rest).drop cap)]
      exact List.take_append_drop cap (x :: rest)
termination_by xs.length
decreasing_by
  simp only [List.length_drop, List.length_cons]
  omega

/-- Every emitted chunk has length in `[1, cap]`. -/
theorem chunk_bounds {α : Type} (cap : Nat) (hcap : 0 < cap) (xs : List α) :
    ∀ b ∈ chunk cap hcap xs, 1 ≤ b.length ∧ b.length ≤ cap := by
  match xs with
  | [] =>
      intro b hb; rw [chunk_nil] at hb; cases hb
  | x :: rest =>
      intro b hb
      rw [chunk_cons] at hb
      rcases List.mem_cons.mp hb with rfl | hmem
      · simp only [List.length_take, List.length_cons]
        omega
      · exact chunk_bounds cap hcap ((x :: rest).drop cap) b hmem
termination_by xs.length
decreasing_by
  simp only [List.length_drop, List.length_cons]
  omega

/-- Exact boundary cases for capacity chunking: empty, `≤ cap`, and `cap + 1`. -/
theorem chunk_empty {α : Type} (cap : Nat) (hcap : 0 < cap) :
    chunk cap hcap ([] : List α) = [] :=
  chunk_nil cap hcap

theorem chunk_le_cap {α : Type} (cap : Nat) (hcap : 0 < cap) (xs : List α)
    (hne : xs ≠ []) (hle : xs.length ≤ cap) :
    chunk cap hcap xs = [xs] := by
  cases xs with
  | nil => contradiction
  | cons x rest =>
      rw [chunk_cons]
      have htake : (x :: rest).take cap = x :: rest := List.take_of_length_le hle
      have hdrop : (x :: rest).drop cap = [] := List.drop_eq_nil_of_le hle
      rw [htake, hdrop, chunk_nil]

theorem chunk_cap_plus_one {α : Type} (cap : Nat) (hcap : 0 < cap) (xs : List α)
    (hlen : xs.length = cap + 1) :
    (chunk cap hcap xs).length = 2 ∧ (chunk cap hcap xs).flatten = xs := by
  cases xs with
  | nil => simp at hlen
  | cons x rest =>
      have hdrop_len : ((x :: rest).drop cap).length = 1 := by
        rw [List.length_drop, hlen]; omega
      have hdrop_ne : (x :: rest).drop cap ≠ [] := by
        intro hnil; rw [hnil] at hdrop_len; simp at hdrop_len
      refine ⟨?_, chunk_flatten cap hcap (x :: rest)⟩
      rw [chunk_cons, chunk_le_cap cap hcap _ hdrop_ne (by omega)]
      rfl

end Emaki.DrawingView.Interleave
