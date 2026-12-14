# Sparse heightmap for Odin

## Scope and evidence

Port the in-memory geometry API from commit `6937479572a8e8fa83aecd514469fa73a44d409d`. Use these files from that tree even where the staged migration has removed them.

- `crates/emaki-core/src/heightmap.rs` defines observable behavior, floating-point evaluation order and the mixed-line test.
- `crates/emaki-core/tests/lean_oracle/history_heightmap.rs` defines the `heightmap` comparison cases.
- `proofs/Main.lean` defines the `runHeightmap` wire format. `proofs/Emaki/Heightmap.lean` supplies the independent mathematical specification.

Keep package `heightmap` independent of rendering, IO and Lean at runtime. Target Odin dev-2026-12. This document proposes the API and checks for a later implementation.

## Representation and lifetime

Use zero-based `uint` for Rust `usize` line numbers and counts, `int` for Odin array positions, `f32` for pixels and `u64` for revision. Define `Line_Region` with explicit Above = 0, Text = 1, Below = 2. A `Block_Entry` holds line, above, below, has_text_height and text_height. Zero the unused payload. A text update is a (line, height) pair.

- `init` replaces Rust `new` and takes a fresh destination, default height H and allocator (default context allocator). Start with count N = 0, revision 0, empty blocks and owned prefix [0]. Expose line_height, line_count and revision through read-only queries. A zeroed struct alone is uninitialized.
- The caller owns the map. Pass by pointer, keep fields package-controlled and return query results by value. Use `defer destroy(&hm)` after initialization. Destroy frees both dynamic arrays with their owning allocator and resets the struct. The allocator must outlive the map. Ordinary struct assignment aliases storage. For Rust Clone semantics provide an explicit deep clone into fresh storage including revision and prefix.
- Borrow input slices only through the call. Build candidates independently using the map allocator. One option is a temporary map keyed by line, updated in input order, then sorting the unique keys. Defer cleanup of temporary storage and discarded candidates. Compare normalized entries fieldwise before replacing storage. On change build the new prefix, transfer both arrays once and free the old arrays. Never retain pointers across growth.
- Use fail-fast allocation and size checks consistent with an infallible API. Check capacity for B + 1 prefix values and allocation byte sizes before allocating. Never allocate by N. Guard revision increments against exhaustion (trap at u64 maximum, matching checked Rust builds). The source uses ordinary addition and can wrap in unchecked builds.

## Mutation contracts

Use an always-enabled assertion for finite H > 0 at construction and on every height update. Use absolute binary32 epsilon E = 2^-23. Each qualifying change increments revision exactly once.

| Operation | Result and revision rule |
| --- | --- |
| set_line_height(px) | Ignore differences ≤ E. Otherwise assign H and increment, even when empty. Rebuild prefix only if any override exists. Retain explicit heights even if now equal to H. |
| set_line_count(n) | Equal count does nothing. Otherwise set N, drop lines ≥ N and rebuild prefix. Increment iff there were entries **before** resizing, even on growth or when all are removed. Regrowth never restores discarded entries. |
| set_blocks(entries) | Replace all widget spacing. Skip the entire row if out of bounds or either spacing is negative or nonfinite. Ignore incoming text fields. Add duplicate above and below separately in input order from zero. Restore every old explicit text height, including lines absent from input. Drop rows with zero spacing on both sides and no override. |
| set_text_heights(entries) | Keep only old nonzero widget spacing, clearing all old overrides first. Accept only in-range finite positive heights with absolute difference from H > E. Last valid duplicate wins. A later rejected value leaves an earlier valid candidate intact. |

Both batch setters rebuild prefix and increment only when the resulting sorted entries differ by exact numeric and presence equality. Empty or entirely rejected input clears the replaced component. A stored override equal to a newly changed H still affects subsequent H changes.

## Geometry and refinement obligations

Let B be the number of entries. Require strictly increasing unique keys below N, nonnegative widget heights, positive finite custom heights and no redundant empty rows. These correspond to Lean `BlocksWf` and `Heightmap.Wf` with additional storage normalization. For any line i let A(i) = block_above(i), D(i) = block_below(i) (both default zero), and T(i) = text_height(i) (default H). Use lower_bound(i), the first position with key ≥ i or B, for all three lookups. Missing and out-of-range lines use defaults. Forward coordinates extrapolate without clamping.

For entry j, compute delta as (above + below) + (custom − H if present, else 0). Maintain

    len(P) = B + 1
    P[0] = 0
    P[j+1] = P[j] + delta(j)
    S(i) = f32(i) * H + P[lower_bound(i)]
    line_start(i) = S(i)
    line_top(i) = S(i) + A(i)
    total_height() = S(N) = f32(N) * H + P[B]

