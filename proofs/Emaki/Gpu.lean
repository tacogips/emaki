/-
The renderer's bookkeeping for the GPU: where a glyph cell goes in the atlas texture, which
geometry blocks a text segment owns, and where an instance sits in the vertex buffer.

These model the existing code in `src/render/atlas.ts`, `segments.ts` and `geometry.ts`. What the GPU
then does with the texture and the buffers (rasterization, shaders, drivers) is outside any proof;
what is proved is that it is never handed overlapping atlas cells, a block owned twice, or a write
outside its buffer.
-/
namespace Emaki.Gpu

/-! ## Atlas: shelf packing -/

structure Rect where
  x : Nat
  y : Nat
  w : Nat
  h : Nat
  deriving DecidableEq, Repr

/-- Two rectangles share no texel. -/
def Rect.Disjoint (a b : Rect) : Prop :=
  a.x + a.w ≤ b.x ∨ b.x + b.w ≤ a.x ∨ a.y + a.h ≤ b.y ∨ b.y + b.h ≤ a.y

/-- The packing cursor of `GlyphAtlas`: cells fill a shelf left to right, then a new shelf starts
    below the tallest cell of the current one. `cells` are the cells of this texture generation,
    newest first; the first one ever is the 2×2 block of white texels at the origin. -/
structure Atlas where
  width : Nat
  height : Nat
  x : Nat := 2
  y : Nat := 0
  shelf : Nat := 2
  cells : List Rect := [⟨0, 0, 2, 2⟩]
  deriving Repr

def Atlas.init (width height : Nat) : Atlas := { width, height }

/-- Place a `w × h` cell, or fail when it does not fit. Mirrors the placement in `GlyphAtlas.cell`. -/
def Atlas.place (a : Atlas) (w h : Nat) : Option (Rect × Atlas) :=
  if a.width < w ∨ a.height < h then none
  else if a.x + w ≤ a.width then
    if a.y + h ≤ a.height then
      some (⟨a.x, a.y, w, h⟩, { a with x := a.x + w, shelf := max a.shelf h, cells := ⟨a.x, a.y, w, h⟩ :: a.cells })
    else none
  else
    if a.y + a.shelf + h ≤ a.height then
      some (⟨0, a.y + a.shelf, w, h⟩,
        { a with x := w, y := a.y + a.shelf, shelf := h, cells := ⟨0, a.y + a.shelf, w, h⟩ :: a.cells })
    else none

/-- A cell is inside the texture and either on an earlier shelf or on the current one, left of the cursor. -/
structure Placed (a : Atlas) (c : Rect) : Prop where
  right : c.x + c.w ≤ a.width
  bottom : c.y + c.h ≤ a.height
  shelf : c.y + c.h ≤ a.y ∨ (c.y = a.y ∧ c.x + c.w ≤ a.x ∧ c.h ≤ a.shelf)

structure Atlas.Inv (a : Atlas) : Prop where
  placed : ∀ c ∈ a.cells, Placed a c
  disjoint : a.cells.Pairwise Rect.Disjoint

theorem Atlas.init_inv (width height : Nat) (hw : 2 ≤ width) (hh : 2 ≤ height) : (Atlas.init width height).Inv := by
  refine ⟨?_, ?_⟩
  · intro c hc
    simp only [Atlas.init, List.mem_singleton] at hc
    subst hc
    exact ⟨hw, hh, Or.inr ⟨rfl, Nat.le_refl _, Nat.le_refl _⟩⟩
  · simp [Atlas.init]

/-- A placed cell lies inside the texture, overlaps no cell placed before it (nor the white texels),
    and leaves the atlas in a state where the same holds for the next one. -/
