# richtext-p07-view progress

C7 implemented: rich bridge and deferred caret, height corrections, inline widgets, row-aware widget positions and lazy render layer canvas. The C5 implementation of hitInRow accepts client x and performs the viewport conversion itself; ViewHost forwards client x accordingly.

Tests: `npx vitest run test/view test/editor.test.ts test/input` exit 0, 30 passed; `tmp/rich-text-20261125/richtext-p07-view/vitest-final2.log`. Existing suites were not edited. `npx tsc --noEmit` exit 1, `tmp/rich-text-20261125/richtext-p07-view/tsc-final3.log`: sibling-owned `src/rich/styles.ts` has two type errors on the moving shared tree. Rerun after that sibling resolves them. Formal reviews and p09 wiring are downstream.

Per-edit before/after hashes and intentions are in the plan artifact directory. Final source hashes:

- src/view/view-host.ts: 6f88379a93f43c9150ffe3d334f4a646f5e7dda89dcf582b6e2681315c533a8b
- src/view/widget-layer.ts: 3e6493a7aeb914777afe8cc7679b200a42fd2cfcfd091d97257ab03dc0ae10d1
- src/view/layer-canvas.ts: f68840210ee7960612f3f25bfa57cccff677b8feb81a9c3db666dc712c53ef10
- src/view/index.ts: ae8ac528cc42c3a5870039778360189b96293a88704c0a3b52d072f6c96a2d56
- test/view/rich-view.test.ts: bc231bcb8a48ba77c2954d099e47f558bd20f80ca66f3d971ea589a7940c2cbb

## Continuation

Added direct tests for spaceAfter vertical movement, last-row EOL placement, plain horizontal clamping, and correction notification counts. `npx vitest run test/view test/editor.test.ts test/input` exit 0, 34 passed (continue-vitest.log). `npx tsc --noEmit` exit 0 (continue-tsc.log); the earlier sibling errors are resolved on the current shared tree. Existing suites remain unmodified. C7 implementation and assigned test criteria are complete; formal reviews and p09 wiring remain downstream.

Current test SHA-256: 2ef99c282b49815a3c80341a977508071bdf0b1e99b16138b31fc0b13984a9c2

## RT-P07-ADV1 revision

Restored interactive pointer events for block/EOL canvas widgets while retaining DOM-only interaction for inline widgets. Added a regression for both block and EOL; the existing inline DOM/canvas assertions remain. Reproduction exited 1 before repair (adv1-reproduction.log). Final `npx vitest run test/view test/editor.test.ts test/input` exited 0 (35 passed, adv1-vitest.log); `npx tsc --noEmit` exited 0 (adv1-tsc.log); `git diff --quiet -- test/editor.test.ts test/view/widget-layer.test.ts test/input/vertical-motion.test.ts` exited 0 (adv1-legacy-diff.log). Verification was on the shared tree; independent re-review remains downstream.

- src/view/widget-layer.ts: dec943c1283835d278dd42cbcc5452df1262f88d8b54ee6ecbac6bbadd4446c1
- test/view/rich-view.test.ts: 0694f3c1ae476aae6243caeb2140ff9564704d71797a9e9ced9faae3c32005d9
