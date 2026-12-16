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
uses UTF-16 ranges in the projected line and ime.MISSING when omitted. The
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
Coverage includes five directed traces and 50 traces each for seeds 42 and
137. Corrupt field, action and result controls run between successful passes.
The checks require zero leaks and bad frees.

This is detached input verification. It does not establish native AppKit
selector routing, candidate window placement, pointer selection, actual
Metal presentation, pending frame retirement or the complete acceptance
suite in design.md. Keep these open for integration review.