theorem Atlas.place_inv (a : Atlas) (w h : Nat) (r : Rect) (b : Atlas) (hinv : a.Inv)
    (hp : a.place w h = some (r, b)) :
    b.Inv ∧ r.x + r.w ≤ a.width ∧ r.y + r.h ≤ a.height ∧ (∀ c ∈ a.cells, r.Disjoint c) ∧ b.cells = r :: a.cells := by
  unfold Atlas.place at hp
  split at hp
  · simp at hp
  · rename_i hfit
    have hw : w ≤ a.width := by omega
    split at hp
    · rename_i hx
      split at hp
      · rename_i hy
        simp only [Option.some.injEq, Prod.mk.injEq] at hp
        obtain ⟨rfl, rfl⟩ := hp
        have hdis : ∀ c ∈ a.cells, Rect.Disjoint ⟨a.x, a.y, w, h⟩ c := by
          intro c hc
          have pc := hinv.placed c hc
          rcases pc.shelf with hs | ⟨_, hs, _⟩
          · right; right; right; exact hs
          · right; left; exact hs
        refine ⟨⟨?_, ?_⟩, hx, hy, hdis, rfl⟩
        · intro c hc
          simp only [List.mem_cons] at hc
          rcases hc with rfl | hc
          · exact ⟨hx, hy, Or.inr ⟨rfl, Nat.le_refl _, Nat.le_max_right _ _⟩⟩
          · have pc := hinv.placed c hc
            refine ⟨pc.right, pc.bottom, ?_⟩
            rcases pc.shelf with hs | ⟨h1, h2, h3⟩
            · exact Or.inl hs
            · exact Or.inr ⟨h1, by simp only; omega, by simp only; omega⟩
        · exact List.pairwise_cons.mpr ⟨hdis, hinv.disjoint⟩
      · simp at hp
    · rename_i hx
      split at hp
      · rename_i hy
        simp only [Option.some.injEq, Prod.mk.injEq] at hp
        obtain ⟨rfl, rfl⟩ := hp
        have hbelow : ∀ c ∈ a.cells, c.y + c.h ≤ a.y + a.shelf := by
          intro c hc
          have pc := hinv.placed c hc
          rcases pc.shelf with hs | ⟨h1, _, h3⟩ <;> omega
        have hdis : ∀ c ∈ a.cells, Rect.Disjoint ⟨0, a.y + a.shelf, w, h⟩ c := by
          intro c hc
          right; right; right; exact hbelow c hc
        refine ⟨⟨?_, ?_⟩, by simpa using hw, hy, hdis, rfl⟩
        · intro c hc
          simp only [List.mem_cons] at hc
          rcases hc with rfl | hc
          · exact ⟨by simpa using hw, hy, Or.inr ⟨rfl, by simp, Nat.le_refl _⟩⟩
          · have pc := hinv.placed c hc
            exact ⟨pc.right, pc.bottom, Or.inl (hbelow c hc)⟩
        · exact List.pairwise_cons.mpr ⟨hdis, hinv.disjoint⟩
      · simp at hp

/-! ### The atlas over frames: per-frame upload budget, growth and reset -/

def maxAtlasBytes : Nat := 16 * 1024 * 1024
/-- The ledger's limit for atlas textures; the old texture is still reserved while the new one is created. -/
def atlasBudget : Nat := 16 * 1024 * 1024

structure Frames where
  atlas : Atlas
  maxTexture : Nat
  generation : Nat := 1
  budget : Nat := 1048576
  frameBytes : Nat := 0
  pendingGrowth : Bool := false
  deriving Repr

def Frames.init (maxTexture : Nat) : Frames :=
  { atlas := Atlas.init (min 1024 maxTexture) (min 1024 maxTexture), maxTexture }

/-- `GlyphAtlas.cell` for a cell that is not cached yet. -/
def Frames.cell (f : Frames) (w h : Nat) : Option Rect × Frames :=
  if f.budget - f.frameBytes < w * h * 4 ∨ f.atlas.width < w ∨ f.atlas.height < h then (none, f)
  else
    match f.atlas.place w h with
    | some (r, a) => (some r, { f with atlas := a, frameBytes := f.frameBytes + w * h * 4 })
    | none => (none, { f with pendingGrowth := true })

