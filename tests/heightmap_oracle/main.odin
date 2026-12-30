package main

import "core:fmt"
import "core:os"
import h "../../odin/heightmap"

// Lists of overrides, so that prefix sums accumulate across sparse entries: default height,
// line count, viewport and per entry (line, above, below, text height). All small integers,
// which binary32 represents exactly. The first is the reviewed witness: starts 0 14 24 31 41.
Sparse :: struct {
	lh, count, view: uint,
	entries:         [][4]uint,
}

LISTS := []Sparse {
	{10, 4, 12, {{0, 0, 0, 14}, {2, 0, 0, 7}}},
	{10, 6, 15, {{1, 3, 2, 4}, {2, 0, 5, 10}, {4, 2, 0, 25}}},
	{7, 8, 20, {{0, 2, 1, 1}, {3, 0, 0, 2}, {6, 4, 4, 3}, {7, 0, 0, 19}}},
	{12, 5, 1, {{0, 0, 0, 1}, {1, 0, 0, 1}, {2, 0, 0, 1}, {3, 0, 0, 1}, {4, 0, 0, 1}}},
}

// The most overrides one list row may hold.
MAX_ENTRIES :: 5

// Run with "oversized" to show that a longer row is refused.
OVERSIZED := Sparse{10, 6, 15, {{0, 0, 0, 1}, {1, 0, 0, 1}, {2, 0, 0, 1}, {3, 0, 0, 1}, {4, 0, 0, 1}, {5, 0, 0, 1}}}

// `list` rows: the inputs, then every line start and the total, the inverse of every integer
// height up to one past the total, and the visible range at each of those scroll positions.
emit_list :: proc(row: Sparse) -> bool {
    block_storage: [MAX_ENTRIES]h.Block_Entry
    text_storage: [MAX_ENTRIES]h.Text_Update
    n := len(row.entries)
    if n > MAX_ENTRIES {
        fmt.eprintfln("list of %d overrides exceeds the storage of %d", n, MAX_ENTRIES)
        return false
    }
    blocks, texts := block_storage[:n], text_storage[:n]
    for e, i in row.entries {
        blocks[i] = {line = e[0], above = f32(e[1]), below = f32(e[2])}
        texts[i] = {e[0], f32(e[3])}
    }
    hm: h.Heightmap
    h.init(&hm, f32(row.lh))
    defer h.destroy(&hm)
    h.set_line_count(&hm, row.count)
    h.set_blocks(&hm, blocks)
    h.set_text_heights(&hm, texts)
    fmt.print("list", row.lh, row.count, row.view)
    for e in row.entries {fmt.print("", e[0], e[1], e[2], e[3])}
    fmt.print("\t")
    total := uint(h.total_height(&hm))
    for line in 0 ..< row.count {fmt.print(uint(h.line_start(&hm, line)), "")}
    fmt.print(total)
    for y in 0 ..= total + 1 {
        line, region := h.line_at_height(&hm, f32(y))
        first, last := h.visible_range(&hm, f32(y), f32(row.view))
        fmt.print("", line, int(region), first, last)
    }
    fmt.println()
    return true
}

// Preserve the Rust oracle's xorshift64 seed, operation order and row layout.
main :: proc() {
    if len(os.args) > 1 && os.args[1] == "oversized" {
        os.exit(0 if emit_list(OVERSIZED) else 1)
    }
    seed := u64(0x0123_4567_89ab_cdef)
    for i in 0..<220 {
        seed ~= seed << 13
        seed ~= seed >> 7
        seed ~= seed << 17
        lh := uint(seed % 20 + 1)
        count := uint((seed >> 8) % 15 + 1)
        block := uint(seed >> 16) % count
        above := uint(seed >> 24) % 12
        below := uint(seed >> 32) % 12
        th := uint(seed >> 40) % 30 + 1
        query := uint(seed >> 48) % count
        y := uint(seed >> 10) % 350 if i != 0 else uint(0)
        scroll := uint(seed >> 20) % 350
        view := uint(seed >> 30) % 120

        hm: h.Heightmap
        h.init(&hm, f32(lh))
        defer h.destroy(&hm)
        h.set_line_count(&hm, count)
        h.set_blocks(&hm, []h.Block_Entry{{line=block, above=f32(above), below=f32(below)}})
        h.set_text_heights(&hm, []h.Text_Update{{block, f32(th)}})
        at, region := h.line_at_height(&hm, f32(y))
        first, last := h.visible_range(&hm, f32(scroll), f32(view))
        fmt.println(lh, count, block, above, below, th, query, y, scroll, view,
                    uint(h.line_top(&hm, query)), uint(h.total_height(&hm)), at,
                    int(region), first, last, uint(h.clamp_scroll(&hm, f32(scroll), f32(view))))
    }
    for row in LISTS {
        if !emit_list(row) {os.exit(1)}
    }
}
