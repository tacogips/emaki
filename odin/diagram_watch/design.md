# External shape libraries in the Metal diagram window

Design for Odin dev-2026-12 on macOS. The publication unit is the entire ordered set of configured sources. The host serializes all transitions on the main thread.

## Invariants and their enforcement

| Rule | Required observation at every public return | Production decision and test |
| --- | --- | --- |
| I1 Complete publication | Active bytes, paths and catalog describe one successfully validated set. A rejected attempt changes none of them. | Stage the full set, then accept or reject once. A, B and C exercise this. |
| I2 Content identity | Exact bytes per source determine reuse. A failed observation cannot consume a later recovery. Equal active bytes cost zero parses and zero reload damage. | Separate observed and committed storage. Compare lengths and bytes. B and C. |
| I3 Bounded resources | Every allocation, handle and timer has one owner. No unchecked size sum, increment or unbounded retained error list. | Admission limits, quota allocator, cleanup on every edge. D and G. |
| I4 Single authority | Session catalog, controller binding, presenter source and active owner agree. Generation equals lifecycle generation. Session epoch stays fixed. Catalog epoch is fresh on replacement. | Prepare all fallible work before switching owners. E and F. |
| I5 Edit continuity | Every referenced shape remains usable across current, undo and redo revisions. Document, history, disk baseline, dirty flag, camera and selection survive. | Validate through the editor, retain revisions and rebind the same session. E. |
| I6 Fresh rendering | Only a successful content change creates reload damage. Old input and frame keys cannot mutate or satisfy the new generation. | Invalidate gestures and advance scene identity and demand. E and F. |
| I7 Service lifetime | Only an enabled, live, idle main-thread service can admit a due poll. Stopping excludes further work before any owner is released. | Monotonic admission and existing retained NS.Timer. F and G. |

## Reference behavior and decisions

The local reference for 6937479572a8e8fa83aecd514469fa73a44d409d is under
`.raven/diagram-watch-reference/crates`. In `emaki-gpui/src/kit/diagram_canvas`,
`watcher.rs` hashes bytes as well as checking length and modification time,
`mod.rs` schedules 250 ms checks and replaces the session catalog,
`input.rs` resolves handles, ports and previews against it, and `render.rs`
uses it for paths, routing and labels. Reuse the identical 11-shape asset
in `diagram_catalog` and its loader for `emaki-diagram-core/src/shape.rs` semantics.

Preserve bundled-first order, physical JSONL lines, blank lines, header order,
byte-sorted IDs, case sensitivity and rejection of duplicates within one file.
Rust extends a map across files, allowing later overrides. For watched sets
reject repeated shape IDs across sources too, including builtin collisions,
so adding a path cannot silently replace an earlier definition. Leave the
general catalog override API unchanged. Rust can return a partial initial
catalog, update fingerprints on failure, reload on touch and warn on stale
ports. Here startup and reload are transactional, byte equality suppresses
touches, and incompatible changes fail before rebinding.

`diagram-window [--read-only] [--library PATH]... [--] DOCUMENT` accepts
explicit paths in argument order. Consume one nonempty operand per flag,
reject missing operands, duplicate exact paths, NUL, invalid UTF-8, over-limit
arguments and unknown options before I/O (exit 2). Use ./ for leading-dash
operands. After -- only the single document is positional. Never discover
paths from document metadata, directories or preferences. With zero paths
retain the existing builtin open and no watch activity. With paths, load the
complete set before session initialization, check the parsed document against
it and start at generation 1. Initial failure reports the first error and exits
1 before window.run. During a live session the last successful set remains
available and retries continue. Read-only windows watch too.

## Boundaries and lifetime

* `odin/diagram_watch` imports the headless catalog and core facilities. Keep
  admission and publication decisions independent of file calls. Inject a
  reader and time values for tests. Keep Darwin descriptors and syscalls in
  the adapter. No Gekko, window, renderer or controller imports. External
  replay imports the same production API. Keep helpers private.
