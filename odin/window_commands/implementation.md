# Implementation: JSON commands on a live diagram window

Implements [design.md](design.md). New package `emaki_window_commands` under
`odin/window_commands`, darwin only, importing `../diagram_window` and `../diagram_command`
(plus `../diagram_input`, `../diagram_edit`, `../diagram` for the types the host already
exposes). No sibling, vendor, dependency, `mise.toml` or git change. The coordinator owns task
registration, the full suite and native smoke.

## Verification

Run `mise run test:window-commands`. The public CLI checks use separate
writable and read-only processes against a temporary Japanese fixture,
inspect 20 replies and check the original file bytes. The native tests
cover real pointer events and command dispatch on a shared host.

## Files

| File | Role |
| --- | --- |
| `dispatch.odin` | `Kind`/`Class` classification, `authorized`, `admission`, `execute`, `run_admitted`, `reconcile`, `reply_destroy` |
| `render.odin` | `reply_line` (one compact JSON object per reply), `parse_args`, `trim_line`, stable names |
| `driver.odin` | `process_line` (one line through production dispatch), `host_fatal` |
| `cli/main.odin` | `window-commands [--read-only] [--] PATH` JSONL stdin driver on a real headless host |
| `dispatch_test.odin` | real-host tests |
| `Commands.lean` | proofs (Raven) |
| `commands.qnt` | bounded model, invariant `safe`, deterministic `_run` witnesses |
| `replay/main.odin` | real-implementation replay of `commands.qnt` traces |

## API

```odin
execute :: proc(h: ^win.Host, text: string, out: ^Reply, result_allocator: mem.Allocator,
                scratch_allocator := context.allocator)
reply_destroy :: proc(r: ^Reply)
```

`out == nil` returns without work. Otherwise `out` is zeroed first (callers pass a zero or
destroyed `Reply`, not aliasing the request). The zero `Disposition` is `Rejected`, so a
zero reply never reads as success.

`Reply` holds `disposition` (`Rejected`, `Failed`, `Succeeded`), `reason`, a separate host
`fault`, the last decoded `kind`, the failing stage's native `status`, the retained decode
diagnostic (`decoded`, only when decoding failed), the bridge result (`result`), and
`published`, `camera_changed`, `gen_before`, `gen_after`. `reply_destroy` calls
`cmd.decoded_destroy` and `cmd.json_result_destroy` and is safe on partial replies.

## Dispatch order (dispatch.odin)

1. `execute`: `NS.Thread.isMainThreadStatic()` as in Gekko. Off the main thread: `Rejected /
   Off_Main_Thread`, nothing read. `run_admitted` is the same code after that gate and is
   package-private only so tests running on harness workers can reach it; the replay driver
   and the CLI run on the process main thread and use the public path.
2. `admission(h)` (pure read, nothing repaired): nil host, failed, not `Live`, busy, saving,
   missing owners (`Catalog`, `Session`, `Controller`, `Presenter`), `win.host_accepting`,
   `win.host_single_authority`, controller ready and bound, controller binding equal to
   `h.binding` in both pointers and both nonzero epochs, `h.sess.current`, `input.check_binding`,
   nonzero generation equal to `ctrl.gen_seen` and `lc.gen`. Any failure is
   `Rejected` with a distinct `Reason` before decoding.
3. The section is entered with `win.host_enter(h)` and left with a deferred `win.host_leave(h)`
   on every path after admission (round 2: it used to clear `h.busy` directly, which stranded
   `title_dirty`, a coalesced resize, blur, Space release and an abandoned draw). `host_leave`
   applies that coalesced work; a failure it latches after a publication is added to the reply
   as `Fault.Lifecycle_Failed`. A busy host is refused by `admission` before entering, so a
   refused call never touches `nested_dropped` or the section. The request is frozen with
   `strings.clone` into scratch (it may alias the outgoing revision).
4. `cmd.decode_command` once into `out.decoded` (result allocator). A decode error stays in the
   reply (`Failed / Decode_Error` or `Native_Failure`). Otherwise `kind_of` (exhaustive union
   switch, `nil` is `Kind.None`) runs, the decoded value is destroyed, and `authorized(kind,
   may_write)` decides. `may_write = !h.read_only && h.lc.editable && h.ctrl.editable`.
   `class_of` makes queries, exports and navigation allowed and Apply_Ops/Undo/Redo
   write-only; `None` is always denied. No text scanning, no re-encoding, no executing to
   discover the type. The bridge decodes the identical frozen bytes with the same
   `decode_text`, so duplicate keys (last wins) and escaped keys cannot disagree with the
   policy decision.
5. `overlay_blocked`: when the overlay revision counter is at its maximum, writers and
   navigation during an active gesture/draft are `Rejected / Overlay_Exhausted` before
   anything runs (the generation sync and the cancelling Escape would otherwise not be able to
   mark the overlay). Reads and exports stay available. This is conservative for a writer
   that would not have changed anything.
