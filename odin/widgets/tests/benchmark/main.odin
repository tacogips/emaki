#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:time"
import NS "core:sys/darwin/Foundation"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"
import gpu "emaki:gekko/gpu"

FRAMES :: 100
EVENTS :: 100
UPDATES :: 20

require :: proc(ok: bool, reason: string) {
	if !ok {panic(reason)}
}

Usage :: struct {calls, bytes, live: i64}
Meters :: struct {explicit, heap, temp: mem.Tracking_Allocator}

usage :: proc(m: ^Meters) -> Usage {
	result: Usage
	for a in ([3]^mem.Tracking_Allocator{&m.explicit, &m.heap, &m.temp}) {
		result.calls += a.total_allocation_count
		result.bytes += a.total_memory_allocated
		result.live += a.current_memory_allocated
	}
	return result
}

report :: proc(name: string, times: []i64) {
	fmt.printf("raw_ns %s", name)
	for ns in times {fmt.printf(" %d",ns)}
	fmt.println()
	slice.sort(times)
	fmt.printf("%s samples=%d median_ns=%d p95_ns=%d\n", name, len(times),
		times[(len(times)-1)/2], times[(len(times)*95+99)/100-1])
}

Host :: struct {
	f: ^gt.Fixture,
	color: gt.Color,
	v: paint.View,
	pixels: [2]int,
	n: int,
	m: Meters,
}

Observation :: struct {
	host: ^Host,
	pass: ^gpu.Pass,
	ticket: paint.Ticket,
	work: paint.Work,
}

observe :: proc(cmd: ^gpu.Command, user: rawptr) -> bool {
	o := (^Observation)(user)
	h := o.host
	enc := gpu.begin_overlay(cmd, o.pass)
	if enc == nil {return false}
	defer gpu.end_overlay(enc)
	err: w.Error
	o.ticket, o.work, err = paint.encode(&h.v, enc, gt.target(&h.color), h.pixels)
	return err == .None
}

verify_work :: proc(work: paint.Work, n: u64) {
	draws := (n+84)/85
	require(work.fill_instances == n && work.fill_draws == (1 if n > 0 else 0), "fill batch")
	require(work.lines == 0 && work.rasters == 0 && work.atlas_uploads == 0, "warm text work")
	require(work.stats.instances == n && work.stats.draw_calls == draws &&
		work.stats.scissor_sets == 0 && work.stats.flushes == draws &&
		work.stats.page_switches == 0 && work.stats.texture_binds == (1 if n > 0 else 0), "atlas batches")
}

finish :: proc(h: ^Host, cmd: ^gt.Command, ticket: paint.Ticket) {
	require(gt.commit(cmd) == .Ok, "commit")
	st := gt.wait(cmd)
	for st == .Pending {st = gt.wait(cmd)}
	require(st == .Ok, "wait")
	require((ticket.serial != 0) == (h.n != 0), "pin")
	if h.n != 0 {require(paint.retire(&h.v, ticket) == .None, "retire")}
}

// Observation and readback use a separate submission outside the timed loop.
diagnose :: proc(h: ^Host, scale: int) {
	cmd: gt.Command
	before := gt.native_counts(h.f)
	require(gt.begin(h.f, &cmd, &h.color, h.pixels) == .Ok, "diagnostic begin")
	pass, code := gt.pass(&cmd, .Clear, {0,0,0,1})
	require(code == .Ok, "pass")
	o := Observation{host=h, pass=pass}
	counts, _, invoked, ok, status := gt.observe(&cmd, observe, &o)
	require(invoked && ok && status == .Ok && counts.opens == 1 && counts.ends == 1, "observation")
	verify_work(o.work, u64(h.n))
	require(counts.draws == o.work.fill_draws + o.work.stats.draw_calls &&
		counts.instances == 2*u64(h.n), "actual draws and instances")
	require(gt.stage_bgra(&cmd,h.pixels) == .Ok, "stage")
	finish(h, &cmd, o.ticket)
	pixels, read := gt.take_bgra(&cmd)
	defer delete(pixels)
	require(read == .Ok && len(pixels) == 4*h.pixels.x*h.pixels.y, "BGRA")
	require(gt.close(&cmd) == .Ok, "diagnostic close")
	after := gt.native_counts(h.f)
	require(after.submits == before.submits+1 && after.copies == before.copies+1, "diagnostic submission")
	sum: u64
	for b,i in pixels {sum += u64(b)*u64(1+i%251)}
	require(sum > 0, "checksum")
	if h.n == 0 {
		for i in 0..<len(pixels)/4 {
			require(pixels[i*4] == 0 && pixels[i*4+1] == 0 && pixels[i*4+2] == 0 && pixels[i*4+3] == 255, "empty clear")
		}
	}
	for i in 0..<h.n {
		b, found := paint.box(&h.v,i)
		require(found && b.visible && b.rect.left+b.rect.width <= 1024 && b.rect.height <= 56, "row fit")
		ink := false
		for y in int(b.bounds.y0*f32(scale))..<int(b.bounds.y1*f32(scale)) {
			for x in int(b.bounds.x0*f32(scale))..<int(b.bounds.x1*f32(scale)) {
				if pixels[4*(y*h.pixels.x+x)+1] > 64 {ink = true}
			}
		}
		require(ink, "missing glyph")
	}
	fmt.printf("observed %v atlas %v checksum=%d\n", counts, o.work.stats, sum)
}

