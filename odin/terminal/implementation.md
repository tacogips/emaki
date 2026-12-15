# Terminal shell editor: implementation status

Odin dev-2026-12 · macOS · scope: `odin/terminal` only. Companion to `design.md`.

Coordinator verification covered the public core consumer, 53 native tests
in both build modes, 1,331 Rust SGR inputs across 48,037 splits, 92 Lean
theorems, 8 fixed and 100 seeded ITF traces, and 1,000 sampled Quint runs.
Use `mise run test:terminal-core` and `mise run verify:terminal-core`.

## What was implemented

| Path | Content |
| --- | --- |
| `types.odin` | Public types: `Session`, `Config`, `Request`, `Completion`, statuses, `Stop`, `Span`, bounds. |
| `session.odin` | `session_init`/`destroy` (staged, leak-free on failure), read-only queries, private helpers. |
| `edit.odin` | Containment guard, `session_replace`, typing, backspace, cut, paste, selection, select-all, mode entry, focus, input ownership (Hop, composition), `session_jump`, history Up/Down with draft. |
| `key.odin` | `session_key`: Hop/IME ownership, Ctrl-C, Normal `f`/`s`/`i`/`a`/`A`, Insert Up/Down/Backspace/Left/Right, Vim delegation staged on `controller_clone`. |
| `submit.odin` | `session_submit` (fresh delivery serial, one owned `Request`), `session_complete`, `session_cancel`, `session_retire`, `session_close`. |
| `sgr.odin` | Pen transitions ported from `Sgr.lean` and the streaming lossy decoder with coalesced runs and bounds. |
| `terminal_test.odin`, `helpers_test.odin` | Unit tests (see below). |
| `consumer/main.odin` | External headless consumer with a scripted fake runner. |
| `terminal.qnt` | Quint model with `init`, `step`, `safe` and the eight named runs. |
| `replay/main.odin` | Raven Quint driver over the public API. |
| `proofs/Verified.lean` | Containment, history and request-machine theorems. |

The package declares `package emaki_terminal`. I wrote `package terminal`; during the
session the files on disk were reformatted and renamed by something other than me,
and I kept that name and aligned the remaining files. `design.md` still says
`terminal`. Importers use `import term ".."`.

### Behavior fixed by the code

* Rust parity: two-line banner, prompt `emaki:<basename>$ ` (root `/`), initial Insert
  at EOF, protected transcript, stdout then red stderr, `gg` and snap-to-input.
* The prompt directory name has control bytes replaced by `?` so a hostile directory
  name cannot forge protected lines.
* All edits pass one guard (`P ≤ f ≤ t ≤ N`, scalar boundaries, valid UTF-8, no CR,
  LF or NUL, Ready, focused, not under Hop). Vim `Replace` effects use the same
  guard; a rejected one discards the staged controller and clears only the pending
  prefix and count (`vim.blur`).
* `session_key` never submits. Return is not consumed; the host calls
  `session_submit(delivery)` with a fresh strictly increasing serial. The delivery is
  consumed even when the submit is rejected.
* `cd` is a distinct `Change_Dir` request (`path` is the trimmed literal); bare `cd`
  uses `Config.home` or reports a local red diagnostic with no request. The cwd is
  published only by a matching successful completion; there is no process-wide chdir.
* Completion identity is `(generation, serial, kind)` in Running only. Stale,
  duplicate, wrong-kind, wrong-phase and post-close results return a status and
  change nothing. A resource failure leaves the session Running so the same
  `Completion` can be retried without redispatching.
* Cancellation: `session_cancel` moves Running to Cancelling and returns a `Stop`;
  `session_complete` is refused while Cancelling; `session_retire` appends
  `[cancelled]` and exactly one prompt. `session_close` is absorbing and idempotent.
* Output: stdout finishes before stderr, each with a fresh pen; stderr, diagnostics
  and the truncation marker use the red pen. Capture is cut at 512 KiB per stream at
  ingress, decoded text and span count are bounded per submission, and one
  `[output truncated]` marker is shown. Parameter count (32) and numeric accumulation
  (saturating at 0xFFFFFF) are bounded.

### Deliberate differences from design.md

* SGR numbers above 0xFFFFFF saturate before the `mod 256` byte reduction; all other
  values match `Sgr.lean`.
