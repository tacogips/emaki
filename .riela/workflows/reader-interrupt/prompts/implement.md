Use file reading and editing tools only in this step. Do not invoke the shell or request command approval. The separate Riela verify step runs the executable checks after test. Treat execution instructions below as requirements for those checks. Read the latest verification log and review on retries. Preserve all required checks and report any unexecuted results as pending.

Write the implementation and fix defects in the allowed sources. A status report alone does not implement the design.

Read .riela/workflows/reader-interrupt/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work within the odin/media_playback/ package under the README scope.

Implement the approved design, public consumer, differential vectors, Quint replay and executable controls. Treat design.md, proofs/ReaderGuard.lean and interrupt.qnt as immutable. Repair failed verification and review issues. Preserve independent tests. Write implementation.md.

All reports, design and proof files are in odin/media_playback/reader_guard/.
