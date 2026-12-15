// fault_test.odin: allocation fault injection (convention of ../diagram_edit/fault_test.odin).
// A failing allocator wraps a tracking allocator. For each N the N-th allocation or resize and
// every later request fails; the sweep ends at the first run that injects nothing. After every
// failure the live base, its borrows and the tracked allocation count must be unchanged and the
// result must hold no partial data.
#+test
package emaki_diagram_catalog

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

// Sweeps load_jsonl. `want` is Ok for texts that load, otherwise the status of the genuine
// failure (reported when no fault fires). Returns the number of injected failures.
sweep_load :: proc(
	t: ^testing.T,
	base: ^Catalog,
	text: string,
	track: ^mem.Tracking_Allocator,
	want: Load_Status,
	loc := #caller_location,
) -> int {
	before := len(track.allocation_map)
	base_len := catalog_len(base)
	base_rect := get(base, "flowchart/rect")
	base_size: [2]f64
	if base_rect != nil {base_size = base_rect.default_size}
	failures := 0
	for n := 1; n < 200000; n += 1 {
		f := Fault {
			backing = mem.tracking_allocator(track),
			fail_at = n,
		}
		res: Load_Result
		ok := load_jsonl(base, text, &res, fault_allocator(&f))
		if !f.hit {
			testing.expect_value(t, ok, want == .Ok, loc)
			testing.expect_value(t, res.status, want, loc)
			load_result_destroy(&res)
			testing.expect_value(t, len(track.allocation_map), before, loc)
			return failures
		}
		failures += 1
		testing.expect(t, !ok, "a fault must fail the load", loc = loc)
		// Either the injected allocation failure or a genuine error reached first.
		testing.expect(t, res.status == .Allocation || res.status == want, "status after fault", loc = loc)
		testing.expect_value(t, res.count, 0, loc)
		testing.expect_value(t, len(res.catalog.dg_catalog.shapes), 0, loc)
		testing.expect_value(t, len(res.catalog.meta), 0, loc)
		testing.expect_value(t, len(res.catalog.headers), 0, loc)
		testing.expect(t, len(res.error.message) > 0, "diagnostic present", loc = loc)
		load_result_destroy(&res)
		load_result_destroy(&res) // repeated cleanup
		testing.expect_value(t, len(track.allocation_map), before, loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc)
		// The live base and its borrows are unchanged.
		testing.expect_value(t, catalog_len(base), base_len, loc)
		if base_rect != nil {
			testing.expect(t, get(base, "flowchart/rect") == base_rect, "borrow stable", loc = loc)
			testing.expect_value(t, base_rect.default_size, base_size, loc)
		}
	}
	testing.expect(t, false, "sweep did not terminate", loc = loc)
	return failures
}

@(test)
fault_sweep_builtin :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	failures := sweep_load(t, nil, BUILTIN_FLOWCHART_JSONL, &track, .Ok)
	testing.expect(t, failures > 3, "the sweep exercised several allocation sites")
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
fault_sweep_override_over_live_base :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	base: Load_Result
	testing.expect(t, load_builtin(&base, mem.tracking_allocator(&track)), "base")
	user := lines3(
		`{"k":"lib","v":1,"namespace":"flowchart","name":"Override"}`,
		`{"k":"shape","v":1,"id":"flowchart/rect","name":"R","defaultSize":[5,6],"ports":[{"id":"a","x":1,"y":2,"extra":{"z":[1,2]}}],"styleDefaults":{"fill":"x","dash":[1,2]},"extraTop":"v","pathLst":[{"cmds":[{"op":"moveTo","x":1,"y":"w"}]}]}`,
		shape_with("my/new", "New", "7,8", `,"category":"mine"`),
	)
	failures := sweep_load(t, &base.catalog, user, &track, .Ok)
	testing.expect(t, failures > 3, "several allocation sites")
	load_result_destroy(&base)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
fault_sweep_late_diagnostic :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	base: Load_Result
	testing.expect(t, load_builtin(&base, mem.tracking_allocator(&track)), "base")
	// A valid override, then a row that fails validation with a long, allocated message.
	bad := lines2(
		shape_with("flowchart/rect", "R", "5,6", ""),
		shape_row(`,"gdLst":[{"name":"x","op":"val","args":["a-forward-reference-with-a-long-name"]}]`),
	)
	failures := sweep_load(t, &base.catalog, bad, &track, .Validation)
	testing.expect(t, failures > 3, "several allocation sites")
	// Retry after the sweep: the genuine diagnostic is exact and survives input destruction.
	res: Load_Result
	testing.expect(t, !load_jsonl(&base.catalog, bad, &res, mem.tracking_allocator(&track)), "retry fails")
	testing.expect_value(t, res.error.line, 2)
	testing.expect_value(t, res.error.field, "gdLst")
	testing.expect_value(t, res.error.message, "unknown or forward guide reference a-forward-reference-with-a-long-name")
	load_result_destroy(&res)
	// And a later good load still succeeds.
	testing.expect(t, load_jsonl(&base.catalog, shape_with("ok/x", "X", "1,1", ""), &res, mem.tracking_allocator(&track)), "retry succeeds")
	testing.expect_value(t, catalog_len(&res.catalog), 12)
	load_result_destroy(&res)
	load_result_destroy(&base)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
fault_sweep_syntax_error_diagnostics :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	failures := sweep_load(t, nil, `{"k":"lib","v":1,"namespace":"n"}` + "\n" + `{"k":"x"`, &track, .Syntax)
	testing.expect(t, failures >= 1, "diagnostic allocation is reachable")
}

@(test)
fault_sweep_evaluation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	res: Load_Result
	testing.expect(t, load_builtin(&res, mem.tracking_allocator(&track)), "builtin")
	before := len(track.allocation_map)
	for i in 0 ..< catalog_len(&res.catalog) {
		def := &res.catalog.dg_catalog.shapes[i]
		el := dg.Element {
			shape = def.id,
			x     = 3,
			y     = 4,
			w     = def.default_size[0],
			h     = def.default_size[1],
			rot   = 12.5,
		}
		for n := 1; n < 100000; n += 1 {
			f := Fault {
				backing = mem.tracking_allocator(&track),
				fail_at = n,
			}
			fa := fault_allocator(&f)
			es: dg.Eval_Scratch
			dg.eval_scratch_init(&es, fa)
			ev: dg.Evaluated_Shape
			st := dg.evaluate_shape(def, &el, &es, &ev, fa, .Full)
			if st == .Ok {
				dg.evaluated_shape_destroy(&ev)
			}
			dg.eval_scratch_destroy(&es)
			testing.expect_value(t, len(track.allocation_map), before)
			if !f.hit {
				testing.expect_value(t, st, dg.Status.Ok)
				break
			}
		}
	}
	testing.expect_value(t, len(track.bad_free_array), 0)
	load_result_destroy(&res)
	testing.expect_value(t, len(track.allocation_map), 0)
}