* `diagram_window/run.odin` parses into bounded borrowed argv slots. The
  heap Host in run_app owns the watcher at a fixed address through run_host,
  including startup failure. Clone paths once with the host allocator.
  Keep h.catalog_res for builtins. Give every parsed source and every merged
  candidate its own fixed-address Load_Result initialized in place. Pass
  pointers only. Never assign a live Region, Load_Result, Session, Presenter
  or Host by value, even when growing storage. The quota allocator context
  outlives all its clients. Destroy results before freeing their storage.
* The watcher owns immutable source records (exact bytes and either a parsed
  result or a bounded deterministic error). Each path has an active reference
  and at most one latest observation. Share unchanged records by explicit
  references, release displaced observations, discard superseded candidates.
  A proposal borrows these records until accept or reject. Only one proposal
  can be outstanding. On accept transfer its independent merged owner and
  source references to active, retire the old set after the final borrow.
  On reject keep active and free private work. Never hold a descriptor between
  polls. Destruction releases both references even when they alias.
* Only `diagram_catalog` owns deep cloning of shapes, metadata and headers.
  Add a narrow merge of validated catalogs there if needed to reuse parsed
  sources. Use its region and clone routines, checked lengths and a sorted
  merge with duplicate detection. Return an independent result and preserve
  all inputs on failure. Only `diagram_edit` walks private history and owns
  session mutation. Keep a checked replacement operation there. Window code
  never reconstructs revisions. No changes to input, presenter, view or Gekko.

## Poll transaction

1. Admit at most 16 paths of 1–1023 UTF-8 bytes each, 1 MiB per file and
   4 MiB total external payload per observation. Check signed stat size
   before conversion, then `used <= limit` and `size <= limit - used`
   before addition or allocation. Quota all watch-owned allocations together
   at 128 MiB including active, observed, temporary, parsed, merged,
   diagnostic and validation storage. Include allocator headers, alignment
   and simultaneous old/new resize blocks. Charge before allocation, roll
   back on failure and refund on free. Fixed host fields, existing builtin
   and independent document/GPU storage are outside that quota. Fail closed
   on allocation or capacity errors, including transient peak pressure.
2. **Pass 1.** Stop at the first read error. Use lstat on the path and fstat
   on the descriptor. Open each path anew in CLI order, read-only, nonblocking, close-on-exec,
   without following the final symlink. Require regular files. Compare path
   and descriptor device, inode, size, nanosecond mtime and ctime before and
   after reading. Read exactly the checked length and probe EOF. Reject early
   EOF, growth, failed stat/read/close, identity change and exhausted syscall
   budget. Use chunks up to 64 KiB, at most 64 read calls per file per pass
   including short reads, EOF and EINTR. Close exactly once even on errors.
3. Compare lengths and bytes per path against active and latest observed
   records. If the complete vector equals active, clear the warning and
   return immediately with zero parses, merges, history walks, Pass 2 reads
   or damage. An absent active set at startup is distinct from empty files.
4. Parse only uncached bytes in source order with `load_jsonl(nil, ...)`.
   Retain valid parses and deterministic UTF-8, syntax, schema and validation
   errors. Stop on the first error. Keep the latest observation separate
   from active even on failure. Release superseded observations when their
   keys change. A read failure never records a successful observation.
5. Merge strictly from builtin plus the complete ordered vector, without
   layering over active. Memoize one duplicate failure by full vector and
   one deterministic incompatibility by `(full vector, session_generation)`.
   Check both keys **before** allocating a merged result. An incompatibility
   hit implies a successful merge for these bytes and skips both the merge
   and history walk. Keys borrow retained immutable records, compare exact
   bytes and expire before any keyed record is released. Invalidate both
   on a changed vector and the latter also on edit, undo, redo or session
   replacement. Cache only proven semantic conflicts such as a missing
   referenced port. Never cache I/O, races, quota or allocation failures,
   staging errors, exhausted counters or bind rejection. Retry these on
   later due ticks even with identical bytes. Never mark rejection clean.
