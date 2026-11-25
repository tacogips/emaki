# User Q&A: 3D spatial scene (`emaki/space`)

Each item has a default that implementation proceeds with (`design-docs/specs/design-space.md`). Answer only if you want something different.

1. **Module shape.**
   - **Default:** a sibling entry `emaki/space`; `emaki/board` stays unchanged.
   - **Alternative:** a 3D mode of `emaki/board` (shared options and snapshot, but board gestures, pixel snapping and notes would branch on the mode).
2. **Rendering model.**
   - **Default:** elements stay DOM editors projected with per-element CSS `matrix3d` and depth-ranked `z-index`; connectors and host layers draw in a depth-tested WebGL overlay. Widgets, rich elements, IME and accessibility keep working.
   - **Alternative:** composite editor frames as textured quads in one WebGL scene (true per-pixel depth between elements, but DOM widgets and rich element content would not appear and IME placement needs a new path).
3. **Intersecting element planes and cyclic overlaps.**
   - **Default:** elements are stacked by which one is in front where their projections overlap, which is exact for elements that do not intersect. Intersecting planes and cyclic overlaps cannot be shown by one DOM stack. They get a deterministic order (farthest centre first, then insertion order), and picking always matches what is displayed and clicked.
   - **Alternative:** split planes (large renderer work).
4. **Element gestures.**
   - **Default:** no built-in drag, move or resize of elements in 3D; hosts can build them with `pick` and `ray`.
   - **Alternative:** built-in drag in the camera plane.
5. **Default orientation.**
   - **Default:** billboard (always faces the camera, so text stays upright and caret geometry is exact).
   - **Alternative:** fixed orientation facing +Z.
6. **Touch on element bodies.**
   - **Default:** one finger on an element belongs to its editor (no swipe-to-orbit takeover as on the board). Orbit with one finger on the background. A second finger anywhere switches to pan and pinch, and cancels the editor gesture of each finger involved.
   - **Alternative:** board-style swipe detection that hands a quick swipe to the camera.
7. **Browser smoke test.**
   - **Default:** an optional Chromium step in `scripts/e2e.mjs` that reports "unavailable" when the browser or headless WebGL is missing.
   - **Alternative:** make it mandatory, or skip it.