frame :: proc(h: ^Host) -> (encode, total: i64, uploads: u64) {
	NS.scoped_autoreleasepool()
	before := gt.native_counts(h.f)
	cmd: gt.Command
	start := time.tick_now()
	require(gt.begin(h.f, &cmd, &h.color, h.pixels) == .Ok, "begin")
	enc, code := gt.open(&cmd, .Clear, {0,0,0,1})
	require(code == .Ok && enc != nil, "open")
	ticket: paint.Ticket
	work: paint.Work
	err: w.Error
	a := usage(&h.m)
	{
		context.allocator = mem.tracking_allocator(&h.m.heap)
		context.temp_allocator = mem.tracking_allocator(&h.m.temp)
		t := time.tick_now()
		ticket, work, err = paint.encode(&h.v, enc, gt.target(&h.color), h.pixels)
		encode = i64(time.tick_diff(t, time.tick_now()))
	}
	require(err == .None && a == usage(&h.m), "warm encode failure or allocation")
	require(gt.end(&cmd) == .Ok, "end")
	finish(h, &cmd, ticket)
	total = i64(time.tick_diff(start, time.tick_now()))
	require(gt.close(&cmd) == .Ok, "close")
	after := gt.native_counts(h.f)
	require(after.encoders_opened == before.encoders_opened+1 &&
		after.encoders_ended == before.encoders_ended+1 && after.submits == before.submits+1 &&
		after.commands_made == before.commands_made+1 && after.commands_released == before.commands_released+1 &&
		after.copies == before.copies, "native lifecycle")
	verify_work(work, u64(h.n))
	return encode, total, work.fill_uploads
}

