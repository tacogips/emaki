package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../odin/document"
import "../../odin/rich"

verify_playback :: proc(p: ^rich.Media_Playback, v: []u64) {
	assert(len(v) == 12)
	arg := v[1]
	switch v[0] {
	case 0:
		rich.playback_destroy(p)
		rich.playback_init(p)
	case 1: rich.loaded(p, arg, u32(v[2]))
	case 2: rich.play(p)
	case 3: rich.pause(p)
	case 4: assert(rich.begin_loading(p) == .None)
	case 5: assert(rich.presented(p, arg) == .None)
	case 6: assert(rich.seek(p, arg) == v[4])
	case 7: assert(rich.stream_ended(p, {true, arg}) == .None)
	case 8: assert(rich.stream_ended(p, {}) == .None)
	case 9: assert(rich.failed(p, "再生不可") == .None)
	case: panic("unknown playback operation")
	}
	s := rich.playback_view(p)
	assert(u64(s.state) == min(v[3], 6))
	expected := "再生不可" if v[3] == 7 else "no video frames" if v[3] == 6 else ""
	assert(s.reason == expected)
	assert(s.position_slot == v[4] && u64(s.rate) == v[5] && s.last_slot == v[6])
	assert(s.last_slot_exact == (v[7] == 1) && s.duration_ms == v[8])
	assert(rich.position_ms(p) == v[9] && rich.slot_for_ms(p, max(u64)) == v[10])
	assert(rich.controls_enabled(p) == (v[11] == 1))
}

as_float :: proc(bits: u64) -> f32 {
	return transmute(f32)u32(bits)
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	p: rich.Media_Playback
	rich.playback_init(&p)
	defer rich.playback_destroy(&p)
	spans, anchors, metrics, playback := 0, 0, 0, 0
	for line in lines {
		if line == "" {continue}
		fields := strings.split(line, ",")
		defer delete(fields)
		v: [12]u64
		for s, i in fields[1:] {
			x, ok := strconv.parse_uint(s, 10)
			assert(ok)
			v[i] = u64(x)
		}
		switch fields[0] {
		case "M":
			m := rich.clamp_metrics(as_float(v[0]), as_float(v[1]), as_float(v[2]))
			assert(m == rich.Element_Metrics{as_float(v[3]), as_float(v[4]), as_float(v[5])})
			metrics += 1
		case "P":
			verify_playback(&p, v[:len(fields)-1])
			playback += 1
		case "S", "E":
			insert := [?]string{"", "x", "", "日", "🦀"}
			edit := document.Edit{uint(v[0]), uint(v[1]), insert[v[2]]}
			if fields[0] == "S" {
				s := rich.Rich_Span{from=uint(v[3]), to=uint(v[4]), inclusive=v[5]==1,
					bold={true,false}, italic={true,true}, font_size={true,24}}
				got, keep, status := rich.map_span(s, edit)
				assert(status == .None && keep == (v[6] < v[7]))
				s.from, s.to = uint(v[6]), uint(v[7])
				if keep {assert(got == s)}
				spans += 1
			} else {
				el := rich.Rich_Element{id=max(u64), pos=uint(v[3]), display=.Inline,
					media=rich.Canvas{1,"図"}, metrics={100,60,50}}
				got, keep, status := rich.map_element(el, edit)
				assert(status == .None && keep == (v[4] != 0))
				if keep {
					c, ok := got.media.(rich.Canvas)
					assert(ok && c == rich.Canvas{1,"図"} && got.id == el.id && u64(got.pos)+1 == v[4])
					assert(got.display == el.display && got.metrics == el.metrics)
				}
				anchors += 1
			}
		case: panic("unknown case")
		}
	}
	assert(spans == 4704 && anchors == 784 && metrics == 729 && playback == 1080)
	fmt.println("Matched Rust rich spans, anchors, metrics and playback steps", spans, anchors, metrics, playback)
}
