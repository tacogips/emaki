"""Independent checks for the catalog verification harness; no Odin toolchain needed."""

import copy
import json
import os
import unittest
from unittest import mock
from pathlib import Path
import tempfile

os.environ["ODIN_CHECK_RELEASE"] = "1"  # the existing cases assert the release check
import check  # noqa: E402


def _bi(n):
    return {"#bigint": str(n)}


def _synthetic_trace():
    def args(**over):
        out = {}
        for k, v in check.ARGS_A0.items():
            out[k] = _bi(v) if isinstance(v, int) and not isinstance(v, bool) else v
        out.update(over)
        return out

    def state(seq, op, args_over=None):
        view = {f: _bi(0) for f in (
            "gen", "src", "card", "pw", "ph", "rstart", "rend", "mode", "scroll",
            "maxscroll", "focus", "hover", "frame", "spans", "spane", "notif",
            "layouts", "prepares", "metareads", "capsym", "cappage", "capl",
            "capt", "capr", "capb", "capframe", "lastserial", "docid",
            "laydocid", "laypw", "layph", "laycard")}
        for f in ("closed", "haspane", "clipfull", "visible", "hasfocus",
                  "hashover", "haslayout", "dirty", "dirtymb", "metastale",
                  "capactive"):
            view[f] = False
        view.update({"gen": _bi(1), "src": _bi(1), "card": _bi(160),
                     "rend": _bi(12), "visible": True, "hasfocus": True,
                     "dirty": True, "docid": _bi(1), "laydocid": _bi(-1),
                     "cells": [], "samples": [], "wanted": [], "published": []})
        result = {f: _bi(0) for f in (
            "err", "out", "capsym", "reason", "evkind", "evgen", "evsrc",
            "evpage", "evserial", "hitpage")}
        result["frameslot"] = _bi(-1)
        for f in ("consumed", "reqfocus", "invalidate", "releasecap", "hitok"):
            result[f] = False
        result["points"] = []
        key0 = {"src": _bi(0), "page": _bi(0), "w": _bi(0)}
        slot = {"present": False, "id": _bi(0), "prev": _bi(0),
                "phase": _bi(0), "signal": _bi(-1), "leases": _bi(0)}
        counters = {f: _bi(0) for f in (
            "deliveries", "stale", "polls", "processed", "tprep", "tsub",
            "tret", "tabt", "liveleases", "acquired", "released")}
        return {
            "seq": _bi(seq), "op": op, "args": args(**(args_over or {})),
            "result": result, "view": view,
            "peer": {"rnotif": _bi(0), "rdirty": True, "rdemand": []},
            "cache": {"entries": [], "attempts": _bi(0), "clock": _bi(0),
                      "nextord": _bi(1)},
            "frames": {"slots": [dict(slot), dict(slot)], "issuance": _bi(0)},
            "counters": counters,
            "worker": {"phase": _bi(0),
                       "entered": {"key": key0, "gen": _bi(0), "ord": _bi(0)},
                       "queue": [], "returned": [], "coopnext": False},
        }

    return {"#meta": {}, "vars": list(check.REPLAY_VARS),
            "states": [state(0, "init"), state(1, "card")]}


