# Composing a native frame

Attach one Gekko renderer on the owner thread and configure the composer
with the current logical bounds, ancestor clip, complete metrics and focus.
Forward pointer events and scrolling after refreshing geometry. A press
in the history role column leaves focus unchanged. Selection follows the
original pane across the divider until release, focus loss or resize.
A Shift press keeps the directed anchor. History endpoints use UTF-8 byte
offsets in complete entries, even when only a row segment is painted.

Call encode_frame first on the target. On an encoding error abandon the
uncommitted buffer. Busy requires retry after retirement or geometry change.
Once input encoding starts, release_frame can run even if encoding fails.
On success keep the ticket and reconcile outside the issuing draw. Call
discard_frame only with proof that this ticket's command buffer was never
submitted. A delayed completion cannot establish this. For a submitted
frame call service until retirement, retaining the composer, renderer and
media throughout. Service can return Busy while completion is pending.
Drain outstanding work before detach_renderer and destroy.

The finite example runs code and rich modes in separate AppKit processes.
It forwards pointer and wheel events, drives text delivery from a timer
and checks callback order and final GPU counters. The fixture tests exercise
discard and retry, multiple sends during a pending frame and readback at
two scales. Native first responder, key equivalents, IME candidate placement
and real focus loss still require separate integration tests.
