# Asynchronous attempts and ordered effects

The public reference is `crates/emaki-core/src/machine.rs` at
`6937479572a8e8fa83aecd514469fa73a44d409d`, re-exported from the crate root.
The Odin equivalent is a direct package import. It has no UI, OS, timer or
application dependencies.

For a single owner, issuing advances the most recent attempt by one modulo
2^64. The initial attempt is zero. Testing a token does not change the
sequence. Adjacent attempts always differ, including at rollover. A token
retained for a full cycle may compare equal again. Do not share a sequence
between unrelated request streams.

An empty effect list, a singleton and a pair use no allocation. Observing a
batch yields the concatenation of all successful appends in order. Extending
from a slice of the same batch is valid. Rejected growth leaves the entire
previous sequence and its borrowed views intact. Check sizes before
addition, multiplication or doubling. Copy before releasing old memory.
Release resets to the empty value and can be repeated.

The list owns its spill storage and borrows the values inside its elements.
Keep the allocator alive through destruction. Once spilled, keep a single
owner and pass it by pointer. Borrowed slices expire at the next successful
mutation or destruction. Iterating over the slice and then destroying the
batch is the Odin counterpart of Rust's consuming iteration.

## API

- `Attempt` is a distinct `u64`. `Seq` is zero-initialized (`last = 0`) with
  `seq_issue`, `seq_current` and `seq_is_current`; all arithmetic wraps.
  `seq_from_attempt` restores the seed of a recorded stream (the replay uses
  zero and `max(u64) - 1`).
- `Effects($T)` is zero-initialized and empty. `effects_none/one/two`,
  `effects_is_empty`, `effects_len`, `effects_push`, `effects_extend`,
  `effects_items` (borrowed, ordered), `effects_destroy` and `effects_reset`
  (which calls destroy). Exactly two values are stored inline; the allocator
  is first used for the third.
- `effects_push` and `effects_extend` take the allocator explicitly. The first
  spill fixes it for every later growth; a different one returns
  `.Allocator_Mismatch` and a missing procedure returns `.Invalid_Allocator`
  when storage is needed. `.Overflow` reports a count or byte size that does
  not fit in an `int`, checked before doubling and allocation.
  `.Out_Of_Memory` reports a rejected request. Every error leaves the list
  and its borrowed views unchanged. An empty extension always succeeds.
  Zero-sized elements never allocate.
- New storage is committed only after both the old items and the input (which
  may alias the old storage) are copied into it.

## Verification scope

`mise run verify:machine` (a direct dependency of `test`) runs
`odin/machine/check.py` with an isolated `RAVEN_RUN_DIR`:

- the dependency closure of `odin/machine` and of the external consumer in
  `tests/machine/consumer` (no Gekko or Raven; no tests in the production
  closure), plus `-no-entry-point` checks for `linux_amd64` and
  `windows_amd64`;
- the Lean proofs, `raven-quint check`, and `check-codegen` for the generated
  replay adapters;
- Quint `test` and seeded `run` traces from the Rust evaluator, replayed in
  checked and speed builds. The replay drives the public API from the action
  alone (the `refuse` operation uses an allocator that rejects every request),
  rejects malformed actions, compares all four observables and never copies
  expected state into actual state. The directed traces cover seeds zero and
  `max(u64) - 1` and values above 2^63. Two tampered copies of a directed trace
  must be rejected at the changed step;
- memory-checked unit tests in both optimization modes: refused and tracked
  allocators at every spill and growth, whole and partial self-extension,
  rollback, repeated release, allocator mismatch, zero-sized elements,
  arithmetic limits and alignment;
- the pinned `machine.rs` (verified by blob hash) compiled unchanged with its
  own tests and a driver appended in the same module, whose output must equal
  the Odin consumer's byte for byte;
- `otool -L` on the consumer and replay binaries (macOS) finds no GUI framework.

Not covered: concurrent use (the types are single-owner), allocators that
return memory with weaker alignment than requested, and the wraparound
property for streams longer than one full 2^64 cycle, which is argued by the
proofs rather than executed.
