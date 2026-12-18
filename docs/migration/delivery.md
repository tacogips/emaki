# From design decisions to application acceptance

Use the [historical inventory](README.md), [decision notes](decisions.md)
and the pinned delivery trees together. Reproduce these tables with
`python3 -B scripts/migration_workflows.py --check` from Emaki with sibling
clones. The script reads Git objects. It never runs a workflow or contacts
a provider.

* [Contracts](contracts.tsv) indexes 161 package design files with headings
  and adjacent review, implementation and test documents. Read later
  corrections before adopting the design. Missing adjacent documents require
  a lookup in the workflow logs. Presence does not establish approval.
* [Consumers](consumers.tsv) records 22 direct gitlinks. Test the exact
  consumer revision and its recursive pins again after every merge.
* [Routes](routes.tsv) records node bindings and step targets for 191 project
  workflows plus 27 Riela workflows and 95 examples. Read transition labels
  and command bodies at the pinned path before executing a route. A dash
  means no explicit transition. Generated queues and isolated branch work
  are outside this snapshot.

## Order of work

1. **Separate evidence from approval.** Of the 191 project definitions, 124
   have a step named review with no outgoing edge. Only 65 declare any
   command node. The sets can overlap. Check for an external coordinator
   before scheduling each one. Prioritize the five Noko endpoints below.
   Never relaunch a live job because of this static count.
2. **Complete independent library contracts.** Use the table below to run
   the smallest real consumer before accumulating more package features.
   Integrate changes from a leaf into its immediate parent first. Keep the
   previous parent revision available for regression comparison.
3. **Join application paths.** Rebuild a fresh application with recursive
   submodules, run success, cancellation and restart with saved data, then
   require independent review of that exact candidate. Merge to
   migration/odin and push only after the affected routes pass. Continue
   with the next open outcome in the historical inventory.
4. **Close the gap ledger.** Link each retired historical behavior to an
   observed replacement or a documented scope decision. Record revision,
   route, command, exit, evidence directory and approval. Unclassified rows,
   missing credentials, skipped native cases and timeouts remain open.

## Emaki integration evidence

These package checks returned exit code 0 and `passed: true`. The paths
refer to the Raven home of each tested checkout. Fresh runs generate new
evidence. Run the commands from the repository root with mise enabled.

