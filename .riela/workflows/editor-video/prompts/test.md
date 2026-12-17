Read .riela/workflows/editor-video/README.md in full first. Implement and execute independent tests and check.py as specified, fix test defects without weakening checks. Write odin/editor_video/tests.md.

Progress the actual runner every visit. The old check.py unconditionally
fails after validating the evidence path. Connect the implemented stages
to real commands and validate their outputs. Build the next missing runner
on each retry, starting with the deterministic decision tests, proof vectors,
Rust Quint traces and production replay. Keep missing or failed stages red
and never publish an incomplete success manifest. Run the new tests before
the parent suite. If a worker has no GPU, preserve that failure and keep
implementing independent stages. The coordinator runs native checks outside
the worker. Do not submit a report-only retry.
