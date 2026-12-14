/-
  Interleave.lean: exact models for batched sprite emission in `odin/diagram_view`.

  Scope. Every statement is about unbounded `Nat` and `List` values, modeling the
  127-sprite take/drop batching loop, singleton direct emission, vertex-ID indexing,
  preflight offset bounds, tagged-span flattening, upload/byte accounting, and full
  scissor restoration across spans.

  Not covered (native / Metal test obligations): struct ABI layout/alignment,
  floating-point placement and scissor rounding, shader texel sampling, Metal API
  validation, resource lifetimes, and allocator behavior.

  No `sorry`, no `axiom`, no placeholders. Only core Lean axioms are used.
-/

namespace Emaki.DiagramView.Interleave

/-! ## 1. Constants and chunking recursion -/

/-- Maximum sprite records per `setVertexBytes` call: `127 * 32 = 4064 < 4096`. -/
def BATCH_CAP : Nat := 127
def CONST_BYTES : Nat := 32
def INLINE_LIMIT : Nat := 4096

/-- Recursive take/drop chunking with cap 127 (models the `k = min(remaining, 127)` loop). -/
def chunk127 {α : Type} : List α → List (List α)
  | [] => []
  | x :: xs =>
    let chunk := (x :: xs).take BATCH_CAP
    let rest := (x :: xs).drop BATCH_CAP
    chunk :: chunk127 rest
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Indexed take/drop chunking carrying each chunk's starting offset in the frame's
    `sprites` array (`off` advancing by `k` each iteration). -/
def chunk127Idx {α : Type} (base : Nat) : List α → List (Nat × List α)
  | [] => []
  | x :: xs =>
    let chunk := (x :: xs).take BATCH_CAP
    let rest := (x :: xs).drop BATCH_CAP
    (base, chunk) :: chunk127Idx (base + chunk.length) rest
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Flatten a list of chunks in order. -/
def flat {α : Type} : List (List α) → List α
  | [] => []
  | b :: bs => b ++ flat bs

/-- Attach ascending indices starting at `base` to a list of payloads. -/
def indexed {α : Type} (base : Nat) : List α → List (Nat × α)
  | [] => []
  | x :: xs => (base, x) :: indexed (base + 1) xs

/-- Expand indexed chunks back to `(original_index, payload)` pairs by indexing each chunk
    from its base offset `off` with local index `j = 0, 1, ..., k - 1`. -/
def expandIdx {α : Type} : List (Nat × List α) → List (Nat × α)
  | [] => []
  | (off, chunk) :: rest => indexed off chunk ++ expandIdx rest

/-- Empty input yields zero uploads. -/
theorem chunk127_nil {α : Type} : chunk127 ([] : List α) = [] := by
  simp [chunk127]

theorem chunk127Idx_nil {α : Type} (base : Nat) : chunk127Idx base ([] : List α) = [] := by
  simp [chunk127Idx]

/-- Singleton input yields one 1-element chunk (matching the direct singleton branch). -/
theorem chunk127_singleton {α : Type} (x : α) : chunk127 [x] = [[x]] := by
  unfold chunk127
  simp [BATCH_CAP, chunk127_nil]

theorem chunk127Idx_singleton {α : Type} (base : Nat) (x : α) :
    chunk127Idx base [x] = [(base, [x])] := by
  unfold chunk127Idx
  simp [BATCH_CAP, chunk127Idx_nil]

/-- Every chunk produced by `chunk127` is non-empty, at most 127 records, and strictly
    below Metal's 4096-byte `setVertexBytes` limit (`<= 4064`). -/
