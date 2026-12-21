#+build darwin
package main

// External consumer: uses only the public markup and markup_cache packages. It parses Typst
// and Djot documents, renders their requests through a cache with a synthetic host (the
// package has no engine), frees the document and the cache and checks that every result that
// owns data survives. Allocations are tracked; leaks or bad frees fail (exit 1).

import "core:fmt"
import "core:mem"
import "core:os"
import cache ".."
import markup "../../markup"

failures := 0

check :: proc(cond: bool, what: string) {
	if !cond {
		failures += 1
		fmt.eprintfln("consumer: FAILED %s", what)
	}
}

Host :: struct {
	calls: int,
	png:   [9]u8,
	pages: [1]markup.Page,
}

PNG := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x09}

typeset :: proc(data: rawptr, req: markup.Request, body: string) -> (markup.Reply, cache.Outcome) {
	h := cast(^Host)data
	h.calls += 1
	h.png = PNG
	h.pages[0] = markup.Page {
		png    = h.png[:],
		width  = 4,
		height = 3,
	}
	return markup.Reply{status = .Pages, pages = h.pages[:]}, .Reply
}

failing :: proc(data: rawptr, req: markup.Request, body: string) -> (markup.Reply, cache.Outcome) {
	(^Host)(data).calls += 1
	return {}, .Worker_Failed
}

run :: proc() {
	c: cache.Cache
	check(cache.init(&c, context.allocator) == .None, "init")

	d, err := markup.parse("= Title\n\n$ x^2 $", context.allocator, .Typst)
	check(err == .None, "parse typst")
	rs := markup.requests(&d)
	check(len(rs) == 1, "one standalone request")

	h: Host
	p := cache.Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = typeset,
	}
	first, f1 := cache.render(&c, &d, 0, p)
	check(f1 == .None, "cold render")
	v := markup.view(&first)
	check(v.status == .Pages && len(v.pages) == 1 && v.pages[0].png[8] == 9, "cold pages")
	second, f2 := cache.render(&c, &d, 0, p)
	check(f2 == .None, "warm render")
	check(h.calls == 1, "the warm read made no host call")
	w := markup.view(&second)
	check(len(w.pages) == 1 && raw_data(w.pages[0].png) != raw_data(v.pages[0].png), "results are independent copies")

	// A deterministic failure is cached with the caller's own fallback.
	d2, err2 := markup.parse("::: typst\n#rect(\n:::\n", context.allocator, .Djot)
	check(err2 == .None, "parse djot")
	bad: Host
	pb := cache.Provider {
		identity   = 2,
		generation = 1,
		data       = &bad,
		typeset    = failing,
	}
	for _ in 0 ..< 2 {
		r, f := cache.render(&c, &d2, 0, pb)
		check(f == .None, "rejected render")
		rv := markup.view(&r)
		check(rv.status == .Rejected && rv.text == "#rect(", "rejected with visible fallback")
		markup.result_destroy(&r)
	}
	check(bad.calls == 1, "the failure was cached")
	_, out := cache.render(&c, &d2, 9, pb)
	check(out == .Bad_Index, "bad index")

	// Results outlive the document, the invalidation and the cache.
	markup.destroy(&d)
	markup.destroy(&d2)
	check(cache.invalidate(&c) == .None, "invalidate")
	check(cache.destroy(&c) == .None, "destroy")
	check(v.pages[0].png[8] == 9 && w.pages[0].png[8] == 9, "results survive")
	markup.result_destroy(&first) // CONTROL: first result
	markup.result_destroy(&second)
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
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
