#+test
package djot_constructs

// External consumer of the constructs added to emaki:markup. Every expected
// value is written by hand from docs/migration/emaki-djot-constructs.md.

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import markup "emaki:markup"

// Every added construct in one document.
EVERY ::
	"# Title\nwrapped\n\n(a) x\n(b) y\n\niv. four\n\n| a | b |\n|:--|--:|\n\nx^2^ H~2~O {+i+} {=m=}\n\n" +
	"[paper][p] [p][] ![plot][fig] <https://x.y> [^1]\n\n[^1]: note\n\n[p]: http://u\n  v\n[fig]: f.png\n"

parsed :: proc(t: ^testing.T, src: string, limits := markup.DEFAULT_LIMITS, loc := #caller_location) -> (markup.Document, bool) {
	d, err := markup.parse(src, context.allocator, .Djot, limits)
	return d, testing.expect_value(t, err, markup.Error.None, loc = loc)
}

repeated :: proc(unit: string, count: int) -> string {
	s, _ := strings.repeat(unit, count, context.temp_allocator)
	return s
}

@(test)
flags_mark_each_form :: proc(t: ^testing.T) {
	d, ok := parsed(t, "x^2^ H~2~O {+i+} {=m=}")
	if !ok {
		return
	}
	defer markup.destroy(&d)
	b := markup.blocks(&d)[0]
	testing.expect_value(t, b.text, "x2 H2O i m")
	Want :: struct {
		text:  string,
		style: markup.Style,
	}
	want := []Want{{"x", {}}, {"2", {.Superscript}}, {" H", {}}, {"2", {.Subscript}}, {"O ", {}}, {"i", {.Insert}}, {" ", {}}, {"m", {.Highlight}}}
	if testing.expect_value(t, len(b.runs), len(want)) {
		for r, i in b.runs {
			testing.expect_value(t, b.text[r.text.lo:r.text.hi], want[i].text)
			testing.expect_value(t, r.style, want[i].style)
		}
	}
	d2, ok2 := parsed(t, "{=*a*=}")
	if ok2 {
		defer markup.destroy(&d2)
		runs := markup.blocks(&d2)[0].runs
		if testing.expect_value(t, len(runs), 1) {
			testing.expect_value(t, runs[0].style, markup.Style{.Bold, .Highlight})
		}
	}
}

@(test)
plain_text_fallback :: proc(t: ^testing.T) {
	d, ok := parsed(t, EVERY)
	if !ok {
		return
	}
	defer markup.destroy(&d)
	testing.expect(t, len(markup.blocks(&d)) > 5)
	for b in markup.blocks(&d) {
		joined := strings.builder_make(context.temp_allocator)
		for r in b.runs {
			strings.write_string(&joined, b.text[r.text.lo:r.text.hi])
		}
		testing.expect_value(t, strings.to_string(joined), b.text)
	}
}

@(test)
renumbering_reaches_every_item :: proc(t: ^testing.T) {
	src := strings.concatenate({repeated("i. x\n", 1000), "j. x\n"}, context.temp_allocator)
	d, ok := parsed(t, src)
	if !ok {
		return
	}
	defer markup.destroy(&d)
	bs := markup.blocks(&d)
	if testing.expect_value(t, len(bs), 1001) {
		testing.expect_value(t, bs[0].marker, "9.")
		testing.expect_value(t, bs[1].marker, "10.")
		testing.expect_value(t, bs[999].marker, "1008.")
		testing.expect_value(t, bs[1000].marker, "1009.")
	}
}

@(test)
footnote_label_and_anchor :: proc(t: ^testing.T) {
	src := "x[^n]\n\n[^n]: note"
	d, ok := parsed(t, src)
	if !ok {
		return
	}
	defer markup.destroy(&d)
	bs := markup.blocks(&d)
	if !testing.expect_value(t, len(bs), 2) {
		return
	}
	testing.expect_value(t, bs[0].footnote, "")
	testing.expect_value(t, bs[1].footnote, "n")
	testing.expect_value(t, bs[1].text, "note")
	testing.expect_value(t, bs[1].at.line, 2)
	testing.expect_value(t, src[bs[1].at.bytes.lo:bs[1].at.bytes.hi], "[^n]: note")
}