theorem chunk127_bounds {α : Type} :
    ∀ (xs : List α) (b : List α),
      b ∈ chunk127 xs →
      1 ≤ b.length ∧ b.length ≤ BATCH_CAP ∧
      b.length * CONST_BYTES ≤ 4064 ∧ b.length * CONST_BYTES < INLINE_LIMIT
  | [], b, hb => by
    simp [chunk127] at hb
  | x :: rest, b, hb => by
    unfold chunk127 at hb
    simp only [List.mem_cons] at hb
    rcases hb with rfl | hmem
    · have hlen_take : ((x :: rest).take BATCH_CAP).length = min BATCH_CAP (rest.length + 1) := by
        simp [List.length_take]
      have hpos : 1 ≤ ((x :: rest).take BATCH_CAP).length := by
        rw [hlen_take]; unfold BATCH_CAP; omega
      have hle : ((x :: rest).take BATCH_CAP).length ≤ BATCH_CAP := by
        rw [hlen_take]; exact Nat.min_le_left _ _
      refine ⟨hpos, hle, ?_, ?_⟩
      · unfold BATCH_CAP CONST_BYTES at *; omega
      · unfold BATCH_CAP CONST_BYTES INLINE_LIMIT at *; omega
    · exact chunk127_bounds ((x :: rest).drop BATCH_CAP) b hmem
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Flattening `chunk127 xs` reproduces `xs` identically (exact order and payloads). -/
theorem flat_chunk127 {α : Type} : ∀ xs : List α, flat (chunk127 xs) = xs
  | [] => by simp [chunk127, flat]
  | x :: rest => by
    unfold chunk127
    simp only [flat]
    rw [flat_chunk127 ((x :: rest).drop BATCH_CAP)]
    exact List.take_append_drop BATCH_CAP (x :: rest)
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

theorem indexed_append {α : Type} (base : Nat) (a b : List α) :
    indexed base (a ++ b) = indexed base a ++ indexed (base + a.length) b := by
  induction a generalizing base with
  | nil => simp [indexed]
  | cons x xs ih =>
    simp only [List.cons_append, indexed, List.length_cons]
    rw [ih (base + 1)]
    have heq : base + 1 + xs.length = base + (xs.length + 1) := by omega
    rw [heq]

/-- Flattening indexed chunks reproduces every original index `base + i` paired with its
    exact original payload. -/
theorem expandIdx_chunk127Idx {α : Type} :
    ∀ (xs : List α) (base : Nat), expandIdx (chunk127Idx base xs) = indexed base xs
  | [], base => by simp [chunk127Idx, expandIdx, indexed]
  | x :: rest, base => by
    unfold chunk127Idx
    simp only [expandIdx]
    rw [expandIdx_chunk127Idx ((x :: rest).drop BATCH_CAP)]
    rw [← indexed_append base ((x :: rest).take BATCH_CAP) ((x :: rest).drop BATCH_CAP)]
    rw [List.take_append_drop]
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Every indexed chunk `(off, chunk)` produced from `(base, xs)` stays within
    `[base, base + xs.length]` and has size `1..127`. -/
