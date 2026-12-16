#+build darwin
#+test
package video_source

import "core:testing"
import "core:sync"
import mp "../media_playback"
import "../rich"
import gt "../../vendor/gekko/gputest"
import pb "../../vendor/gekko/pixel_buffer"

@(private)
region_faults: struct {path, size: int}

@(private)
refusal: [Fault]int

@(private)
fault_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return {w = 1, h = 1, rate = 10, duration_ms = 100}, .None
}

@(private)
fault_open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {}, .Open
}

@(private)
fault_release :: proc(ctx: rawptr) {
	p := (^int)(ctx)
	p^ += 1
}

// Protect the shared instrumentation even when a caller uses the parallel test runner.
@(private)
counter_test_lock: sync.Mutex

@(test)
test_bridge_refusal_and_retry :: proc(t: ^testing.T) {
	sync.mutex_lock(&counter_test_lock)
	defer sync.mutex_unlock(&counter_test_lock)
	reset_counters()
	pb.reset_counters()
	defer refusal = {}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	text: rich.Text_Buffer
	testing.expect_value(t, rich.buffer_init(&text, "test"), .None)
	defer rich.buffer_destroy(&text)
	id, err := rich.append_element(&store, &text, .Block, rich.Video{src = "test.mov"}, rich.clamp_metrics(320, 200, 200))
	testing.expect_value(t, err, .None)
	s: mp.Session
	source := mp.Source{probe = fault_probe, open = fault_open}
	if !testing.expect_value(t, mp.session_init_manual(&s, source, {}, context.allocator), .None) {return}
	releases := 0
	defer {
		mp.dispose(&s)
		testing.expect_value(t, mp.join_destroy(&s).kind, .OK)
		testing.expect_value(t, releases, 1)
	}
	testing.expect_value(t, mp.bind(&s, &store, id), .None)
	{
		j, st := mp.take_work(&s)
		if !testing.expect_value(t, st.kind, .OK) {return}
		defer mp.job_release(&j)
		info, e := fault_probe(nil, "", {}, nil)
		ev := mp.job_event(&j, info, e)
		testing.expect(t, mp.deliver(&s, &ev).accepted)
	}
	data := [4]u8{22, 66, 33, 255}
	testing.expect_value(t, mp.play(&s).kind, .OK)
	job, status := mp.take_work(&s)
	if !testing.expect_value(t, status.kind, .OK) {return}
	defer mp.job_release(&job)
	testing.expect_value(t, mp.job_advance(&job, {kind = .Start}, nil).kind, .Open)
	testing.expect_value(t, mp.job_advance(&job, {kind = .Opened}, nil).kind, .Read)
	frame := mp.Frame{w = 1, h = 1, stride = 4, bytes = data[:], token = &releases, release = fault_release}
	if !testing.expect_value(t, mp.job_advance(&job, {kind = .Item, item = .Frame}, &frame).kind, .Show) {return}
	event := mp.job_event(&job, {}, .None)
	if !testing.expect(t, mp.deliver(&s, &event).accepted) {return}
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), .Ok)
	b: Bridge
	if !testing.expect_value(t, init(&b, &s, gt.renderer(&f), 1, context.allocator), .Ok) {return}
	defer testing.expect_value(t, destroy(&b), .Ok)
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&f, &color, {1,1}, .Shared), .Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color), .Ok)
	check_region_retry(t, &f, &b)
	for point in Fault {
		refusal[point] = 2
		if point == .Cancel {refusal[.Draw] = 2}
		for turn in 0 ..< 3 {
			k: gt.Command
			if !testing.expect_value(t, gt.begin(&f, &k, &color, {1,1}), .Ok) {return}
			_, opened := gt.open(&k, .Clear, {})
			testing.expect_value(t, opened, .Ok)
			testing.expect_value(t, gt.end(&k), .Ok)
			result := encode(&b, gt.handle(&k), gt.target(&color))
			testing.expect_value(t, result.playback.kind, .OK)
			testing.expect(t, !mp.snapshot(&s).consumer_held)
			if !testing.expect_value(t, gt.discard(&k), .Ok) {return}
			if turn != 1 {
				testing.expect_value(t, result.gpu, .Ok)
				testing.expect_value(t, result.phase, .Bound)
				testing.expect_value(t, discarded(&b, result.receipt), .Ok)
			} else {
				want := [Fault]pb.Status{.Control = .Allocation, .Scratch = .Allocation, .Acquire = .Mapping, .Draw = .Encoding, .Cancel = .Encoding}
				testing.expect_value(t, result.gpu, want[point])
				if point == .Cancel {
					testing.expect_value(t, result.cleanup, .Phase)
					testing.expect_value(t, result.phase, .Ready)
					testing.expect_value(t, destroy(&b), .Busy)
					testing.expect_value(t, discarded(&b, result.receipt), .Ok)
					testing.expect_value(t, discarded(&b, result.receipt), .Duplicate)
				} else {
					testing.expect_value(t, result.cleanup, .Ok)
					testing.expect_value(t, result.phase, .Vacant)
					testing.expect_value(t, result.receipt, Receipt{})
				}
			}
			c, p := counters(), pb.counters()
			testing.expect(t, c.tickets_live == 0 && c.scratch_live_bytes == 0 && c.upload_live_bytes == 0)
			testing.expect(t, c.consumer_acquires == c.consumer_drops && c.controls_made == c.controls_freed)
			testing.expect(t, p.input_retained == p.input_released && p.command_retained == p.command_released)
		}
		testing.expect_value(t, refusal, [Fault]int{})
	}
}

