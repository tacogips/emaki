# space-p10-readme: README documentation for `clientMapper`, `emaki/space` and the example

- **Wave:** 4
- **dependsOn:** `space-p01-client-mapper`, `space-p06-space-core`
- **Design:** §12 (README content), §9.4 (layer contract), §3 (primitives and what is left to the host), §17 (limitations)
- **writePaths:**
  - `README.md`
  - `impl-plans/progress/space-p10-readme.md`
  - `tmp/space-3d-20261125/space-p10-readme` (artifact root)
- **sharedPaths:** none

## Intent and context

The acceptance criteria require the README to document the new primitives and the example. Match the existing style of the `## emaki/board` section (`README.md:288-330`) and the `### Editors on transformed surfaces` subsection (`README.md:332-347`): prose plus one short TS example, then option and handle lists.

## Non-goals

- Do not rewrite unrelated sections.
- Do not document internals (`depth.ts`, `gl-state.ts`, `overlay.ts`) beyond the public contract.

## File-level changes (`README.md`)

1. **"Editors on transformed surfaces."** Add a paragraph on `clientMapper` and `setClientMapper`. Cover:
   - when to use it (rotations, perspective, 3D)
   - that while it is set the coordinate scale is ignored and `setScale` controls only the raster scale
   - that `coordsAtPos` returns a bounding box
   - that `inputAnchor: 'host'` is still recommended
2. **New `## emaki/space` section, after `## emaki/board`.** Include:
   - a short example: `createSpace`, `addElement`, `setConnectors`, `flyTo`, `snapshot`
   - the world/camera model: degrees, orbit camera, perspective and orthographic
   - the `SpaceOptions` list
   - the `SpaceHandle` member list
   - the element spec and handle
   - connectors: anchors, `at`, straight or cubic with tangents, color, width
   - render layers, with the §9.4 contract: allowed state, texture units 0–3, no transform feedback or queries, no default VAO changes, reset after every layer, `contextGeneration`
   - `onFrame`/`requestFrame`
   - `pick` (bounded by the root), `ray`, `project`
   - focus and events
   - gestures (§10.1)
   - theming tokens `--emaki-space-*` and class names
   - snapshot/restore
   - limitations: intersecting planes and cycles, rotated-element bounding box, culled or hidden active element blurs, the root must not be under a CSS transform, no element drag
3. **Examples list** (around `README.md:393`). Mention `examples/mind-map-3d`, noting that all mind-map logic is in the example.

## Pitfalls

- **Exact names.** Every symbol named in the README must exist with that exact name in `src/space/index.ts` or `src/editor.ts`. Check them with the API check below.
- **Packaging (p07).** The `emaki/space` import path assumes the p07 export. Both land before reconcile.

## Verification

Write logs to `tmp/space-3d-20261125/space-p10-readme/`.

- `grep -n "emaki/space\|clientMapper\|setClientMapper\|renderLayer\|flyTo\|mind-map-3d" README.md > grep.log` → every term is present.
- **API check.** For each backticked identifier in the new sections, `grep -n "<name>" src/space/index.ts src/space/space.ts src/editor.ts src/types.ts` finds it. Record the list and the results in `api-check.log`; there must be no misses.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] All three README changes are present.
- [ ] `api-check.log` shows no undocumented or misnamed symbols.
- [ ] The progress log records hashes.
