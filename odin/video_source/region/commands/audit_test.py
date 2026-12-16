import copy
import unittest

from audit import audit_pending_lifecycle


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


if __name__ == "__main__":
    unittest.main()
