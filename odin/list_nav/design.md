# Single-line input and result-list navigation

## Boundary and public contract

Emaki interprets a key and computes a candidate visible row. Gekko delivers
events. The host captures key-down around the input before the editor can
consume it, supplies a snapshot of composition and visible rows, then decides
whether and how to commit a command. No changes to callers in this port.

One import-free production file, `list_nav.odin`, in package `list_nav`.
Proposed declarations (signatures only) for `import nav "emaki:list_nav"`:

```odin
Key :: enum { Other, Up, Down, Enter }
Command :: enum { Pass, Up, Down, Activate }

list_key :: proc "contextless" (key: Key, modified, composing: bool) -> Command
step_index :: proc "contextless" (current: Maybe(int), n: int, forward: bool) -> (index: int, ok: bool)
activation_target :: proc "contextless" (query, shown_query: string, selected: Maybe(int), n: int) -> (index: int, ok: bool)
activation_target_flags :: proc "contextless" (matches, nonempty: bool, selected: Maybe(int), n: int) -> (index: int, ok: bool)
```

Use `nil` for absence, including the zero value of `Maybe(int)`. A present
zero selects row zero. Every failed row result is `(0, false)`. Read the
index only on success. Arguments are values except for string bytes borrowed
read-only until return. No retained state, allocation, cleanup, context,
callbacks, platform types, foreign links or imports. Keep any helpers private.
Routing and stepping take constant time. Exact matching costs at most a
linear byte comparison. The flag path takes constant time.

### Capture before resolving a row

Map the logical key names `up`, `down`, `enter` to the corresponding tags.
Everything else, including horizontal arrows and editor shortcuts, is
`.Other`. Compute `modified = shift || control || alt || platform` in the
event adapter. The first matching rule wins.

| Condition | Command | Next operation |
| --- | --- | --- |
| Composing, any key or modifiers | Pass | None, leave to IME |
| Enter, any modifiers | Activate | Resolve input activation |
| Unmodified Up or Down | Up or Down | Step with forward true only for Down |
| Otherwise | Pass | None, leave to editor |

The command and optional row together are the decision. Pass never changes
selection or claims the event. A captured command with no row stays distinct
from Pass, especially Enter on blank, empty or outdated results. A successful
command carries a bounded target, even when clamping leaves selection
unchanged. Never turn a failed activation into a step or a row-zero open.
A host can decline arrows over an empty list. Input Enter remains consumed
even if the host searches, reports stale input or does nothing.

### Total step on signed integers

For any `n <= 0`, return no row before arithmetic. Otherwise set
`last = n - 1`. Treat missing or negative indices as unselected, consistent
with the panel sentinel. Use the following branches in order.

| Current | Forward | Backward |
| --- | --- | --- |
| Absent or negative | 0 | last |
| At or above n | last | last |
| In range | last if i == last, else i + 1 | 0 if i == 0, else i - 1 |

Use guarded branches before addition or subtraction. A singleton always
returns zero. A stale high index moving up lands on the last row without
taking an extra step. Rust's unchecked successor can overflow at
`usize::MAX`, and saturating predecessor can still exceed the last row
(e.g. 9 up with three rows returns 8). These invalid inputs intentionally
receive bounded results. Missing and in-range inputs preserve Rust behavior.
Odin's signed maximum is distinct from Rust's unsigned maximum.

### Activation precedence

The exact wrapper passes `query == shown_query` and `len(query) != 0` into
the flag procedure. Compare the full byte strings including embedded zeros.
No trimming, case folding, decoding or Unicode normalization.

1. If rows do not match or `n <= 0`, return no row regardless of selection.
2. A present `0 <= i < n` wins, including when both queries are empty.
3. Otherwise return row zero only for a nonempty query. An invalid selection
   cannot itself activate. A valid fallback requires current rows.
4. Otherwise return no row.

`matches` means the rows are eligible for the committed input. The caller
must include any independent freshness gate, even for identical text after
a generation change. The exact wrapper assumes generation checks have
already passed. `nonempty` refers to the typed query under the caller's
same equality policy. Mismatch dominates both values of this flag.

## Call-site mapping

* Bukko `library/actions.odin` passes the optional filtered index and
  `len(b.matches)`. Reuse `query_equals` and the matched normalized query's
  length. Retain the comparison to report `.Stale` even with zero rows.
  List focus keeps its own horizontal movement and explicit-selection rule.
* `search_panel/select.odin` maps any negative selection to nil and failed
  steps back to `NONE`. `search_panel/panel.odin` supplies `visible_count`,
  never the total behind a reveal limit. Combine `input_matches` with
  current generation and result eligibility. Keep blank-input suppression,
  list-focus selection checks, submit policy and command construction before
  mutation. Its existing blanket modifier filter must allow input Enter
  through to capture when integrated.
* Hosts own filtering, row identity across publications, focus, composition
  lifecycle, clock checks, search, reveal, open, errors and rollback. Passing
  no target does not clear host selection automatically.

## Verification map

