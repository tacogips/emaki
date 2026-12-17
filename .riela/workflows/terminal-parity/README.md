# Terminal parity and finding closure

Read AGENTS.md, Odin and Raven skills. Compare git show 6937479:crates/emaki-core/src/term.rs and crates/emaki-gpui/src/term_view.rs at the same revision with current odin/terminal and tests/terminal_oracle. Scope edits to those directories only. Put new reports in odin/terminal/parity. Preserve historical reports, checks, workflow, submodules and compiler settings. No commits. No dependency changes. Use only public Gekko APIs. No real user shell commands through the terminal, no external network or user data. Use deterministic fixtures and the existing fake runner for native smoke.

Independent re-evaluation is needed because odin/terminal/review.md and emphasis/review.md rejected earlier revisions, native_notes/review-r3.md is conditional and subsequent commits changed the code. Trace every blocking finding, including all eleven emphasis findings, to current code and tests. Check original terminal features, in particular prompt protection, history and draft restoration, Unicode edits, cwd and command behavior, ANSI streaming, native IME, Hop, Vim, keyboard, selection and caret, viewport scrolling and real glyph presentation. Identify actual user-visible omissions and correctness gaps. Preserve intentional Odin improvements. No PTY expansion. Previous reports are evidence leads only.

Design an explicit acceptance matrix and any needed fixes. Review the design before implementing. Fix open issues in production and add focused regressions. If behavior already passes, document evidence and add only meaningful missing tests. Use Lean with audited dependencies for algorithms and Quint Rust directed plus randomized replay against production for state changes. Check exact pristine, failing mutant and restored outcomes. Do not weaken checks, modify fixed reference results or rely on a broken baseline. Run relevant Odin tests with memory checking in both modes. Isolate temporary files per AGENTS.md and use .raven for binaries and evidence.

The verify node runs the actual suite and writes a pointer .raven/terminal-parity-check.log to fresh evidence. Inspect it on failure. Test and implement nodes must address prior findings before retry. Review only after successful verification. Independently inspect each log, emphasis manifest, all original findings and the code. Explicit approval requires real native window success with Metal validation, no leaks, required controls and no missing behavior. Leave any unresolved issues explicit. Do not mark ODIN-PARITY.md.

## Coordinator-maintained verification

The implementation and test workers may edit only the two directories above.
For the historical scope audit, retain 37a9509 as the comparison point. The
coordinator has checked and retained the following infrastructure on this
integration branch. Review their effects on the evidence independently.

- 05f8076 pins Gekko f36072a for fractional text positioning. The emphasis
  checker matches that commit and the SHA-256 of text/emphasis.odin and
  records styled.odin and raster.odin alongside it.
- Through b6217d9 the mise tasks add startup, Hop, splice, strip, view/host
  replay and sensitivity checks. The workflow verifier hashes its inputs
  and checks the Lean decision counts. Preserve these controls.
- 7b4b938 changed the worker assignment. d9969c5 added measured image
  lifetime checks with Metal validation, memory tracking and both modes.
  Inspect tracked-images-none.log and tracked-images-speed.log for E3.

The verifier now runs the original seven tasks, both tracked-image checks,
the P2 view and host replays, P3 sensitivity controls and P4 full mise test.
Require fresh evidence from one unchanged source tree. Check each command's
exit and log, including each domain's 100 distinct varied inputs and the
three clean, mutant and restored sensitivity outcomes. A successful check
does not waive outstanding rendered-output, behavior or coverage findings.
Reject any new scope drift and report verification defects to the coordinator.
