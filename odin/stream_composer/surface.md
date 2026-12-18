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

## Native input

Use Gekko Text_Client mode with install_input. After attach_renderer,
bind the borrowed window and view with attach_input. Forward actual
focus via configure and consult input_error for callback failures. Call
detach_input before detach_renderer while the borrowed view is live.
The owner and attachment serial are stored on the instance. A successful
send binds the fresh draft and advances the serial. A failed transcript
update restores the previous binding. Selectors check the live session,
key window and first responder. History hides the draft from text queries.

Run odin/stream_composer/tools/native_smoke.sh from an unlocked macOS
desktop. It builds the finite example under .raven and opens each mode
through Launch Services with Metal validation. A direct CLI launch can
lack key window status and cannot establish this result. Success requires
an explicit marker after close, GPU settlement and owner destruction.

Its resize step awaits the metrics published by the next frame cycle
through the resize hook rather than trusting the cached metrics in the
same tick as `setContentSize`.

The example sends synthetic NSEvents and text-client selectors to its own
AppKit view. It checks a Japanese mark and commit, repeat suppression,
an injected failure inside stream entry creation after rebinding, keypad
submission, printable input through keyDown, duplicate fallback with a
nonempty next draft, backward deletion, selection, history query refusal
and detached range refusal. Fixture tests cover discard and retry, pending
sends and two-scale readback.

Code queries measure the current shaped row and map projection-local
UTF-8 offsets back to the document. Rich queries use panel layout. Both
clip the first fragment in logical points and convert the AppKit view
through window to screen. The probe round-trips a Japanese caret through
firstRectForCharacterRange and characterIndexForPoint before commit,
after rollback and on a fresh binding. It rejects stale metrics, a clipped
caret, a point over history and an inactive draft.

The Vim launch enables the editor controller explicitly. Normal mode
rejects unsolicited insertions. The smoke probe enters Insert, types,
returns to Normal, deletes and undoes. During composition the first
Escape cancels the mark and leaves Insert active. The next unmarked
Escape returns to Normal. The host keeps Ex commands local and performs
no file or quit actions. Each smoke mode has its own application identity
so Launch Services can activate each new window independently. A visible
system IME candidate panel and physical keyboard input remain unverified.