class GateTests(unittest.TestCase):
    def test_reference_fallback_pins_git_blob_and_rejects_corruption(self):
        content = b"frozen grid"
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(
            check, "REFERENCE", {"catalog_grid.rs": check.sha256(content)}
        ), mock.patch.object(check.subprocess, "run") as git:
            directory = Path(tmp)
            git.return_value.returncode = 0
            git.return_value.stdout = content
            self.assertEqual(check.audit_references(directory), check.REFERENCE)
            self.assertEqual(git.call_args.args[0], ["git", "cat-file", "blob",
                f"{check.BASELINE}:crates/emaki-pdf-gpui/src/catalog_grid.rs"])
            git.return_value.stdout = b"wrong commit"
            with self.assertRaisesRegex(check.Fail, "sha256"):
                check.audit_references(directory)
            git.return_value.returncode = 1
            with self.assertRaisesRegex(check.Fail, "fetch baseline"):
                check.audit_references(directory)
            git.reset_mock()
            export = directory / "catalog_grid.rs"
            export.write_bytes(content)
            self.assertEqual(check.audit_references(directory), check.REFERENCE)
            export.write_bytes(b"corrupt export")
            with self.assertRaisesRegex(check.Fail, "sha256"):
                check.audit_references(directory)
            git.assert_not_called()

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
            "test_shared_launch_identity_survives_catalog_close",
            "test_registry_destroy_waits_for_catalog_credit",
            "test_reader_release_wakes_catalog_without_credit",
            "test_incoming_prefetch_survives_catalog_then_yields_to_visible_page",
            "test_unpainted_peer_window_protects_resident",
            "test_failed_thumbnail_yields_to_following_page",
            "test_deferred_cleanup_wakes_blocked_peer",
            "test_catalog_rotation_under_fixed_host_order",
            "test_catalog_turn_withdrawal_wakes_next",
            "test_publication_that_drops_a_resident_keeps_a_peer_deferral",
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

    def test_rollback_and_letterbox_regression_inventory(self):
        extras = {
            "test_prepare_cache_publish_rollback_sweep": "x := job_count(core)",
            "test_prepare_gpu_rollback_sweep": "id2, e2 := prepare(h, &rig.gpu)",
            "test_extract_failing_leases_balance_and_stay_consumed":
                "a := fail_text\nb := fail_regions\nr := Error.Stale",
            "test_extract_select_lasso_rollback_sweep": "r := Error.Stale",
        }
        names = [
            "test_init_rollback_sweeps",
            "test_replace_rollback_sweeps",
            "test_set_highlights_rollback_sweep",
            "test_prepare_registry_rollback_sweep",
            "test_prepare_cache_publish_rollback_sweep",
            "test_prepare_gpu_rollback_sweep",
            "test_extract_failing_leases_balance_and_stay_consumed",
            "test_extract_select_lasso_rollback_sweep",
        ]

        def declaration(name, extra=None):
            body = "arm(&fa, 1); testing.expect(t, did_fail(&fa) && actual)"
            if extra is None:
                extra = extras.get(name, "")
            if extra:
                body += "; " + extra
            return f"@(test)\n{name} :: proc(t: ^testing.T) {{ {body} }}\n"

        declarations = [declaration(name) for name in names]
        rollback = "".join(declarations)
        reader = ("@(test)\ntest_frame_submit_inflight_rollback :: proc(t: ^testing.T) "
                  "{ arm(&fa, 1); err := frame_submit(id, nil); "
                  "testing.expect(t, did_fail(&fa) && frame_abort(id) && actual) }\n")
        gpu = "\n".join([
            'a := "letterbox"', 'b := "letterbox-clip"', "env.fx.landscape = true",
            "pt := pane.x + 60",
            'testing.expectf(t, ok, "outside the clip stays clear")',
            'testing.expectf(t, ok, "clipped portion of fitted image is clear")',
            'testing.expectf(t, ok, "inter-card gutter is clear")',
            'testing.expectf(t, ok, "top letterbox is clear")',
        ]) + "\n"
        frames = ["paper", "letterbox", "letterbox-clip"]
        check.require_rollback_regressions(rollback, gpu, reader, frames)
        for name, decl in zip(names, declarations):
            for replacement in ("", "/*\n" + decl + "*/\n"):
                with self.assertRaisesRegex(check.Fail, "required rollback regression .* is missing"):
                    check.require_rollback_regressions(rollback.replace(decl, replacement), gpu, reader, frames)
            stub = decl.rsplit("{", 1)[0] + "{ testing.expect(t, true) }\n"
            with self.assertRaisesRegex(check.Fail, "has no live assertion"):
                check.require_rollback_regressions(rollback.replace(decl, stub), gpu, reader, frames)
            if name == "test_extract_failing_leases_balance_and_stay_consumed":
                # The replacement must not still contain the marker as a
                # substring (e.g. fail_text2), or the guard correctly passes.
                for marker, replacement in (("fail_text", "text_fail"),
                                            ("fail_regions", "regions_fail")):
                    unmarked = decl.replace(marker, replacement, 1)
                    with self.assertRaisesRegex(check.Fail, f"lost its {marker} sweep"):
                        check.require_rollback_regressions(
                            rollback.replace(decl, unmarked), gpu, reader, frames)
            else:
                unarmed = decl.replace("arm(", "arm2(", 1)
                with self.assertRaisesRegex(check.Fail, "lost its arm\\( sweep"):
                    check.require_rollback_regressions(rollback.replace(decl, unarmed), gpu, reader, frames)
        with self.assertRaisesRegex(check.Fail, "required rollback regression test_frame_submit_inflight_rollback is missing"):
            check.require_rollback_regressions(rollback, gpu, "", frames)
        with self.assertRaisesRegex(check.Fail, "GPU letterbox/clip regression lost"):
            check.require_rollback_regressions(rollback, gpu.replace('"letterbox-clip"', '"other"'), reader, frames)
        with self.assertRaisesRegex(check.Fail, "lost its capture frames"):
            check.require_rollback_regressions(rollback, gpu, reader, ["paper", "letterbox"])

    def test_oracle_staging_supplies_vendor_for_relative_imports(self):
        # Match the failed oracle-build layout, including an external the Raven output directory.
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

            with mock.patch.multiple(check, ROOT=checkout, PKG=package, HERE=here, raven_output=lambda: alias), \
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
        # Exercise staging through the same alias shape as an external the Raven output directory.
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
                 mock.patch.object(check, "raven_output", return_value=alias), \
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
            for name in ("nav.odin", "publish.odin", "view.odin"):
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
            publish = pkg / "publish.odin"
            publish.write_text("package catalog_view\n")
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
                nav.write_text("package catalog_view\n")
                publish.write_text("package catalog_view\n// pc.set_demand(core, id, keys)\n")
                check.stage_audit(gate)
                publish.write_text("package catalog_view\nf :: proc() {_ = pc.set_demand(core, id, keys)}\n")
                with self.assertRaisesRegex(check.Fail, "without the deferral guard"):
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


    def test_replay_darwin_guard_requires_exact_line_two(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "main.odin"
            path.write_text("#+test\n#+build darwin\npackage main\n")
            check.require_replay_guards(path)
            for text in ("package main\n", "#+test\npackage main\n",
                         "#+test\n// #+build darwin\npackage main\n",
                         "#+test\n#+build darwin || linux\npackage main\n",
                         "#+build darwin\n#+test\npackage main\n"):
                path.write_text(text)
                with self.assertRaises(check.Fail):
                    check.require_replay_guards(path)

    def test_itf_validator_accepts_synthetic_and_rejects_tampering(self):
        good = _synthetic_trace()
        check.validate_itf_trace(copy.deepcopy(good))
        check.validate_itf_trace(json.dumps(good).encode())

        def tamper(fn):
            doc = copy.deepcopy(good)
            fn(doc)
            return doc

        cases = [
            tamper(lambda d: d["states"].pop()),                      # truncation
            tamper(lambda d: d["states"].__setitem__(1, {**d["states"][1], "seq": _bi(5)})),
            tamper(lambda d: d["states"][1].__setitem__("op", "bogus")),
            tamper(lambda d: d["states"][1].__setitem__("op", "init")),
            tamper(lambda d: d["states"][1]["view"].__setitem__("bogus", _bi(0))),
            tamper(lambda d: d["states"][1]["counters"].pop("polls")),
            tamper(lambda d: d["states"][1]["view"].__setitem__("scroll", {"#bigint": "01"})),
            tamper(lambda d: d["states"][1]["args"].__setitem__("key", _bi(3))),
            tamper(lambda d: d["states"][1]["view"].__setitem__("dirty", _bi(1))),
            tamper(lambda d: d["states"][1]["args"].__setitem__("point", _bi(900))),
            tamper(lambda d: d.__setitem__("vars", ["seq"])),
            tamper(lambda d: d["states"][1]["frames"].__setitem__("slots", d["states"][1]["frames"]["slots"][:1])),
        ]
        for doc in cases:
            with self.assertRaises(check.Fail):
                check.validate_itf_trace(doc)
        for raw in (b'{"vars":[],"vars":[],"states":[]}',
                    b'{"vars":[],"states":[]} trailing',
                    b'\xff\xfe{}',
                    b'{"vars":[],"states":[]} {"x":1}'):
            with self.assertRaises(check.Fail):
                check.validate_itf_trace(raw)

    def test_control_requires_one_precise_failure_and_clean_baseline(self):
        path = "test data/hiddenReplaceTest.itf.json"
        msg = (f"{path} step 7 action prepare kind STATE_MISMATCH\n"
               "  field cache.pending: expected true actual false\n")
        args = (path, 7, "prepare", "cache.pending", "true", "false")
        check.require_control_divergence(msg, *args)
        success = "Replayed 1 traces (catalog_view) leaks=0 bad_frees=0\n"
        check.require_control_success(success, "", "baseline")
        for bad in (msg.replace(path, "other"), msg.replace("prepare", "replace"),
                    msg.replace("7", "6"), msg.replace("true", "false"), msg + msg,
                    msg + success, "crash", msg + "leaks=1"):
            with self.assertRaises(check.Fail):
                check.require_control_divergence(bad, *args)
        for out, err in (("", ""), (success * 2, ""), (success, msg)):
            with self.assertRaises(check.Fail):
                check.require_control_success(out, err, "baseline")

    def test_replay_failure_parse_allows_spaces_in_trace_path(self):
        # Coordinator evidence lives under a path containing a space
        # in its directory name. The driver prints that
        # argv path on the STATE_MISMATCH line, so \S+ matching fails there.
        text = (
            "verification outputs/catalog-replay-named.y/arrowsTest.itf.json"
            " step 5 action key kind STATE_MISMATCH\n"
            "  field view.scroll: expected 136 actual 168\n"
            "  field view.cells[0].t: expected -136 actual -168\n"
        )
        m, fields = check._parse_replay_failure(text)
        self.assertIsNotNone(m)
        self.assertEqual(int(m.group(2)), 5)
        self.assertEqual(m.group(3), "key")
        self.assertEqual(fields[0], ("view.scroll", "136", "168"))
        plain = "traces/arrowsTest.itf.json step 8 action signal kind STATE_MISMATCH\n  field result.out: expected 0 actual 1\n"
        m, fields = check._parse_replay_failure(plain)
        self.assertIsNotNone(m)
        self.assertEqual(int(m.group(2)), 8)
        self.assertEqual(fields[0], ("result.out", "0", "1"))
        m, _ = check._parse_replay_failure("x.itf.json step 5 action key kind OTHER\n")
        self.assertIsNone(m)

    def test_replay_manifest_requires_distinct_nonempty_stage_logs(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            stages = {}
            for name in check.REPLAY_EVIDENCE_STAGES:
                (base / f"{name}.log").write_text(f"{name} finished\n")
                stages[name] = f"{name}.log"
            good = {"complete": True, "failures": [], "skipped": [], "stages": stages}
            (base / "manifest.json").write_text(json.dumps(good))
            check.validate_replay_manifest(base, good)
            for mutate in (
                lambda r: r["stages"].pop("lean"),
                lambda r: r["stages"].__setitem__("lean", r["stages"]["worker"]),
                lambda r: r["stages"].__setitem__("lean", "../outside.log"),
                lambda r: r.__setitem__("complete", False),
                lambda r: r.__setitem__("skipped", ["worker"]),
                lambda r: r.__setitem__("failures", ["boom"]),
            ):
                report = copy.deepcopy(good)
                mutate(report)
                with self.assertRaises(check.Fail):
                    check.validate_replay_manifest(base, report)
            (base / "worker.log").write_text("")
            with self.assertRaises(check.Fail):
                check.validate_replay_manifest(base, good)
            (base / "worker.log").write_text("finished\n")
            (base / "link.log").symlink_to(base / "lean.log")
            report = copy.deepcopy(good)
            report["stages"]["worker"] = "link.log"
            with self.assertRaises(check.Fail):
                check.validate_replay_manifest(base, report)


    def _padded_trace(self, nstates, op="card"):
        # A schema-valid multi-state trace (init + repeated card rows), used
        # to exercise witness/length/branch controls beyond the 2-state toy.
        good = _synthetic_trace()
        row = copy.deepcopy(good["states"][1])
        states = [good["states"][0]]
        for i in range(1, nstates):
            r = copy.deepcopy(row)
            r["seq"] = _bi(i)
            r["op"] = op
            states.append(r)
        return {"#meta": {}, "vars": list(check.REPLAY_VARS), "states": states}

    def test_named_witness_missing_truncated_and_wrong_order_rejected(self):
        # Missing witness file.
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaises(check.Fail):
                check.named_trace_path(Path(temp), "arrowsTest")
        padded = self._padded_trace(20)
        check.validate_itf_trace(copy.deepcopy(padded))
        # Valid 2-state truncation passes generic validation but not the
        # independent named manifest (length + input rows).
        truncated = copy.deepcopy(padded)
        truncated["states"] = truncated["states"][:2]
        check.validate_itf_trace(copy.deepcopy(truncated))
        with self.assertRaises(check.Fail):
            check.validate_named_witness("arrowsTest", truncated)
        with self.assertRaises(check.Fail):
            check.validate_named_witness("arrowsTest", padded)
        # Wrong branch witness: correct length/ops shape is not enough --
        # a selectTest-shaped padded trace with reversed lasso samples at
        # the up step must fail the branch predicate (sample order).
        sel = self._padded_trace(13, op="up")
        # Pad rows carry capsel 0; give the up rows valid canonical args.
        for st in sel["states"][1:]:
            st["args"]["capsel"] = _bi(1)
        check.validate_itf_trace(copy.deepcopy(sel))
        pts = [{"x": _bi(0), "y": _bi(10000)}, {"x": _bi(10000), "y": _bi(10000)}, {"x": _bi(5000), "y": _bi(5000)}]
        sel["states"][9]["result"]["evkind"] = _bi(2)
        sel["states"][9]["result"]["evgen"] = _bi(1)
        sel["states"][9]["result"]["evsrc"] = _bi(1)
        sel["states"][9]["result"]["evpage"] = _bi(7)
        sel["states"][9]["result"]["evserial"] = _bi(1)
        sel["states"][9]["result"]["points"] = pts
        sel["states"][9]["view"]["gen"] = _bi(1)
        sel["states"][9]["view"]["lastserial"] = _bi(1)
        with self.assertRaises(check.Fail):
            check.validate_named_branches("selectTest", check._plain(sel["states"]))
    def test_hidden_replacement_requires_the_new_worker(self):
        saved = (check.HERE / "hidden-replace.itf.json").read_bytes()
        doc = check.validate_itf_trace(saved)
        check.validate_named_witness("hiddenReplaceTest", doc)
        rows = check._plain(doc["states"])
        rows[7]["worker"]["entered"]["key"]["src"] = 1
        with self.assertRaises(check.Fail):
            check.validate_named_branches("hiddenReplaceTest", rows)
        for field, value in (("gen", 2), ("card", 160)):
            bad = copy.deepcopy(doc)
            bad["states"][3]["view"][field] = {"#bigint": str(value)}
            with self.assertRaisesRegex(check.Fail, "excluded replace"):
                check.validate_itf_trace(bad)

    def test_row_safe_rejects_bounds_ghost_and_frame_faults(self):
        def tamper(fn):
            doc = self._padded_trace(3)
            fn(doc["states"][1])
            return doc
        cases = [
            tamper(lambda st: st["view"].__setitem__("cells", [copy.deepcopy(st["view"]["cells"][0]) if st["view"]["cells"] else {"page": _bi(0), "ok": True, "l": _bi(0), "t": _bi(0), "r": _bi(1), "b": _bi(1)}] * 13)),
            tamper(lambda st: st["view"].__setitem__("visible", False) or st["view"].__setitem__("wanted", [{"src": _bi(1), "page": _bi(7), "w": _bi(120)}])),
            tamper(lambda st: (st["result"].__setitem__("evkind", _bi(1)), st["result"].__setitem__("evgen", _bi(2)), st["result"].__setitem__("evsrc", _bi(1)))),
            tamper(lambda st: st["counters"].__setitem__("acquired", _bi(5))),
            tamper(lambda st: st["frames"]["slots"][0].update({"present": True, "id": _bi(1), "phase": _bi(1)})),
        ]
        for doc in cases:
            with self.assertRaises(check.Fail):
                check.validate_itf_trace(doc)

    def test_random_trace_dir_rejects_stale_and_foreign(self):
        with tempfile.TemporaryDirectory() as temp:
            raven = Path(temp) / ".raven"
            raven.mkdir()
            stale = raven / "traces.123"
            stale.mkdir()
            (stale / "only.itf.json").write_text("{}")
            with self.assertRaisesRegex(check.Fail, "stale"):
                check.validate_random_trace_dir(stale, raven)
            foreign = Path(temp) / "elsewhere"
            foreign.mkdir()
            for i in range(check.REPLAY_RANDOM_TRACES):
                (foreign / f"t{i}.itf.json").write_text("{}")
            with self.assertRaises(check.Fail):
                check.validate_random_trace_dir(foreign, raven)
            good = raven / "traces.999"
            good.mkdir()
            for i in range(check.REPLAY_RANDOM_TRACES):
                (good / f"t{i}.itf.json").write_text("{}")
            self.assertEqual(len(check.validate_random_trace_dir(good, raven)), check.REPLAY_RANDOM_TRACES)

    def test_rust_fallback_and_completion_markers_rejected(self):
        check.reject_fallback_diagnostics("19 passing\nok arrowsTest (rust)", "t")
        for text in ("falling back to the typescript evaluator\n19 passing",
                     "FALLBACK enabled, replaying with TS",
                     "downloaded quint evaluator"):
            with self.assertRaises(check.Fail):
                check.reject_fallback_diagnostics(text, "t")
        check.require_marker("19 passing (1s)", "19 passing", "t")
        with self.assertRaises(check.Fail):
            check.require_marker("3 passing", "19 passing", "t")
        with self.assertRaises(check.Fail):
            check.require_marker("axiom audit failed", "axiom audit ok", "t")

    def test_partial_stage_log_rejected(self):
        check.require_complete_stage_log("$ quint test\nexit 0\n", "t")
        for text in ("$ quint test\n19 passing\n", "$ quint test\nexit\n", "", "19 passing"):
            with self.assertRaises(check.Fail):
                check.require_complete_stage_log(text, "t")

    def test_replay_staging_depth_escape_and_mixed_closure_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            def build(root, depth_parts, *, quint_odin=True, odin_target=None):
                root.mkdir(parents=True, exist_ok=True)
                (root / "odin").symlink_to(odin_target or (base / "real-odin"), target_is_directory=True)
                (root / "vendor").mkdir()
                if quint_odin:
                    qo = root / "vendor" / "raven" / "quint-odin"
                    qo.mkdir(parents=True)
                drv = root.joinpath(*depth_parts) if depth_parts else root
                drv.mkdir(parents=True, exist_ok=True)
                (drv / "main.odin").write_text("package main\n")
                return drv
            real = base / "real-odin"
            for pkg in ("catalog_view", "page_catalog", "page", "pdf_reader", "pdf_cache"):
                (real / pkg).mkdir(parents=True)
            # Depth-4 staging is rejected.
            drv4 = build(base / "deep", ("a", "b", "c", "replay"))
            with self.assertRaises(check.Fail):
                check.validate_replay_staging(drv4, base / "deep")
            # Depth-3 mirror staging without quint-odin is rejected.
            drv3 = build(base / "mirror", ("x", "y", "replay"), quint_odin=False)
            with self.assertRaises(check.Fail):
                check.validate_replay_staging(drv3, base / "mirror")
            # Escaped import: odin sibling lacks the required packages.
            empty = base / "empty-odin"
            empty.mkdir()
            drvE = build(base / "esc", ("x", "y", "replay"), odin_target=empty)
            with self.assertRaises(check.Fail):
                check.validate_replay_staging(drvE, base / "esc")
            # Mixed closure: a source from a second (checkout) root is
            # rejected when only the mirror root is legitimate.
            mirror = base / "cmirror"
            (mirror / "odin" / "catalog_view").mkdir(parents=True)
            (mirror / "odin" / "catalog_view" / "view.odin").write_text("package x\n")
            driver = mirror / "x" / "y" / "replay" / "main.odin"
            driver.parent.mkdir(parents=True)
            driver.write_text("package main\n")
            other = base / "checkout" / "odin" / "catalog_view"
            other.mkdir(parents=True)
            (other / "view.odin").write_text("package x\n")
            report = json.dumps({"source_files": [str(driver), str(other / "view.odin")]})
            with self.assertRaises(check.Fail):
                check.validate_replay_closure(report, driver, [mirror], base / "odin-root")


class ProofAudit(unittest.TestCase):
    def test_exact_report_required(self):
        ok = ("axiom audit ok: tests/catalog-view/proofs/Verified.lean "
              "(153 declarations, 118 theorems, only propext/Classical.choice/Quot.sound)")
        self.assertEqual(check.validate_lean_audit(ok, 49), 118)
        for bad in ("", ok + "\n" + ok, ok.replace("Verified", "Other"),
                    ok.replace("118", "48"), ok.replace("153", "100"),
                    ok.replace("Quot.sound", "sorryAx")):
            with self.assertRaises(check.Fail):
                check.validate_lean_audit(bad, 49)

    def test_source_change_after_audit_fails_before_compilation(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(check, "HERE", Path(tmp)):
            proofs = Path(tmp) / "proofs"
            proofs.mkdir()
            target = proofs / "Verified.lean"
            target.write_text("theorem sample : True := by trivial")
            (proofs / "Oracle.lean").write_text("import Verified")
            gate = mock.Mock(evidence=Path(tmp), facts={})

            def mutate(*args, **kwargs):
                target.write_text("theorem replacement : True := by trivial")
                return 0, ("axiom audit ok: tests/catalog-view/proofs/Verified.lean "
                           "(1 declarations, 1 theorems, only propext/Classical.choice/Quot.sound)"), ""

            gate.run.side_effect = mutate
            with self.assertRaisesRegex(check.Fail, "Verified.lean changed"):
                check.stage_lean(gate, Path(tmp) / "cases")
            gate.run.assert_called_once()


class TurnReplay(unittest.TestCase):
    def test_missing_reordered_or_wrong_owner_rejected(self):
        expected = ["CATALOG_TURN 0 0 0 0 0 0 0 0", "CATALOG_TURN 0 1 2 2 0 0 0 0"]
        text = "\n".join(expected)
        self.assertEqual(check.verify_turns(text, expected), 2)
        for bad in (expected[0], "\n".join(reversed(expected)), text.replace("2 2", "2 1")):
            with self.assertRaises(check.Fail):
                check.verify_turns(bad, expected)

    def test_invalid_or_duplicate_waiters_rejected(self):
        trace = {"#meta": {"format":"ITF", "status":"ok", "source":check.TURN_MODEL},
                 "vars":["op", "owner", "queue", "ready"], "states":[]}
        for i in range(41):
            trace["states"].append({"#meta":{"index":i}, "op":_bi(7 if i else 0),
                                    "owner":_bi(0), "queue":[], "ready":[_bi(0)]*3})
        self.assertEqual(len(check.turn_rows(json.dumps(trace), 0)[0]), 41)
        for queue in ([1, 1], [0], [4]):
            trace["states"][-1]["queue"] = [_bi(x) for x in queue]
            with self.assertRaises(check.Fail):
                check.turn_rows(json.dumps(trace), 0)


class WindowWork(unittest.TestCase):
    def test_all_positions_and_cost_bounds_required(self):
        rows = []
        for count in (100, 1_000_000, 2**32-1):
            for pos, slots in enumerate((6, 8, 5 if count % 2 else 6)):
                rows.append(f"CATALOG_WORK {count} {pos} {slots} {slots} {pos+1} {pos+1} 10 28824 32 25")
        text = "\n".join(rows)
        self.assertEqual(len(check.check_window_work(text)), 9)
        for invalid in ("\n".join(rows[:-1]), text+"\n"+rows[-1],
                        text.replace("5 5 3 3", "5 5 3 0"),
                        text.replace("10 28824", "11 28825", 1),
                        text.replace("32 25", "33 25"), text.replace("32 25", "32 nan")):
            with self.assertRaises(check.Fail):
                check.check_window_work(invalid)


class LifecycleDiagnostics(unittest.TestCase):
    def test_catalog_rejects_incomplete_and_unchanged_controls(self):
        import lifecycle_controls as lc
        replay = {f"trace_{name}_sha256": "trace" for name in check.REPLAY_TESTS}
        replay.update(random_traces=check.REPLAY_RANDOM_TRACES,
                      mutation_hidden=True, mutation_nav=True, mutation_pages=True)
        facts = dict(replay=replay, lean_audited=50, production_sources_compiler=["view.odin"],
                     consumer_linked_libraries=["system"], pressure_cases=check.PRESSURE_CASES,
                     native_tests_expected=145)
        for mode in ("none", "speed"):
            facts[f"native_{mode}_tests"] = 145
            for item in ("pixels", "snapshots", "turn_states", "window_work"):
                facts[f"{item}_{mode}"] = 1
        for tag in lc.EDITS:
            for stage in ("clean", "base", "restored", "after"):
                facts[f"lifecycle-{tag}-{stage}"] = dict(sha256="a", errors=[])
            facts[f"lifecycle-{tag}-mutant"] = dict(sha256="b", errors=["expected"])
        check.require_complete_catalog(facts)
        for key in facts:
            with self.subTest(key=key), self.assertRaises(check.Fail):
                check.require_complete_catalog({k: v for k, v in facts.items() if k != key})
        facts["lifecycle-generation-mutant"]["sha256"] = "a"
        with self.assertRaisesRegex(check.Fail, "generation"):
            check.require_complete_catalog(facts)


    def test_require_exact_failed_test_and_ordered_causes(self):
        import lifecycle_controls as lc
        for name, _, _, _, diagnostics in lc.EDITS.values():
            rows = [f"[ERROR] [fixture.odin:1:{lc.origin(name)}()] {msg}" for msg in diagnostics]
            output = "\n".join(["Memory tracking is enabled", *rows,
                               "Finished 1 test in 1ms. The test failed.",
                               " - catalog_view." + name])
            self.assertEqual(lc.check_result(output, name, diagnostics), rows)
            for wrong in (output.replace(name, "different_test"),
                          output.replace(diagnostics[0], "bad allocation"),
                          output.replace(rows[-1], ""), output + "\n" + rows[0],
                          output.replace("1 test", "2 tests")):
                with self.assertRaises(ValueError):
                    lc.check_result(wrong, name, diagnostics)


if __name__ == "__main__":
    unittest.main()
