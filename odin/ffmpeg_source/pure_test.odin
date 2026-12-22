#+build darwin
#+test
package ffmpeg_source

import "core:fmt"
import "core:strings"
import "core:testing"
import mp "../media_playback"

document :: proc(stream_fields: string, tail := "") -> []u8 {
	return transmute([]u8)fmt.tprintf(`{{"streams":[{{%s}}]%s}}`, stream_fields, tail)
}

BASE :: `"width":2,"height":3,"avg_frame_rate":"25/1"`

@(test)
test_probe_duration :: proc(t: ^testing.T) {
	both := document(BASE + `,"duration":"1.000"`, `,"format":{"duration":"2.200"}`)
	info, e := resolve_info(both, {})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info, mp.Info{w = 2, h = 3, rate = 25, duration_ms = 1000})

	fallback := [?]string{"", `,"duration":"N/A"`, `,"duration":"1.0x"`, `,"duration":"1.000z"`, `,"duration":"18446744073709552"`, `,"duration":"-1"`}
	for extra in fallback {
		d := document(fmt.tprintf("%s%s", BASE, extra), `,"format":{"duration":"2.200"}`)
		got, ge := resolve_info(d, {})
		testing.expectf(t, ge == .None && got.duration_ms == 2200, "fallback for %q gave %v %v", extra, got, ge)
	}
	zero, ze := resolve_info(document(BASE + `,"duration":"0"`, `,"format":{"duration":"2.2"}`), {})
	testing.expect_value(t, ze, mp.Error.None)
	testing.expect_value(t, zero.duration_ms, u64(0))

	Case :: struct {
		text: string,
		ms:   u64,
		ok:   bool,
	}
	cases := [?]Case {
		{"1", 1000, true},
		{"1.", 1000, true},
		{"1.5", 1500, true},
		{"0.0019", 1, true},
		{"18446744073709551.615", max(u64), true},
		{"18446744073709551.616", 0, false},
		{"18446744073709552", 0, false},
		{"", 0, false},
		{".5", 0, false},
		{"+1", 0, false},
		{"1.2.3", 0, false},
	}
	for c in cases {
		ms, ok := parse_duration_ms(c.text)
		testing.expectf(t, ok == c.ok && ms == c.ms, "%q gave %d %v", c.text, ms, ok)
	}
	_, none := resolve_info(document(BASE), {})
	testing.expect_value(t, none, mp.Error.Probe)
}

@(test)
test_probe_rate :: proc(t: ^testing.T) {
	Case :: struct {
		text: string,
		rate: u32,
	}
	cases := [?]Case {
		{"25/1", 25},
		{"5/2", 3},
		{"3/2", 2},
		{"60000/1001", 30},
		{"30000/1001", 30},
		{"1/10", 1},
		{"0/0", 30},
		{"0/1", 30},
		{"1/0", 30},
		{"", 30},
		{"25", 30},
		{"x/1", 30},
		{"18446744073709551616/1", 30},
		{"18446744073709551615/18446744073709551615", 1},
		{"18446744073709551615/1", 30},
		{"1/18446744073709551615", 1},
	}
	for c in cases {
		testing.expectf(t, rate_of(c.text) == c.rate, "%q gave %d, want %d", c.text, rate_of(c.text), c.rate)
	}
	d := document(`"width":2,"height":2,"avg_frame_rate":"25/1","duration":"1"`)
	info, e := resolve_info(d, {rate = {true, 60}})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info.rate, u32(60))
	_, zero := resolve_info(d, {rate = {true, 0}})
	testing.expect_value(t, zero, mp.Error.Metadata)
}

@(test)
test_probe_dimensions :: proc(t: ^testing.T) {
	ok_doc := document(`"width":"4","height":5,"duration":"1"`)
	info, e := resolve_info(ok_doc, {})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info, mp.Info{w = 4, h = 5, rate = 30, duration_ms = 1000})
	sized, se := resolve_info(ok_doc, {w = {true, 8}, h = {true, 6}})
	testing.expect_value(t, se, mp.Error.None)
	testing.expect_value(t, sized.w, u32(8))
	testing.expect_value(t, sized.h, u32(6))
	_, partial := resolve_info(ok_doc, {w = {true, 8}})
	testing.expect_value(t, partial, mp.Error.Metadata)

	bad := [?]string{`0`, `-1`, `1.5`, `1e3`, `4294967296`, `true`, `null`, `"a"`, `{}`}
	for w in bad {
		_, be := resolve_info(document(fmt.tprintf(`"width":%s,"height":2,"duration":"1"`, w)), {})
		testing.expectf(t, be == .Metadata, "width %s gave %v", w, be)
	}
	// 4096 by 4096 RGBA is exactly the frame limit.
	_, at := resolve_info(document(`"width":4096,"height":4096,"duration":"1"`), {})
	testing.expect_value(t, at, mp.Error.None)
	_, over := resolve_info(document(`"width":4096,"height":4097,"duration":"1"`), {})
	testing.expect_value(t, over, mp.Error.Overflow)
}