6. `before = win.probe_of(h)`, `staged = before.cam`. `cmd.execute_json_borrowed(&h.sess,
   &staged, &h.catalog_res.catalog, frozen, ...)` with the window's own session and catalog
   (never copied or rebound). A non-Ok bridge status is `Failed` (`Command_Error` or
   `Native_Failure`); the bridge renders before it commits, so the host is untouched and
   nothing else runs (no `host_after`, no sync, no display request).
7. On success the disposition is fixed `Succeeded` and `reconcile` runs (no compensation, no
   second execution):
   * generation changed: `input.controller_sync`, then clear `capture`/`token`/`swallow` so an
     old native drag/up cannot commit. The controller's acquire path invalidates stale drags
     and drafts and intersects the selection with surviving exact IDs; the serial counter is
     never reset.
   * camera changed: if a drag or draft is active, `input.handle_event(Key_Event{Escape})`
     directly (no nested `win.dispatch`; selection and Space survive), destroy its outcome,
     clear pointer bookkeeping, then `input.controller_set_camera(staged)` even after an
     unexpected cancellation fault.
   * `win.host_after(h, before)` exactly once: it compares generation, overlay revision and
     camera, recomputes clean from canonical JSONL, advances demand once and requests display.
   * a sync or cancellation failure calls `win.fail` after `host_after` (so the lifecycle does
     not record a mutation outside `Live`) and is reported as `Reply.fault`; a failure latched
     by `host_after` is `Lifecycle_Failed`. The reply bytes stay valid either way.

## Interruption and selection rules

* Reads, exports, denied or failed calls, an unchanged camera, empty batches and unavailable
  history keep the active gesture, its token and its eventual release.
* A publishing command wins over a preview; the interrupted gesture is discarded by the
  controller, surviving IDs stay selected (moved or not), new IDs are not selected, undo does
  not restore lost selection. A release processed first commits before JSON sees the document;
  an orphan native release afterwards is ignored.
* A camera change cancels pan/drag/draft without committing, also in read-only. Camera changes
  alone do not invalidate generation tokens.

## CLI (cli/main.odin)

`window-commands [--read-only] [--] PATH`. `parse_args` rejects duplicate or unknown options,
an empty path and extra operands before any IO (exit 2). One real headless host
(`win.host_make` with the flag, `win.host_open_path`, `win.host_resize(HEADLESS_METRICS)`,
`defer win.host_free` even after a partial open) for the whole stream. Input is read with
libc `read` in chunks; each LF-terminated line (CR before LF removed) and a final
unterminated line goes through `process_line`; one compact JSON object is written and
flushed per line before the next read. Successful bridge JSON is embedded under `result`
(`{"ok":true,"result":...}`, plus `"fault"` when present); failures are
`{"ok":false,"disposition":...,"reason":...}` with `"error":<cmd.encode_error>` or
`"status"`. If the diagnostic cannot be allocated a static line is written. SIGPIPE is
ignored so a closed pipe is a write error. A failed write exits 1 and never replays the
command. Exit 0 at EOF; 1 for startup, stream or fatal host failure. Never enters
`window.run`, Metal, save, file rewriting or file creation; editable mode only changes memory.

## Tests (dispatch_test.odin)

All on real headless hosts. `run_json` takes the public `execute` on the process main thread
and `run_admitted` on harness workers; `test_off_main_rejected` proves the gate from a real
worker thread. Covered: classification and the permission matrix (each bit independently),
argument grammar and line trimming, every admission rejection (nil, busy, saving, failed,
closed, partial, detached, stale generation, mismatched epochs), read-only policy with state
snapshots, duplicate and escaped keys, malformed input, the design's writer-ordering table
(x 40/60/65/60/40/60/65, generations 1–7, clean at 5), branching, JSON during a drag with a
stale release, failed/denied/empty calls keeping the gesture, selection intersection after a
delete, camera synchronization and native hits under the staged camera, camera cancelling a
pan in both modes, export/baseline/IO-count invariants, results outliving the host, an
allocation-failure sweep over five request kinds on a failing allocator (exact pre-state on
every failure, retry succeeds), generation exhaustion, overlay exhaustion, and the driver line
formats. Not yet covered by a test: forced canonical-comparison failure after commit, forced
demand exhaustion (`Fault.Lifecycle_Failed`), label drafts, export SVG byte comparison against
an independent fixture, and a process-level CLI run (use the build in the checks below with
piped input).

## Proofs and replay

