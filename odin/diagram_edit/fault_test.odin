// fault_test.odin: allocation fault injection. A failing allocator wraps a tracking allocator;
// every sweep fails the n-th allocation (and all later ones) for n = 1, 2, ... until a clean run
// and checks, after each failure, that nothing published changed and that nothing leaked.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"
import "core:testing"

Fault :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int, // > 0: the fail_at-th and every later allocation fails
	hit:     bool,
}

fault_proc :: proc(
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
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.fail_at > 0 && f.count >= f.fail_at {
			f.hit = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fault_allocator :: proc(f: ^Fault) -> mem.Allocator {
	return mem.Allocator{procedure = fault_proc, data = f}
}

@(test)
region_alignment_zeroing_and_reclaim :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	reg: Region
	region_init(&reg, mem.tracking_allocator(&track), 128)
	sizes := [?]int{1, 3, 8, 24, 100, 5000, 7, 64}
	aligns := [?]int{1, 2, 8, 16, 16, 16, 4, 32}
	for i in 0 ..< len(sizes) {
		p, ok := region_take(&reg, sizes[i], aligns[i])
		testing.expect(t, ok && uintptr(p) % uintptr(aligns[i]) == 0, "aligned")
		bytes := mem.byte_slice(p, sizes[i])
		for b in bytes {
			testing.expect(t, b == 0, "zeroed")
		}
		for k in 0 ..< len(bytes) {
			bytes[k] = 0xFF
		}
	}
	testing.expect(t, reg.chunks > 1, "several chunks with a small chunk size")
	region_free(&reg)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	region_free(&reg) // a freed region is safe to free again
}

@(test)
batch_allocation_fault_sweep :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	src: Owned_Doc
	testing.expect(t, doc_new(&src, "doc", "T", context.allocator), "source document")
	defer doc_destroy(&src)
	ops := []Reducer_Op {
		Add_Element{ref_name = "a", shape = "rect", x = 1, y = 2, labels = []Label_Entry{{"k", "v"}}},
		Add_Element{ref_name = "b", shape = "box", x = 300, y = 0},
		Add_Connector{ref_name = "c", from = Attached_Ep{el = "a", port = "r"}, to = Attached_Ep{el = "b", port = "l"}},
		Upsert_Style{id = "s", style = Visual_Style{fill = "red"}},
		Delete_Elements{ids = []string{"a"}, mode = .Detach},
		Set_Scene_Meta{name = "Renamed"},
	}

	failures := 0
	clean := false
	for n in 1 ..< 20000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		fa := fault_allocator(&fault)
		s: Session
		st := session_init(&s, &src.doc, &fx.catalog, fa)
		first_ok := false
		if st == .Ok {
			s.chunk_size = 96
			before := capture(&s)
			doc_ptr := snapshot(&s).doc
			res: Batch_Result
			apply_batch(&s, ops, &res, fa)
			if res.ok {
				first_ok = !fault.hit
				testing.expect(t, !fault.hit, "a clean result implies no injected fault")
			} else {
				failures += 1
				testing.expect_value(t, res.failure, Failure.Out_Of_Memory)
				testing.expect(t, doc_equal(&s.current.doc, &before.doc), "document unchanged after failure")
				testing.expect(t, snapshot(&s).doc == doc_ptr, "published revision still the same borrow")
				testing.expect(t, generation(&s) == 1 && s.undo_len == 0 && s.redo_len == 0, "generation and stacks unchanged")
				testing.expect_value(t, len(res.created), 0)
				batch_result_destroy(&res)
				fault.fail_at = 0
				apply_batch(&s, ops, &res, fa)
				testing.expect(t, res.ok, "retry after a failure succeeds")
			}
			// History transfers allocate nothing.
			if res.ok {
				count := fault.count
				fault.fail_at = 1
				u := undo(&s)
				r := redo(&s)
				fault.fail_at = 0
				testing.expect(t, u.changed && r.changed && fault.count == count, "undo and redo do not allocate")
				testing.expect_value(t, len(s.current.doc.elements), 1)
				testing.expect_value(t, len(s.current.doc.connectors), 1)
			}
			batch_result_destroy(&res)
			doc_destroy(&before)
		}
		session_destroy(&s)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if first_ok {
			clean = true
			break
		}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
	testing.expect(t, failures > 10, "many distinct failure points were exercised")
}