theorem chunk127Idx_ranges {α : Type} :
    ∀ (xs : List α) (base : Nat) (off : Nat) (chunk : List α),
      (off, chunk) ∈ chunk127Idx base xs →
      base ≤ off ∧ 1 ≤ chunk.length ∧ chunk.length ≤ BATCH_CAP ∧
      off + chunk.length ≤ base + xs.length
  | [], base, off, chunk, hmem => by
    simp [chunk127Idx] at hmem
  | x :: rest, base, off, chunk, hmem => by
    unfold chunk127Idx at hmem
    simp only [List.mem_cons] at hmem
    rcases hmem with hhead | htail
    · cases hhead
      have hltake : ((x :: rest).take BATCH_CAP).length = min BATCH_CAP (rest.length + 1) := by
        simp [List.length_take]
      have hlen_xs : (x :: rest).length = rest.length + 1 := rfl
      refine ⟨Nat.le_refl base, ?_, ?_, ?_⟩
      · rw [hltake]; unfold BATCH_CAP; omega
      · rw [hltake]; exact Nat.min_le_left _ _
      · rw [hltake, hlen_xs]; omega
    · have hrec := chunk127Idx_ranges ((x :: rest).drop BATCH_CAP)
        (base + ((x :: rest).take BATCH_CAP).length) off chunk htail
      have hltake : ((x :: rest).take BATCH_CAP).length = min BATCH_CAP (rest.length + 1) := by
        simp [List.length_take]
      have hldrop : ((x :: rest).drop BATCH_CAP).length = rest.length + 1 - BATCH_CAP := by
        simp [List.length_drop]
      have hlen_xs : (x :: rest).length = rest.length + 1 := rfl
      refine ⟨by omega, hrec.2.1, hrec.2.2.1, ?_⟩
      rw [hltake, hldrop] at hrec
      rw [hlen_xs]
      omega
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Exact ceiling upload count: `(chunk127 xs).length = ceil(xs.length / 127)`. -/
theorem chunk127_length {α : Type} :
    ∀ xs : List α, (chunk127 xs).length = (xs.length + BATCH_CAP - 1) / BATCH_CAP
  | [] => by
    simp [chunk127, BATCH_CAP]
  | x :: rest => by
    unfold chunk127
    simp only [List.length_cons]
    rw [chunk127_length ((x :: rest).drop BATCH_CAP)]
    have hldrop : ((x :: rest).drop BATCH_CAP).length = rest.length + 1 - BATCH_CAP := by
      simp [List.length_drop]
    rw [hldrop]
    unfold BATCH_CAP
    omega
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

theorem chunk127Idx_length {α : Type} :
    ∀ (xs : List α) (base : Nat),
      (chunk127Idx base xs).length = (xs.length + BATCH_CAP - 1) / BATCH_CAP
  | [], base => by
    simp [chunk127Idx, BATCH_CAP]
  | x :: rest, base => by
    unfold chunk127Idx
    simp only [List.length_cons]
    rw [chunk127Idx_length ((x :: rest).drop BATCH_CAP)]
    have hldrop : ((x :: rest).drop BATCH_CAP).length = rest.length + 1 - BATCH_CAP := by
      simp [List.length_drop]
    rw [hldrop]
    unfold BATCH_CAP
    omega
termination_by xs => xs.length
decreasing_by
  simp [BATCH_CAP, List.length_drop]
  omega

/-- Boundary upload counts: 0 -> 0, 1 -> 1, 126 -> 1, 127 -> 1, 128 -> 2, 254 -> 2, 255 -> 3. -/
theorem upload_count_boundaries :
    (0 + BATCH_CAP - 1) / BATCH_CAP = 0 ∧
    (1 + BATCH_CAP - 1) / BATCH_CAP = 1 ∧
    (126 + BATCH_CAP - 1) / BATCH_CAP = 1 ∧
    (127 + BATCH_CAP - 1) / BATCH_CAP = 1 ∧
    (128 + BATCH_CAP - 1) / BATCH_CAP = 2 ∧
    (254 + BATCH_CAP - 1) / BATCH_CAP = 2 ∧
    (255 + BATCH_CAP - 1) / BATCH_CAP = 3 := by
  unfold BATCH_CAP
  omega

/-- Total sprite draws and constant bytes summed over chunks equal the original count and
    `32 * n` bytes (identical byte total to scalar emission). -/
def sumDraws {α : Type} : List (List α) → Nat
  | [] => 0
  | b :: bs => b.length + sumDraws bs

def sumBytes {α : Type} : List (List α) → Nat
  | [] => 0
  | b :: bs => b.length * CONST_BYTES + sumBytes bs

theorem sumDraws_eq_flat_length {α : Type} :
    ∀ bs : List (List α), sumDraws bs = (flat bs).length
  | [] => rfl
  | b :: bs => by
    simp only [sumDraws, flat, List.length_append, sumDraws_eq_flat_length bs]

