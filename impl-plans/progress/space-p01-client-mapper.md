# space-p01-client-mapper progress

- Mode: issue-resolution; design §5 and D3 aligned; dependencies: none.
- Implemented C1 mapping, local viewport measurement, exact handle points, local autoscroll, rich hits, and scale retention. Existing tests remain unmodified.
- Completion: C1 symbols, mapped and unmapped behavior, distinguishing attach/detach fixtures, rotated touch handles, rich hit, and required gates completed. Formal review, integration and commit remain downstream.
- Verification on moving shared tree (exit codes): `npx vitest run test/view/client-mapper.test.ts` 0 (9 tests; `client-mapper.log`); `npx vitest run test/editor.test.ts test/input test/view test/board test/rich` 0 (155 tests; `regressions-final.log`); `npx tsc --noEmit` 0 (`tsc-final.log`); `npx vitest run test/boundary.test.ts` 0 (4 tests; `boundary-final.log`). Logs are under `tmp/space-3d-20261125/space-p01-client-mapper/`.
- Prior TypeScript attempt failed on optional test DPR types; corrected and reran successfully. Initial logs are retained locally.

## Per-edit hashes and intentions

- `src/core/editor-core.ts`: f8f2fdadc1347e9af8fd153beac236241da68da0c09603f609ce355a89539a10 → eba15b09025804c85ee2b2704a99b280bdf8996ff0a8a193ada1e4afbd233874 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_core_editor-core.ts.json`)
- `src/editor.ts`: 46ef8b37a944a1ded947c9a063cff25045731117443518fba00d0293238c95b3 → b889fa6677742bcafcda460d2089d25cf089480ab80f899779969cabc474653b (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_editor.ts.json`)
- `src/index.ts`: f9f23360ec685f3a6b66dd9dbbc2ea9aec268af050fad28b16592ee237d353d5 → ab39e1ced58f4ec79ad901c8c2046ec5de19ed9fc0c6d2405a814fb6b6a2aaec (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_index.ts.json`)
- `src/input/pointer.ts`: 0189cab07f24c890e613dc0ffbce543ffb966e2e7e2cdef7017842d38d7cbe79 → bfc04a488bd0a8ff25b82eb2f32a4c1b5a78bd5d31e0919666c1be1449ed9eb3 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_input_pointer.ts.json`)
- `src/render/frame.ts`: 4fff34abc69aafa8a6bf669f1a9a89708e513c038714ca0103be85a629eb42a6 → 8282ee1fc68d54a274dbd74d1df0366e42cab91ff909203c935559912186f23f (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_render_frame.ts.json`)
- `src/types.ts`: 419ab158695b21abad1af0ac789d1f8af5302f1fad66f523389a3a9baad7daa9 → a419f6a4558c9428979a30d0e490c0a4dbe9fe07d07c1dca287b4e7ec078db63 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_types.ts.json`)
- `src/view/view-host.ts`: 6f88379a93f43c9150ffe3d334f4a646f5e7dda89dcf582b6e2681315c533a8b → 02f5de4a24944055177a96ad5090d98c74dbde34e97823ce0c9ca3c5ed6be4c4 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-src_view_view-host.ts.json`)
- `test/view/client-mapper.test.ts`: e894dcd244d4bd68fd4a9ea6cfa8d12a166180b3ce3c8f30536b07a528e4c481 → a07c6d3edc430bc2b0bb2aa3cf2f944656d10f8f649ee89b12fab4017d1e667a (`tmp/space-3d-20261125/space-p01-client-mapper/edit-test-more.json`)
- `test/view/client-mapper.test.ts`: a07c6d3edc430bc2b0bb2aa3cf2f944656d10f8f649ee89b12fab4017d1e667a → 60a394a7933c621da001544d8fe31eb120526389d832de22ce995eb2b5e28e37 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-test-null-handle.json`)
- `test/view/client-mapper.test.ts`: absent → e894dcd244d4bd68fd4a9ea6cfa8d12a166180b3ce3c8f30536b07a528e4c481 (`tmp/space-3d-20261125/space-p01-client-mapper/edit-test_view_client-mapper.test.ts.json`)
