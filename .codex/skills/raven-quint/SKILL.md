---
name: raven-quint
description: Specify transitions in Quint and reproduce ITF divergences in Odin.
---

Write the invariant independently of the implementation. Record the operation and
all inputs in the post-state, using op = "init" initially. Check with
`mise exec -- raven-quint check` and the package's model check. Add typed dispatch callbacks
in replay and compare every observable after initialization and each action.
Never populate actual outputs from expected fields. Run the package's replay and
retain the failing ITF path and seed. Use `raven-quint shrink INPUT NEW_FILE` for
deterministic step failures. Replay the shortened file before and after fixing
the implementation and keep it as a regression case.

For typed models, use Raven's lease example under `vendor/raven` as a reference. Map every input
and observable to its Quint declaration. Run `mise exec -- raven-quint codegen
PATH/TO/MODEL.json` after editing the schema. Review the generated
types and adapters, then use `check-codegen` with the same manifest to detect drift.
Use the Driver callbacks to apply only decoded inputs and compare actual fields
with the expected state. Copy borrowed strings and collections before retaining
them across steps. Run the package's native tests and replay. For a typed
failure, pass the compiled failing runner to `shrink INPUT NEW_FILE --runner BIN`
and verify the reduced trace also passes under the corrected runner.
