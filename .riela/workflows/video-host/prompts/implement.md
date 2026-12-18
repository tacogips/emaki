Use file reading and editing tools only in this step. Do not invoke the shell or request command approval. The separate Riela verify step runs the executable checks after test. Treat execution instructions below as requirements for those checks. Read the latest verification log and review on retries. Preserve all required checks and report any unexecuted results as pending.

Write the implementation and fix defects in the allowed sources. A status report alone does not implement the design.

Read .riela/workflows/video-host/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work only in the implementation paths explicitly permitted in README.md.

Implement the approved design, public consumer, differential vectors, Quint replay and executable controls. Treat design.md, proofs/VideoHost.lean and host.qnt as immutable. Repair failed verification and review issues. Preserve independent tests. Write implementation.md.

On retries, update the existing focused regression tests. Add a new test only for an uncovered behavior. Do not append a new pass-numbered file or duplicate historical transcripts. Record evidence relative to .raven. A native crash is a failure and must be diagnosed without removing live playback or loosening any assertions.
