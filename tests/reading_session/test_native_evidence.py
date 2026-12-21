import unittest

from native_evidence import SCENARIOS, audit_app, audit_native, audit_presentations, audit_session

RESIZE_POINT = "SERVICE_POINT resize owned=true invisible=true keys=1 credits=1 changed=true refreshed=true refresh_credits=1"
CLOSE_POINT = "SERVICE_POINT close owned=true invisible=true keys=1 credits=1 sent=true"


def credit(i, seq, close, path="Drawable", eligible="true", focus="false"):
    return (f"CREDIT {i} {str(close).lower()} 2 2 7 9 9 9 {seq} {seq} {seq} {seq} "
            f"0 true true true {eligible} false true {focus} {path}")


def summary(n, count, reason="Requested", focus="false", eligible=None, inert="true",
            services=3, forbidden=0, path="Drawable"):
    eligible = eligible or str(count > 0).lower()
    return (f"SESSION focus={focus} eligible={eligible} inert={inert} services={services} "
            f"forbidden={forbidden} path={path} submitted={n} finished={n} completed={n} "
            f"failed=0 settled=true credits={count} close={reason} hooks=1")


def fixture():
    lines = []
    for name, count in SCENARIOS.items():
        lines.append("scenario " + name)
        early = name == "early-close"
        for i in range(count):
            seq = 2 * i + 1
            close = i == count - 1 and not early and name != "handler-error"
            lines.append(credit(i, seq, close))
        n = max(0, 2 * count - 1)
        lines.append(summary(n, count, "Native_Closed" if early else "Requested"))
        if name == "resize":
            lines.append(RESIZE_POINT)
        if name == "handler-error":
            lines.append("LATCH cause=Handler site=handler_error")
        elif name == "timeout":
            lines.append("LATCH cause=Timeout site=service_timeout")
        elif early:
            lines.append(CLOSE_POINT)
            lines.append("LATCH cause=Interrupted site=close_native")
    return lines


class PresentationEvidence(unittest.TestCase):
    def test_two_chapters(self):
        first = credit(0, 1, False).replace(" 2 2 7 9 9 9 ", " 1 1 1 3 3 3 ")
        second = credit(1, 3, True).replace(" 2 2 7 9 9 9 ", " 2 2 2 4 4 4 ")
        end = summary(3, 2)
        self.assertEqual(audit_presentations([first, second, end], 2), 3)
        for lines in ([first, end], [first, first, end],
                      [first, second, end.replace("focus=false", "focus=true")],
                      [first, second, end.replace("completed=3", "completed=2")],
                      [first, second, end.replace("eligible=true", "eligible=false")],
                      [first, second, end.replace("path=Drawable", "path=Unselected")],
                      [first, second.replace("Drawable", "Offscreen"), end],
                      [first, second, "FOCUS_LOST", end], [first, second, end, "LATCH cause=Timeout"]):
            with self.assertRaises(ValueError):
                audit_presentations(lines, 2)

    def test_offscreen_is_a_real_distinct_target(self):
        first = credit(0, 1, True, "Offscreen")
        audit_presentations([first, summary(1, 1, path="Offscreen")], 1)


