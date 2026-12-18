Use file reading and editing tools only in this step. Do not invoke the shell or request command approval. The separate Riela verify step runs the executable checks after test. Treat execution instructions below as requirements for those checks. Read the latest verification log and review on retries. Preserve all required checks and report any unexecuted results as pending.

Write executable tests and repair coverage gaps in the allowed files. Use the last failed case to add a regression when appropriate. Leave pass or fail decisions to the verify command.

Read .riela/workflows/reader-interrupt/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work within the odin/media_playback/ package under the README scope.

Add independent numerical, counterexample, allocation failure, ownership and replay tests. Do not edit design.md, proofs/ReaderGuard.lean or interrupt.qnt. Write tests.md with reproducible evidence. Do not modify production.

All reports, design and proof files are in odin/media_playback/reader_guard/.
