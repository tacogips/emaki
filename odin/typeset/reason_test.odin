#+test
#+build darwin
package typeset

// Reasons, places, notices and fonts.

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import m "../markup"
import mc "../markup_cache"

@(private = "file")
refusing_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	return nil, .Out_Of_Memory
}

// Renders through the direct entry point and returns the reason.
@(private = "file")
reason_of :: proc(t: ^testing.T, cfg: ^Config, doc: ^m.Document, index: int, hooks := Hooks{}) -> (reason: Reason, pages: int) {
	r := direct(cfg, doc, index, hooks)
	defer m.result_destroy(&r.res)
	return r.detail.reason, len(m.view(&r.res).pages)
}

@(private = "file")
standalone :: proc(t: ^testing.T, source: string) -> (doc: m.Document, ok: bool) {
	return parse_text(t, source, .Typst)
}

@(private = "file")
padded :: proc(n: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "x /*")
	for strings.builder_len(b) < n - 2 {
		strings.write_byte(&b, 'a')
	}
	strings.write_string(&b, "*/")
	return strings.to_string(b)
}

@(test)
every_result_without_pages_has_a_reason :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	before := stats_snapshot()

	// Refusals that never reach the provider.
	d: Detail
	res, err := render(&cfg, nil, 0, context.allocator, context.allocator, &d)
	testing.expect(t, err == .Bad_Index && d.reason == .Bad_Index, "a nil document")
	m.result_destroy(&res)

	doc, dok := standalone(t, "x")
	if !dok {
		return
	}
	defer m.destroy(&doc)
	reason, pages := reason_of(t, &cfg, &doc, 0)
	testing.expectf(t, reason == .None && pages == 1, "a drawn page: %v", reason)
	reason, _ = reason_of(t, &cfg, &doc, 5)
	testing.expect_value(t, reason, Reason.Bad_Index)

	blank_doc, bok := parse_text(t, "```latex-math\n \n```\n")
	if bok {
		defer m.destroy(&blank_doc)
		if len(m.requests(&blank_doc)) > 0 {
			reason, _ = reason_of(t, &cfg, &blank_doc, 0)
			testing.expect_value(t, reason, Reason.Empty)
		}
	}

	exact, eok := standalone(t, padded(m.MAX_RENDER_BODY_BYTES))
	if eok {
		defer m.destroy(&exact)
		reason, pages = reason_of(t, &cfg, &exact, 0)
		testing.expectf(t, reason == .None && pages == 1, "a body at the limit: %v", reason)
	}
	long, lok := standalone(t, padded(m.MAX_RENDER_BODY_BYTES + 1))
	if lok {
		defer m.destroy(&long)
		reason, _ = reason_of(t, &cfg, &long, 0)
		testing.expect_value(t, reason, Reason.Too_Long)
	}

	many := strings.builder_make(context.temp_allocator)
	for _ in 0 ..= m.MAX_RENDER_REQUESTS {
		strings.write_string(&many, "```latex-math\nx\n```\n\n")
	}
	numbered, nok := parse_text(t, strings.to_string(many))
	if nok {
		defer m.destroy(&numbered)
		reason, pages = reason_of(t, &cfg, &numbered, m.MAX_RENDER_REQUESTS - 1)
		testing.expectf(t, reason == .None && pages == 1, "request 64: %v", reason)
		reason, _ = reason_of(t, &cfg, &numbered, m.MAX_RENDER_REQUESTS)
		testing.expect_value(t, reason, Reason.Too_Many_Requests)
	}

	// A result that cannot be allocated, after the provider made pages.
	res, err = render(&cfg, &doc, 0, context.allocator, runtime.Allocator{procedure = refusing_proc}, &d)
	testing.expect(t, err == .Out_Of_Memory && d.reason == .Out_Of_Memory, "a failing result allocator")
	m.result_destroy(&res)

	cache, cok := new_cache(t)
	if !cok {
		return
	}
	bad, pok := standalone(t, "#rect(")
	if !pok {
		return
	}
	defer m.destroy(&bad)
	first, f1 := render_cached(&cfg, &cache, &bad, 0, context.allocator, &d)
	testing.expect(t, f1 == .None && d.reason == .Compile_Error, "the first render names the refusal")
	m.result_destroy(&first)
	hit, f2 := render_cached(&cfg, &cache, &bad, 0, context.allocator, &d)
	testing.expect(t, f2 == .None && d.reason == .Not_Recorded && d.line == 0, "a cache hit")
	m.result_destroy(&hit)

	other, ook := standalone(t, "#line(")
	if ook {
		defer m.destroy(&other)
		leader, follower: Pair
		if run_pair(t, &leader, &follower, &cfg, &cache, &other, Hooks{}) {
			testing.expect(t, leader.detail.reason == .Compile_Error, "the leader")
			testing.expectf(t, follower.detail.reason == .Not_Recorded, "a joined follower: %v", follower.detail.reason)
			m.result_destroy(&leader.res)
			m.result_destroy(&follower.res)
		}
	}

	flag := i32(0)
	stall, sok := stall_compiler(t, cfg)
	if sok {
		cancelling := cfg
		cancelling.compiler = stall
		cancelling.cancel = &flag
		raise :: proc(data: rawptr, child: ^Child) {
			(^i32)(data)^ = 1
		}
		cancelled, f3, _ := cached(&cancelling, &cache, &doc, 0, Hooks{data = &flag, after_launch = raise})
		testing.expect_value(t, f3, mc.Failure.Cancelled)
		m.result_destroy(&cancelled)
	}

	mc.close(&cache)
	closed, f4 := render_cached(&cfg, &cache, &doc, 0, context.allocator, &d)
	testing.expect(t, f4 == .Closed && d.reason == .Cache_Refused, "a closed cache")
	m.result_destroy(&closed)
	testing.expect_value(t, mc.destroy(&cache), mc.Failure.None)
	expect_clean(t, &cfg, before)
}

