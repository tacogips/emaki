# diagram_io implementation notes

Package `emaki_diagram_io`: Odin port of Rust `parse_doc_jsonl` / `serialize_doc_jsonl`
(`.raven/emaki-baseline/crates/emaki-diagram-core/src/{jsonl,model}.rs`), bound to the typed owned
documents of `odin/diagram_edit`. Design: `design.md`.

## Status: NOTHING HAS BEEN COMPILED OR RUN

The shell here blocked `odin`, `cargo`, `python3`, `mise exec`, and files outside the repo were
unreadable. All code, tests and proofs were written by reading only. Expect compile, `-vet`, and
Lean tactic fixes on first run. Verification the coordinator must run (foreground, log kept):

```
mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests
.raven/raven lean prove odin/diagram_io/Jsonl.lean
# differential oracle (regenerates oracle_cases_test.odin from the Rust baseline)
cd .raven/diagram-io-oracle && cargo run --offline -- corpus > ../../odin/diagram_io/oracle_cases_test.odin
mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests
mise run test
```

## Files

| File | Role |
| --- | --- |
| `value.odin` | JSON value layer: serde_json-compatible parser (depth limit 128, byte-column errors, precise number handling, surrogate rules), canonical printer, member ordering, float formatting. |
| `decode.odin` | `Value` to `diagram_edit` typed records: defaults, key aliases, unknown records and extras, opaque payloads, enum names, error field reporting in declaration order. |
| `encode.odin` | Typed document to canonical JSONL: quantisation (`norm_known`), preferred key order then sorted rest, stable record sorts, unknown records by (kind, line). |
| `jsonl.odin` | Public API: `parse_doc_jsonl`, `serialize_doc_jsonl`, result/error types and destroyers, line scan (`parse_into`). |
| `jsonl_test.odin` | Native tests incl. fault-injection sweep and edit/undo/redo/serialize/reload with unknown records. |
| `oracle_test.odin`, `oracle_cases_test.odin` | Table-driven differential test. The checked-in table is hand-derived (labelled as such), not baseline output, until regenerated. |
| `Jsonl.lean` | Proofs (below). |
| `.raven/diagram-io-oracle/` | Rust harness (`src/main.rs`) and corpus `01..10-*.jsonl`. |

## Contract

- Input is borrowed for the duration of the call only; everything returned is copied into the
  caller-supplied allocator.
- Results are typed (`Parse_Result{ok,doc,err}`, `Serialize_Result{ok,text,...}`); errors are owned
  structured values (`status`, `line`, optional `field`, `message`). Release with
  `parse_result_destroy` / `serialize_result_destroy`.
- All sizes are checked; nesting is bounded (serde_json limit); allocation failure at any point
  unwinds all partial allocations (verified by the fault sweep, once run).

## Proofs (`Jsonl.lean`, no sorry/axiom)

1. Blank skipping: reported lines strictly increasing, equal original positions, sound and
   complete, and blanks plus reported rows account for every row.
2. Header/queue scan: success implies exactly one header and the queue equals all other rows in
   order; duplicate header reported at its own row; missing sentinel iff no header.
3. Per-kind append equals inline prefix plus stable filter.
4. Escape codec: `decode (encode c ++ r) = some (c, r)`, lifted to strings; encoded bodies contain
   no LF/CR, hence exactly one LF per framed record.
5. UTF-16 surrogate split lies in the legal ranges and recombines; reversed/lone is rejected.

Not proven: UTF-8 byte encoding, JSON grammar, number spelling, floating point, allocation,
sorting, depth limits (covered by tests and the differential oracle).

## Compatibility findings for the coordinator

1. Duplicate item IDs survive parsing and cloning, but `diagram_edit.session_init` rejects such a
   document (design finding; no change made to siblings).
2. Rust serialisation drops an empty required style object, so that record cannot be reloaded.
   Port reproduces this faithfully; flagged rather than fixed.
3. Open uncertainty: float exponent spelling (`e+N` vs `eN`) in `format_f64_into`. Currently `e+N`
   (tests and oracle case 05 agree). The regenerated oracle table will settle it; adjust
   `format_f64_into` if the baseline differs.

## Constraints honoured

No git writes, network, dependency changes, GUI launches, or edits to `mise.toml` or sibling
packages. Generated artifacts go under `.raven`.

## Round 2 (review.md blocking findings)

1. **Allocation failure swallowed (`encode.odin`)**: `members_make` now returns `(Members, ok)`,
   reports `w_oom` on failure and is checked at all 12 call sites. Regression:
   `regression_test.odin: serialize_member_presize_fault_sweep` (element with `adj` plus empty
   style, connector with empty heads, header extra; every injected fault must surface as
   `Out_Of_Memory` with an owned message, no leaks, no bad frees).
2. **Opaque UTF-8 (`enc_opaque`)**: `utf8.valid_string` is checked before parsing, so invalid bytes
   in an overwritten duplicate key are rejected with `Invalid_Input`. Regression added to
   `serialize_rejects_unwritable_documents`.
3. **Diagnostic parity**: `describe` prints `null` and floats via `buf_f64` (`1.0`, `-0.0`, `1e-7`,
   `1.5e+20`); `parse_exponent` mirrors `parse_decimal` (EOF -> `EOF while parsing a value`,
   non-digit -> `invalid number` at the peek column). The two tests that asserted non-Rust text are
   corrected and new cases added. `buf_f64_display` (now unused) was removed.

Not addressed (non-blocking observations): `Jsonl.lean` is unchanged (no new proof obligations),
`Syn_Code.Capacity` mapping, enum-index bounds checks, stale `tests.md` status text.

### Verification status (round 2)

The sandbox for this round denied every `odin`, `mise` and `raven` invocation, so **none of the
round-2 edits have been compiled or run**. Commands to run from the repo root:

    mise exec -- odin check odin/diagram_io -no-entry-point -vet
    mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests
    mise run test:diagram-io
    mise run parity:diagram-jsonl

Column numbers in the new exponent tests (7, 8, 8, 9, 9) are derived from `p_peek_err` and should be
confirmed against the `.raven/diagram-io-oracle` Rust harness.
