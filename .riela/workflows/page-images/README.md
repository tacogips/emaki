# Image deck and OCR sidecars

Run from Emaki with the pinned toolchain and initialized submodules.

```sh
mise run build:port-raven
sh .riela/workflows/page-images/prepare.sh
python3 -B .riela/workflows/page-images/routes.py
python3 -B scripts/riela_terra.py page-images
```

Astra designs, Neon reviews the design, GPT 6.1 Terra implements and tests.
The command node runs native tests and the package checks. Neon reviews
the evidence and returns any findings for repair. Inspect the last
session result and require explicit acceptance. The route tests exercise
success, repair after rejection or failed commands, and budget exhaustion.

For any migration loop using this node layout, invoke the wrapper from
that project's root using the path to Emaki's script. By default it copies
the definition into a private directory under `.raven` and replaces Sonnet
implementation and test nodes before the first launch. Use `--sonnet-first`
to opt into the original workflow and quota retry. To monitor a live
JSONL writer, add `--watch PID --log .raven/file.jsonl`. The wrapper
waits for the writer to exit. If a Sonnet implementation or test step
fails with an explicit usage-limit diagnostic, the wrapper copies the
workflow under `.raven/<session>-terra`, changes only Sonnet workers to
Codex GPT 6.1 Terra, then starts a new session at the failed step. Source,
design and review files stay in the same checkout. Agent chat history
is not copied. The retry directory prevents duplicate launches for that
session. Other errors, a generic 429, cancellation, and step budget
exhaustion require separate handling. Plain `riela workflow run` does
not install this monitor.