def nextWidth (w maxTexture : Nat) : Nat := if w < 2048 then min (min 2048 (w * 2)) maxTexture else w
def nextHeight (w h maxTexture : Nat) : Nat :=
  if nextWidth w maxTexture = w then min (min 2048 (h * 2)) maxTexture else h

/-- Whether the texture can grow to the next size: the size changes, fits the atlas limit, and the
    ledger can hold the new texture while the old one is still reserved. -/
def canGrow (w h maxTexture : Nat) : Bool :=
  let nw := nextWidth w maxTexture
  let nh := nextHeight w h maxTexture
  !(nw = w ∧ nh = h) && decide (nw * nh * 4 ≤ maxAtlasBytes) && decide (w * h * 4 + nw * nh * 4 ≤ atlasBudget)

/-- `GlyphAtlas.beginFrame`: a pending growth doubles one side, or resets the texture when it cannot. -/
def Frames.beginFrame (f : Frames) : Frames :=
  let f := { f with frameBytes := 0 }
  if f.pendingGrowth then
    let w := f.atlas.width
    let h := f.atlas.height
    { f with pendingGrowth := false, generation := f.generation + 1
             atlas := if canGrow w h f.maxTexture then Atlas.init (nextWidth w f.maxTexture) (nextHeight w h f.maxTexture)
                      else Atlas.init w h }
  else f

theorem Frames.init_inv (maxTexture : Nat) (h : 2 ≤ maxTexture) : (Frames.init maxTexture).atlas.Inv :=
  Atlas.init_inv _ _ (by omega) (by omega)

theorem Frames.cell_inv (f : Frames) (w h : Nat) (hinv : f.atlas.Inv) : (f.cell w h).2.atlas.Inv := by
  unfold Frames.cell
  split
  · exact hinv
  · split
    · rename_i r a hp
      exact (Atlas.place_inv f.atlas w h r a hinv hp).1
    · exact hinv

theorem nextWidth_ge (w maxTexture : Nat) (hw : 2 ≤ w) (hm : 2 ≤ maxTexture) : 2 ≤ nextWidth w maxTexture := by
  unfold nextWidth; split <;> omega

theorem nextHeight_ge (w h maxTexture : Nat) (hh : 2 ≤ h) (hm : 2 ≤ maxTexture) : 2 ≤ nextHeight w h maxTexture := by
  unfold nextHeight; split <;> omega

/-- Growing or resetting starts a new, empty generation; the texture never shrinks below 2×2. -/
theorem Frames.beginFrame_inv (f : Frames) (hinv : f.atlas.Inv) (hw : 2 ≤ f.atlas.width) (hh : 2 ≤ f.atlas.height)
    (hm : 2 ≤ f.maxTexture) : f.beginFrame.atlas.Inv := by
  unfold Frames.beginFrame
  simp only
  split
  · simp only
    split
    · exact Atlas.init_inv _ _ (nextWidth_ge _ _ hw hm) (nextHeight_ge _ _ _ hh hm)
    · exact Atlas.init_inv _ _ hw hh
  · exact hinv

/-- With the ledger's 16 MiB atlas limit, a 2048×1024 texture cannot grow to 2048×2048: the old
    8 MiB texture is still reserved when the 16 MiB one is requested. -/
theorem no_growth_to_full_size : canGrow 2048 1024 4096 = false := by decide

/-! ## Geometry blocks of text segments -/

/-- Most blocks the text layer may use (`MAX_TEXT_BLOCKS`). -/
def maxBlocks : Nat := 1536

/-- The allocator in `SegmentCache`: released blocks are reused (most recently released first)
    before the high-water mark advances. `owned` are the blocks currently held by segments. -/
structure Blocks where
  free : List Nat := []
  high : Nat := 0
  owned : List Nat := []
  deriving Repr

def Blocks.alloc (b : Blocks) : Option (Nat × Blocks) :=
  match b.free with
  | f :: rest => some (f, { b with free := rest, owned := f :: b.owned })
  | [] => if b.high < maxBlocks then some (b.high, { b with high := b.high + 1, owned := b.high :: b.owned }) else none

