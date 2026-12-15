# Round 2 implementation: resolving `review.md`

Scope: `odin/format` only. `review.md` is kept as written (historical). Coordinator
fixes and tests from round 1 are preserved; the round-1 test bodies are untouched
except for the three comment/free_all/count edits listed below.

The coordinator ran the native suite and Raven checks. Both builds passed
50 tests and 285 Rust reference cases. The external importer check passed.
Raven audited 196 Lean theorems and replayed the named traces, the diagnostic
regression and 100 generated traces. Quint reported no violation in 1,000
samples of up to 60 steps each.

## Finding 1 (Medium): internals were exported

Every scanner, sink, emitter, validator and constant was public.

* `format.odin` now holds only the public API: `Status`, `Diagnostic`, `Output`,
  `output_bytes`, `output_string`, `output_destroy`, `format_document`,
  `format_document_checked`. Production API is unchanged and not enlarged.
* Everything else moved verbatim to **`engine.odin`**, whose first line is the file
  tag `#+private`. That makes each declaration package-private, so the white-box
  tests (same package) still compile, and an importer can name none of it.
  One tag replaces ~60 per-declaration `@(private)` attributes, so a new helper
  added to `engine.odin` is private by default instead of public by default.
* Moved declarations: `MSG_*`, `CODE_INDENT_WIDTH`, `JSON_INDENT_WIDTH`, `SPACES`,
  `Kind`, `kind_of`, `status_diag`, `format_impl`, `run_pass`, `Sink` and `sink_*`,
  `ends_with_lf`, `utf8_first_invalid`, line helpers, `emit_*`, `Validator` and
  `v_*`, `Parse_State`, `json_error`, `validate_json`. The `MSG_*` strings stay
  internal: callers receive them through `Diagnostic.message`.
* **Test helper visibility.** Both `format_test.odin` and
  `format_independent_test.odin` now start with `#+private`. (Helpers such as
  `Fail_Allocator`, `run_format`, `expect_fmt`, `ALL_LANGS`, `Rng`, `ref_*`
  were public package declarations.) Honest note: `_test.odin` files are only
  compiled for the package under `odin test`, so an importer could not see them
  before either; the tag makes that independent of how files are compiled.
* **Importer check:** `oracle/visibility_check.sh` (new, run from the checkout root
  with `mise exec -- sh odin/format/oracle/visibility_check.sh`).
  1. Static: `format.odin` top-level names equal the eight public names exactly,
     carries no attributes, and the three other files begin with `#+private`.
  2. Control: an importer naming only the public API passes `odin check`.
  3. Negative: for each internal name (about 60 engine names plus the test
     helpers, as values `_ = format.NAME` or types `v: format.NAME`) a separate
     one-line importer must fail `odin check`, and the error must mention the
     name. Each probe differs from the passing control only in the name, so the
     failure can only be visibility. The test-helper names are a tripwire only:
     they cannot be reached from an importer by construction.
  Probes are generated under `.raven/format-visibility.*` (kept on failure,
  removed on success). The script is not added to `mise.toml`; the coordinator
  decides on the task.
* `oracle/main.odin` and `replay/main.odin` use only the eight public names
  (checked with grep), so they are unaffected.

## Bounded temporary allocation

Round 1: the strict validator pushed one byte per container onto a `[dynamic]u8`
that grew by reallocation (several allocator calls, up to `len(text)` bytes, one
failure path per `append`).

Now (`engine.odin`, `Frames`, `max_frames`, `frames_bytes_for`, `validate_json`):

* One bit per open container (set = object). 8x smaller than round 1.
* The store is **one** `make([]u8, n, allocator)` made before parsing, with
  `n = ceil(max_frames(text) / 8)`. My first version of `max_frames` counted every
  `[`/`{` not directly closed (a loose upper bound that also counted brackets inside
  strings and all siblings). The coordinator replaced it on disk with a tighter
  scan, which is the current code: it walks the text with the validator's own
  string scanner (`v_string`) and whitespace rules and returns the **peak
  simultaneous nonempty containers**, so the store is one bit per level of actual
  nesting, independent of sibling count and of brackets inside strings. After a
  mismatched closer validation fails before another push, so the scan can only
  overestimate. Hence `n <= len(text) / 8 + 1`, no resize ever, and no mid-parse
  allocation failure.
* Zero allocation for scalars and for input with only empty containers (`{}`,
  `[ ]`), which preserves the round-1 allocation counts asserted by
  `indep_nonempty_success_uses_one_buffer` (`{}` and `[ ]` still one call; `[1]`
  two calls: store plus output).
* `defer delete(f.bits, allocator)` frees on every return, including parse errors.
* `max_frames` is linear (one forward pass; whitespace after an opener is consumed once).
* The output allocation is unchanged: exactly one buffer sized by the counting
  pass, so total temporary allocation for any call is at most `len(text)/8 + 1`
  bytes (checked JSON) plus the single result buffer.
* Test scratch: the three differential tests now call
  `free_all(context.temp_allocator)` each round, so peak scratch no longer scales
  with the iteration count.

## Accurate Markdown assumptions

* `format.qnt` (`do_lines`): the old comment-free `stable = plain or markdown` is now
  documented. Plain text is stable in general (`plainFields_idempotent`). Markdown is
  **not** idempotent in general: `str::lines` drops a CR directly before LF, then only
  ASCII space/tab are trimmed, so `"x\r \n"` gives `"x\r\n"` and a second pass gives
  `"x\n"` (same for a row ending in two CRs). The model keeps `stable = true` for
  Markdown only because no `ROWS_MD` row ends in CR followed by space/tab or in two
  CRs. The comment states that adding such a row requires `stable = false`.
  No model logic changed.
* `implementation.md` item 5 blamed Rust/TypeScript non-idempotence on "trailing
  blank runs can shorten". That was wrong (a trailing blank run collapses once and is
  then stable). It now says idempotence of those modes is neither proved nor promised.
  The Markdown idempotence caveat is recorded here and in `format.qnt`.
* Lean is unchanged: it proves Markdown blank-run compression on trimmed rows and
  `plainFields_idempotent`, and makes no Markdown whole-document idempotence claim.

## Other documentation fixes

* `implementation.md`: Files table (adds `engine.odin`, `format_independent_test.odin`,
  `oracle/check.sh`, `visibility_check.sh`, docs), stack description (bit store),
  nine named Quint runs including `releaseDiagnosticTest`, test counts.
* `tests.md`: stale "unchanged" statement and allocation assumptions refreshed.
* Round-1 `review.md` Low 3: unused `STDERR` constant in `oracle/main.odin` was left
  alone (not requested, cosmetic; flagged non-blocking in review.md).

## Deliberate non-changes

* Lean proofs and `replay/main.odin`: unaffected (allocation-failure injection still
  fails the first allocation, which for checked JSON with a nonempty container is now
  the frame store, as before it was the first stack `append`; the model's
  `out_of_memory` outcome and offset 0 are identical).
* No `mise.toml`, dependency, git or generated-file changes outside `.raven`
  (`.raven/format-r2/` holds two helper scripts from an abandoned bulk-edit attempt;
  they were never run and may be deleted).

## Commands for the coordinator (checkout root)

```sh
mise exec -- odin check odin/format -no-entry-point -vet
mise exec -- odin test odin/format -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-tests
mise exec -- odin test odin/format -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-speed
mise exec -- sh odin/format/oracle/visibility_check.sh
mise run test:format-native
mise run verify:format
```