workload :: proc(f: ^gt.Fixture, pal: ^decor.Palette, n, scale: int) {
	NS.scoped_autoreleasepool()
	h := Host{f=f, pixels={1024*scale,512*scale}, n=n}
	fmt.printf("workload n=%d scale=%d pixels=%v\n", n, scale, h.pixels)
	require(gt.make_color(f, &h.color, h.pixels, .Private) == .Ok, "allocate color")
	defer require(gt.release_color(&h.color) == .Ok, "release color")
	for a in ([3]^mem.Tracking_Allocator{&h.m.explicit, &h.m.heap, &h.m.temp}) {
		mem.tracking_allocator_init(a, context.allocator)
	}
	items: [128]w.Item
	rows: [8]w.Row
	for i in 0..<n {items[i] = w.button(auto_cast i+1, "A", 1)}
	rc := max(1,(n+15)/16)
	for i in 0..<rc {
		rows[i] = w.toolbar({8,f64(8+56*i)}, {0,0,1024,512}, items[i*16:min(n,i*16+16)])
	}
	times: [UPDATES]i64
	cold, both, changed, ready: Usage
	{
		context.allocator = mem.tracking_allocator(&h.m.heap)
		context.temp_allocator = mem.tracking_allocator(&h.m.temp)
		require(paint.init(&h.v, gt.renderer(f), mem.tracking_allocator(&h.m.explicit)) == .None, "init")
		for i in 0..<UPDATES+6 {
			// A distinct intermediate publication exercises replacement. Restore
			// the measured label in both slots before collecting update samples.
			if n > 0 {items[0].label = "B" if i == 2 else "A"}
			start := time.tick_now()
			_, err := paint.update(&h.v, {1024,512}, scale, rows[:rc], pal, "", 14)
			elapsed := i64(time.tick_diff(start, time.tick_now()))
			require(err == .None && paint.box_count(&h.v) == n, "update")
			work := paint.last_update_work(&h.v)
			expected := u64(1) if n != 0 else u64(0)
			if i == 2 && n > 1 {expected = 2}
			require(work.lines == expected && work.rasters == expected && work.atlas_uploads == expected, "label reuse")
			if i == 0 {fmt.printf("lines=%d rasters=%d atlas_uploads=%d\n",work.lines,work.rasters,work.atlas_uploads)}
			switch i {
			case 0: cold = usage(&h.m)
			case 1: both = usage(&h.m)
			case 2: changed = usage(&h.m)
			case 5: ready = usage(&h.m)
			}
			if i >= 6 {times[i-6] = elapsed}
		}
	}
	stable := usage(&h.m)
	require(stable.live == ready.live && stable.live == both.live, "retained update growth")
	fmt.printf("cold %v replacement_calls=%d replacement_bytes=%d update_calls=%d update_bytes=%d retained=%d\n",
		cold, changed.calls-both.calls, changed.bytes-both.bytes, stable.calls-ready.calls, stable.bytes-ready.bytes, stable.live)
	diagnose(&h, scale)
	frame(&h)
	events: [FRAMES*EVENTS]i64
	encodes, frames: [FRAMES]i64
	uploads: u64
	before := gt.native_counts(f)
	warm := usage(&h.m)
	for i in 0..<FRAMES {
		{
			context.allocator = mem.tracking_allocator(&h.m.heap)
			context.temp_allocator = mem.tracking_allocator(&h.m.temp)
			for j in 0..<EVENTS {
				e := w.Event{.Move,{12,12}}
				switch j%5 {
				case 0: e.kind = .Cancel
				case 1: e.kind = .Down
				case 2: e.point = {1000,500}
				case 4: e.kind = .Up
				}
				if j == EVENTS-1 && i%2 == 0 {e.kind = .Move}
				t := time.tick_now()
				_, err := paint.event(&h.v, e)
				events[i*EVENTS+j] = i64(time.tick_diff(t,time.tick_now()))
				require(err == .None, "event")
			}
		}
		require(usage(&h.m) == warm, "pointer allocation")
		require((paint.inspect(&h.v).pressed != 0) == (n > 0 && i%2 == 0), "pressed transition")
		count: u64
		encodes[i], frames[i], count = frame(&h)
		uploads += count
	}
	after := gt.native_counts(f)
	require(usage(&h.m) == warm && uploads == (FRAMES if n > 0 else 0), "warm growth or missed color change")
	fmt.printf("warm calls=0 bytes=0 fill_uploads=%d encoders=%d submits=%d\n",uploads,
		after.encoders_opened-before.encoders_opened, after.submits-before.submits)
	report("update", times[:])
	report("event", events[:])
	report("encode", encodes[:])
	report("completed_frame", frames[:])
	{
		context.allocator = mem.tracking_allocator(&h.m.heap)
		context.temp_allocator = mem.tracking_allocator(&h.m.temp)
		_, close_err := paint.close(&h.v)
		require(close_err == .None, "close view")
	}
	for a in ([3]^mem.Tracking_Allocator{&h.m.explicit, &h.m.heap, &h.m.temp}) {
		require(a.current_memory_allocated == 0 && len(a.allocation_map) == 0 &&
			len(a.bad_free_array) == 0, "unbalanced allocator")
		mem.tracking_allocator_destroy(a)
	}
	fmt.printf("verified n=%d scale=%d\n",n,scale)
}

main :: proc() {
	f: gt.Fixture
	require(gt.init(&f) == .Ok, "fixture")
	defer require(gt.destroy(&f) == .Ok, "destroy")
	name, status := gt.device_name(&f)
	require(status == .Ok && len(name) != 0, "device")
	defer delete(name)
	fmt.println("device",name)
	pal: decor.Palette
	require(decor.palette_init_default(&pal) == .None, "palette")
	defer decor.palette_destroy(&pal)
	pal.status_bg, pal.text, pal.active_line = {1,0,0,1}, {0,1,0,1}, {0,0,1,1}
	for scale in 1..=2 {
		for n in ([6]int{0,1,16,85,86,128}) {workload(&f,&pal,n,scale)}
	}
}
