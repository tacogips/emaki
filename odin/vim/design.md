# Vim controller design

## Scope and source review

This is the pre-implementation contract for Odin dev-2026-12 on macOS Metal. The oracle is
`.raven/emaki-baseline` at `6937479`, specifically `crates/emaki-core/src/vim.rs`
(including its tests), `vim/motions.rs` and `proofs/Emaki/Vim.lean`. The review below
uses `doc.rs` and `editor.rs` to distinguish controller outputs from host results, and
`odin/document/document.odin`, `odin/editor/editor.odin` and their designs for local conventions.
Where keyboard conventions differ, reproduce the Rust transitions.

Keep the complete reducer, motion helpers, deterministic tests, `proofs/Vim.lean`,
`vim.qnt` and `replay/main.odin` under `odin/vim`. Only this design is delivered at this stage.
Package `vim` imports `../document` and core utilities. It has no dependency on editor,
Metal, GUI, IO, Rust or verification runtimes. The later editor integration owns enablement,
read-only policy, typing, history, selection application, scrolling and Ex dispatch.
The coordinator owns task registration and full-suite verification.

## Proposed API and ownership

Use these names for a differential driver. Pair each Odin call with the corresponding
Rust method on one live `VimController` per case. Operations on the controller take
`^Controller` first. Use `uint` for byte offsets, lines, columns and counts, matching
64-bit Rust usize on this target. Exchange exact unsigned integers and UTF-8 strings
with explicit lengths, preserving NUL, empty values and absent options separately.

| Odin surface | Rust contract |
| --- | --- |
| `controller_init(&c, allocator)`, `controller_clone(&dst, &c, allocator)`, `controller_destroy(&c)` | new/default, independent deep clone and drop |
| `mode(&c)`, `cursor_shape(&c)`, `allows_text_input(&c)`, `snapshot(&c)` | Read-only queries. Snapshot contains mode, label, pending, optional (prompt kind, buffer), optional message and cursor shape. Compare permission separately. |
| `mode_label(m)`, `mode_cursor_shape(m)`, `mode_allows_text_input(m)`, `prompt_prefix(kind)`, `clamp_normal_col(col, line_char_len)` | Pure enum and scalar helpers |
| `handle_escape(&c)`, `on_document_boundary(&c)`, `blur(&c)`, `tap_mode(&c)` | State-only events, no host effect |
| `handle_key(&c, key: string, ctrl: bool, doc: ^document.Document, sel: document.Selection)` | Return consumed, tagged effect and Odin error status. Compare successful calls with Rust `handle_key` before applying the effect. |

Use tags `None`, `Move(selection)`, `Replace(from, to, insert, next_sel)`, `Undo`,
`Redo`, `ExCommand(name, args)`. Compare only the active payload, including both directed
endpoints. The caller owns the initialized document and passes a valid UTF-8 key and
boundary-aligned selection by value. Borrow document bytes only during dispatch.
Never clone the document, build a scalar index of its prefix or retain slices into it.
Scan backward by scalar for `b`. Copy only the selected register span, even when the
command explicitly selects all text.

The controller owns pending bytes, prompt, message, register, remembered search and
any effect scratch storage. Snapshot and effect strings are borrowed until the next
mutation or destruction. Consume or copy them first. Keep the allocator alive, defer
destruction, never shallow-copy a live controller and release replaced buffers.
Clone all persistent state including optional values, anchor and linewise flag.
Stage fallible allocations before committing state. Report allocation, invalid input
or unrepresentable size errors separately from a consumed no-op, leaving persistent
state unchanged. Check additions, capacities and narrowing before indexing. Check
insert length against `document.MAX_TEXT_LEN - (N - (to - from))` before growing a document.

For differential traces, start both sides from identical bytes and directed selection.
Compare initialization and every event, including consumed and raw effect on keys.
Apply Move via selection setting and Replace via a recorded InputType edit with its
explicit next selection, then reveal. Floor both endpoints independently with
`document_clamp_char_boundary` against the resulting document. Compare bytes and
selection again before the next key. Host rejection leaves the controller transition
intact. Route Undo/Redo to host history and return Ex payloads to the caller.
Controller-only fixtures may stop at these requests or supply the next host input
explicitly. Never infer typing from an unconsumed key. Probe hidden state through
subsequent commands such as `p`, `n`, motions and prefix completions.

## Reviewed invariants and transition order

| Mode | Label | Shape | Mode permits text |
| --- | --- | --- | --- |
| Normal | NORMAL | Block | no |
| Insert | INSERT | Bar | yes |
| Replace | REPLACE | Underline | yes |
| Visual | VISUAL | Block | no |
| VisualLine | V-LINE | Block | no |
| OperatorPending | OP-PENDING | Underline | no |