@(test)
resolved_addresses_are_shared_and_owned :: proc(t: ^testing.T) {
	src := transmute([]u8)strings.clone("[a][r] [b][r]\n\n[r]: target\n", context.temp_allocator)
	d, ok := parsed(t, string(src))
	if !ok {
		return
	}
	defer markup.destroy(&d)
	for &c in src {
		c = '#'
	}
	hrefs := make([dynamic]string, context.temp_allocator)
	for r in markup.blocks(&d)[0].runs {
		if r.linked {
			append(&hrefs, r.href)
		}
	}
	if testing.expect_value(t, len(hrefs), 2) {
		testing.expect_value(t, hrefs[0], "target")
		testing.expect_value(t, hrefs[1], "target")
		testing.expect(t, raw_data(hrefs[0]) == raw_data(hrefs[1]), "one shared address")
	}
}

@(test)
image_references_reach_targets :: proc(t: ^testing.T) {
	d, ok := parsed(t, "![a][r] ![b][m] ![c][]\n\n[r]: i.png\n[c]: c.png\n")
	if !ok {
		return
	}
	defer markup.destroy(&d)
	targets := markup.image_targets(&d)
	if testing.expect_value(t, len(targets), 3) {
		testing.expect_value(t, targets[0], "i.png")
		testing.expect_value(t, targets[1], "m")
		testing.expect_value(t, targets[2], "c.png")
	}
}

@(test)
limits_refuse_exactly :: proc(t: ^testing.T) {
	Case :: struct {
		src:    string,
		cooked: int,
	}
	cases := []Case {
		{"(iv) x", 3}, // "x" and the marker "4."
		{"[a][r]", 2}, // the text "a" and the label "r"
		{"[r]: u\n  v\n\n[a][r]", 4}, // the joined address "uv", "a" and "r"
	}
	for c in cases {
		limits := markup.DEFAULT_LIMITS
		limits.cooked_bytes = c.cooked
		d, ok := parsed(t, c.src, limits)
		if ok {
			markup.destroy(&d)
		}
		limits.cooked_bytes -= 1
		short, err := markup.parse(c.src, context.allocator, .Djot, limits)
		testing.expectf(t, err == .Output_Limit, "%q with %d gave %v", c.src, limits.cooked_bytes, err)
		testing.expect(t, short.storage == nil)
	}
	for count in ([]int{64, 65}) {
		src := strings.concatenate({repeated("{+", count), "x", repeated("+}", count)}, context.temp_allocator)
		d, err := markup.parse(src, context.allocator)
		testing.expect_value(t, err, markup.Error.None if count == 64 else markup.Error.Depth_Limit)
		markup.destroy(&d)
	}
}

@(test)
stray_signs_do_not_exhaust_depth :: proc(t: ^testing.T) {
	src := repeated("~5 ^x {+y ", 500)
	d, ok := parsed(t, src)
	if !ok {
		return
	}
	defer markup.destroy(&d)
	bs := markup.blocks(&d)
	if testing.expect_value(t, len(bs), 1) {
		testing.expect_value(t, bs[0].text, strings.trim_right_space(src))
	}
}

work :: proc(t: ^testing.T, unit: string, count: int) -> int {
	d, ok := parsed(t, repeated(unit, count))
	if !ok {
		return 0
	}
	defer markup.destroy(&d)
	s := markup.stats(&d)
	return s.scan_steps + s.probes
}

@(test)
work_is_linear :: proc(t: ^testing.T) {
	for unit in ([]string{"<", "[a][] ", "{=x", "^a^ ", "[r]: u\n", "i. x\n", "# a\n"}) {
		small, large := work(t, unit, 2000), work(t, unit, 4000)
		testing.expectf(t, small > 0 && large <= 2 * small + 64, "%q: %d then %d", unit, small, large)
	}
}

parse_every :: proc(allocator: runtime.Allocator) -> markup.Error {
	d, err := markup.parse(EVERY, allocator)
	markup.destroy(&d)
	return err
}

Failing :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

failing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
allocation_failures_leave_nothing :: proc(t: ^testing.T) {
	total := 0
	for n := 0; n <= total; n += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Failing{backing = mem.tracking_allocator(&track), fail_at = n}
		err := parse_every(runtime.Allocator{procedure = failing_proc, data = &f})
		testing.expect_value(t, err, markup.Error.None if n == 0 else markup.Error.Out_Of_Memory)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		if n == 0 {
			total = f.count
		}
	}
	testing.expect(t, total > 0)
}
