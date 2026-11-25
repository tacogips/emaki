# richtext-p01-core-contracts-plugin progress

Implementation complete on shared local main; accepted design revision 7 and overview C1/C2 checked. No predecessors. Formal integrity, adversarial and integration reviews and final commit remain downstream.

## Edits and SHA-256

- `src/types.ts`: `71ae89768c77efa02c5fc6c30b637240113ca6a9237542537651baa070003b9e` → `419ab158695b21abad1af0ac789d1f8af5302f1fad66f523389a3a9baad7daa9`; C1 types and PluginHost extensions, additive diff.
- `src/plugin/runtime.ts`: `7704b05e3eae04964fec2334fae8739a65b5fdf15aec7d76f0e728024184230d` → `6f1f50cdf4a12549050dc2ea1892ae51e29e1757a7e5348eb4a97577aaddb0ab`; commands, keymaps, events, layers, height and guarded lifecycle.
- `test/plugin/commands.test.ts`: absent → `912013e5fbd6bed211328fbb0c4aa43519f2f9a47c918e4021bc8416610df9c9` → `0008d0aa266a1ed1e4d552453f70d0986cdcd1b57f2ad8a3b458e9bef61253f1`; behavioral coverage, then typed spy correction.
- Progress log: absent before creation; final hash recorded in plan-local `progress-after.sha256`. Per-edit intentions and snapshots are in the artifact root.

## Verification (moving shared tree)

- `npx vitest run test/plugin`: exit 0, 16 passed, `tmp/rich-text-20261125/richtext-p01-core-contracts-plugin/plugin-final.log`.
- `npx tsc --noEmit`: exit 0, `tmp/rich-text-20261125/richtext-p01-core-contracts-plugin/tsc-final.log`.
- `npx vitest run test/boundary.test.ts`: exit 0, 4 passed, `tmp/rich-text-20261125/richtext-p01-core-contracts-plugin/boundary-final.log`.
- Prior `npx tsc --noEmit` exit 1: test spy tuple type; corrected, log `tsc-1.log`.
- Existing runtime and widget test files remain unmodified. C1 diff against `1af490a` is additive.

## Completion criteria

- [x] All C1 types and six PluginHost members exported; C2 methods and options present.
- [x] Assigned behavioral cases pass, including lifecycle, guards and cleanup; existing plugin tests pass.
- [x] Plan-local hashes, intentions, logs and exit codes recorded.
- [ ] Formal review and serial integration/finalization (downstream workflow steps).

## Test-integrity revisions (comm-021036)

- P01-TI-1: capture line height in attach; assert delegation/default and absence of reported errors after attach. Test hash `0008d0aa266a1ed1e4d552453f70d0986cdcd1b57f2ad8a3b458e9bef61253f1` → `1d9da39f20c5be6413289d3f3a1b65c5a2a23c7a39a03a5731f67af573c77367`.
- P01-TI-2: use a fresh listener spy and assert it runs after the throwing listener. Test hash `1d9da39f20c5be6413289d3f3a1b65c5a2a23c7a39a03a5731f67af573c77367` → `aeaae8383677d898cb625f077cc4a52201da8ee9b687da96e2821645f4df4791`.
- Progress hash before this edit: `8e9f4d8cbfd1cf5cfce1e14781ca46faa1199ca8aa147f75bfc0db61e66c442f`; after hash in `ti-progress-after.sha256`.
- Moving shared tree, final revised tests: `npx vitest run test/plugin` exit 0, 16 passed (`plugin-final-2.log`); `npx tsc --noEmit` exit 0 (`tsc-final-2.log`); `npx vitest run test/boundary.test.ts` exit 0, 4 passed (`boundary-final-2.log`). Logs are under `tmp/rich-text-20261125/richtext-p01-core-contracts-plugin/`.
- Both findings addressed in scope; independent review remains pending.
