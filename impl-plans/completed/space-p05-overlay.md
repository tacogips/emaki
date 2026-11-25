# space-p05-overlay: depth-tested overlay pass, host render layers and the shared GL state reset

- **Wave:** 2
- **dependsOn:** `space-p02-math-camera`, `space-p03-connectors` (type imports only: `SpaceCamera`, `Vec3`, `Rgba`)
- **Design:** §4.1, §8 (rendering bullet), §9.1, §9.2, §9.4, D9, D12, §14 (`test/space/overlay.test.ts`)
- **writePaths:**
  - `src/space/overlay.ts`
  - `src/space/gl-state.ts`
  - `test/space/overlay.test.ts`
  - `test/support/recording-gl.ts`
  - `impl-plans/progress/space-p05-overlay.md`
  - `tmp/space-3d-20261125/space-p05-overlay` (artifact root)
- **sharedPaths:** none

## Intent and context

The overlay is the only WebGL code `emaki/space` adds. It is a transparent canvas above all elements (`pointer-events: none`), drawn through the existing `SharedGl` using only its public members: `gl`, `begin` and `presenter` (`src/render/shared-gl.ts:13-28`). Each pass does the following, in order:

1. Write the planes of the displayed elements into a depth buffer, with color writes off and a polygon offset.
2. Draw connector polylines as screen-space quads, depth-tested and without depth writes.
3. Call host layers in order, resetting the shared GL state after each one.
4. Blit to the default framebuffer and present.

Editors that share the context assume WebGL defaults for any state they do not set themselves (`src/render/renderer.ts:223-233`). So `resetSharedGlState` restores the §9.4 list after every layer and in the pass's `finally`.

Export exactly the C5 names from `impl-plans/completed/space-00-overview.md`. p06 decides when to create the overlay, when it is dirty, and what to pass in a frame (planes and polylines). This plan only renders what it is given.

## Non-goals

- **Untouched files.** No edits to `src/render/shared-gl.ts`, `src/render/renderer.ts` or `src/board/**`.
- **No scheduling.** No dirty tracking or rAF. That is p06.
- **No connector eligibility or tessellation.** p06 uses p03 for that.
- **No line joins or caps** beyond extending each segment by half the line width at both ends.

## File-level changes

### `src/space/gl-state.ts`

Implement `resetSharedGlState(gl)` to set exactly the §9.4 list:

- **Capabilities.** Disable BLEND, CULL_FACE, DEPTH_TEST, POLYGON_OFFSET_FILL, RASTERIZER_DISCARD, SAMPLE_ALPHA_TO_COVERAGE, SAMPLE_COVERAGE, SCISSOR_TEST and STENCIL_TEST. Enable DITHER.
- **Masks and functions:**
  - `colorMask(true, true, true, true)`, `depthMask(true)`, `stencilMask(0xffffffff)`
  - `blendEquation(FUNC_ADD)`, `blendFunc(ONE, ZERO)`, `depthFunc(LESS)`
  - `cullFace(BACK)`, `frontFace(CCW)`, `polygonOffset(0, 0)`
- **Pixel store:**
  - PACK_ALIGNMENT and UNPACK_ALIGNMENT = 4
  - UNPACK_FLIP_Y_WEBGL and UNPACK_PREMULTIPLY_ALPHA_WEBGL = false
  - UNPACK_COLORSPACE_CONVERSION_WEBGL = BROWSER_DEFAULT_WEBGL
  - UNPACK_ROW_LENGTH, UNPACK_IMAGE_HEIGHT, UNPACK_SKIP_PIXELS, UNPACK_SKIP_ROWS, UNPACK_SKIP_IMAGES, PACK_ROW_LENGTH, PACK_SKIP_PIXELS and PACK_SKIP_ROWS = 0
- **Bindings:**
  - `bindFramebuffer` DRAW_FRAMEBUFFER and READ_FRAMEBUFFER to null
  - `bindRenderbuffer(RENDERBUFFER, null)`
  - `bindBuffer` to null for ARRAY_BUFFER, PIXEL_PACK_BUFFER, PIXEL_UNPACK_BUFFER, COPY_READ_BUFFER, COPY_WRITE_BUFFER and UNIFORM_BUFFER
  - `bindVertexArray(null)` and `useProgram(null)`
  - For texture units 0–3: `activeTexture(TEXTURE0 + i)`, then null bindings for TEXTURE_2D, TEXTURE_2D_ARRAY, TEXTURE_3D and TEXTURE_CUBE_MAP, then `bindSampler(i, null)`
  - Finally `activeTexture(TEXTURE0)`
- **No ELEMENT_ARRAY_BUFFER.** Do not reset ELEMENT_ARRAY_BUFFER. It is VAO state, and the VAO is unbound.

### `src/space/overlay.ts`

**`createOverlay({ parent, shared, reportError })`:**

