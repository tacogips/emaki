# Terminal shell editor: test report

Odin dev-2026-12 · macOS · scope: `odin/terminal` only. Companion to `design.md` and
`implementation.md`.

## Status

The coordinator ran `mise run test:terminal-core` with Odin dev-2026-12.
All 56 tests passed in checked and optimized builds under -vet with memory tracking.
The consumer and Rust comparison passed. The integration test now destroys the
request it owns after a successful submit.

## Files added

| File | Purpose |
| --- | --- |
| `support_test.odin` | Seeded LCG, an independent scalar-boundary reference, `check_invariants` (design invariants 1, 2, 4, 5), extended snapshot `Snap2`, chunked decoder feed. |
| `differential_test.odin` | Three oracles written independently of production code, plus decoder vectors and byte-soup properties. |
| `boundary_test.odin` | Scalar boundaries, huge offsets, numeric limits, byte and span budgets, `cd` validation. |
| `alloc_test.odin` | Atomicity under forced allocation failure for every allocating operation, destroy in every phase, repeated close. |
| `integration_test.odin` | Multi-step host-style flows with a pure table-lookup runner. |

The existing `terminal_test.odin` and `helpers_test.odin` are untouched and are reused
(`new_session`, `type_text`, `submit_request`, `complete_with`, `run_command`, `Snap`,
`Fail_Alloc`, `begin_track`/`end_track`).

## What each test checks

**Differential**

* `test_differential_edit_model`: 6 seeds × 500 operations (insert, backspace, select,
  paste, cut, forbidden text, raw replace) against a byte-string model that re-derives
  containment from the design text: P ≤ f ≤ t ≤ N, scalar boundaries, no CR/LF/NUL,
  collapse at f + |I|, snap-to-P typing, refusal to paste or cut across P. Compares
  full bytes, P, anchor, head, applied/rejected status and exact revision step after
  every operation, and that `D[0:P]` is never rewritten. Offsets include `max(uint)`.
* `test_differential_history_model`: 6 seeds × 300 operations (type, erase, Up, Down,
  submit+complete) against a list-based model: saturation at the oldest entry, exact
  draft round trip including spaces, detach on edit, idle Down identity, trimmed
  entries including duplicates, blank submit adds nothing.
* `test_differential_sgr_pen_model`: 40 random token streams. The model tracks a pen
  per output byte directly from the token list (no escape parsing) and is compared
  with the decoder's runs at chunk sizes 1, 3 and whole. Also checks runs are
  nonempty, ordered, never the default pen, and coalesced.
* `test_decoder_unicode_best_practice_vectors`: Unicode 3.9 maximal-subpart vectors
  (for example `F0 80 80 80` → four U+FFFD, `E1 80 E2 F0 91 92 F1 BF 41`) at chunk
  sizes 1–4, plus C1 controls ignored.
* `test_decoder_byte_soup_properties`: 60 random byte strings including ESC and
  controls: valid UTF-8, no control bytes, run endpoints on scalar boundaries,
  output and runs identical for chunk sizes 1, 2, 3, 7, 13.

**Boundary**

* Every `(from, to)` pair over thirteen offsets (inside scalars, before P, past EOF,
  `max(uint)`) for the tail `a😀é`. Applied only for exact scalar boundaries in
  `[P, N]`; rejected calls leave the extended snapshot identical.
* Directed and reversed selections clamp and floor; whole-document selection can be
  navigated and copied but not cut, pasted over, or typed over past P.
* Left/Right/Backspace over a combining mark, a 4-byte emoji and a ZWJ; Backspace
  and Left stop at P; a caret placed in the transcript cannot delete.
* Ten malformed insertions rejected by typing, paste and raw replace.
* Insertion aliasing the document itself.
* Hop jump to mid-scalar, past EOF and `max(uint)` is rejected and releases the owner.
* Counters: delivery 0 and `max(u64)`, saturated revision (`Failed`/`Overflow`, no
  wrap), saturated serial (refuses requests, still allows a blank line).
