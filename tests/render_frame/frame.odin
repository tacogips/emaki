#+build darwin
package render_frame

// Shared test setup for Emaki's windowless editor frames. The caller owns
// stable storage from begin until release. Pass, command and target are
// borrowed. The host still owns its frame token and decides when to retire it.
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"

Frame :: struct {
	color:     gt.Color,
	work:      gt.Command,
	size:      [2]int,
	pass:      ^gpu.Pass,
	cmd:       ^gpu.Command,
	target:    ^gpu.Target,
	submitted: bool,
}

begin :: proc(f: ^Frame, fixture: ^gt.Fixture, pixels: [2]int) -> gt.Status {
	if st := gt.make_color(fixture, &f.color, pixels, .Private); st != .Ok {return st}
	if st := gt.begin(fixture, &f.work, &f.color, pixels); st != .Ok {
		assert(gt.release_color(&f.color) == .Ok)
		return st
	}
	pass, st := gt.pass(&f.work, .Clear)
	if st != .Ok {
		assert(gt.discard(&f.work) == .Ok)
		assert(gt.release_color(&f.color) == .Ok)
		return st
	}
	f.pass, f.cmd, f.target = pass, gt.handle(&f.work), gt.target(&f.color)
	f.size, f.submitted = pixels, false
	return .Ok
}

finish :: proc(f: ^Frame, capture := false) -> gt.Status {
	if capture {
		if st := gt.stage_bgra(&f.work, f.size); st != .Ok {return st}
	}
	if st := gt.commit(&f.work); st != .Ok {return st}
	f.submitted = true
	return gt.wait(&f.work)
}

// The pixels of a finished, captured command as packed top-down RGBA. gputest.finish_image
// also commits and waits, which a caller that checks its own frame lifecycle cannot use.
take_rgba :: proc(k: ^gt.Command, allocator := context.allocator) -> (bytes: []u8, st: gt.Status) {
	bytes, st = gt.take_bgra(k, allocator)
	for i := 0; i < len(bytes); i += 4 {bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]}
	return
}

release :: proc(f: ^Frame) {
	if f.submitted {
		assert(gt.close(&f.work) == .Ok)
	} else {
		assert(gt.discard(&f.work) == .Ok)
	}
	assert(gt.release_color(&f.color) == .Ok)
	f.cmd, f.pass, f.target = nil, nil, nil
}
