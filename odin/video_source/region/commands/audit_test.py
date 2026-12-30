import copy
import json
import subprocess
import unittest
from pathlib import Path
from unittest.mock import mock_open, patch

from lifecycle import expected_outcome, transition
from audit import audit_failed_layer, audit_pending_abandon, audit_pending_lifecycle, audit_reopen, recorded_replay


def bigint(value):
    return {"#bigint": str(value)}


class OutcomeAuditTest(unittest.TestCase):
    def test_receipt_precedence_and_cleanup_refusal(self):
        state = dict.fromkeys(("acquires", "drops", "imports", "retires", "binds",
                               "releases", "publishes", "owner", "cap", "serial",
                               "display", "x", "y"), 0)
        state.update(cap=2, display=1, a=(1, 1, 1, 1, 0), b=(0,)*5,
                     disposed=False)
        cases = [(("poll", 0, 2, 0), "Owner"),
                 (("poll", 0, 1, 0), "Stale"),
                 (("poll", 0, 0, 0), "Phase"),
                 (("current", 0, 0, 0), "Phase")]
        for action, status in cases:
            with self.subTest(action=action):
                self.assertEqual(expected_outcome(state, action), (status, "Ok"))
                with self.assertRaisesRegex(ValueError, "outcome expected"):
                    transition(state, action, "Ok", "Ok", False)
        action = ("draw", 1, 6, -2)
        self.assertEqual(expected_outcome(state, action), ("Encoding", "Phase"))
        after = transition(state, action, "Encoding", "Phase", False)
        self.assertEqual(after["a"], state["a"])
        self.assertEqual(after["b"], (1, 1, 1, 2, 0))
        self.assertEqual((after["imports"], after["retires"]), (1, 0))
        with self.assertRaisesRegex(ValueError, "outcome expected"):
            transition(state, action, "Encoding", "Ok", False)

    def test_precedence_and_forged_outcome(self):
        state = dict.fromkeys(("acquires", "drops", "imports", "retires", "binds",
                               "releases", "publishes", "owner", "cap", "serial",
                               "display", "x", "y"), 0)
        state.update(cap=1, display=1, a=(2, 1, 1, 1, 1), b=(0,)*5, disposed=False, x=1)
        self.assertEqual(expected_outcome(state, ("draw", 1, 0, 1)), ("Input", "Ok"))
        self.assertEqual(expected_outcome(state, ("draw", 1, 2, 1)), ("Full", "Ok"))
        self.assertEqual(expected_outcome(state, ("poll", 0, 0, 0)), ("Pending", "Ok"))
        with self.assertRaisesRegex(ValueError, "outcome expected"):
            transition(state, ("poll", 0, 0, 0), "Ok", "Ok", False)
        with self.assertRaisesRegex(ValueError, "outcome expected"):
            transition(state, ("draw", 1, 2, 1), "Input", "Ok", False)


class ReplayEvidenceTest(unittest.TestCase):
    def test_records_outcomes_and_failures(self):
        cases = [(subprocess.CompletedProcess(["runner"], 0, "out", "err"), "exit=0", False),
                 (subprocess.CompletedProcess(["runner"], 1, "out", "err"), "exit=1", False),
                 (subprocess.TimeoutExpired(["runner"], 90, output=b"partial", stderr=b"diagnostic"), "exit=timeout", True),
                 (OSError("unavailable"), "exit=launch-failed", True)]
        for outcome, marker, fails in cases:
            with self.subTest(marker=marker):
                opened = mock_open()
                with patch("pathlib.Path.open", opened), patch("audit.subprocess.run") as run:
                    if fails:
                        run.side_effect = outcome
                        with self.assertRaises(ValueError):
                            recorded_replay(["runner", "trace"], Path("evidence.log"))
                    else:
                        run.return_value = outcome
                        self.assertIs(recorded_replay(["runner", "trace"], Path("evidence.log")), outcome)
                content = "".join(call.args[0] for call in opened.return_value.write.call_args_list)
                self.assertIn('"argv": ["runner", "trace"]', content)
                header = json.loads(content.splitlines()[0])
                self.assertGreaterEqual(header["timeout"], 1800)
                self.assertEqual(header["timeout"], run.call_args.kwargs["timeout"])
                self.assertIn('"environment":', content)
                self.assertIn(marker, content)
                self.assertIn("duration=", content)
                opened.assert_called_once_with("x", encoding="utf-8")
                if isinstance(outcome, subprocess.CompletedProcess):
                    self.assertIn("stdout:\nout\nstderr:\nerr\n", content)
                if isinstance(outcome, subprocess.TimeoutExpired):
                    self.assertIn("partial", content)
                    self.assertIn("diagnostic", content)

    def test_existing_log_rejects_replay_before_launch(self):
        with patch("pathlib.Path.open", side_effect=FileExistsError), \
                patch("audit.subprocess.run") as run:
            with self.assertRaises(FileExistsError):
                recorded_replay(["runner", "trace"], Path("evidence.log"))
        run.assert_not_called()


