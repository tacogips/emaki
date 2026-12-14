# rich_codec implementation

Package `rich_codec` ports `rich/persist.rs`, `rich/json.rs` and
`rich/persist_canvas.rs` (the `emaki-doc-v1` envelope) to Odin dev-2026-12. It
imports `../rich` and `../drawing` and defines none of their types. The frozen
API, wire invariants, error tables and limits are in [design.md](design.md).

## Status: nothing was compiled or run

The implementation stage ran in a shell that refused every `odin`, `lean`,
`quint` and compound command, so the work was done with Read/Write/Edit only.
**No Odin compile, test, replay, Lean proof or Quint check has been executed.**
Everything below is unverified source. Expect compile and proof fixes on the
first real run (see "Unverified checks"). No git writes, network access,
dependency changes, GUI launches or edits outside `odin/rich_codec` were made,
and `mise.toml` is untouched.

## Files

| File | Purpose |
|---|---|
| `codec.odin` | Public types, limits, `Error`/`Persist_Error`, `error_message`, `destroy`, `encoded_destroy`, `view`, `restore_store`, `json`, shared free helpers. |
| `scan.odin` | Iterative, flat-token JSON scanner (no recursion), `unescape`, UTF-8 validation, limit accounting. |
| `number.odin` | Exact `u64`/`i64` parse and print, exact decimal to binary32 (fixed 128-limb bignum, ties to even), shortest binary32 printing (Dragon4, Rust `Display` spelling). No `f64` anywhere. |
| `decode.odin` | Key tables, schema readers in Rust read order, transactional `decode`. |
| `encode.odin` | Compact canonical writer, `validate_view`, transactional `encode`. |
| `codec_test.odin` | Core tests: Rust fixtures, all shape and media variants, syntax offsets, numbers, limits, ownership, allocator-failure sweeps. |
| `proofs/Codec.lean` | Core Lean proofs of the exact numeric and lookup invariants. |
| `codec.qnt` | Lifecycle model (`init`, `step`, `safe`, named `_run` cases). |
| `replay/main.odin` | Typed `Driver` replay running the real package on trace inputs. |

## Behaviour summary

* Output is compact, BTreeMap-ordered for nested objects and fixed-order at the
  root, exactly as the Rust `persist` writer emits. Input accepts any key order,
  unknown fields anywhere, optional or null where Rust does, and last duplicate
  key wins.
* `u64`/`i64` are parsed and printed exactly through checked arithmetic. `f32`
  values are parsed from the decimal text with correct rounding (ties to even,
  subnormals, overflow to the Rust error) and printed with the shortest
  round-tripping fixed-notation digits. `-0` is preserved. Non-finite lanes are
  written as `0`, the Rust behaviour for export.
* Errors carry class, static message and byte offset. Schema errors use offset
  0 as in Rust; syntax errors use the Rust offsets. Read-order precedence is
  preserved. Duplicate shape IDs yield the Rust text through `error_message`.
* `decode` and `encode` are transactional: all work happens in private storage;
  only on success is the destination swapped and the previous contents
  destroyed with the allocator that created them. On failure the destination is
  byte-for-byte unchanged and every scratch allocation is freed.
* A decoded envelope and an encoded snapshot own independent deep copies; either
  can be destroyed first. `restore_store` is an explicit second step and keeps
  the previous store on rejection.

## Divergences and limits (documented, deliberate)

| Item | Behaviour |
|---|---|
| Input and output size | 64 MiB each; larger input is `Limit_Exceeded` at offset 0, output overflow is `Limit_Exceeded`. Rust has no such cap. |
| Nesting | 128 open containers including the root; the 129th opener is `Limit_Exceeded` at its offset. Rust recurses unbounded. |
| Value budget | 1,000,000 JSON values plus object keys, counting ignored data. |
| Number lexeme | At most 1,024 bytes, including numbers in ignored fields. |
| Non-finite export | Written as `0` rather than a JSON extension; NaN and infinity are never emitted. |
| Allocation failure | New error class `Out_Of_Memory` (no Rust equivalent). `Overflow` covers checked size arithmetic. |
| Live restore | `restore_store` rejects wire-only anomalies (dangling anchors, reversed spans) that decode and encode accept, as in Rust. |
| Duplicate detection | Sort-based, earliest duplicate by Rust order; the unsorted original order is untouched. |

## Lean (`proofs/Codec.lean`)

