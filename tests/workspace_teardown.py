"""Exercise close during a confirmed drag on both sides of Metal submission."""
from pathlib import Path
import re
import time
import sys

import workspace_silent as silent

REQUIRED = ("Init", "Service", "Draw", "Close")


def accepted(mode, stdout, stderr):
    line = re.fullmatch(
        rb"WORKSPACE_TEARDOWN_OK (commit|discard|early) seq=([1-9][0-9]*) "
        rb"submitted=([1-9][0-9]*) finished=([1-9][0-9]*) failed=0 "
        rb"steps=10 cancels=1 retired=1 checks=2 released=5\n", stdout)
    if not line or line[1] != mode.encode():
        return False
    seq, submitted, finished = line.groups()[1:]
    if any(len(n) > 10 or int(n) > 0xffffffff for n in (seq, submitted, finished)):
        return False
    if submitted != finished or int(seq) != int(submitted) + (mode == "discard"):
        return False
    # The marker is only a summary. Require independent observations from
    # the encode, disposition, retirement, per-pane callbacks and run return.
    rows = stderr.splitlines()
    if len(rows) != 33 + (mode == "early") or not re.fullmatch(
            rb".*teardown\[\d+:\d+\] Metal API Validation Enabled", rows[0]):
        return False
    waiting = re.fullmatch(rb"WORKSPACE_OBS waiting seq=([1-9]\d*) frames=([1-9]\d*) isolated=true", rows[1])
    if not waiting or int(waiting[1]) >= int(seq):
        return False
    if rows[2] != b"WORKSPACE_OBS retry seq=%s frames=%d wakes=1 published=true" % (
            waiting[1], int(waiting[2]) + 1):
        return False
    held = re.fullmatch(rb"WORKSPACE_OBS held id=(\d{1,20}) key=([1-9]\d{0,19}) token=([1-9]\d{0,19}) interval=([1-9]\d{0,19})", rows[3])
    if not held or any(int(v) >= 2**64 for v in held.groups()):
        return False
    identity = rows[3].removeprefix(b"WORKSPACE_OBS held ")
    if rows[6] != b"WORKSPACE_OBS close depth=1 stopped=true settled=true resources=true":
        return False
    if rows[7] != b"WORKSPACE_OBS cancel " + identity + b" serial=1":
        return False
    if rows[8] != b"WORKSPACE_OBS unwind " + identity + b" serial=1 clear=true":
        return False
    draw = re.fullmatch(
        rb"WORKSPACE_OBS draw seq=(\d+) inc=([1-9]\d{0,19}) slot=([01]) id=(\d+)", rows[4])
    if not draw or draw[1] != seq or int(draw[2]) >= 2**64:
        return False
    committed, outcome = (b"true", b"Success") if mode != "discard" else (b"false", b"Discard")
    if rows[5] != b"WORKSPACE_OBS disposition seq=%s committed=%s submitted=%s" % (seq, committed, submitted):
        return False
    transitions = rows[9:-3]
    retire = b"WORKSPACE_OBS retire seq=%s inc=%s slot=%s id=%s result=%s" % (*draw.groups(), outcome)
    if mode == "early":
        if transitions[:3] != [b"WORKSPACE_OBS inject permission id=%s debt=1" % draw[4],
                               b"WORKSPACE_OBS permission index=1 id=%s" % draw[4], retire]:
            return False
        transitions = transitions[1:]
    elif transitions[0] != retire:
        return False
    permitted, released, destroyed, freed = {}, set(), set(), set()
    retired = False
    for row in transitions:
        if row == retire and not retired:
            retired = True
            continue
        grant = re.fullmatch(rb"WORKSPACE_OBS permission index=([0-4]) id=(0|[1-9]\d{0,19})", row)
        if grant:
            index, pane = grant.groups()
            if index in permitted or pane in permitted.values() or int(pane) >= 2**64:
                return False
            permitted[index] = pane
            continue
        event = re.fullmatch(rb"WORKSPACE_OBS (release|destroy|freed) index=([0-4]) id=(\d+) (debt=0|detached=true)", row)
        if not event or not retired:
            return False
        kind, index, pane, result = event.groups()
        if permitted.get(index) != pane or (result == b"detached=true") != (kind == b"freed"):
            return False
        prior, current = {b"release": (permitted, released), b"destroy": (released, destroyed),
                          b"freed": (destroyed, freed)}[kind]
        if index not in prior or index in current:
            return False
        current.add(index)
    if len(freed) != 5 or permitted.get(b"1") != draw[4] or permitted.get(b"0") != held[1]:
        return False
    if rows[-3] != b"WORKSPACE_OBS painter released=true boxes=5":
        return False
    return (rows[-2] == (b"WORKSPACE_OBS gpu submitted=%s finished=%s completed=%s "
                         b"failed=0 settled=true clear=true returned=true") % (submitted, finished, finished)
            and rows[-1] == (b"WORKSPACE_OBS final ok=true clean=true cleanup=None steps=10 "
                             b"cancels=1 retired=1 checks=2 released=5 bad=false"))


