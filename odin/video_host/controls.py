#!/usr/bin/env python3
"""Executable controls for odin/video_host.

Usage: python -B odin/video_host/controls.py <fresh-evidence-directory>

Stages, each logged inside the evidence directory:
  1. Lean vectors: step/releases/publish/admitDrain/count are recomputed
     here in plain Python from proofs/VideoHost.lean semantics and compared
     line by line against the Odin harness (odin/video_host/vectors);
     maximum-width keys beyond u64 are evaluated Python-side. One expected
     field is then corrupted and the comparison must report that exact
     field mismatch.
  2. Quint replay: the eight directed host.qnt runs are replayed through
     the real Odin replay runner; a trace with one expected field tampered
     (post.releases) must be rejected naming that field, and a malformed
     trace must be rejected.
  3. Odin decision tests (lean_vectors_and_counts,
     quint_directed_sequences) pass.
  4. Isolated mutation mirrors: a stale-publication mutant (publish drops
     the live-key equality), a double-retirement mutant (releases drops
     the gone guard), and a production-path mutant (fresh always true,
     which corrupts the apply_event publication pulse that
     observe.odin/adapter.odin actually drive) must fail their named
     harness checks after compiling; the restored pristine copy must
     pass. Build errors, timeouts and unrelated failures never count.
Prints VIDEO_HOST_CONTROLS_OK alone only after every stage passes.
"""

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/video_host"
EVIDENCE: Path