theorem sumBytes_eq_sumDraws_mul {α : Type} :
    ∀ bs : List (List α), sumBytes bs = sumDraws bs * CONST_BYTES
  | [] => rfl
  | b :: bs => by
    simp only [sumBytes, sumDraws, sumBytes_eq_sumDraws_mul bs, Nat.add_mul]

theorem chunk127_draws_and_bytes {α : Type} (xs : List α) :
    sumDraws (chunk127 xs) = xs.length ∧
    sumBytes (chunk127 xs) = xs.length * CONST_BYTES := by
  have hd : sumDraws (chunk127 xs) = xs.length := by
    rw [sumDraws_eq_flat_length, flat_chunk127]
  refine ⟨hd, ?_⟩
  rw [sumBytes_eq_sumDraws_mul, hd]

/-! ## 2. Vertex ID, corner decoding and preflight offset bounds -/

/-- For local record `j < k <= 127` and triangle-strip corner `c < 4`, the vertex ID
    `vid = 4 * j + c` decodes via `vid >> 2` (`vid / 4`) to `j` and `vid & 3` (`vid % 4`)
    to `c`, fits in `[0, 507]`, and addresses valid bytes inside the uploaded prefix strictly
    below 4096 bytes. -/
theorem vertex_id_decode_and_bounds (k j c : Nat)
    (hk : k ≤ BATCH_CAP) (hj : j < k) (hc : c < 4) :
    (4 * j + c) / 4 = j ∧
    (4 * j + c) % 4 = c ∧
    4 * j + c ≤ 507 ∧
    j < k ∧
    j * CONST_BYTES + CONST_BYTES ≤ k * CONST_BYTES ∧
    k * CONST_BYTES ≤ 4064 ∧
    k * CONST_BYTES < INLINE_LIMIT := by
  unfold BATCH_CAP CONST_BYTES INLINE_LIMIT at *
  omega

/-- Direct loop invariant relating natural-number offsets in the batched emitter to the
    whole-frame preflight bound `first + count <= total`. -/
theorem loop_step_bounds (first count total rem : Nat)
    (hpref : first + count ≤ total)
    (hrem_pos : 0 < rem)
    (hrem_le : rem ≤ count) :
    let off := first + (count - rem)
    let k := min rem BATCH_CAP
    1 ≤ k ∧
    k ≤ BATCH_CAP ∧
    k ≤ rem ∧
    off + k ≤ first + count ∧
    off + k ≤ total ∧
    (∀ j : Nat, j < k → off + j < first + count ∧ off + j < total) ∧
    rem - k < rem ∧
    rem - k ≤ count ∧
    off + k = first + (count - (rem - k)) := by
  unfold BATCH_CAP
  dsimp only
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> omega

/-- Lifting `chunk127Idx_ranges` to the preflight bound `first + xs.length <= total`:
    every local index `j < chunk.length` accesses an in-bounds sprite op `off + j < total`. -/
theorem chunk127Idx_preflight_in_bounds {α : Type}
    (xs : List α) (first total off j : Nat) (chunk : List α)
    (hpref : first + xs.length ≤ total)
    (hmem : (off, chunk) ∈ chunk127Idx first xs)
    (hj : j < chunk.length) :
    off + j < first + xs.length ∧ off + j < total := by
  have hr := chunk127Idx_ranges xs first off chunk hmem
  omega

/-! ## 3. Lifting over tagged spans (Quads, Paths, Sprites) -/

/-- One emitted operation across the three diagram-view pipelines. -/
inductive Ev (Q P S : Type) where
  | quad : Q → Ev Q P S
  | path : P → Ev Q P S
  | sprite : S → Ev Q P S

/-- One tagged span of prepared operations (`Op_Kind` in `frame.odin`). -/
inductive Span (Q P S : Type) where
  | quads : List Q → Span Q P S
  | paths : List P → Span Q P S
  | sprites : List S → Span Q P S

