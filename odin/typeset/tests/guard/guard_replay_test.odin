#+test
package typeset

import "core:encoding/json"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

Guard_Replay :: struct {
	items: [2]Stop,
	count: int,
	key: u8,
	ms: u64,
	admitted: bool,
	stops: [3]u64, // ghost count used by the model's rerun bound
}

guard_number :: proc(v: json.Value) -> (number: u64, ok: bool) {
	#partial switch x in v {
	case json.Integer:
		if x < 0 do return 0, false
		return u64(x), true
	case json.Object:
		s := x["#bigint"].(json.String) or_return
		return strconv.parse_u64(s, 10)
	}
	return 0, false
}

// Apply only the trace's action fields. The model's FOREVER is finite because its
// request domain ends at 10,000. The native table uses the largest u64.
guard_apply :: proc(r: ^Guard_Replay, row: json.Object, first: bool) -> bool {
	op := row["op"].(json.String) or_return
	key := guard_number(row["akey"]) or_return
	ms := guard_number(row["aallowed"]) or_return
	asked := row["aasked"].(json.Boolean) or_return
	if first do return op == "init" && key == 0 && ms == 0 && !asked
	if key < 1 || key > 3 || ms == 0 || ms > DEFAULT_DEADLINE_MS do return false
	item := Stop{}
	item.key[0] = u8(key)
	switch op {
	case "request":
		if r.key != 0 do return false
		if asked do r.count = stops_record(r.items[:], r.count, item)
		r.admitted, _ = stops_admit(r.items[:r.count], item.key, ms, bool(asked))
		if r.admitted do r.key, r.ms = u8(key), ms
	case "done", "cancelled", "failed", "limit", "stopped":
		if r.key != u8(key) || r.ms != ms || asked do return false
		if op == "stopped" do item.allowed = ms
		if op == "limit" do item.allowed = FOREVER
		if item.allowed != 0 {
			known := false
			for previous in r.items[:r.count] do known ||= previous.key == item.key
			r.stops[key-1] = (r.stops[key-1] if known else 0) + 1
		}
		if op != "cancelled" && op != "failed" {
			r.count = stops_record(r.items[:], r.count, item)
		}
		r.key, r.ms = 0, 0
	case:
		return false
	}
	return true
}

guard_compare :: proc(r: ^Guard_Replay, row: json.Object) -> bool {
	running := guard_number(row["running"]) or_return
	allowed := guard_number(row["allowed"]) or_return
	admitted := row["admitted"].(json.Boolean) or_return
	entries := row["entries"].(json.Array) or_return
	if running != u64(r.key) || allowed != r.ms || bool(admitted) != r.admitted || len(entries) != r.count {
		return false
	}
	counts := row["stops"].(json.Object) or_return
	pairs := counts["#map"].(json.Array) or_return
	if len(pairs) != len(r.stops) do return false
	seen: [len(r.stops)]bool
	for value in pairs {
		pair := value.(json.Array) or_return
		if len(pair) != 2 do return false
		key := guard_number(pair[0]) or_return
		n := guard_number(pair[1]) or_return
		if key < 1 || key > u64(len(r.stops)) || seen[key-1] || r.stops[key-1] != n do return false
		seen[key-1] = true
	}
	for item, i in r.items[:r.count] {
		entry := entries[i].(json.Object) or_return
		key := guard_number(entry["key"]) or_return
		ms := guard_number(entry["allowed"]) or_return
		if key != u64(item.key[0]) || ms != (u64(4294967295) if item.allowed == FOREVER else item.allowed) {
			return false
		}
	}
	return true
}

@(test)
typeset_guard_replay :: proc(t: ^testing.T) {
	list, err := os.read_entire_file_from_path(GUARD_TRACE_LIST, context.allocator)
	if !testing.expect(t, err == nil) do return
	defer delete(list)
	paths := string(list)
	seen := 0
	for path in strings.split_lines_iterator(&paths) {
		if len(path) == 0 do continue
		data, io_err := os.read_entire_file_from_path(path, context.allocator)
		if !testing.expectf(t, io_err == nil, "%s is readable", path) do continue
		defer delete(data)
		defer free_all(context.temp_allocator)
		root, jerr := json.parse(data, json.Specification.JSON, true, context.temp_allocator)
		top, ok := root.(json.Object)
		if !testing.expectf(t, jerr == .None && ok, "%s is JSON", path) do continue
		states, states_ok := top["states"].(json.Array)
		if !testing.expectf(t, states_ok && len(states) > 0, "%s has states", path) do continue
		replay: Guard_Replay
		for value, i in states {
			row, row_ok := value.(json.Object)
			if !testing.expectf(t, row_ok && guard_apply(&replay, row, i == 0) && guard_compare(&replay, row),
				"guard mismatch %s step %d", path, i) {
				break
			}
			seen += 1
		}
	}
	testing.expect_value(t, seen, GUARD_STATES)
}