* Command length exactly `MAX_COMMAND_BYTES` accepted, one more rejected with state
  unchanged; surrounding whitespace is not counted.
* Output: exactly `MAX_STREAM_BYTES` per stream has no marker; one more is capped with
  one red marker and a following prompt; a budget cut inside a 2-byte scalar and an
  oversized diagnostic become U+FFFD and stay valid UTF-8; 2 × 512 KiB of 0xFF stays
  within `MAX_CLEAN_BYTES`; 6000 alternating-color runs cap at exactly
  `MAX_SPANS_PER_SUBMISSION` while keeping every plain byte, and the next submission
  gets a fresh budget; a 5000-parameter CSI, a 23-digit number and an unfinished OSC
  never reach the text.
* `cd` completions with empty, relative, `..`, NUL and invalid-UTF-8 directories
  report `cd: failed` and never publish a cwd; the literal path keeps inner spaces.

**Allocation and lifetime**

* For each of 13 operations (insert, paste, backspace, cut, history Up with draft
  clone, Vim `x` on a staged controller, submit run/cd/clear/empty, complete cd,
  complete output, retire) the n-th allocation is failed for n = 1..48. Any
  `Out_Of_Memory` must leave the snapshot identical (except a consumed delivery),
  satisfy the invariants and succeed on retry. Each operation must hit at least one
  injected failure, so a no-op sweep cannot pass. The tracking allocator reports
  leaks and bad frees after every iteration.
* Destroy in six states (browsing with a draft, Running, Cancelling, Closed while
  Running, active Hop, after `clear`).
* Three rounds of repeated close, late completion, late retire, cancel, refocus,
  composing, submit and key after close change nothing.

**Integration** (runner is a pure table lookup; nothing is spawned)

* Two sessions with different generations and the same serial: a result for A
  delivered to B is `Stale`, B is unchanged, cwd is independent, a failed `cd` keeps
  the directory.
* Command, stderr red span, SGR text, history walk with draft, `clear` (history and
  cwd kept, spans dropped, epoch bumped, document is the bare prompt), `cd` then a
  request carrying the new cwd.
* Cancel then late result (`Wrong_Phase`), retire, newer job, old token (`Stale`),
  duplicate, completion-first then cancel, close mid-run.
* Vim routing: Escape, `gg` into the transcript, `x`/`dd`/typing there change nothing,
  `i` snaps to P, `A` appends, Return/Ex/Undo never submit, only `session_submit` does.
* Composition and blur: Return belongs to the IME, a consumed delivery cannot be
  replayed, blur cancels composing, refocus accepts a fresh delivery.
* Hop owns every key and blocks every edit; ending the capture restores routing.
* Same script on a tracking allocator and the default allocator gives identical text,
  P, selection, cwd, history, spans.

## Observations from review

* Output parity: the Rust baseline concatenates stdout and red stderr with no
  separator, then adds one trailing LF; the Odin port does the same (`partialboom\n`).
  The integration test pins this exact suffix.
* Paste with the caret in the protected transcript is refused, while typing snaps to
  P. `design.md` says only "one validated replacement". Tests assert refusal for
  paste and cut and snapping for typing; adjust if the design intends snapping for
  paste too.
* `session_complete` resets the input owner in `finish_request` without a
  `Transition`; a view must poll `session_owner` after completion to drop a Hop
  session.

## Verification scope

`mise run verify:terminal-core` audits the Lean proofs and exercises the Quint
model and replay. The replay must reject a corrupted issued counter in the
submitOnce trace. After the unmodified trace succeeds, the gate increments
only its final issued counter and requires exit 1, the exact step and submit
action, and a single mismatch with the modified and original values.

Native callbacks, Metal rendering, process fixtures and live smoke are separate
from this headless suite. Differential tests use fixed seeds and cover only the
Vim routing cases above.