def check(output):
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    exe = output / "teardown"
    silent.build(["odin", "build", "odin/workspace_host/consumer", "-vet",
                  "-collection:emaki=odin", "-define:WORKSPACE_TEARDOWN_FIXTURE=true",
                  "-out:" + str(exe)], 180)
    for mode in ("commit", "discard", "early"):
        result = silent.run_direct([exe, mode], 60)
        out, err = result.stdout, result.stderr
        (output / (mode + ".log")).write_bytes(out + err)
        (output / (mode + ".inert")).write_text(result.inert)
        print((out + err).decode(errors="replace"), "exit", result.returncode, flush=True)
        silent.require_inert(result, REQUIRED, mode)
        result.check_returncode()
        if not accepted(mode, out, err):
            raise ValueError(f"{mode} teardown evidence failed")
        # Corrupt only a successful native observation.
        wrong = b"commit" if mode == "discard" else b"discard"
        negatives = [out + out, out.replace(mode.encode(), wrong),
                     re.sub(rb"seq=\d+", b"seq=999999999999", out)]
        for key in (b"submitted", b"finished", b"steps", b"cancels", b"retired", b"checks", b"released"):
            negatives.append(re.sub(key + rb"=\d+", key + b"=0", out))
        # A self-consistent but fabricated summary must disagree with GPU evidence.
        other = int(re.search(rb"submitted=(\d+)", out)[1]) + 1
        negatives.append(re.sub(rb"seq=\d+ submitted=\d+ finished=\d+",
                                b"seq=%d submitted=%d finished=%d" %
                                (other + (mode == "discard"), other, other), out))
        lines = err.splitlines(keepends=True)
        corrupt = [lines[0], err + err, err + b"strip-window: a GPU frame failed"]
        for row in lines:
            corrupt.extend((err.replace(row, b"", 1), err.replace(row, row + row, 1)))
        for key in (b"inc", b"slot", b"id", b"index", b"seq", b"submitted", b"finished", b"completed"):
            corrupt.append(re.sub(key + rb"=\d+", key + b"=999999", err, count=1))
        for key in (b"clear", b"returned", b"settled", b"clean", b"ok", b"published", b"isolated", b"detached", b"stopped", b"resources"):
            corrupt.append(err.replace(key + b"=true", key + b"=false"))
        for field in (b"token", b"key", b"interval", b"serial", b"depth"):
            corrupt.append(re.sub(field + rb"=\d+", field + b"=0", err, count=1))
        for first, second in ((b"cancel", b"unwind"), (b"release", b"destroy"), (b"destroy", b"freed"),
                              (b"permission", b"retire")):
            swapped = lines.copy()
            i, j = (next(i for i, row in enumerate(lines) if row.startswith(b"WORKSPACE_OBS " + name + b" "))
                    for name in (first, second))
            swapped[i], swapped[j] = swapped[j], swapped[i]
            corrupt.append(b"".join(swapped))
        corrupt.append(err.replace(b"wakes=1", b"wakes=2"))
        corrupt.append(err.replace(b"debt=0", b"debt=1", 1))
        corrupt.append(err.replace(b"result=Success", b"result=Discard") if mode != "discard"
                       else err.replace(b"result=Discard", b"result=Success"))
        if any(accepted(mode, bad, err) for bad in negatives) or any(accepted(mode, out, bad) for bad in corrupt):
            raise ValueError(f"{mode} accepted inconsistent teardown evidence")
    for mode, diagnostic in (("refuse", "strip destruction refused"),
                             ("timeout", "strip completion deadline exceeded"),
                             ("ime", "IME still attached")):
        start = time.monotonic()
        result = silent.run_direct([exe, mode], 60)
        elapsed = time.monotonic() - start
        report = result.stdout + result.stderr
        (output / (mode + ".log")).write_bytes(report)
        (output / (mode + ".inert")).write_text(result.inert)
        # The fatal exit follows the close sample. A violation exits 72, not 70.
        silent.require_inert(result, REQUIRED, mode)
        expected = ("WORKSPACE_CLOSE_FATAL " + diagnostic).encode()
        witness = re.findall(rb"^WORKSPACE_OBS fault=(\w+) settled=true seq=([1-9]\d*) finished=(\d+)$",
                             result.stderr, re.M)
        if (result.returncode != 70 or result.stderr.splitlines().count(expected) != 1
                or len(witness) != 1 or witness[0][0] != mode.encode() or witness[0][1] != witness[0][2]
                or report.count(b"WORKSPACE_OBS retire ") != int(mode == "refuse")
                or (mode == "timeout" and elapsed < 3)
                or any(token in report for token in (b"WORKSPACE_OBS gpu ", b"WORKSPACE_OBS final ",
                                                    b"WORKSPACE_OBS destroy ", b"WORKSPACE_TEARDOWN_OK"))):
            raise ValueError(f"unexpected {mode} result {result.returncode}: {report[-600:]!r}")
        print("WORKSPACE_FAULT_CHECKED", mode, diagnostic)
    print("WORKSPACE_TEARDOWN_CHECKED")


if __name__ == "__main__":
    check(sys.argv[1])
