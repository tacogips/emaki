#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import vs "../"
import mp "../../media_playback"
import "../../rich"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"

CANVAS :: [2]int{37,29}

Scene :: struct {
	f: ^gt.Fixture,
	bridge: ^vs.Bridge,
	route: vs.Route,
}

// A command is submitted once for all visible layers. Retire in reverse order.
render_layers :: proc(scene: Scene, size: [2]int, layers: []pb.Region, legacy := false, reject_last := false,
                      clear := gpu.Clear_Color{0.125,0.25,0.375,0.5}) -> []u8 {
	color: gt.Color
	check(gt.make_color(scene.f, &color, size, .Shared) == .Ok, "region color")
	defer check(gt.release_color(&color) == .Ok, "region release")
	k: gt.Command
	check(gt.begin(scene.f, &k, &color, size) == .Ok, "region begin")
	_, opened := gt.open(&k, .Clear, clear)
	check(opened == .Ok && gt.end(&k) == .Ok, "region clear")
	cmd, target := gt.handle(&k), gt.target(&color)
	keys: [2]vs.Receipt
	n := 0
	if legacy {
		r := vs.encode(scene.bridge, cmd, target)
		check(r.phase == .Bound && r.receipt.route == scene.route, "reference import")
		keys[0], n = r.receipt, 1
	}
	for layer, i in layers {
		pre := pb.counters()
		before := vs.counters()
		r, encoded := vs.encode_region(scene.bridge, gt.renderer(scene.f), cmd, target, layer)
		check(r.playback.kind == .OK && r.cleanup == .Ok, "region playback and cleanup")
		check_region_import(scene,r.info,before,pre,encoded)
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
	check(gt.stage_bgra(&k, size) == .Ok, "region stage")
	for key in keys[:n] {check(vs.current(scene.bridge,key), "region current")}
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

region_cases :: proc(f: ^gt.Fixture, direct, alpha: bool, path := "") {
	pb.reset_counters()
	vs.reset_counters()
	decoded := path != ""
	producer := Producer{direct = direct, translucent = alpha}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "layers") == .None, "region buffer")
	defer rich.buffer_destroy(&buf)
	id, err := rich.append_element(&store, &buf, .Block, rich.Video{src = path if decoded else "layers.mov"}, rich.clamp_metrics(320,200,200))
	check(err == .None, "region element")
	s: mp.Session
	start(&s, &producer, &store, id, decoded)
	b: vs.Bridge
	check(vs.init(&b, &s, gt.renderer(f), 2, context.allocator) == .Ok, "region bridge")
	scene := Scene{f, &b, .Native_Direct if direct else .Software_Copy}
	region_boundaries(scene)
	name := "direct" if direct else "copy"
	bg := render_layers(scene, CANVAS, nil)
	defer delete(bg)
	side := 64 if decoded else 2
	size := [2]int{side,side}
	raw := render_layers(scene, size, nil, true)
	defer delete(raw)
	rect := pb.Pixel_Rect{0,0,i64(side),i64(side)}
	full := render_layers(scene, size, []pb.Region{{rect,rect,.Identity}})
	defer delete(full)
	check(slice.equal(raw,full), "legacy and explicit identity")
	source := expected
	if alpha {source[3], source[7], source[11] = 0,96,192}
	src := Reference{source[:],size,side*4}
	if decoded {src.bytes = raw}
	edge_cases(scene,src,name,alpha)
	a := pb.Region{{-5,3,41,24},{4,-2,25,22},.Identity}
	for orientation in pb.Orientation {
		layer := a
		layer.orientation = orientation
		layers := [1]pb.Region{layer}
		image := render_layers(scene,CANVAS,layers[:])
		verify_region(src,bg,image,layers[:],name)
		delete(image)
	}
	other := pb.Region{{2,-3,35,32},{13,8,22,18},.Mirror_CW90}
	skip := pb.Region{{0,0,4,4},{4,0,1,4},.Identity}
	for pass in 0 ..< 2 {
		if pass == 1 {other.clip = {29,0,8,29}}
		ab := [3]pb.Region{a,skip,other}
		ba := [3]pb.Region{other,skip,a}
		first := render_layers(scene,CANVAS,ab[:])
		second := render_layers(scene,CANVAS,ba[:])
		verify_region(src,bg,first,ab[:],name)
		verify_region(src,bg,second,ba[:],name)
		check_overlap(first,second,a,other,pass == 0)
		delete(first)
		delete(second)
	}
	bad := pb.Region{{0,0,0,1},{0,0,0,0},.Identity}
	_ = render_layers(scene,CANVAS,[]pb.Region{a,bad},false,true)
	check(!mp.snapshot(&s).consumer_held && vs.destroy(&b) == .Ok, "region drain")
	stop(&s)
	check(intrinsics.atomic_load(&producer.made) == intrinsics.atomic_load(&producer.released), "region token debt")
	c, p := vs.counters(), pb.counters()
	check(c.tickets_live == 0 && c.scratch_live_bytes == 0 && c.upload_live_bytes == 0 &&
	      p.command_retained == p.command_released && p.input_retained == p.input_released, "region ownership")
	if direct {check(p.locks == 0 && p.upload_calls == 0 && c.swizzles == 0, "region direct")}
	fmt.printfln("PASS regions direct=%v alpha=%v decoded=%v orientations=8 pairs=4 rejected=1",direct,alpha,decoded)
}

