# richtext-p05-input-edges progress

Implementation aligned with design revision 7 and C4; no dependencies. View wiring (p07) and editor interception wiring (p09) remain downstream.

## Per-edit SHA-256

Full intended hunks and per-edit hashes are preserved in `tmp/rich-text-20261125/richtext-p05-input-edges/edit-intentions.jsonl`.

| Path | Before | After |
| --- | --- | --- |
| `src/core/editor-core.ts` | `979d497392bb76b7a1f5c34addabd69c569f24d7b7ed923006f740de6094e8fb` | `f8f2fdadc1347e9af8fd153beac236241da68da0c09603f609ce355a89539a10` |
| `src/input/accessibility.ts` | `eb6b0ddade9a43c1aca2919303658b93eb19b9d1e1de615d7dee6b625a10f9ab` | `0cef1bb7afdf5297324337d3be536db93f8c2437decb5c22e029adc22c04e983` |
| `src/input/input.ts` | `4c41f3d2a784b415b07a82e02ae92dc757a0d644e8fd814f0a06398fdc326a74` | `2a9996cf8acec67b5101ebb0ef745c2ef8b1a4baec45ae38f91e0a57dc9ab699` |
| `src/input/keyboard.ts` | `277726043a3e529e02ee728fa7d1d2f05f54d5582320a5fa0bf0cc943a1fa234` | `aba777561b693f9353354213a9020a0a687b77ec3f8fe529dfc68e829259feec` |
| `src/input/pointer.ts` | `8c43dbbe374de416d3d7472112f40e3f3598b17f91e3b9c66d74052a117bb729` | `eef055cf686efb4ca6ff9ce17b6ca0f1524ea21391ff80f2ce0cb1a5bde0c5f3` |
| `test/input/rich-edges.test.ts` | `absent` | `555ca5a2ac1a336b1e063ca48239e0dfba2660173a0c5311494c80ea2a38e525` |
| `test/input/rich-fallback.test.ts` | `absent` | `773c010220acb4b8742263f7c859502776667baf0eba113e77bc2652f40d50f1` |
| `src/input/keyboard.ts` | `aba777561b693f9353354213a9020a0a687b77ec3f8fe529dfc68e829259feec` | `4b54442541dc919adc2eb177890d7a3e737e9fde8fc94c69caa7adad6e845db9` |
| `src/input/pointer.ts` | `eef055cf686efb4ca6ff9ce17b6ca0f1524ea21391ff80f2ce0cb1a5bde0c5f3` | `0189cab07f24c890e613dc0ffbce543ffb966e2e7e2cdef7017842d38d7cbe79` |

## Implementation and verification

- Element-edge snapping, caret association, vertical bridge fallback, pointer interception and native fallback splices implemented; C4 signatures retained.
- `npx vitest run test/input test/editor.test.ts test/vim`: exit 0, 1310 passed, 0 failed; `vitest-input-final.log`.
- `npx tsc --noEmit`: exit 0; `tsc.log`.
- `npx vitest run test/boundary.test.ts`: exit 0, 4 passed; `boundary.log`.
- `git diff 1af490a -- src/vim` plus empty-output check: exit 0; `vim-diff.log`.
- `git diff --check`: exit 0; `diff-check.log`.
- Initial aggregate had 2 association failures (1308 passed); corrected selection wrapping and reran. Earlier log: `vitest-input.log`.
- Tests ran on a moving shared tree; serial integration must repeat final gates. Formal reviews, review-dependent completion record, commit and push are downstream.
