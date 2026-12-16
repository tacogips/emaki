#+build darwin
package main

import vs "../.."
import gt "../../../../vendor/gekko/gputest"
import gpu "../../../../vendor/gekko/gpu"
import pb "../../../../vendor/gekko/pixel_buffer"

CANVAS :: [2]int{37,29}

Scene :: struct {
	f: ^gt.Fixture,
	bridge: ^vs.Bridge,
	route: vs.Route,
}

// A command is submitted once for all visible layers. Retire in reverse order.
render_layers :: proc(scene: Scene, size: [2]int, layers: []pb.Region, legacy := false, reject_last := false,
                      clear := gpu.Clear_Color{0.125,0.25,0.375,0.5}, interleave := false) -> []u8 {
	color: gt.Color
	check(gt.make_color(scene.f, &color, size, .Shared) == .Ok, "region color")
	defer check(gt.release_color(&color) == .Ok, "region release")
	k: gt.Command
	check(gt.begin(scene.f, &k, &color, size) == .Ok, "region begin")
	_, opened := gt.open(&k, .Clear, clear)
	check(opened == .Ok && gt.end(&k) == .Ok, "region clear")
	cmd, target := gt.handle(&k), gt.target(&color)
	if interleave {quad_pass(scene, &k, size, {0,0,f64(size.x),f64(size.y)}, {1,0,0,1})}
	keys: [2]vs.Receipt
	n := 0
	if legacy {
		r := vs.encode(scene.bridge, cmd, target)
		check(r.phase == .Bound && r.receipt.route == scene.route, "reference import")
		keys[0], n = r.receipt, 1
	}
	for layer, i in layers {
		pre := pb.counters()
		r, encoded := vs.encode_region(scene.bridge, gt.renderer(scene.f), cmd, target, layer)
		check(r.playback.kind == .OK && r.cleanup == .Ok, "region playback and cleanup")
		if reject_last && i+1 == len(layers) {
			check(n == 1 && !encoded && r.gpu == .Dimensions && r.phase == .Vacant && r.receipt == {}, "reject second")
			check(vs.current(scene.bridge, keys[0]), "sibling survives rejection")
			check(gt.discard(&k) == .Ok, "discard shared command")
			check(vs.discarded(scene.bridge, keys[0]) == .Ok, "release first")
			check(vs.discarded(scene.bridge, keys[0]) == .Duplicate, "duplicate first")
			return nil
		}
		check(r.gpu == .Ok, "region status")
		if !encoded {
			post := pb.counters()
			check(r.phase == .Vacant && r.receipt == {} && pre.draw_requests == post.draw_requests &&
			      pre.draw_calls == post.draw_calls && pre.encoder_begins == post.encoder_begins &&
			      pre.command_retained == post.command_retained, "invisible work")
			continue
		}
		check(n < len(keys) && r.phase == .Bound && r.receipt.route == scene.route, "region bound")
		keys[n] = r.receipt
		n += 1
	}
	check(!reject_last && (len(layers) == 0 || n > 0), "visible layers")
	if interleave {quad_pass(scene, &k, size, {0,0,18,18}, {0,0,1,1})}
	check(gt.stage_bgra(&k, size) == .Ok, "region stage")
	for key in keys[:n] {
		check(vs.current(scene.bridge,key) && vs.current(scene.bridge,key), "region current")
		status, publish := vs.poll(scene.bridge, key)
		check(status == .Pending && !publish && vs.current(scene.bridge,key), "unsubmitted receipt remains pending")
	}
	check(gt.commit(&k) == .Ok && gt.wait(&k) == .Ok, "region submission")
	pixels, read := gt.take_bgra(&k)
	check(read == .Ok && len(pixels) == size.x*size.y*4, "region read")
	check(gt.close(&k) == .Ok, "region close")
	for n > 0 {
		n -= 1
		st, publish := vs.poll(scene.bridge, keys[n])
		check(st == .Ok && publish, "reverse poll")
	}
	return pixels
}

quad_pass :: proc(scene: Scene, command: ^gt.Command, size: [2]int, rect: gpu.Rect, color: [4]f32) {
	enc, status := gt.open(command, .Load)
	check(status == .Ok, "quad pass open")
	quads := [1]gpu.Quad{{bounds = rect, clip = rect, rgba = color}}
	gpu.emit_quads(gt.renderer(scene.f), enc, {f64(size.x),f64(size.y)}, size, quads[:], nil)
	check(gt.end(command) == .Ok, "quad pass end")
}
