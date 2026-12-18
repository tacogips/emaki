Read .riela/workflows/vim-status/README.md in full first. Implement and execute independent tests and check.py as specified, fix test defects without weakening checks. Write odin/vim_status/tests.md.

Complete the independent checks, evidence driver and any outstanding coverage in this turn. Implement checks against production, no test-only substitutes. If a production dependency is unfinished, finish all independent checks and the driver now, make it fail explicitly on the missing API or coverage and hand off a precise list in tests.md. Do not stop after adding the first passing test. On retries work from current files and prior reports.

Work through the remaining acceptance gates in odin/vim_status/check.py in
small increments. Read the current MISSING table and inspect the production
source and the most recent stage logs. Historical reports can predate the
current vectors and replay. First implement the missing mutation controls
using an isolated copy, requiring a passing baseline, a specific failing
assertion from each change and a passing restored source. Then cover the
native pixel, lease and editor paths. Keep incomplete gates explicit until
the checks exist. Record what changed after each increment. Run short
focused tests in this node. The verify node owns the long foreground run
and window activation. If Metal is unavailable to the test worker, keep
implementing the executable checks and let verify run them on the desktop.