// Check every non-overlap pixel exactly between orderings. An image-level
// difference alone could be caused by a stray write outside the overlap.
check_overlap :: proc(ab,ba: []u8, a,b: pb.Region, overlap: bool) {
	changed, shared, only_a, only_b := 0,0,0,0
	for y in 0 ..< CANVAS.y {
		for x in 0 ..< CANVAS.x {
			i := 4*(y*CANVAS.x+x)
			in_a := inside(a.destination,x,y) && inside(a.clip,x,y)
			in_b := inside(b.destination,x,y) && inside(b.clip,x,y)
			equal := slice.equal(ab[i:][:4],ba[i:][:4])
			if in_a && in_b {
				shared += 1
				if !equal {changed += 1}
			} else {
				check(equal,"order changed a non-overlap pixel")
				if in_a {only_a += 1}
				if in_b {only_b += 1}
			}
		}
	}
	check(only_a > 0 && only_b > 0 && (shared > 0) == overlap &&
	      (changed > 0) == overlap,"layer overlap witness")
}

edge_cases :: proc(scene: Scene, src: Reference, name: string, alpha: bool) {
	full := pb.Pixel_Rect{0,0,37,29}
	hi :: max(i64)
	cases := []pb.Region{
		{{-8,4,27,19},full,.Identity},
		{{17,4,27,19},full,.CW90},
		{{4,-6,27,19},full,.CW180},
		{{4,19,27,19},full,.CW270},
		{{-12,-7,61,43},{5,6,23,13},.Mirror},
		{{-12,-7,61,43},{15,9,19,13},.Mirror},
		{full,{36,28,1,1},.Mirror_CW90},
		{{-1,-1,hi,hi},{0,0,hi,hi},.Mirror_CW270},
		{{0,0,hi,hi},full,.CW90},
	}
	// Natural scale with an offset and cropped edges exercises exact
	// opaque texel centers on both tiny sources and 64x64 decoded inputs.
	natural := pb.Pixel_Rect{7,5,i64(src.size.x),i64(src.size.y)}
	for pass in 0 ..< (2 if alpha else 1) {
		clear := gpu.Clear_Color{0.125,0.25,0.375,0.5}
		if pass == 1 {clear = {0.875,0.625,0.25,1}}
		bg := render_layers(scene,CANVAS,nil,clear = clear)
		defer delete(bg)
		for orientation in pb.Orientation {
			layer := [1]pb.Region{{natural,full,orientation}}
			got := render_layers(scene,CANVAS,layer[:],clear = clear)
			verify_region(src,bg,got,layer[:],name)
			delete(got)
		}
		first: []u8
		for c,i in cases {
			layer := [1]pb.Region{c}
			got := render_layers(scene,CANVAS,layer[:],clear = clear)
			verify_region(src,bg,got,layer[:],name)
			if i == 4 {
				first = got
				continue
			}
			if i == 5 {
				for y in 9 ..< 19 {
					j := 4*(y*CANVAS.x+15)
					check(slice.equal(first[j:][:13*4],got[j:][:13*4]),"clip changed sample coordinates")
				}
				delete(first)
			}
			delete(got)
		}
	}
}