In exact arithmetic the prefix contains precisely the deviations of earlier slots from H. Subtracting successive starts gives S(i+1) − S(i) = A(i) + T(i) + D(i) > 0, including unlisted lines. With S(0) = 0 this recovers Lean's recursive lineStart. A short custom line can decrease P. Search by slot start, never by prefix value.

### Inverse lookup

1. Empty maps return (0, Text). For y < 0 return line 0, Above if A(0) > 0, otherwise Text. For y ≥ total return (N−1, Text), even with trailing below spacing.
2. Binary search [0, B) for the first entry start greater than y. Compute each start directly from its key and P[mid]. For ordered starts and comparable y, all entries before low start ≤ y and all at or beyond high start > y. Use low + (high−low)/2. Advance low on ≤, otherwise lower high.
3. At convergence k = low. If k > 0 test entry k−1 against successive exclusive ends start + above, then + T, then + below. Return Above, Text or Below at the first strict less-than hit. Equality advances to the next region or slot.
4. Otherwise the surrounding ordinary lines share correction P[k]. Return (min(saturating_uint(floor((y−P[k])/H)), N−1), Text). Match Rust float casts by handling NaN and negatives as zero and positive overflow as uint maximum before conversion. NaN y fails every search comparison and yields (0, Text).

Queries cost O(log(B+1)) with constant work for empty maps. Total and scroll bounds cost O(1). Prefix rebuild costs O(B). For M inputs and K distinct candidate keys, aggregation plus sorting takes expected O(B + M + K log(K+1)) time and O(B + K) working storage.

### Scrolling

Use Rust f32 max semantics (one NaN selects the other operand). For scroll s and viewport v let V = max(v, 0). Return max_scroll = max(total − V, 0), and clamp_scroll = s clamped to [0, max_scroll], preserving NaN s. For visible_range return (0, 0) if empty. Otherwise take the line components

    from = line_at_height(max(s, 0)).line
    last = line_at_height(max(s + V, 0)).line
    to   = min(N, max(from, last + 1))

Return [from, to). Use the original s in the sum and sample the bottom endpoint itself. With H = 10, N = 3 and no entries, (s, v) = (0, 10) gives [0, 2), (10, 0) gives [1, 2), (−5, 10) gives [0, 1) and (40, 10) gives [2, 3).

## Proof limits and acceptance tests

Lean proves positive text and slot heights, strict start and top monotonicity, `lineAtHeight_lt` for nonempty maps, `lineAtHeight_lineTop` for valid lines of well-formed maps, `clampScroll_le` and `visibleRange_wf` (from ≤ to ≤ N). Its Nat model uses linear lookup. The prefix identity, binary search partition and gap formula above are port obligations. Lean does not verify Odin memory safety, mutation rules or floating-point behavior.

Keep binary32 intermediates and source grouping without reassociation or fused multiply-add. Finite inputs can overflow during aggregation. Rounding can collapse adjacent starts (e.g. H = 1 at line 2^24), and cancellation can affect gap division. Preserve Rust evaluation and branching in these cases. Restrict exact inverse assertions to cases with exact intermediate geometry and reliable floor division.

1. Replay the Rust unit case H = 18, N = 20, widgets (2,10,6), (7,0,24), override (5,30). Check all 20 text-top round trips, Above at S(2)+2, Below at top(2)+19 and the visible bounds at (0,100).
2. Reproduce 220 oracle rows with u64 seed 0x0123456789abcdef, applying XOR shifts left 13, right 7, left 17 sequentially once per row with 64-bit truncation. Let r(a,m) = (updated_seed >> a) mod m. In input order use H = 1+r(0,20), N = 1+r(8,15), block = r(16,N), above = r(24,12), below = r(32,12), th = 1+r(40,30), query = r(48,N), y = 0 on row zero else r(10,350), scroll = r(20,350), viewport = r(30,120). Set count, spacing and text in that order. Compare seven space-separated integers against the pinned Lean oracle or an independent dense Nat-equivalent reference for these small cases — top(query), total, hit line, region code, from, to, clamped scroll. Lean always stores some th, geometrically equivalent when th = H. These rows exercise one block per map and omit revision checks.
3. Add multi-entry dense comparisons with shorter overrides, adjacent entries, gaps and every region boundary. Cover empty maps, invalid H, signed zero, epsilon neighbors, duplicate order, nonfinite inputs, component clearing, resize revision rules, clone independence and allocator leak checks. Include negative scroll, exact total, zero and oversized viewports. Use Rust expectations for fractional and extreme values.
4. Once Odin sources exist, run `odin test odin/heightmap -out:.raven/heightmap-test` with the pinned toolchain. Keep generated evidence under `.raven`.
