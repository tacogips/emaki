#+build darwin
#+test
package emaki_strip_window

// Fakes shared by the host tests and mirrored by replay/: a recording environment (display,
// close, defer, wake), a counting text backend and a probe pane that logs every callback in
// order. Nothing here opens AppKit or creates a device.

import "base:runtime"
import "core:testing"
import strip "../strip"
import ctl "../strip_controller"
import gtext "../../vendor/gekko/text"
import paths "../../vendor/gekko/paths"
import gm "../../vendor/gekko/gpu"

// A custom draw operation that only counts its retirement (no GPU work).
Custom_Probe :: struct {
	slot: ^Slot_Res,
	outcome: Retirement,
	inc: u64,
	seq: u32,
	prepared: int,
	retired:  int,
}

custom_prepare :: proc(user: rawptr, viewport, clip: Rect, target: paths.Target) -> bool {
	(^Custom_Probe)(user).prepared += 1
	return true
}

custom_encode :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Target, target: paths.Target) -> bool {
	return true
}

custom_retire :: proc(user: rawptr) {
	p := (^Custom_Probe)(user)
	p.retired += 1
	if p.slot != nil {
		p.outcome, p.inc, p.seq = p.slot.retiring, p.slot.inc, p.slot.meta.seq
	}
}

Fake :: struct {
	displays:  int,
	closes:    int,
	defers:    int,
	arms:      int,
	cancels:   int,
	last_arm:  u64,
	defer_ok:  bool,
	made:      int,
	destroyed: int,
	fail_text: bool,
	events:    [dynamic]strip.Event,
}

fake_display :: proc(user: rawptr) {
	(^Fake)(user).displays += 1
}

fake_close :: proc(user: rawptr) {
	(^Fake)(user).closes += 1
}

fake_defer :: proc(user: rawptr) -> bool {
	f := (^Fake)(user)
	f.defers += 1
	return f.defer_ok
}

fake_arm :: proc(user: rawptr, deadline_ms: u64) {
	f := (^Fake)(user)
	f.arms += 1
	f.last_arm = deadline_ms
}

fake_cancel :: proc(user: rawptr) {
	(^Fake)(user).cancels += 1
}

fake_observe :: proc(user: rawptr, e: strip.Event) {
	f := (^Fake)(user)
	_, _ = append(&f.events, e)
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Text_Made, ok: bool) {
	f := (^Fake)(user)
	if f.fail_text {
		return {}, false
	}
	f.made += 1
	return Text_Made{sprite = gtext.Sprite{ready = true}, bytes = 100 + len(text), ascent = 10, descent = 3, advance = f64(len(text)) * 7}, true
}

fake_destroy_sprite :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	(^Fake)(user).destroyed += 1
}

fake_env :: proc(f: ^Fake) -> Env {
	return Env {
		user = f,
		display = fake_display,
		close = fake_close,
		defer_frame = fake_defer,
		arm_wake = fake_arm,
		cancel_wake = fake_cancel,
		observe = fake_observe,
		text = Text_Backend{user = f, make = fake_make, destroy = fake_destroy_sprite},
	}
}

// ---- probe pane --------------------------------------------------------------------------------

Probe_Kind :: enum u8 {
	Visibility,
	Layout,
	Draw,
	Focus,
	Event,
	Destroy,
}

Probe_Log :: struct {
	kind:   Probe_Kind,
	tier:   Tier,
	active: bool,
	event:  Event,
}

Probe :: struct {
	id:         Pane_Id,
	logs:       [dynamic]Probe_Log,
	layouts:    int,
	draws:      int,
	destroyed:  int,
	last:       Placement,
	reply:      Reply, // returned from every event
	fail_draw:  bool,
	label:      string, // drawn through the text cache when nonempty
	on_event:   proc(p: ^Probe, e: Event),
	host:       ^Host,
	// Results observed from inside a callback, asserted by the test body (a callback has no
	// test handle).
	seen_status:  Host_Status,
	seen_destroy: bool, // what a reentrant host_destroy returned
	seen_ran:     bool,
	custom:       ^Custom_Probe, // when set, draw also records a custom operation
}

probe_ops :: proc() -> Pane_Ops {
	return Pane_Ops {
		visibility = probe_visibility,
		layout = probe_layout,
		draw = probe_draw,
		focus = probe_focus,
		event = probe_event,
		destroy = probe_destroy,
	}
}

probe_visibility :: proc(id: Pane_Id, user: rawptr, tier: Tier) {
	p := (^Probe)(user)
	_, _ = append(&p.logs, Probe_Log{kind = .Visibility, tier = tier})
}

probe_layout :: proc(id: Pane_Id, user: rawptr, pl: Placement) {
	p := (^Probe)(user)
	p.layouts += 1
	p.last = pl
	_, _ = append(&p.logs, Probe_Log{kind = .Layout})
}