@(test)
the_final_reason_follows_one_table :: proc(t: ^testing.T) {
	row :: proc(t: ^testing.T, o: Outcome_Info, start, want: Reason, loc := #caller_location) {
		d := Detail{reason = start, line = 3}
		settle_detail(&d, o)
		testing.expectf(t, d.reason == want, "%v: %v, expected %v", o, d.reason, want, loc = loc)
	}
	body := "x"
	row(t, {error = .Out_Of_Memory, status = .Text, ran = true, body = body}, .Compile_Error, .Out_Of_Memory)
	row(t, {failure = .Bad_Index}, .None, .Bad_Index)
	row(t, {failure = .Cancelled, ran = true, body = body}, .Timed_Out, .Cancelled)
	for failure in ([]mc.Failure{.Recursive, .Busy, .Closed, .Exhausted}) {
		row(t, {failure = failure, body = body}, .None, .Cache_Refused)
	}
	row(t, {status = .Pages, ran = true, body = body}, .None, .None)
	row(t, {status = .Rejected, ran = true, body = body}, .Memory, .Memory)
	row(t, {status = .Invalid_Result, ran = true, body = body}, .None, .Bad_Output)
	row(t, {status = .Limited, index = m.MAX_RENDER_REQUESTS, body = body}, .None, .Too_Many_Requests)
	row(t, {status = .Rejected, body = "  "}, .None, .Empty)
	row(t, {status = .Rejected, body = body}, .None, .Not_Recorded)
	// A replaced reason takes its place and message with it.
	d := Detail{reason = .Compile_Error, line = 3, column = 2, message_len = 4}
	settle_detail(&d, {status = .Text, error = .Out_Of_Memory})
	testing.expect(t, d.line == 0 && d.column == 0 && d.message_len == 0)
}

