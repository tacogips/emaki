#+build darwin
package main

// External consumer: uses only the public typeset, markup_cache and markup packages. The
// compiler path and the scratch root arrive as arguments (check.py supplies them from the pinned
// toolchain and its private run directory). The program renders a two page Typst document
// directly and through a cache, decodes every page, maps page metadata and checks that every
// result survives the document, the invalidation and the cache. Allocations are tracked, leaks
// or bad frees fail (exit 1).
//
// Page metadata mapping owned by the consumer: every page carries the zero based line of its
// request anchor, the first page carries the request text as its alternative text and later
// pages carry an empty one.

import "core:fmt"
import "core:mem"
import "core:os"
import cache "../../markup_cache"
import markup "../../markup"
import typeset ".."

failures := 0

check :: proc(cond: bool, what: string) {
	if !cond {
		failures += 1
		fmt.eprintfln("consumer: FAILED %s", what)
	}
}

Meta :: struct {
	line: int,
	alt:  string,
}

page_meta :: proc(doc: ^markup.Document, request, page: int) -> Meta {
	req := markup.requests(doc)[request]
	return Meta{line = req.at.line, alt = req.text if page == 0 else ""}
}

SOURCE :: "= First\n#pagebreak()\n= Second"

check_pages :: proc(res: ^markup.Result, doc: ^markup.Document, what: string) {
	v := markup.view(res)
	check(v.status == .Pages && len(v.pages) == 2, what)
	if v.status != .Pages || len(v.pages) != 2 {
		return
	}
	check(string(v.pages[0].png) != string(v.pages[1].png), "the pages are distinct rasters")
	for pg, i in v.pages {
		img, ok := typeset.decode_image(pg.png, context.allocator)
		check(ok, "page decodes")
		if !ok {
			continue
		}
		check(img.width == int(pg.width) && img.height == int(pg.height), "decoded dimensions match the page")
		check(img.width == 960, "480 pt at two pixels per point")
		typeset.image_destroy(&img, context.allocator)
		meta := page_meta(doc, 0, i)
		check(meta.line == 0, "page line comes from the request anchor")
		check((meta.alt != "") == (i == 0), "alt text on the first page only")
	}
}

run :: proc(compiler, root: string) {
	cfg := typeset.Config {
		compiler     = compiler,
		scratch_root = root,
		identity     = 11,
		generation   = 1,
	}
	d, err := markup.parse(SOURCE, context.allocator, .Typst)
	check(err == .None, "parse")
	check(len(markup.requests(&d)) == 1, "one standalone request")

	direct, derr := typeset.render(&cfg, &d, 0, context.allocator, context.allocator)
	check(derr == .None, "direct render")
	check_pages(&direct, &d, "direct pages")

	c: cache.Cache
	check(cache.init(&c, context.allocator) == .None, "cache init")
	first, f1 := typeset.render_cached(&cfg, &c, &d, 0, context.allocator)
	check(f1 == .None, "cold cached render")
	check_pages(&first, &d, "cold cached pages")
	second, f2 := typeset.render_cached(&cfg, &c, &d, 0, context.allocator)
	check(f2 == .None, "warm cached render")
	check_pages(&second, &d, "warm cached pages")
	v1 := markup.view(&first)
	v2 := markup.view(&second)
	if len(v1.pages) == 2 && len(v2.pages) == 2 {
		check(raw_data(v1.pages[0].png) != raw_data(v2.pages[0].png), "cached results are independent copies")
	}

	// A grammar rejection stays visible as text and never needs the compiler.
	bad := cfg
	bad.compiler = "/nonexistent/compiler"
	d2, err2 := markup.parse("::: latex\n\\nosuchcommand{x}\n:::\n", context.allocator, .Djot)
	check(err2 == .None, "parse rejected document")
	detail: typeset.Detail
	rejected, rerr := typeset.render(&bad, &d2, 0, context.allocator, context.allocator, &detail)
	check(rerr == .None, "rejected render")
	rv := markup.view(&rejected)
	check(rv.status == .Rejected && rv.text == "\\nosuchcommand{x}", "the rejection keeps the visible fallback")
	check(detail.reason == .Unsupported, "a refused command is named")
	markup.result_destroy(&rejected)

	// A compiler refusal carries its place in the request body.
	d3, err3 := markup.parse("::: typst\n#rect(\n:::\n", context.allocator, .Djot)
	check(err3 == .None, "parse compiler refusal document")
	refused, ferr := typeset.render(&cfg, &d3, 0, context.allocator, context.allocator, &detail)
	check(ferr == .None, "refused render")
	fv := markup.view(&refused)
	check(fv.status == .Rejected && fv.text == "#rect(", "the refusal keeps the visible fallback")
	check(detail.reason == .Compile_Error && detail.line == 1 && detail.column == 6, "the refusal names line 1, column 6")
	markup.result_destroy(&refused)

	// Results outlive the document, the invalidation and the cache.
	markup.destroy(&d)
	markup.destroy(&d2)
	markup.destroy(&d3)
	check(cache.invalidate(&c) == .None, "invalidate")
	check(cache.destroy(&c) == .None, "destroy")
	check(len(v1.pages) == 2 && len(v1.pages[0].png) > 8 && v1.pages[0].png[1] == 'P', "results survive")
	markup.result_destroy(&direct)
	markup.result_destroy(&first) // CONTROL: first result
	markup.result_destroy(&second)
}

main :: proc() {
	if len(os.args) != 3 {
		fmt.eprintln("usage: consumer COMPILER SCRATCH_ROOT")
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run(os.args[1], os.args[2])
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	fmt.printfln("consumer: leaks=%d bad_frees=%d", leaks, bad)
	if failures > 0 || leaks > 0 || bad > 0 {
		for _, leak in track.allocation_map {
			fmt.eprintfln("consumer: leaked %d bytes at %v", leak.size, leak.location)
		}
		os.exit(1)
	}
	fmt.println("consumer: ok")
}