| Integrated revision | Independent check and review | Open application work |
|---|---|---|
| `eb43be3` | `python3 -B .riela/workflows/document-host/verify.py` ran 155 commands in 12 groups on `83cc014`. See `document-host-workflow.log` and [Neon's review](../../odin/document_host/review.md). | Exercise the host in an application across split-pane suspension, zoom, resize and IME replacement. |
| `3911d42` | `python3 -B .riela/workflows/space-core/verify.py --prove` establishes the design hashes. Run it again without `--prove` to check the package. The merged run in `space-core-verify.log` audited 25 Lean theorems, replayed 100 Quint traces and passed 74 tests in each build mode. See [Neon's review](../../odin/space/review.md). | Panel binding and editing are covered in the following stage. Verify depth, alpha, resource retirement and native presentation separately in Gekko and its Emaki consumer. |
| `5341fcb` | Run `python3 -B .riela/workflows/space-editor/verify.py --prove` followed by the same command without `--prove`. Require `passed` to be true in both outputs. The merged run audited 18 Lean theorems, passed 100 tests and the consumer in each build mode, replayed 100 Quint traces and rejected a missing body inset between passing controls. See [the editor review](../../odin/space_editor/review.md). | Input routing, composition, capture and save/load were exercised headlessly. Verify projected document pixels, cache retirement, native keyboard and IME placement on macOS. |
| `ef02541` | On `cf39bf5`, `python3 -B .riela/workflows/video-pass/verify.py` passed all ten groups. The [composition review](../../odin/video_pass/review.md) and [implementation](../../odin/video_pass/implementation.md) cover the shared Gekko encoder, ordered callbacks, readback and ownership. The merge added only reader evidence tests and checks. All nine tests in `tests/reading_session/test_native_evidence.py` passed on the merge. | Verify the live editor on macOS. Play and seek inline, check that controls and IME input remain usable, then remove the video and close while a frame is pending. Check that delayed completion releases resources exactly once. |
| `65044bb` | On `675171c`, run `python3 -B .riela/workflows/audio-tail/verify.py --prove` and repeat without `--prove`. See `audio-tail-verify.log` and [the review](../../odin/media_playback/audio_tail/review.md). All 52 media checks passed, including 41 Lean theorems, 2,020 vectors and 17 directed and 100 random Quint traces. The one-second video ended independently of the 2.2-second audio track. Seeking back to the final frame returned the expected pixels. | The fixture checks track timing and video output. Verify interrupted reads, frame retirement and inline controls through the live editor separately. |

The review commits describe the checked source revisions. Recheck the
latest consumer pins and the repository suite before release.

## Noko first

The pinned adapter, aicli, cliargs, flowgraph and pdfcli routes end at
review. Use flowrun and flowapi as references for the return paths.
Recheck design and proof after changes to authority or state ownership.
Preserve the three independent [queue lanes](https://github.com/tacogips/noko/blob/dcba9e9/scripts/migration/README.md)
and one writer per checkout. Run pure contracts before their host merges.

| Join | Replacement | Acceptance and failure case |
|---|---|---|
| cliargs → flowgraph → flowrun | Typed command and validated graph produce an immutable execution plan. Drop old option aliases and serialized graph layout. | Exercise the installed CLI. Reject ambiguous input, cycles and unknown capabilities before effects. Restart after an interrupted write and prove one committed result. |
| adapter → aicli → Miko | Separate provider processes from request authority and durable results. Use one shared process owner for Claude and Codex, following Miko process/design.md over the earlier cross-driver import. | Drive both offline fixtures through the CLI. Cancel one while the other completes. Reject a stale response after reassignment. Repeat through Bukko OCR with original page provenance. |
| pdfcli → document operations | Share page selection and typed extraction results. Keep presentation and filesystem policy at the caller. | Compare actual page range, extracted text and page identity. Reject malformed input without replacing the destination. |
| flowapi → odin-graphql | Mount a bounded schema over the same typed commands, with host-owned identity and policy. Publish capabilities only after the handler exists. | Deny an unauthorized mutation before dispatch. Compare an authorized result with CLI state after reconnect. Bound parse work and response size. |
| Service and plugins | Start catalog and records in parallel, then discovery, durable dispatch, replay and individual providers. | Track all [110 service checkpoints](https://github.com/tacogips/noko/blob/dcba9e9/docs/migration/service.tsv) and their [seven reviews](https://github.com/tacogips/noko/blob/dcba9e9/docs/migration/service.md). Require crash recovery and replay without repeated external effects. |

## Shared libraries and application boundaries

| Dependency | Decision and integration order | Required evidence |
|---|---|---|
| Gekko → Emaki → Bukko | Keep encoder, GPU resource lifetime and Metal private to Gekko. Expose the pinned package once via Emaki. Put reusable editor and annotation mechanics in Emaki. Keep reader persistence in Bukko. | Verify clipping and generation checks against real decoded frames in an editor. Then save, reopen and remove an annotation without changing the source. Compare CPU copy, queue wait and GPU execution separately. |
| Gekko → Gauge | Gauge consumes Gekko directly at a different pin. Keep status item and translucent window primitives reusable. | Open, update, hide and reopen on macOS. Inspect alpha, hit testing, focus and idle work. Repeat after a display scale change and quota refresh. |
| Hako → Bukko | Build SQLite FTS5 from the pinned amalgamation. Use a bounded literal path for one and two Unicode scalars and trigram candidates for longer phrases. | Compare 検, 検索 and 検索語 before and after replace, delete, rebuild and reopen. Check partition isolation, source identity and linked libraries. |
| odin-http-client → Soko and Noko | The signed S3 exchange design assumes one fresh connection. Extract bounded transport behavior, keep signing in Soko and endpoint policy in each client. Avoid forwarding authorization across redirects. | Both pin 28b13d6. Test cancellation, truncated bodies, size caps and TLS failure in both. Promote staged files only after validation. Verify the filesystem adapter independently. |
| Raven → all consumers | Three pins coexist in this snapshot. Check the selected binary and Rust Quint backend per checkout. | Require original Lean proof success, the named failure under an isolated edit and restored success. Replay directed and seeded traces through production Odin. Record counts and tool hashes. |

## Riela cases to replay

Read the following examples at Riela 627cecc. Exercise the failure in the
new controller and in Noko where the same behavior is exposed.

* required-loop-gate-failure and loop-ci-gate-check — a failed command or
  negative review cannot advance. Astra revises the design, Neon reviews
  design and proofs, Ember 1.1 high implements and tests, and Neon reviews
  the result. Reserve Terra high for local behavior-preserving refactors.
  Neon owns Gekko optimization measurements, verification and repairs.
* loop-concurrency-lease and task-handover-orphan — prevent simultaneous
  writers. Confirm owner loss before resuming the last durable checkpoint.
* loop-stall-guard and loop-budget-guard — retain repeated findings and the
  exhausted attempt. Escalate the specific blocker for repair and resume
  after a material change. Keep the outcome open across session boundaries.
* loop-baseline-regression-ops — compare with the last accepted revision.
  Preserve the minimized witness and repeat the consumer test after repair.

## Local Riela wall-clock handoff

For a direct, local design-implement-review workflow with JSONL stdout in a
regular file, run the following from the same checkout and tool environment.
Use the actual Riela PID. Queued controllers own their own retry policy.

```sh
python3 -B scripts/riela_continue.py "$workflow" "$pid"
```

The monitor holds a checkout lock and waits for the writer to exit. It
requires a completed step followed by a persisted wall-clock failure for the
same session and an unchanged workflow definition. It starts the pending
step in a new session. If review or acceptance was next, it re-runs verify
first. Logs and per-session claims live under .raven/continue-<workflow>.
The monitor records handoffs in `monitor.log` there before it writes to
the terminal. A disconnected progress pipe does not interrupt the next
launch. If a session directory exists without a run log, inspect the live
writer and session store before restarting. An empty directory alone does
not establish whether a command ran.
A cancellation, ordinary failure, incomplete log or changed definition
requires inspection. A successful restart alone never authorizes a merge.
Stop the monitor before manually replacing the writer.
