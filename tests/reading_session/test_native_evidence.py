import unittest

from native_evidence import SCENARIOS, audit_app, audit_native, audit_presentations, audit_session


def fixture():
    lines = []
    for name, count in SCENARIOS.items():
        lines.append("scenario " + name)
        early = name == "early-close"
        count = 2 if early else count
        for i in range(count):
            seq = 2 * i + 1
            close = i == count - 1 and not early and name != "handler-error"
            lines.append(f"CREDIT {i} {str(close).lower()} 2 2 7 9 9 9 {seq} {seq} {seq} {seq} "
                         "0 true true true true false true")
        n = max(0, 2 * count - 1)
        reason = "Native_Closed" if early else "Requested"
        lines.append(f"SESSION focus=true submitted={n} finished={n} completed={n} failed=0 "
                     f"settled=true credits={count} close={reason} hooks=1")
        if name == "handler-error":
            lines.append("LATCH cause=Handler site=handler_error")
        elif name == "timeout":
            lines.append("LATCH cause=Timeout site=service_timeout")
        elif early:
            lines.append("LATCH cause=Interrupted site=close_native")
    return lines


class PresentationEvidence(unittest.TestCase):
    def test_two_chapters(self):
        first = "CREDIT 0 false 1 1 1 3 3 3 1 1 1 1 0 true true true true false true"
        second = "CREDIT 1 true 2 2 2 4 4 4 3 3 3 3 0 true true true true false true"
        end = "SESSION focus=true submitted=3 finished=3 completed=3 failed=0 settled=true credits=2 close=Requested hooks=1"
        self.assertEqual(audit_presentations([first, second, end], 2), 3)
        for lines in ([first, end], [first, first, end], [first, second, end.replace("focus=true", "focus=false")],
                      [first, second, end.replace("completed=3", "completed=2")],
                      [first, second, "FOCUS_LOST", end], [first, second, end, "LATCH cause=Timeout"]):
            with self.assertRaises(ValueError):
                audit_presentations(lines, 2)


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
                         ("focus=true", "focus=false"), ("submitted=7", "submitted=8"),
                         ("Native_Closed", "Requested"), ("settled=true", "settled=false")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                audit_native("\n".join(lines).replace(old, new, 1))

    def test_inactive_gpu_completion_only_valid_for_timeout(self):
        summary = "SESSION focus=false submitted=3 finished=3 completed=3 failed=0 settled=true credits=0 close=Requested hooks=1"
        audit_session("timeout", [summary])
        with self.assertRaises(ValueError):
            audit_session("main", [summary])
