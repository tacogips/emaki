# Running the Odin migration

Use one isolated checkout per active feature. Run these commands from Emaki.
The manifest maps each workflow name to its checkout. Keep it outside Git.
Each run requires a fresh directory. Use the pinned Raven binary to locate it.

```sh
set -eu
mise run build:port-raven
output=$(.raven/raven home)
root=$(mktemp -d "$output/codex.XXXXXXXX")
python3 -B scripts/riela_codex.py .riela/workflows/terminal-emphasis "$root/definitions"
python3 -B - "$root" "$PWD" <<'PY'
import json, sys
from pathlib import Path
(Path(sys.argv[1]) / 'jobs.json').write_text(json.dumps({'terminal-emphasis':sys.argv[2]}))
PY
python3 -B scripts/run_riela_codex.py "$root/jobs.json" --jobs 1
```

The runner disables the default loop guard. A depleted step budget can
otherwise redirect an unfinished implementation directly to the terminal
step. Only a passing verification followed by an explicit approval is
accepted. Keep command transcripts and session evidence under the run
directory. Put disposable source copies in the runner's private TMPDIR.
Exclude nested verification outputs and workflow sessions from copies.

## Unattended checks

Every agent role, in generated, converted and resumed prompts, gets one
copy of the same policy. Checks run as direct foreground children of the
existing background job and are awaited through terminal exit, also after a
tool yields. The final status and a reference to each complete log, failures
included, are kept. Agents never open Terminal or Ghostty, create or run shell
`.command` files, use activation helpers, raise windows or take desktop
focus. They use no fixed volume path: disposable work goes in the supplied
private TMPDIR and Raven output is found with `raven home`. A native check that
needs activation is recorded as an exact unrun check with its reason, pending
manual work. Completed headless results stay separate, and a pending check never
counts as a pass. Design and review roles keep their existing limits.
Regeneration and retry staging normalize earlier wording to this one block.

`python3 -B scripts/odin_paths.py --logical` displays the configured build
directory, keeping symlinks as written. The default form stays canonical and
supplies TMPDIR, TMP, TEMP and provider writable roots. The runner reports
`job <workflow> scratch <path>` for each attempt, built from the workflow name
and the attempt's scratch name under the logical directory after confirming
it is the same directory. The line goes to runner output and the attempt's
`evidence` file, never to prompts, command JSON or provider arguments. Control
characters are escaped. Retry and acceptance messages name attempts relative to
the workflow directory. Validation and workflow children read no terminal
input (null stdin). Riela still feeds JSON to its own command steps.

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

One role table in `scripts/riela_codex.py` drives conversion, generation,
launch checks and recovery. All agents use medium effort.

| Responsibility | Model | Backend | Permitted argument key |
| --- | --- | --- | --- |
| Initial design, once | gpt-6.3-astra | codex-agent | codexAdditionalArgs |
| design-review and review | gemini-4-neon | antigravity-agent | antigravityAdditionalArgs |
| design-revision with proof authoring (editor, workspace-write, never approves) | gemini-4-neon | antigravity-agent | antigravityAdditionalArgs |
| implement, optimize, test, fixes | claude-sonnet-5-6 | claude-code-agent | claudeAdditionalArgs |

If the runner finds an existing design, it starts at `design-revision`.
Nothing routes back to the initial design. Where a proof command exists
(PDF Bridge), the initial design goes through `design-revision`, which writes
the Lean and Quint files, then the command proves them before review. Tracked
proof bundles may send their initial design straight to the proof command when
launched directly; conversion restores the path through `design-revision`.
Their rejections and proof failures always go to `design-revision`. Reviewers
write findings or approval only. A session ending alone does not establish
approval. The review rule still blocks only on evidenced P0/P1 issues.

Before every launch the runner validates the declared graph, ids, files,
roles, commands and routes (`check_models`) on the original definitions, the
recovery copy and the staged copy. Mutated, partial or stale definitions fail
with a regeneration message. Provider arguments may use only the key for the
node's own backend. Foreign keys, raw model overrides and permission-bypass
flags are rejected. The Raven `--add-dir` grant is the only exception.

