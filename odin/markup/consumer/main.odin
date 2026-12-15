#+build darwin
package main

// External consumer: uses only the public markup package. It parses a Djot document, walks the
// blocks and ordered image targets, renders a standalone Typst document through a fake Provider
// (the package has no engine), frees the source and checks that every view that owns data
// survives. Allocations are tracked; leaks or bad frees fail (exit 1).

import "core:fmt"
import "core:mem"
import "core:os"
import "base:runtime"
import markup ".."

failures := 0

check :: proc(cond: bool, what: string) {
	if !cond {
		failures += 1
		fmt.eprintfln("consumer: FAILED %s", what)
	}
}

Fake :: struct {
	calls:   int,
	mode:    int, // 0 pages, 1 text, 2 invalid pages
	expect:  string, // when set, the body the provider must receive
	body_ok: bool,
}

PNG := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00}

fake_typeset :: proc(data: rawptr, req: markup.Request, body: string) -> markup.Reply {
	f := cast(^Fake)data
	f.calls += 1
	f.body_ok = f.expect != "" && body == f.expect
	switch f.mode {
	case 0:
		pages := make([]markup.Page, 1, context.temp_allocator)
		pages[0] = {png = PNG[:], width = 4, height = 3}
		return {status = .Pages, pages = pages}
	case 1:
		return {status = .Text, text = "unexpected"}
	}
	pages := make([]markup.Page, 1, context.temp_allocator)
	pages[0] = {png = PNG[:3], width = 4, height = 3}
	return {status = .Pages, pages = pages}
}

// Nil and zero-owner entry points must be safe no-ops with empty results.
entry_points :: proc(alloc: runtime.Allocator) {
	var_nil: ^markup.Document
	check(markup.source_text(var_nil) == "", "nil source_text")
	check(markup.blocks(var_nil) == nil, "nil blocks")
	check(markup.requests(var_nil) == nil, "nil requests")
	check(markup.image_targets(var_nil) == nil, "nil image_targets")
	markup.destroy(var_nil)
	zero: markup.Document
	check(markup.source_text(&zero) == "", "zero source_text")
	check(markup.blocks(&zero) == nil, "zero blocks")
	check(markup.requests(&zero) == nil, "zero requests")
	check(markup.image_targets(&zero) == nil, "zero image_targets")
	markup.destroy(&zero)
	check(zero.storage == nil, "zero destroy stays zero")
	r, err := markup.render(&zero, 0, markup.Provider{}, alloc)
	check(err == .Bad_Index && r.storage == nil, "zero render is Bad_Index")
	r, err = markup.render(nil, 0, markup.Provider{}, alloc)
	check(err == .Bad_Index && r.storage == nil, "nil render is Bad_Index")
	rep := markup.view(nil)
	check(rep.status == .Text && rep.text == "" && rep.pages == nil, "nil view is the zero reply")
	zr: markup.Result
	rep = markup.view(&zr)
	check(rep.text == "" && rep.pages == nil, "zero view is empty")
	markup.result_destroy(nil)
	markup.result_destroy(&zr)
	check(zr.storage == nil, "zero result_destroy stays zero")
}

// A fenced Typst region and a colon div inside a quote are opaque: the hidden image is not
// discovered, the request body has its quote prefixes removed, and the provider sees that body.
quoted_regions :: proc(alloc: runtime.Allocator) {
	src := "> ::: typst\n> ![hidden](secret.png)\n> :::\n\n> ~~~\n> ![](secret2.png)\n> ~~~\n"
	d, err := markup.parse(src, alloc)
	check(err == .None, "quoted parse")
	check(len(markup.image_targets(&d)) == 0, "no hidden targets in quoted regions")
	bs := markup.blocks(&d)
	check(len(bs) == 2, "two quoted blocks")
	if len(bs) == 2 {
		check(bs[0].kind == .Typeset && bs[0].quote_depth == 1 && bs[0].request == 0, "quoted typeset block")
		check(bs[1].kind == .Code && bs[1].quote_depth == 1 && bs[1].text == "![](secret2.png)\n", "quoted code block")
	}
	rs := markup.requests(&d)
	check(len(rs) == 1 && rs[0].text == "![hidden](secret.png)\n", "request body without quote prefixes")
	fake := Fake{expect = "![hidden](secret.png)\n"}
	prov := markup.Provider{data = &fake, typeset = fake_typeset}
	res, rerr := markup.render(&d, 0, prov, alloc)
	check(rerr == .None && fake.calls == 1 && fake.body_ok, "provider receives the cooked body")
	markup.result_destroy(&res)
	free_all(context.temp_allocator)
	markup.destroy(&d)
}