// A skipped import can fail to cancel without failing the draw. It must
// remain retryable and never publish or consume a command reference.
@(private)
check_region_retry :: proc(t: ^testing.T, f: ^gt.Fixture, b: ^Bridge) {
	size := [2]int{3, 1}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(f, &color, size, .Shared), .Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color), .Ok)
	visible := pb.Region{{0,0,3,1}, {1,0,1,1}, .Identity}
	hidden := pb.Region{{0,0,3,1}, {3,0,1,1}, .Identity}
	for i in 0 ..< 3 {
		k: gt.Command
		if !testing.expect_value(t, gt.begin(f, &k, &color, size), .Ok) {return}
		_, opened := gt.open(&k, .Clear, {})
		testing.expect_value(t, opened, .Ok)
		testing.expect_value(t, gt.end(&k), .Ok)
		if i != 0 {refusal[.Cancel] = 1}
		if i == 2 {refusal[.Draw] = 1}
		before := pb.counters()
		r, encoded := encode_region(b, gt.renderer(f), gt.handle(&k), gt.target(&color), visible if i == 2 else hidden)
		after := pb.counters()
		testing.expect(t, !encoded && r.playback.kind == .OK)
		testing.expect_value(t, r.gpu, pb.Status.Encoding if i == 2 else pb.Status.Ok)
		testing.expect_value(t, after.command_retained, before.command_retained)
		testing.expect_value(t, after.encoder_begins, before.encoder_begins)
		testing.expect_value(t, after.draw_requests, before.draw_requests)
		if i == 0 {
			testing.expect(t, r.cleanup == .Ok && r.phase == .Vacant && r.receipt == {})
		} else {
			testing.expect(t, r.cleanup == .Phase && r.phase == .Ready && !current(b, r.receipt))
			st, publish := poll(b, r.receipt)
			testing.expect(t, st == .Phase && !publish)
			testing.expect_value(t, destroy(b), .Busy)
			testing.expect_value(t, gt.discard(&k), .Ok)
			testing.expect_value(t, discarded(b, r.receipt), .Ok)
			testing.expect_value(t, discarded(b, r.receipt), .Duplicate)
			continue
		}

		// A clean skip leaves the same host command available for a visible layer.
		draw, bound := encode_region(b, gt.renderer(f), gt.handle(&k), gt.target(&color), visible)
		testing.expect(t, bound && draw.phase == .Bound && draw.gpu == .Ok)
		testing.expect_value(t, gt.stage_bgra(&k, size), .Ok)
		testing.expect(t, current(b, draw.receipt))
		testing.expect_value(t, gt.commit(&k), .Ok)
		testing.expect_value(t, gt.wait(&k), .Ok)
		got, read := gt.take_bgra(&k)
		defer delete(got)
		want := [12]u8{0,0,0,0, 33,66,22,255, 0,0,0,0}
		if testing.expect(t, read == .Ok && len(got) == len(want)) {
			for byte, j in want {testing.expect_value(t, got[j], byte)}
		}
		testing.expect_value(t, gt.close(&k), .Ok)
		st, publish := poll(b, draw.receipt)
		testing.expect(t, st == .Ok && publish)
	}
	testing.expect_value(t, refusal, [Fault]int{})
	testing.expect_value(t, counters().tickets_live, 0)
}