def Blocks.release (b : Blocks) (block : Nat) : Blocks :=
  if block ∈ b.owned then { b with owned := b.owned.erase block, free := block :: b.free } else b

/-- Every block below the high-water mark is either free or owned, exactly once, and the mark
    respects the limit. -/
structure Blocks.Inv (b : Blocks) : Prop where
  nodup : (b.free ++ b.owned).Nodup
  below : ∀ x ∈ b.free ++ b.owned, x < b.high
  count : (b.free ++ b.owned).length = b.high
  limit : b.high ≤ maxBlocks

theorem Blocks.init_inv : ({} : Blocks).Inv := ⟨by simp, by simp, rfl, by simp [maxBlocks]⟩

/-- An allocated block is within the limit, was not owned by anyone, and the bookkeeping stays exact. -/
theorem Blocks.alloc_inv (b : Blocks) (x : Nat) (c : Blocks) (hinv : b.Inv) (ha : b.alloc = some (x, c)) :
    c.Inv ∧ x < maxBlocks ∧ x ∉ b.owned ∧ c.owned = x :: b.owned := by
  unfold Blocks.alloc at ha
  split at ha
  · rename_i f rest hfree
    simp only [Option.some.injEq, Prod.mk.injEq] at ha
    obtain ⟨rfl, rfl⟩ := ha
    have hnd := hinv.nodup
    rw [hfree] at hnd
    have hbelow := hinv.below
    have hcount := hinv.count
    rw [hfree] at hbelow hcount
    have hnotin : f ∉ rest ++ b.owned := (List.nodup_cons.mp hnd).1
    refine ⟨⟨?_, ?_, ?_, hinv.limit⟩, ?_, ?_, rfl⟩
    · have h1 := (List.nodup_cons.mp hnd).2
      have : (rest ++ f :: b.owned).Perm (f :: (rest ++ b.owned)) := List.perm_middle
      exact this.nodup_iff.mpr (List.nodup_cons.mpr ⟨hnotin, h1⟩)
    · intro y hy
      apply hbelow
      simp only [List.mem_append, List.mem_cons] at hy ⊢
      rcases hy with hy | hy | hy
      · exact Or.inl (Or.inr hy)
      · exact Or.inl (Or.inl hy)
      · exact Or.inr hy
    · simp only [List.length_append, List.length_cons] at hcount ⊢; omega
    · have := hbelow f (by simp)
      have := hinv.limit; omega
    · intro hmem; exact hnotin (List.mem_append_right _ hmem)
  · rename_i hfree
    split at ha
    · rename_i hlt
      simp only [Option.some.injEq, Prod.mk.injEq] at ha
      obtain ⟨rfl, rfl⟩ := ha
      have hnd := hinv.nodup
      have hbelow := hinv.below
      have hcount := hinv.count
      rw [hfree] at hnd hbelow hcount
      simp only [List.nil_append] at hnd hbelow hcount
      have hnotin : b.high ∉ b.owned := fun hmem => Nat.lt_irrefl _ (hbelow _ hmem)
      refine ⟨⟨?_, ?_, ?_, hlt⟩, hlt, hnotin, rfl⟩
      · simp only [hfree, List.nil_append]; exact List.nodup_cons.mpr ⟨hnotin, hnd⟩
      · intro y hy
        simp only [hfree, List.nil_append, List.mem_cons] at hy
        rcases hy with rfl | hy
        · exact Nat.lt_succ_self _
        · exact Nat.lt_succ_of_lt (hbelow y hy)
      · simp only [hfree, List.nil_append, List.length_cons]; omega
    · simp at ha

/-- While fewer than the limit are owned, allocation succeeds: the "ran out half way" branch in
    `SegmentCache.allocateBlocks` cannot be reached once its up-front count check has passed. -/