/-- Baseline scalar emission of one span. -/
def spanScalar {Q P S : Type} : Span Q P S → List (Ev Q P S)
  | Span.quads qs => qs.map Ev.quad
  | Span.paths ps => ps.map Ev.path
  | Span.sprites ss => ss.map Ev.sprite

/-- Candidate emission of one span: quads and paths are untouched; singleton sprites take
    the direct single-upload branch; multi-sprite spans chunk via `chunk127`. -/
def spanBatched {Q P S : Type} : Span Q P S → List (Ev Q P S)
  | Span.quads qs => qs.map Ev.quad
  | Span.paths ps => ps.map Ev.path
  | Span.sprites [] => []
  | Span.sprites [s] => [Ev.sprite s]
  | Span.sprites (s1 :: s2 :: rest) => (flat (chunk127 (s1 :: s2 :: rest))).map Ev.sprite

/-- Whole-frame scalar and batched traces. -/
def frameScalar {Q P S : Type} : List (Span Q P S) → List (Ev Q P S)
  | [] => []
  | sp :: rest => spanScalar sp ++ frameScalar rest

def frameBatched {Q P S : Type} : List (Span Q P S) → List (Ev Q P S)
  | [] => []
  | sp :: rest => spanBatched sp ++ frameBatched rest

theorem spanBatched_eq_spanScalar {Q P S : Type} (sp : Span Q P S) :
    spanBatched sp = spanScalar sp := by
  cases sp with
  | quads qs => rfl
  | paths ps => rfl
  | sprites ss =>
    cases ss with
    | nil => rfl
    | cons s1 rest =>
      cases rest with
      | nil => rfl
      | cons s2 tail =>
        simp only [spanBatched, spanScalar, flat_chunk127]

/-- Flattening the candidate batched emission over any tagged span list produces the exact
    same sequence of operations as the scalar baseline. -/
theorem frameBatched_eq_frameScalar {Q P S : Type} (fs : List (Span Q P S)) :
    frameBatched fs = frameScalar fs := by
  induction fs with
  | nil => rfl
  | cons sp rest ih =>
    simp only [frameBatched, frameScalar, spanBatched_eq_spanScalar sp, ih]

theorem frameScalar_append {Q P S : Type} (a b : List (Span Q P S)) :
    frameScalar (a ++ b) = frameScalar a ++ frameScalar b := by
  induction a with
  | nil => rfl
  | cons sp rest ih =>
    simp only [List.cons_append, frameScalar, ih, List.append_assoc]

/-- Span boundaries are preserved; spans are never reordered or merged across boundaries
    (including across an invisible/empty path span). -/
theorem frameBatched_append {Q P S : Type} (a b : List (Span Q P S)) :
    frameBatched (a ++ b) = frameBatched a ++ frameBatched b := by
  rw [frameBatched_eq_frameScalar, frameBatched_eq_frameScalar, frameBatched_eq_frameScalar]
  exact frameScalar_append a b

/-- Under any ordered pixel/state fold, batched emission yields the exact same result as
    scalar emission. -/
theorem batched_eq_scalar_fold {Q P S β : Type}
    (step : β → Ev Q P S → β) (init : β) (fs : List (Span Q P S)) :
    (frameBatched fs).foldl step init = (frameScalar fs).foldl step init := by
  rw [frameBatched_eq_frameScalar]

/-! ## 4. Frame-level sprite upload and byte accounting -/

def spanScalarUploads {Q P S : Type} : Span Q P S → Nat
  | Span.quads _ => 0
  | Span.paths _ => 0
  | Span.sprites ss => ss.length

def spanBatchedUploads {Q P S : Type} : Span Q P S → Nat
  | Span.quads _ => 0
  | Span.paths _ => 0
  | Span.sprites [] => 0
  | Span.sprites [_] => 1
  | Span.sprites (s1 :: s2 :: rest) => (chunk127 (s1 :: s2 :: rest)).length