// All runner work happens here, under the tracking allocator installed by main.
run_consumer :: proc() {
	alloc := context.allocator
	entry_points(alloc)
	quoted_regions(alloc)

	{
		source := make([]u8, len("# Title\n\n![a](one.png) and ![b](two.png)\n\n- item\n"), alloc)
		copy(source, "# Title\n\n![a](one.png) and ![b](two.png)\n\n- item\n")
		d, err := markup.parse(string(source), alloc)
		check(err == .None, "parse")
		// The parse deep-copies the input: freeing it must not disturb any view.
		delete(source, alloc)

		bs := markup.blocks(&d)
		check(len(bs) >= 3, "block count")
		if len(bs) >= 3 {
			check(bs[0].kind == .Heading && bs[0].level == 1 && bs[0].text == "Title", "heading")
			check(bs[0].at.bytes.lo == 0 && bs[0].at.line == 0, "heading anchor")
			check(bs[len(bs) - 1].kind == .List_Item, "list item")
		}
		targets := markup.image_targets(&d)
		check(len(targets) == 2, "target count")
		if len(targets) == 2 {
			check(targets[0] == "one.png" && targets[1] == "two.png", "ordered targets")
		}
		check(markup.source_text(&d) == "# Title\n\n![a](one.png) and ![b](two.png)\n\n- item\n", "retained source")
		for b in bs {
			for r in b.runs {
				check(r.text.lo >= 0 && r.text.lo <= r.text.hi && r.text.hi <= len(b.text), "run slice")
			}
		}
		markup.destroy(&d)
		check(d.storage == nil, "destroy zeroes the owner")
	}

	{
		src := "= Hi\n\n$ x^2 $"
		d, err := markup.parse(src, alloc, .Typst)
		check(err == .None, "typst parse")
		rs := markup.requests(&d)
		check(len(rs) == 1 && rs[0].placement == .Standalone, "standalone request")

		fake := Fake{}
		prov := markup.Provider{data = &fake, typeset = fake_typeset}

		res, rerr := markup.render(&d, 0, prov, alloc)
		check(rerr == .None && fake.calls == 1, "render ok")
		v := markup.view(&res)
		check(v.status == .Pages && len(v.pages) == 1 && v.pages[0].width == 4, "pages status")
		// The provider's buffers were temporary; the result must be an independent copy.
		free_all(context.temp_allocator)
		check(len(v.pages[0].png) == len(PNG) && v.pages[0].png[0] == 0x89, "page ownership")
		markup.result_destroy(&res)

		fake.mode = 1
		res, rerr = markup.render(&d, 0, prov, alloc)
		v = markup.view(&res)
		check(rerr == .None && v.status == .Invalid_Result, "text from the typeset route is invalid")
		check(len(v.text) > 0, "fallback is owned text")
		markup.result_destroy(&res)

		fake.mode = 2
		res, rerr = markup.render(&d, 0, prov, alloc)
		v = markup.view(&res)
		check(rerr == .None && v.status == .Invalid_Result, "short png rejected")
		markup.result_destroy(&res)
		free_all(context.temp_allocator)

		_, rerr = markup.render(&d, 5, prov, alloc)
		check(rerr == .Bad_Index, "bad index")

		nop := markup.Provider{}
		res, rerr = markup.render(&d, 0, nop, alloc)
		v = markup.view(&res)
		check(rerr == .None && v.status == .Unsupported, "no provider is unsupported")
		markup.result_destroy(&res)
		markup.destroy(&d)
	}
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	outer := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	run_consumer()
	context.allocator = outer
	leaks := len(track.allocation_map)
	bads := len(track.bad_free_array)
	fmt.printfln("consumer: leaks=%d bad_frees=%d", leaks, bads)
	mem.tracking_allocator_destroy(&track)
	if leaks != 0 || bads != 0 {
		failures += 1
	}
	if failures != 0 {
		os.exit(1)
	}
	fmt.println("consumer: ok")
}
