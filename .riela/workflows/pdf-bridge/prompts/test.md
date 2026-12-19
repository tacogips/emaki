In this Codex step, perform file operations only. Use the local shell for file listing, searching and reading, and apply_patch or local file edits for writing within the assigned scope. This is how Codex performs the file-only work described in the workflow README. Leave all builds, tests and verification to the independent command gate. No network, git writes or permission changes. The separate Riela verify step runs the executable checks after test. Treat execution instructions below as requirements for those checks. Read the latest verification log and review on retries. Preserve all required checks and report any unexecuted results as pending.

Write executable tests and repair coverage gaps in the allowed files. Use the last failed case to add a regression when appropriate. Leave pass or fail decisions to the verify command.

Read .riela/workflows/pdf-bridge/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work under odin/pdf_bridge/ only.

Add independent numerical, counterexample, allocation failure, ownership and replay tests. Do not edit design.md, proofs/PdfBridge.lean or bridge.qnt. Write tests.md with reproducible evidence. Do not modify production.

Use only your assigned Codex model. Never launch other agents, commit, push, or edit workflow routing. Keep existing verification and negative controls. Preserve unrelated changes. Follow the step output schema exactly.