Namespace `Emaki.RichCodec`; core Lean only, no `sorry`, `admit` or axioms.
Theorems: `parseStep_guard`, `parseStep_some`, `parseStep_none`,
`parseDigits_sound`, `valueFrom_append`, `i64_negative_limit`,
`i64_positive_limit`, `i64_range`, `roundQ_range`, `roundQ_nearest`,
`roundQ_tie_even`, `roundQ_below`, `roundQ_above`, `lookup_append_last`,
`lookup_append_other`, `budgets_inclusive`, `escape_no_overflow`,
`output_guard`.

Not proved (the design lists more than was delivered): bignum limb bounds and
scaled-comparison order preservation, shortest-candidate minimality, surrogate
split/join and `unescape(escape s) = s`, scanner cursor progress,
last-line normalization idempotence, sort-based duplicate selection and
finite-bit round trip. These are covered only by Odin boundary-vector tests and
the coordinator's Rust differential run, and must not be reported as proved.

## Quint (`codec.qnt`) and replay

Variables `op`, `src`, `inj`, `err`, `doc`, `enc`, `pdoc`, `penc`. Sources are a
finite table (two valid documents, an unknown-field variant, and syntax, schema,
UTF-8, duplicate-shape and over-deep rejects) with ground truth independent of
the code. Actions: `decode` (optionally failing its first allocation), `encode`
(same), `restore`, `destroy_doc`, `destroy_enc`. `safe` checks the transaction
rules using the pre-step witnesses `pdoc`/`penc`.

Named runs: `lifecycle_run`, `unknown_fields_run`, `invalid_run`,
`invalid_syntax_run`, `invalid_schema_run`, `invalid_utf8_run`,
`duplicate_canvas_run`, `nesting_limit_run`, `reuse_after_failure_run`,
`failure_run`, `decode_oom_run`, `encode_oom_run`, `destroy_doc_first_run`,
`destroy_enc_first_run`, `replace_document_run`, `restore_run`,
`restore_without_document_run`, `encode_without_document_run`.

The replay runs the real package on the decoded action inputs only. It observes
the held document by re-encoding its view, the snapshot by its bytes, the error
class, and byte-equality of the destination image after a failed operation, with
a real failing allocator. Narrower than the design's wish list: the model uses
two small documents rather than the full fixture set, drops the
"decode saved output" step, and does not observe next IDs, playback or history
(those are asserted in `codec_test.odin` instead). Sampled coverage only; not a
proof and not Rust parity.

## Unverified checks (exact commands for the coordinator)

From the repository root, each in the foreground with the complete log kept
under `.raven`, recording the command, seed and exit status:

```sh
.raven/raven lean prove odin/rich_codec/proofs/Codec.lean
.raven/raven quint check odin/rich_codec/codec.qnt
traces=$(mktemp -d .raven/rich-codec.XXXXXXXX)
quint test odin/rich_codec/codec.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin test odin/rich_codec -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-debug
odin test odin/rich_codec -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-speed
odin build odin/rich_codec/replay -debug -vet -out:.raven/rich-codec-replay-debug
.raven/rich-codec-replay-debug "$traces"/*_run.itf.json
odin build odin/rich_codec/replay -o:speed -vet -out:.raven/rich-codec-replay-speed
.raven/rich-codec-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich_codec/replay .raven/raven quint test odin/rich_codec/codec.qnt safe 100 60 12345
```

Known risks to check first:

* `codec_test.odin` was hand-written: expected strings (especially the long
  binary32 spellings in `binary32_print_matches_rust_display` and the
  hand-counted offsets) are the most likely to need correction. A failing
  expectation must be compared with the Rust baseline before changing the
  implementation.
* The `ALL_DOC` fixture's element 3 metrics and the related span/line
  assertions were hand-derived and not recomputed.
* `proofs/Codec.lean` and `codec.qnt` have never been parsed; syntax or tactic
  errors are possible. Tactics are `omega`, `simp` and `decide` only.
* Odin `-vet` shadowing and unused-variable rules were followed by inspection.
* The replay assumes the first allocation of any successful decode or encode is
  made through the supplied allocator, so arming the first ordinal always
  produces `Out_Of_Memory`.

Coordinator-owned and not done here: CLI, Rust comparisons and the differential
harness, mise tasks, integration, the full suite, and promoting any minimized
failing trace into `tests`.
