# Scan reader OCR fixtures and replay

Status: design approved and implemented. Nothing has been built or run. The byte probe
below was not run (see Experiment), so H1 is still unconfirmed.

## Symptom

`verify:scan-reader` fails in both modes. `test_partial_ocr_warnings_and_stems`
reports page 2 (`p1.png`) with `has_ocr false` and no layer
(`tests/scan_reader/scan_test.odin:355,357`). Clean and restored replays fail
on `open`/`multi`. Sidecars written by Python (`check.py`, `sidecar`) work.

## Diagnosis

Two Odin helpers build JSON by passing it, literal braces included, as a
`core:fmt` format string:

- `sidecar_json`, `tests/scan_reader/scan_test.odin:207`
- `sidecar`, `odin/scan_reader/replay/main.odin:122`

**H1 (hypothesis, to be confirmed before editing).** `core:fmt` treats `{` and
`}` in a format string as syntax, so the bytes written are not the intended
JSON. The installed `fmt` source was outside the design session's read access
and no program was run, so the exact output and any escape rule are unknown.

Evidence from reading the code:

| Question | Finding |
| --- | --- |
| Which fixtures work? | `EMPTY_LAYER`, a raw constant, is not formatted. The reported failure is the first page whose sidecar comes from `sidecar_json`. |
| Grammar and parser | Python emits the same object shape and is reported to attach. This does not point to `parse_ocr_sidecar` or the schema. |
| Storage lifetime | Both helpers return temporary-allocator strings that are written to disk in the same call chain, with no `free_all` between. No lifetime fault found in the helpers. |
| Production reader | `attach_layers` copies `seen` keys, and `parse_ocr_sidecar` documents owned storage, so freeing the read buffer after parsing is allowed. No change planned. |

### Experiment

Not run. In the implementation session `.raven` resolved outside the writable
directory, so the probe source could not be written, and the shell refused the
probe commands. The correction does not depend on an `fmt` escape rule, and the
new test compares the exact helper bytes. That test tells whether the corrected
helper is right, not whether the old one was wrong. The plan was:

Run one foreground probe with the pinned toolchain, with its source, binary and
log under `.raven`. For each helper, print the returned length and bytes (`%q`)
and the `parse_ocr_sidecar` result. Also print what `tprintf` returns for the
one-field format `{"a":%d}`. Record the output in this document.

H1 predicts, in the current tree:

- the helper bytes differ from the intended JSON and the parser rejects them;
- the partial-OCR test sees 6 warnings, not 4: `Ocr_Malformed` for `p1`, `p2`,
  `p4` and `s`, two `Ocr_Unreadable`, and no `Ocr_Rejected`;
- replay `multi` sees 3 warnings, not 1, and no layers;
- other tests that require a `sidecar_json` layer, such as
  `test_source_survives_directory_changes`, fail too.

If the bytes are already correct, H1 is false. Stop, and revise this design
from the captured bytes and logs before changing code.

## Invariant

**I1, fixture bytes.** For every `w`, `h` and `text` without a quote, backslash
or control byte, a sidecar helper returns exactly the intended JSON: the fixed
template bytes with only `w`, `h` and `text` substituted.

**I2, layer presence (the existing reader contract, unchanged).** Page `i` has a
layer if and only if its `<stem>.ocr.json` is a readable regular file within
`MAX_JSON_BYTES`, its bytes parse, and the page accepts the document, including
matching dimensions. A missing sidecar is silent. Any other failure leaves no
layer and warns once per sidecar path.

I1 failing makes valid-looking fixtures fall on the failure side of I2.

## Correction

Change only the two helpers. Build the JSON with `strings.concatenate` from raw
literal pieces and the substituted values. Format integers alone with `%d`.
No literal brace then reaches a format string, so the fix needs no escape rule.
Allocate on the temporary allocator, as now.

The two helpers stay separate, so the replay remains independent of the test
package. Neither uses the production serializer. The replay's fixed 12 by 16
dimensions and its `alpha` and `gamma` texts stay as they are.

Not changed: production sources, `scan.qnt`, the Lean proofs, `check.py`,
existing assertions, the directed traces and the four mutants. `odin/ocr/` and
`odin/ocr_layer/` do not exist in this checkout and are not created.

## Regression coverage

Add one `@(test)` to `tests/scan_reader/scan_test.odin`:

1. `sidecar_json(12, 16, "one")` equals a complete raw string literal (I1).
2. `pi.parse_ocr_sidecar` accepts it, with width 12, height 16, one block with
   text `one` and one word.
3. `scans.open` on a generated one-page directory attaches that layer with no
   warning (I2).

The replay helper is covered through the real `scans.open` path: `multi` must
show layers on pages 0 and 2, texts `alpha` and `gamma`, and one warning.

## Acceptance

1. The probe output is recorded and agrees with H1, or the design is revised.
2. The new test fails at step 1 before the helper change and passes after it,
   in `-o:none` and `-o:speed`.
3. The Riela run of `mise run --jobs 1 verify:scan-reader` passes: package and
   stress runs, oracle control, all 50 random and 4 directed replays.
4. Each of the four mutants still builds, is rejected with its existing
   diagnostic, and replays cleanly once restored.
5. The verify step's retained-file and test-name check and
   `git diff --check HEAD` pass.
6. Neon approves the hardcoding and readability review.

The broken baseline may hide later failures in the same gate. Diagnose any that
remain from the Riela logs. A fix outside the allowed paths needs a new decision.