def frameScalarUploads {Q P S : Type} : List (Span Q P S) → Nat
  | [] => 0
  | sp :: rest => spanScalarUploads sp + frameScalarUploads rest

def frameBatchedUploads {Q P S : Type} : List (Span Q P S) → Nat
  | [] => 0
  | sp :: rest => spanBatchedUploads sp + frameBatchedUploads rest

/-- Exact per-span batched upload count is `ceil(n / 127)` for all `n` (including 0 and 1). -/
theorem spanBatchedUploads_eq_ceil {Q P S : Type} (ss : List S) :
    spanBatchedUploads (Span.sprites ss : Span Q P S) = (ss.length + BATCH_CAP - 1) / BATCH_CAP := by
  cases ss with
  | nil => simp [spanBatchedUploads, BATCH_CAP]
  | cons s1 rest =>
    cases rest with
    | nil => simp [spanBatchedUploads, BATCH_CAP]
    | cons s2 tail =>
      simp only [spanBatchedUploads]
      exact chunk127_length (s1 :: s2 :: tail)

theorem spanBatchedUploads_le_scalar {Q P S : Type} (sp : Span Q P S) :
    spanBatchedUploads sp ≤ spanScalarUploads sp := by
  cases sp with
  | quads _ => exact Nat.le_refl 0
  | paths _ => exact Nat.le_refl 0
  | sprites ss =>
    rw [spanBatchedUploads_eq_ceil]
    simp only [spanScalarUploads]
    unfold BATCH_CAP
    omega

/-- Across any frame, batched emission never performs more `setVertexBytes` uploads than
    scalar emission. -/
theorem frameBatchedUploads_le_scalar {Q P S : Type} (fs : List (Span Q P S)) :
    frameBatchedUploads fs ≤ frameScalarUploads fs := by
  induction fs with
  | nil => exact Nat.le_refl 0
  | cons sp rest ih =>
    simp only [frameBatchedUploads, frameScalarUploads]
    have hsp := spanBatchedUploads_le_scalar sp
    omega

/-- Whenever any sprite span has at least 2 sprites, batched emission issues strictly fewer
    `setVertexBytes` uploads than scalar emission. -/
theorem frameBatchedUploads_lt_of_multi {Q P S : Type}
    (pre post : List (Span Q P S)) (s1 s2 : S) (tail : List S) :
    frameBatchedUploads (pre ++ Span.sprites (s1 :: s2 :: tail) :: post) <
      frameScalarUploads (pre ++ Span.sprites (s1 :: s2 :: tail) :: post) := by
  have hspan :
      spanBatchedUploads (Span.sprites (s1 :: s2 :: tail) : Span Q P S) <
      spanScalarUploads (Span.sprites (s1 :: s2 :: tail) : Span Q P S) := by
    rw [spanBatchedUploads_eq_ceil]
    simp only [spanScalarUploads, List.length_cons]
    unfold BATCH_CAP
    omega
  have hpre := frameBatchedUploads_le_scalar pre
  have hpost := frameBatchedUploads_le_scalar post
  have hadd_b : ∀ (a b : List (Span Q P S)),
      frameBatchedUploads (a ++ b) = frameBatchedUploads a + frameBatchedUploads b := by
    intro a b
    induction a with
    | nil => simp [frameBatchedUploads]
    | cons x xs ih => simp [frameBatchedUploads, ih, Nat.add_assoc]
  have hadd_s : ∀ (a b : List (Span Q P S)),
      frameScalarUploads (a ++ b) = frameScalarUploads a + frameScalarUploads b := by
    intro a b
    induction a with
    | nil => simp [frameScalarUploads]
    | cons x xs ih => simp [frameScalarUploads, ih, Nat.add_assoc]
  rw [hadd_b, hadd_s]
  simp only [frameBatchedUploads, frameScalarUploads]
  omega

