// Run by hand: time, tracked memory and work of the wrapped history, with the
// scenario of section 2 of docs/migration/emaki-stream-history.md.
//
//	odin run tests/stream_history/measure -collection:emaki=odin -o:none
package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"
import composer "emaki:composer"
import cn "emaki:composer/native"
import sh "emaki:stream_history"
import "emaki:stream"

LINE :: "The quick brown fox jumps over the lazy dog and keeps running to the far end.\n"
ROUNDS :: 20

ignore :: proc(user: rawptr, event: composer.Submitted) {}

ms :: proc(since: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(since))}

measure :: proc(lines: int) -> bool {
	source := strings.repeat(LINE, lines)
	defer delete(source)

	// The scan alone, on an index of its own.
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	entry, _ := stream.stream_start_stream(&s)
	if ok, _ := stream.stream_append_by_id(&s, entry, source); !ok {return false}
	ix: sh.Index
	sh.index_init(&ix, context.allocator)
	at := time.tick_now()
	if sh.index_sync(&ix, &s, nil, true) != .None {return false}
	scan := ms(at)
	sh.index_destroy(&ix)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	c: composer.Controller
	a: cn.Adapter
	if composer.controller_init(&c, composer.config_default()) != .None {return false}
	defer composer.controller_destroy(&c)
	if !cn.embedded_open(&a, &c, ignore, nil, mem.tracking_allocator(&track)) {return false}
	defer cn.embedded_close(&a)
	// The history is the upper half: 400 by 400.
	if !cn.embedded_layout(&a, 0, 0, 400, 800) {return false}
	id, _, _ := cn.start_stream(&a)
	if found, err, _ := cn.append_by_id(&a, id, source); !found || err != .None {return false}

	layout := &a.history_layout
	at = time.tick_now()
	if !cn.embedded_prepare(&a) {return false}
	first := ms(at)
	work := layout.work
	fmt.printfln("%6d lines %8d bytes: scan %.2f ms, first prepare %.2f ms (scanned %d, measured %d, visited %d)",
		lines, len(source), scan, first, work.scanned, work.measured, work.visited)

	appended := 0.0
	for _ in 0 ..< ROUNDS {
		if found, _, _ := cn.append_by_id(&a, id, "x"); !found {return false}
		layout.work = {}
		at = time.tick_now()
		if !cn.embedded_prepare(&a) {return false}
		appended += ms(at)
	}
	work = layout.work
	fmt.printfln("             1-byte append %.2f ms (scanned %d, measured %d, visited %d)", appended / ROUNDS, work.scanned, work.measured, work.visited)

	clean := 0.0
	for _ in 0 ..< ROUNDS {
		layout.work = {}
		at = time.tick_now()
		if !cn.embedded_layout(&a, 0, 0, 400, 800) || !cn.embedded_prepare(&a) {return false}
		clean += ms(at)
	}
	work = layout.work
	fmt.printfln("             clean layout and prepare %.3f ms (scanned %d, measured %d, visited %d), tracked %.2f MB",
		clean / ROUNDS, work.scanned, work.measured, work.visited, f64(track.current_memory_allocated) / (1 << 20))
	return true
}

main :: proc() {
	for lines in ([3]int{1_000, 10_000, 50_000}) {
		if !measure(lines) {
			fmt.eprintln("measure failed at", lines)
			return
		}
	}
}
