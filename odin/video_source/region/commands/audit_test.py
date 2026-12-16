import copy
import unittest

from audit import audit_failed_layer, audit_pending_abandon, audit_pending_lifecycle


def bigint(value):
    return {"#bigint": str(value)}


def witness():
    actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
               ("draw",1,2,1), ("draw",1,2,2), ("current",0,0,0),
               ("current",0,0,0), ("command",1,2,0), ("poll",0,0,0),
               ("seek",0,0,0), ("current",0,0,0), ("poll",1,0,0),
               ("dispose",0,0,0), ("poll",0,0,0), ("command",1,3,0),
               ("poll",1,0,0), ("poll",0,0,0), ("close",0,0,0)]
    rows = [{"op": op, "i": bigint(i), "j": bigint(j), "k": bigint(k),
             "publish": False, "status": "Ok", "s": {}} for op,i,j,k in actions]
    for index, status in ((5,"Current"),(6,"Current"),(8,"Pending"),
                          (10,"Expired"),(11,"Pending"),(13,"Pending")):
        rows[index]["status"] = status
    for index, phases, stage, retires in ((8,(2,2),2,0),(11,(2,2),2,0),
                                           (13,(2,2),2,0),(15,(2,0),3,1),
                                           (16,(0,0),0,2)):
        rows[index]["s"] = {"a": {"phase": bigint(phases[0])},
                            "b": {"phase": bigint(phases[1])}, "x": bigint(stage),
                            "retires": bigint(retires), "publishes": bigint(0)}
    return rows


class PendingLifecycleAuditTest(unittest.TestCase):
    def test_witness_and_mutations(self):
        original = witness()
        audit_pending_lifecycle(original)
        changes = [(11, ("i",), bigint(0)), (13, ("status",), "Ok"),
                   (15, ("s", "a", "phase"), bigint(0)),
                   (15, ("s", "x"), bigint(0)),
                   (16, ("s", "retires"), bigint(1)),
                   (16, ("publish",), True), (16, ("s", "publishes"), bigint(1))]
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