6. On a miss run host steps 1–3 below through presenter assembly.
   **Pass 2** runs only now, immediately before step 4. Reopen every
   path with the same checks and budgets as Pass 1, compare identities
   and streaming bytes to Pass 1 and finish with a path stat sweep.
   On mismatch or error destroy staging, restore the editor token, discard
   the candidate and retry from path one next time. For startup use the
   same two passes with initial document validation and private session
   and presenter setup in place of reload staging. Unwind all provisional
   owners on failure before exposing a Host. Publish only after verification
   and binding succeed.
7. Bind and commit via host steps 4–5. At most two passes read 8 MiB plus
   32 EOF probe bytes per attempt. Never spin for stability. Independent
   files have no shared transaction. A writer can change a file after its
   last check or leave a valid intermediate state stable across both reads.
   Publication is atomic for one fully checked observation. Slow syscalls
   may still block.

Report the first failure in phase order (read, parse, merge, compatibility,
preflight, staging, final verification, bind), then source ordinal and
physical line within phase. Include code, escaped path, line/field when
available and both source ordinals for conflicts. Copy before freeing
results, truncate on UTF-8 boundaries to 512 bytes total, suppress repeated
equal reports and clear on recovery. Keep save failures visible in a
separate slot. Diagnostics alone never request Metal display.

## Atomic host transition

After the due and live checks, acquire `host_enter(h)` before Pass 1.
Keep the same guard across all file I/O, cache decisions, validation,
staging, Pass 2, bind and commit or rollback. Record completion time and
balance every successful entry with one `host_leave(h)`, including early
returns. No AppKit calls or event delivery in the guarded transaction.
Recheck live phase and proposal identity before binding. Startup runs
exclusively before native callbacks exist.

1. Validate current, undo top to bottom and redo top to bottom. With
   `--library`, run the identical document validator on the parsed startup
   document before `edit.session_init`. Resolve every element shape, stored
   adjustment name and attached endpoint's element and port. Free endpoints
   require no port. Match `diagram/eval.odin` for each element label key.
   With nonempty `def.label_slots`, accept only declared slot IDs, including
   "main" only if declared, even with a text rectangle. With no slots and
   a present `def.text_rect`, accept only "main". With neither, reject any
   label key. Evaluate actual dimensions and adjustments and check routing,
   rejecting missing references, stale-port fallback, invalid geometry or
   scratch failure. Reuse bounded scratch between revisions. Permit compatible
   style/path changes and removal of unused shapes. Existing edit.replace_catalog
   checks current routing only and accepts warnings.
2. Require matching lifecycle and session generation and checked successors
   for generation, presenter revision, lifecycle descriptor and demand.
   Resolve shape_idx by old ID with builtin fallback. Require
   `!h.ctrl.exhausted` and `h.ctrl.overlay_rev <= max(u64) - 2` if a removed
   Insert tool must reset to Select (bind plus tool change), otherwise
   `h.ctrl.overlay_rev <= max(u64) - 1` for bind alone. Reserve a fresh
   catalog epoch above the current one via fresh_epoch. Reject exhaustion
   before mutation. Unused reservations may leave gaps.
3. Stage a presenter at a second stable address with the previous revision
   as `revision_floor`. Route production calls and the direct `&h.prs`
   in `diagram_window/integration_test.odin` through `active_presenter(h)`.
   Under exclusive access let the editor temporarily install the
   candidate view and checked generation + 1, retaining an editor-owned
   rollback token for exactly the old catalog pointer and generation.
   No revision or history link changes. Assemble the staged presenter
   against that same session and proposed Source using the host scene and
   family. Discard the borrowed bundle immediately. On failure destroy
   staging and restore the token before leaving the guard. Keep the prior
   presenter intact. Finish final file verification before binding.
