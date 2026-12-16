# Implementation and current verification status

Neon approved the implementation after the final verification completed
all 60 commands on the reviewed candidate. See review.md for coverage and
limitations. The retry notes below record intermediate failures and fixes.

The package implements the reviewed registry, host lifecycle, PDF provider adapter and Markdown conversion. The prior verification transcript at `.raven/element-host-_5dvm2mb/commands.log` reported 60 completed commands and all ten groups passing before the independent review and before the changes described below. That result does not verify the current source.

This retry strengthens replay validation of result tags and placeholder contents, checks stale inspection and registry incarnation, exercises CoreGraphics crop and nonfirst book pixels at both scales, checks viewport clipping and obsolete revision dispatch, distinguishes host destruction order, tests provider reentry during acquire and drop, adds multibyte text to offset vector inputs, and extends the allocation sweep with unregister and tombstone overflow/undo scenarios.

The latest verification exited 1 at the replay build: the result-validation switch required `#partial` for the intentionally rejected error cases. Its complete command transcript is `.raven/element-host-03mbs8oq/commands.log`; the workflow transcript is `.raven/element-host-workflow.log`. Before that failure, Lean, oracle vectors, both Odin test modes, the example, dependency checks and Quint completed successfully. The replay switch is now marked partial, and the fault sweep restores its backing allocator before the tracking allocator leaves scope to address the reported vet warning. These edits have not been compiled or run.

The prior independent review remains rejected pending a fresh review. The separate Riela verification step must rerun all pinned checks and publish a complete fresh log with final exit status. Replay, negative controls, mutations, host integration, allocation gate, and `mise run test` are pending for the current source.


The allocation sweep now gives the PDF provider double an allocator-owned per-lease handle, freed on drop. Every injected failure in the registry and PDF scenarios compares retained bytes and observer state before retry; provisional provider leases must balance immediately. Markdown failures likewise check retained bytes before retry and after destruction. These changes await the separate verification step; no checks were executed in this implementation step. The prior complete verification exited 0 with transcript `.raven/element-host-xy_61v2f/commands.log`; it predates these edits and does not verify them.

The subsequent verification exited 1 in `.raven/element-host-workflow.log`, at the lease-drop mutation control. The targeted drop-count assertion failed as intended, and the intentionally missing drop also leaked the newly allocated test lease. The mutation gate now allows that expected leak while still requiring the targeted assertion to be the first failure and the test to finish. A fresh full verification and `mise run test` remain pending; no commands were run in this implementation step.

The latest verification exited 1 at the FIFO mutation control; its complete transcript is `.raven/element-host-kfqreymp/commands.log`, mirrored in `.raven/element-host-workflow.log`. The targeted FIFO assertion failed first as intended, and the mutant also produced 34 leaked key strings and 34 bad frees. The gate now distinguishes that exact signature from the single provider-lease leak expected for the lease-drop mutation, while retaining the first-failure and completion checks. The current edit is unverified: the separate verification step and `mise run test` remain pending.