All proposed sources below live under `odin/list_nav/`. Only the four
procedures and two enums belong to production. Use `#+test` before the
package declaration in `list_nav_test.odin`. Keep the importing consumer,
native comparison driver and replay in separate test directories. No production Rust
or Lean dependency.

### Native and historical comparison

In the final check resolve the commit and blob with read-only Git commands
and read the raw bytes of
`6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/list_nav.rs`.
Require byte equality with `.riela/workflows/list-nav/list_nav.rs.in` and
SHA-256 `dbebf0db817f0b320bee16ea5a70fa4a716bd6f59117e4335328ce00709b417c`
for both. Record commit, blob and hashes. No fallback on missing history.
Compile the original enum and unchanged `list_key`, `step_index` and
`activation_target` bodies offline with
`mise x rust@1.100.1 -- rustc -C overflow-checks=on`.
Extract each exactly once, excluding GPUI imports,
entity wrapper and test parser. Shim only the keystroke string and four
modifier fields. Compare the noncomposing classifier directly. Test the
composition override independently against the source wrapper's early exit.

Generate inputs outside the implementations. Feed identical case IDs and
inputs to separate executables, using length-safe encoding (e.g. hex for
UTF-8). Require exact case sets, counts and outputs including presence.
Use independent expected values for signed extensions and corrected stale
steps. Do not cast negatives to unsigned or use a Rust panic as an oracle.

| Check | Required cases |
| --- | --- |
| Upstream examples | Port all 11 key, 7 step and 7 activation assertions verbatim in meaning, including shift/cmd Enter, edited `leans` and empty explicit selection |
| Small exhaustive domain | Cross n from −2 through 5 with nil and indices −2 through 7, both directions, all four flag pairs and every ordered query pair. Compare Rust steps for nonnegative lengths and absent or valid selections, activation also for representable stale selections |
| Key routing | Up, Down, Enter, Left, Right, character and unknown key × all 16 modifier masks × both IME states. Check adapter mapping and command, then exercise claimed misses and hits |
| Exact bytes | Empty, space, leading/trailing whitespace, case variants, Japanese, equal and unequal suffixes after NUL, composed é and decomposed e plus U+0301. Check wrapper/flag agreement and separately supplied normalized flags |
| Endpoints | Cross min int, −1, 0, 1, 2, max−1 and max int lengths and indices plus nil and valid last/penultimate where defined. Include 9 up at n=3. No large arrays |
| External consumer | Import via collection, exercise both caller representations and all public operations. Assert zero allocation attempts with counting allocators for normal and temporary context around calls, including byte and failure paths. Keep harness setup outside measurement |

