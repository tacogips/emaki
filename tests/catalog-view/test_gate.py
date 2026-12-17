"""Independent checks for the catalog verification harness; no Odin toolchain needed."""

import unittest
from unittest import mock
from pathlib import Path
import tempfile

import check


class GateTests(unittest.TestCase):
    def test_withdrawal_regression_inventory_rejects_missing_and_hidden_cases(self):
        names = (
            "test_empty_clip_withdraws_exclusive_demand_under_peer_deferral",
            "test_empty_range_withdraws_under_shared_deferral",
            "test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral",
            "test_nonempty_range_withdraws_exclusive_demand_under_peer_deferral",
        "test_card_resize_withdraws_old_window",
        "test_clip_change_withdraws_old_window",
        "test_dormant_geometry_joins_only_current_pending_key",
        "test_empty_window_removes_dormant_keys_without_disabling_consumer",
        "test_quiescent_catalog_redraw_preserves_reader_age",
        )
        declarations = [f"@(test)\n{name} :: proc(t: ^testing.T) {{ testing.expect(t, actual) }}\n" for name in names]
        baseline = "".join(declarations)
        check.require_withdrawal_regressions(baseline)
        for declaration in declarations:
            for replacement in ("", "/*\n" + declaration + "*/\n",
                                "fixture := `\n" + declaration + "`\n"):
                with self.assertRaisesRegex(check.Fail, "required shared-deferral regression .* is missing"):
                    check.require_withdrawal_regressions(baseline.replace(declaration, replacement))
            for body in ("", "// testing.expect(t, actual)\n", '`testing.expect(t, actual)`',
                         "testing.expect(t, true)", "testing . expect ( t , true )",
                         'testing.expect(t, true, "always passes")',
                         "testing.expect_value(t, true, true)",
                         'testing . expect_value ( t, false, false, "always equal" )'):
                stub = declaration.replace("testing.expect(t, actual)", body)
                with self.assertRaisesRegex(check.Fail, "has no live assertion"):
                    check.require_withdrawal_regressions(baseline.replace(declaration, stub))

    def test_oracle_staging_supplies_vendor_for_relative_imports(self):
        # Match the failed oracle-build layout, including an external .raven.
        # Inspect the real staging function immediately before compilation.
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            checkout = base / "checkout"
            package = checkout / "odin" / "catalog_view"
            package.mkdir(parents=True)
            (package / "nav.odin").write_text("package catalog_view\n")
            for name in ("pdf_reader", "pdf_cache"):
                (checkout / "odin" / name).mkdir()
            vendor = checkout / "vendor"
            for name in ("paths", "images", "gpu", "text"):
                (vendor / "gekko" / name).mkdir(parents=True)
            here = checkout / "tests" / "catalog-view"
            (here / "oracle").mkdir(parents=True)
            (here / "oracle" / "main.odin").write_text("#+test\npackage main\n")
            external = base / "external"
            external.mkdir()
            alias = checkout / ".raven"
            alias.symlink_to(external, target_is_directory=True)
            gate = mock.Mock()

            def inspect_build(g, tag, staged_root, driver, binary, nav, *, production_alias):
                self.assertEqual(tag, "oracle")
                self.assertTrue(production_alias)
                check.validate_oracle_alias(staged_root, driver, package, vendor)
                for source_package, dependency in (("pdf_reader", "paths"),
                                                   ("pdf_cache", "images"),
                                                   ("catalog_view", "gpu"),
                                                   ("pdf_reader", "text")):
                    lexical = staged_root / "odin" / source_package / ".." / ".." / "vendor" / "gekko" / dependency
                    self.assertEqual(lexical.resolve(), (vendor / "gekko" / dependency).resolve())
                    self.assertTrue(lexical.is_dir())
                (staged_root / "vendor").unlink()
                with self.assertRaisesRegex(check.Fail, "vendor tree"):
                    check.validate_oracle_alias(staged_root, driver, package, vendor)
                raise check.Fail("reached oracle build boundary")

            with mock.patch.multiple(check, ROOT=checkout, PKG=package, HERE=here, RAVEN=alias), \
                 mock.patch.object(check, "build_oracle", side_effect=inspect_build):
                with self.assertRaisesRegex(check.Fail, "reached oracle build boundary"):
                    check.stage_oracle(gate, base / "cases.txt")

    def test_oracle_alias_requires_checkout_package(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            checkout = root / "checkout"
            package = checkout / "odin" / "catalog_view"
            package.mkdir(parents=True)
            vendor = checkout / "vendor"
            vendor.mkdir()
            stage = root / "stage"
            driver = stage / "x" / "y" / "oracle"
            driver.mkdir(parents=True)
            (stage / "odin").symlink_to(checkout / "odin", target_is_directory=True)
            (stage / "vendor").symlink_to(vendor, target_is_directory=True)
            check.validate_oracle_alias(stage, driver, package, vendor)
            other = root / "other" / "catalog_view"
            other.mkdir(parents=True)
            with self.assertRaisesRegex(check.Fail, "does not resolve"):
                check.validate_oracle_alias(stage, driver, other, vendor)
            with self.assertRaisesRegex(check.Fail, "does not resolve"):
                check.validate_oracle_alias(stage / "x", driver, package, vendor)
            with self.assertRaisesRegex(check.Fail, "vendor tree"):
                check.validate_oracle_alias(stage, driver, package, other)

    def test_control_mirror_resolves_symlinked_raven_before_build(self):
        # Exercise staging through the same alias shape as an external .raven.
        # Stop at the build boundary: executable behavior belongs to check.py.
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            checkout = root / "checkout"
            for name in ("page", "page_catalog", "catalog_view"):
                (checkout / "odin" / name).mkdir(parents=True)
            package = checkout / "odin" / "catalog_view"
            (package / "nav.odin").write_text("package catalog_view\n")
            here = checkout / "tests" / "catalog-view"
            (here / "oracle").mkdir(parents=True)
            (here / "oracle" / "main.odin").write_text("#+test\npackage main\n")
            external = root / "external"
            external.mkdir()
            alias = checkout / ".raven"
            alias.symlink_to(external, target_is_directory=True)
            (external / "mirror").mkdir()
            gate = mock.Mock()
            gate.evidence = external

            def inspect_build(g, tag, staged_root, driver, binary, nav):
                self.assertEqual(tag, "control-baseline")
                self.assertEqual(staged_root, staged_root.resolve())
                self.assertEqual(driver, driver.resolve())
                self.assertEqual(driver.parents[2], staged_root)
                raise check.Fail("reached canonical build")

            with mock.patch.object(check, "ROOT", checkout), \
                 mock.patch.object(check, "PKG", package), \
                 mock.patch.object(check, "HERE", here), \
                 mock.patch.object(check, "RAVEN", alias), \
                 mock.patch.object(check.tempfile, "mkdtemp", return_value=str(alias / "mirror")), \
                 mock.patch.object(check, "build_oracle", side_effect=inspect_build):
                with self.assertRaisesRegex(check.Fail, "reached canonical build"):
                    check.stage_controls(gate, [], {}, {})

    def test_window_and_focus_references_against_enumerated_pages(self):
        # Derive slots from a concrete page list rather than the arithmetic
        # used by the oracle. Exercise empty/reversed windows and both ends.
        for start in range(5):
            for stop in range(5):
                pages = list(range(start, stop))
                for page in range(6):
                    for length in range(6):
                        expected = (f"S {pages.index(page)}"
                                    if page in pages and length == len(pages) else "N")
                        self.assertEqual(check.ref_window(start, stop, page, length), expected)
                    for cols in range(5):
                        for direction in range(4):
                            expected = "N"
                            if page in pages and cols:
                                index = pages.index(page)
                                delta = (-1, 1, -cols, cols)[direction]
                                target = sorted((0, index + delta, len(pages) - 1))[1]
                                expected = f"S {pages[target]}"
                            self.assertEqual(check.ref_focus(start, stop, cols, page, direction), expected)

    def test_native_inventory_rejects_commented_out_capture_tests(self):
        one = "@(test)\ntest_gpu_pixels_1x :: proc(t: ^testing.T) {}\n"
        two = "@(test)\ntest_gpu_pixels_2x :: proc(t: ^testing.T) {}\n"
        other = "".join(f"@(test)\nother{i} :: proc(t: ^testing.T) {{}}\n" for i in range(8))
        baseline = other + one + two
        self.assertEqual(check.native_test_inventory([baseline], baseline), 10)
        for removed in (one, two):
            modified = baseline.replace(removed, "/*\n" + removed + "*/\n")
            # Keep the total count sufficient so this tests the named capture check.
            modified += "@(test)\nreplacement :: proc(t: ^testing.T) {}\n"
            with self.assertRaisesRegex(check.Fail, "required GPU test .* is missing"):
                check.native_test_inventory([modified], modified)
        with self.assertRaisesRegex(check.Fail, "only 9 native tests"):
            check.native_test_inventory([baseline.replace("@(test)\nother7 :: proc(t: ^testing.T) {}\n", "")], baseline)
        with self.assertRaisesRegex(check.Fail, "malformed or duplicated"):
            check.native_test_inventory([baseline + one], baseline)
        with self.assertRaisesRegex(check.Fail, "malformed or duplicated"):
            check.native_test_inventory([baseline + "@(test)\n"], baseline)

    def test_gpu_source_must_be_part_of_counted_inventory(self):
        gpu = ("@(test)\ntest_gpu_pixels_1x :: proc(t: ^testing.T) {}\n"
               "@(test)\ntest_gpu_pixels_2x :: proc(t: ^testing.T) {}\n")
        others = "".join(f"@(test)\nother{i} :: proc(t: ^testing.T) {{}}\n" for i in range(8))
        self.assertEqual(check.native_test_inventory([others, gpu], gpu), 10)
        decoys = others + "".join(
            f"@(test)\ndecoy{i} :: proc(t: ^testing.T) {{}}\n" for i in range(2))
        with self.assertRaisesRegex(check.Fail, "GPU test source is absent"):
            check.native_test_inventory([decoys], gpu)

    def test_nested_comments_cannot_supply_gpu_inventory(self):
        one = "@(test)\ntest_gpu_pixels_1x :: proc(t: ^testing.T) {}\n"
        two = "@(test)\ntest_gpu_pixels_2x :: proc(t: ^testing.T) {}\n"
        other = "".join(f"@(test)\nother{i} :: proc(t: ^testing.T) {{}}\n" for i in range(8))
        baseline = other + one + two
        self.assertEqual(check.native_test_inventory([baseline], baseline), 10)
        hidden = baseline.replace(one, "/* outer /* nested */\n" + one + "*/\n")
        hidden += "@(test)\nreplacement :: proc(t: ^testing.T) {}\n"
        with self.assertRaisesRegex(check.Fail, "required GPU test .* is missing"):
            check.native_test_inventory([hidden], hidden)
        self.assertIn('"/* not a comment */"', check.strip_comments_odin('x := "/* not a comment */"'))
        with self.assertRaisesRegex(check.Fail, "unterminated Odin block comment"):
            check.strip_comments_odin("/* outer /* inner */")

    def test_gpu_inventory_requires_counted_test_marker(self):
        one = "@(test)\ntest_gpu_pixels_1x :: proc(t: ^testing.T) {}\n"
        two = "@(test)\ntest_gpu_pixels_2x :: proc(t: ^testing.T) {}\n"
        other = "".join(f"@(test)\nother{i} :: proc(t: ^testing.T) {{}}\n" for i in range(8))
        baseline = other + one + two
        self.assertEqual(check.native_test_inventory([baseline], baseline), 10)
        for declaration in (one, two):
            decoy = baseline.replace(declaration, "decoy := 1; " + declaration)
            decoy += "@(test)\nreplacement :: proc(t: ^testing.T) {}\n"
            with self.assertRaisesRegex(check.Fail, "required GPU test .* is missing"):
                check.native_test_inventory([decoy], decoy)

    def test_string_literals_cannot_supply_gpu_inventory(self):
        one = "@(test)\ntest_gpu_pixels_1x :: proc(t: ^testing.T) {}\n"
        two = "@(test)\ntest_gpu_pixels_2x :: proc(t: ^testing.T) {}\n"
        other = "".join(f"@(test)\nother{i} :: proc(t: ^testing.T) {{}}\n" for i in range(8))
        baseline = other + one + two
        self.assertEqual(check.native_test_inventory([baseline], baseline), 10)
        for declaration in (one, two):
            hidden = baseline.replace(declaration, "fixture := `\n" + declaration + "`\n")
            hidden += "@(test)\nreplacement :: proc(t: ^testing.T) {}\n"
            with self.assertRaisesRegex(check.Fail, "required GPU test .* is missing"):
                check.native_test_inventory([hidden], hidden)
        with self.assertRaisesRegex(check.Fail, "unterminated Odin literal"):
            check.native_test_inventory([baseline + "`"], baseline)

    def test_source_audit_rejects_unmarked_and_uninventoried_tests(self):
        # Exercise the actual audit against a minimal matching package first;
        # each control changes exactly one source in that same fixture.
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            pkg = root / "odin" / "catalog_view"
            here = root / "tests" / "catalog-view"
            pkg.mkdir(parents=True)
            (here / "consumer").mkdir(parents=True)
            (here / "consumer" / "main.odin").write_text("package main\n")
            for name in ("nav.odin", "view.odin"):
                (pkg / name).write_text("package catalog_view\n")
            source = pkg / "nav_test.odin"
            source.write_text("#+test\npackage catalog_view\n")
            gate = type("AuditGate", (), {"facts": {}})()
            with mock.patch.multiple(check, ROOT=root, PKG=pkg, HERE=here,
                                     TEST_SOURCES=[source]):
                check.stage_audit(gate)
                source.write_text("package catalog_view\n")
                with self.assertRaisesRegex(check.Fail, "must start with #\\+test"):
                    check.stage_audit(gate)
                source.write_text("#+test\npackage catalog_view\n")
                extra = pkg / "extra_test.odin"
                extra.write_text("#+test\npackage catalog_view\n")
                with self.assertRaisesRegex(check.Fail, "inventory differs"):
                    check.stage_audit(gate)
                extra.unlink()
                driver = here / "extra.odin"
                driver.write_text("package main\n")
                with self.assertRaisesRegex(check.Fail, "must start with #\\+test"):
                    check.stage_audit(gate)
                driver.write_text("#+test\npackage main\n")
                check.stage_audit(gate)

                # Only the actual external consumer entry is exempt. A new
                # helper in that directory must not silently enter a build.
                consumer_helper = here / "consumer" / "helper.odin"
                consumer_helper.write_text("package main\n")
                with self.assertRaisesRegex(check.Fail, "must start with #\\+test"):
                    check.stage_audit(gate)
                consumer_helper.write_text("#+test\npackage main\n")
                check.stage_audit(gate)

                guarded = pkg / "view_test.odin"
                guarded.write_text("#+test\n#+build darwin\npackage catalog_view\n")
                with mock.patch.object(check, "TEST_SOURCES", [source, guarded]):
                    check.stage_audit(gate)
                    for invalid in ("", "#+test\n", "#+test\n// #+build darwin\n",
                                    "#+test\n#+build darwin || linux\n"):
                        guarded.write_text(invalid)
                        with self.assertRaises(check.Fail):
                            check.stage_audit(gate)

    def test_source_audit_checks_indented_imports_without_counting_comments(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            pkg = root / "odin" / "catalog_view"
            here = root / "tests" / "catalog-view"
            pkg.mkdir(parents=True)
            (here / "consumer").mkdir(parents=True)
            (here / "consumer" / "main.odin").write_text("package main\n")
            nav = pkg / "nav.odin"
            view = pkg / "view.odin"
            nav.write_text('package catalog_view\n  import "core:math"\n'
                           '/*\nimport "unapproved"\n*/\n')
            view.write_text("package catalog_view\n")
            source = pkg / "nav_test.odin"
            source.write_text("#+test\npackage catalog_view\n")
            gate = type("AuditGate", (), {"facts": {}})()
            with mock.patch.multiple(check, ROOT=root, PKG=pkg, HERE=here,
                                     TEST_SOURCES=[source]):
                check.stage_audit(gate)
                for declaration in ('  import "unapproved"',
                                    '\timport alias "unapproved"'):
                    nav.write_text("package catalog_view\n" + declaration + "\n")
                    with self.assertRaisesRegex(check.Fail, "outside the allowlist"):
                        check.stage_audit(gate)

    def test_source_export_requires_exact_local_closure_and_no_test_sources(self):
        import json
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            package = root / "odin" / "catalog_view"
            package.mkdir(parents=True)
            source = package / "view.odin"
            source.write_text("package catalog_view\n")
            report = lambda paths: json.dumps({"source_files": [str(p) for p in paths]})
            closure = ["odin/catalog_view"]
            self.assertEqual(check.validate_source_export(report([source]), closure, root),
                             ["odin/catalog_view/view.odin"])
            with tempfile.TemporaryDirectory() as external_temp:
                external = Path(external_temp) / "runtime.odin"
                external.write_text("package runtime\n")
                self.assertEqual(check.validate_source_export(report([source, external]), closure, root, external.parent),
                                 ["odin/catalog_view/view.odin"])
                with self.assertRaisesRegex(check.Fail, "outside Odin root"):
                    check.validate_source_export(report([source, external]), closure, root, root)
                with tempfile.TemporaryDirectory() as fake_root:
                    escape = Path(fake_root) / "escape.odin"
                    escape.symlink_to(external)
                    with self.assertRaisesRegex(check.Fail, "outside Odin root"):
                        check.validate_source_export(report([source, escape]), closure, root, fake_root)
                alias = Path(external_temp) / "alias.odin"
                alias.symlink_to(external)
                for duplicate in (external, alias):
                    with self.assertRaisesRegex(check.Fail, "duplicate external compiler source"):
                        check.validate_source_export(report([source, external, duplicate]), closure, root, external.parent)
                external.unlink()
                with self.assertRaisesRegex(check.Fail, "invalid external compiler source"):
                    check.validate_source_export(report([source, external]), closure, root)
            for value in ("{}", "[]", '{"source_files": null}',
                          '{"source_files": [42]}', report([]),
                          report([source, source]), report([package / "missing.odin"])):
                with self.assertRaises(check.Fail):
                    check.validate_source_export(value, closure, root)
            alias = package / "alias.odin"
            alias.symlink_to(source)
            with self.assertRaisesRegex(check.Fail, "duplicate local compiler source"):
                check.validate_source_export(report([source, alias]), closure, root)
            alias.unlink()
            with self.assertRaises(check.Fail):
                check.validate_source_export(report([source]), [], root)
            source.write_text("#+test\npackage catalog_view\n")
            with self.assertRaises(check.Fail):
                check.validate_source_export(report([source]), closure, root)
            source.write_text("#+build darwin\n#+test\npackage catalog_view\n")
            with self.assertRaisesRegex(check.Fail, "test source in production export"):
                check.validate_source_export(report([source]), closure, root)
            with tempfile.TemporaryDirectory() as outside:
                external = Path(outside) / "outside.odin"
                external.write_text("package escape\n")
                link = package / "escape.odin"
                link.symlink_to(external)
                with self.assertRaisesRegex(check.Fail, "symlink escapes"):
                    check.validate_source_export(report([link]), closure, root)

    def test_source_export_with_symlinked_checkout_parent(self):
        import json
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            real = base / "real"
            root = real / "checkout"
            package = root / "odin" / "catalog_view"
            package.mkdir(parents=True)
            source = package / "view.odin"
            source.write_text("package catalog_view\n")
            alias = base / "alias"
            alias.symlink_to(real, target_is_directory=True)
            lexical_root = alias / "checkout"
            lexical_source = lexical_root / "odin" / "catalog_view" / "view.odin"
            report = lambda path: json.dumps({"source_files": [str(path)]})
            expected = ["odin/catalog_view/view.odin"]
            closure = ["odin/catalog_view"]
            for checkout in (root, lexical_root):
                for path in (source, lexical_source):
                    self.assertEqual(check.validate_source_export(report(path), closure, checkout), expected)
            outside = base / "outside.odin"
            outside.write_text("package outside\n")
            escape = package / "escape.odin"
            escape.symlink_to(outside)
            for checkout, path in ((root, escape), (lexical_root, escape),
                                   (lexical_root, lexical_root / "odin" / "catalog_view" / "escape.odin")):
                with self.assertRaisesRegex(check.Fail, "symlink escapes"):
                    check.validate_source_export(report(path), closure, checkout)
            outside_dir = base / "external"
            outside_dir.mkdir()
            (outside_dir / "view.odin").write_text("package outside\n")
            (package / "external").symlink_to(outside_dir, target_is_directory=True)
            with self.assertRaisesRegex(check.Fail, "symlink escapes"):
                check.validate_source_export(report(package / "external" / "view.odin"), closure, lexical_root)
            # A valid local source already satisfies the closure. An escaping
            # entry via an unrelated alias must not be mistaken for stdlib.
            for escaped in (lexical_root / "odin" / "catalog_view" / "escape.odin",
                            lexical_root / "odin" / "catalog_view" / "external" / "view.odin"):
                mixed = json.dumps({"source_files": [str(source), str(escaped)]})
                with self.assertRaisesRegex(check.Fail, "symlink escapes"):
                    check.validate_source_export(mixed, closure, root)

    def test_native_evidence_requires_one_complete_success_summary(self):
        memory = "[INFO ] --- [2026-12-16 02:15:54] Memory tracking is enabled. Tests will log their memory usage if there's an issue.\n"
        metal = "2026-12-16 11:15:54.263 catalog_view.test[83536:2308886] Metal API Validation Enabled\n"
        prefix = memory + metal
        summary = "Finished 46 tests in 102.066ms. All tests were successful.\n"
        self.assertEqual(check.validate_native_output(prefix + summary, 46, "baseline"), 46)
        with self.assertRaisesRegex(check.Fail, "test runner reported an error"):
            check.validate_native_output(prefix + "[ERROR] --- [2026-12-16] fixture failed\n" + summary, 46, "control")
        # A success summary must not hide a later diagnostic, including a
        # differently formatted or indented error from the native runner.
        for diagnostic in ("[ERROR] fixture failed", "  [ERROR] fixture failed",
                           "[FATAL] fixture failed"):
            with self.assertRaisesRegex(check.Fail, "test runner reported an error"):
                check.validate_native_output(prefix + summary + diagnostic + "\n", 46, "control")
        for evidence in (prefix, prefix + "Finished 46 tests in 1ms. 2 tests failed.\n",
                         prefix + summary + summary, prefix + summary + "1 test skipped\n",
                         prefix + summary + "Finished 46 tests in 1ms. 2 tests failed.\n",
                         prefix + "Finished 46 tests in 1ms. 2 tests failed.\n" + summary,
                         memory + summary, metal + summary,
                         "warning: Memory tracking is enabled? No\n" + metal + summary,
                         memory + "warning: Metal API Validation Enabled? No\n" + summary):
            with self.assertRaises(check.Fail):
                check.validate_native_output(evidence, 46, "control")
        with self.assertRaises(check.Fail):
            check.validate_native_output(prefix + summary, 47, "wrong count")

    def test_nearest_against_exhaustive_overlap_and_displacement(self):
        # Enumerate every legal scroll offset, independently of the interval
        # formula in check.ref_nearest. Include viewports taller than the document.
        for rows in range(1, 6):
            for height in range(1, 7):
                for viewport in range(1, 12):
                    maximum = max(0, rows * height - viewport)
                    for row in range(rows):
                        top, bottom = row * height, (row + 1) * height
                        overlap = [max(0, min(bottom, x + viewport) - max(top, x))
                                   for x in range(maximum + 1)]
                        candidates = [x for x, n in enumerate(overlap) if n == max(overlap)]
                        for scroll in range(maximum + 1):
                            distance = min(abs(x - scroll) for x in candidates)
                            winners = [x for x in candidates if abs(x - scroll) == distance]
                            self.assertEqual(len(winners), 1)
                            self.assertEqual(check.ref_nearest(scroll, row, height, viewport, maximum),
                                             winners[0])

    def test_focus_widened_addition_boundary_cases_are_in_oracle(self):
        cases, expected = check.make_cases()
        fixed = {
            "F 0 4294967295 4294967295 4294967294 3": "S 4294967294",
            "F 7 4294967295 4294967295 4294967293 3": "S 4294967294",
            "F 7 4294967295 4294967295 4294967293 2": "S 7",
        }
        for case, value in fixed.items():
            self.assertIn(case, cases)
            self.assertEqual(expected[case], value)
        # A wrapping 32-bit implementation must differ on both downward steps.
        for case in list(fixed)[:2]:
            _, start, stop, cols, focus, _ = case.split()
            start, stop, cols, focus = map(int, (start, stop, cols, focus))
            wrapped = (focus - start + cols) & 0xffffffff
            wrong = f"S {start + min(stop - start - 1, wrapped)}"
            self.assertNotEqual(wrong, expected[case])

    def test_result_comparison_rejects_false_evidence(self):
        cases = ["W 7 12 8 5", "W 7 12 12 5"]
        expected = {cases[0]: "S 1", cases[1]: "N"}
        check.require_same(cases, expected, dict(expected), "baseline")
        for results in ({}, {cases[0]: "S 1"}, {**expected, "extra": "N"},
                        {cases[0]: "S 0", cases[1]: "N"}):
            with self.assertRaises(check.Fail):
                check.require_same(cases, expected, results, "control")
        with self.assertRaises(check.Fail):
            check.parse_results(f"{cases[0]} = S 1\n{cases[0]} = S 1\n", "duplicate")
        with self.assertRaises(check.Fail):
            check.parse_results("not a result", "malformed")
        cases, reference = check.make_cases()
        evidence = "\n".join(f"{case} = {reference[case]}" for case in cases)
        check.require_same(cases, reference, check.parse_results(evidence, "baseline"), "baseline")
        for line in (" = ", "W 7 12 8 5 = ", "W 7 12 8 5 = S -1",
                     "W 7 12 8 5 = 1", "N 0 1 168 200 304 = N",
                     "W 7 12 8 = S 1", "X 7 12 8 5 = S 1"):
            with self.assertRaises(check.Fail):
                check.parse_results(line, "malformed control")
        for inputs, reference, results in (([], {}, {}),
                                           ([cases[0], cases[0]], {cases[0]: "S 1"}, {cases[0]: "S 1"}),
                                           (cases, {**expected, "extra": "N"}, expected)):
            with self.assertRaises(check.Fail):
                check.require_same(inputs, reference, results, "invalid fixture")

    def test_oracle_comparison_rejects_reordered_and_partial_results(self):
        # A correct value set is insufficient: output must cover every input
        # exactly once in input order, with the value belonging to each case.
        cases = ["W 7 12 8 5", "W 7 12 9 5", "W 7 12 12 5"]
        expected = {cases[0]: "S 1", cases[1]: "S 2", cases[2]: "N"}
        baseline = "\n".join(f"{case} = {expected[case]}" for case in cases)
        check.require_same(cases, expected, check.parse_results(baseline, "baseline"), "baseline")
        reordered = "\n".join(f"{case} = {expected[case]}" for case in reversed(cases))
        with self.assertRaisesRegex(check.Fail, "case order changed"):
            check.require_same(cases, expected, check.parse_results(reordered, "reordered"), "reordered")
        partial = "\n".join(f"{case} = {expected[case]}" for case in cases[:-1])
        with self.assertRaisesRegex(check.Fail, "result set differs"):
            check.require_same(cases, expected, check.parse_results(partial, "partial"), "partial")
        substituted = baseline.replace(f"{cases[1]} = S 2", f"{cases[1]} = S 1")
        with self.assertRaisesRegex(check.Fail, "mismatches"):
            check.require_same(cases, expected, check.parse_results(substituted, "substituted"), "substituted")

    def test_consumer_marker_requires_one_final_exact_line(self):
        check.validate_consumer_output("cells=12\nconsumer: ok\n")
        for output in ("", "consumer: ok but failed\n", "error: consumer: ok\n",
                       "consumer: ok\nerror\n", "consumer: ok\nconsumer: ok\n"):
            with self.assertRaisesRegex(check.Fail, "exactly one success marker"):
                check.validate_consumer_output(output)

    def test_linked_library_evidence_rejects_unexpected_or_empty_output(self):
        system = "/usr/lib/libSystem.B.dylib"
        line = f"\t{system} (compatibility version 1.0.0, current version 1351.0.0)"
        self.assertEqual(check.validate_linked_libraries(f"consumer:\n{line}\n", "consumer"), [system])
        for output in ("", "consumer:\n", f"consumer:\n{line}\n{line}\n",
                       f"other:\n{line}\n",
                       "consumer:\n\t/usr/lib/../../tmp/foreign.dylib (compatibility version 1, current version 1)\n",
                       "consumer:\n\t@rpath/foreign.dylib (compatibility version 1, current version 1)\n",
                       "consumer:\nmalformed\n"):
            with self.assertRaises(check.Fail):
                check.validate_linked_libraries(output, "consumer")

    def test_closure_rejects_incomplete_duplicate_and_escaped_evidence(self):
        required = ["odin/catalog_view", "odin/page_catalog", "odin/page", "odin/pdf_reader",
                    "odin/pdf_cache", "vendor/gekko/gpu", "vendor/gekko/images",
                    "vendor/gekko/paths", "vendor/gekko/text"]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "checkout"
            root.mkdir()
            for name in required:
                (root / name).mkdir(parents=True)
            with mock.patch.object(check, "ROOT", root):
                self.assertEqual(check.validate_closure("\n".join(required)), required)
                for entries in (required[:-1], required + [required[0]], required + ["tests"]):
                    with self.assertRaises(check.Fail):
                        check.validate_closure("\n".join(entries))
                escaped = root / required[-1]
                escaped.rmdir()
                outside = Path(temp) / "outside"
                outside.mkdir()
                escaped.symlink_to(outside, target_is_directory=True)
                with self.assertRaises(check.Fail):
                    check.validate_closure("\n".join(required))


    def test_public_snapshot_comparison_rejects_missing_reordered_and_changed_states(self):
        # Baseline and single mutations exercise the actual snapshot comparator.
        queries, expected = check.snapshot_path()
        lean = {case: check.reference_of(case) for case in queries}
        self.assertGreater(len(expected), 2)
        baseline = "\n".join(expected) + "\n"
        self.assertEqual(check.check_snapshots(baseline, lean, "baseline"), len(expected))
        with self.assertRaisesRegex(check.Fail, "snapshots, expected"):
            check.check_snapshots("\n".join(expected[:-1]), lean, "missing")
        with self.assertRaisesRegex(check.Fail, "snapshots, expected"):
            check.check_snapshots(baseline + expected[0] + "\n", lean, "duplicate")
        index = next(i for i in range(len(expected) - 1) if expected[i] != expected[i + 1])
        reordered = expected.copy()
        reordered[index], reordered[index + 1] = reordered[index + 1], reordered[index]
        with self.assertRaisesRegex(check.Fail, "snapshot .* expected"):
            check.check_snapshots("\n".join(reordered), lean, "reordered")
        changed = expected.copy()
        fields = changed[index].split()
        fields[-2] = str(int(fields[-2]) + 1)
        changed[index] = " ".join(fields)
        with self.assertRaisesRegex(check.Fail, "snapshot .* expected"):
            check.check_snapshots("\n".join(changed), lean, "changed scroll")


if __name__ == "__main__":
    unittest.main()