4. Call input.controller_bind last with the same session pointer and epoch,
   new catalog pointer and fresh catalog epoch. Its failures precede mutation,
   so rollback remains valid. Success cancels gesture/draft samples and
   filters selection against the unchanged document. Preserve camera,
   editable flag, viewport and exact surviving selected IDs. Only infallible
   operations follow. Clear capture, swallow and token, reset any removed
   insert tool without allocation, switch active owner and presenter pointers,
   binding, source and shape index. Consume the token once. Never use a
   stale pointer-up, preview, borrowed frame or bundle.
5. Apply the preflighted `lc_catalog_reloaded(lc, gen_now) -> (accepted, want)`
   from `diagram_window/lifecycle.odin`. Reject with (false, false) and
   byte-for-byte unchanged lifecycle, including failure and violation flags,
   unless live, unfailed, gen below max(u64), gen_now exactly gen + 1,
   and both dsc and demand below max(u64). This excludes stale generations
   and jumps. Share the pure admission predicate with step 2 so rejection
   after bind is unreachable. Success sets gen to gen_now and increments
   dsc and demand once. Set req if neither suspended nor deferred and
   return want only for a newly outstanding request. Otherwise retain req
   and damage coverage. Preserve ack, slots, prepared stamps, session epoch,
   clean, editable, save state and baseline. Keep ordinary lc_changed and
   host_after edit authority unchanged. Leave disk and canonical bytes
   intact. Check host_single_authority against the active catalog and
   snapshot. Destroy the displaced presenter before retiring its catalog.

Snapshot `h.display_requests` immediately before leaving the guard. Allow
`host_leave` to process pending resize, focus, title and redraw normally.
Only after it returns call `host_request_display` for reload if
`want && h.lc.phase == .Live && !h.lc.failed && h.lc.req`, neither suspended
nor deferred, and the display request count is unchanged. This suppresses
a second wake even if a wake during unwind left req set. A zero extent
retains damage for resume. The next frame uses the new key and strictly
newer scene revision even at equal shape count. view_prepare borrows inputs
for the call. In-flight submissions retain their view generations. Older
completions acknowledge only their old serial. Later GPU failure follows
existing window handling.

## Idle service and shutdown

Extend timer_needed and host_init in draw.odin so a live configured watcher
keeps the existing retained service timer alive even with zero damage and
zero slots. Preserve deferred draw, completion and smoke service. Factor the
watch part of host_tick into a production routine callable with nil native
handles and injected monotonic nanoseconds. Check live, enabled, busy,
unwinding, failure and stopping gates before I/O. Record initial load finish
time. Require now >= last and now - last >= 250000000 using unsigned checked
time. Record completion time on every admitted attempt including failure.
Skip backward samples and missed intervals without catch-up. No sleeps,
new threads, per-frame reads, GPU callback polling or display requests to
drive polling. Timer setup failure unwinds startup.

While watching is the only reason for the timer, its next fire is moved to the
next poll deadline (service_delay_ns). The wait is 250 ms after a change or a
failure and doubles after each unchanged poll up to one second, so an idle
window compares the whole set at least once per second. Pending frame work
and a manual reload do not wait for that deadline. The 250 ms admission rule
is unchanged.

Close admission first, invalidate the timer before draining or freeing any
reachable state, then release timer and block exactly once. Apply this order
also to host_destroy after partial initialization. Preserve Gekko's close
and drain protocol and pin reachable storage on drain timeout. On normal
exit destroy render resources, presenter(s), detach and destroy controller,
destroy session, then release watcher, builtin, file state and Host. Test
late service while stopped with storage still alive. Never invoke a callback
on freed memory.

## Acceptance tests

Use generated fixtures in a unique private run, deterministic clock samples
and scripted fault points. Observe production counters for open/read, parse,
merge, accept, owner release, display requests and scene revision. Never
infer success from timestamps or a lack of diagnostics.