/-- A span of 255 sprites uses 3 uploads; 255 singleton spans use 255 uploads. -/
theorem singletons_upload_count {Q P S : Type} (ss : List S) :
    frameBatchedUploads (ss.map (fun s => (Span.sprites [s] : Span Q P S))) = ss.length := by
  induction ss with
  | nil => rfl
  | cons s rest ih =>
    simp only [List.map_cons, frameBatchedUploads, spanBatchedUploads, ih, List.length_cons]
    exact Nat.add_comm 1 rest.length

/-- Per-span constant bytes uploaded match scalar exactly. -/
def spanScalarBytes {Q P S : Type} : Span Q P S → Nat
  | Span.quads _ => 0
  | Span.paths _ => 0
  | Span.sprites ss => ss.length * CONST_BYTES

def spanBatchedBytes {Q P S : Type} : Span Q P S → Nat
  | Span.quads _ => 0
  | Span.paths _ => 0
  | Span.sprites [] => 0
  | Span.sprites [_] => CONST_BYTES
  | Span.sprites (s1 :: s2 :: rest) => sumBytes (chunk127 (s1 :: s2 :: rest))

theorem spanBatchedBytes_eq_scalar {Q P S : Type} (sp : Span Q P S) :
    spanBatchedBytes sp = spanScalarBytes sp := by
  cases sp with
  | quads _ => rfl
  | paths _ => rfl
  | sprites ss =>
    cases ss with
    | nil => simp [spanBatchedBytes, spanScalarBytes]
    | cons s1 rest =>
      cases rest with
      | nil => simp [spanBatchedBytes, spanScalarBytes]
      | cons s2 tail =>
        simp only [spanBatchedBytes, spanScalarBytes]
        exact (chunk127_draws_and_bytes (s1 :: s2 :: tail)).2

/-! ## 5. Scissor restoration invariant across batched sprite spans -/

/-- Scissor state at span boundaries: `full` or `narrow`. -/
inductive ScissorState where
  | full : ScissorState
  | narrow : ScissorState
deriving DecidableEq

/-- Transition across one span in `view_encode`:
    - Quads inherit the incoming scissor;
    - Paths set `full` if any path is visible (`vis = true`), or leave scissor unchanged if
      all paths in the span are invisible (`vis = false`);
    - Sprites (whether singleton or multi-chunk batched) apply per-draw scissors and always
      restore `full` at the span boundary. -/
def spanScissor (incoming : ScissorState) : Span Unit Bool ScissorState → ScissorState
  | Span.quads _ => incoming
  | Span.paths ps => if ps.any id then ScissorState.full else incoming
  | Span.sprites _ => ScissorState.full

/-- Every span sees `full` scissor when `view_encode` starts with `full`, including a quad
    span immediately after a narrow sprite span and an invisible path span. -/
theorem spanScissor_preserves_full (sp : Span Unit Bool ScissorState) :
    spanScissor ScissorState.full sp = ScissorState.full := by
  cases sp with
  | quads _ => rfl
  | paths ps =>
    simp only [spanScissor]
    cases ps.any id <;> rfl
  | sprites _ => rfl

def frameScissor : ScissorState → List (Span Unit Bool ScissorState) → ScissorState
  | cur, [] => cur
  | cur, sp :: rest => frameScissor (spanScissor cur sp) rest

theorem frameScissor_preserves_full (fs : List (Span Unit Bool ScissorState)) :
    frameScissor ScissorState.full fs = ScissorState.full := by
  induction fs with
  | nil => rfl
  | cons sp rest ih =>
    simp only [frameScissor, spanScissor_preserves_full sp, ih]

/-- Sentinel case: narrow sprite span -> invisible path span -> quad span sees `full`. -/
theorem narrow_sprite_invisible_path_quad_sees_full :
    frameScissor ScissorState.full
      [Span.sprites [ScissorState.narrow], Span.paths [false]] = ScissorState.full := rfl

end Emaki.DiagramView.Interleave
