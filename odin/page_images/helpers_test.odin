#+test
#+build darwin
package page_images

// Shared helpers for the package tests (compiled only by `odin test`).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"
import codec "../../vendor/gekko/image_codec"
import "../page"
import fx "fixtures"

// What Gekko's instrumentation saw on this thread since native_reset. Packages that import
// page_images also compile these files under `odin test`, without the hooks, so everything
// here must compile either way. test_codec_hooks_are_enabled fails a run without them.
Native_Obs :: struct {
	live, acquired: int, // native objects
	fired:          bool, // the armed failure happened
	reached:        [codec.Site]int,
	edge:           u32, // last requested edge
	frame:          [2]u32, // last decoded frame
}

when codec.IMAGE_CODEC_TEST_HOOKS {
	native_reset :: proc() {codec.hooks_reset()}
	native_arm :: proc(site: codec.Site) {codec.hooks_arm(site)}
	native_prefill :: proc(value: u8) {codec.hooks_prefill(value)}
	native_barrier :: proc(callback: proc(stage: codec.Stage)) {codec.hooks_barrier(callback)}
	native_obs :: proc() -> Native_Obs {
		s := codec.hooks_state()
		return {s.live, s.acquired, s.fired, s.reached, s.last_edge, s.last_frame}
	}
} else {
	native_reset :: proc() {}
	native_arm :: proc(site: codec.Site) {}
	native_prefill :: proc(value: u8) {}
	native_barrier :: proc(callback: proc(stage: codec.Stage)) {}
	native_obs :: proc() -> Native_Obs {return {}}
}

@(test)
test_codec_hooks_are_enabled :: proc(t: ^testing.T) {
	testing.expect(t, codec.IMAGE_CODEC_TEST_HOOKS, "run with -define:IMAGE_CODEC_TEST_HOOKS=true")
}

// Number of Gekko native objects still live on this thread.
native_balance :: proc() -> int {
	return native_obs().live
}

// Fail_Alloc fails the fail_at-th (1-based) allocating call after arm(). calls counts every
// allocation or resize, so a first pass with fail_at = 0 measures a successful run.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc{backing = backing}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	f.calls = 0
	f.fail_at = n
	f.failed = false
}

// begin_track wraps an allocator in a tracking allocator; pair with `defer end_track`
// declared FIRST so owners destroyed by later defers are released before the leak check.
begin_track :: proc(tr: ^mem.Tracking_Allocator, backing: mem.Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, backing)
	return mem.tracking_allocator(tr)
}

end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map))
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array))
	mem.tracking_allocator_destroy(tr)
}

// A private scratch directory with the files created in it.
Scratch :: struct {
	dir:   string,
	files: [dynamic]string,
}

scratch_init :: proc(s: ^Scratch, name: string) {
	base := fx.env("PAGE_IMAGES_TMP")
	if len(base) == 0 {
		base = "/tmp"
	}
	s.dir = fmt.aprintf("%s/pi-%s", base, name)
	if !fx.make_dir(s.dir) {
		// a stale directory from an earlier run is reused; its files are overwritten
	}
}

scratch_path :: proc(s: ^Scratch, file: string) -> string {
	p := fmt.aprintf("%s/%s", s.dir, file)
	append(&s.files, p)
	return p
}

scratch_write :: proc(s: ^Scratch, file: string, data: []u8) -> string {
	p := scratch_path(s, file)
	ok := fx.write_file(p, data)
	assert(ok, "scratch write failed")
	return p
}

scratch_destroy :: proc(s: ^Scratch) {
	for p in s.files {
		fx.remove_file(p)
		delete(p)
	}
	delete(s.files)
	fx.remove_dir(s.dir)
	delete(s.dir)
}

// Write a one-line diagnostic for check.py when PAGE_IMAGES_ORACLE_REPORT is set.
report_line :: proc(text: string) {
	path := fx.env("PAGE_IMAGES_ORACLE_REPORT")
	if len(path) == 0 {
		return
	}
	data := transmute([]u8)text
	fx.write_file(path, data)
}

view_equal :: proc(a, b: Ocr_View) -> bool {
	if a.page_width != b.page_width || a.page_height != b.page_height || len(a.blocks) != len(b.blocks) {
		return false
	}
	la, a_has := a.language.?
	lb, b_has := b.language.?
	if a_has != b_has || la != lb {
		return false
	}
	for ba, i in a.blocks {
		bb := b.blocks[i]
		if ba.text != bb.text || len(ba.words) != len(bb.words) {
			return false
		}
		for wa, j in ba.words {
			wb := bb.words[j]
			ca, ca_has := wa.confidence.?
			cb, cb_has := wb.confidence.?
			if wa.text != wb.text || wa.rect != wb.rect || ca_has != cb_has || ca != cb {
				return false
			}
		}
	}
	return true
}

// A one-block, one-word view over caller storage.
single_view :: proc(r: page.Norm_Rect, words: ^[1]Ocr_Word, blocks: ^[1]Ocr_Block) -> Ocr_View {
	words[0] = Ocr_Word {
		text       = "word",
		rect       = r,
		confidence = f32(0.5),
	}
	blocks[0] = Ocr_Block {
		text  = "word",
		words = words[:],
	}
	return Ocr_View{page_width = 12, page_height = 16, blocks = blocks[:]}
}

// Allocation-failure sweep. op performs the operation with the given allocator and returns
// its error. The first run must succeed and measures the allocation count; then each
// allocation is failed in turn and must produce Out_Of_Memory with the injection observed.
// op owns its own cleanup of successful results. No leaks or bad frees are allowed.
sweep_alloc_failures :: proc(t: ^testing.T, name: string, op: proc(a: runtime.Allocator) -> Error) {
	tr: mem.Tracking_Allocator
	f: Fail_Alloc
	a := begin_track(&tr, fail_alloc_make(&f, context.allocator))
	defer end_track(t, &tr)
	arm(&f, 0)
	first := op(a)
	testing.expectf(t, error_is_ok(first), "%s: baseline failed: %v", name, first)
	n := f.calls
	testing.expectf(t, n > 0, "%s: no allocations measured", name)
	for k in 1 ..= n {
		arm(&f, k)
		e := op(a)
		testing.expectf(t, f.failed, "%s: injection %d of %d never happened", name, k, n)
		testing.expectf(t, e.res == .Out_Of_Memory && e.status == .None, "%s: injection %d gave %v", name, k, e)
		testing.expectf(t, len(tr.allocation_map) == 0, "%s: injection %d leaked %d allocations", name, k, len(tr.allocation_map))
	}
	arm(&f, 0)
	again := op(a)
	testing.expectf(t, error_is_ok(again), "%s: retry after failures failed: %v", name, again)
}