| Case | Stimulus | Required evidence |
| --- | --- | --- |
| A Baseline and startup | Run the Rust watcher sequence using the second line of the real builtin asset renamed to custom/rect, then custom/updated, invalid, restored. Test no flags, repeated paths, --, read-only, invalid operands, failed second initial file. | 11 builtin, 12 merged, prior custom ID gone on update, invalid retains updated ID, restoration commits once. No watch timer or file opens by default. Invalid CLI performs zero I/O. Failed startup publishes nothing. |
| B Identity | Ordinary edit, equal-length byte edit with restored mtime, touch, same-byte rename, changed-byte atomic rename, empty file, delete, restore old bytes and then new bytes. | Each changed valid set publishes once. Touch, equal replacement and recovery to active clear errors without parsing or damage. Empty means zero definitions subject to compatibility. Missing differs from empty. |
| C Multiple sources | A changes while B is missing, malformed, invalid UTF-8 or duplicate. Change A again, repair B to its original bytes. Repeat invalid set 100 ticks. Reverse source order and test builtin collision. | No mixed catalog. Publish latest A and repaired B together. Stable first diagnostic, unchanged parse counts on repeats, no redundant B parse on repair to active. Retry transient errors without a new write. |
| D Read and allocation faults | Inject in-place rewrite halfway through read, rename between passes, mutation of A while reading B, truncation, growth, short read, EINTR, descriptor/stat failure, FIFO and symlink. Exercise every limit at minus one, exact and plus one, huge signed sizes, deep JSON and long multibyte errors. | Reject observed races and over-budget inputs. Stable next attempt recovers. Verify byte, syscall, memory and diagnostic bounds, even on failure. No leaked descriptors or partial records. |
| E Editor continuity | Use real Host and custom shapes. Edit twice, undo once, select, pan, zoom and begin a drag. Change visible geometry/style under the same ID. Separately remove shapes, adjustments, slots or ports referenced only in current, undo or redo. Inject failures in validation, presenter staging and final bind. | Compare serialized bytes, history depths and actual undo/redo results, dirty/clean and save baseline, camera and selection. Success advances generation and catalog epoch once, retains session epoch, invalidates old token, draft, overlay and scene paths. Failure preserves all old bindings and gesture. Exercise read-only and unused tool removal. |
| F Idle integration | Fake clock at load, 249999999 ns, boundary, repeated time, rollback, long jump, failed attempt and retry. Run the same service routine with no native window, no input or GPU work. Exercise busy, nested tick, deferred display and older completion. | Inspect timer_needed and real controller frame, presenter bundle and lifecycle demand. No early reads, no catch-up burst, one damage increment per commit, no stale acknowledgement. No draw or completion initiates I/O. |
| G Lifetime | Sweep fail-at-N allocator through init, merge, accept preparation, rollback and retry. Repeat good/bad cycles, timer start failure, close while pending, post-stop tick and repeated destroy. | Match tracked alloc/free and open/close counts. Check stable pointer identities, invalidation before release, no double free, no further callback work, no stale borrow after retirement. Exercise max counters and drain-timeout pinning separately. |

Add the following regression assertions to those cases.

* B/C — Count one pass on unchanged ticks. Repeat an incompatible vector
  100 times with no further merge, validation, staging or second pass.
  Change generation via undo and verify one new validation. Repair a
  sibling and check invalidation. Inject a transient failure at identical
  bytes and require another attempt, including rollback after Pass 2.
* E — Exercise declared slots with and without "main", slots plus text
  rectangle, text rectangle alone and neither, at startup and in history.
  Check exhausted controller and both overlay budgets at and just above
  the last accepted value. Assemble from both active presenter slots.
* F — Test rejected lifecycle inputs (closed, failed, stale, skipped and
  exhausted counters) by full state comparison. Commit read-only while
  suspended, deferred and already requested. Queue zero resize, focus loss
  and redraw during the guard. Count actual display calls across leave,
  including resume, and verify no duplicate or post-close wake.

### Optional native smoke for the coordinator

Keep plain `--smoke` at four frames. Allow exactly one `--smoke` anywhere
among 1–16 repeated `--library PATH` pairs with normal operand checks.
Reject a document, `--`, duplicate smoke or `--read-only` with exit 2
before I/O. Keep SMOKE_FIXTURE on flowchart/rect. Use normal startup and
the retained timer. No fixture-specific external ID belongs in smoke.odin.

