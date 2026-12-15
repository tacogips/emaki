// merge_test.odin: merge_catalogs unit tests (order, headers, duplicates, argument checks and
// allocation fault injection with exact rollback). Fixtures are generated from the builtin asset.
#+test
package emaki_diagram_catalog

import "core:mem"
import "core:strings"
import "core:testing"

// A one shape library derived from the second line of the builtin asset.
merge_shape_line :: proc(id: string) -> string {
	asset := BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	line := rest[:second + 1]
	out, _ := strings.replace(line, "flowchart/rect", id, 1, context.temp_allocator)
	return out
}

@(test)
merge_unions_parts_sorted_with_headers_in_part_order :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	builtin: Load_Result
	testing.expect(t, load_builtin(&builtin, a))
	ext: Load_Result
	testing.expect(t, load_jsonl(nil, merge_shape_line("custom/rect"), &ext, a))

	parts := []^Catalog{&builtin.catalog, &ext.catalog}
	out: Load_Result
	err: Merge_Error
	testing.expect(t, merge_catalogs(parts, &out, a, &err))
	testing.expect_value(t, out.status, Load_Status.Ok)
	testing.expect_value(t, out.count, len(builtin.catalog.dg_catalog.shapes) + 1)
	testing.expect_value(t, len(out.catalog.headers), len(builtin.catalog.headers) + len(ext.catalog.headers))
	testing.expect_value(t, len(out.catalog.meta), len(out.catalog.dg_catalog.shapes))
	shapes := out.catalog.dg_catalog.shapes
	for i in 1 ..< len(shapes) {
		testing.expect(t, shapes[i - 1].id < shapes[i].id, "strictly ascending ids")
	}
	_, found := find_index(&out.catalog, "custom/rect")
	testing.expect(t, found)
	_, found = find_index(&out.catalog, "flowchart/rect")
	testing.expect(t, found)

	// Inputs are untouched by the merge and independent of the result.
	load_result_destroy(&builtin)
	load_result_destroy(&ext)
	_, found = find_index(&out.catalog, "custom/rect")
	testing.expect(t, found)
	load_result_destroy(&out)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
merge_rejects_a_repeated_id_across_parts_and_reports_both_ordinals :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	builtin: Load_Result
	testing.expect(t, load_builtin(&builtin, a))
	dup: Load_Result
	testing.expect(t, load_jsonl(nil, merge_shape_line("flowchart/rect"), &dup, a))
	other: Load_Result
	testing.expect(t, load_jsonl(nil, merge_shape_line("custom/other"), &other, a))

	out: Load_Result
	err: Merge_Error
	parts := []^Catalog{&builtin.catalog, &other.catalog, &dup.catalog}
	testing.expect(t, !merge_catalogs(parts, &out, a, &err))
	testing.expect_value(t, out.status, Load_Status.Validation)
	testing.expect_value(t, err.first, 0)
	testing.expect_value(t, err.second, 2)
	testing.expect_value(t, err.id, "flowchart/rect")
	testing.expect_value(t, len(out.catalog.dg_catalog.shapes), 0) // nothing partial is published
	testing.expect_value(t, out.count, 0)

	load_result_destroy(&builtin)
	load_result_destroy(&dup)
	load_result_destroy(&other)
	load_result_destroy(&out)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
merge_checks_its_arguments :: proc(t: ^testing.T) {
	out: Load_Result
	err: Merge_Error
	testing.expect(t, !merge_catalogs(nil, &out, context.allocator, &err))
	testing.expect_value(t, out.status, Load_Status.Capacity)

	empty: Catalog
	one := []^Catalog{&empty, nil}
	testing.expect(t, !merge_catalogs(one, &out, context.allocator, &err))
	testing.expect_value(t, out.status, Load_Status.Invalid_Argument)

	many: [MAX_MERGE_PARTS + 1]^Catalog
	for i in 0 ..< len(many) {
		many[i] = &empty
	}
	testing.expect(t, !merge_catalogs(many[:], &out, context.allocator, &err))
	testing.expect_value(t, out.status, Load_Status.Capacity)

	// Empty parts merge to an empty catalog.
	two := []^Catalog{&empty, &empty}
	testing.expect(t, merge_catalogs(two, &out, context.allocator, &err))
	testing.expect_value(t, out.count, 0)
	load_result_destroy(&out)

	// A hand built catalog whose metadata is misaligned with its shapes is refused, not indexed.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	built: Load_Result
	testing.expect(t, load_builtin(&built, a))
	saved := built.catalog.meta
	built.catalog.meta = saved[:len(saved) - 1]
	bad := []^Catalog{&built.catalog}
	testing.expect(t, !merge_catalogs(bad, &out, a, &err))
	testing.expect_value(t, out.status, Load_Status.Invalid_Argument)
	built.catalog.meta = saved
	load_result_destroy(&built)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
merge_allocation_failure_at_every_point_rolls_back_completely :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	builtin: Load_Result
	testing.expect(t, load_builtin(&builtin, a))
	ext: Load_Result
	testing.expect(t, load_jsonl(nil, merge_shape_line("custom/rect"), &ext, a))
	baseline := len(track.allocation_map)

	completed := false
	for n in 1 ..= 4096 {
		f := Fault {
			backing = a,
			fail_at = n,
		}
		fa := mem.Allocator {
			procedure = fault_proc,
			data      = &f,
		}
		out: Load_Result
		err: Merge_Error
		parts := []^Catalog{&builtin.catalog, &ext.catalog}
		ok := merge_catalogs(parts, &out, fa, &err)
		if !f.hit {
			testing.expect(t, ok, "a run without an injected failure succeeds")
			load_result_destroy(&out)
			completed = true
			break
		}
		testing.expect(t, !ok)
		testing.expect_value(t, out.status, Load_Status.Allocation)
		testing.expect_value(t, len(out.catalog.dg_catalog.shapes), 0)
		testing.expect_value(t, len(track.allocation_map), baseline) // nothing leaked
	}
	testing.expect(t, completed, "the sweep reached a run without an injected failure")
	load_result_destroy(&builtin)
	load_result_destroy(&ext)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