@(test)
places_are_in_the_request_body :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	for c in ([]struct {
			source:       string,
			line, column: int,
		} {
			{"= ok\n\n#rect(width: \"a\")", 3, 14},
			{"\n\n  = ok\n\n#rect(width: \"a\")", 5, 14},
			{"a\r\nb\r\n#rect(width: \"a\")", 3, 14},
			{"日本語 #nosuch", 1, 6},
			{"   #nosuch", 1, 5},
		}) {
		doc, dok := standalone(t, c.source)
		if !dok {
			continue
		}
		r := direct(&cfg, &doc, 0)
		testing.expectf(t, r.detail.reason == .Compile_Error && r.detail.line == c.line && r.detail.column == c.column,
			"%q: %v %d:%d %s", c.source, r.detail.reason, r.detail.line, r.detail.column, detail_message(&r.detail))
		m.result_destroy(&r.res)
		m.destroy(&doc)
	}
	// The `$ ` around a formula is not part of the body.
	for c in ([][3]int{{3, 5, 4}, {3, 2, 1}, {4, 2, 3}}) {
		line, column := map_place(true, Trim{}, c[0], c[1])
		testing.expectf(t, line == c[0] - 2 && column == c[2], "%v: %d:%d", c, line, column)
	}
	line, column := map_place(false, Trim{lines = 1, columns = 2}, 2, 4)
	testing.expect(t, line == 0 && column == 0, "a place in the header")

	// A refused LaTeX command is named with its place.
	doc, dok := parse_text(t, "a\n\n  \\nosuch{x}", .Latex)
	if dok {
		defer m.destroy(&doc)
		r := direct(&cfg, &doc, 0)
		defer m.result_destroy(&r.res)
		testing.expectf(t, r.detail.reason == .Unsupported && r.detail.line == 3 && r.detail.column == 3,
			"%v %d:%d", r.detail.reason, r.detail.line, r.detail.column)
		testing.expect_value(t, detail_message(&r.detail), "\\nosuch")
	}
}

@(test)
diagnostics_and_messages_are_bounded :: proc(t: ^testing.T) {
	d := parse_diagnostic("warning: a\nmain.typ:3:5: error: unclosed delimiter\n")
	testing.expect(t, d.found && d.line == 3 && d.column == 5 && d.message == "unclosed delimiter")
	d = parse_diagnostic("main.typ:1:0: error: file not found (searched at /a/b)")
	testing.expect(t, d.found && d.message == "file not found")
	for text in ([]string{"", "main.typ:", "main.typ:x:1: error: y", "main.typ:1:2: warning: y", "other.typ:1:2: error: y"}) {
		testing.expectf(t, !parse_diagnostic(text).found, "%q", text)
	}
	detail: Detail
	long := strings.repeat("日", 100, context.temp_allocator)
	detail_refuse(&detail, .Compile_Error, 1, 1, long)
	testing.expect_value(t, detail.message_len, MESSAGE_CAP - MESSAGE_CAP % 3)
	detail_refuse(&detail, .Memory)
	testing.expect_value(t, detail.reason, Reason.Compile_Error)
	detail = {}
	detail_refuse(&detail, .Compile_Error, message = "a\nb\tc")
	testing.expect_value(t, detail_message(&detail), "a b c")
	for i in 0 ..< NOTICE_CAP + 2 {
		detail_notice(&detail, 1, i + 1, '☃')
	}
	testing.expect(t, detail.notice_count == NOTICE_CAP && detail.notice_total == NOTICE_CAP + 2)
	access, package_load := file_access_message("failed to download package")
	testing.expect(t, access && package_load)
}

@(test)
bracket_depth_and_text_are_checked_before_a_launch :: proc(t: ^testing.T) {
	deep := strings.repeat("(", MAX_BRACKET_DEPTH, context.temp_allocator)
	ok, _ := brackets_ok(deep)
	testing.expect(t, ok)
	ok, _ = brackets_ok(strings.concatenate({deep, "("}, context.temp_allocator))
	testing.expect(t, !ok)
	detail: Detail
	_, fail := typst_input(.Typst, "a\xffb", context.temp_allocator, &detail)
	testing.expect(t, fail == .Reject && detail.reason == .Bad_Text)
	detail = {}
	_, fail = typst_input(.Typst, "  \n ", context.temp_allocator, &detail)
	testing.expect(t, fail == .Reject && detail.reason == .Empty)
	detail = {}
	_, fail = typst_input(.Typst, strings.concatenate({"x\n", deep, "("}, context.temp_allocator), context.temp_allocator, &detail)
	testing.expect(t, fail == .Reject && detail.reason == .Too_Deep && detail.line == 2 && detail.column == MAX_BRACKET_DEPTH + 1)
}

