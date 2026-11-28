/-
The draw call: the instance bytes the renderer uploads, and what the vertex and fragment shaders in
`src/render/geometry.ts` compute from them, as integer arithmetic.

GLSL has no semantics in Lean, so the shaders are transcribed here by hand; `scripts/gpu-conformance.mjs`
then runs the real shaders on a real WebGL context and compares every pixel with `render` below.
The proofs are about this model: instance fields survive the byte encoding, a quad's corners land on
the layout pixels they were given, text is never drawn into the gutter, and blending keeps colours
valid. Coordinates are whole pixels at device scale 1, the case the conformance run exercises.
-/
namespace Emaki.Shader

/-! ## Instance encoding (`InstanceWriter.pushAt`, read back by the attribute pointers) -/

/-- One instance as written to the buffer. `rect` is the four float32 values as bytes; the rest are
    integers: normalized `u16` texture coordinates, `u8` colour, and the `u16` slot and flags. -/
structure Wire where
  rect : List Nat
  u0 : Nat
  v0 : Nat
  u1 : Nat
  v1 : Nat
  r : Nat
  g : Nat
  b : Nat
  a : Nat
  slot : Nat
  flags : Nat
  deriving DecidableEq, Repr

def le16 (n : Nat) : List Nat := [n % 256, n / 256]

/-- 32 bytes: `a_rect` at 0, `a_uv` at 16, `a_color` at 24, `a_meta` at 28. -/
def encode (i : Wire) : List Nat :=
  i.rect ++ (le16 i.u0 ++ le16 i.v0 ++ le16 i.u1 ++ le16 i.v1 ++ [i.r, i.g, i.b, i.a] ++ le16 i.slot ++ le16 i.flags)

def decode (bytes : List Nat) : Option Wire :=
  match bytes.drop 16 with
  | [a0, a1, b0, b1, c0, c1, d0, d1, r, g, b, a, s0, s1, f0, f1] =>
    some { rect := bytes.take 16, u0 := a0 + 256 * a1, v0 := b0 + 256 * b1, u1 := c0 + 256 * c1, v1 := d0 + 256 * d1,
           r, g, b, a, slot := s0 + 256 * s1, flags := f0 + 256 * f1 }
  | _ => none

structure Wire.Valid (i : Wire) : Prop where
  rect : i.rect.length = 16
  rectBytes : ∀ x ∈ i.rect, x < 256
  uv : i.u0 < 65536 ∧ i.v0 < 65536 ∧ i.u1 < 65536 ∧ i.v1 < 65536
  color : i.r < 256 ∧ i.g < 256 ∧ i.b < 256 ∧ i.a < 256
  ids : i.slot < 65536 ∧ i.flags < 65536

theorem encode_length (i : Wire) (h : i.rect.length = 16) : (encode i).length = 32 := by
  simp [encode, le16, h]

