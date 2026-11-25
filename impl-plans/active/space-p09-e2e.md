# space-p09-e2e: optional Chromium smoke check for the 3D mind map

- **Wave:** 5
- **dependsOn:** `space-p08-example`
- **Design:** §14 ("Optional: a Chromium step…"), §16 (optional e2e), user-QA #7
- **writePaths:**
  - `scripts/e2e.mjs`
  - `impl-plans/progress/space-p09-e2e.md`
  - `tmp/space-3d-20261125/space-p09-e2e` (artifact root)
  - `dist` (artifact root; generated vite build output, gitignored; added by amendment round 2)
- **sharedPaths:** none

## Intent and context

Native hit testing through CSS `matrix3d` and placement of the IME anchor element can only be verified in a real browser. Add one Chromium step to the existing `scripts/e2e.mjs`:

- reuse the `routeDist`/`ORIGIN` server
- reuse the `check(name, ok, detail)` pattern
- reuse the result-writing pattern

The step must report "unavailable", not fail, when Chromium or WebGL cannot run.

## Non-goals

- No WebKit run for this step.
- No changes to the existing diff checks.
- No new dependencies (playwright is already a devDependency).

## File-level changes (`scripts/e2e.mjs`)

**Gating.** After the existing per-browser checks, run the step only when the browser is `chromium` and `dist/mind-map-3d/index.html` exists. Use `distReady('dist/mind-map-3d')`; if it is missing, add a check that is skipped with a detail note instead of exiting 2. This keeps the existing diff gate unchanged.

**Steps:**

1. Open `/mind-map-3d/index.html` and wait for `window.__emakiMindMap`.
2. Probe WebGL2 with `document.createElement('canvas').getContext('webgl2')`. If it is unavailable, add `check('mind-map-3d webgl', false, 'unavailable')`, mark the results `unavailable`, and skip the rest.
3. Call `nodeClientCenter(rootId)`, click there, press `End`, type ` smoke`, and wait two rAFs.
4. Check that the model text of the root ends with ` smoke`.
5. Check the IME anchor. The focused textarea's `getBoundingClientRect()` centre must lie inside the active `.emaki-space-element`'s `getBoundingClientRect()`. It must also be to the right of the click point after `End`, with the y difference from the click point under the projected line height + 8px. Use only public DOM; do not read private mappers.
6. Check that there are no console errors.

## Pitfalls

- **Exit code.** Do not change the exit-code semantics of the existing checks. "Unavailable" must not count as a pass in the summary.
- **Timeouts.** Use bounded waits (about 10s), so a missing hook ends the step instead of hanging.

## Verification

Write logs to `tmp/space-3d-20261125/space-p09-e2e/`.

- `npm run build > build.log 2>&1` → exit 0. The build is needed only for this check; the dist output is not committed.
- `node scripts/e2e.mjs --browser chromium --out tmp/space-3d-20261125/space-p09-e2e/e2e > e2e.log 2>&1`. Record the exit code and the JSON results.
  - Expected: the mind-map checks pass.
  - If Chromium or WebGL is unavailable, record "unavailable" in the progress log as **unverified**, not passed.
- `node --check scripts/e2e.mjs > syntax.log 2>&1` → exit 0.

## Done criteria

- [ ] The step exists and gates cleanly.
- [ ] The run result is recorded as passed, failed or unavailable, with the log path.
- [ ] The existing diff e2e checks are unchanged (record `git diff a78c21f -- scripts/e2e.mjs`).
- [ ] The progress log is complete.

## Amendment 2026-11-25 (blocked-wave-scope-or-contract, round 2)

**Blocker** (checkpointAmendment round 1 → this round, wave-006, path `dist/`). The required gate `npm run build` (vite, `emptyOutDir: true`, `outDir: ../dist`) empties and rewrites `dist/`, which was outside p09's writePaths. An isolated build to `tmp/space-3d-20261125/space-p09-e2e/dist` succeeded and matched `dist/` byte for byte (`diff -qr`, exit 0). The Chromium e2e then passed 8/8 against the existing `dist/`, but the exact required gate was not run.

**Decision.** Authorize the build output only. This is not a design change, and plan IDs, DAG and waves are unchanged.

- Add `dist` to p09 `writePaths` and declare it as an **artifact root**. `dist/` is gitignored, generated vite output (`.gitignore: dist/`), so it is recorded as a digest/count manifest, not as source content.
- p09 is the only plan in wave 5, and every other plan is accepted. No sibling writes `dist/` concurrently. Serial reconciliation also runs `npm run build`, which is ordered after this wave.
- Do not edit `vite.config.ts`, `package.json` or any `examples/**` file. Those belong to the accepted p07 and p08 plans. Write nothing under `dist/` by hand; only `npm run build` may write there.
- The source path `scripts/e2e.mjs` is unchanged in scope. Keep the already-implemented step and do not re-edit it unless a rerun shows a defect.

**Resume steps** (logs go to `tmp/space-3d-20261125/space-p09-e2e/`):

1. `npm run build > build.log 2>&1`. It must exit 0, and `test -f dist/mind-map-3d/index.html` must exit 0.
2. `node scripts/e2e.mjs --browser chromium --out tmp/space-3d-20261125/space-p09-e2e/e2e > e2e.log 2>&1`. Record the exit code and `e2e/result.json`. If Chromium or WebGL is unavailable, record the result as unverified (QA #7), not as passed.
3. `node --check scripts/e2e.mjs > syntax.log 2>&1`. It must exit 0.
4. In the progress log, record the dist file count and digest (for example `find dist -type f | wc -l` and a sorted shasum listing) and replace the isolated-build workaround with these exact-gate results.
