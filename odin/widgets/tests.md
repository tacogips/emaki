# Widget verification

`check.py` runs commands for all ten required stages and publishes a manifest
only when every stage and its evidence passes. Debug and speed run the widget,
paint and external consumer tests and the runnable example. Dependency checks
include the full hook-enabled paint suite. The hook result must belong to that
command and report at least 15 successful tests: the current 13 ordinary paint
tests plus the two hook-only tests. Update this floor if the suite is
intentionally restructured.

`check_test.py` exercises the actual runner with failing commands, missing
executables and invalid evidence, including checks that later commands still
run and no manifest is published. Package evidence requires exactly one
successful, nonempty test summary for each of the three packages; a duplicated
summary is rejected. Its hook evidence controls reject an ordinary
suite count, unrelated command output and duplicate hook command records.
An additional actual-runner control supplies the dependency marker and either
14 results or 15 hook-enabled results. It checks that only the latter
clears the dependency-stage gate, while neither run publishes a manifest with
the other evidence absent.

The paint suite covers serial exhaustion, empty encoding, zero and foreign
tickets, and hook-only encode failure and retirement controls. The external
consumer overflow case checks that a successful label upload precedes a later
capacity failure, then reads back the retained frame. The new controls require
fresh focused hardware execution and coordinator verification; earlier logs
apply to the prior checkout only.

The package-summary negative control also needs execution in the next run.
The test node could not create its log directory under the configured `.raven`
target because the sandbox denied the write; no new passing result is claimed.