/-- Every encoded value is a byte. -/
theorem encode_bytes (i : Wire) (h : i.Valid) : ∀ x ∈ encode i, x < 256 := by
  intro x hx
  obtain ⟨_, hr, ⟨h1, h2, h3, h4⟩, ⟨c1, c2, c3, c4⟩, ⟨m1, m2⟩⟩ := h
  simp only [encode, le16, List.mem_append, List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with hx | hx
  · exact hr x hx
  · omega

/-- What the shader's attributes read is what the writer was given: the fields do not overlap
    and the little-endian halves recombine. -/
theorem decode_encode (i : Wire) (h : i.rect.length = 16) : decode (encode i) = some i := by
  obtain ⟨rect, u0, v0, u1, v1, r, g, b, a, slot, flags⟩ := i
  simp only at h
  simp only [decode, encode, List.drop_left' h, List.take_left' h, le16, List.cons_append, List.nil_append]
  have e : ∀ n : Nat, n % 256 + 256 * (n / 256) = n := fun n => by omega
  simp [e]

/-! ## Vertex shader -/

/-- `origin + corner * size`, with the line's slot offset added to the origin. -/
def vertex (x y w h sx sy : Int) (cx cy : Int) : Int × Int := (x + sx + cx * w, y + sy + cy * h)

/-- Clip-space position as numerators over the view size: `p.x / W * 2 - 1` and `1 - p.y / H * 2`. -/
def clip (W H : Int) (p : Int × Int) : Int × Int := (2 * p.1 - W, H - 2 * p.2)

/-- The viewport transform back to window coordinates (y up), as GL applies it. -/
def window (W H : Int) (c : Int × Int) : Int × Int := ((c.1 + W) / 2, (c.2 + H) / 2)

/-- A vertex lands exactly on the layout pixel it was given (with y measured from the top). -/
theorem window_clip (W H : Int) (p : Int × Int) : window W H (clip W H p) = (p.1, H - p.2) := by
  simp only [window, clip]
  ext <;> simp only <;> omega

/-- A position is inside the clip volume exactly when it is inside the view. -/
theorem clip_visible (W H : Int) (p : Int × Int) :
    (-W ≤ (clip W H p).1 ∧ (clip W H p).1 ≤ W ∧ -H ≤ (clip W H p).2 ∧ (clip W H p).2 ≤ H) ↔
    (0 ≤ p.1 ∧ p.1 ≤ W ∧ 0 ≤ p.2 ∧ p.2 ≤ H) := by
  simp only [clip]; omega

/-- The four corners of an instance are the corners of its rectangle moved by its slot. -/
theorem vertex_corners (x y w h sx sy : Int) :
    vertex x y w h sx sy 0 0 = (x + sx, y + sy) ∧ vertex x y w h sx sy 1 1 = (x + sx + w, y + sy + h) := by
  simp [vertex]

/-- A pixel is covered when its centre is inside the rectangle. -/
def covers (x y w h sx sy : Int) (i j : Int) : Bool :=
  decide (x + sx ≤ i ∧ i < x + sx + w ∧ y + sy ≤ j ∧ j < y + sy + h)

/-- The quad is drawn as two triangles split along a diagonal. With coordinates doubled so that
    pixel centres are integers, a covered centre is in exactly one of them: nothing is blended twice. -/
def inFirstTriangle (w h u v : Int) : Bool := decide (u * h + v * w < 2 * w * h)
def inSecondTriangle (w h u v : Int) : Bool := decide (2 * w * h ≤ u * h + v * w)

theorem triangles_partition (w h u v : Int) : inFirstTriangle w h u v ≠ inSecondTriangle w h u v := by
  simp only [inFirstTriangle, inSecondTriangle]
  by_cases hlt : u * h + v * w < 2 * w * h
  · have : ¬ (2 * w * h ≤ u * h + v * w) := by omega
    simp [hlt, this]
  · have : 2 * w * h ≤ u * h + v * w := by omega
    simp [hlt, this]

/-! ## Fragment shader and blending -/

structure Rgba where
  r : Nat
  g : Nat
  b : Nat
  a : Nat
  deriving DecidableEq, Repr, Inhabited

def clipGutter : Nat := 1
def untinted : Nat := 2

def hasFlag (flags bit : Nat) : Bool := flags / bit % 2 == 1

/-- `discard` for text that would be drawn into the gutter. `i` is the pixel column. -/
def discarded (flags : Nat) (gutter i : Int) : Bool := hasFlag flags clipGutter && decide (i < gutter)

/-- Source colour and coverage: the texel itself when untinted, otherwise the instance colour with its
    alpha multiplied by the texel's. `n` is the alpha on a scale of `255 * 255`. -/
def source (flags : Nat) (color texel : Rgba) : Rgba × Nat :=
  if hasFlag flags untinted then (texel, texel.a * 255) else (color, color.a * texel.a)

def full : Nat := 65025

/-- One channel after `out = c * alpha` and `blendFunc(ONE, ONE_MINUS_SRC_ALPHA)` into an 8-bit
    target: `round(c * alpha + d * (1 - alpha))`. -/
def blendChannel (c n d : Nat) : Nat := (c * n + d * (full - n) + full / 2) / full

def blend (flags : Nat) (color texel dst : Rgba) : Rgba :=
  let s := source flags color texel
  { r := blendChannel s.1.r s.2 dst.r, g := blendChannel s.1.g s.2 dst.g, b := blendChannel s.1.b s.2 dst.b,
    a := blendChannel 255 s.2 dst.a }

/-- An opaque source replaces what was there. -/
theorem blendChannel_opaque (c d : Nat) : blendChannel c full d = c := by
  simp only [blendChannel, full]; omega

/-- A fully transparent source changes nothing. -/
theorem blendChannel_transparent (c d : Nat) : blendChannel c 0 d = d := by
  simp only [blendChannel, full]; omega

/-- Blending 8-bit values gives an 8-bit value. -/
theorem blendChannel_le (c n d : Nat) (hc : c ≤ 255) (hd : d ≤ 255) (hn : n ≤ full) : blendChannel c n d ≤ 255 := by
  simp only [blendChannel, full] at *
  have h1 : c * n ≤ 255 * n := Nat.mul_le_mul_right _ hc
  have h2 : d * (65025 - n) ≤ 255 * (65025 - n) := Nat.mul_le_mul_right _ hd
  omega

/-- The result lies between the source and what was there. -/
theorem blendChannel_between (c n d : Nat) (hn : n ≤ full) : min c d ≤ blendChannel c n d ∧ blendChannel c n d ≤ max c d := by
  simp only [blendChannel, full] at *
  have h1 : min c d * n ≤ c * n := Nat.mul_le_mul_right _ (Nat.min_le_left _ _)
  have h2 : min c d * (65025 - n) ≤ d * (65025 - n) := Nat.mul_le_mul_right _ (Nat.min_le_right _ _)
  have h3 : c * n ≤ max c d * n := Nat.mul_le_mul_right _ (Nat.le_max_left _ _)
  have h4 : d * (65025 - n) ≤ max c d * (65025 - n) := Nat.mul_le_mul_right _ (Nat.le_max_right _ _)
  have h5 : min c d * n + min c d * (65025 - n) = min c d * 65025 := by rw [← Nat.mul_add]; congr 1; omega
  have h6 : max c d * n + max c d * (65025 - n) = max c d * 65025 := by rw [← Nat.mul_add]; congr 1; omega
  omega

theorem source_alpha_le (flags : Nat) (color texel : Rgba) (hc : color.a ≤ 255) (ht : texel.a ≤ 255) :
    (source flags color texel).2 ≤ full := by
  unfold source full
  split
  · simp only; omega
  · simp only
    have := Nat.mul_le_mul hc ht
    omega

/-- The premultiplied colour written by the shader never exceeds its alpha: `c * alpha ≤ alpha`
    on the common scale, which is what `ONE, ONE_MINUS_SRC_ALPHA` blending assumes. -/
theorem premultiplied (c n : Nat) (hc : c ≤ 255) : c * n ≤ 255 * n := Nat.mul_le_mul_right _ hc

/-! ## The frame -/

structure Instance where
  x : Int
  y : Int
  w : Int
  h : Int
  u0 : Nat
  v0 : Nat
  u1 : Nat
  v1 : Nat
  color : Rgba
  slot : Nat
  flags : Nat
  deriving Repr

structure Scene where
  width : Nat
  height : Nat
  gutter : Int
  texWidth : Nat
  texHeight : Nat
  /-- Row-major texels. -/
  texels : List Rgba
  slots : List (Int × Int)
  instances : List Instance

/-- Nearest texel along one axis for the pixel `k` pixels into a quad `size` pixels long, with
    normalized coordinates `c0 … c1` over `65535`. -/
def texelIndex (c0 c1 : Nat) (k size texSize : Int) : Nat :=
  let numer := ((c0 : Int) * (2 * size) + ((c1 : Int) - c0) * (2 * k + 1)) * texSize
  min (numer / (65535 * 2 * size)).toNat (texSize.toNat - 1)

def Scene.texel (s : Scene) (inst : Instance) (i j : Int) (sx sy : Int) : Rgba :=
  let col := texelIndex inst.u0 inst.u1 (i - (inst.x + sx)) inst.w s.texWidth
  let row := texelIndex inst.v0 inst.v1 (j - (inst.y + sy)) inst.h s.texHeight
  s.texels[row * s.texWidth + col]?.getD default

/-- One instance drawn over the pixel `(i, j)`. -/
def Scene.draw (s : Scene) (i j : Int) (dst : Rgba) (inst : Instance) : Rgba :=
  let slot := s.slots[inst.slot]?.getD (0, 0)
  if covers inst.x inst.y inst.w inst.h slot.1 slot.2 i j && !discarded inst.flags s.gutter i then
    blend inst.flags inst.color (s.texel inst i j slot.1 slot.2) dst
  else dst

/-- The colour of pixel `(i, j)` after clearing to transparent and drawing every instance in order. -/
def Scene.pixel (s : Scene) (i j : Int) : Rgba := s.instances.foldl (s.draw i j) ⟨0, 0, 0, 0⟩

/-- Text flagged for gutter clipping leaves gutter pixels untouched. -/
theorem draw_gutter (s : Scene) (i j : Int) (dst : Rgba) (inst : Instance)
    (hflag : hasFlag inst.flags clipGutter = true) (hi : i < s.gutter) : s.draw i j dst inst = dst := by
  simp [Scene.draw, discarded, hflag, hi]

/-- An instance changes only the pixels its rectangle covers. -/
theorem draw_outside (s : Scene) (i j : Int) (dst : Rgba) (inst : Instance)
    (h : covers inst.x inst.y inst.w inst.h (s.slots[inst.slot]?.getD (0, 0)).1 (s.slots[inst.slot]?.getD (0, 0)).2 i j = false) :
    s.draw i j dst inst = dst := by
  simp [Scene.draw, h]

theorem foldl_untouched (s : Scene) (i j : Int) (l : List Instance) (dst : Rgba)
    (h : ∀ inst ∈ l, covers inst.x inst.y inst.w inst.h (s.slots[inst.slot]?.getD (0, 0)).1 (s.slots[inst.slot]?.getD (0, 0)).2 i j = false) :
    l.foldl (s.draw i j) dst = dst := by
  induction l generalizing dst with
  | nil => rfl
  | cons inst rest ih =>
    rw [List.foldl_cons, draw_outside s i j dst inst (h inst List.mem_cons_self)]
    exact ih dst (fun x hx => h x (List.mem_cons_of_mem _ hx))

/-- Pixels outside every instance stay transparent. -/
theorem pixel_untouched (s : Scene) (i j : Int)
    (h : ∀ inst ∈ s.instances, covers inst.x inst.y inst.w inst.h (s.slots[inst.slot]?.getD (0, 0)).1 (s.slots[inst.slot]?.getD (0, 0)).2 i j = false) :
    s.pixel i j = ⟨0, 0, 0, 0⟩ :=
  foldl_untouched s i j s.instances _ h

end Emaki.Shader
