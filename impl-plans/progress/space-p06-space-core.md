# space-p06-space-core progress

Status: incomplete. The assigned plan and design were read; dispatch accepts all five dependencies. The shared checkout is on main at eea88a847ae2de46a96acde2e8d9082122ae6a78.

- Added `src/space/element.ts`: six theme tokens and a CSSOM element/body factory. Before: absent; after: see `tmp/space-3d-20261125/space-p06-space-core/element-after-01.txt`; intent: `intent-01.txt` in that directory.
- `space.ts`, `index.ts`, and the assigned space, picking and serialization tests remain to be implemented. No SPACE-D01–D10 acceptance claims can be made. The passing existing space tests exercise predecessor modules only.
- `npx vitest run test/space`: 28 passed. `npx vitest run test/board test/editor.test.ts test/view`: 56 passed. `npx tsc --noEmit`: exit 0. `npx vitest run test/boundary.test.ts`: 4 passed. Complete logs are in the plan evidence directory. These checks ran against the shared tree and do not verify the missing p06 functionality.
- Done criteria: public exports outstanding; p06 tests and fixtures outstanding; status captured in `status.log`; progress is current. Review, integration, commit and push are downstream.

## Continuation 1

- Added `src/space/space.ts`, `src/space/index.ts`, and the three assigned test files. Public exports are recorded in `exports-cont1.log`; per-edit intentions and hashes use `core-*`, `api-*`, and `tests-*` files in the plan evidence directory. The earlier status above describes the first attempt, not the current source.
- Current-source verification: `npx vitest run test/space` failed, 53 passed and 1 failed (`continuation-space.log`); board/editor/view regressions passed 56; TypeScript passed; boundary passed 4. Logs use the `continuation-` prefix. Checks were run on the shared tree.
- The outstanding literal test requires plain wheel on an active editor body to remain unprevented. `src/view/view-host.ts:70-73`, outside p06 write scope, prevents that wheel as part of existing editor scrolling. The space itself yields the event and leaves the camera unchanged. Clarification or an approved ownership/design amendment is required to reconcile both requirements; the assertion remains in `test/space/space.test.ts`.
- Coverage and implementation are not complete: matrix equivalence, reverse-orbit stacking, near/far culling in both projections, LOD batching, caret and textarea mapping, background and single-touch gestures, settled idle, layer membership with persistent connectors, mapper round trips, cycle picking, and owned GL disposal need explicit verification. SPACE-D01–D10 are not all named in p06 test titles. The current suite and code have not passed formal review.
- `git status --porcelain` is recorded in `status-cont1.log`; review, integration and commit are downstream.

## Amendment continuation

- Updated the wheel test to exercise a 40-line document: the root capture sees the plain event unprevented, it bubbles, the editor scrolls, and the camera stays fixed; Ctrl-wheel moves the camera and does not scroll the editor. The prior contract conflict is resolved without editing `src/view/view-host.ts`.
- Current-source gates: space 54/54, board/editor/view 56/56, TypeScript exit 0, boundary 4/4; complete logs are `amend-space-final.log`, `amend-regressions-final.log`, `amend-tsc-final.log`, and `amend-boundary-final.log` in the plan evidence directory. The first amended attempt had an unhandled test-listener assertion and is retained as `amend-space-attempt.log`.
- Implementation remains incomplete: the coverage gaps listed in continuation 1 remain, including the amendment's explicit cases. A read-only self-check also identified that dirty `pick`/mapper operations can read the root rect twice, and that a third touch is inserted into the tracked touch map before being stopped. Both require correction and behavioral verification. SPACE-D01–D10 naming and all done criteria remain unverified. Fresh status and exports are recorded in `amend-status.log` and `amend-exports.log`.
- Formal reviews, integration and commit remain downstream.

## Continuation 2: implementation complete

- `src/space/space.ts` reuses the measured root rectangle during dirty pick and mapper layout and excludes extra touches from pinch tracking. Regression tests cover both behaviors.
- Added plan cases for projected matrices, reverse stack and cyclic picking, near/far culling in both projections, LOD batching and priority, projected caret and touch handles, textarea placement, gestures, idle scheduling, layer membership, mapper round trips, connector and prepass membership, and owned versus supplied GL disposal. SPACE-D01 through SPACE-D10 are named across the assigned space and picking tests.
- Final-source gates: `npx vitest run test/space` 72/72; `npx vitest run test/board test/editor.test.ts test/view` 56/56; `npx tsc --noEmit` exit 0; `npx vitest run test/boundary.test.ts` 4/4. Complete logs use `cont2-final-` under the plan evidence directory. These ran after the shared-tree edits settled.
- Done criteria: §12/C6 exports inspected and recorded in `cont2-exports.log`; assigned test cases pass; repository status captured in `cont2-status.log`, with pre-existing predecessor changes preserved; this progress log is current. Per-edit intentions and SHA-256 records are in the same evidence directory. Formal review, integration and commit remain downstream.

## Adversarial review repair P06-ADV-01

- `setConnectors` now skips explicit IDs in the incoming list when generating `connector-N` IDs. Snapshot restore followed by an id-less connector, and mixed explicit/id-less input in either order, are covered; genuinely duplicate explicit IDs still throw. The p03 connector source and tests were not edited.
- The new regression cases reproduced the collision before the fix (3 failed, 7 passed; `adv01-reproduction.log`). Before/after hashes and intentions are recorded as `adv01-core-*` and `adv01-test-*` in the evidence directory.
- Final-source gates: space 75/75, board/editor/view 56/56, TypeScript exit 0, boundary 4/4. Complete logs are under `adv01-final/` in the plan evidence directory. Implementation criteria remain complete; independent re-review and integration are downstream.
