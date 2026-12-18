# Resolving old requirements in the Odin migration

Use [the project plan](README.md) for delivery order and pins. The
[review index](gates.tsv) lists body line ranges across all seven pinned
trees. Open the original blob at each range and read the surrounding
section. The columns flag possible concerns, including rejected alternatives
and examples. A dash means the pattern found nothing. Review that source
through its project inventory even if every column is empty. The index
does not measure implementation coverage.

The index contains 2,185 paths, including six empty markers in the four
local inventories and 22 Gauge visual assets. Companion inventories omit
empty markers. The counts below are files with at least one text match.
One file may contribute to every column. For example "focus" can describe
a project priority, so interaction counts require manual triage.

| Tree | Paths | Recovery | Ordering | Lifetime | Authority | Interaction | Resources | Fidelity | Scope |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Noko | 369 | 170 | 211 | 199 | 310 | 197 | 229 | 148 | 318 |
| Riela | 1117 | 324 | 461 | 404 | 500 | 507 | 421 | 505 | 555 |
| Gauge | 130 | 32 | 65 | 30 | 63 | 36 | 66 | 56 | 66 |
| Emaki | 275 | 28 | 71 | 79 | 40 | 144 | 47 | 95 | 148 |
| Bukko | 144 | 19 | 72 | 62 | 34 | 70 | 65 | 57 | 119 |
| Soko | 57 | 15 | 36 | 21 | 39 | 13 | 38 | 15 | 43 |
| Music Things | 93 | 3 | 2 | 2 | 5 | 14 | 64 | 83 | 80 |

## Which checks travel together

| Column | Minimum test when applicable |
|---|---|
| recovery | Interrupt before and after commit. Reopen twice and compare visible state and durable effects. |
| ordering | Deliver the same result twice, then an older one after a replacement. Verify one publication in the specified order. |
| lifetime | Cancel while work is in flight. Close the owner and deliver the final callback. Check ownership, leaks and queued redraws. |
| authority | Deny a route before dispatch. Inspect launch count, visible error and logs using synthetic secrets. |
| interaction | Repeat a gesture with clipping, blur, scale change and a Japanese marked range. Check both the screen and the selected bytes. |
| resources | Compare cold and warm paths under the same load. Record limits, observed peaks and behavior at exhaustion. |
| fidelity | Check a known fixture and a deliberately altered one. Record tolerances and their calibration platform. |
| scope | Resolve pending answers against later user decisions. Record a replacement, remaining work or an explicit exclusion with a reason. |

## Decisions that affect more than one plan

Paths below are relative to the indicated pinned tree. These are proposed
Odin defaults where the historical questions were still open.

### Emaki and Gekko

* Follow the accepted gesture behavior in `design-docs/user-qa/carousel-strip-drag-pan-qa.md`.
  Capture eligible buttons at press, replay one complete click on a valid
  sub-threshold release, suppress it on a pan or cancellation. Test plain
  right and Alt-left independently from text selection. Do not reproduce
  the Rust struct literal constraint.
* Combine `gpui-port-qa.md`, `pdf-strip-qa.md` and `rich-text-qa.md`.
  Use replaceable native media sources and a separate PDF adapter. Missing
  video must retain a poster and disable playback with a reason. Invalid
  page selectors produce a fallback card. A consumer that uses neither
  feature must build without either decoder. Keep plain clipboard fallback
  with U+FFFC for embedded elements. Verify host table edits and undo,
  page decoration and hit testing after a reflow.
* For `space-qa.md` keep a separate spatial model with one deterministic
  depth order for hit testing and painting. Test overlapping editable planes,
  equal depths, cyclic overlaps, camera rotation and connector occlusion.
  Keep GPU implementation details inside Gekko.
* For syntax, Vim and the two web host plans compare incremental output
  against full recomputation after multiline edits. Measure the same input
  on candidate engines before adding a grammar dependency. Verify host
  keymap overrides, dirty-file refusal and command dispatch in a native
  consumer. The previous browser bundle and generated bindings can retire.

### Bukko and Emaki

* `design-docs/user-qa/pending-tag-hub-canvas.md` B1 accepted a synthetic
  Replace label. Require a real entry key, overwrite a multibyte character,
  leave the mode and undo in a Bukko editor. Compare the status and cursor
  with the actual Emaki state after every action.
* Include system tags and park empty hubs deterministically. Use explicit
  note links only. Spotlight a directly linked node without filtering the
  graph or lighting every page of the source book. Replay selection from
  all three entry points, toggle off, restart and check visibility. Keep
  retrieval edges independent of canvas display.
* For `pending-performance.md` first measure page-cache touches. Draw flat
  minimap page markers while retaining covers and image notes. Verify idle
  frames leave cold pages evictable. Measure startup cache trim against the
  historical 50 ms trigger at capacity. Compare read wait under index writes
  before adding another connection. Run time budgets separately on a fixed
  host and retain deterministic work-count checks in the normal suite.

### Noko, Miko and Gauge using Riela as a reference

* Apply Riela's `design-step-deadline-and-retry-policy.md` to durable runs.
  Charge attempts and backoff to one persisted deadline. A restart must
  not grant a fresh budget. With a fake clock, test a retry delay ending
  exactly at expiry. A timed-out write with unknown effects requires
  reconciliation before another attempt. Keep independent siblings running.
* Combine `design-command-failure-diagnostics.md` with
  `qa-open-model-provider-routing.md`. Report the operation, selected
  transport, attempt, stop reason and effect certainty through inspection
  and execution. Allow cleartext only on loopback fixtures. Reject a
  mismatched proxy before launching. Confirm fake tokens never appear in
  diagnostics. Miko owns transport, Noko owns admission and durable state.
* Gauge reads provider usage independently of Noko. Compare a rotated
  source and a login refresh with a clean import. Delay an old-account
  response past a switch and verify that neither totals nor tray state
  change. Keep prior values visibly stale on refresh failure. Test logout
  and restart with a synthetic profile. The visual rows have no text ranges.
  Use the 12 remote-machine screenshots in order to check totals, breakdowns,
  machine, model and agent filters, stale state and recovery. Compare visible
  information and operations independently of historical branding.

### Soko, Hako and Music Things

* Split Soko's `audit-plan-0` through `audit-plan-6` by surviving behavior.
  Retain dependency and proof checks, signed client vectors, storage
  containment, cancellation and end-to-end recovery. The packed threshold,
  derivative keys and Darwin sendfile framing in `qa-storage-defaults.md`
  do not apply to the simple filesystem adapter. For an interrupted import
  verify Hako indexes only committed documents and recovers after rebuild.
* Resolve `pending-airwindows-batch2.md` Q1 and
  `pending-airwindows-batch3.md` R1 together. Freeze each batch's expected
  identities, assert unique registration and exact union across batches.
  Measure fixture bytes per batch and in total. The old 110-name equality
  and global 1.6 MB limit cannot validate the expanded catalog. Reject a
  missing effect, a duplicate and a mismatched fixture independently.
* Follow `pending-behringer-oss-ports-batch1.md` for audio calibration.
  Compare numeric control semantics independently of SDK formatting.
  Exercise streaming pitch shift with uneven chunks, flush and reset.
  Check the historical Libm 1e-6, TSF and STFT 1e-5 and SMB 3-LSB bounds
  on the calibration host before applying them to other hardware.