@(test)
query_and_catalog_allocation_fault_sweep :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	bare: Fixture
	fixture_init(&bare, false)
	src: Owned_Doc
	testing.expect(t, doc_new(&src, "doc", "T", context.allocator), "source document")
	defer doc_destroy(&src)
	setup := []Reducer_Op {
		Add_Element{id = "abcdef-one", shape = "rect", x = 0, y = 0},
		Add_Element{id = "abcdef-two", shape = "box", x = 200, y = 0},
		Add_Connector{id = "link", from = Attached_Ep{el = "abcdef-one", port = "r"}, to = Attached_Ep{el = "abcdef-two", port = "l"}},
	}

	clean := false
	for n in 1 ..< 5000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = 0,
		}
		fa := fault_allocator(&fault)
		s: Session
		st := session_init(&s, &src.doc, &fx.catalog, fa)
		testing.expect_value(t, st, Status.Ok)
		res: Batch_Result
		apply_batch(&s, setup, &res, fa)
		testing.expect(t, res.ok, "setup")
		batch_result_destroy(&res)
		before := capture(&s)
		gen := generation(&s)

		fault.fail_at = fault.count + n
		fault.hit = false
		rep: Catalog_Result
		replace_catalog(&s, &bare.catalog, &rep, fa)
		rep_ok := rep.status == .Ok
		if !rep_ok {
			testing.expect_value(t, rep.status, Status.Out_Of_Memory)
			testing.expect(t, generation(&s) == gen && s.catalog == &fx.catalog, "failed replacement keeps the original catalog")
			testing.expect_value(t, len(rep.warnings), 0)
		} else {
			testing.expect_value(t, len(rep.warnings), 1)
			testing.expect_value(t, generation(&s), gen + 1)
		}
		catalog_result_destroy(&rep)

		lookup: Lookup_Result
		resolve_id(&s, "abcdef", &lookup, fa)
		testing.expect(t, lookup.status == .Ambiguous || lookup.status == .Out_Of_Memory, "ambiguous or reported OOM")
		lookup_ok := lookup.status == .Ambiguous
		if lookup_ok {
			testing.expect_value(t, len(lookup.candidates), 2)
		}
		lookup_destroy(&lookup)

		shorts: Short_Ids_Result
		short_ids(&s, &shorts, fa)
		if shorts.ok {
			testing.expect_value(t, len(shorts.pairs), 3)
		} else {
			testing.expect_value(t, len(shorts.pairs), 0)
		}
		shorts_ok := shorts.ok
		short_ids_destroy(&shorts)

		testing.expect(t, doc_equal(&s.current.doc, &before.doc), "queries never change the document")
		doc_destroy(&before)
		session_destroy(&s)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if rep_ok && lookup_ok && shorts_ok && !fault.hit {
			clean = true
			break
		}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
}

@(test)
dg_projection_survives_failed_batches :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	ok := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&ok)
	snap := snapshot(&s)
	ps: dg.Prepared_Scene
	testing.expect_value(t, dg.scene_build(&ps, snap.geo, snap.catalog, "main", context.allocator), dg.Status.Ok)
	defer dg.scene_destroy(&ps)
	// A failed edit must not invalidate the prepared scene: same revision, same generation.
	bad := run(&s, []Reducer_Op{Move_Elements{ids = []string{"missing"}, dx = 1}})
	defer batch_result_destroy(&bad)
	testing.expect(t, !bad.ok, "failure")
	testing.expect(t, snapshot(&s).geo == snap.geo && snapshot(&s).generation == snap.generation, "borrow still valid")
	testing.expect_value(t, len(ps.elements), 1)
}
