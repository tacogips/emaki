package main

import "core:fmt"
import h "../../odin/heightmap"

// Preserve the Rust oracle's xorshift64 seed, operation order and row layout.
main :: proc() {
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
}
