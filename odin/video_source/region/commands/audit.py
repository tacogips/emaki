"""Validate the bounded command model and replay the complete Rust ITF corpus."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

if __package__:
    from .lifecycle import audit_scenario, audit_transitions, check_controls
else:
    from lifecycle import audit_scenario, audit_transitions, check_controls
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "scripts"))
import raven_home
import fault_controls
import check_modes  # noqa: E402
from mise_versions import quint_version  # noqa: E402
import quint_evaluator  # noqa: E402
import check_jobs  # noqa: E402

DIRECTED = {"skipReuseTest": 16, "sharedTest": 16, "refusalTest": 18, "staleTest": 27,
            "abandonTest": 10, "disposedTest": 11, "pendingLifecycleTest": 18,
            "failedLayerTest": 9, "pendingAbandonTest": 11}
SEEDS = (69374795, 69374796)
OPS = set("init open close show seek dispose replace draw poll current discard command".split())
STATUSES = set("Ok Full Input Busy Phase Pending Stale Owner Duplicate Device Dimensions "
               "Encoding Mapping Current Expired Unavailable GPU_Error".split())


def recorded_replay(argv, log):
    """Record complete replay evidence even when launch or execution fails."""
    argv = [str(value) for value in argv]
    start = time.monotonic()
    with log.open("x", encoding="utf-8") as stream:
        stream.write(json.dumps({"argv": argv, "cwd": os.getcwd(), "timeout": check_jobs.TIMEOUT,
                                 "environment": {key: os.environ.get(key) for key in
                                                 ("PATH", "HOME", "TMPDIR", "TMP", "TEMP")}}) + "\n")
        stream.flush()
        try:
            result = subprocess.run(argv, text=True, capture_output=True, timeout=check_jobs.TIMEOUT)
        except subprocess.TimeoutExpired as exc:
            stream.write(f"stdout={exc.stdout!r}\nstderr={exc.stderr!r}\nexit=timeout duration={time.monotonic()-start:.3f}\n")
            raise ValueError(f"replay timed out; log={log}") from exc
        except OSError as exc:
            stream.write(f"launch error={exc!r}\nexit=launch-failed duration={time.monotonic()-start:.3f}\n")
            raise ValueError(f"replay failed to launch; log={log}") from exc
        stream.write(f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}\nexit={result.returncode} duration={time.monotonic()-start:.3f}\n")
    return result


def unique(pairs):
    value = dict(pairs)
    if len(value) != len(pairs):
        raise ValueError("duplicate ITF field")
    return value


def number(value):
    if type(value) != dict or set(value) != {"#bigint"}:
        raise ValueError("expected ITF bigint")
    text = value["#bigint"]
    if not isinstance(text, str) or str(int(text)) != text:
        raise ValueError("invalid integer")
    return int(text)


def audit_pending_lifecycle(rows):
    # Verify the directed witness itself, independently of aggregate coverage.
    actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
               ("draw",1,2,1), ("draw",1,2,2), ("current",0,0,0),
               ("current",0,0,0), ("command",1,2,0), ("poll",0,0,0),
               ("seek",0,0,0), ("current",0,0,0), ("poll",1,0,0),
               ("dispose",0,0,0), ("poll",0,0,0), ("command",1,3,0),
               ("poll",1,0,0), ("poll",0,0,0), ("close",0,0,0)]
    if len(rows) != len(actions):
        raise ValueError("invalid pending lifecycle length")
    outcomes = ("Ok", "Ok", "Ok", "Ok", "Ok", "Current", "Current", "Ok",
                "Pending", "Ok", "Expired", "Pending", "Ok", "Pending",
                "Ok", "Ok", "Ok", "Ok")
    for index, (row, expected) in enumerate(zip(rows, actions)):
        if (row["op"], *(number(row[key]) for key in ("i", "j", "k"))) != expected:
            raise ValueError(f"invalid pending lifecycle action {index}")
        if type(row["publish"]) is not bool or row["publish"]:
            raise ValueError(f"unexpected pending lifecycle publication {index}")
        if row["status"] != outcomes[index] or row["cleanup"] != "Ok":
            raise ValueError(f"invalid pending lifecycle outcome {index}")
    # Pending operations and changes of display must preserve the original
    # receipts, not merely leave two occupied slots behind.
    for index, slots in ((4, ("a", "b")), (8, ("a", "b")),
                         (11, ("a", "b")), (13, ("a", "b")),
                         (15, ("a",))):
        for name in slots:
            slot = rows[index]["s"][name]
            expected = (2, 1, 1, 1 if name == "a" else 2, 1)
            if tuple(number(slot[key]) for key in ("phase", "gen", "stamp", "route", "cmd")) != expected:
                raise ValueError(f"invalid pending lifecycle receipt {index} {name}")
    for index, phases, stage, retires in ((8,(2,2),2,0), (11,(2,2),2,0),
                                           (13,(2,2),2,0), (15,(2,0),3,1),
                                           (16,(0,0),0,2)):
        state = rows[index]["s"]
        actual = (tuple(number(state[n]["phase"]) for n in ("a", "b")),
                  number(state["x"]), number(state["retires"]))
        if actual != (phases, stage, retires) or number(state["publishes"]) != 0:
            raise ValueError(f"invalid pending lifecycle state {index}")


def audit_failed_layer(rows):
    actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
               ("draw",1,2,1), ("draw",1,6,-2), ("discard",1,0,0),
               ("command",1,5,0), ("discard",0,0,0), ("close",0,0,0)]
    if len(rows) != len(actions):
        raise ValueError("invalid failed layer length")
    for index, (row, expected) in enumerate(zip(rows, actions)):
        if (row["op"], *(number(row[key]) for key in ("i", "j", "k"))) != expected:
            raise ValueError(f"invalid failed layer action {index}")
        if row["publish"] is not False:
            raise ValueError(f"unexpected failed layer publication {index}")
    if (rows[4]["status"], rows[4]["cleanup"]) != ("Encoding", "Phase"):
        raise ValueError("missing failed layer cleanup refusal")
    for index in (3, 5, 6, 7, 8):
        if (rows[index]["status"], rows[index]["cleanup"]) != ("Ok", "Ok"):
            raise ValueError(f"invalid failed layer recovery status {index}")
    # The first ticket must remain the same bound ticket through the failure,
    # cleanup retry, and command abandonment, not merely occupy the same slot.
    for index in (3, 4, 5, 6):
        slot = rows[index]["s"]["a"]
        if tuple(number(slot[key]) for key in ("phase", "gen", "stamp", "route", "cmd")) != (2, 1, 1, 1, 1):
            raise ValueError(f"invalid preserved failed layer ticket {index}")
    for index, phases, stage, retires in ((4,(2,1),1,0), (5,(2,0),1,1),
                                           (6,(2,0),5,1), (7,(0,0),0,2)):
        state = rows[index]["s"]
        actual = (tuple(number(state[n]["phase"]) for n in ("a", "b")),
                  number(state["x"]), number(state["retires"]), number(state["publishes"]))
        if actual != (phases, stage, retires, 0):
            raise ValueError(f"invalid failed layer state {index}")


def audit_pending_abandon(rows):
    actions = [("init",0,0,0), ("open",2,0,0), ("show",0,0,0),
               ("draw",1,2,1), ("draw",1,2,2), ("poll",0,0,0),
               ("discard",0,0,0), ("command",1,5,0), ("discard",1,0,0),
               ("discard",0,0,0), ("close",0,0,0)]
    if len(rows) != len(actions):
        raise ValueError("invalid pending abandon length")
    for index, (row, expected) in enumerate(zip(rows, actions)):
        if (row["op"], *(number(row[key]) for key in ("i", "j", "k"))) != expected:
            raise ValueError(f"invalid pending abandon action {index}")
        status = "Pending" if index == 5 else "Phase" if index == 6 else "Ok"
        if row["status"] != status or row["cleanup"] != "Ok" or row["publish"] is not False:
            raise ValueError(f"invalid pending abandon outcome {index}")
    # Neither a pending poll nor a refused discard may replace a receipt.
    # Abandonment also preserves both identities until each is retired.
    for index, slots in ((4, ("a", "b")), (5, ("a", "b")),
                         (6, ("a", "b")), (7, ("a", "b")), (8, ("a",))):
        for name in slots:
            slot = rows[index]["s"][name]
            expected = (2, 1, 1, 1 if name == "a" else 2, 1)
            if tuple(number(slot[key]) for key in ("phase", "gen", "stamp", "route", "cmd")) != expected:
                raise ValueError(f"invalid pending abandon receipt {index} {name}")
    for index, phases, stage, retires in ((5,(2,2),1,0), (6,(2,2),1,0),
                                           (7,(2,2),5,0), (8,(2,0),5,1),
                                           (9,(0,0),0,2)):
        state = rows[index]["s"]
        actual = (tuple(number(state[n]["phase"]) for n in ("a", "b")),
                  number(state["x"]), number(state["retires"]), number(state["publishes"]))
        if actual != (phases, stage, retires, 0):
            raise ValueError(f"invalid pending abandon state {index}")


def audit_reopen(rows):
    # Compare the two successfully acquired identities across the close. A
    # different slot or generation would not exercise the same reuse hazard.
    before, after = rows[3], rows[18]
    for row in (before, after):
        state = row["s"]
        if (row["op"] != "draw" or row["status"] != "Ok" or
                number(state["a"]["phase"]) != 2 or number(state["a"]["gen"]) != 1 or
                number(state["a"]["stamp"]) != number(state["display"]) or
                number(state["a"]["route"]) != 1):
            raise ValueError("missing same-generation draw on reopen")
    if (number(before["s"]["owner"]) != 1 or number(after["s"]["owner"]) != 2 or
            number(before["s"]["display"]) == number(after["s"]["display"])):
        raise ValueError("missing owner or display change")
    for i, op, status in ((9, "close", "Busy"), (11, "poll", "Ok"),
                          (14, "poll", "GPU_Error"), (15, "close", "Ok"),
                          (16, "open", "Ok"), (19, "current", "Owner"),
                          (20, "current", "Stale"), (21, "current", "Stale"),
                          (23, "replace", "Ok"), (25, "poll", "Ok")):
        row = rows[i]
        if row["op"] != op or row["status"] != status or row["publish"] is not False:
            raise ValueError(f"lost reopen witness at {i}")
    for i in (19, 20, 21):
        row = rows[i]
        if (number(row["i"]) != 0 or number(row["j"]) != i - 17 or
                row["s"] != after["s"]):
            raise ValueError(f"rejected receipt changed live state at {i}")


def corpus(folder):
    names = {f"{name}.0.itf.json": length for name, length in DIRECTED.items()}
    names.update({f"random-{seed}.{i}.itf.json": 41 for seed in SEEDS for i in range(100)})
    if set(names) != {file.name for file in folder.glob("*.itf.json")}:
        raise ValueError("wrong trace inventory")
    ops, statuses, stages, faults, refused = set(), set(), set(), set(), set()
    files = []
    for name, length in names.items():
        file = folder / name
        if file.is_symlink() or not file.is_file():
            raise ValueError(f"invalid trace {name}")
        trace = json.loads(file.read_bytes(), object_pairs_hook=unique)
        rows = trace["states"]
        if name == "pendingLifecycleTest.0.itf.json":
            audit_pending_lifecycle(rows)
        if name == "failedLayerTest.0.itf.json":
            audit_failed_layer(rows)
        if name == "pendingAbandonTest.0.itf.json":
            audit_pending_abandon(rows)
        if (trace["#meta"]["status"] != "ok" or trace["#meta"]["source"] != "commands.qnt" or
                trace["vars"] != ["cleanup", "i", "j", "k", "op", "publish", "s", "status"] or
                len(rows) != length or rows[0]["op"] != "init"):
            raise ValueError(f"invalid envelope {name}")
        audit_scenario(rows, number, name.split(".")[0])
        audit_transitions(rows, number, name)
        check_controls(rows, number, name.split(".")[0])
        if name == "staleTest.0.itf.json":
            audit_reopen(rows)
        for index, row in enumerate(rows):
            if (type(row["#meta"]["index"]) != int or row["#meta"]["index"] != index or
                    set(row) != set(trace["vars"]) | {"#meta"} or (index > 0 and row["op"] == "init")):
                raise ValueError(f"invalid step {name} {index}")
            state = row["s"]
            used = sum(number(state[n]["phase"]) != 0 for n in ("a","b"))
            if (number(state["imports"])-number(state["retires"]) != used or
                    number(state["acquires"]) != number(state["drops"]) or
                    number(state["binds"])-number(state["releases"]) !=
                    sum(number(state[n]["phase"]) == 2 for n in ("a","b"))):
                raise ValueError(f"debt mismatch {name} {index}")
            ops.add(row["op"])
            statuses.add(row["status"])
            if row["op"] == "command":
                stages.add(number(row["j"]))
            if row["op"] == "draw" and row["status"] in ("Dimensions","Device","Encoding"):
                faults.add((row["status"],row["cleanup"]))
            if row["cleanup"] == "Phase":
                refused.add(number(row["j"]))
        if not name.startswith("random-") and (rows[-1]["op"] != "close" or number(rows[-1]["s"]["cap"]) != 0 or used):
            raise ValueError(f"directed trace not drained {name}")
        files.append(str(file))
    if (ops != OPS or statuses != STATUSES or stages != {2,3,4,5} or refused != {3,4,5,6} or
            faults != {(s,c) for s in ("Dimensions","Device","Encoding") for c in ("Ok","Phase")}):
        raise ValueError("missing command transition coverage")
    return files


OWNER_ANCHOR = "if owner == 0 || receipt.owner != owner { return .Owner }"


def check_owner_reuse(root, evidence, trace, run_stage):
    """Make a stale key succeed only after the same slot and generation bind again."""
    tree = evidence / "owner-reuse"
    for part in ("odin/video_source/decisions", "odin/video_source/region/commands",
                 "vendor/raven/quint-odin"):
        shutil.copytree(root / part, tree / part)
    source = tree / "odin/video_source/decisions/decisions.odin"
    clean = source.read_bytes()
    anchor = OWNER_ANCHOR.encode()
    if clean.count(anchor) != 1:
        raise ValueError("missing unique receipt owner check")
    bug = (b"if receipt.owner != owner && receipt.slot < u32(len(slots)) && "
           b"slots[receipt.slot].generation == receipt.generation && "
           b"slots[receipt.slot].phase == .Bound {return .Ok}\n\t")
    try:
        for phase in ("original", "mutated", "restored"):
            source.write_bytes(clean.replace(anchor, bug + anchor) if phase == "mutated" else clean)
            if phase != "mutated" and source.read_bytes() != clean:
                raise ValueError("receipt gate restoration failed")
            for mode in check_modes.modes():
                exe = tree / f"{phase}-{mode}"
                stage = "owner-" + exe.name
                run_stage(evidence, stage, [["odin", "build", "odin/video_source/region/commands",
                          "-vet", "-strict-style", "-warnings-as-errors", "-o:" + mode,
                          "-out:" + str(exe)]], cwd=tree)
                result = recorded_replay([exe, trace], evidence / (stage + "-replay.log"))
                expected = (0, "Replayed 1 traces (commands) leaks=0 bad_frees=0\n", "")
                if phase == "mutated":
                    expected = (1, "", (
                        f"{trace} step 18 action draw kind ACTION_REJECTED\n"
                        "  trace: source=commands.qnt state_index=18\n"
                        '  action: Action{op = "draw", i = 1, j = 2, k = 1}\n'
                        "  detail: implementation rejected an action the model allows\n"
                        f"  replay: {exe} {trace}\n"))
                if (result.returncode, result.stdout, result.stderr) != expected:
                    raise ValueError(f"unexpected owner reuse result {stage}: {result!r}")
    finally:
        source.write_bytes(clean)


def verify(evidence, run_stage, audit_quint_output, enabled=True):
    root = Path(__file__).resolve().parents[4]
    package = Path(__file__).resolve().parent
    work = evidence / "command-traces"
    work.mkdir()
    model = "commands.qnt"
    shutil.copyfile(package / model, work / model)
    quint_home = quint_evaluator.stage(quint_evaluator.pinned_quint(root), os.environ, evidence / "quint-home")
    quint_env = dict(os.environ, QUINT_HOME=str(quint_home))
    commands = [["quint","--version"], [str(raven_home.raven()),"quint","check",model],
                ["quint","typecheck",model]]
    for name in DIRECTED:
        commands.append(["quint","test",model,"--backend=rust",f"--match=^{name}$",
                         "--max-samples=1",f"--seed={SEEDS[0]}","--out-itf="+name+".{seq}.itf.json"])
    for seed in SEEDS:
        commands.append(["quint","run",model,"--backend=rust","--init=init","--step=step","--invariant=safe",
                         "--max-samples=100","--n-traces=100","--max-steps=40",f"--seed={seed}",
                         f"--out-itf=random-{seed}.{{seq}}.itf.json"])
    results = []
    run_stage(evidence,"commands-quint",commands,env=quint_env,cwd=work,results=results)
    if (len(results) != len(commands) or results[0][0].strip() != quint_version()
            or results[0][1:] != ("", 0)):
        raise ValueError("incomplete commands verdict or incorrect Quint version")
    if results[1:3] != [("", "", 0)] * 2:
        raise ValueError("unexpected Raven check or Quint typecheck diagnostic")
    for name,(out,err,code) in zip([*DIRECTED,None,None],results[3:],strict=True):
        if err:
            raise ValueError(f"unexpected Quint stderr {err}")
        audit_quint_output(out,code,name)
    paths = corpus(work)
    builds = []
    for mode in check_modes.modes():
        exe = evidence / ("commands-"+mode)
        flags = ["-debug"] if mode == "none" else []
        builds.extend([["odin","build",str(package),"-vet","-strict-style","-warnings-as-errors",
                        "-o:"+mode,*flags,"-out:"+str(exe)], [str(exe),*paths]])
    results = []
    run_stage(evidence,"commands-replay",builds,results=results)
    if results != [("","",0),(f"Replayed {len(paths)} traces (commands) leaks=0 bad_frees=0\n","",0)]*len(check_modes.modes()):
        raise ValueError("invalid shared command replay")
    if enabled:
        check_owner_reuse(root, evidence, work / "staleTest.0.itf.json", run_stage)
    # First successful reverse-order poll must leave the sibling's command
    # terminal and available. Alter the expectation, never the model input.
    data = json.loads((work / "sharedTest.0.itf.json").read_bytes())
    row = data["states"][13]
    if (row["op"], number(row["i"]), number(row["s"]["x"]), number(row["s"]["releases"])) != ("poll",1,3,1):
        raise ValueError("missing shared reverse retirement witness")
    row["s"]["x"]["#bigint"] = "0"
    damaged = evidence / "lost-sibling.itf.json"
    damaged.write_text(json.dumps(data))
    for mode in check_modes.modes():
        exe = evidence / ("commands-"+mode)
        result = recorded_replay([exe, damaged], evidence / ("lost-sibling-" + mode + ".log"))
        expected = (f"{damaged} step 13 action poll kind STATE_MISMATCH\n"
                    "  trace: source=commands.qnt state_index=13\n"
                    '  action: Action{op = "poll", i = 1, j = 0, k = 0}\n'
                    "  detail: implementation state differs from the model\n"
                    "  field stages[0]: expected 0 actual 3\n"
                    f"  replay: {exe} {damaged}\n")
        if result.returncode != 1 or result.stdout or result.stderr != expected:
            raise ValueError(f"unexpected lost-sibling result {mode}")


if __name__ == "__main__":
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from check import audit_quint_output, run_stage

    checkout = Path(__file__).resolve().parents[4]
    sys.path.insert(0, str(checkout / "scripts"))
    import raven_home
    destination = Path(sys.argv[1])
    if not destination.is_absolute() or not destination.parent.resolve(strict=True).is_relative_to(raven_home.output_dir(checkout)):
        raise ValueError("expected evidence path under the Raven output directory")
    destination.mkdir(mode=0o700)
    enabled = fault_controls.wanted("verify:video-region", [
        ("owner-reuse", "odin/video_source/decisions/decisions.odin", OWNER_ANCHOR),
    ], checkout)
    verify(destination, run_stage, audit_quint_output, enabled)
    detail = "owner reuse and lost sibling controls" if enabled else "lost sibling control"
    print(f"PASS {len(DIRECTED)} directed and 200 random command traces, builds={','.join(check_modes.modes())}, {detail}")
