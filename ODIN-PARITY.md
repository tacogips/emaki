# Rust parity inventory

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d` contains 184 Rust source files. Check a row only after mapping the behavior to Odin and recording the corresponding test and review evidence. Document retired fixtures separately.

Run `python3 -B scripts/check_odin_parity.py` with the baseline in Git history
to find omitted or duplicate sources and missing evidence links. The count
describes source files. It does not measure feature completeness or rerun
the referenced suites.

## crates/emaki-core

- [x] `crates/emaki-core/src/canvas.rs` → [Odin](odin/drawing/) · [tests](tests/drawing_oracle/) · [review](odin/drawing/review.md)
- [x] `crates/emaki-core/src/charts/arc.rs` → [Odin](odin/charts/) · [tests](tests/charts_oracle/) · [review](odin/charts/review.md)
- [x] `crates/emaki-core/src/charts/mod.rs` → [Odin](odin/charts/) · [tests](tests/charts_oracle/) · [review](odin/charts/review.md)
- [x] `crates/emaki-core/src/charts/scale.rs` → [Odin](odin/charts/) · [tests](tests/charts_oracle/) · [review](odin/charts/review.md)
- [x] `crates/emaki-core/src/charts/tooltip.rs` → [Odin](odin/charts/) · [tests](tests/charts_oracle/) · [review](odin/charts/review.md)
- [x] `crates/emaki-core/src/decor.rs` → [Odin](odin/decor/) · [tests](odin/decor/independent_test.odin) · [review](odin/decor/review.md)
- [x] `crates/emaki-core/src/diff.rs` → [Odin](odin/diff/) · [tests](tests/diff_oracle/) · [review](odin/diff/review.md)
- [x] `crates/emaki-core/src/doc.rs` → [Odin](odin/document/) · [tests](odin/document/tests.md) · [review](odin/document/review.md)
- [x] `crates/emaki-core/src/editor.rs` → [engine](odin/editor/editor.odin) · [integration tests](tests/editor_integration/) · [engine review](odin/editor/review.md) · [styles review](odin/editor/style_docs/review.md) · [Vim review](odin/editor/vim_review.md)
  - `mise run test:editor-integration` covers UTF-8 edits, selection, read-only events, history, dirty state, IME composition, viewport changes and scene integration. The [transition tests](odin/editor/transition_test.odin) also check allocation failure and revision overflow.
  - The [style tests](odin/editor/styles_review_test.odin) cover decoration remapping and palette ownership. The [Vim tests](odin/editor/vim_binding_test.odin) exercise modal input, caret shape, blur and shared history. Run `mise run test:editor-styles` and `mise run test:vim-binding` for the corresponding Lean audits and Quint replays.
  - This row covers the headless engine. AppKit event dispatch and the code editor view have separate entries below.
- [x] `crates/emaki-core/src/format.rs` → [Odin](odin/format/) · [Rust comparison](tests/format_oracle/) · [tests](odin/format/tests-r2.md) · [review](odin/format/review-r2.md)
- [x] `crates/emaki-core/src/heightmap.rs` → [Odin](odin/heightmap/) · [tests](odin/heightmap/tests.md) · [review](odin/heightmap/review.md)
- [x] `crates/emaki-core/src/highlight.rs` → [Odin](odin/highlight/) · [tests](tests/highlight_oracle/) · [review](odin/highlight/review.md)
- [x] `crates/emaki-core/src/highlight/json.rs` → [Odin](odin/highlight/) · [tests](tests/highlight_oracle/) · [review](odin/highlight/review.md)
- [x] `crates/emaki-core/src/highlight/markdown.rs` → [Odin](odin/highlight/) · [tests](tests/highlight_oracle/) · [review](odin/highlight/review.md)
- [x] `crates/emaki-core/src/highlight/rust.rs` → [Odin](odin/highlight/) · [tests](tests/highlight_oracle/) · [review](odin/highlight/review.md)
- [x] `crates/emaki-core/src/highlight/typescript.rs` → [Odin](odin/highlight/) · [tests](tests/highlight_oracle/) · [review](odin/highlight/review.md)
- [x] `crates/emaki-core/src/history.rs` → [Odin](odin/document/) · [tests](odin/document/tests.md) · [review](odin/document/review.md)
- [x] `crates/emaki-core/src/hop.rs` → [Odin](odin/hop/) · [tests](tests/hop_oracle/) · [review](odin/hop/review-r2.md)
- [x] `crates/emaki-core/src/justify.rs` → [Odin](odin/justify/) · [tests](tests/justify_oracle/) · [review](odin/justify/review.md)
- [x] `crates/emaki-core/src/justify/pretty.rs` → [Odin](odin/justify/) · [tests](tests/justify_oracle/) · [review](odin/justify/review.md)
- [x] `crates/emaki-core/src/justify/solve.rs` → [Odin](odin/justify/) · [tests](tests/justify_oracle/) · [review](odin/justify/review.md)
- [x] `crates/emaki-core/src/justify/tests.rs` → [Odin](odin/justify/) · [tests](tests/justify_oracle/) · [review](odin/justify/review.md)
- [x] `crates/emaki-core/src/lasso.rs` → [Odin](odin/lasso/) · [tests](tests/lasso_oracle/) · [review](odin/lasso/review-r2.md)
- [x] `crates/emaki-core/src/lib.rs` → [package mapping](odin/machine/review.md#librs-mapping) · [Odin](odin/machine/) · [import test](tests/machine/consumer/) · [review](odin/machine/review.md)
- [x] `crates/emaki-core/src/machine.rs` → [Odin](odin/machine/) · [Rust comparison](tests/machine/) · [tests](odin/machine/machine_test.odin) · [review](odin/machine/review.md)
- [x] `crates/emaki-core/src/palette.rs` → [Odin](odin/decor/) · [tests](odin/decor/independent_test.odin) · [review](odin/decor/review.md)
- [x] `crates/emaki-core/src/protocol.rs` → [Odin](odin/protocol/) · [Rust comparison](tests/protocol_oracle/) · [tests](odin/protocol/tests.md) · [review](odin/protocol/review-r2.md)
- [x] `crates/emaki-core/src/protocol/tests.rs` → [Odin](odin/protocol/) · [Rust comparison](tests/protocol_oracle/) · [tests](odin/protocol/tests.md) · [review](odin/protocol/review-r2.md)
- [x] `crates/emaki-core/src/protocol/wire.rs` → [Odin](odin/protocol/) · [Rust comparison](tests/protocol_oracle/) · [tests](odin/protocol/tests.md) · [review](odin/protocol/review-r2.md)
- [x] `crates/emaki-core/src/rich.rs` → [Odin](odin/rich/) · [tests](tests/rich_oracle/) · [review](odin/rich/review.md)
- [x] `crates/emaki-core/src/rich/json.rs` → [Odin](odin/rich_codec/) · [tests](tests/codec_oracle/) · [review](odin/rich_codec/review.md)
- [x] `crates/emaki-core/src/rich/persist.rs` → [Odin](odin/rich_codec/) · [tests](tests/codec_oracle/) · [review](odin/rich_codec/review.md)
- [x] `crates/emaki-core/src/rich/persist_canvas.rs` → [Odin](odin/rich_codec/) · [tests](tests/codec_oracle/) · [review](odin/rich_codec/review.md)
- [x] `crates/emaki-core/src/rich/playback.rs` → [Odin](odin/rich/) · [tests](tests/rich_oracle/) · [review](odin/rich/review.md)
- [x] `crates/emaki-core/src/stream.rs` → [Odin](odin/stream/) · [tests](tests/stream_oracle/) · [review](odin/stream/review.md)
- [x] `crates/emaki-core/src/strip.rs` → [Odin](odin/strip/) · [Rust comparison](tests/strip_oracle/) · [tests](odin/strip/tests-r2.md) · [review](odin/strip/review-r2.md)
- [x] `crates/emaki-core/src/strip/command_tests.rs` → [Odin](odin/strip/) · [Rust comparison](tests/strip_oracle/) · [tests](odin/strip/tests-r2.md) · [review](odin/strip/review-r2.md)
- [x] `crates/emaki-core/src/strip/geometry.rs` → [Odin](odin/strip/) · [Rust comparison](tests/strip_oracle/) · [tests](odin/strip/tests-r2.md) · [review](odin/strip/review-r2.md)
- [x] `crates/emaki-core/src/term.rs` → [Odin](odin/terminal/session.odin) · [tests](odin/terminal/tests.md) · [review](odin/terminal/parity-review.md)
- [x] `crates/emaki-core/src/typography.rs` → [Odin](odin/typography/) · [tests](tests/typography_oracle/) · [review](odin/typography/review.md)
- [x] `crates/emaki-core/src/vim.rs` → [Odin](odin/vim/) · [tests](tests/vim_oracle/) · [review](odin/vim/review.md)
- [x] `crates/emaki-core/src/vim/motions.rs` → [Odin](odin/vim/) · [tests](tests/vim_oracle/) · [review](odin/vim/review.md)
- [ ] `crates/emaki-core/tests/lean_oracle.rs` → [format](odin/format/) · [vim](odin/vim/) · [diff](odin/diff/) · [rich](odin/rich/) · [doc](odin/document/) · [canvas](odin/drawing/) · [tests](tests/core_oracle/README.md) · [review](odin/format/review-r2.md)
  - The doc family has a Lean executable. `tests/document_oracle/check.sh` diffs all 300 rows of the Rust doc space against `tests/document_oracle/Oracle.lean` under `mise run test:document`. The other five families have no Lean executable in Odin. Format, vim, diff, rich and canvas are compared with compiled Rust in `tests/format_oracle`, `tests/vim_oracle`, `tests/diff_oracle`, `tests/rich_oracle` and `tests/drawing_oracle`. The row stays open because the hop gap of the hop_decor row is unresolved and no gate replays the exact seeded rows of the format, vim, diff, rich and canvas generators. See [the family map](tests/core_oracle/README.md).
- [x] `crates/emaki-core/tests/lean_oracle/history_heightmap.rs` → [Odin](odin/heightmap/) · [history](odin/document/) · [tests](tests/heightmap_oracle/) · [history tests](tests/history_oracle/) · [review](odin/heightmap/review.md) · [history review](odin/document/review.md)
  - Both families replay the Rust seeds and compare 220 rows each with a Lean executable. The heightmap gate runs under `mise run test:heightmap`. The history gate runs under `mise run test:document`. See [the family map](tests/core_oracle/README.md).
- [ ] `crates/emaki-core/tests/lean_oracle/hop_decor.rs` → [Odin](odin/decor/) · [tests](odin/decor/lean_family_test.odin) · [hop tests](odin/hop/lean_family_test.odin) · [review](odin/decor/review.md) · [hop review](odin/hop/review-r2.md)
  - The decor family is covered by every mark and edit case of the Rust text plus the opacity grid. The hop family now replays the 240 Rust seeds over the Japanese prefix text in [lean_family_test.odin](odin/hop/lean_family_test.odin) through `mise run verify:hop`. It checks scalar offsets and the pending, narrowed, jump and miss outcomes against independently computed labels. The row stays open. Rust `assign_labels` gives the first `k - 1` targets one key labels and expands only the last key. Odin `label_layout` gives all targets the same depth. For 30 targets with the 26 key default Rust has 25 one key labels and Odin has none, so the Rust label strings are not reproduced above 26 targets. Closing the row needs a decision in the hop design and a change to `odin/hop/labels.odin`, its proof and its replay.
- [x] `crates/emaki-core/tests/lean_oracle/stream_lasso.rs` → [stream](odin/stream/) · [lasso](odin/lasso/) · [stream tests](tests/stream_oracle/) · [lasso tests](tests/lasso_oracle/) · [stream review](odin/stream/review.md) · [lasso review](odin/lasso/review-r2.md)
  - Stream compares every action of the Rust family against compiled Rust and the lasso sentence spans run over all boundary pairs of the Rust text. The `filter_hits_with` predicate hook has no Odin counterpart. See [the family map](tests/core_oracle/README.md).
- [x] `crates/emaki-core/tests/lean_oracle/strip.rs` → [Odin](odin/strip/) · [Rust comparison](tests/strip_oracle/) · [tests](odin/strip/tests-r2.md) · [review](odin/strip/review-r2.md)
  - Typed commands replace the raw opcode lines, so unknown opcodes and malformed lines have no Odin counterpart. See [the family map](tests/core_oracle/README.md).

## crates/emaki-diagram-core

- [x] `crates/emaki-diagram-core/src/camera.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/command.rs` → [diagram_command](odin/diagram_command/) · [tests and review](odin/diagram_command/review.md)
- [x] `crates/emaki-diagram-core/src/eval.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/formula.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md) · [diagram_catalog](odin/diagram_catalog/) · [tests and review](odin/diagram_catalog/review.md)
- [x] `crates/emaki-diagram-core/src/hit_test.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/jsonl.rs` → [diagram_io](odin/diagram_io/) · [tests and review](odin/diagram_io/review.md)
- [x] `crates/emaki-diagram-core/src/lib.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md) · [diagram_command](odin/diagram_command/) · [tests and review](odin/diagram_command/review.md) · [diagram_edit](odin/diagram_edit/) · [tests and review](odin/diagram_edit/review.md) · [diagram_io](odin/diagram_io/) · [tests and review](odin/diagram_io/review.md) · [diagram_catalog](odin/diagram_catalog/) · [tests and review](odin/diagram_catalog/review.md) · [diagram_svg](odin/diagram_svg/) · [tests and review](odin/diagram_svg/review.md)
- [x] `crates/emaki-diagram-core/src/model.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md) · [diagram_edit](odin/diagram_edit/) · [tests and review](odin/diagram_edit/review.md) · [diagram_io](odin/diagram_io/) · [tests and review](odin/diagram_io/review.md)
- [x] `crates/emaki-diagram-core/src/port.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/reducer.rs` → [diagram_edit](odin/diagram_edit/) · [tests and review](odin/diagram_edit/review.md)
- [x] `crates/emaki-diagram-core/src/routing.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/shape.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md) · [diagram_catalog](odin/diagram_catalog/) · [tests and review](odin/diagram_catalog/review.md)
- [x] `crates/emaki-diagram-core/src/spatial.rs` → [diagram](odin/diagram/) · [tests and review](odin/diagram/review.md)
- [x] `crates/emaki-diagram-core/src/svg.rs` → [diagram_svg](odin/diagram_svg/) · [tests and review](odin/diagram_svg/review.md)
- [x] `crates/emaki-diagram-core/tests/command_api.rs` → [diagram_command](odin/diagram_command/) · [tests](odin/diagram_command/command_test.odin) · [review](odin/diagram_command/review.md)
- [x] `crates/emaki-diagram-core/tests/lean_oracle.rs` → [diagram_edit](odin/diagram_edit/) · [tests](odin/diagram_edit/lean_oracle_test.odin) · [review](odin/diagram_edit/review.md)
  - The Lean wire dump is replaced by assertions on the document and history after each step of the 260 scenarios. See [the family map](tests/core_oracle/README.md).
- [x] `crates/emaki-diagram-core/tests/lean_oracle_math.rs` → [diagram](odin/diagram/) · [tests](odin/diagram/oracle_test.odin) · [formula tests](odin/diagram_command/math_oracle_test.odin) · [review](odin/diagram/review.md)
  - The formula tests share the sine quarter table with the code under test. The table is compared with f64 sine in `odin/diagram/diagram_test.odin`.

## crates/emaki-gpui

- [ ] `crates/emaki-gpui/src/app.rs`
- [ ] `crates/emaki-gpui/src/color.rs`
  - GPUI required an HSLA conversion. Odin passes RGBA directly in the [canvas](odin/drawing_view/build.odin), [toolbar](odin/widgets/paint/frame.odin) and [terminal](odin/terminal/view/style.odin). Leave this open until native terminal palette verification is complete.
- [ ] `crates/emaki-gpui/src/fonts.rs`
- [x] `crates/emaki-gpui/src/kit/bento.rs` → [Odin](odin/bento_view/) · [tests](odin/bento_view/tests.md) · [review](odin/bento_view/review-loop.md)
- [x] `crates/emaki-gpui/src/kit/bento_grid.rs` → [Odin](odin/bento_grid/) · [tests](odin/bento_grid/tests.md) · [review](odin/bento_grid/review-r2.md)
- [x] `crates/emaki-gpui/src/kit/bento_icons.rs` → [Odin](odin/bento_view/) · [tests](odin/bento_view/tests.md) · [review](odin/bento_view/review-loop.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip.rs` → [controller](odin/strip_controller/) · [Metal host](odin/strip_window/) · [tests](odin/strip_window/tests.md) · [controller review](odin/strip_controller/review-r3.md) · [host review](odin/strip_window/review-r4.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/gesture.rs` → [Odin](odin/strip_gesture/) · [Rust comparison](tests/gesture_oracle/) · [tests](odin/strip_gesture/tests.md) · [review](odin/strip_gesture/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs` → [Odin](odin/strip_gesture/) · [Rust comparison](tests/gesture_oracle/) · [tests](odin/strip_gesture/tests.md) · [review](odin/strip_gesture/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/gesture/machine/tests.rs` → [Odin](odin/strip_gesture/) · [Rust comparison](tests/gesture_oracle/) · [tests](odin/strip_gesture/tests.md) · [review](odin/strip_gesture/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs` → [Odin](odin/strip_gesture/) · [Rust comparison](tests/gesture_oracle/) · [tests](odin/strip_gesture/tests.md) · [review](odin/strip_gesture/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/gesture/placement/tests.rs` → [Odin](odin/strip_gesture/) · [Rust comparison](tests/gesture_oracle/) · [tests](odin/strip_gesture/tests.md) · [review](odin/strip_gesture/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/input.rs` → [controller](odin/strip_controller/) · [Metal host](odin/strip_window/) · [tests](odin/strip_window/tests.md) · [controller review](odin/strip_controller/review-r3.md) · [host review](odin/strip_window/review-r4.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/overview.rs` → [Odin](odin/strip_layout/overview.odin) · [Rust comparison](tests/strip_layout_oracle/) · [tests](odin/strip_layout/tests.md) · [review](odin/strip_layout/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/spring.rs` → [Odin](odin/strip_layout/camera.odin) · [Rust comparison](tests/strip_layout_oracle/) · [tests](odin/strip_layout/tests.md) · [review](odin/strip_layout/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/stack.rs` → [Odin](odin/strip_layout/stack.odin) · [Rust comparison](tests/strip_layout_oracle/) · [tests](odin/strip_layout/tests.md) · [review](odin/strip_layout/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/tiers.rs` → [Odin](odin/strip_layout/tiers.odin) · [Rust comparison](tests/strip_layout_oracle/) · [tests](odin/strip_layout/tests.md) · [review](odin/strip_layout/review-r3.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/view.rs` → [controller](odin/strip_controller/) · [Metal host](odin/strip_window/) · [tests](odin/strip_window/tests.md) · [controller review](odin/strip_controller/review-r3.md) · [host review](odin/strip_window/review-r4.md)
- [x] `crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs` → [controller](odin/strip_controller/) · [Metal host](odin/strip_window/) · [tests](odin/strip_window/tests.md) · [controller review](odin/strip_controller/review-r3.md) · [host review](odin/strip_window/review-r4.md)
- [x] `crates/emaki-gpui/src/kit/charts/donut_gauge.rs` → [Odin](odin/chart_view/draw_gauge.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/math.rs` → [Odin](odin/charts/) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/mod.rs` → [Odin](odin/chart_view/) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/palette.rs` → [Odin](odin/chart_view/interaction/palette.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/quota_bar.rs` → [Odin](odin/chart_view/draw_gauge.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/stacked_bar.rs` → [Odin](odin/chart_view/draw_chart.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/stacked_bar_pan.rs` → [Odin](odin/chart_view/interaction/pan.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [x] `crates/emaki-gpui/src/kit/charts/stacked_bar_tooltip.rs` → [Odin](odin/chart_view/interaction/tooltip.odin) · [tests](odin/chart_view/metal_notes/tests.md) · [review](odin/chart_view/metal_notes/review-r5.md)
- [ ] `crates/emaki-gpui/src/kit/code_editor.rs`
- [ ] `crates/emaki-gpui/src/kit/code_editor/dispatch.rs`
- [ ] `crates/emaki-gpui/src/kit/code_editor/vim_tests.rs`
- [x] `crates/emaki-gpui/src/kit/custom_element.rs` → [Registry and placeholder dispatch](odin/element_host/registry.odin) · [host lifecycle](odin/element_host/host.odin) · [tests](odin/element_host/registry_test.odin) · [review](odin/element_host/review.md)
- [x] `crates/emaki-gpui/src/kit/diagram_canvas/input.rs` → [Odin](odin/diagram_input/controller.odin) · [tests](odin/diagram_input/input_test.odin) · [review](odin/diagram_input/review.md) · Press, pan, wheel, pinch, release, flip, delete and label outputs are mapped in the Rust input.rs section of the review and executed by input_test.odin. Native event translation in odin/diagram_window/translate.odin replaces GPUI dispatch.
- [ ] `crates/emaki-gpui/src/kit/diagram_canvas/mod.rs` → [Odin](odin/diagram_presenter/) · [window](odin/diagram_window/) · [tests](odin/diagram_window/tests.md) · [review](odin/diagram_window/review.md) · Open gap. The native host replaces the GPUI entity and toolbar and the review maps the calls. Library error text is written to stderr and not shown in the window, and the zoom and fit button factors have no host test.
- [ ] `crates/emaki-gpui/src/kit/diagram_canvas/render.rs` → [Odin](odin/diagram_view/) · [tests](odin/diagram_view/tests.md) · [review](odin/diagram_view/review.md) · Open gap. The review maps the paint pass and lists the Gekko replacements. The fill rules and curved, flipped, rotated and arrowhead output have no independent pixel test.
- [x] `crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs` → [Odin](odin/diagram_watch/watcher.odin) · [tests](odin/diagram_watch/watch_test.odin) · [review](odin/diagram_watch/review-loop.md) · Reload, recover and atomicity outcomes are mapped in the Rust watcher.rs section of the review and executed by watch_test.odin and file_test.odin. Exact-byte identity replaces the length, time and hash signature and polling runs on the host timer.
- [ ] `crates/emaki-gpui/src/kit/document_view.rs` → [Odin](odin/document_view/view.odin) · [tests](odin/document_view/interaction_test.odin) · [host](odin/document_host/host.odin) · [native viewer](odin/document_host/native/viewer.odin) · [host tests](odin/document_host/host_test.odin) · [review](odin/document_view/review.md) · [host review](odin/document_host/review.md) Open. Source binding, replacement, selection and frame lifetime are tested headlessly. The host owns a View and the native viewer composes it with scroll events. The review maps source binding, replacement, selection and frame lifetime to named tests. Scroll anchoring to rendered rows through the native viewer has no named test here, so the row stays open.
- [ ] `crates/emaki-gpui/src/kit/document_view/blocks.rs` → [Odin](odin/document_view/view.odin) · [tests](odin/document_view/interaction_test.odin) · [frame tests](odin/document_view/snapshot_test.odin) · [providers](odin/document_host/native/providers.odin) · [review](odin/document_view/review.md) · [host review](odin/document_host/review.md) Open. Media block identity is published through the frame and the native providers compose typed image, video, canvas and custom blocks with a placeholder fallback. [Provider tests](odin/document_host/native/surface_test.odin) execute image and video dispatch through readbacks, copied request fields, the selected outline and stale epoch rejection. The [contract test](tests/document_host_contracts/provider_results_test.odin) runs canvas and custom dispatch with the Drawn, Unsupported and Failed results, recovery and stale epoch rejection through the Media_Draw entry without a GPU. Built-in image loading with fallback text, video block caching and the read-only canvas fallback have no test. The custom element registry in odin/element_host/registry.odin is not wired into providers.odin, so the row stays open.
- [ ] `crates/emaki-gpui/src/kit/document_view/interaction.rs` → [Odin](odin/document_view/view.odin) · [tests](odin/document_view/interaction_test.odin) · [anchors](odin/document_view/anchor.odin) · [rows](odin/document_host/rows.odin) · [hop keys](odin/document_host/hop.odin) · [clipboard](odin/document_host/native/clipboard.odin) · [text input](odin/document_host/native/client.odin) · [row tests](odin/document_host/rows_test.odin) · [review](odin/document_view/review.md) · [host review](odin/document_host/review.md) Open. Ordered cross-block selection, Japanese flooring and replacement are tested here. Hit testing, drag dispatch, Shift-extend, anchor reset, hop keys, clipboard writes and the text input handler have production paths and tests in odin/document_host. Shift-extend and anchor reset run in rows_test.odin vim_jk_home_end_and_shift_extend and drag_extends_from_anchor_and_stale_layout_is_refused and in the surface_test.odin Shift-click and Up steps. The review maps each production path by file. Hop key, clipboard and text input branches are mapped by the host review and not re-proved here, so the row stays open.
- [x] `crates/emaki-gpui/src/kit/document_view/model.rs` → [Odin](odin/document_view/model.odin) · [scroll anchors](odin/document_view/anchor.odin) · [anchor tests](odin/document_view/anchor_test.odin) · [review](odin/document_view/review.md)
- [x] `crates/emaki-gpui/src/kit/document_view/snapshot.rs` → [Odin](odin/document_view/snapshot.odin) · [wrapped rows](odin/document_view/wrapped_test.odin) · [native layout comparison](odin/document_view/darwin_oracle/) · [review](odin/document_view/review.md)
- [x] `crates/emaki-gpui/src/kit/document_view/styles.rs` → [Odin](odin/document_view/styles.odin) · [search and rich mark tests](odin/document_view/styles_test.odin) · [review](odin/document_view/review.md)
- [x] `crates/emaki-gpui/src/kit/draw_canvas.rs` → [controller](odin/drawing_input/) · [Metal](odin/drawing_view/) · [window](odin/drawing_window/) · [tests](odin/drawing_window/tests.md) · [review](odin/drawing_window/review.md)
- [x] `crates/emaki-gpui/src/kit/icon_button.rs` → [Odin](odin/bento_view/) · [tests](odin/bento_view/tests.md) · [review](odin/bento_view/review-loop.md)
- [ ] `crates/emaki-gpui/src/kit/input.rs`
- [ ] `crates/emaki-gpui/src/kit/lasso_overlay.rs` → [host](odin/document_host/lasso.odin) · [retry tests](odin/document_host/lasso_test.odin) · [overlay](odin/document_host/native/overlay.odin) · [review](odin/document_host/review.md)
  - The read-only [Document viewer](odin/document_host/native/viewer_lasso.odin) accepts Option-drag when the caller supplies a Lasso_Sink. It borrows callback data synchronously. [AppKit events](tests/document_viewer/viewer_test.odin) exercise outside release, ordinary copy and single cancellation after repeated Escape, focus loss or close. [Text](odin/document_host/native/render_test.odin) and [media](odin/document_host/native/surface_test.odin) readbacks check 1x and 2x hit shading. Editable Rich input and replacement coverage are still open.
  - With `retain_lasso=true` and a copy sink the immutable viewer keeps the extracted selection until Escape or new selection. Command-C uses the selected blocks only. [Half-open coverage](odin/lasso/proofs/Retained.lean), [clipboard state](odin/lasso/retained.qnt) and [Odin replay](tests/lasso_retained/main.odin) run via `mise run verify:lasso-copy`. The viewer test excludes a middle line using a concave polygon.
  - Exercise publication retries separately from frame ticks. Require exactly one result or cancellation, including a two-tick timeout, and ignore retired callbacks. Check clipped text and media hit shading under a translucent stroke during drawing and pending extraction at both display scales.
- [ ] `crates/emaki-gpui/src/kit/lasso_surface.rs` → [Document frame](odin/document_view/snapshot.odin) · [stamp checks](odin/document_host/publication.odin) · [snapshot tests](odin/document_view/snapshot_test.odin) · [review](odin/document_view/review.md)
  - The Document host already binds geometry and block text to one published revision. Complete the same contract for editable [Rich](odin/rich_editor/window.odin) and Code, including stale layout rejection after edits. Verify that a caller can attach a Code surface. The Rust demo mounted the overlay only on Document and Rich. Stale frame rejection is tested only for the Document host in [publication tests](odin/document_host/publication_test.odin), so the editable Rich and Code gap stays open.
- [ ] `crates/emaki-gpui/src/kit/layout.rs`
- [x] `crates/emaki-gpui/src/kit/list_nav.rs` → [Odin](odin/list_nav/) · [tests](odin/list_nav/check.py) · [review](odin/list_nav/review.md)
- [x] `crates/emaki-gpui/src/kit/media/driver.rs` → [Playback reducer](odin/media_playback/scheduler.odin) · [worker](odin/media_playback/worker.odin) · [tests](odin/media_playback/scheduler_test.odin) · [review](odin/media_playback/review.md)
- [ ] `crates/emaki-gpui/src/kit/media/ffmpeg_extra_tests.rs` → [3 Hz decoder](odin/media_playback/native_smoke/main.odin) · [scheduler](odin/media_playback/scheduler_test.odin) · [session pause and resume](odin/media_playback/native_smoke/b_session.odin) · [audio tail](odin/media_playback/native_smoke/audio_tail.odin) · [review](odin/media_playback/audio_tail/review.md). The session case pauses a real 3 Hz AVFoundation clip after slot 1, resumes from the stored position, compares pixels and timestamps of slots 1 and 2 with sequential reference frames and ends at slot 5. Gap. The Rust fixture used FFmpeg encoded media, so the row stays open until the reviewer accepts the MOV with H.264 replacement.
  - The real movie contains one second of video and 2.2 seconds of audio. Both seeks to 2200 ms end at video slot 9 (900 ms). The [extended-duration fixture](odin/media_playback/native_smoke/tail.odin) separately checks recovery from an overestimate and reuse of the corrected endpoint.
- [ ] `crates/emaki-gpui/src/kit/media/mod.rs` → [Source contract](odin/media_playback/source.odin) · [macOS format coverage](odin/media_playback/formats.md) · [tests](odin/media_playback/native_smoke/main.odin) · platform coverage remains partial. Gap. The format coverage guarantees only local, unprotected H.264 MOV or MP4 through AVFoundation. The retired FFmpeg path accepted other containers and codecs, and no native fixture here shows equivalent support. The row stays open until each such format has a native fixture or is recorded as an accepted platform replacement.
- [ ] `crates/emaki-gpui/src/kit/media/tests.rs` → [VFR seeks and cancellation](odin/media_playback/native_smoke/main.odin) · [blocked workers and recovery](odin/media_playback/barrier_test.odin) · The native smoke compares pixels and timestamps with a declared table for 10 Hz seeks at slots 5, 6 and 9, the off-grid VFR [0,140,900] seek at slot 1 and the VFR [0,100,900] seek at slot 5. The `argv_and_rate`, `probe_duration` and child-process reaping cases belong to the retired FFmpeg subprocess driver and are replaced by the rate and duration rules in [formats.md](odin/media_playback/formats.md) and the cooperative interrupt cell. The native smoke builds the same [0,100,900] ms VFR clip at 10 Hz over 1000 ms as a MOV with H.264, seeks to slot 5 and checks slots 5 to 9 and end of stream. Gap. The Rust case used an MKV with FFV1, so the container and codec differ and the row stays open with the format gap on mod.rs.
- [ ] `crates/emaki-gpui/src/kit/media/view.rs` → [Inline controls](odin/editor_video/press.odin) · [editor playback, undo and resize](odin/editor_video/panel_binding_test.odin) · [pixel checks](odin/editor_video/paint_test.odin) · [region readback](odin/editor_video/region_test.odin). The panel binding test plays a real generated clip through the direct and software copy routes to Ended at slot 9, restarts, pauses, seeks to slot 5 and resizes. The region readback now requires the centre marker of the paused slot (red 20 per slot), so a stale end frame fails on both routes. Gap. Native host acceptance and review remain open, and no test reads pixels at the Ended state itself.
- [ ] `crates/emaki-gpui/src/kit/mod.rs`
- [ ] `crates/emaki-gpui/src/kit/pdf_embed.rs` — open. The module only declares host_embeds, markdown and renderer. The first two are reviewed and the renderer row is open, see the [review](odin/pdf_embed/review.md) mapping.
- [x] `crates/emaki-gpui/src/kit/pdf_embed/host_embeds.rs` → [Revision changes, undo, visibility and release](odin/element_host/host.odin) · [tests](odin/element_host/lifecycle_test.odin) · [review](odin/element_host/review.md)
- [x] `crates/emaki-gpui/src/kit/pdf_embed/markdown.rs` → [Whole-line PDF directives and fenced text](odin/element_host/markdown.odin) · [tests](odin/element_host/markdown_test.odin) · [review](odin/element_host/review.md)
- [ ] `crates/emaki-gpui/src/kit/pdf_embed/renderer.rs` → [Provider and raster output](odin/element_host/pdf.odin) · [native integration](odin/element_host/host_integration/main.odin). The host test calls the renderer directly. The interactive [Odin](odin/pdf_embed/embed.odin) package maps hide, show, retire, stale lookup and release with [tests](odin/pdf_embed/embed_test.odin) and GPU retirement in [gpu tests](odin/pdf_embed/gpu_test.odin), see the [review](odin/pdf_embed/review.md) mapping. Open gap. No editor or document view mounts pdf_embed. Only tests/pdf_embed/consumer composes it.
- [ ] `crates/emaki-gpui/src/kit/rich_editor.rs`
- [ ] `crates/emaki-gpui/src/kit/rich_editor/blocks.rs`
- [x] `crates/emaki-gpui/src/kit/rich_editor/caret_rules.rs` → [Odin](odin/rich_layout/source.odin) · [geometry](odin/rich_layout/geometry.odin) · [tests](odin/rich_layout/pure_test.odin) · [native tests](odin/rich_layout/native_test.odin) · [integration](tests/rich_layout_integration/marker_test.odin) · [oracle](tests/rich_layout_oracle/) · [review](odin/rich_layout/review-r2.md). Caret ownership at marker edges, closed last-row intervals, UTF-16 to byte clipping and hit tests on empty trailing lines are tested, and Lean proves unique ownership.
- [x] `crates/emaki-gpui/src/kit/rich_editor/commands.rs` → [Odin](odin/rich_commands/) · [tests](tests/rich_commands_oracle/) · [review](odin/rich_commands/review.md)
- [ ] `crates/emaki-gpui/src/kit/rich_editor/font_rules.rs` → [Odin](odin/rich_layout/runs.odin) · [tests](odin/rich_layout/regression_test.odin) · [persistence](tests/rich_layout_integration/persistence_test.odin) · [review](odin/rich_layout/review-r2.md). Open. Size clamping, line height scaling, family fallback and saved size round trips are tested. A relative native test checks that a size span grows rows and wraps earlier, but measured style changes are not compared against CoreText metrics at 1/64 pt.
- [ ] `crates/emaki-gpui/src/kit/rich_editor/history_tests.rs`
- [x] `crates/emaki-gpui/src/kit/rich_editor/layout_rules.rs` → [anchor validation and segmentation](odin/rich_layout/source.odin) · [Rust comparison](tests/rich_layout_oracle/) · [review](odin/rich_layout/review-r2.md)
  - The [original Rust splitter](tests/rich_layout_oracle/reference.rs) and [Odin consumer](tests/rich_layout_oracle/main.odin) compare ordered element IDs and byte ranges across 1,024 inputs in both optimization modes. [Boundary tests](odin/rich_layout/independent_test.odin) cover overflow, partial markers and anchors outside the paragraph. [Lean](odin/rich_layout/proofs/Layout.lean) proves complete, disjoint coverage for valid ordered markers.
- [ ] `crates/emaki-gpui/src/kit/rich_editor/rich_text_element.rs`
- [ ] `crates/emaki-gpui/src/kit/rich_editor/rich_text_tests.rs`
- [ ] `crates/emaki-gpui/src/kit/rich_editor/row_geometry.rs` → [Odin](odin/rich_layout/geometry.odin) · [tests](odin/rich_layout/regression_test.odin) · [integration](tests/rich_layout_integration/regression_test.odin) · [review](odin/rich_layout/review-r2.md). Open. Justified, marker endpoint, combining cluster and per-run bidi geometry are tested. [Native tests](odin/rich_layout/native_test.odin) cover ligature and CRLF positions and zero viewport row counts, but glyph geometry for those rows is not compared with the original.
- [x] `crates/emaki-gpui/src/kit/rich_editor/row_map.rs` → [Odin](odin/rich_layout/rows.odin) · [tests](odin/rich_layout/pure_test.odin) · [regression](odin/rich_layout/regression_test.odin) · [native tests](odin/rich_layout/native_test.odin) · [oracle](tests/rich_layout_oracle/) · [review](odin/rich_layout/review-r2.md). Remainder spreading, explicit spacing, total fit, display range projection and row lookup for trailing breaks are tested. Bidi rows skip justification by the documented contract amendment in [design](odin/rich_layout/design.md), and the Rust total fit planner also returns no plan for them.
- [ ] `crates/emaki-gpui/src/kit/rich_editor/sized_shape.rs` → [Odin](odin/rich_layout/runs.odin) · [tests](odin/rich_layout/regression_test.odin) · [oracle](tests/rich_layout_oracle/) · [review](odin/rich_layout/review-r2.md). Open. Empty, reversed, overlapping and interior scalar size ranges match the Rust oracle. Size changes inside shaped bidi runs are not compared with the original, and the native size test is relative only.
- [x] `crates/emaki-gpui/src/kit/rich_editor/stack_rules.rs` → [paragraph stack](odin/rich_layout/source.odin) · [layout builder](odin/rich_layout/build.odin) · [stack tests](odin/rich_layout/pure_test.odin) · [review](odin/rich_layout/review-r2.md)
  - The original text, block and text example starts at y=5, places the block at 17 and the next text at 36, and totals 43 units. The [native test](odin/rich_layout/native_test.odin) checks that the published plan contains both media and a block row. This row covers stack arithmetic. Editable host composition is tracked separately.
- [ ] `crates/emaki-gpui/src/kit/rich_editor/text_rows.rs` → [Odin](odin/rich_layout/runs.odin) · [tests](odin/rich_layout/regression_test.odin) · [integration](tests/rich_layout_integration/tab_style_test.odin) · [review](odin/rich_layout/review-r2.md). Open. Line, token, mark and span precedence, tab expansion and run cuts are tested. Odin falls back to the base color where Rust used the palette text color, so parity holds only when callers pass the same value.
- [ ] `crates/emaki-gpui/src/kit/rich_editor/view.rs`
- [ ] `crates/emaki-gpui/src/kit/stream_composer.rs`
- [x] `crates/emaki-gpui/src/kit/text_cache.rs` → [Odin](odin/text_cache/) · [integration](odin/rich_layout/cache.odin) · [tests](odin/text_cache/tests.md) · [review](odin/text_cache/review-loop.md)
- [ ] `crates/emaki-gpui/src/kit/text_element.rs`
- [x] `crates/emaki-gpui/src/kit/vim_status.rs` → [status line](odin/vim_status/line.odin) · [theme](odin/vim_status/theme.odin) · [bar](odin/vim_status/presenter.odin) · [format tests](odin/vim_status/line_test.odin) · [native pixel tests](odin/mac/vim_status_pixels_test.odin) · [review](odin/vim_status/review.md) · [reveal review](odin/vim_status/reveal_review.md)
- [x] `crates/emaki-gpui/src/kit/widgets.rs` → [toolbar](odin/widgets/) · [paint](odin/widgets/paint/frame.odin) · [interaction tests](odin/widgets/state_test.odin) · [render tests](odin/widgets/tests/view/) · [review](odin/widgets/review.md)
  - Run `mise run verify:widgets`. Hosts supply a palette and handle activation and pointer intent. Selected buttons use the selection color at rest. Disabled buttons suppress input and halve fill and label alpha individually.
- [ ] `crates/emaki-gpui/src/lib.rs`
- [ ] `crates/emaki-gpui/src/main.rs`
- [x] `crates/emaki-gpui/src/term_view.rs` → [Odin](odin/terminal/view/paint.odin) · [tests](odin/terminal/native_notes/tests.md) · [review](odin/terminal/parity-review.md)
- [x] `crates/emaki-gpui/tests/flowchart_library.rs` → [Odin](odin/diagram_catalog/catalog.odin) · [tests](odin/diagram_catalog/flowchart_contract_test.odin) · [review](odin/diagram_catalog/review.md) · Shape counts, ports, handles, text rectangles, expression resolution, rounded-rect endpoints, cylinder paths and custom reload are mapped in the Rust flowchart_library.rs section of the review. The reload test uses embedded row bytes instead of a temporary file.

## crates/emaki-markup

[Structured Djot preview and image discovery](odin/markup/) passed the
[reviewed gate](odin/markup/review.md). Engine output, cache behavior and
the corresponding Rust assertions remain open. See the [fixture mapping](odin/markup/tests.md).

- [ ] `crates/emaki-markup/src/djot.rs` → [Odin](odin/markup/) · [tests](odin/markup/tests.md) · [review](odin/markup/review.md)
  - Open. Structure, styles, anchors, quote and list markers, opaque typeset blocks, asset discovery and the 64 request limit are mapped. Raster output for Typst and LaTeX blocks comes from a host provider and no engine in this checkout, so the four and five raster results are not shown.
- [ ] `crates/emaki-markup/src/lib.rs` → [Odin](odin/markup/) · [tests](odin/markup/tests.md) · [review](odin/markup/review.md)
  - Open. Block and run shapes, empty source handling and image targets are mapped. Raster blocks with decoded PNG size come only from synthetic providers, and the Typst and LaTeX whole document paths are not shown.
- [ ] `crates/emaki-markup/src/tests.rs` → [Odin](odin/markup/) · [tests](odin/markup/tests.md) · [review](odin/markup/review.md)
  - Open. Each Rust test has a native fixture with independent expectations. Raster counts, widths 1..300, 192 and 960 and real compiler rejection are supplied by synthetic hosts, so they are not shown.
- [ ] `crates/emaki-markup/src/typeset.rs` → [Odin](odin/markup_cache/) · [tests](odin/markup_cache/tests.md) · [review](odin/markup_cache/review.md)
  - Open. Nothing here ports the Typst subset gate, the LaTeX translation, bundled fonts, page sizing, cropping or PNG encoding. Only the size limit, fallback to source and per page text are mapped.
- [ ] `crates/emaki-markup/src/typeset/cache.rs` → [Odin](odin/markup_cache/) · [tests](odin/markup_cache/tests.md) · [review](odin/markup_cache/review.md)
  - Open. Eviction by count and bytes, joined readers, failure caching, transient non caching, invalidation and lifetime are mapped. The Rust panic recovery has no Odin equivalent and no retirement is reviewed.
- [ ] `crates/emaki-markup/src/typeset/cache/tests.rs` → [Odin](odin/markup_cache/) · [tests](odin/markup_cache/tests.md) · [review](odin/markup_cache/review.md)
  - Open. The warm hit, failure and budget tests map to named Odin tests. The panic release case has no Odin equivalent, and the budget fixture uses a nine byte page where Rust used one byte.

## crates/emaki-page-core

- [x] `crates/emaki-page-core/src/coords.rs` → [Odin](odin/page/coords.odin) · [tests](odin/page/coords_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/src/embed_spec.rs` → [Odin](odin/page/embed_spec.odin) · [tests](odin/page/embed_spec_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/src/lib.rs` → [Odin](odin/page/model.odin) · [tests](odin/page/model_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/src/model.rs` → [Odin](odin/page/model.odin) · [tests](odin/page/model_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/src/search.rs` → [Odin](odin/page/search.odin) · [tests](odin/page/search_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/src/selection.rs` → [Odin](odin/page/selection.odin) · [tests](odin/page/selection_test.odin) · [review](odin/page/review.md)
- [x] `crates/emaki-page-core/tests/lean_oracle.rs` → [Odin](odin/page/coords.odin) · [260-case differential tests](odin/page/coords_test.odin) · [review](odin/page/review.md)

## crates/emaki-page-images

- [x] `crates/emaki-page-images/src/deck.rs` → [ImageIO deck and page leases](odin/page_images/deck_darwin.odin) · [tests](odin/page_images/native_test.odin) · [review](odin/page_images/review.md)
- [x] `crates/emaki-page-images/src/lib.rs` → [Public package](odin/page_images/) · [tests](odin/page_images/consumer/main.odin) · [review](odin/page_images/review.md)
- [x] `crates/emaki-page-images/src/ocr.rs` → [OCR text layers](odin/page_images/ocr.odin) · [tests](odin/page_images/ocr_test.odin) · [review](odin/page_images/review.md)
- [x] `crates/emaki-page-images/tests/deck_ocr.rs` → [Sidecar codec](odin/page_images/ocr_json.odin) · [tests](odin/page_images/native_test.odin) · [review](odin/page_images/review.md) · [20,002 round trips](odin/page_images/ocr_test.odin)

Run `mise run verify:page-images` on macOS. The [port decisions](odin/page_images/implementation.md) explain immutable input bytes, size checks at attachment and retention of prior text layers while readers hold leases. This package consumes OCR results. Bukko owns recognition and search persistence.

## crates/emaki-pdf-gpui

- [x] `crates/emaki-pdf-gpui/src/cache.rs` → [Odin](odin/pdf_cache/) · [tests](tests/pdf_cache_oracle/) · [review](odin/pdf_cache/review-r2.md)
- [x] `crates/emaki-pdf-gpui/src/catalog_grid.rs` → [Odin](odin/page_catalog/) · [tests](odin/page_catalog/tests.md) · [review](odin/page_catalog/review.md)
- [x] `crates/emaki-pdf-gpui/src/catalog_view.rs` → [Virtualized catalog](odin/catalog_view/view.odin) · [navigation](odin/catalog_view/nav.odin) · [tests](tests/catalog-view/check.py) · [review](tests/catalog-view/review.md)
- [x] `crates/emaki-pdf-gpui/src/embed.rs` → [Odin](odin/pdf_embed/embed.odin) · [tests](odin/pdf_embed/embed_test.odin) · [review](odin/pdf_embed/review.md)
- [x] `crates/emaki-pdf-gpui/src/lib.rs` → [Odin](odin/pdf_embed/embed.odin) · [tests](odin/pdf_embed/gpu_test.odin) · [review](odin/pdf_embed/review.md)
- [x] `crates/emaki-pdf-gpui/src/overlay.rs` → [Odin](odin/pdf_reader/frame.odin) · [tests](odin/pdf_reader/metal_overlay_test.odin) · [review](odin/pdf_reader/review-r2.md)
- [x] `crates/emaki-pdf-gpui/src/reader_view.rs` → [Odin](odin/pdf_reader/reader.odin) · [tests](odin/pdf_reader/reader_test.odin) · [review](odin/pdf_reader/review-r2.md)
- [x] `crates/emaki-pdf-gpui/src/viewport.rs` → [Odin](odin/pdf_viewport/) · [tests](tests/pdf_viewport_oracle/) · [review](odin/pdf_viewport/review.md)
- [x] `crates/emaki-pdf-gpui/tests/cache_residency.rs` → [Odin](odin/pdf_cache/core.odin) · [tests](odin/pdf_cache/core_test.odin) · [review](odin/pdf_cache/review-r2.md)
- [x] `crates/emaki-pdf-gpui/tests/spike_residency.rs` → [Odin](odin/pdf_cache/core.odin) · [tests](odin/pdf_cache/core_test.odin) · [review](odin/pdf_cache/review-r2.md)

## crates/emaki-pdf-hayro

- [x] `crates/emaki-pdf-hayro/src/document.rs` → [Odin](odin/pdf_source/source.odin) · [tests](odin/pdf_source/source_test.odin) · [review](odin/pdf_source/review.md)
- [x] `crates/emaki-pdf-hayro/src/extract.rs` → [Odin](odin/pdf_source/text.odin) · [tests](odin/pdf_source/paragraph_test.odin) · [review](odin/pdf_source/paragraphs.md). Recorded at 184fe50. PDFKit lines and word boxes replace Hayro glyph boxes, and a gutter limit of one line height has no Rust counterpart. Wrapped lines join into one block, same-baseline columns split, CJK lines join without a space and image placements follow [images_test.odin](odin/pdf_source/images_test.odin). Only the generated fixture cases were exercised.
- [x] `crates/emaki-pdf-hayro/src/lib.rs` → [Odin](odin/pdf_source/source.odin) · [tests](odin/pdf_source/source_test.odin) · [review](odin/pdf_source/review.md)
- [x] `crates/emaki-pdf-hayro/src/raster.rs` → [Odin](odin/pdf_source/render.odin) · [tests](odin/pdf_source/render_test.odin) · [review](odin/pdf_source/review.md)
- [x] `crates/emaki-pdf-hayro/src/sample.rs` → [Odin](odin/pdf_source/fixture/fixture.odin) · [tests](odin/pdf_source/paragraph_test.odin) · [review](odin/pdf_source/review.md). Recorded at 184fe50. The English, rotated, Japanese CID, repeated image and five page demo fixtures are generated and used by the tests. The Rust 8 by 8 image is replaced by a 2 by 2 ASCII hex image and the Hayro outline bounds have no equivalent.
- [x] `crates/emaki-pdf-hayro/tests/backend.rs` → [Odin](odin/pdf_source/text.odin) · [tests](odin/pdf_source/paragraph_test.odin) · [review](odin/pdf_source/review.md). Recorded at 184fe50. Block text, word positions within the Rust tolerances, whole-block lasso expansion at four rotations and three crops, Japanese text and three image regions are exercised. Raster limits are covered by [render_test.odin](odin/pdf_source/render_test.odin) with the documented size replacement. Shared object identity is replaced by independent leases.
- [x] `crates/emaki-pdf-hayro/tests/spike.rs` → [Odin](odin/pdf_source/source.odin) · [tests](odin/pdf_source/paragraph_test.odin) · [review](odin/pdf_source/review.md). Recorded at 184fe50. First glyph position, mapped and unmapped CID text, image placements, raster clamp, cancellation points and concurrent use are covered. Glyph outline bounds, glyph counts and the clip stack are retired Hayro internals.

## examples

- [ ] `examples/tauri-editor/src-tauri/build.rs`
- [ ] `examples/tauri-editor/src-tauri/src/lib.rs`
- [ ] `examples/tauri-editor/src-tauri/src/main.rs`

## test

- [ ] `test/fixtures/languages/rust.rs`