@(test)
test_probe_structure :: proc(t: ^testing.T) {
	fields := BASE + `,"duration":"1","tags":{"width":9,"duration":"9","list":[{"height":1}]}`
	info, e := resolve_info(document(fields, `,"programs":[],"format":{"tags":{"duration":"7"}}`), {})
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info, mp.Info{w = 2, h = 3, rate = 25, duration_ms = 1000})

	good := BASE + `,"duration":"1"`
	bad := [?]string {
		``,
		`[]`,
		`{}`,
		`{"streams":[]}`,
		`{"streams":{}}`,
		`{"streams":[1]}`,
		`{"streams":[{"width":2,"width":2}]}`,
		`{"streams":[],"streams":[]}`,
		`{"format":{},"format":{}}`,
		`{"format":{"duration":"1","duration":"1"}}`,
		`{"a":1,}`,
		`{"a":01}`,
		`{"a":"unterminated}`,
		`{"a\u0041":1}`,
	}
	for text in bad {
		_, be := resolve_info(transmute([]u8)text, {})
		testing.expectf(t, be == .Probe, "%q gave %v", text, be)
	}
	_, trailing := resolve_info(transmute([]u8)fmt.tprintf("%s x", string(document(good))), {})
	testing.expect_value(t, trailing, mp.Error.Probe)
	_, spaced := resolve_info(transmute([]u8)fmt.tprintf(" %s \n", string(document(good))), {})
	testing.expect_value(t, spaced, mp.Error.None)

	// The root object is depth 1. 15 nested arrays reach 16 containers.
	nested :: proc(arrays: int) -> []u8 {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, `{"streams":[{"width":1,"height":1,"duration":"1"}],"x":`)
		for _ in 0 ..< arrays {
			strings.write_byte(&b, '[')
		}
		for _ in 0 ..< arrays {
			strings.write_byte(&b, ']')
		}
		strings.write_byte(&b, '}')
		return transmute([]u8)strings.to_string(b)
	}
	_, deep_ok := resolve_info(nested(15), {})
	testing.expect_value(t, deep_ok, mp.Error.None)
	_, too_deep := resolve_info(nested(16), {})
	testing.expect_value(t, too_deep, mp.Error.Probe)
}

@(test)
test_read_precedence :: proc(t: ^testing.T) {
	base := Read_Facts{want = 16}
	f := base
	testing.expect_value(t, read_decision(f), Verdict.Read_More)
	f.got = 16
	testing.expect_value(t, read_decision(f), Verdict.Frame)
	f.cancelled = true
	testing.expect_value(t, read_decision(f), Verdict.Cancelled)
	f = base
	f.got, f.eof, f.exit = 3, true, .Failure
	testing.expect_value(t, read_decision(f), Verdict.Truncated)
	f.got = 0
	testing.expect_value(t, read_decision(f), Verdict.Decode)
	f.exit = .Success
	testing.expect_value(t, read_decision(f), Verdict.EOF)
	f.exit = .Running
	testing.expect_value(t, read_decision(f), Verdict.Read_More)
	f.timed_out = true
	testing.expect_value(t, read_decision(f), Verdict.Decode)
	f = base
	f.excess, f.want, f.got = true, 1, 1
	testing.expect_value(t, read_decision(f), Verdict.Overflow)
}

@(test)
test_frame_cap :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_cap(4), u64(1_000_000))
	// 64 GiB divided by one million is 68719.47 bytes.
	testing.expect_value(t, frame_cap(68719), u64(1_000_000))
	testing.expect_value(t, frame_cap(68720), u64(999_992))
	testing.expect_value(t, frame_cap(64 * 1024 * 1024), u64(1024))
	testing.expect_value(t, frame_cap(0), u64(0))
}
