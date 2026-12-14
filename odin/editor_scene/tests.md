# editor_scene tests

The coordinator ran `mise run test:editor-integration`. All 15 original scene,
102 editor and 6 integration tests passed. Raven audited 24 theorem
declarations and replayed 100 traces without leaks or bad frees. The
compiler found no Gekko sources in editor or rich_commands. Copying only
`odin/` to a fresh directory also passed 102 editor and 72 rich_commands
tests. Native MetalView and Mac suites passed 108 and 31 tests.

## Coverage in place

| Area | Where | Notes |
| --- | --- | --- |
| Retained unit tests | `odin/editor_scene/scene_test.odin` | All 15 original tests, same names and assertions. Unit tests use `ODIN_TEST_FAIL_ON_BAD_MEMORY`, which reports leaks and bad frees. |
| Independent integration | `tests/editor_integration/scene_test.odin`: `reverse_drag_layout_change_redraws_and_repositions_selection` | Uses only public `editor`, `editor_scene` and `ui` API. Expected rect (26,24,8,20) matched the observed result. |
| Existing integration | `tests/editor_integration/{scene,native}_test.odin` | Callers redirected to `editor_scene`. |
| Boundary | Compiler and isolated tests | No `gekko` import in `odin/editor` or `odin/rich_commands`. Both checks passed. |
| Allocation | `steady_drag_scroll_and_commit_do_not_allocate` | After four warm-up cycles, 128 cycles with capture, selection, wheel and frame commits produced zero new allocations and zero allocated bytes in the tracked allocator. The test uses deterministic shaping and excludes native glyph caches. |

## Commands (repository root, foreground)

```sh
mise exec -- odin test odin/editor_scene -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-test
mise exec -- odin test tests/editor_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-integration-test
mise exec -- odin test odin/editor -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-test
mise exec -- odin test odin/rich_commands -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-test
mise exec -- odin test odin/metalview -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/metalview-test
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki
```

Then run the absent-`vendor/gekko` builds from `design.md`, followed by the coordinator's `mise run verify:editor-boundary` and `mise run test`.

If the integration test fails on the rect, compare the actual selection quad with the fixture constants (stops 0, 16, 24; content origin (10,20); text height 20; four blocks above) before changing the adapter.