class ControlError(RuntimeError):
    pass


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def run(name, cmd, cwd=None, env=None):
    text = "$ " + " ".join(str(c) for c in cmd) + "\n"
    full_env = dict(os.environ)
    if env:
        full_env.update(env)
    try:
        proc = subprocess.run(
            [str(c) for c in cmd],
            cwd=str(cwd or ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=900,
            env=full_env,
        )
        out = proc.stdout or ""
        code = proc.returncode
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        code = 124
    (EVIDENCE / (name + ".log")).write_text(text + out + f"\nexit={code}\n", encoding="utf-8")
    print(f"stage {name}: exit={code}", flush=True)
    return code, out


# --- independent Lean semantics (proofs/VideoHost.lean) ----------------------
# Phases: 0 idle, 1 recording, 2 uncertain, 3 submitted, 4 discarded,
# 5 succeeded, 6 failed, 7 gone. Facts: 0 authorize, 1 abandon, 2 submit,
# 3 success, 4 error, 5 drained.

def advance(p, f):
    if p == 1:
        return 2 if f == 0 else 4 if f == 1 else p
    if p == 2:
        return {1: 4, 2: 3, 3: 5, 4: 6}.get(f, p)
    if p == 3:
        return {3: 5, 4: 6}.get(f, p)
    if p in (4, 5, 6):
        return 7 if f == 5 else p
    return p


def step(owner, supplied, p, f):
    return advance(p, f) if owner == supplied else p


def releases(owner, supplied, p, f):
    return p != 7 and step(owner, supplied, p, f) == 7


def publish(owner, supplied, live, p, f, token, pass_ok, open_now):
    return bool(releases(owner, supplied, p, f) and p == 5 and owner == live
                and token and pass_ok and open_now)


K = (11, 22, 33, 44, 55, 66, 77)
STALE = K[:6] + (78,)
BIG = 2 ** 200 + 12345
MAXK = (2 ** 64 - 1,) * 7
HUGE = (BIG, BIG + 1, 0, 7, 8, 9, 10)


def expected_lines():
    lines = []
    for p in range(8):
        for f in range(6):
            lines.append(
                f"step {p} {f} {step(K, STALE, p, f)} {int(releases(K, STALE, p, f))} "
                f"{step(K, K, p, f)} {int(releases(K, K, p, f))} "
                f"{step(MAXK, MAXK, p, f)} {int(releases(MAXK, MAXK, p, f))}"
            )
    for p in (5, 6, 4):
        for live_is_k in (0, 1):
            live = K if live_is_k else STALE
            for t in (0, 1):
                for o in (0, 1):
                    for a in (0, 1):
                        lines.append(f"pub {p} {live_is_k} {t} {o} {a} "
                                     f"{int(publish(K, K, live, p, 5, bool(t), bool(o), bool(a)))}")
    for pinned in (0, 1):
        for retired in (0, 1):
            lines.append(f"admit {pinned} {retired} {int(not pinned and retired)}")
    # count checks over the fixed event lists shared with the harness.
    def count_rel(owner, phase, events):
        n, p = 0, phase
        for key, fact in events:
            if releases(owner, key, p, fact):
                n += 1
            p = step(owner, key, p, fact)
        return n

    def count_pub(owner, phase, events):
        n, p = 0, phase
        for key, fact, live, tok, ok, opn in events:
            if publish(owner, key, live, p, fact, tok, ok, opn):
                n += 1
            p = step(owner, key, p, fact)
        return n

    ev = [(K, 0), (K, 3), (K, 5), (K, 5), (STALE, 5)]
    lines.append(f"count_rel {count_rel(K, 1, ev)}")
    lines.append(f"count_rel_gone {count_rel(K, 7, ev)}")
    obs = [(K, 3, K, True, True, True), (K, 5, STALE, True, True, True), (K, 5, K, True, True, True)]
    lines.append(f"count_pub {count_pub(K, 2, obs)}")
    return lines


def first_mismatch(expected, actual):
    for i, (e, a) in enumerate(zip(expected, actual)):
        if e != a:
            field = e.split()[0]
            return i, field, e, a
    if len(expected) != len(actual):
        return min(len(expected), len(actual)), "length", str(len(expected)), str(len(actual))
    return None


def stage_vectors():
    # Python-only maximum-width evaluations (Lean Nat is unbounded; the
    # production Odin keys are u64, covered by the harness below).
    expect(releases(HUGE, HUGE, 5, 5), "huge key must release on drained")
    expect(not releases(HUGE, HUGE, 7, 5), "huge key must not double-release")
    expect(not step(HUGE, MAXK, 2, 3) == 5, "huge vs max-u64 keys are distinct")
    expect(publish(HUGE, HUGE, HUGE, 5, 5, True, True, True), "huge publish")
    expect(not publish(HUGE, HUGE, MAXK, 5, 5, True, True, True), "huge stale live must not publish")

    bin_path = EVIDENCE / "vectors-bin"
    code, out = run("vectors-build", ["mise", "exec", "--", "odin", "build", f"{PKG}/vectors",
                                      "-vet", "-o:none", f"-out:{bin_path}"])
    expect(code == 0, f"vectors build failed: {out[-1500:]}")
    code, out = run("vectors-run", [bin_path])
    expect(code == 0, f"vectors run failed: {out[-1500:]}")
    actual = [ln for ln in out.splitlines() if ln.startswith(("step ", "pub ", "admit ", "count_"))]
    expected = expected_lines()
    mm = first_mismatch(expected, actual)
    expect(mm is None, f"Lean/Odin vector mismatch at line {mm}")
    # Corrupt exactly one expected field; the comparison must name it.
    corrupted = list(expected)
    idx = next(i for i, ln in enumerate(corrupted) if ln.startswith("pub 5 0"))
    parts = corrupted[idx].split()
    parts[-1] = "1" if parts[-1] == "0" else "0"
    corrupted[idx] = " ".join(parts)
    mm = first_mismatch(corrupted, actual)
    expect(mm is not None and mm[0] == idx and mm[1] == "pub",
           f"corrupted expected field not detected exactly: {mm}")


def bump_int(value):
    if isinstance(value, bool):
        raise ControlError("field unexpectedly boolean")
    if isinstance(value, int):
        return value + 1
    if isinstance(value, dict) and set(value) == {"#bigint"}:
        return {"#bigint": str(int(value["#bigint"]) + 1)}
    raise ControlError(f"unexpected int encoding: {value!r}")


def stage_quint_replay():
    trace_dir = EVIDENCE / "quint"
    trace_dir.mkdir()
    code, out = run("quint-directed", ["mise", "exec", "--", "quint", "test", f"{PKG}/host.qnt",
                                       "--match", "Test$", "--backend", "rust", "--seed=12345",
                                       "--out-itf", str(trace_dir / "{test}.itf.json")])
    expect(code == 0, f"directed quint failed: {out[-1500:]}")
    traces = sorted(trace_dir.glob("*.itf.json"))
    names = {t.name for t in traces}
    want = {"earlyTest.itf.json", "reuseTest.itf.json", "staleTest.itf.json",
            "lostTokenTest.itf.json", "delayedTest.itf.json", "stickyTest.itf.json",
            "quarantineTest.itf.json", "discardDebtTest.itf.json"}
    expect(names == want, f"unexpected directed traces: {sorted(names)}")
    replay_bin = EVIDENCE / "host-replay"
    code, out = run("replay-build", ["mise", "exec", "--", "odin", "build", f"{PKG}/replay",
                                     "-vet", f"-out:{replay_bin}"])
    expect(code == 0, f"replay build failed: {out[-1500:]}")
    code, out = run("replay-all", [replay_bin, *[str(t) for t in traces]])
    expect(code == 0 and out.strip() == "Replayed 8 traces (video_host) leaks=0 bad_frees=0", f"directed replay failed: {out[-1500:]}")
    # Tamper one expected field: post.releases in the last state.
    src = trace_dir / "earlyTest.itf.json"
    trace = json.loads(src.read_text(encoding="utf-8"))
    last = trace["states"][-1]
    post = last["post"]
    post["releases"] = bump_int(post["releases"])
    tampered = EVIDENCE / "tampered.itf.json"
    tampered.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered", [replay_bin, tampered])
    expect(code == 1, f"tampered replay unexpected exit {code}")
    expect(f"step {len(trace['states']) - 1} action {last['op']} kind STATE_MISMATCH" in out and "field post:" in out,
           f"tamper mismatch must name the post field: {out[-1500:]}")
    malformed = EVIDENCE / "malformed.itf.json"
    malformed.write_text("{ not json", encoding="utf-8")
    code, out = run("replay-malformed", [replay_bin, malformed])
    expect(code == 1 and "step 0 action - kind PARSE" in out,
           f"malformed replay must report a parse failure: exit={code}: {out[-1500:]}")


def stage_odin_tests():
    binary = EVIDENCE / "decisions-test-bin"
    code, out = run("odin-tests", ["mise", "exec", "--", "odin", "test", PKG, "-vet", "-o:none",
                                   "-define:ODIN_TEST_RANDOM_SEED=12345",
                                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                                   "-define:ODIN_TEST_NAMES=lean_vectors_and_counts,quint_directed_sequences",
                                   "-define:ODIN_TEST_INLINE=true",
                                   f"-out:{binary}"])
    m = re.search(r"^Finished .*All tests were successful\.$", out, re.MULTILINE)
    expect(code == 0 and m, f"decision tests failed: {out[-1500:]}")


MUT_HARNESS = r'''
#+build darwin
package main

import "core:fmt"
import "core:os"
import d "./decisions"

main :: proc() {
	k := d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
	stale := k
	stale.placements += 1
	if d.publish(k, k, stale, .Succeeded, .Drained, true, true, true) {
		fmt.eprintfln("MISMATCH publish stale-live must not publish")
		os.exit(1)
	}
	if !d.publish(k, k, k, .Succeeded, .Drained, true, true, true) {
		fmt.eprintfln("MISMATCH publish exact must publish")
		os.exit(1)
	}
	if d.releases(k, k, .Gone, .Drained) {
		fmt.eprintfln("MISMATCH releases gone must not release again")
		os.exit(1)
	}
	events := []d.Key_Event{{key = k, fact = .Authorize}, {key = k, fact = .Success}, {key = k, fact = .Drained}, {key = k, fact = .Drained}}
	if d.count_releases(k, .Recording, events) != 1 {
		fmt.eprintfln("MISMATCH releases count must be exactly one")
		os.exit(1)
	}
	// Production decision path (apply_event as driven by observe.odin):
	// an edit between terminal success and drained must veto the
	// publication pulse while still releasing exactly once.
	s := d.initial_state()
	d.apply_event(&s, .Begin, 1, 0, true)
	d.apply_event(&s, .Authorize, 1, 0, true)
	d.apply_event(&s, .Submit, 1, 0, true)
	d.apply_event(&s, .Success, 1, 0, true)
	d.apply_event(&s, .Edit, 1, 0, true)
	_, pub2 := d.apply_event(&s, .Drained, 1, 0, true)
	if pub2 || s.releases != 1 {
		fmt.eprintfln("MISMATCH production publish stale-live must not publish")
		os.exit(1)
	}
	// A fresh exact episode still publishes exactly once, and a second
	// drained never releases or publishes again.
	d.apply_event(&s, .Begin, 2, 0, true)
	d.apply_event(&s, .Authorize, 2, 0, true)
	d.apply_event(&s, .Submit, 2, 0, true)
	d.apply_event(&s, .Success, 2, 0, true)
	_, pub3 := d.apply_event(&s, .Drained, 2, 0, true)
	if !pub3 || s.releases != 2 {
		fmt.eprintfln("MISMATCH production publish exact must publish")
		os.exit(1)
	}
	_, pub4 := d.apply_event(&s, .Drained, 2, 0, true)
	if pub4 || s.releases != 2 {
		fmt.eprintfln("MISMATCH production releases double drain")
		os.exit(1)
	}
	fmt.println("MUTATION_HARNESS_OK")
}
'''

MUTATIONS = [
    ("stale-publication", "owner == live", "true", "MISMATCH publish"),
    ("double-retirement", "return p != .Gone && step(owner, supplied, p, f) == .Gone",
     "return step(owner, supplied, p, f) == .Gone", "MISMATCH releases"),
    ("production-stale-publication",
     "return !s.closing && s.layout == s.saved_layout && s.damage == s.saved_damage && s.surface == s.saved_surface",
     "return true", "MISMATCH production publish"),
]


def mutation_run(mirror: Path, label: str):
    main_file = mirror / "main.odin"
    binary = mirror / "harness-bin"
    code, out = run(label + "-build", ["mise", "exec", "--", "odin", "build", str(mirror),
                                       "-vet", "-o:none", f"-out:{binary}"])
    return code, out, binary


def stage_mutations():
    src = ROOT / PKG / "decisions" / "decisions.odin"
    pristine = src.read_text(encoding="utf-8")
    for name, needle, replacement, marker in MUTATIONS:
        mirror = EVIDENCE / ("mut-" + name)
        (mirror / "decisions").mkdir(parents=True)
        mutant = pristine.replace(needle, replacement, 1)
        expect(mutant != pristine, f"{name}: mutation needle not found")
        (mirror / "decisions" / "decisions.odin").write_text(mutant, encoding="utf-8")
        (mirror / "main.odin").write_text(MUT_HARNESS, encoding="utf-8")
        code, out, binary = mutation_run(mirror, "mut-" + name)
        expect(code == 0, f"{name}: mutant must compile cleanly: {out[-1500:]}")
        code, out = run("mut-" + name + "-run", [binary])
        expect(code == 1 and marker in out,
               f"{name}: mutant must fail its named check {marker!r}, got exit={code}: {out[-1000:]}")
        # Restored pristine copy must pass.
        (mirror / "decisions" / "decisions.odin").write_text(pristine, encoding="utf-8")
        code, out, binary = mutation_run(mirror, "mut-" + name + "-restored")
        expect(code == 0, f"{name}: restored build failed: {out[-1500:]}")
        code, out = run("mut-" + name + "-restored-run", [binary])
        expect(code == 0 and "MUTATION_HARNESS_OK" in out,
               f"{name}: restored copy must pass: {out[-1000:]}")


def main():
    global EVIDENCE
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh-evidence-directory>", file=sys.stderr)
        return 2
    EVIDENCE = Path(sys.argv[1]).resolve()
    if EVIDENCE.exists() and any(EVIDENCE.iterdir()):
        print(f"evidence directory must be fresh: {EVIDENCE}", file=sys.stderr)
        return 2
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    try:
        stage_vectors()
        stage_quint_replay()
        stage_odin_tests()
        stage_mutations()
    except ControlError as exc:
        print(f"VIDEO_HOST_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("VIDEO_HOST_CONTROLS_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
