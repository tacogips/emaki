Use the file reading and editing tools for this step. The separate verify command runs the compiler, Raven, Quint and Python in the pinned mise environment after the test step. Do not run shell commands or request shell approval in this step. Compiler access is unnecessary for writing source files. Leave unexecuted checks explicitly pending. Never use a status report as a substitute for source edits.

Start by reading design.md and design-review.md. Write types.odin and registry.odin first, then complete host.odin, pdf.odin, markdown.odin, the consumer and proof artifacts. On retries inspect the latest verification diagnostics and fix the failing source.

Read .riela/workflows/element-host/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work under odin/element_host/ only.

Implement the approved design, proofs, replay, and executable gates. Repair failed verification and review issues. Preserve independent tests. Write implementation.md.
