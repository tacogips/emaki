# Public catalog replay

Read AGENTS.md and the local Odin package, Raven Lean and Quint skills.
Read tests/catalog-view/design.md and design-review.md, especially the
entire Quint and public replay section, evidence protocol and regressions.
Read the actual consumer, public APIs, existing check.py and test_gate.py,
odin/pdf_cache/withdraw_integration.md and the two pinned Rust files in
.raven/reference/page-catalog. All obligations of the reviewed replay
design apply. The other native, cache and overlay gates remain independent.
A replay approval must never turn the full catalog gate green by itself.

Keep production code, vendors, workflow and existing checks intact. Work
only under tests/catalog-view. Use replay-spec/ for design, Replay.lean
and reports, model.qnt for the model, replay/ for the external Odin driver,
and check.py and test_gate.py for verification and controls. Use scoped
temporary directories and Raven evidence as in AGENTS.md. No git changes
to the index, commits or publication. Read prior findings on every retry.

Design the independent finite model, observable mapping and barrier protocol.
Prove nontrivial stale generation and frame conservation invariants in Lean
via Raven and bind them to concrete witnesses. Include every named
scenario in the approved design. Exercise the real worker with bounded
barriers, same-key replacement before old polling and retirement after
slot reuse. Never set expected state in production or substitute a mock
cache. Check payloads and state at init and after every operation.
Keep evidence for every action and real witness. Reject malformed and
truncated traces. Use the approved seeds, trace counts, depth and the
Rust evaluator with no fallback. Independently vet the same runner sources.
Exercise pristine, precise negative and restored controls for field and
lifecycle faults. Keep any minimized failure under tests/catalog-view.

Add stage_replay(g) to check.py. Invoke it in the ordinary full gate before
the pending requirements. Preserve the existing failure for outstanding
catalog work. Add a distinct --replay-only mode for this workflow. In
that mode use the existing Gate, stage_tools and stage_audit and run
stage_replay with identical checks. Clean only its own scratch. Exit
nonzero on a failure or missing witness. Use the CATALOG_REPLAY_EVIDENCE
directory supplied by the coordinator to retain command logs, seeds,
trace hashes, coverage, actual stage output and a final manifest.json.
Set complete true and failures and skipped to empty arrays only on success.
Set stages to a mapping with exactly lean, witnesses, random, replay,
worker, vetted, closure, mutations. Each value must be a distinct nonempty
log path relative to that directory. No symlinks. Check the implementation
against the complete real evidence before approval. The verifier separately
runs test:pdf-reader and verify:packages. See .raven/catalog-replay-check.log.
Do not weaken any acceptance rule or repeat an incomplete check without
implementing the next missing dependency.