1. Print `diagram-window: smoke-loaded ` followed by a single JSON object
   with `count`, `ids` (all merged IDs in byte order, JSON escaped),
   `generation`, `session_epoch` and `catalog_epoch`. Stream bounded input
   directly to stdout. Verify initial, move, undo and redo as today.
2. On the service tick after completion four, record generation and both
   epochs, enter WaitingReload and flush the exact stdout line
   `diagram-window: smoke-ready`. The coordinator holds fixtures steady
   until this marker, then replaces a file and holds it through completion.
   Keep the existing 10 s watchdog and draw cap. Waiting issues no draws.
3. Any valid changed set qualifies, including same-ID geometry changes.
   On commit before display dispatch require host_single_authority,
   generation advanced by one, increased catalog_epoch and unchanged
   session_epoch. Arm the new target with redo's x and history flags.
   Ignore older completions. Require a successful nonempty GPU completion
   stamped with the target generation and catalog epoch. Only then emit
   `diagram-window: smoke-reloaded ` with the same metadata schema on the
   service tick and request close. The coordinator checks specific IDs.
4. Require `verified == 5`, `h.io_calls == 0` (document operations only),
   no document path, three pointer events and existing close, GPU and
   resource accounting checks. Count library reads separately. Fail nonzero
   on startup error, timeout without a verified reload, wrong stamp, GPU
   or teardown failure. Never write fixtures. Headless tests cover option
   permutations and injected completion stamps including empty and stale
   frames. Native execution belongs to the coordinator.

## Verification contract

**Lean.** In Watch.lean define admission over natural numbers and its
fixed-width realization. Prove subtraction guards equivalent to mathematical
sum bounds, checked successor exact or refused at maximum, and elapsed
admission equivalent to last + interval <= now without unsigned wrap.
For quota charges require a supported positive power-of-two alignment
sufficient for the header, nonnegative size and representable allocator
length. Prove both checked additions in `header + (align - 1) + size`
cover worst-case padding without overflow. Prove resize peak admission
`used <= limit && new_charged <= limit - used` while old_charged remains
live. Model reservations as outstanding charges. Prove used equals the sum
of live and reserved charges and stays within quota. Allocation failure
refunds the reservation exactly, failed resize preserves the old block,
successful resize releases its old charge once after copying, and free
refunds only a live charge without underflow. Compare Odin and Lean for
zero, invalid alignment, maximum padding, each sum at and across the
integer limit, exact quota, one byte over, resize fitting only after refund,
rollback and final free to zero.

Prove by induction over acquire, stage, reject, accept, retire, stop and
destroy that each live reference is backed by an owner, the active owner
cannot be freed, failure preserves its identity, successful transfer retires
the previous owner exactly once after detachment, and timer reachability
precludes free. Include aliasing of observed and active references. Use no
sorry, admits or added axioms. Compare exported unsigned decisions to
production Odin on zero, exact boundaries and maxima with initialized
runtime and reviewed widths. These proofs cover abstract decisions.
Native tests must establish actual allocator, file and callback behavior.

**Window contract.** Extend `diagram_window/Window.lean` Step with
reload request and wait constructors. Refine `gen_authorized` to distinguish
open, live editable document change and live catalog reload by explicit
transition kind or a reload witness. Prove the exact reload successor,
preservation of damage coverage and `read_only_baseline`. Extend the Lean
state projection with clean for its preservation proof, tracking edit and
save outcomes. Keep document generation changes restricted to editable
windows. In `diagram_window/window.qnt` add a reload action and previous
live-state ghost, update safe's generation rule and assert unchanged
document, history, clean and baseline on reload. Include deterministic
read-only, stale prepare, suspended, pending-frame and closed cases.
Extend `diagram_window/replay` to apply reload through the real headless
host transaction with alternating compatible fixtures and compare all
fields including prior-state ghosts from actual snapshots. Run the
`test:diagram-window` proof, model, native tests and replay checks with
private output paths and unchanged mise configuration.

