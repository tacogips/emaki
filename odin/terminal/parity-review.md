# Terminal parity review

Reviewed on 2026-12-20 against `crates/emaki-core/src/term.rs` and
`crates/emaki-gpui/src/term_view.rs` at Rust baseline `69374795`.
The two rows cover the editable shell line, immutable transcript and native
view. They do not imply PTY support, a persistent shell or full VT emulation.

## Shell and input

- [Session](session.odin) and [editing](edit.odin) separate the protected
  transcript from the editable tail. [Key routing](key.odin) allows Vim
  movement through the transcript, returns Insert to the shell line and
  requests word or line Hop. History restores the user's draft.
- [Submission](submit.odin) handles clear and directory changes, freezes a
  request and orders stdout before stderr. Each session keeps its own working
  directory. [Process ownership](process/adapter.odin) moves execution off
  the UI thread. Shutdown joins the worker without a separate join timeout.
- The [initial review](review.md) identified two compile failures and a
  leaked request. [Differential tests](differential_test.odin) now convert
  random bounds to u64. [Integration tests](integration_test.odin) use a
  distinct submission status and destroy the owned request. The consumer passed.
  All 56 core tests passed in both build modes. The Rust SGR oracle
  matched text and byte styles on 1,331 streams across 48,037 splits.

## Native view

[Window hooks](app/hooks.odin), [Hop](view/hop_view.odin) and
[painting](view/paint.odin) share a measured viewport for navigation and
rendering. The view paints the mode, Hop action and labels, selection and
bar, block or underline cursor. [Metal tests](view/gpu_test.odin) check
scene, selection, caret and clipping at 1× and 2×. [Emphasis tests](view/emphasis_test.odin)
measure italic slant and bold coverage. The [third review](native_notes/review-r3.md)
records the original follow-ups.

## Evidence

- `mise run verify:terminal-core` and `mise run verify:terminal-native`
  audited 92 and 98 Lean theorems. All 8 core and 14 native named traces
  replayed, followed by 100 generated traces per model. Altered observations
  failed at submit step 7 and start step 5 respectively. Both baselines
  replayed again after restoration.
- `mise run test:terminal-native` ran 28 process, 46 view and 17 application
  tests per mode, plus 30 process fixture tests.
- `mise run smoke:terminal-native` passed with Metal validation on macOS.
  It exercised Japanese composition, selection and copy, 36 Hop labels,
  resizing, pointer drag, wheel and a settled frame after job completion.
  The smoke uses an in-memory clipboard and a simulated worker.
- The full `mise run test` passed at `7853368`. The terminal packages and
  Rust oracle are unchanged through `9fb4dc4`. The terminal-specific gates
  also passed with Gekko `da036b6`. The older full run used Gekko `95b79d5`.
