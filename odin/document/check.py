"""Run every check for odin/document from the repository root, in the foreground.

Usage: python odin/document/check.py [STEP...]

Every step runs one argument-array subprocess, writes its complete combined
output to .raven/document-<step>.log (command first, exit status last) and
prints one line "<step> exit=<n> log=<path>". The script exits non-zero when
any step failed. Nothing is downloaded, committed or published; all generated
files stay under .raven.
"""

import glob
import os
import socket
import subprocess
import sys

RAVEN = ".raven/raven"
PROOFS = "odin/document/proofs"
TRACE_DIR = ".raven/document-traces"
SEED = "0x0123456789abcdef"


def checker_endpoint():
    """Avoid sharing Apalache's default port with concurrent Raven suites."""
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return f"127.0.0.1:{sock.getsockname()[1]}"


def steps():
    """Ordered (name, argv-builder, extra env) tuples."""
    lean_env = {"RAVEN_LEAN_SRC": PROOFS}
    return [
        ("odin-check", lambda: ["odin", "check", "odin/document", "-no-entry-point"], {}),
        ("odin-test", lambda: ["odin", "test", "odin/document", "-out:.raven/document-test"], {}),
        ("replay-build", lambda: ["odin", "build", "odin/document/replay", "-out:.raven/document-replay"], {}),
        ("lean-doc", lambda: [RAVEN, "lean", "prove", f"{PROOFS}/Emaki/Doc.lean"], lean_env),
        ("lean-history", lambda: [RAVEN, "lean", "prove", f"{PROOFS}/Emaki/History.lean"], lean_env),
        ("quint-typecheck", lambda: ["quint", "typecheck", "odin/document/history.qnt"], {}),
        (
            "quint-run",
            lambda: [
                "quint", "run", "odin/document/history.qnt", "--main", "history",
                "--invariant", "safe", "--backend", "typescript",
                "--max-samples", "200", "--n-traces", "50", "--max-steps", "12", "--seed", SEED,
                "--out-itf", f"{TRACE_DIR}/{{seq}}.itf.json", "--verbosity", "1",
            ],
            {},
        ),
        (
            "quint-verify",
            lambda: [
                "quint", "verify", "odin/document/history.qnt", "--main", "history",
                "--invariant", "safe", "--backend", "tlc",
                "--server-endpoint", checker_endpoint(),
            ],
            {},
        ),
        ("replay", lambda: [".raven/document-replay", *sorted(glob.glob(f"{TRACE_DIR}/*.itf.json"))], {}),
    ]


def run_step(name, argv, extra_env):
    log = f".raven/document-{name}.log"
    env = dict(os.environ, **extra_env)
    with open(log, "w", encoding="utf-8") as out:
        out.write("$ " + " ".join(argv) + "\n")
        out.flush()
        try:
            code = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT, env=env, check=False).returncode
        except OSError as err:
            out.write(f"cannot start: {err}\n")
            code = 127
        out.write(f"\nexit status: {code}\n")
    print(f"{name} exit={code} log={log}", flush=True)
    return code


GUARD_CASES = {
    "doc_reinit": "document already initialized",
    "doc_self_clone": "cannot clone document onto itself",
    "doc_clone_occupied": "destination document already initialized",
    "entry_reinit": "entry already initialized",
    "entry_reinit_bytes": "entry already initialized",
    "entry_self_clone": "cannot clone entry onto itself",
    "entry_clone_occupied": "destination entry already initialized",
    "history_undo_occupied": "undo/redo output must be a zeroed entry",
    "history_redo_occupied": "undo/redo output must be a zeroed entry",
    "history_reinit": "history already initialized",
    "history_self_clone": "cannot clone history onto itself",
    "history_clone_occupied": "destination history already initialized",
}


def run_guards():
    """Build odin/document/guards with -disable-assert and require every case to trap."""
    name = "guards"
    log = f".raven/document-{name}.log"
    binary = ".raven/document-guards"
    failures = 0
    with open(log, "w", encoding="utf-8") as out:
        build = ["odin", "build", "odin/document/guards", "-disable-assert", f"-out:{binary}"]
        out.write("$ " + " ".join(build) + "\n")
        out.flush()
        code = subprocess.run(build, stdout=out, stderr=subprocess.STDOUT, check=False).returncode
        out.write(f"exit status: {code}\n")
        if code != 0:
            failures += 1
        else:
            for case, message in GUARD_CASES.items():
                try:
                    res = subprocess.run([binary, case], capture_output=True, text=True, timeout=10, check=False)
                    ok = res.returncode != 0 and message in res.stderr
                    out.write(f"{case}: exit={res.returncode} expected {message!r}: {'ok' if ok else 'FAIL'}\n")
                except (OSError, subprocess.TimeoutExpired) as err:
                    ok = False
                    out.write(f"{case}: FAIL {err}\n")
                failures += 0 if ok else 1
        out.write(f"\nexit status: {1 if failures else 0}\n")
    print(f"{name} exit={1 if failures else 0} log={log}", flush=True)
    return failures


def main(argv):
    os.makedirs(".raven", exist_ok=True)
    os.makedirs(TRACE_DIR, exist_ok=True)
    wanted = set(argv)
    failed = 0
    if not wanted or "guards" in wanted:
        failed += 1 if run_guards() else 0
    for name, build, extra_env in steps():
        if wanted and name not in wanted:
            continue
        if name == "quint-run":
            for stale in glob.glob(f"{TRACE_DIR}/*.itf.json"):
                os.remove(stale)
        if run_step(name, build(), extra_env) != 0:
            failed += 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