* `session_enter_normal` and `session_enter_insert` are the public mode transitions
  used by the Hop button and by replay; `session_key` uses them for `i`/`a`/`A`.
* Normal `f`/`s` request a Hop capture only when the Vim controller has no prompt and
  no pending prefix, so `/f` typed in a search prompt is not hijacked.
* `session_next_serial` and `session_last_delivery` were added so replay can observe
  serial and delivery state through public queries.

## Not implemented in this change

* `process/` (Darwin adapter: worker, `posix_spawn`, pipes, escalation, mailbox).
* `view/` (Gekko Metal painter, layout, scroll, IME projection, Hop session).
* `app/` (executable, `--smoke`, runner and clipboard wiring).
* Native callback, Metal 1x/2x pixel, process-fixture and live-smoke gates.

The core exposes everything those packages need: `Request`/`Completion`/`Stop`,
`session_document` for a read-only Hop scan, `session_revision` and `session_epoch`
for cache invalidation, `session_begin_owner`/`session_end_owner`/`session_jump` for
Hop and IME transactions.

## Core tests

`terminal_test.odin`: initial state and prompts; Rust guard test; containment cases
(reversed, before P, past EOF, inside scalars, invalid, CR/LF/NUL, aliasing-free
rollback); authority gates by phase, focus, mode and owner; typing snap, backspace
over emoji, cut and paste rules, select-all; submit authority and duplicate
delivery; Vim prompt owning Return; blank, clear, history, draft and detach; `cd`
success, failure, bare cd and two sessions; stale, wrong-kind and duplicate results;
cancel, racing result, retire and close; blur while busy; Hop ownership and stale
jump; Vim edits staged and guarded; SGR pen transitions, split invariance at chunk
sizes 1–7, malformed input and bounds; stream, stderr and truncation output;
inert prompt-like output; allocation-failure sweeps over submit, complete and init.
All use a tracking allocator.

## Additional checks (run from the checkout root)

Nothing below has been executed. Exact commands, in the order of `design.md`:

```sh
mise exec -- odin test odin/terminal -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/terminal-core-test
mise exec -- odin build odin/terminal/consumer -out:.raven/terminal-consumer && .raven/terminal-consumer
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/consumer --require odin/terminal --forbid vendor/gekko
mise exec -- .raven/raven lean prove odin/terminal/proofs/Verified.lean
mise exec -- .raven/raven quint check odin/terminal/terminal.qnt
mise exec -- odin build odin/terminal/replay -vet -vet-packages:main -out:.raven/terminal-replay
mise exec -- quint test odin/terminal/terminal.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf ".raven/terminal-itf/{test}.itf.json"
.raven/terminal-replay .raven/terminal-itf/*Test.itf.json
mise exec -- quint run odin/terminal/terminal.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
```

Create `.raven/terminal-itf` first. Likely first failures to look for, because I could
not compile: Odin signature or `#optional_allocator_error` mismatches on `strings.*`
calls, `-vet` unused-variable complaints in tests, Lean tactic scripts in
`Verified.lean` (`simp` normal forms in `step_inv`, `up_bounds`) and Quint syntax in
`terminal.qnt` (record spread, nested `val` blocks, `range`/`foldl` typing).

## What the proofs would and would not establish

If `Verified.lean` checks, it covers: splice length and prefix laws and their closure
over every finite edit sequence; history bounds, saturation, draft round trip,
idle/empty identities and append-iff-nonempty; and the request machine invariant
(one live id below `next`, `issued = accepted + revoked + live`), emit-only-when-
eligible, stale identity, consume-once, cancel-revokes, closed-absorbing, serial
monotonicity and history growth only by submit. It does not cover native UTF-8
validation, SGR decoding, scheduling, process teardown, allocation or pixels, and it
assumes valid scalar boundaries and checked `uint` arithmetic, which the Odin code
enforces and the unit tests exercise.

The Quint model uses a relative frame (first prompt start is 0), fixture bytes
written by hand, no `cd`/`clear`/vim-prompt operations (covered by unit tests) and
bounded exploration (`DOC_LIMIT`, history ≤ 3). Replay observes bytes, offsets, mode,
focus, owner, phase, tokens, history, draft, spans and counters from the real
session. The "alter one expected field and require nonzero exit" check and trace
minimization under `.raven` were not set up.