Acceptance needs more than a route. Generated follow-ups and PDF Bridge record
a digest of every source input (paths and contents, excluding Raven output,
sessions and review or evidence files) before the checks, require it unchanged
afterwards, and write a receipt bound to the workflow, checkout and attempt.
The terminal `accepted` command and the runner both check that receipt against
the current source, including resumed jobs. Changed source, a missing or failed
receipt or a stale review leaves the job unaccepted.

Before launching, the runner checks recursive submodule revisions. It uses
explicit checkout to initialize missing pins even if a local update policy
skips them. It stops if a populated submodule points to a different commit.

After dependencies are ready, the runner initializes Raven links automatically
for checkouts declaring a `builds:prepare` task. Existing real paths, dangling
links, and links to an unexpected destination stop the launch with a conflict
diagnostic; existing output is preserved. Workflow definitions are staged in
the job’s private temporary directory and removed when the job finishes. For a matching external destination the runner
adds that directory once to the Sonnet workspace-write access for implementation,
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
## Interrupted runs

The runner keeps the original attempt and puts later attempts in separate
`retry.*` directories under the same workflow. Each gets fresh scratch.
To supervise an existing manifest after a launcher interruption, run
`python3 -B scripts/run_riela_codex.py "$root/jobs.json" --follow-existing`.
This waits for the job lock. Use the same checkout and original definitions.

The runner checks the local Riela execution lock before querying session
status. It waits during active execution, suspension and transient status
failures. A stale running session must be unowned on two consecutive checks.
An empty or interrupted first event can restart at design revision only
when the launcher recorded the child exit. Cancellation stops that job. Failed or incomplete results restart at Neon
design revision or Neon review (always revision for proof workflows), with delays from 15 seconds to five minutes.
Current definitions never fall back to legacy Muse or Terra defaults, even after a quota or timeout failure.
Fresh verification and approval are mandatory for every replacement session.
A changed checkout, invalid definition or mismatched session requires inspection.

Run `mise exec -- python -B -m unittest discover -s scripts -p 'test_riela*.py'`
for the local regression tests. They make no provider calls.

## AI Usage Gauge native coverage

Generate the independent audit with the follow-up key `gauge-parity`. Use
a clean AI Usage Gauge checkout with the original Rust history available.
Run `python3 -B /path/to/emaki/scripts/gauge_parity.py --inventory` from
that checkout to see the minimum case IDs. These come from the pinned Rust
settings, tray and dashboard sources plus cross-feature regression cases.
The design and review must also inspect actions outside this list.

The verification node embeds the gate from Emaki, so editing the application
cannot remove its required cases. Each attempt creates a fresh Raven folder.
The native runner gets the folder and all case IDs as arguments. Each case
needs two PNG captures and a JSON record with the case ID, AppKit backend,
nonempty actions, independently derived expected and observed results and
a boolean pass verdict. Review the captures and driver code before approval.
Missing records, failed commands or rejection return to implementation.

The same workflow is available as `emaki-parity`, `bukko-parity` and
`noko-parity`. Run `python3 -B /path/to/emaki/scripts/gauge_parity.py noko --inventory`
in the corresponding checkout, substituting the project name. Keep the
pinned Rust commit available. Inventory counts are lower bounds on audit
scope. They measure neither implementation progress nor verified behavior.

For Command, Cli, GraphQl, Library, WebApi, Tui and service cases, use
the case prefix as the backend and provide a nonempty `<case>.log` in
place of screenshots. The JSON must include integer `exitCode` zero for
the test driver, even when asserting the application rejected bad input.
Record the actual application response in observed. Reviewers must trace
the assertions to the original handler, including negative paths. The
evidence checker can compare records but cannot infer semantic correctness
or independence of the expected result from a matching JSON value.
# Raven verification scratch

Raven may clean up designated disposable outputs written under `RAVEN_RUN_DIR`.
Existing `.raven` paths explicitly used by a child, including proof outputs,
are outside that cleanup scope.
