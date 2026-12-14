package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import doc "../../odin/document"
import hop "../../odin/hop"

number :: proc(s: string) -> uint {
	n, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return n
}

main :: proc() {
	dir := os.args[1]
	table, err := os.read_entire_file(fmt.tprintf("%s/targets", dir), context.allocator)
	assert(err == nil)
	defer delete(table)
	rows := strings.split(string(table), "\n")
	defer delete(rows)
	hits := make([dynamic]hop.Target)
	defer delete(hits)
	last := max(uint)
	d: doc.Document
	defer doc.document_destroy(&d)
	checked := 0
	for row, i in rows {
		if len(row) == 0 {continue}
		fields := strings.split(row," ",context.temp_allocator)
		id := number(fields[0])
		if id != last {
			if d.ready {doc.document_destroy(&d)}
			text, e := os.read_entire_file(fmt.tprintf("%s/input-%d",dir,id), context.allocator)
			assert(e == nil)
			assert(doc.document_init(&d, string(text)) == .None)
			delete(text)
			last = id
		}
		scan := hop.Scan{row_from=number(fields[1]),row_to=number(fields[2]),head=number(fields[3])}
		kind := hop.Kind(number(fields[4]))
		assert(hop.scan_targets(&hits, &d, scan, kind, rune(number(fields[5]))) == .None)
		assert(len(fields) == 7 + int(number(fields[6])))
		if len(hits) != len(fields)-7 {fmt.panicf("case %d count %d expected %s",i,len(hits),fields[6])}
		for hit, rank in hits {
			if hit.byte != number(fields[rank+7]) {fmt.panicf("case %d rank %d at %d expected %s",i,rank,hit.byte,fields[rank+7])}
			assert(doc.document_line_col_to_offset(&d, hit.row, hit.col) == hit.byte)
		}
		checked += 1
		free_all(context.temp_allocator)
	}
	assert(checked == 4099)
	fmt.println("Matched Rust target order and scalar boundaries for",checked,"Hop queries")
}
