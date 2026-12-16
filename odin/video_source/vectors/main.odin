#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import av "../../media_playback/avfoundation"
import mp "../../media_playback"
import d "../decisions"

bit :: proc(m, i: u64) -> bool {return (m >> i) & 1 != 0}
noop :: proc(token: rawptr) {}

require :: proc(ok: bool) {
	if !ok {os.exit(2)}
}

main :: proc() {
	require(len(os.args) == 2)
	data, err := os.read_entire_file_from_path(os.args[1], context.allocator)
	require(err == nil)
	defer delete(data)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" {continue}
		fields := strings.split(line, " ")
		defer delete(fields)
		require(len(fields) > 1 && len(fields) <= 21)
		a: [20]u64
		for field, i in fields[1:] {
			n, ok := strconv.parse_u64(field, 10)
			require(ok)
			a[i] = n
		}
		n := len(fields)-1
		switch fields[0] {
		case "route":
			require(n == 20)
			p := av.classify({
				prefer_native = a[0] == 1, image_present = a[1] == 1, bgra = a[2] == 1,
				planar = a[3] == 1, opaque = a[4] == 1, surface = a[5] == 1, planes = u32(a[6]),
				natural_w = u32(a[7]), natural_h = u32(a[8]), image_w = u32(a[9]), image_h = u32(a[10]),
				output_w = u32(a[11]), output_h = u32(a[12]), rotation = av.Rotation(a[13]),
				left = a[14], right = a[15], top = a[16], bottom = a[17], pitch = a[18], size = a[19],
			})
			fmt.println(line, "|", u8(p.kind), u8(p.reason), u8(p.err), p.offset, p.span)
		case "cancel", "poll":
			require(a[0] <= 2)
			e: d.Poll_Effect
			if fields[0] == "cancel" {
				require(n == 2)
				e = d.cancel_effect(d.Phase(a[0]), a[1] == 1)
			} else {
				require(n == 3 && a[1] <= 3)
				e = d.poll_effect(d.Phase(a[0]), d.Poll_Result(a[1]), a[2] == 1)
			}
			fmt.println(line, "|", u8(e.phase), int(e.retired), int(e.publishable))
		case "receipt":
			require(n == 3 && a[0] <= 2 && a[1] <= 2 && a[2] < 1024)
			m := a[2]
			stamp := d.Stamp{1,2,3,4,5}
			slots := [1]d.Slot{{7,d.Phase(a[0]),stamp,1}}
			r := d.Receipt{1,7,0,stamp,1}
			if bit(m,0) {r.owner = 2}
			if bit(m,1) {r.slot = 1}
			if bit(m,2) {r.generation = 0}
			if bit(m,3) {r.generation += 1}
			if bit(m,4) {r.stamp.session += 1}
			if bit(m,5) {r.stamp.binding += 1}
			if bit(m,6) {r.stamp.request += 1}
			if bit(m,7) {r.stamp.sequence += 1}
			if bit(m,8) {r.stamp.slot += 1}
			if bit(m,9) {r.route += 1}
			fmt.println(line, "|", u8(d.receipt_gate(1, slots[:], r, d.Operation(a[1]))))
		case "preflight":
			require(n == 3)
			fmt.println(line, "|", u8(d.preflight(a[0] == 1, int(a[1]), int(a[2]))))
		case "refs":
			require(n == 2 && a[0] <= 16 && a[1] <= a[0]+1)
			refs := 1
			last := false
			for _ in 0 ..< a[0] {av.backing_emit_add(&refs)}
			for _ in 0 ..< a[1] {last = av.backing_drop(&refs)}
			fmt.println(line, "|", refs, int(last))
		case "payload":
			require(n == 3)
			m := a[1]
			buf: [16]u8
			f := mp.Frame{kind = mp.Frame_Kind(a[0]), w = 2, h = 2, stride = 8, size_bytes = a[2]}
			if bit(m,0) {f.release = noop}
			if bit(m,1) {f.w = 1}
			if bit(m,2) {
				f.native = {handle = mp.Native_Handle(rawptr(&buf)), format = .Shared_BGRA8,
				            alpha = .Opaque, surface = true, size_bytes = a[2]}
			}
			if bit(m,3) {f.bytes = buf[:]}
			if bit(m,4) {f.stride = 7}
			if bit(m,5) {f.reason = .Requested}
			fmt.println(line, "|", u8(mp.validate_payload(f, 2, 2)))
		case "opacity":
			require(n == 1)
			m := a[0]
			ev := av.Opacity_Evidence{
				valid = !bit(m,8), media = 0x76696465, codec = 0x61766331, has_alpha = bit(m,2),
				alpha_mode = bit(m,3), contains_alpha = bit(m,4), depth_present = bit(m,5),
				depth = 32 if bit(m,6) else 24, contains_present = bit(m,7),
			}
			if bit(m,0) {ev.media = 0}
			if bit(m,1) {ev.codec = 0}
			fmt.println(line, "|", int(av.opaque_avc(ev)))
		case: os.exit(2)
		}
	}
}