* `Commands.lean` models admission/permission facts, the decoded kind, preparation outcome,
  document, ordered stacks, bounded generation and camera, and proves the properties listed in
  its header (denial without admission, read-only exclusion of the three writers, inertness on
  failure, read/navigation preserve the document, exact generation successor iff publication,
  monotone and bounded, maximum generation and unavailable history unchanged, fault
  independence, composition with authorized native commits). It assumes decoder agreement,
  serialization and the bridge commit semantics; it does not cover memory safety, wire
  encoding, selection/gesture rules or display.
* `commands.qnt` records the op and inputs in each post-state (`op = "init"` first), keeps
  pre-state ghosts, and checks `safe` independently of the transition functions: permission,
  one generation step per publication with the exact history relation, camera isolation,
  stale release, gesture interruption and preservation, selection survival, clean, damage
  (`dd`). Eight witnesses (`*_run`): writer ordering, JSON first, branch after undo,
  duplicate-key denial, camera interruption, close during capture, read-only, detach. Native
  actions are enabled only for live editable hosts and keep the press inside the 400x300
  canvas; native keyboard history and detach are enabled only without a capture. Those are
  model restrictions to avoid asserting unverified controller behavior, not claims.
* `replay/main.odin` builds a fresh real headless host per trace and applies only decoded
  `op`, `a`, `b` through production entry points (`host_pointer` with points derived from the
  actual box and camera, `win.dispatch`, `lc_close`, `controller_detach`, `wc.execute`).
  It reads real state back (phase, binding, revision content, both stacks in order,
  generation, controller camera, capture, selection, clean, parsed baseline, demand and display
  deltas, reply disposition) and compares ghosts from the actual pre-state. The model's preview
  offset `drag` has no observable and is not compared. It compares initialization and every
  step; the 100 x 60 counts and witnesses are enforced by the Raven runner invocation.

## Known limits and decisions

* The fixed-width Odin `Probe` is read from `win.probe_of` and the camera is installed with
  `input.controller_set_camera`; no sibling code was changed to make that possible.
* A zero-length release (press and release without movement) is not modelled: the replay
  never issues it, because commit-on-zero-delta behavior of the controller was not verified.
* Native gestures are modelled for editable hosts only; read-only press/selection semantics
  were not verified.
* `overlay_blocked` rejects some calls that would have been no-ops.
* The write path uses `write(2)` per response; EINTR on a write is treated as a failed write.

## Replay regression

The camera regression in `tests/regression/window-command-camera.itf.json`
covers a JSON object containing literal braces in the replay formatter.
The independent ordering witness alternates keyboard and JSON history
commands and checks both stack directions. The gate replays 100 generated
histories in addition to the eight deterministic scenarios.

## Round 2 (review.md findings)

Status: **edited, not compiled or run in this step** (the shell refused every command that
needed approval, including `odin version`). The commands in tests.md must be run first.

| Finding | Change |
| --- | --- |
| 1 High: `busy` cleared directly | `dispatch.odin` enters with `win.host_enter` and leaves with `win.host_leave`; see step 3. New `test_unwind_flushes_coalesced_host_work` covers title, redraw, resize on success, bridge failure, decode failure and a busy refusal. |
| 2 Medium: no-op escaped test, missing matrix tests | `independent_test.odin` now uses real `cmd`, `undo`, `export_jsonl` escapes; duplicate line removed. New `acceptance_test.odin`: demand exhaustion (`Lifecycle_Failed`), label draft kept then cancelled by a write and by a camera command, read-only with both stacks populated plus REDO, empty batch, zoom, fit and a nested decoy, export during a drag preview, stale gesture token, suspended and deferred damage, `reply_line(nil)`. |
| 3 Medium: replay | `replay/main.odin` checks the reply payload per op (`changed` against publication, element id in reads, `Decode_Error` for `jbad`, no body on rejection), `h.capture == (drag.kind != .None)` and `host_single_authority` on live bound hosts, and accepts `jmove` 1..5. `commands.qnt` weights native down, drag and up twice and fixes the duplicate-key comment. |
| 4 Low | Test files carry `#+test`. `parse_args` rejects anything after PATH. `reply_line(nil)` is the static line. CLI read and write retry `EINTR`. `Commands.lean` adds `writeBits` and three theorems tying the three permission bits to `mayWrite`. |

Replay build uses `-vet -vet-packages:main` (the unscoped `-vet` fails only inside
`vendor/raven/quint-odin`, fixed upstream separately).

Residual limits: the canonical-comparison failure after commit, `undo_len`/`redo_len` at
`max(int)`, `Partial_Host` with a missing owner bit, a mismatched catalog pointer, a
`reply_line` OOM fallback test through the public path, connector survival in the selection,
noncanonical `host_open_path` baseline, and native undo/redo inside the Lean `Act` model are
still not covered. The new `capture_sync` replay check is an unverified assumption: if a
close or detach legitimately leaves `h.capture` set, the replay will report that field.