Controller permission additionally requires no prompt. Replace has no entry key in
this baseline. Exercise it through a package test fixture and the pure helpers.
Initial state is Normal with empty pending and register, linewise false and all
options absent. The Lean state projects just mode, pending, count, prompt kind and
visual anchor. Its reset equality applies only to this projection.

1. Escape resets that projection, preserving message, register and last search.
   Document boundary also clears message. Blur clears pending and count, changes
   only OperatorPending to Normal and preserves prompt and anchor. Tap during a
   prompt is identity. Otherwise reset as Escape and enter Normal from Insert or
   Insert from any other mode.
2. Key `escape` or Ctrl-[ always wins and consumes. Collapse to head except from
   Insert, where the result is one scalar left on the same line, floored at zero
   and normal-clamped. Prompt dispatch comes next and consumes every key. Enter
   submits and closes, backspace pops one scalar or closes an already empty prompt,
   and only a single non-Ctrl scalar appends. Insert and Replace then pass through
   all remaining keys with false and None.
3. Clear message on reaching command dispatch. Normal Ctrl-r clears pending/count
   and emits Redo. Other Ctrl keys pass through without clearing prefixes. All
   remaining keys consume, including unknown commands. Process ASCII digits before
   operators, pending g, visual operators and ordinary commands, in that order.
4. A present count is in 1…10000. Append each accepted digit literally to pending
   and use `min(10000, 10 * old + digit)` with absent old treated as zero. Zero
   starts no count. Default effective count is one. Ordinary dispatch takes pending
   and clears count. Starting g or d/c/y restores the display string plus the prefix
   **without restoring count**. Hence `2gg` targets line zero and `2dd` removes
   one line. Digits after a prefix start a fresh count. OperatorPending reads the
   final pending character as op, clears pending/count and returns to Normal before
   matching doubled op, w or $. Thus `d2d` cancels and `c2w` deletes without
   entering Insert. A digit after g breaks the suffix test, so `g2g` leaves
   `g2g` pending. An unmatched non-digit continuation of bare g or an operator
   consumes with None.
5. Use zero-based UTF-8 byte positions and half-open edit spans. Line ranges exclude
   LF, retain CR and include a final empty row after LF. Scalar columns count combining
   marks individually. For line length L, clamp to zero if empty, else min(col,L−1).
   Apply this to l, j, k, $ and Insert escape. Other motions may reach LF or EOF.
   Preserve directed anchor/head. Motion effects use the stored anchor when present.
   Visual mode implies an anchor, but ordinary commands such as visual i may retain
   it outside Visual. A host edit can leave a stale anchor. Preserve the raw value
   for Move and let the host clamp it. Never slice using a stale anchor.
6. Replace endpoints must be ordered boundaries within the input. The raw next
   cursor is in bounds for the prospective output. Character paste deliberately
   uses the last inserted **byte**, which may be a continuation byte. Only the
   host-applied selection must always be boundary aligned.

## Deterministic acceptance matrix

Check intermediate snapshots, consumption, complete effects, register/search
consequences and host results. Use fresh fixtures as well as multi-event traces.

| Cases | Required observations |
| --- | --- |
| Lifecycle and priority | Cover all six modes and shapes, both escapes, empty and nonempty pending, blur, tap twice, prompt tap, boundary, message lifetime, retained register/search, Insert/Replace pass-through, unknown key, Ctrl pass-through, u Undo and Normal-only Ctrl-r Redo. Verify R is consumed with None. |
| Counts and prefixes | Bare 0, 10l, 2j, 3w, 2b, 2e, 9999, 10000, 10001 and thousands of nines. Check saturated value and complete display. Trace gg, 2gg, G and 2G (last line start), gx, g2g, 2g Escape, 2dd, 2d0, d2d, c2w, y2w, invalid motions and cancellation by blur. On `one\ntwo\nthree`, 2dd leaves `two\nthree`. |
| Row motions | h/l stop on the row, j/k clamp destination row and current scalar column with no remembered preferred column. 0 goes to start, ^ skips Unicode whitespace even to line end, $ lands on the last scalar. Exercise empty document, `\n\n`, short rows, CRLF, trailing LF, whitespace-only rows, EOF and maximal uint helper arguments. |
| Word motions | Rust alphanumeric or underscore forms one class, non-whitespace remainder another. w skips current run then whitespace, b walks the prefix backward over whitespace and a run, e advances one scalar first, skips whitespace and returns the last scalar of the next run or original head if absent. In `é_中！🙂\nβ`, w from 0 → 6 → 14 → 16, b from 14 → 6, e from 0 → 3 → 9 → 14. Include combining marks, non-ASCII numeric and alphabetic properties, Unicode spaces, punctuation, repeated counts and exhausted runs. |
| Insert entry | i at head, a one scalar ahead capped at row end, I at indent, A at end. o inserts LF at end and advances one byte, O inserts LF at start and stays there. Check Insert and subsequent escape at column zero, multibyte end and empty row. |
| dd, cc, yy | Register contains row text without outer LF and is linewise. dd consumes following LF if present, else preceding LF if available. cc keeps separators and enters Insert. Both emit empty insertion with cursor at edit start even for an empty span. yy emits None and exact `1 line(s) yanked`. Test first, middle, last, only and empty final rows. On `alpha beta\ngamma delta` w reaches 6 and dd at zero replaces [0,11). |
| dw, cw, yw, d$, c$, y$ | Order head and target and exclude the upper endpoint. On `abc` at zero d$ leaves `c`. Empty range gives None with register unchanged and no Insert. Otherwise save characterwise, y moves to lower bound, d/c delete to that cursor and c enters Insert. Test across LF and at EOF. |
| v, V and each of d/x/c/y in both modes | Same key toggles off at head, switching resets anchor to current head. v starts collapsed, V initially selects row start to end with original head stored. Check forward and reverse motions, gg, empty rows, LF and EOF. v extends high endpoint by one scalar, V expands ordered endpoint rows through following LF when present. Clear anchor/prefix/count and use range rules including characterwise register for V and x as d. Exercise ordinary command fallthrough and prompts while visual. |
| x and p | Normal x saves and deletes one scalar before row end only. Empty register p gives None. Character p inserts after head or at end. On `éa`, x then p gives `aé`, raw cursor 2, applied cursor 1. Linewise p inserts LF plus register stripped of all trailing LFs at row end and places cursor at old end + 1. Verify ignored counts and repeated paste. |
| Ex prompt | Check prefix :, scalar backspace, ignored Ctrl and named keys, empty close and submit, Unicode trim, 0, +2, maximum usize and overflow decimal. Valid unsigned lines clamp one-based to row start. Overflow falls through to ExCommand. Exact noh/nohlsearch clears search. Otherwise split at first whitespace and trim args, preserving internal spaces. Empty name gives None. |
| Search | Check / and ? prefixes, literal untrimmed matches, n repeats, N reverses without changing saved direction. Forward find in suffix from next boundary then prefix, backward rfind in prefix before head then suffix from head. No match across the split. Verify wrap, repeated and overlapping matches, collapsed Move, no prior query, empty query replacing prior search, failed query retained with exact `Pattern not found: {query}`, clearing via Ex. |
| Ownership and limits | Exercise independent clones, transient key storage, document replacement after yank, repeated prompt/reset/destruction, allocation failure and checked size helpers near limits. Track allocations on large documents for local motions, backward scans and small yanks. Require bounded scan scratch and no leaked buffers. |

## Verification gates for implementation

* In `proofs/Vim.lean` prove the baseline reset, blur, tap, shape, permission and
  clamp laws for arbitrary states and naturals. Strengthen with preservation of
  unaffected fields, clamp idempotence, positive bounded digit accumulation by
  induction and ordered in-bounds range normalization from bounded endpoints.
  Prove paste cursor bounds under representable growth, without claiming UTF-8
  alignment of the raw cursor. Audit with Raven, with no sorry, admits or new
  axioms. These theorems concern mathematical functions. Native arithmetic,
  Unicode classification and ownership require separate tests.
* In `vim.qnt` use an independent bounded transition model with small scalar
  sequences including LF and multibyte text, byte widths, directed selections,
  controller fields and tagged outputs. Include lifecycle, digit/prefix, motion,
  operator, prompt and paste paths. Record op and all action inputs in the
  post-state starting at `op = "init"`. Check `safe` for count bounds, mode
  properties, reset postconditions, valid pre-edit spans, prospective cursor
  bounds and applied selection boundaries. Bound generators explicitly and
  report visited actions and exclusions separately from proof coverage.
* Follow `odin/editor/replay/main.odin` with the vendored Quint Odin Driver and
  `run_cli`. Decode real ITF, initialize fresh from fixture constants, dispatch
  only decoded inputs to the public controller, apply modeled host effects to a
  real Document and compare every modeled observable at init and after each step.
  Derive actual fields independently, including optional state, raw effect and
  applied bytes. Reject malformed rows, unknown actions and mismatches with
  nonzero exit and step/field diagnostics. Copy retained row values and clean up
  on all exits. Verify a deliberately corrupted expectation fails. Preserve
  failing seed and minimized replay under `.raven` for regression review.

Run from repository root in the configured toolchain, foreground only. Future
package checks follow the neighboring editor task.

```sh
odin test odin/vim -vet -out:.raven/vim-test
.raven/raven lean prove odin/vim/proofs/Vim.lean
quint typecheck odin/vim/vim.qnt
RAVEN_RUNNER=odin/vim/replay .raven/raven quint test odin/vim/vim.qnt safe 100 60 12345
```

Capture complete stdout and stderr for each command under `.raven`, record the
full log path and final process exit status, and require complete successful
runs including actual replay. The coordinator runs `mise run test`. No test,
proof or replay pass is claimed by this design.
