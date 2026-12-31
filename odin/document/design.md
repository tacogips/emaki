# Document and bounded history in Odin

## Scope and review

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d`, read from `.raven/emaki-baseline`. The behavioral references are `crates/emaki-core/src/{doc,history}.rs`. The mathematical references are `proofs/Emaki/{Doc,History}.lean`. Use `editor.rs` to interpret callers and `proofs/Main.lean` with the Rust Lean oracle tests to check the conversion between representations.

This is a design for review before implementation. Keep package `document` independent of IO, editor services and verification runtimes. Put the future proofs, bounded history specification, tests and replay program under `odin/document`. The two modules supply composition range operations. Ownership of the active composition and scheduling deferred writes stay with the editor.

## Invariants checked against the sources

1. An initialized document owns valid UTF-8. Its strictly increasing line starts are exactly zero followed by the byte after each LF. Every start is a scalar boundary at or before EOF. Rejected edits leave both arrays unchanged.
2. For an ordered in-bounds edit at boundaries, the new byte length is `N - (t - f) + k`, where k is the inserted byte length. Mapping is monotone for each fixed bias, Before ≤ After at each position, and valid boundaries map to valid boundaries. A valid mapped composition remains ordered and bounded. Selection direction survives independent endpoint clamping up to collapse.
3. Each retained snapshot has one owning stack slot. A returned snapshot has storage independent of both stacks. On failure, stack order, snapshot contents, accounting, flags and any participating live state remain unchanged.
4. For representable sums, the cached total equals the sum of charges in **both** stacks and is within the budget after each public transition from a valid state. Only eviction sets reduced. It stays true until reset. Saturation on artificial charges has a narrower guarantee described below.
5. For a push with `sum(done) + entry.bytes ≤ budget`, undo returns that entry and redo returns it again. The resulting done stack is the previous done plus the entry, and redo is empty. Previous redo charges do not enter this premise. Restoring before and after snapshots gives the exact live document and directed selection for each step.

## Document operations

Use zero-based `uint` for Rust usize values and checked conversions to `int` for Odin slice indices. Compare or clamp large inputs before conversion. Check length arithmetic, array capacity and allocation sizes before construction. Require ordered edits and representable arithmetic for standalone mapping. Never wrap an offset into a valid slice.

- Provide Edit construction, numeric well-formedness, mapping and a Boolean document apply operation with a distinguishable resource error. Well-formedness means only `f ≤ t ≤ N`. Apply also requires both endpoints at scalar boundaries and a valid UTF-8 insertion. Validate initial text too, since Odin strings can contain arbitrary bytes. Accept embedded NUL and valid U+FFFD. Reject malformed encodings without lossy decoding or snapping. A valid empty edit succeeds.
- Form `old[0:f] ++ insert ++ old[t:N]` and rebuild the entire index in temporary owned storage before swapping. This permits insertion from an existing document view. Keep the old storage alive until the last input read. Empty construction gives empty text and starts [0]. Expose borrowed text, byte length, emptiness and line count.
- Clamp a requested line to the last line. Its half-open range ends one byte before the next start, or at EOF for the last line. Keep CR in CRLF, consecutive empty lines and the final empty line after LF. Line text borrows this slice. For line-at-offset use the greatest start ≤ min(offset,N) by binary search. LF belongs to the preceding line.
- Clamp a byte position to N then retreat over continuation bytes. Previous and next first perform this clamp, then move one whole scalar in the requested direction, stopping at zero or N. Offset-to-line-column counts Unicode scalar values from line start to the clamped boundary. The inverse walks scalar starts in the clamped line and caps at its end. Their composition recovers the clamped byte position, including at LF and EOF. Combining marks count separately.

### Mapping, selection and composition

| Original position p | Before | After |
| --- | --- | --- |
| p < f | p | p |
| p > t | p − (t − f) + k | same |
| p = f < t | f | f |
| f < t = p | f + k | f + k |
| f < p < t or p = f = t | f | f + k |

The numeric function accepts positions past EOF when arithmetic fits. It does no slicing. Deletion collapses the replaced interval. Selection stores anchor and head in supplied order, defaults to (0,0), and provides cursor, pair construction, min, max, equality of endpoints for emptiness and independent length clamp. Length clamp alone can leave an endpoint inside a scalar. The editor separately floors both endpoints to boundaries after applying an edit. Preserve the explicit next selection in history. Do not derive it from range bias.

Range defaults to (0,0) and retains supplied endpoints. Map start with Before and end with After. A collapsed composition at an insertion expands over the insertion. Although slices exclude the end, composition overlap uses `a.from ≤ b.to && a.to ≥ b.from`, including touching and point ranges. Map a present composition only on successful application. Neither history snapshot contains composition.

Reject exactly read-only, document-changing InputType, InputPaste, DeleteBackward or DeleteForward transactions. Selection and Programmatic always pass, as do unchanged or writable transactions. Keep the filter separate from raw edit and history operations. The editor determines change structurally by `f != t || k != 0`, including same-text replacement. It records only requested, changing edits. A rejected transaction cannot clear redo.

## Ownership and transaction boundaries

Use fresh initialization, explicit deep clone where Rust derives Clone, value equality by contents where Rust derives Eq, and destroy procedures that release children before containers and zero the owner. A zeroed Document or History needs initialization. Store the allocator with each owner and require it to outlive the allocations. Pass owners by pointer, defer destruction immediately after acquiring ownership, and clear moved sources. Views expire on successful mutation or destruction. Never retain a pointer into a growable array across reserve.

An Edit input can borrow insertion text through the call. Provide an owning copy for retained edits. Document owns text and line starts. HistoryEntry owns a reference to an immutable payload containing both valid strings, plus two selection values and a charge. Ordinary clones deep-copy the payload. Projection clones have separate stack storage and share payloads through checked reference counts; access and reference updates must be serialized. The payload allocator must remain valid through the last release. The normal constructor checks `128 + len(before) + len(after)` in bytes. Preserve explicit charges, including zero, for Rust struct literals and Lean fixtures. Cloning preserves the charge. The code engine uses a linked edit history whose entry charges are 128 plus removed and inserted bytes and the bridge step charges. Each pending or bridge step costs 24 plus its removed and inserted bytes. Use separate allocation error reporting so an empty stack is distinguishable from a failed transfer.

Use two ordered dynamic arrays, front oldest by time of arrival on that stack and back next to pop. Eviction releases the oldest entries and advances a head index per stack. Dead slots are compacted away, clearing stale tail slots without destroying moved owners twice, once they are at least as many as the live records; growth is geometric, so pushes move a linear number of records in total. Initialize empty with the supplied budget, default 33,554,432 bytes, total zero and reduced false. Expose budget, total, reduced and both depths. Keep mutation package-controlled.

| Transition | Preparation and commit |
| --- | --- |
| Push | Accept a pointer to an independent owned entry. Reserve done capacity first. Failure leaves the entry with the caller. On success release all redo entries, subtracting their charges, move the entry to done, clear the source, add its charge and trim. Even immediate eviction consumes it. |
| Trim | While total exceeds budget remove front of done first, then front of undone if needed. Subtract each charge, release its payload reference and set reduced. Stop if both stacks are empty. Equal budget fits. Zero-charge removals still decrease count. |
| Undo / redo | Empty source returns absent with no change. Deep-clone its back for the opposite stack; for a shared top also deep-clone an independent caller result. Reserve the opposite stack only after both copies are ready. On failure release staged owners and leave both stack values and backing storage unchanged. Commit by moving the opposite copy and either transferring the unique original or releasing the popped shared reference and moving the detached result to the caller. Preserve total, budget and reduced. Caller destroys its result even after reset or history destruction. |
| Reset / destroy | Reset releases every retained payload reference, empties both arrays, zeros total and clears reduced while preserving budget. Destroy also frees backing storage. |

Clearing redo alone never signals reduction. A single oversized push can discard the entire old history and itself. Use Rust saturating subtraction for drains and trims and saturating addition for push. The Lean Nat sum assumes exact arithmetic. For example, pushing charges UINT_MAX and 1 at budget UINT_MAX saturates the cache and skips eviction. Test this Rust behavior separately and exclude overflowing intermediate sums from the exact-sum refinement. Reject unrepresentable constructor sizes before ownership transfer.

For live round-trip tests prepare the edited document, normalized selection and owned snapshot before pushing. Publish live state only after push succeeds, with no remaining fallible work. For undo/redo stage the replacement document and index from the source top before committing the stack transfer. Release staged data on failure. Restore before on undo and after on redo. The Rust editor length-clamps restored selections, while raw history returns them verbatim. Use well-formed selections for editor equivalence. The Lean live transition always records an edit with its supplied selection and cost. Model that premise independently of editor filtering.

## Lean port and refinement

Keep both namespaces and the import dependency in local proofs. Compile Doc first with module path Emaki.Doc and place compiled modules under .raven. Preserve all definitions and theorem statements without admits, sorry or added axioms. These are mathematical specifications with no native ABI requirement.

- Doc covers applyEdit_length, mapPos_replace_endpoints, mapPos_le_newLen, mapPos_mono, Selection.clamp_wf, Selection.range_wf, lineCount_pos, all three readonly theorems and Range.mapThrough_wf.
- History covers dropOldest_length_lt, stackBytes_dropOldest_le, trimLoop_le_budget, History.trim_le_budget, History.push_le_budget, History.reset_empty, History.undo_redo_roundtrip and EditorHistoryState.live_undo_redo_roundtrip. Reverse each Odin stack for Lean's head-first representation. Decreasing combined count proves trim termination even with zero charges. Lean accepts arbitrary Nat charges.

Lean counts List Char elements. Define B(s,i) as the byte length of the UTF-8 encoding of the first i scalars. For a well-formed scalar edit e, translate endpoints with B on the old text and encode the insertion. Splitting at these boundaries commutes with encoding and concatenation. For each scalar boundary i and bias a require

```
mapBytes(encodeEdit(s,e), a, B(s,i)) = B(applyEdit(s,e), mapPos(e,a,i))
```

Before the edit the prefix is unchanged. After it the suffix contribution is unchanged and the replaced prefix length changes by the byte delta. Inside and at endpoints both maps select the corresponding prefix edge. Apply the same conversion separately to each selection or range endpoint in its own document. LF contributes exactly one byte and cannot occur inside a multibyte encoding. For "a漢😀b" the boundary table is [0,1,4,8,9]. Replacing scalar [1,2) with 😀 maps the right edge to scalar 2 and byte 5. Lean's supplied history charge must use encoded lengths for constructor parity.

The baseline proofs alone establish neither this encoding bridge nor boundary rejection, memory safety, allocator rollback or machine arithmetic. Check the bridge with differential cases and report those separately from theorem checking.

## Bounded Quint history and Odin replay

Use a finite independent model with immutable budget chosen at init from {0,130,260,265}, initially empty stacks, false reduced and no result. Push inputs select a fixed catalog of replacements, for example "a" → "b", "a" → "ab", "ab" → "abc", "漢" → "😀" and "" → 138 ASCII bytes. Include directed selections and a second distinct equal-cost entry. Give Quint literal UTF-8 charges 130, 129, 129, 135, 266 and 130 respectively. Odin constructs edit entries from the catalog's replacement ranges and computes costs independently. No stack can retain more than two entries in total. A push can temporarily produce three. Use a bounded fold of at most three removals or select the longest fitting newest prefix of a newest-first list after clearing redo.

Record op = "init" initially and record every action and input in the post-state, including initial budget and push key, with canonical unused fields. Allow push, undo, redo, trim and reset, including empty attempts. Record optional returned entry only for successful undo/redo. Derive total from the lists. Check catalog membership, bounds, exact sum, depths, budget, order, correct returned top, conservation on moves, redo invalidation and reduced persistence except reset. Check transition properties against the pre-state within actions or with bounded witness fields. Avoid unbounded counters. Exercise trim of an over-budget mixed stack separately in unit fixtures since public pushes restore the bound immediately.

In `odin/document/replay` import `..` and `../../../vendor/raven/quint-odin`. Use typed Driver decoding with a local manifest and reviewed adapters. Apply only decoded inputs to a fresh real History per trace. Compare initialization and every step, including optional return presence and full contents, ordered edit entries on both stacks, selections, charges, depths, budget, cached total and reduced. Provide read-only stack inspection by index. Compare each actual edit range and its removed and inserted bytes before reducing to catalog keys. Never seed actual fields from expected state. Keep persistent allocations outside the per-step arena, release returned entries after comparison and destroy failures and history on every exit. Reject unknown inputs. Retain seed, trace and first differing step. Shrink deterministic failures with the compiled runner and replay before and after correction.

## Acceptance evidence for implementation

- Port every assertion in edit_length_and_map_pos, replacement_endpoints_ignore_association, line_indexing_and_utf8, readonly_filter_matches_spec and undo_redo_roundtrip_and_budget. At budget 350 the three charges are 131, 133 and 135. Their sum is 399 despite the Rust comment. Evict only the first and retain 268.
- Reproduce the 240 doc and 220 twelve-action history oracle cases from `tests/lean_oracle.rs` and `tests/lean_oracle/history_heightmap.rs` under the baseline crate, using runDoc and runHistory formats. Convert valid boundaries using the appropriate original or resulting text. Preserve synthetic charges.
- Add all 24 filter combinations, insertion bias, deletion, reversed selections, touching composition, invalid and interior-byte edits, self-borrowed insertion, CRLF, trailing LF, empty text, extreme queries and boundary round trips. Test branch after undo, repeated moves, exact/zero/oversized budgets, sticky reduction, reset, clone independence and returned strings surviving destruction. Inject failure at each allocation and reserve, including partial clones, and check unchanged state, caller ownership and leak freedom.
- Run targeted Odin checks and tests on dev-2026-12, both Lean modules, Quint check, codegen drift check, bounded exploration and real ITF replay with `.raven/raven` and installed tools. Report bounds, seeds, trace counts and proof scope separately. Run `mise run test` as the repository check in the coordinator's permitted environment. Its build dependencies write outside this package and it does not by itself exercise this port.
- Keep generated traces, compiled outputs and complete foreground logs under `.raven`. Record command, final exit status and full log path per check. An incomplete log cannot establish success. Reserve `odin/document/tests` for minimized confirmed regressions. No dependency downloads, Git writes or publishing.
