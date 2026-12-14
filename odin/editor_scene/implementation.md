# editor_scene implementation

The coordinator ran `mise run test:editor-integration`. All 15 original scene,
102 editor and 6 integration tests passed. Raven audited 24 theorem
declarations and replayed 100 traces without leaks or bad frees. The
compiler found no Gekko sources in editor or rich_commands. Copying only
`odin/` to a fresh directory also passed 102 editor and 72 rich_commands
tests. Native MetalView and Mac suites passed 108 and 31 tests.

## Changes

* `odin/editor/scene.odin` and `scene_test.odin` moved to `odin/editor_scene/` (package `editor_scene`). The originals are deleted (`rm` worked), so no coordinator removal note is needed.
* `scene.odin` logic is unchanged. Only engine access changed: the adapter reads and writes through public editor API (`engine_doc`, `engine_heightmap`, `engine_selection`, `engine_revision`, `engine_scroll_top`, `engine_viewport_height`, `engine_set_selection`, `engine_set_viewport_height`, `engine_scroll_by`) instead of fields. The private `check(eng)` became a discarded `engine_revision(eng)` call in `adapter_add` and `adapter_commit`, which still asserts the engine is ready. No allocations were added; getters return pointers or values. `adapter_publish` builds `Drawn` from the same values in the same order.
* `scene_test.odin`: all 15 tests are kept with the same names and assertions. `sel` and `nan32` are now local to the test file (`sel` returns a `document.Selection`). `expect_ok`/`expect_rejected` became explicit `err == None` and `applied` assertions.
* Callers: `odin/metalview/{view,frame,input}.odin` and `odin/mac/{geometry,host}.odin` import `../editor_scene` and use `editor_scene.` for `Adapter`, `Style`, `style_default`, `Shaper` and every `adapter_*` call. `editor` stays imported for engine calls. The `Style.editor` field name is unchanged.
* `tests/editor_integration/{scene,native}_test.odin` use `es` (editor_scene) for the adapter. The new independent test is `reverse_drag_layout_change_redraws_and_repositions_selection` in `scene_test.odin`. It covers the design's scenario: a drag from (34,25) to (26,25) gives selection (4,3) and "B"; recommit is clean; `set_blocks` with 4 above leaves the engine revision unchanged but renews redraw; recommit is clean and the selection rect is (26,24,8,20).

## Not changed

Editor engine, models, proofs, replay, mise.toml, rich_editor, rich_paint, hop, lasso. Package `editor` has no remaining Gekko import by source inspection (no `gekko` match in `odin/editor/*.odin` or `odin/rich_commands/*.odin`).

## Reproduce the checks (run from repository root)

```sh
mise exec -- odin test odin/editor_scene -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-test
mise exec -- odin test odin/editor -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-test
mise exec -- odin test odin/rich_commands -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-test
mise exec -- odin test tests/editor_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-integration-test
mise exec -- odin test odin/metalview -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/metalview-test
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki
```

Then the headless-closure builds from `design.md` (copy `odin` without `vendor/gekko`; build and test `editor` and `rich_commands`) and the coordinator's `mise run verify:editor-boundary` and `mise run test`.
