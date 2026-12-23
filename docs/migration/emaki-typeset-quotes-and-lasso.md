# Typeset quote fixture and lasso second-attach assertion

Status: design, awaiting independent review. No implementation, build or test
has run for this document.

## Scope

Allowed edits: `odin/typeset/`, `tests/editable_lasso/workspace/` and this file.
The planned changes touch two test files and no production code, proof, model,
replay, `check.py` or task definition.

## Evidence

Both causes were checked against the current sources. The checkout has no
`ODIN-HANDOFF-*-failure.md` or `verification.log`, so the reported log lines and
the reported `got` string were not re-read.

## A. Quoted emphasis expects one quote too many

Contract ([document grammar](../../odin/typeset/document-grammar.md)): in a
standalone document, each unescaped ASCII quote emits one fixed quote token.

Cause: the fixture is wrong. For `"_x_"`, `doc_inline` in
`odin/typeset/document.odin` emits a token, `inl_toggle` opens emphasis, the
literal `#"x"`, `inl_toggle` closes it, then the second token. The result is
`"#emph[#"x"]"`. Line 45 of `document_test.odin` expects two closing quotes from
a source with one. The strong case `*"x"*` already expects the consistent form.

Invariant A: outside literals, comments, math and URLs, the output has as many
`"` tokens as the source has unescaped `"`, in source order relative to the
span delimiters.

Change, inside `document_punctuation_maps_to_fixed_tokens`:

1. Correct the `"_x_"` expectation to `"#emph[#"x"]"`.
2. Add exact cases, written from invariant A:

| Source | Expected paragraph body | Guards |
| --- | --- | --- |
| `_"x"_` | `#emph["#"x""]` | quotes inside the span |
| `"_x_` | `"#emph[#"x"]` | no invented closing quote |
| `_x_"` | `#emph[#"x"]"` | no invented opening quote |
| `""_x_""` | `""#emph[#"x"]""` | each source quote kept |

Keep every existing case. Add no `@(test)`: `check.py` fixes the count for
`document_test.odin` at 9. `grammar.qnt` covers scan steps, which do not change,
and no Lean theorem covers this emission, so both stay as they are. The native
raster comparison in `document_raster_test.odin` stays unchanged.

## B. Second attach does not compile

Contract: `host.attach_lasso` returns `(Lasso_Handle, Error)`. On a pane that is
already attached it returns a zero handle and `.Busy`
(`odin/workspace_host/lasso.odin`).

Cause: the consumer is wrong. Line 212 of `workspace_test.odin` passes both
results to `testing.expect_value`. The producer's signature and Busy guard are
correct.

Invariant B: a refused second attach changes nothing. The first handle, its
lifetime and its sink stay in force, and the refused sink receives no event.

Change, in `attached_pane`:

1. Declare `other: Seen` next to `seen`.
2. Bind both results of the second attach, passing
   `el.Sink{&other, collect}` so that sink replacement is observable.
3. Require the error to equal `host.Error.Busy` and the handle to equal
   `host.Lasso_Handle{}`.
4. Require `b.lasso.att.lifetime == h.lifetime`.
5. Before returning, require `other.count == 0`. The existing assertions that
   `seen` receives the emissions then show that the first sink survived.

All later assertions stay, including exact text, counts, cancel reasons, pixel
probes, 1x and 2x, and both optimization modes.

This package has not compiled in the reported run, so none of its runtime
assertions are known to pass. A later failure needs its own diagnosis. If the
cause is in `odin/workspace_host/` or another path outside the scope above,
report it as a blocker. Do not relax the assertion.

## Acceptance

Run by the verify step, unchanged:

1. `git diff --check HEAD` and the retained-file and test-inventory check.
2. `mise run --jobs 1 --continue-on-error verify:typeset ::: verify:editable-lasso`.

Required results:

* Every `check.py` stage is PASSED, including `tests` and `controls`, with the
  existing test counts and mutation controls.
* `verify:editable-lasso` exits 0: proofs, bindings, Quint check, tests and
  replay, mutation controls, and unit, consumer and workspace tests under
  `-o:none` and `-o:speed`.
* Each log is complete and records its exit status. Generated files stay under
  `.raven`.

The full aggregate run belongs to the downstream joined candidate.
