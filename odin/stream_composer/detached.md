# Detached stream composer

Initialize a zero Composer with init, an Options value and two long-lived
allocators. Supply reliable storage for the second allocator. It backs the
height maps and the rich input bridge queue. Keep the handle at one address
until destroy. Calls are serialized on the host thread.

Configure logical bounds, the ancestor clip, current window metrics and the
active flag. The history gets the upper half of the drawable pixels. At an
odd height the input gets the extra pixel. When the gutter covers the text
area the pane suspends input. Wheel routing uses the hovered pane.

Use insert_text for editor insertions and deliver for IME updates. The latter
uses UTF-16 ranges in the projected line and ime.MISSING when omitted. An
idle Code commit with a missing replacement and a hard break bypasses the
single-line session as one recorded edit over the selection; explicit
ranges and active composition keep the session refusal. The
code engine delegates to mac/sync and the rich panel to rich_editor.Bridge.
Cancel restores the original text. Moving focus to history resolves a mark.
Command-Return consumes the shortcut while composition is active. A successful
send returns submitted and an ID that can be zero. The sink observes the new
user entry and a fresh input. Use clone_event inside the sink for retention.
Mutating the same handle from the sink returns Busy.

Post assistant chunks to the owner thread. Start each reply with start_stream
and use its ID with append_stream and finish_stream. Check both the applied
flag and error. Bind outstanding tasks to a handle incarnation, since a new
owner starts at ID zero. Copy text before passing it to another thread.
For a full independent history, call snapshot with a zero stream.Stream and
release it with stream.stream_destroy.

## Verification

From the checkout root with .raven/raven built, run

```sh
mise exec -- python -B odin/stream_composer/tools/check_notification.py
mise exec -- python -B odin/stream_composer/tools/verify_replay.py
```

The replay checks both editor modes against two simultaneous owners with a
one-insertion undo domain, four messages per owner, byte-exact text, selection
at the end, IME mark and unmark, focus, event order and close/reopen.
Phase one fails the first allocation of a send. Phase two targets entry_new
inside the stream after its internal draft write. Every action compares the
previous and resulting views. Redo content comes from the observed pre-undo
draft and is checked on redo. The harness checks expected lengths before
running the generic trace driver, which also supports reduced traces.
Coverage includes six directed traces and 50 traces each for seeds 42 and
137. The selection trace covers directed whole-entry selection, reversed
selection, select-all, LF-joined copy, an invalid target and left affinity
after a later append. Corrupt field, action and result controls run between successful passes.
The checks require zero leaks and bad frees.

To run the integrated checker’s Quint inventory independently, provide a fresh
absolute evidence directory under `.raven` and run `python3 -B
odin/stream_composer/check.py --quint-stage`. This executes the same trace
and failure-control checks as the integrated path; it does not publish a
manifest or establish replay and native acceptance. The runner’s private
scratch directory is created under the checkout-specific build root from
`scripts/odin_paths.py`; where a sandboxed worker cannot write there, it
falls back to a private run directory under `.raven` for that run only.

The audited proof and its mutation controls, and the vector adapter and its
controls, also have standalone entry points: use `--lean-stage` or
`--vectors-stage` with a fresh absolute evidence directory under `.raven`.
These run the same stages as the integrated checker and publish no manifest.

Run `python3 -B odin/stream_composer/check.py --deps-stage` with a fresh
absolute evidence directory under `.raven` to execute the integrated source
closure, public/private visibility, direct import and linked-library checks.
This stage does not publish a manifest or establish native acceptance.

Run `python3 -B odin/stream_composer/check.py --replay-stage` with a fresh
absolute evidence directory under `.raven` to run the integrated replay gate
independently, including its Quint inventory and corrupt-input controls. It
does not publish a manifest or establish native acceptance.

For a worker/device split, compile the native mutation controls with
`EMAKI_STREAM_COMPOSER_EVIDENCE=/absolute/fresh/.raven/path python3 -B odin/stream_composer/check.py --compile-native-mutations`.
On the verification device, use another fresh evidence directory and run
`python3 -B odin/stream_composer/check.py --native-mutation-handoff /absolute/worker/evidence/native-mutations`.
The handoff requires the same checkout source fingerprints and exact compiled
binary inventory; it executes clean, mutant and restored controls. Both
evidence directories must be below this checkout's `.raven`. This standalone
control does not publish an integrated manifest.

This is detached input verification. It does not establish native AppKit
selector routing, candidate window placement, pointer selection, actual
Metal presentation, pending frame retirement or the complete acceptance
suite in design.md. Keep these open for integration review.

The ordinary native test inventory can also be handed off: run
`--compile-native` with fresh evidence on the worker, then run
`--native-test-handoff /absolute/worker/evidence/compile` with fresh evidence
on the device. The device checks source and executable fingerprints before
and after the tracked test run. This does not establish native window or pixel
acceptance and does not publish a manifest.

The checked package builds can be run separately with `--debug-stage` or
`--speed-stage` and a fresh absolute evidence directory under `.raven`. Each
uses the integrated inventory and does not publish a manifest.

Run `python3 -B odin/stream_composer/check.py --native-stage` with a fresh
absolute evidence directory under `.raven` on the verification device to run
the same compilation, tracked native tests and window smoke as the integrated
path. A worker without Metal should use `--compile-native` instead. Neither
path publishes a manifest or establishes the remaining pixel and lifecycle
acceptance requirements.
