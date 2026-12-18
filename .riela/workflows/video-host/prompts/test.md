Use file reading and editing tools only in this step. Do not invoke the shell or request command approval. The separate Riela verify step runs the executable checks after test. Treat execution instructions below as requirements for those checks. Read the latest verification log and review on retries. Preserve all required checks and report any unexecuted results as pending.

Write executable tests and repair coverage gaps in the allowed files. Use the last failed case to add a regression when appropriate. Leave pass or fail decisions to the verify command.

Read .riela/workflows/video-host/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work under odin/video_host/ only.

Add independent numerical, counterexample, allocation failure, ownership and replay tests. Do not edit design.md, proofs/VideoHost.lean or host.qnt. Write tests.md with reproducible evidence. Do not modify production.

On retries, update the existing focused regression tests. Add a new test only for an uncovered behavior. Do not append a new pass-numbered file or duplicate historical transcripts. Record evidence relative to .raven. A native crash is a failure and must be diagnosed without removing live playback or loosening any assertions.