Run native tests and consumer in debug and speed with `-vet`, bounds checks
on and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` for tests. Require actual
test execution and zero leaks. Require zero imports in `list_nav.odin`.
From the repository root run
`.agents/skills/odin-package-design/scripts/deps.py` on production and
consumer with `--collection emaki=odin --forbid vendor/gekko --forbid-tests-under odin`.
Require success and compare the printed local directory sets exactly against
`{"odin/list_nav"}` and `{"odin/list_nav", "odin/list_nav/consumer"}`,
respectively. A subtree requirement alone would match the consumer itself.
Run `otool -L` on each linked consumer and require only
`/usr/lib/libSystem.B.dylib`. Reject Gekko, AppKit, Rust or Lean linkage.

### Lean correspondence

Keep `ListNav.lean` pure, with definitions and theorems only. Define total functions
on mathematical Int and Option Int. Prove against the tables above for
arbitrary signed bounds containing −1, 0 and 1 and all representable inputs.
Split by guard, presence, sign, range and direction. Prove absence iff
nonpositive length for step, exact initialization, edge stability, unit
movement and stale repair. For every executed subtraction or addition prove
its operands and result representable, including `0 <= last < n`,
`i < last` before increment and `i > 0` before decrement. Prove every
returned index in range. For activation prove mismatch and empty suppression,
valid selection priority, and fallback iff eligible, nonempty and lacking a
valid selection, expressed as branch choice since selection can itself be
zero. Prove the remaining cases return none. No admits, sorry or new axioms.

From the repository root audit the proof and compile a local module for
the separate `Oracle.lean` driver, which imports `ListNav`. Use a fresh
`$run/olean` directory and isolate both module paths for these commands.

```sh
export RAVEN_LEAN_OLEAN="$run/olean" LEAN_PATH="$run/olean"
.raven/raven lean prove odin/list_nav/ListNav.lean
lean --root=odin/list_nav -DwarningAsError=true -o "$run/olean/ListNav.olean" odin/list_nav/ListNav.lean
lean --run odin/list_nav/Oracle.lean "$int_bits"
```

Pass the Odin consumer's native int width as `int_bits`. Feed the small
and endpoint vectors on stdin to evaluate the proved definitions. Compare
serialized results case by case to independently executed public Odin calls.
No copied answer tables or FFI needed. The theorems cover arithmetic and
flag semantics. Native comparisons cover translation, byte equality and
machine execution on tested inputs.

### Quint histories and replay

Use `list_nav.qnt` and a small Odin replay driver. Model a finite committed
query, shown query, freshness bit, visible count, optional selection,
composition, last command and optional target. Initialize both model and
driver with empty input and shown query, `fresh = false`, `visible = 0`,
no selection, composition off, Pass and no target. Record `op = "init"` then each
operation and all arguments in the post-state. Edit committed text, mark
results outdated independently, publish a query and count, begin/end
composition, select/clear and deliver keys. Allow shrinking publications
to retain stale selection. Clear transient outputs on non-key actions.
Define expected movement by the finite row order and activation by eligible
rows and selection priority. Only successful movement updates selection in
this harness. Activation emits a target without opening anything.

Run `.raven/raven quint check`. Use relative imports `".."` and
`"../../../vendor/raven/quint-odin"` in `replay/`. Have `check.py` build
replay in debug and speed with `-vet` and bounds checks. Raven's automatic
runner build omits the collection and vet flags and uses shared trace paths.
Invoke `quint test` for named deterministic runs and `quint run` for seeded
invariant exploration directly, each with `--backend rust --out-itf <run>/...`
and distinct output paths per trace. Replay with both builds on
both directed and sampled histories. Decode inputs only, maintain independent
actual state, call production routing and row operations and compare every
observable at init and after every transition. On Activate call
`activation_target_flags(query == shown_query && fresh, len(query) != 0, selected, visible)`.
Whenever fresh, cross-check that result against
`activation_target(query, shown_query, selected, visible)`. Never seed actual state from
expected outputs. Reject malformed or unknown steps. Require positive
replayed witness counts for composing modified Enter and plain arrow passes,
modified arrow pass, modified Enter hit, edit then denied Enter, same-text
outdated denial, republish then success, clear then fallback, blank miss
and explicit blank hit, both initial directions, both clamps, shrink then
repair and empty-list miss. Check actual preconditions and outcomes, beyond
invariant success. Preserve failing seeds and traces. On divergence exit
nonzero and emit `<path> step <n> action <name> [kind <KIND>]` on stderr
for `shrink.py`, with optional kind identifying the mismatch. For deterministic
failures use `.raven/raven quint shrink INPUT NEW_FILE --runner BIN` and
replay the reduced trace against failing and corrected builds. Keep only
confirmed minimized regressions under `odin/list_nav/tests/`. Never write
to repository-root `tests/`.

### Runner and controls

`mise exec -- python -B odin/list_nav/check.py` uses repository mise tools,
Odin dev-2026-12 and the workflow-built `.raven/raven`. Record versions.
Preserve HOME for offline tool lookup. Before exploration require the
executable `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator` for the
pinned Quint version. Fail on a cache miss without downloading or switching
backends. Set `ODIN_BUILD_ROOT` under checkout `.raven`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, use
`mktemp -d "$root/run.XXXXXXXX"` for TMPDIR, TMP and TEMP and remove only
that private scratch run on exit. Keep binaries, traces and evidence in a
fresh per-run directory under `.raven`. Run foreground commands to exit.
Limit the gate to `odin/list_nav`. Repository-wide `mise run test` is a
separate integration step that runs unrelated suites and rebuilds the
pinned CLI in place. Never invoke it or rebuild Raven from `check.py`.

Require a complete green baseline before controls. For each row below start
from a fresh isolated copy of production `list_nav.odin` under the run
directory. Change one condition, verify exactly one replacement and compile
the unchanged driver against that copy. Verify the compiler source list
includes the mutant and excludes the original. Keep replay, oracles, cases
and traces unchanged. Rerun the same passing comparison or directed trace
and require the specified mismatch with case ID, expected and actual result.

| Mutation | Required detection |
| --- | --- |
| Skip composition guard | Composing Enter captured instead of Pass in replay |
| Require `!modified` for Enter | Noncomposing Shift+Enter returns Pass instead of Activate in key comparison |
| Remove the plain-key guard shared by Up and Down | Noncomposing Cmd+Up and Shift+Down return movement instead of Pass in key comparison |
| Remove stale-high repair on Up | 9 up at length 3 disagrees with Lean result 2 |
| Drop `!matches` from the rejection guard in `activation_target_flags` | Replay the same-text outdated trace with equal nonempty queries, fresh false, visible 3 and selected 2. Enter returns row 2 instead of no target |
| Prefer fallback to selection | Matching nonempty query with selected 2 opens 0 in native comparison |
| Drop nonempty guard | Cleared blank selection opens 0 |

Record exact argv, working directory, seed and exploration limits, elapsed
time, coverage counts, full combined log path and final exit status for
each stage and overall verdict. The workflow owns `.raven/list-nav-check.log`.
Print the per-run manifest path there. Fail closed on missing tools, wrong
backend, stale or incomplete output, timeout, crash, failed build, missing
witness, unexpected failure or surviving mutant. Only a completed comparison
with the intended discrepancy counts as a killed mutant. Read the latest
review and workflow log before retrying.
