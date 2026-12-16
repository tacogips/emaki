#+build darwin
package video_source

import mp "../media_playback"
import "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"

Pass_Key :: struct { owner, serial: u64 }
Pass_Item :: struct {
	bridge: ^Bridge,
	key: Pass_Key,
	ordinal: int,
	receipt: Receipt,
	region: pb.Region,
}

@(private)
Reservation :: struct {
	item: Pass_Item,
	cmd, target: uintptr,
	valid, consumed: bool,
}

prepare_pass :: proc(b: ^Bridge, r: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target,
                     key: Pass_Key, ordinal: int, region: pb.Region, stamp: mp.Display_Stamp) ->
                     (item: Pass_Item, result: Result) {
	if st := guard(b); st != .Ok {result.gpu = st; return}
	if b.capacity != 1 || cmd == nil || target == nil || key.owner == 0 || key.serial == 0 || ordinal < 0 {
		result.gpu = .Input
		return
	}
	if b.used != 0 {result.gpu = .Busy; return}
	if r != b.renderer {result.gpu = .Device; return}
	b.busy = true
	defer b.busy = false
	if !fresh(b,stamp) {result.playback.kind = .Stale; return}
	img: pb.Image
	want: pb.Path
	expected := stamp
	result, img, want = import_current(b, &expected)
	if result.phase != .Ready {return}
	item = {b,key,ordinal,result.receipt,region}
	b.reservation = {item = item, cmd = uintptr(cmd), target = uintptr(target)}
	switch {
	case img.path != want: result.gpu = .Mapping
	case img.size != [2]int{int(result.info.w),int(result.info.h)}: result.gpu = .Dimensions
	case !fresh(b,stamp): result.playback.kind = .Stale
	case: b.reservation.valid = true
	}
	return
}

// Only a value identifying this invocation escapes the thunk. The cell,
// visitor and pass bindings are borrowed until the synchronous return.
Pass_Context :: distinct u64
Pass_Visitor :: proc(ctx: Pass_Context, user: rawptr) -> pb.Status

@(private)
Visit :: struct {
	renderer: ^gpu.Renderer,
	items: [2]Pass_Item,
	count: int,
	visitor: Pass_Visitor,
	user: rawptr,
	cell: ^pb.Pass_Cell,
	id: pb.Pass_ID,
	child: bool,
	failed: pb.Status,
}

@(private, thread_local)
active_visit: ^Visit

@(private)
visit_body :: proc(cell: ^pb.Pass_Cell, id: pb.Pass_ID, user: rawptr) -> pb.Status {
	v := (^Visit)(user)
	v.cell, v.id = cell, id
	active_visit = v
	defer {
		active_visit = nil
		v.cell, v.id = nil, 0
	}
	st := v.visitor(Pass_Context(id), v.user)
	if v.failed != .Ok {return v.failed}
	return st
}

run_pass :: proc(r: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target, options: pb.Pass_Options,
                 key: Pass_Key, items: []Pass_Item, visitor: Pass_Visitor, user: rawptr) -> pb.Status {
	if active_visit != nil {return .Busy}
	if len(items) > 2 || visitor == nil || r == nil || cmd == nil || target == nil ||
	   key.owner == 0 || key.serial == 0 {return .Input}
	v := Visit{renderer=r, count=len(items), visitor=visitor, user=user}
	copy(v.items[:], items)
	if v.count == 2 && (v.items[0].bridge == v.items[1].bridge || v.items[0].ordinal >= v.items[1].ordinal) {return .Input}
	for item in v.items[:v.count] {
		b := item.bridge
		if b == nil {return .Input}
		if st := guard(b); st != .Ok {return st}
		if b.capacity != 1 || b.used != 1 || b.slots[0].phase != .Ready {return .Phase}
		if b.renderer != r {return .Device}
		res := b.reservation
		if !res.valid || res.consumed || item != res.item || item.key != key ||
		   res.cmd != uintptr(cmd) || res.target != uintptr(target) {return .Stale}
		if st := gate(b,item.receipt,.Discard); st != .Ok {return st}
		if !fresh(b,item.receipt.stamp) {return .Stale}
	}
	if v.count == 2 && v.items[0].bridge.session == v.items[1].bridge.session {return .Input}
	for item in v.items[:v.count] {item.bridge.busy = true}
	defer {
		for item in v.items[:v.count] {item.bridge.busy = false}
	}
	return pb.with_pass(r,cmd,target,options,visit_body,&v)
}

@(private)
enter_child :: proc(ctx: Pass_Context) -> (^Visit, pb.Status) {
	v := active_visit
	if v == nil {return nil,.Closed}
	if v.child {return nil,.Busy}
	if v.failed != .Ok {return nil,v.failed}
	if ctx != Pass_Context(v.id) {v.failed = .Stale; return nil,.Stale}
	v.child = true
	return v,.Ok
}

paint_pass :: proc(ctx: Pass_Context, paint: pb.Host_Paint, user: rawptr) -> pb.Status {
	v, st := enter_child(ctx)
	if st != .Ok {return st}
	defer v.child = false
	v.failed = pb.paint_in_pass(v.cell,v.id,v.renderer,paint,user)
	return v.failed
}

// Return issuance independently of status. Once Gekko records a draw, even
// an error on body exit requires retirement as a bound command resource.
draw_pass :: proc(ctx: Pass_Context, item: Pass_Item) -> (status: pb.Status, issued: bool) {
	v, st := enter_child(ctx)
	if st != .Ok {return st,false}
	defer {
		v.child = false
		v.failed = status
	}
	for actual in v.items[:v.count] {
		if actual != item {continue}
		b := actual.bridge
		if b.reservation.consumed {return .Duplicate,false}
		b.reservation.consumed = true
		if !fresh(b,actual.receipt.stamp) {return .Stale,false}
		add(&counts.draw_calls)
		if refuse(.Draw) {status = .Encoding}
		else {
			status, issued = pb.draw_region_in_pass(v.cell,v.id,v.renderer,&b.pool,actual.receipt.ticket,.Straight,actual.region)
		}
		if issued {b.slots[0].phase = .Bound}
		record(b.records[0],.Draw,b.slots[0].phase,status)
		return
	}
	return .Stale,false
}