- Creates a `canvas.emaki-space-overlay`. Style it through the CSSOM: `position: absolute; inset: 0; pointer-events: none; width: 100%; height: 100%`. Append it to `parent`.
- If `shared.gl` is null, `draw` returns false and makes no GL calls, but the canvas exists.

**Lazy GL resources**, created on the first `draw`:

- two programs: plane depth and connector lines
- buffers and VAOs
- a framebuffer with an RGBA8 color renderbuffer and a DEPTH_COMPONENT24 renderbuffer, resized when the device size changes

**Per `draw(frame)`**, inside `try { … } finally { resetSharedGlState(gl) }`:

1. `bottom = shared.begin(W·dpr, H·dpr)`. Size the overlay canvas backing store to W·dpr × H·dpr.
2. Bind the framebuffer. Set the viewport to the full framebuffer, clear color to (0,0,0,0) and depth to 1.
3. **Prepass.** Color mask off, depth test on with LESS, depth write on, POLYGON_OFFSET_FILL with `polygonOffset(-1, -2)`. Draw two triangles per plane with the `viewProjection` uniform.
4. **Connectors.** Color mask on, depth test LESS, depth mask false, blend on with `blendFunc(ONE, ONE_MINUS_SRC_ALPHA)`.
   - Draw each segment as a quad expanded in screen space by `width·dpr/2` perpendicular to the segment, and extended by the same amount along it at both ends.
   - The vertex shader receives both endpoints and the viewport size.
   - Use premultiplied colors.
5. **Layers.** Set the documented entry state (§9.2): framebuffer bound, full viewport, depth test LESS, depth write off, premultiplied blending. Call `layer.draw(ctx)` inside `try`/`catch`:
   - On a throw, call `reportError` and skip that layer.
   - In `finally`, call `resetSharedGlState(gl)`, then re-bind the overlay framebuffer and re-set the entry state for the next layer.
   - Collect `animating ||= result === true`.
6. **Present.** Bind READ = overlay framebuffer and DRAW = null. Call `blitFramebuffer(0, 0, w, h, 0, bottom, w, bottom + h, COLOR_BUFFER_BIT, NEAREST)`, then `shared.presenter(canvas)?.()`. Cache the presenter function once per canvas.

**Context loss and disposal:**

- **Loss.** Listen to `webglcontextlost` and `webglcontextrestored` on `shared.canvas`. On loss, drop all GL objects without deleting them. On restore, increment `contextGeneration`; the next `draw` recreates the resources.
- **`dispose()`.** Delete the GL objects if the context is live, remove the listeners and remove the canvas.

**`SpaceLayerContext`:**

- `gl`, CSS `width`/`height`, `dpr`, `frameMs`, `camera`, the three Float32 matrices, `project`, `contextGeneration`
- Pass the frame's objects through without copying them per layer.

### `test/support/recording-gl.ts` (additive only)

- **Constants.** Add the new GL constants used by the overlay and reset in a *second* list numbered from 1000 upward, so the values of existing constants do not change. Examples: DEPTH_TEST, RASTERIZER_DISCARD, PIXEL_UNPACK_BUFFER, RENDERBUFFER, DRAW_FRAMEBUFFER, READ_FRAMEBUFFER, DEPTH_COMPONENT24, RGBA8, COLOR_ATTACHMENT0, DEPTH_ATTACHMENT, LESS, FUNC_ADD, ZERO, DITHER, POLYGON_OFFSET_FILL, UNPACK_FLIP_Y_WEBGL, TEXTURE2…TEXTURE3, TEXTURE_2D_ARRAY, TEXTURE_3D, TEXTURE_CUBE_MAP, BROWSER_DEFAULT_WEBGL and the remaining §9.4 names.
- **Object kinds.** Add `Framebuffer`, `Renderbuffer` and `Sampler` to the create/delete kinds. Existing `drawArraysInstanced` filters by `'Buffer'` only and is unaffected.
- **Recorded methods.** Add methods that only record a call: `renderbufferStorage`, `framebufferRenderbuffer`, `blitFramebuffer`, `colorMask`, `depthMask`, `depthFunc`, `stencilMask`, `blendEquation`, `cullFace`, `frontFace`, `polygonOffset`, `bindRenderbuffer`, `bindSampler`, `clearDepth`, `drawArrays`, `uniformMatrix4fv`, `uniform4fv` and `uniform2fv`.
- **`state` object.** Add a `state` object to the returned value:
  - `enabled: Set<number>` (updated by `enable`/`disable`)
  - `pixelStore: Map<number, unknown>`
  - `buffers: Map<number, object | null>` (updated by `bindBuffer`, keyed by target)
  - `framebuffers`, `colorMask`, `depthMask`, `blendFunc`, `activeTexture`
