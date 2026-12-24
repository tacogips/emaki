#+build darwin
#+test
package emaki_workspace_host

// The Stream API and its service demand without a window, and pane
// construction under allocation failure.

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import composer "../composer"
import page "../page"
import strip "../strip"

@(private = "file")
stream_specs :: proc() -> [2]Pane_Spec {
	return {
		{kind = .Stream, title = "Stream", width = strip.proportion(1, 2)},
		{kind = .Draw, title = "Draw", width = strip.proportion(1, 2)},
	}
}

// Fails the next allocation once it is armed.
@(private = "file")
Stream_Trip :: struct {
	backing:       mem.Allocator,
	remaining:     int, // allocations still admitted, negative admits all
	tripped:       bool,
}

// odin/heightmap ends the process on a failed allocation by design, for every
// editor engine. Its requests are always admitted and are not under test here.
@(private = "file")
stream_fail_fast :: proc(loc: runtime.Source_Code_Location) -> bool {
	return strings.has_suffix(loc.file_path, "odin/heightmap/heightmap.odin")
}

@(private = "file")
stream_trip :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	trip := (^Stream_Trip)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if stream_fail_fast(loc) {break}
		if trip.remaining == 0 {
			trip.tripped = true
			return nil, .Out_Of_Memory
		}
		trip.remaining -= 1
	}
	return trip.backing.procedure(trip.backing.data, mode, size, alignment, old, old_size, loc)
}

@(private = "file")
entry_text :: proc(t: ^testing.T, ws: ^Workspace, id: u64) -> string {
	entry, found := composer.controller_history_entry_by_id(&ws.boxes[0].stream.controller, id)
	testing.expect(t, found)
	return entry.content
}

@(test)
stream_api_admission :: proc(t: ^testing.T) {
	_, nil_err := stream_start(nil, 1)
	testing.expect_value(t, nil_err, Error.Invalid)
	ws: Workspace
	_, zero_err := stream_start(&ws, 1)
	testing.expect_value(t, zero_err, Error.Invalid)

	trip := Stream_Trip{backing = context.allocator, remaining = -1}
	specs := stream_specs()
	if !testing.expect_value(t, init(&ws, {}, specs[:], {stream_trip, &trip}), Error.None) {return}
	key, draw := ws.dec_keys[0], ws.dec_keys[1]

	_, unknown := stream_start(&ws, 99)
	testing.expect_value(t, unknown, Error.No_Pane)
	_, kind := stream_start(&ws, draw)
	testing.expect_value(t, kind, Error.Invalid)

	id, err := stream_start(&ws, key)
	testing.expect_value(t, err, Error.None)
	applied, aerr := stream_append(&ws, key, id, "ab")
	testing.expect(t, applied && aerr == .None)
	_, utf := stream_append(&ws, key, id, "\xff")
	testing.expect_value(t, utf, Error.Invalid)

	// A refused growth changes nothing and does not fail the workspace.
	long: [4096]u8
	for &c in long {c = 'x'}
	trip.remaining = 0
	applied, aerr = stream_append(&ws, key, id, string(long[:]))
	trip.remaining = -1
	testing.expect(t, trip.tripped && !applied && aerr == .Allocation && !ws.failed)
	testing.expect_value(t, entry_text(t, &ws, id), "ab")

	done, derr := stream_finish(&ws, key, id)
	testing.expect(t, done && derr == .None)
	applied, aerr = stream_append(&ws, key, id, "late")
	testing.expect(t, !applied && aerr == .None)
	applied, aerr = stream_append(&ws, key, 42, "late")
	testing.expect(t, !applied && aerr == .None)
	done, derr = stream_finish(&ws, key, 42)
	testing.expect(t, !done && derr == .None)
	testing.expect_value(t, entry_text(t, &ws, id), "ab")

	refused :: proc(t: ^testing.T, ws: ^Workspace, key, id: u64, want: Error, loc := #caller_location) {
		_, serr := stream_start(ws, key)
		_, aerr := stream_append(ws, key, id, "no")
		_, ferr := stream_finish(ws, key, id)
		testing.expect_value(t, serr, want, loc = loc)
		testing.expect_value(t, aerr, want, loc = loc)
		testing.expect_value(t, ferr, want, loc = loc)
	}
	b := ws.boxes[0]
	ws.frame.valid = true
	refused(t, &ws, key, id, .Busy)
	ws.frame.valid = false
	b.stream.adapter.busy = true
	refused(t, &ws, key, id, .Busy)
	b.stream.adapter.busy = false
	b.retiring = true
	refused(t, &ws, key, id, .Stale)
	b.retiring, b.dead = false, true
	refused(t, &ws, key, id, .Stale)
	b.dead = false
	ws.boxes[0] = nil
	refused(t, &ws, key, id, .No_Pane)
	ws.boxes[0] = b
	ws.failed = true
	refused(t, &ws, key, id, .Stale)
	ws.failed, ws.closed = false, true
	refused(t, &ws, key, id, .Stale)
	testing.expect_value(t, entry_text(t, &ws, id), "ab")

	testing.expect_value(t, destroy(&ws), Error.None)
	refused(t, &ws, key, id, .Invalid)
}