def witness():
    actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
               ("draw",1,2,1), ("draw",1,2,2), ("current",0,0,0),
               ("current",0,0,0), ("command",1,2,0), ("poll",0,0,0),
               ("seek",0,0,0), ("current",0,0,0), ("poll",1,0,0),
               ("dispose",0,0,0), ("poll",0,0,0), ("command",1,3,0),
               ("poll",1,0,0), ("poll",0,0,0), ("close",0,0,0)]
    rows = [{"op": op, "i": bigint(i), "j": bigint(j), "k": bigint(k),
             "publish": False, "status": "Ok", "cleanup": "Ok", "s": {}} for op,i,j,k in actions]
    for index, status in ((5,"Current"),(6,"Current"),(8,"Pending"),
                          (10,"Expired"),(11,"Pending"),(13,"Pending")):
        rows[index]["status"] = status
    for index, phases, stage, retires in ((8,(2,2),2,0),(11,(2,2),2,0),
                                           (13,(2,2),2,0),(15,(2,0),3,1),
                                           (16,(0,0),0,2)):
        rows[index]["s"] = {"a": {"phase": bigint(phases[0])},
                            "b": {"phase": bigint(phases[1])}, "x": bigint(stage),
                            "retires": bigint(retires), "publishes": bigint(0)}
    rows[4]["s"] = {"a": {}, "b": {}}
    for index, slots in ((4, ("a", "b")), (8, ("a", "b")),
                         (11, ("a", "b")), (13, ("a", "b")), (15, ("a",))):
        for name in slots:
            rows[index]["s"][name].update({key: bigint(value) for key, value in
                (("phase", 2), ("gen", 1), ("stamp", 1),
                 ("route", 1 if name == "a" else 2), ("cmd", 1))})
    return rows


class ReopenAuditTest(unittest.TestCase):
    def test_reopen_rejects_changed_receipts_and_outcomes(self):
        rows = [{"op": "other", "status": "Ok", "publish": False,
                 "i": bigint(0), "j": bigint(0), "s": {}} for _ in range(27)]
        for index, owner, display in ((3, 1, 1), (18, 2, 2)):
            rows[index].update(op="draw", s={"owner": bigint(owner), "display": bigint(display),
                "a": {"phase": bigint(2), "gen": bigint(1),
                      "stamp": bigint(display), "route": bigint(1)}})
        for index, op, status in ((9, "close", "Busy"), (11, "poll", "Ok"),
                (14, "poll", "GPU_Error"), (15, "close", "Ok"),
                (16, "open", "Ok"), (19, "current", "Owner"),
                (20, "current", "Stale"), (21, "current", "Stale"),
                (23, "replace", "Ok"), (25, "poll", "Ok")):
            rows[index].update(op=op, status=status)
        for index in (19, 20, 21):
            rows[index].update(j=bigint(index - 17), s=copy.deepcopy(rows[18]["s"]))
        audit_reopen(rows)
        for index in (19, 20, 21):
            for field in ("owner", "display", "a"):
                with self.subTest(index=index, field=field):
                    damaged = copy.deepcopy(rows)
                    damaged[index]["s"][field] = bigint(99)
                    with self.assertRaises(ValueError):
                        audit_reopen(damaged)
            for field, value in (("status", "Ok"), ("publish", True), ("j", bigint(99))):
                with self.subTest(index=index, field=field):
                    damaged = copy.deepcopy(rows)
                    damaged[index][field] = value
                    with self.assertRaises(ValueError):
                        audit_reopen(damaged)
        for index, field, value in ((3, "gen", 2), (18, "gen", 2),
                                    (3, "stamp", 2), (18, "route", 2)):
            with self.subTest(index=index, field=field):
                damaged = copy.deepcopy(rows)
                damaged[index]["s"]["a"][field] = bigint(value)
                with self.assertRaises(ValueError):
                    audit_reopen(damaged)


class PendingLifecycleAuditTest(unittest.TestCase):
    def test_witness_and_mutations(self):
        original = witness()
        audit_pending_lifecycle(original)
        for index, row in enumerate(original):
            for field, value in (("status", "Phase"), ("cleanup", "Phase")):
                with self.subTest(index=index, field=field):
                    rows = copy.deepcopy(original)
                    rows[index][field] = value
                    with self.assertRaises(ValueError):
                        audit_pending_lifecycle(rows)
        changes = [(11, ("i",), bigint(0)), (13, ("status",), "Ok"),
                   (15, ("s", "a", "phase"), bigint(0)),
                   (15, ("s", "x"), bigint(0)),
                   (16, ("s", "retires"), bigint(1)),
                   (16, ("publish",), True), (16, ("s", "publishes"), bigint(1)),
                   (8, ("s", "a", "gen"), bigint(2)),
                   (11, ("s", "b", "stamp"), bigint(2)),
                   (13, ("s", "b", "route"), bigint(1)),
                   (15, ("s", "a", "cmd"), bigint(2))]
        for index, path, value in changes:
            with self.subTest(index=index, path=path):
                rows = copy.deepcopy(original)
                target = rows[index]
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
                with self.assertRaises(ValueError):
                    audit_pending_lifecycle(rows)