class NativeEvidence(unittest.TestCase):
    def test_launcher_exit_alone_is_insufficient(self):
        diagnostic = "2026-12-18 01:33:25.814 EmakiReader[53058:20908873] Metal API Validation Enabled\n"
        terminal = "native driver: all scenarios passed"
        lines = fixture()
        ok = "\n".join(lines + [terminal])
        audit_app(ok, diagnostic)
        for bad in ("", "\n".join(lines), ok + "\npanic", ok + "\n" + terminal,
                    "FAIL assertion\n" + ok, terminal, ok.replace("CREDIT 0", "CREDIT 1")):
            with self.assertRaises(ValueError):
                audit_app(bad, diagnostic)
        for err in ("", diagnostic * 2, diagnostic + "error\n"):
            with self.assertRaises(ValueError):
                audit_app(ok, err)

    def test_pin_control_requires_a_complete_presentation_and_refusal(self):
        diagnostic = "2026-12-18 01:33:25.814 EmakiReader[53058:20908873] Metal API Validation Enabled\n"
        lines = fixture()
        lines = lines[:lines.index("scenario empty-second-window")] + [
            "PASS unsafe painter refusal", "PASS completed main before quarantine",
            "PASS quarantined destroy refused", "PASS quarantined retry refused",
            "PASS quarantine remains pinned", "native driver: quarantine verified"]
        audit_app("\n".join(lines), diagnostic, True)
        for i in range(len(lines)):
            with self.subTest(i=i), self.assertRaises(ValueError):
                audit_app("\n".join(lines[:i] + lines[i+1:]), diagnostic, True)

    def test_latch_must_match_the_actual_scenario(self):
        log = "\n".join(fixture())
        for line in fixture():
            if line.startswith("LATCH"):
                for replacement in ("", line + "\n" + line, "LATCH cause=Interrupted site=focus_loss"):
                    with self.subTest(line=line, replacement=replacement), self.assertRaises(ValueError):
                        audit_native(log.replace(line, replacement))
        with self.assertRaisesRegex(ValueError, "unexpected FOCUS_LOST"):
            audit_native(log + "\nFOCUS_LOST app_active=false key=false responder=true")
        with self.assertRaises(ValueError):
            audit_native("scenario main\nLATCH cause=Timeout site=service_timeout\n" +
                         log.split("\n", 1)[1])

    def test_complete(self):
        audit_native("\n".join(fixture()))

    def test_all_credit_fields_are_checked(self):
        lines = fixture()
        fields = lines[1].split()
        for i, original in enumerate(fields):
            changed = fields.copy()
            changed[i] = {"true": "false", "false": "true"}.get(original, "0" if original != "0" else "1")
            with self.subTest(field=i), self.assertRaises(ValueError):
                audit_native("\n".join(lines[:1] + [" ".join(changed)] + lines[2:]))

    def test_deadline_cannot_be_hidden_by_success(self):
        line = "DEADLINE key=false responder=true stale=false dirty=false deferred=false"
        log = "\n".join(fixture())
        audit_native(log.replace("scenario timeout", "scenario timeout\n" + line))
        with self.assertRaisesRegex(ValueError, "main: unexpected DEADLINE key=false"):
            audit_native(log.replace("scenario main", "scenario main\n" + line))

    def test_missing_repeated_or_unsettled(self):
        lines = fixture()
        for bad in (lines[:-1], lines + lines, [lines[1]] + lines, lines[:2] + lines[3:],
                    lines[:2] + [lines[1].replace("CREDIT 0", "CREDIT 1")] + lines[3:]):
            with self.assertRaises(ValueError):
                audit_native("\n".join(bad))
        for old, new in (("hooks=1", "hooks=2"), ("failed=0", "failed=1"),
                         ("focus=false", "focus=true"), ("inert=true", "inert=false"),
                         ("forbidden=0", "forbidden=1"), ("services=3", "services=0"),
                         ("path=Drawable", "path=Unselected"), ("eligible=true", "eligible=false"),
                         ("submitted=7", "submitted=8"),
                         ("Native_Closed", "Requested"), ("settled=true", "settled=false")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                audit_native("\n".join(lines).replace(old, new, 1))

    def test_service_points_are_required_and_exact(self):
        log = "\n".join(fixture())
        for point in (RESIZE_POINT, CLOSE_POINT):
            for replacement in ("", point + "\n" + point,
                                point.replace("invisible=true", "invisible=false"),
                                point.replace("owned=true", "owned=false"),
                                point.replace("keys=1", "keys=2"),
                                point.replace("credits=1", "credits=2")):
                with self.subTest(point=point, replacement=replacement), self.assertRaises(ValueError):
                    audit_native(log.replace(point, replacement))
        for replacement in (RESIZE_POINT.replace("refresh_credits=1", "refresh_credits=2"),
                            RESIZE_POINT.replace("changed=true", "changed=false"),
                            CLOSE_POINT.replace("resize", "close")):
            with self.assertRaises(ValueError):
                audit_native(log.replace(RESIZE_POINT, replacement))
        # An action in the wrong scenario is rejected.
        with self.assertRaises(ValueError):
            audit_native(log.replace("scenario main", "scenario main\n" + RESIZE_POINT))

    def test_inactive_gpu_completion_only_valid_for_timeout(self):
        timeout = summary(3, 0, eligible="false", services=1, path="Unselected")
        audit_session("timeout", [timeout])
        with self.assertRaises(ValueError):
            audit_session("timeout", [timeout.replace("services=1", "services=0")])
        with self.assertRaises(ValueError):
            audit_session("main", [timeout])

    def test_eligibility_is_not_actual_focus(self):
        # Eligible and credited, but focus was ever observed: rejected.
        with self.assertRaisesRegex(ValueError, "actual focus"):
            audit_session("empty-second-window", [credit(0, 1, True), summary(1, 1, focus="true")])
        # Focus on one credit record alone is also rejected.
        with self.assertRaisesRegex(ValueError, "actual focus"):
            audit_session("empty-second-window", [credit(0, 1, True, focus="true"), summary(1, 1)])
        # Credit without eligibility is rejected.
        with self.assertRaisesRegex(ValueError, "ineligible"):
            audit_session("empty-second-window", [credit(0, 1, True, eligible="false"), summary(1, 1)])


if __name__ == "__main__":
    unittest.main()