- **Parallel record arrays.** Add `drawStates`: `{ name, discard: boolean, unpackBuffer: object | null }`, pushed for every `drawArrays` and `drawArraysInstanced` call and for every `texImage2D`/`texSubImage2D` call. Keep this as a separate array: do not add fields to the existing `draws` objects, and do not change the existing `calls` entries.
- **Unchanged behavior.** Every existing test must pass without modification.

## Pitfalls

- **Re-bind after every reset.** After `resetSharedGlState` inside the layer loop, the overlay framebuffer is unbound. Re-bind it and restore the entry state before the next layer and before the blit.
- **Reset also on the throwing paths.** Both the throwing-layer path and an exception in the overlay's own code must end with the reset (`finally`).
- **Copy-mode offset.** Use the `bottom` offset returned by `begin` as the blit destination y. Copy mode places the target at the bottom-left of a larger buffer, as in `wrapSharedGl.begin`.
- **No `getError` polling.** Do not call `gl.getError()` per frame; it stalls (board §4 lesson).
- **No `preserveDrawingBuffer` assumption.** Present in the same task as the draw.
- **Recording GL compatibility.** Do not reorder or renumber the existing constant list. Existing renderer tests compare recorded values.

## Test cases (`test/space/overlay.test.ts`)

Use `recordingGL()` together with `wrapSharedGl(document.createElement('canvas'), gl, 'copy')`. For the presenter target, stub the overlay canvas's `getContext` to return a fake 2D context with `drawImage`, `globalCompositeOperation` and `canvas`. Matrices may be identity `Float32Array`s.

**Creation and the no-GL case**

- **Construction makes no GL calls.** Construct the overlay and never call `draw` → zero new entries in `calls`. The canvas is attached with `pointer-events: none`.
- **`shared.gl` null.** Use a stub `SharedGl` with `gl: null`. `draw` → returns false and throws nothing.

**Pass order and state**

- **Pass order.** A frame with 2 planes, 1 polyline and 1 layer → the call sequence contains, in order:
  - a clear
  - the plane draw, with `colorMask(false…)` and `depthMask(true)` before it
  - the connector draw, with `depthMask(false)` and blend enabled
  - the layer draw callback
  - a reset (for example, `RASTERIZER_DISCARD` disabled and `pixelStorei(UNPACK_FLIP_Y_WEBGL, false)`)
  - `blitFramebuffer` with destination y = `bottom`
  - the presenter `drawImage`
  - a final reset
- **Empty frame.** No planes and no polylines → no `drawArrays` calls for them, and the blit and present still run.

**Layer behavior**

- **Animation flag.** A layer returning true → `draw` returns true. Returning false or undefined → `draw` returns false.
- **Layer error.** A throwing layer → `reportError` is called once with the error, later layers still run, and `draw` does not throw.
- **Context loss.** Dispatch `webglcontextlost`, then `webglcontextrestored`, on the shared canvas → `contextGeneration` increments, and the next `draw` recreates the programs (new `createProgram` calls).

**Shared-state regression (SPACE-D02)**

- Set up a layer that calls `gl.enable(RASTERIZER_DISCARD)`, binds a buffer to `PIXEL_UNPACK_BUFFER`, sets `pixelStorei(UNPACK_FLIP_Y_WEBGL, true)` and enables `DEPTH_TEST`. Run it twice: (a) the layer returns, (b) the layer throws.
- **After each pass:**
  - `state.enabled` contains none of RASTERIZER_DISCARD, DEPTH_TEST or BLEND, and does contain DITHER
  - the `PIXEL_UNPACK_BUFFER` binding is null
  - `UNPACK_FLIP_Y_WEBGL` is false
- **The next editor still renders.** Construct a `CanvasRenderer` on the same `SharedGl` (as `test/render/shared-gl.test.ts` does) and render one frame. Its `drawStates` entries all have `discard: false`, and its atlas uploads have `unpackBuffer: null`.
- **Disposal.** `dispose` → the canvas is removed, the GL objects are deleted (`deleted` includes `Framebuffer` and `Renderbuffer`), and a second `dispose` is a no-op.

## Verification

Write logs to `tmp/space-3d-20261125/space-p05-overlay/`.

- `npx vitest run test/space/overlay.test.ts > overlay.log 2>&1` → exit 0.
- `npx vitest run test/render test/board test/editor.test.ts test/examples > recording-gl-regressions.log 2>&1` → exit 0. This proves the additive recording-GL change broke nothing.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0 for the owned files.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] All C5 names are exported.
- [ ] `resetSharedGlState` covers every §9.4 item. Checklist: list each item in the progress log with the line where it is reset.
- [ ] All test cases pass, including the layer-then-editor regression.
- [ ] `git diff a78c21f -- test/support/recording-gl.ts` shows only additions; no existing line is changed except appending names to arrays that are not order-sensitive.
- [ ] `src/render/shared-gl.ts` and `src/render/renderer.ts` are untouched.
- [ ] The progress log is complete.