probe_draw :: proc(id: Pane_Id, user: rawptr, pl: Placement, c: ^Canvas) -> Draw_Status {
	p := (^Probe)(user)
	p.draws += 1
	_, _ = append(&p.logs, Probe_Log{kind = .Draw})
	if p.fail_draw {
		return .Failed
	}
	_ = canvas_fill(c, pl.bounds, [4]f32{0.5, 0.2, 0.2, 1})
	if p.custom != nil {
		_ = canvas_custom(c, Custom_Op{user = p.custom, prepare = custom_prepare, encode = custom_encode, retire = custom_retire})
	}
	if len(p.label) > 0 {
		_, _ = canvas_text(c, p.label, pl.bounds.x + 4, pl.bounds.y, 20, 13, [4]f32{1, 1, 1, 1})
	}
	return .Ok
}

probe_focus :: proc(id: Pane_Id, user: rawptr, active: bool) {
	p := (^Probe)(user)
	_, _ = append(&p.logs, Probe_Log{kind = .Focus, active = active})
}

probe_event :: proc(id: Pane_Id, user: rawptr, e: Event) -> Reply {
	p := (^Probe)(user)
	_, _ = append(&p.logs, Probe_Log{kind = .Event, event = e})
	if p.on_event != nil {
		p.on_event(p, e)
	}
	return p.reply
}

probe_destroy :: proc(id: Pane_Id, user: rawptr) {
	p := (^Probe)(user)
	p.destroyed += 1
	_, _ = append(&p.logs, Probe_Log{kind = .Destroy})
}

probe_count :: proc(p: ^Probe, k: Probe_Kind) -> int {
	n := 0
	for l in p.logs {
		if l.kind == k {
			n += 1
		}
	}
	return n
}

// ---- rig -----------------------------------------------------------------------------------------

MAX_PROBES :: 12

Rig :: struct {
	fake:   Fake,
	host:   Host,
	probes: [MAX_PROBES]Probe,
	ids:    [MAX_PROBES]Pane_Id,
	n:      int,
}

TEST_METRICS :: Metrics_In {
	width    = 960,
	height   = 600,
	scale    = 1,
	pixel_w  = 960,
	pixel_h  = 600,
	revision = 1,
}

rig_new :: proc(t: ^testing.T, limits: ctl.Limits = {}, edit: proc(cfg: ^Host_Config) = nil) -> ^Rig {
	r := new(Rig)
	r.fake.defer_ok = true
	r.fake.events = make([dynamic]strip.Event)
	cfg := host_default_config()
	if limits.panes > 0 {
		cfg.limits = limits
	}
	if edit != nil {
		edit(&cfg)
	}
	st := host_init(&r.host, fake_env(&r.fake), cfg)
	if !testing.expect_value(t, st, Host_Status.Ok) {
		delete(r.fake.events)
		free(r)
		return nil
	}
	return r
}

// Adds `count` panes of width 1/3, each with a probe, then focuses column 0.
rig_seed :: proc(t: ^testing.T, r: ^Rig, count: int, now: u64 = 0) {
	for i in 0 ..< count {
		p := &r.probes[i]
		p.logs = make([dynamic]Probe_Log)
		p.host = &r.host
		p.label = "title"
		id, st := host_add_pane(
			&r.host,
			Registration{kind = .Custom, title = "t", width = strip.proportion(1, 3), user = p, ops = probe_ops()},
			now,
		)
		testing.expect_value(t, st, Host_Status.Ok)
		p.id = id
		r.ids[i] = id
		r.n += 1
	}
	if count > 0 {
		testing.expect_value(t, host_command(&r.host, strip.cmd_focus_column(0), now), Host_Status.Ok)
	}
}

rig_free :: proc(r: ^Rig) {
	_ = host_destroy(&r.host)
	for i in 0 ..< MAX_PROBES {
		delete(r.probes[i].logs)
	}
	delete(r.fake.events)
	free(r)
}

// One complete draw attempt with a fake encode: begin, mark encoded, end.
rig_draw :: proc(r: ^Rig, now: u64, seq: u32) -> (a: Attempt, idx: int) {
	a, idx = host_begin_attempt(&r.host, now, seq, TEST_METRICS)
	if a == .Go {
		_ = host_encoded(&r.host, idx)
		host_end_attempt(&r.host, now)
	}
	return
}

// Reconciles every encoded slot as committed and completes it successfully.
rig_finish :: proc(r: ^Rig, seq: u32) {
	host_reconcile(&r.host, seq)
	for i in 0 ..< SLOT_COUNT {
		if r.host.lc.slots[i].state == .Submitted {
			_ = host_complete(&r.host, i, r.host.lc.slots[i].inc, true)
		}
	}
}

// ---- failing allocator -------------------------------------------------------------------------------

Fail_At :: struct {
	target:  int,
	count:   int,
	backing: runtime.Allocator,
}

fail_at_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Fail_At)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := s.count
		s.count += 1
		if n == s.target {
			return nil, .Out_Of_Memory
		}
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
