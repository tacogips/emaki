# diagram_svg test status (round 2)

## Result: NOT VERIFIED in this session

Every command that runs a toolchain was refused with "This command requires approval": `odin version`, `mise exec -- odin ...`, `mise run odin ...`, `MISE_OFFLINE=1 mise x rust@1.100.1 -- rustc --version`. Read-only commands (`ls`, `cat`, `diff`, `cp`) worked. So there is **no exit status and no log** for any round-2 check, and none of the claims in `implementation.md` count as passing evidence. The tree was reviewed by reading only (Odin syntax, `-vet` shadowing and unused rules, Lean tactic shapes).

Round 1's results (15/15 tests in three modes, `axiom audit ok` with 78 declarations, Rust `svg::tests::` 2 passed, 6,800/6,800 document bytes, 17 number mismatches) are in `review.md` with logs `.raven/diagram-svg-session-28-review-*.log`. They describe the code before this round.

## Commands to run (foreground, repository root, in this order)

```sh
mise exec -- odin check odin/diagram_svg -no-entry-point -vet
mise exec -- odin test odin/diagram_svg -vet -out:.raven/diagram-svg-tests
mise exec -- odin test odin/diagram_svg -vet -o:speed -out:.raven/diagram-svg-tests-speed
mise exec -- odin test odin/diagram_svg -vet -disable-assert -out:.raven/diagram-svg-tests-noassert
.raven/raven lean prove odin/diagram_svg/Svg.lean
MISE_OFFLINE=1 mise x rust@1.100.1 -- cargo --config "build.build-dir='$PWD/.raven/diagram-rust/target'" test --offline --locked --manifest-path .raven/diagram-rust/Cargo.toml --target-dir .raven/diagram-rust/target -p emaki-diagram-core --lib svg::tests::
```

Number oracle against the package formatter (68,436 patterns, expects `identical`):

```sh
mise x rust@1.100.1 -- rustc -O .raven/diagram-svg-oracle/numbers.rs -o .raven/diagram-svg-oracle/numbers
mise exec -- odin build .raven/diagram-svg-oracle/check_numbers.odin -file -vet -out:.raven/diagram-svg-oracle/check_numbers
.raven/diagram-svg-oracle/check_numbers > .raven/diagram-svg-oracle/odin_nums.txt
awk '{print $1}' .raven/diagram-svg-oracle/odin_nums.txt | .raven/diagram-svg-oracle/numbers > .raven/diagram-svg-oracle/rust_nums.txt
diff .raven/diagram-svg-oracle/rust_nums.txt .raven/diagram-svg-oracle/odin_nums.txt && echo identical
```

Coordinator gate (already added by the coordinator, not edited here): `python -B tests/diagram_edit_oracle/check.py svg` (`mise run parity:diagram-svg`). It uses `svg.Options{background, shape_styles}`, `svg.export_svg` and `svg.svg_destroy`, all unchanged, and the four exact halfway values (`2**-25`, `562949953421312.25`, `-1125899906842624.25`, `267974754781290.625`) that this round's formatter must now print as Rust does.

Record each exit status and the complete log path here once run. An incomplete log is not a pass.

## What each check should show

- `odin check`: no errors or `-vet` findings. Likely first-run issues, since nothing was compiled: a `-vet-shadowing` name clash in `parity_test.odin`, a field name mismatch in the fixtures (`Path_Def`, `Label_Slot_Def`, `Port_Def` copied from the round-1 oracle driver that did compile), or `strings.split_lines` / `testing.expectf` signatures.
- `odin test` (three modes): all tests pass, 0 leaks, 0 bad frees.
- `raven lean prove`: `axiom audit ok` with no `sorry` and only `propext`, `Classical.choice`, `Quot.sound`. New declarations are `escapeCp_cases`, `Rect.Ordered`, `union_ordered`, `expand_ordered`, `encloses_ordered`, `view_ordered`, `rustUp`, `evenUp`, `rust_vs_even`, `rust_eq_even_off_tie`, `rust_tie_up`. The tactics (`omega`, `decide`, `simp`, `unfold ... at`) were not run.
- Rust `svg::tests::`: 2 passed, 28 filtered out.
- Number oracle: `identical`, 0 differences. Round 1 had 17.

## Tests (parity_test.odin and svg_test.odin)

See the matrix table in `implementation.md`. Evidence kinds: Rust bytes (`testdata/rust_cases.txt`, the 17 recorded Rust tie strings), independent reconstruction of connector bytes and bounds from the diagram package, and a structural well-formedness parse of escaped output.

## Hand-derived expectations to check first if a test fails

- `flips_and_multiple_contours`: flip strings `M100 0 L0 100 ` etc. assume exact integer arithmetic for flips at rotation 0; the contour string assumes the evaluator keeps the mid-path `Close`.
- `scene_selection_is_explicit_and_exact`: view box `-0.5 -0.5 511 11`.
- `all_path_fill_modes_in_full_export`: `#b3b3b3`, `#999999`, `#4d4d4d`, `#666666` (arithmetic in the test comment).
- `scratch_is_bounded_across_many_items`: `big_peak < 64`.
- `allocation_failure_sweep_covers_attached_routes`: requires every failed allocation, including those inside `route_connector`, to surface as `Out_Of_Memory`. A `Geometry` status here points at `map_status` or at the diagram package returning a different status for allocation failure.
- `route_shapes_and_degenerate_routes` and `attached_endpoints_and_fallbacks` require `route_connector` to return `Ok` for coincident, manual, missing-element and missing-port cases (Rust only warns).

## Parity exceptions (by design)

Non-finite numbers give `Invalid_Input` or `Geometry`; malformed UTF-8, NUL and other characters outside XML 1.0 give `Invalid_XML` with no bytes. Rust prints `NaN`/`inf` or passes the characters through, producing malformed XML. Covered by `non_finite_and_invalid_xml_are_rejected`, `every_string_sink_rejects_invalid_xml` and `unsafe_xml_is_a_documented_parity_exception`.