theorem Blocks.alloc_isSome (b : Blocks) (hinv : b.Inv) (hroom : b.owned.length < maxBlocks) : b.alloc.isSome := by
  unfold Blocks.alloc
  split
  · rfl
  · rename_i hfree
    have hcount := hinv.count
    rw [hfree] at hcount
    simp only [List.nil_append] at hcount
    have : b.high < maxBlocks := by omega
    simp [this]

theorem Blocks.release_inv (b : Blocks) (block : Nat) (hinv : b.Inv) : (b.release block).Inv := by
  unfold Blocks.release
  split
  · rename_i hmem
    have hperm : (block :: b.free ++ b.owned.erase block).Perm (b.free ++ b.owned) := by
      have h1 : (block :: b.owned.erase block).Perm b.owned := (List.perm_cons_erase hmem).symm
      have h2 : (block :: b.free ++ b.owned.erase block).Perm (b.free ++ block :: b.owned.erase block) := List.perm_middle.symm
      exact h2.trans (List.Perm.append_left _ h1)
    refine ⟨hperm.nodup_iff.mpr hinv.nodup, ?_, ?_, hinv.limit⟩
    · intro y hy; exact hinv.below y (hperm.mem_iff.mp hy)
    · rw [hperm.length_eq]; exact hinv.count
  · exact hinv

/-! ## Instance buffer layout -/

/-- Bytes per instance and instances per block (`INSTANCE_BYTES`, `INSTANCES_PER_BLOCK`). -/
def instanceBytes : Nat := 32
def blockInstances : Nat := 64
def blockBytes : Nat := blockInstances * instanceBytes

/-- `InstanceWriter.padToBlock`: the instance count rounded up to a whole block. -/
def padToBlock (n : Nat) : Nat := (n + (blockInstances - 1)) / blockInstances * blockInstances

theorem padToBlock_ge (n : Nat) : n ≤ padToBlock n := by unfold padToBlock blockInstances; omega
theorem padToBlock_lt (n : Nat) : padToBlock n < n + blockInstances := by unfold padToBlock blockInstances; omega
theorem padToBlock_aligned (n : Nat) : padToBlock n % blockInstances = 0 := by unfold padToBlock; exact Nat.mul_mod_left _ _

/-- Instance `i` of block `b` occupies these bytes of the layer buffer. -/
def instanceOffset (block i : Nat) : Nat := block * blockBytes + i * instanceBytes

/-- Instances of different blocks never share a byte, so uploading one segment's blocks cannot
    disturb another segment's geometry. -/
theorem blocks_disjoint (b c i j : Nat) (hi : i < blockInstances) (hj : j < blockInstances) (hbc : b < c) :
    instanceOffset b i + instanceBytes ≤ instanceOffset c j := by
  unfold instanceOffset blockBytes instanceBytes blockInstances at *
  have : (b + 1) * (64 * 32) ≤ c * (64 * 32) := Nat.mul_le_mul_right _ hbc
  omega

/-- A write of instance `i` of a block below the limit stays inside a buffer sized for the limit. -/
theorem instance_in_buffer (b i : Nat) (hb : b < maxBlocks) (hi : i < blockInstances) :
    instanceOffset b i + instanceBytes ≤ maxBlocks * blockBytes := by
  unfold instanceOffset blockBytes instanceBytes blockInstances maxBlocks at *
  omega

/-- The writer's storage doubles until it holds `required` bytes (`InstanceWriter.ensure`). -/
def growTo : Nat → Nat → Nat → Nat
  | 0, capacity, _ => capacity
  | fuel + 1, capacity, required => if capacity < required then growTo fuel (capacity * 2) required else capacity

theorem growTo_ge (fuel capacity required : Nat) (hc : 0 < capacity) (hf : required ≤ capacity * 2 ^ fuel) :
    required ≤ growTo fuel capacity required := by
  induction fuel generalizing capacity with
  | zero => simpa [growTo] using hf
  | succ n ih =>
    unfold growTo
    split
    · exact ih (capacity * 2) (by omega) (by rw [Nat.pow_succ] at hf; rw [Nat.mul_assoc, Nat.mul_comm 2]; exact hf)
    · omega

end Emaki.Gpu