**Quint.** In watch.qnt use distinguishable two-source versions, same-stat
different bytes, bad/missing/unstable observations, due time, enabled/live,
busy, proposal stage outcome, active and observed identities, error, parse counts,
generation, epoch, damage, references and timer state. Start with op = "init".
Record every operation and input in the post-state. Independently check
I1–I7 against prior state and inputs for open, tick (stage, deny or accept),
retry, edit/history change, stop, late tick, destroy and fresh reopen.
Include deterministic runs for B, C, E and F plus randomized bounded runs
(1000 samples, 60 steps, seed 12345). Progress assumes eventual stable
valid files, available resources and delivered due ticks.

**Production comparison.** Choose a separate executable package
`odin/diagram_watch/replay` importing both diagram_watch and diagram_window.
Neither library imports the runner. Keep diagram_watch free of window and
vendor/gekko dependencies. Construct a fresh production headless Host
with real watcher, session, controller, presenter and lifecycle. Inject only
clock samples, fixture bytes, fault inputs and user events. Drive edit and
history via host hooks. Model a poll as one guarded action including stage
and accept or deny. Capture pending proposal and stage outcome inside
the production transaction for comparison after return. Never suspend
a borrowed proposal across trace rows. Compare timer eligibility via
production timer_needed and stop gates. Native timer ownership is tested
separately. Compare epoch freshness and equality relations using actual
reserved identities, allowing gaps. Check active and observed bytes,
references, counters, errors, generation, history, damage and all other
observables after init and every action. Dispatch only decoded inputs,
never derive actuals from expected fields. Copy retained trace data
before row expiry.

Use pinned `.raven/raven lean prove` and `.raven/raven quint check` on both
packages and standalone Quint 0.35.0 with `--backend rust` for test and
run, never npm or Node. Replay ITF with the respective production runners.
Negative controls must detect corrupted expected publication, stale epoch,
unauthorized read-only edit and off-by-one quota result at the intended
step. Require unmodified runs to pass. Shrink real divergences, replay
before and after repair and retain minimized regressions under tests.

Use only foreground commands. Resolve the checkout build root through
`python3 -B scripts/odin_paths.py` before any HOME change. Create the
private run with `mktemp -d "$root/run.XXXXXXXX"`, set TMPDIR, TMP and TEMP
there and clean only that run. Use unique .raven directories for binaries,
traces and complete logs. Record final exit status and log for each check.
Repeat deps.py for diagram_watch forbidding vendor/gekko and the CLI
requiring diagram_watch and vendor/gekko/metal. Run focused Odin tests with
bad-memory failure enabled. The coordinator owns native GUI and full-suite
integration.

## Design-stage evidence

This revision addresses findings 1–5 in `design-review.md` through the
host transition and Window contract, poll order and cache keys, separate
host replay, quota and editor checks, and coordinator protocol respectively.
The review remains the record of the prior draft. No retry log was present
at `.raven/diagram-watch-check.log`. These earlier baseline results predate
implementation.

| Check | Exit | Complete checkout-relative log |
| --- | --- | --- |
| Odin dev-2026-12 version, byte comparison of builtin asset, CLI and catalog dependency checks | 0 | `.raven/watch-design.nlIoNv5P/check.log` |
| 35 diagram_catalog tests and 3 selected diagram_window tests with memory tracking (single authority, move/undo/redo, read-only preservation) | 0 | `.raven/watch-design.sB6ZeGgi/check.log` |
| Revision check, first attempt used an incorrect reference asset path | 1 | `.raven/watch-design-retry.iuSVhC8v/check.log` |
| Corrected revision check for design markers, phase ordering, byte-identical asset and 11 unique shapes | 0 | `.raven/watch-design-retry.dJ6OcsBz/check.log` |

The watcher, its proofs, model, replay, fault tests and native smoke remain
implementation-stage acceptance criteria.