@(test)
a_character_without_a_glyph_is_reported :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	absent := Hooks{fonts_set = true, fonts = {"/nonexistent/font.ttc", "", ""}}
	doc, dok := standalone(t, "日本")
	if !dok {
		return
	}
	defer m.destroy(&doc)
	r := direct(&cfg, &doc, 0, absent)
	testing.expectf(t, r.detail.reason == .Missing_Font && r.detail.line == 1 && r.detail.column == 1, "%v %d:%d",
		r.detail.reason, r.detail.line, r.detail.column)
	testing.expect_value(t, detail_message(&r.detail), "日")
	m.result_destroy(&r.res)

	latin, lok := standalone(t, "plain text")
	if lok {
		defer m.destroy(&latin)
		r2 := direct(&cfg, &latin, 0, absent)
		testing.expect(t, len(m.view(&r2.res).pages) == 1 && r2.detail.notice_total == 0)
		m.result_destroy(&r2.res)
	}
	// Written as an escape, an unknown character is still seen.
	emoji, eok := standalone(t, "a\n\\u{1F600} \\\\u{1F601}")
	if eok {
		defer m.destroy(&emoji)
		r3 := direct(&cfg, &emoji, 0)
		testing.expectf(t, len(m.view(&r3.res).pages) == 1 && r3.detail.notice_total == 1, "%d notices", r3.detail.notice_total)
		n := r3.detail.notices[0]
		testing.expect(t, n.kind == .No_Glyph && n.line == 2 && n.column == 1 && n.scalar == 0x1F600)
		m.result_destroy(&r3.res)
	}
}

@(test)
damaged_character_maps_are_refused :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	// Every truncation of a small table of each format, and offsets outside it.
	table := []u8 {
		0, 0, 0, 2, // two subtables
		0, 3, 0, 10, 0, 0, 0, 20, // format 12 at 20
		0, 3, 0, 1, 0, 0, 0, 48, // format 4 at 48
		0, 12, 0, 0, 0, 0, 0, 28, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0x41, 0, 0, 0, 0x42, 0, 0, 0, 7,
		0, 4, 0, 32, 0, 0, 0, 4, 0, 4, 0, 1, 0, 0, 0, 0x43, 0xFF, 0xFF, 0, 0, 0, 0x43, 0xFF, 0xFF, 0, 1, 0, 1, 0, 0, 0, 0,
	}
	testing.expect(t, cmap_has(table, 'A') && cmap_has(table, 'B') && cmap_has(table, 'C'))
	testing.expect(t, !cmap_has(table, 'D') && !cmap_has(table, 0x10FFFF))
	for n in 0 ..< len(table) {
		cut := table[:n]
		_ = cmap_has(cut, 'A')
		_ = cmap_has(cut, 'C')
	}
	broken := strings.concatenate({cfg.scratch_root, "-font"}, context.temp_allocator)
	for contents in ([]string{"", "ttcf", "ttcf\x00\x01\x00\x00\xff\xff\xff\xff", "\x00\x01\x00\x00\x00\x01aaaaaaaa"}) {
		testing.expect(t, os.write_entire_file(broken, contents) == nil)
		f, oom := font_map_load(broken, context.allocator)
		testing.expectf(t, !f.present && !oom, "%q", contents)
		font_map_destroy(&f, context.allocator)
	}
	os.remove(broken)
	// The listed system font is read and knows Japanese.
	f, oom := font_map_load(DEFAULT_FONTS[0], context.allocator)
	defer font_map_destroy(&f, context.allocator)
	testing.expect(t, !oom && f.present && font_has(&f, '日') && font_has(&f, 'あ'))
	testing.expect(t, embedded_has('a') && !embedded_has('日'))
}

@(test)
a_refused_allocation_never_loses_the_reason :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	doc, dok := standalone(t, "日本 text")
	if !dok {
		return
	}
	defer m.destroy(&doc)
	before := stats_snapshot()
	succeeded := false
	for at in 0 ..< 400 {
		budget: Budget
		budget_init(&budget, context.allocator)
		budget.fail_at, budget.fail_count = at, 1
		r: Render
		r.res, r.err = render_with(&cfg, Hooks{}, &doc, 0, budget_allocator(&budget), context.allocator, &r.info, &r.detail)
		expect_reason(&r.res, &r.detail)
		testing.expectf(t, budget.live == 0, "request %d leaked %d bytes", at, budget.live)
		succeeded = len(m.view(&r.res).pages) == 1 && budget.refused == 0
		m.result_destroy(&r.res)
		if succeeded {
			break
		}
	}
	testing.expect(t, succeeded, "every allocation was refused once and then none")
	expect_clean(t, &cfg, before)
}
