# odin/vim test status

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

## Round 1 (executed by the reviewer, see `review.md`)

Odin tests 40/40 (also with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), Lean
`axiom audit ok`, Quint typecheck/check/1000-trace simulation, 100-trace ITF replay,
Rust Unicode parity (1,112,064 scalars) and 16,306 Rust controller differential events.

## Round 2 (NOT executed in this stage)

`odin`, `quint`, `lean` and `python` commands were refused ("requires approval"), so the
round-2 additions have no logs and no pass claims. Run them in the foreground from the
repo root, redirecting each to a `.raven/` log and recording the exit status. The full
command list, with the deterministic-witness replay, is in `implementation.md`.

1. `odin test odin/vim -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/vim-tests`
2. `odin build odin/vim/replay -vet -vet-packages:main,vim -out:.raven/vim-replay`
3. `.raven/raven lean prove odin/vim/proofs/Vim.lean`
4. `quint typecheck odin/vim/vim.qnt` and `.raven/raven quint check odin/vim/vim.qnt`
5. `RAVEN_RUNNER=odin/vim/replay .raven/raven quint test odin/vim/vim.qnt safe 100 60 12345`
6. `quint test odin/vim/vim.qnt --backend typescript --out-itf '.raven/vim-{test}.itf.json'`, then
   `.raven/vim-replay .raven/vim-*Test.itf.json`
7. `python -B tests/vim_oracle/unicode/check.py` and `python -B tests/vim_oracle/check.py` (unchanged pinned oracle)
8. `mise run test` (coordinator)

Unscoped `-vet` on the replay package also reports the vendored
`vendor/raven/quint-odin` (pre-existing); use `-vet-packages:main,vim`.

New round-2 Odin tests (all in `ops_test.odin`): `test_stale_visual_anchor_after_external_edit`,
`test_transient_key_buffers_are_copied`, `test_register_survives_document_replacement`,
`test_embedded_nul_in_search_register_and_ex`,
`test_allocation_failure_is_atomic_for_operators_paste_and_search_miss`.
New Quint runs (`vim.qnt`): `yankMessageTest`, `exLineTest`, `searchHitAndNohTest`,
`searchMissTest`, `exCommandTest`, `countCapTest`, `staleAnchorTest`, `hostEditFloorTest`,
`lineDeleteTest`, `visualDeleteTest`, `pasteMidScalarTest`, `insertEscapeTest`.

## Remaining gaps

Allocation tracking for backward scans and boundary cases at `MAX_TEXT_LEN` rely on the
round-1 tests and `growth_fits` arithmetic checks (a maximal document cannot be built in a
unit test).
