package main

import "core:fmt"
import d "../../odin/document"

// Translate only valid UTF-8 boundaries to the scalar offsets used by Lean.
scalar_index :: proc(text: string, offset: uint) -> int {
    n := 0
    for _, i in text {
        if uint(i) == offset {return n}
        n += 1
    }
    ensure(offset == uint(len(text)), "invalid mapped byte position")
    return n
}

main :: proc() {
    original :: "a漢😀b"
    offsets := [?]uint{0, 1, 4, 8, 9}
    alphabet := [?]string{"x", "漢", "😀", "\ufffc"}
    // Enumerate every valid range, input position and character in the Rust oracle.
    for start in 0..<len(offsets) {
        for end in start..<len(offsets) {
            for pos in 0..<len(offsets) {
                for insert in alphabet {
                    doc: d.Document
                    ensure(d.document_init(&doc, original) == .None)
                    defer d.document_destroy(&doc)
                    edit := d.edit_make(offsets[start], offsets[end], insert)
                    applied, err := d.document_apply_edit(&doc, edit)
                    ensure(applied && err == .None)
                    text := d.document_text(&doc)
                    before, valid_b := d.edit_map_pos(edit, .Before, offsets[pos])
                    after, valid_a := d.edit_map_pos(edit, .After, offsets[pos])
                    anchor := offsets[pos+2] if pos+2 < len(offsets) else uint(len(original)+1)
                    sel := d.selection_clamp({anchor, offsets[pos]}, len(original))
                    span, valid_r := d.range_map_through({offsets[min(start,pos)], offsets[max(end,pos)]}, edit)
                    ensure(valid_b && valid_a && valid_r)
                    for ch in insert {
                        fmt.print(start, end, pos, int(ch),
                                  scalar_index(text, before), scalar_index(text, after),
                                  scalar_index(original, sel.anchor), scalar_index(original, sel.head),
                                  scalar_index(text, span.from), scalar_index(text, span.to),
                                  scalar_index(text, uint(len(text))))
                    }
                    for ch in text {fmt.printf(" %d", int(ch))}
                    fmt.println()
                }
            }
        }
    }
}
