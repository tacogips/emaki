package main

import "core:fmt"
import input "../../odin/mac/sync"
import ime "../../vendor/gekko/ime"
import text "../../vendor/gekko/text"

main :: proc() {
	prefixes := [?]string{"", "é\n", "日本語\r\n", "😀😀\n"}
	lines := [?]string{"", "text", "a😀猫", "e\u0301", "👩‍💻\t🦎", "\x00\u007f\u0080\u07ff\u0800", "\uffff\U00010000\U0010ffff"}
	for prefix, i in prefixes {
		for line, j in lines {
			tab: text.Index_Table
			if text.index_table_init(&tab, line) != .None {panic("index failed")}
			defer text.index_table_destroy(&tab)
			for start in 0 ..= 12 {
				for count in 0 ..= 12 {
					r := ime.Range{uint(start), uint(count)}
					a, b, err := input.doc_range_of_native(&tab, r, len(prefix), len(line), len(prefix)+len(line)+1)
					fmt.printf("%d %d %d %d ", i, j, start, count)
					switch err {
					case .None: fmt.printfln("%d %d", a, b)
					case .Native: fmt.println("invalid")
					case .Missing, .Geometry, .Narrow: panic("unexpected rejection")
					}
				}
			}
		}
	}
}