@(private = "file")
Service_Probe :: struct {
	answers: [3]bool,
	calls:   int,
}

@(private = "file")
probe_service :: proc(user: rawptr, key: u64, now: u64) -> bool {
	p := (^Service_Probe)(user)
	answer := p.calls < len(p.answers) && p.answers[p.calls]
	p.calls += 1
	return answer
}

@(test)
stream_service_arming :: proc(t: ^testing.T) {
	probe := Service_Probe{answers = {true, true, false}}
	specs := stream_specs()
	ws: Workspace
	cfg := Config{observer = {user = &probe, stream_service = probe_service}}
	if !testing.expect_value(t, init(&ws, cfg, specs[:]), Error.None) {return}
	defer testing.expect_value(t, destroy(&ws), Error.None)
	key := ws.dec_keys[0]

	testing.expect(t, !stream_demand(&ws))
	stream_service_panes(&ws, 1)
	testing.expect_value(t, probe.calls, 0)
	_, err := stream_start(&ws, key)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, stream_demand(&ws))
	for now in 2 ..< u64(8) {stream_service_panes(&ws, now)}
	testing.expect_value(t, probe.calls, 3)
	testing.expect(t, !stream_demand(&ws))

	_, err = stream_start(&ws, key)
	testing.expect_value(t, err, Error.None)
	probe = {answers = {true, true, true}}
	ws.closed = true
	stream_service_panes(&ws, 9)
	testing.expect_value(t, probe.calls, 0)
}

@(private = "file")
stream_page_count :: proc(state: rawptr) -> u32 {return 1}

@(test)
stream_init_failures_leave_nothing :: proc(t: ^testing.T) {
	spec := [1]Pane_Spec{{kind = .Stream, title = "Stream", width = strip.proportion(1, 2)}}
	failures := 0
	for admitted in 0 ..< 200 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		trip := Stream_Trip{backing = mem.tracking_allocator(&track), remaining = admitted}
		ws: Workspace
		err := init(&ws, {}, spec[:], {stream_trip, &trip})
		if !trip.tripped {
			testing.expect_value(t, err, Error.None)
			trip.remaining = -1
			testing.expect_value(t, destroy(&ws), Error.None)
			testing.expect_value(t, len(track.allocation_map), 0)
			break
		}
		failures += 1
		testing.expectf(t, err != .None, "allocation %d failed and init succeeded", admitted)
		testing.expectf(t, len(track.allocation_map) == 0, "allocation %d left %d allocations", admitted, len(track.allocation_map))
		testing.expect(t, !ws.modal_ok)
	}
	// The workspace, the box, the pane state and the engine all allocate.
	testing.expect(t, failures >= 5)

	table := page.Page_Source_Table{page_count = stream_page_count}
	source := page.Page_Source{table = &table}
	width := strip.proportion(1, 2)
	nine := [MAX_PANES]Pane_Spec{
		{kind = .Code, title = "Code", width = width},
		{kind = .Document, title = "Document", width = width},
		{kind = .Rich, title = "Rich", width = width},
		{kind = .Draw, title = "Draw", width = width},
		{kind = .Diagram, title = "Diagram", width = width, diagram_ops = `[]`},
		{kind = .Reader, title = "Reader", width = width},
		{kind = .Catalog, title = "Catalog", width = width},
		{kind = .Scans, title = "Scans", width = width},
		{kind = .Stream, title = "Stream", width = width},
	}
	testing.expect_value(t, MAX_PANES, 9)
	ws: Workspace
	err := init(&ws, {book = source, scans = source}, nine[:])
	testing.expect(t, err != .Invalid)
	if err == .None {testing.expect_value(t, destroy(&ws), Error.None)}

	twice := [2]Pane_Spec{spec[0], spec[0]}
	testing.expect_value(t, init(&ws, {}, twice[:]), Error.Invalid)
}
