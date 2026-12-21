# Review: `machine.rs` and the `emaki-core` crate root

Reference: `crates/emaki-core/src/machine.rs` and `lib.rs` at
`6937479572a8e8fa83aecd514469fa73a44d409d`. Behavior and ownership rules are in
[design.md](design.md). This file records what was compared and what was not.

## Importing

Odin has no crate root, so there is no facade. Each component is its own
package, imported by collection path. The external caller
[tests/machine/consumer](../../tests/machine/consumer/main.odin) shows it:

```odin
import machine "emaki:machine"   // build with -collection:emaki=odin
```

Nothing in `odin/machine` re-exports another package, and no other package
re-exports it.

## `machine.rs` exports

| Rust | Odin |
| --- | --- |
| `Attempt(u64)` | `Attempt :: distinct u64` |
| `Seq` (`issue`, `current`, `is_current`) | `Seq{last}`, `seq_issue`, `seq_current`, `seq_is_current`; the zero value is the Rust `Default` |
| `Effects<E>` (`none/one/two/is_empty/push`) | `Effects($T)`, `effects_none/one/two/is_empty/push` |
| `Extend`, `IntoIterator`, `EffectsIter` | `effects_extend`, `effects_items` (borrowed slice), `effects_destroy` after iterating |

Differences that are deliberate:

- `push` and `extend` take an allocator and return an error (`.Overflow`,
  `.Out_Of_Memory`, `.Allocator_Mismatch`, `.Invalid_Allocator`). Rust aborts.
  An error leaves the list unchanged.
- `seq_from_attempt`, `effects_len` and `effects_reset` are additions, used to
  replay recorded streams and to inspect the list.
- Derived Rust traits (`Clone`, `Hash`, ordering, `Debug`) have no Odin
  counterpart. `Attempt` compares with the built-in operators. A spilled list
  is not copyable by value: it has a single owner.
- Rust moves effects into `into_iter`. Odin lends them; they are valid until
  the next successful mutation or `effects_destroy`.

## Dependency boundary

The package imports `base:intrinsics` and `core:mem` only. `verify:packages`
runs `deps.py` on `odin/machine` and the consumer (no Gekko, no Raven, no
tests in the production closure) and `darwin_imports.py --portable machine`.

## Rollover and ownership equivalence

- Rollover: Rust `wrapping_add(1)` equals Odin unsigned `+= 1`. Replays start at
  zero and `max(u64) - 1` and include values above 2^63. Adjacent tokens
  differ across the wrap.
- Ownership: Rust owns a `Vec`. Odin owns spill storage. Elements are values
  (or borrowed views inside them) that the list neither clones nor frees.
  Two items stay inline, and the allocator is first used for the third, which
  matches `Two` becoming `Many`. Zero-sized elements never allocate.

## Evidence and limits

`mise run verify:machine` runs: the Lean proofs and Quint model replayed
against the public API; memory-checked unit tests with refused and tracked
allocators; and the pinned `machine.rs` compiled unchanged with its own tests,
whose driver output ([tests/machine/vectors.rs](../../tests/machine/vectors.rs))
must equal the Odin consumer's output byte for byte.

Not covered: concurrent use, allocators returning weaker alignment than
requested, and streams longer than one 2^64 cycle (argued by the proof, not
run). Equality of `Debug`/`Clone`/`Hash` behavior is not claimed.

## `lib.rs` mapping

`lib.rs` declares `pub mod` for 22 modules and `pub use` re-exports. There is
no single Odin package for them. Each public component maps to the package that
the parity rows already review:

| `lib.rs` module and re-exports | Odin package |
| --- | --- |
| `canvas` | `odin/drawing` |
| `charts` | `odin/charts` |
| `decor`, `palette` | `odin/decor` |
| `diff` | `odin/diff` |
| `doc`, `history` | `odin/document` (cursor positions: `odin/history_cursor`) |
| `editor` | `odin/editor` |
| `format` | `odin/format` |
| `heightmap` | `odin/heightmap` |
| `highlight` | `odin/highlight` |
| `hop` | `odin/hop` |
| `justify` | `odin/justify` |
| `lasso` | `odin/lasso` |
| `machine` | `odin/machine` |
| `protocol` | `odin/protocol` |
| `rich` | `odin/rich` |
| `stream` | `odin/stream` |
| `strip` | `odin/strip` |
| `term` | `odin/terminal` |
| `typography` | `odin/typography` |
| `vim` | `odin/vim` |

The `lib.rs` row asserts only that this mapping exists and that each target
has its own reviewed row. It does not claim a combined import path, a
re-export of renamed aliases (`JustifyMode`, ...), or that the packages were
checked together.

The row's test link is the external import consumer, which exercises only
`emaki:machine`. `lib.rs` has no Rust tests of its own; the other packages are
covered by their own rows.
