# Running the Odin migration with Codex

Use one isolated checkout per active feature. Run these commands from Emaki.
The manifest maps each workflow name to its checkout. Keep it outside Git.
Each run requires a fresh directory. Use the pinned Raven binary to locate it.

```sh
set -eu
root=$(mktemp -d "$(.raven/raven home)/codex.XXXXXXXX")
python3 -B scripts/riela_codex.py .riela/workflows/terminal-emphasis "$root/definitions"
python3 -B - "$root" "$PWD" <<'PY'
import json, sys
from pathlib import Path
(Path(sys.argv[1]) / 'jobs.json').write_text(json.dumps({'terminal-emphasis':sys.argv[2]}))
PY
python3 -B scripts/run_riela_codex.py "$root/jobs.json" --jobs 1
```

The profile copies an existing design-first workflow and retains the command
nodes for proofs and verification. For a repository without a complete review
loop, use `python3 -B scripts/riela_codex_followup.py hako "$root/definitions"`
and map `odin-followup-hako` to the Hako checkout instead. Supported follow-ups
and their commands are listed in that script.

The mise-darwin follow-up runs standalone storage tests and then exercises
the real build tools through `tests/check_build_consumers.py`. It looks for
`../raven` and `../ign-template` relative to the mise-darwin checkout.
Set `RIELA_RAVEN_CHECKOUT` and `RIELA_IGN_TEMPLATE_CHECKOUT` for other layouts.
Missing consumers fail the integration check.

Astra 6.3 writes the initial design once. If the runner finds an existing
design, it starts at `design-revision`. Sol 6.2 revises designs after failed
proofs or rejected reviews and sends them through the original proof and
review steps. Sol 6.2 reviews both the design and the implementation.
Terra 6.1 implements, tests and addresses failed implementation checks.
All agents use medium effort. A session ending alone does not establish approval.

Before launching, the runner checks recursive submodule revisions. It uses
explicit checkout to initialize missing pins even if a local update policy
skips them. It stops if a populated submodule points to a different commit.

For a linked `.raven`, run `mise run builds:prepare` in the checkout first
where supported. The runner compares the resolved link with the checkout's
configured Raven destination using `cli/build_paths.py --print-path`.
A mismatch stops the launch. For a matching external destination the runner
adds that directory to Codex workspace-write access for implementation,
optimization and test steps in a job-local definition copy. Design, review
and command steps retain their original scope. Existing sessions keep their
launch settings.

The runner sets `MISE_STATE_DIR` inside each job's private temporary
directory. Tasks with source tracking can write their state there without
requiring write access to the user's mise state. Task history and freshness
records expire with the job. Verification receipts remain in the run root.

Each workflow directory in the run root holds validation, PID, JSONL events,
stderr and exit status. Inspect the final accepted step, review evidence and
test results before integrating. Generated follow-up checks retain each
attempt under `<run>/<workflow>/verification/attempt.*/`. Match the log to
the command, exit status, missing cases and SHA-256 recorded in `result.json`.
The scratch copy at `$TMPDIR/verify.log` disappears on exit. Imported
workflows keep their original verification commands and log policies.
Check current processes and Riela session status before retrying a stopped job.
Use `python3 -B scripts/test_riela_codex.py` for local regression tests.