class FailedLayerAuditTest(unittest.TestCase):
    def test_witness_and_mutations(self):
        actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
                   ("draw",1,2,1), ("draw",1,6,-2), ("discard",1,0,0),
                   ("command",1,5,0), ("discard",0,0,0), ("close",0,0,0)]
        rows = [{"op": op, "i": bigint(i), "j": bigint(j), "k": bigint(k),
                 "publish": False, "status": "Ok", "cleanup": "Ok", "s": {}}
                for op,i,j,k in actions]
        rows[4]["status"], rows[4]["cleanup"] = "Encoding", "Phase"
        for index, phases, stage, retires in ((4,(2,1),1,0), (5,(2,0),1,1),
                                               (6,(2,0),5,1), (7,(0,0),0,2)):
            rows[index]["s"] = {"a": {"phase": bigint(phases[0])},
                                "b": {"phase": bigint(phases[1])}, "x": bigint(stage),
                                "retires": bigint(retires), "publishes": bigint(0)}
        rows[3]["s"] = {"a": {}}
        for index in (3, 4, 5, 6):
            rows[index]["s"]["a"].update({key: bigint(value) for key, value in
                (("phase", 2), ("gen", 1), ("stamp", 1), ("route", 1), ("cmd", 1))})
        audit_failed_layer(rows)
        changes = [(4, ("cleanup",), "Ok"), (4, ("status",), "Ok"),
                   (5, ("s", "a", "phase"), bigint(0)),
                   (6, ("s", "x"), bigint(0)), (7, ("s", "retires"), bigint(1)),
                   (7, ("publish",), True), (5, ("status",), "Phase"),
                   (6, ("cleanup",), "Phase"), (5, ("s", "a", "gen"), bigint(2)),
                   (6, ("s", "a", "cmd"), bigint(2))]
        for index, path, value in changes:
            with self.subTest(index=index, path=path):
                damaged = copy.deepcopy(rows)
                target = damaged[index]
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
                with self.assertRaises(ValueError):
                    audit_failed_layer(damaged)


class PendingAbandonAuditTest(unittest.TestCase):
    def test_witness_and_mutations(self):
        actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
                   ("draw",1,2,1), ("draw",1,2,2), ("poll",0,0,0),
                   ("discard",0,0,0), ("command",1,5,0), ("discard",1,0,0),
                   ("discard",0,0,0), ("close",0,0,0)]
        rows = [{"op": op, "i": bigint(i), "j": bigint(j), "k": bigint(k),
                 "publish": False, "status": "Ok", "cleanup": "Ok", "s": {}}
                for op,i,j,k in actions]
        rows[5]["status"], rows[6]["status"] = "Pending", "Phase"
        for index, phases, stage, retires in ((5,(2,2),1,0), (6,(2,2),1,0),
                                               (7,(2,2),5,0), (8,(2,0),5,1),
                                               (9,(0,0),0,2)):
            rows[index]["s"] = {"a": {"phase": bigint(phases[0])},
                                "b": {"phase": bigint(phases[1])}, "x": bigint(stage),
                                "retires": bigint(retires), "publishes": bigint(0)}
        rows[4]["s"] = {"a": {}, "b": {}}
        for index, slots in ((4, ("a", "b")), (5, ("a", "b")),
                             (6, ("a", "b")), (7, ("a", "b")), (8, ("a",))):
            for name in slots:
                rows[index]["s"][name].update({key: bigint(value) for key, value in
                    (("phase", 2), ("gen", 1), ("stamp", 1),
                     ("route", 1 if name == "a" else 2), ("cmd", 1))})
        audit_pending_abandon(rows)
        for index, path, value in ((5,("status",),"Ok"), (6,("status",),"Ok"),
                                   (7,("s","x"),bigint(0)), (8,("s","a","phase"),bigint(0)),
                                   (9,("s","retires"),bigint(1)), (9,("publish",),True),
                                   (5,("s","a","gen"),bigint(2)),
                                   (6,("s","b","stamp"),bigint(2)),
                                   (7,("s","b","route"),bigint(1)),
                                   (8,("s","a","cmd"),bigint(2))):
            damaged = copy.deepcopy(rows)
            target = damaged[index]
            for key in path[:-1]:
                target = target[key]
            target[path[-1]] = value
            with self.subTest(index=index, path=path), self.assertRaises(ValueError):
                audit_pending_abandon(damaged)


if __name__ == "__main__":
    unittest.main()
