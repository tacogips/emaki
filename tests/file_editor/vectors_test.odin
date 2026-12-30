#+test
#+build darwin
package file_editor_tests

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import fx "fixture"

BYTE_CODES := [4]string{"", "a", "ab", "b"}

read_abs :: proc(path: string) -> (data: string, ok: bool) {
	buf: [2048]u8
	if len(path) >= len(buf) {
		return "", false
	}
	copy(buf[:], path)
	fd := fx.c_open(cstring(&buf[0]), fx.O_RDONLY)
	if fd < 0 {
		return "", false
	}
	defer fx.c_close(fd)
	out := make([dynamic]u8, 0, 4096, context.temp_allocator)
	chunk: [4096]u8
	for {
		n := fx.c_read(fd, &chunk[0], len(chunk))
		if n < 0 {
			return "", false
		}
		if n == 0 {
			break
		}
		append(&out, ..chunk[:int(n)])
	}
	return string(out[:]), true
}

// No_Storage: a saved copy was refused, so nothing was compared.
Finish_Result :: enum {
	Mismatch,
	Match,
	No_Storage,
}

// One real finish_save for a `finish` vector: result dest blocked edited, then the Lean outcome
// pending blocked base live path.
finish_case_matches :: proc(t: ^testing.T, v: []int, copies := context.temp_allocator) -> Finish_Result {
	result, dest, blocked, edited := v[0], v[1], v[2] == 1, v[3] == 1
	w: World
	if !world_begin(t, &w) {return .Mismatch}
	defer world_end(&w)
	if !fx.put(w.root, "a.txt", "base\n") {return .Mismatch}
	if !start(t, &w, {"bin", "a.txt"}) {return .Mismatch}
	faults := fe.session_faults(&w.s)
	if blocked {
		append_text(t, &w, "first\n")
		faults.fail_verify = true
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
		faults.fail_verify = false
	}
	append_text(t, &w, "snapshot\n")
	e := fe.session_engine(&w.s)
	before, before_err := strings.clone(ed.engine_clean_baseline(e), copies)
	if before_err != nil {return .No_Storage}
	snapshot, snapshot_err := strings.clone(text_of(&w), copies)
	if snapshot_err != nil {return .No_Storage}
	kind := fe.Save_Kind.Save
	if dest != 0 {
		kind = .Save_As
		w.f.save_pick = fx.pick(path_of(&w, "a.txt" if dest == 1 else "other.txt"))
	}
	ticket, begun := fe.begin_save(&w.s, kind)
	if !testing.expect_value(t, begun.kind, fe.Outcome_Kind.Pending) {return .Mismatch}
	if edited {append_text(t, &w, "newer\n")}
	live, live_err := strings.clone(text_of(&w), copies)
	if live_err != nil {return .No_Storage}
	want := fe.Error.None
	switch result {
	case 0:
		ticket.gen += 1
		want = .Stale
	case 1:
		faults.fail_rename = true
		want = .Write
	case 2:
		faults.fail_verify = true
		want = .Post_Publish
	}
	out := fe.finish_save(&w.s, ticket)
	rel, _ := fe.session_path(&w.s)
	e = fe.session_engine(&w.s)
	ok := out.err == want
	ok &&= fe.session_pending(&w.s) == (v[4] == 1)
	ok &&= fe.session_save_blocked(&w.s) == (v[5] == 1)
	ok &&= ed.engine_clean_baseline(e) == (snapshot if v[6] == 1 else before)
	ok &&= text_of(&w) == (live if v[7] == 2 else snapshot) && (v[7] == 2) == edited
	ok &&= rel == ("other.txt" if v[8] == 2 else "a.txt")
	return .Match if ok else .Mismatch
}

// Lean's Oracle.lean prints one line per vector from the audited definitions. Production
// decisions must agree with every line. FILE_EDITOR_VECTORS names the output file.
@(test)
lean_vectors_match_production_decisions :: proc(t: ^testing.T) {
	env := fx.c_getenv("FILE_EDITOR_VECTORS")
	if !testing.expect(t, env != nil, "FILE_EDITOR_VECTORS is not set; run the file-editor gate") {return}
	text, ok := read_abs(string(env))
	if !testing.expect(t, ok, "cannot read the vector file") {return}
	discard, auth, ticket, dirty, finishes := 0, 0, 0, 0, 0
	for line in strings.split_lines(text, context.temp_allocator) {
		if len(line) == 0 {
			continue
		}
		f := strings.fields(line, context.temp_allocator)
		nums := make([]int, len(f) - 1, context.temp_allocator)
		for i in 1 ..< len(f) {
			v, parsed := strconv.parse_int(f[i])
			if !testing.expectf(t, parsed, "bad vector %q", line) {return}
			nums[i - 1] = v
		}
		matched := false
		switch f[0] {
		case "discard":
			matched = len(nums) == 4 && fe.discard_permitted(nums[0] == 1, nums[1] == 1, fe.Choice(nums[2])) == (nums[3] == 1)
			discard += 1
		case "auth":
			matched =
				len(nums) == 5 &&
				fe.write_authorized(nums[0] == 1, fe.Op(nums[1]), fe.Op(nums[2]), nums[3] == 1) == (nums[4] == 1)
			auth += 1
		case "ticket":
			matched =
				len(nums) == 7 &&
				fe.ticket_valid(nums[0] == 1, u64(nums[1]), u64(nums[2]), u64(nums[3]), u64(nums[4]), nums[5] == 1) ==
					(nums[6] == 1)
			ticket += 1
		case "dirty":
			matched = len(nums) == 3 && fe.is_dirty(BYTE_CODES[nums[0]], BYTE_CODES[nums[1]]) == (nums[2] == 1)
			dirty += 1
		case "finish":
			matched = len(nums) == 9 && finish_case_matches(t, nums) == .Match
			finishes += 1
		}
		testing.expectf(t, matched, "vector mismatch: %s", line)
	}
	testing.expect(t, discard == 12 && auth == 64 && ticket == 96 && dirty == 16 && finishes == 32, "vector families are incomplete")
	fmt.printfln("file_editor vectors: compared discard=%d auth=%d ticket=%d dirty=%d finish=%d", discard, auth, ticket, dirty, finishes)
}

// Refuses the allocation after `left` granted ones.
Refuser :: struct {
	backing:       runtime.Allocator,
	left, refused: int,
}

refuser_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	r := (^Refuser)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if r.left == 0 {
			r.refused += 1
			return nil, .Out_Of_Memory
		}
		r.left -= 1
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
}

// A saved Save: nothing pending, the snapshot is the new baseline and the path stays.
@(test)
refused_save_copies_fail_the_vector :: proc(t: ^testing.T) {
	vector := [9]int{3, 0, 0, 0, 0, 0, 1, 1, 1}
	for n in 0 ..< 3 {
		// lifetime: refuser outlives the one call that borrows it.
		refuser := Refuser{context.temp_allocator, n, 0}
		got := finish_case_matches(t, vector[:], {refuser_proc, &refuser})
		testing.expectf(t, got == .No_Storage && refuser.refused == 1, "copy %d: %v after %d refusals", n, got, refuser.refused)
		testing.expect_value(t, finish_case_matches(t, vector[:]), Finish_Result.Match)
	}
}

// Literal expectations written from the design, not from the code or from Lean.
@(test)
pure_decisions_have_literal_expectations :: proc(t: ^testing.T) {
	testing.expect(t, fe.discard_permitted(false, false, .Decline))
	testing.expect(t, !fe.discard_permitted(true, false, .Decline))
	testing.expect(t, !fe.discard_permitted(true, false, .Failed))
	testing.expect(t, fe.discard_permitted(true, false, .Accept))
	testing.expect(t, fe.discard_permitted(true, true, .Decline))
	testing.expect(t, fe.write_authorized(true, .Save, .Save, true))
	testing.expect(t, !fe.write_authorized(true, .Open, .Save, true))
	testing.expect(t, !fe.write_authorized(true, .Save_As_Existing, .Save_As_Create, true))
	testing.expect(t, !fe.write_authorized(true, .Save, .Save, false))
	testing.expect(t, !fe.write_authorized(false, .Save, .Save, true))
	testing.expect(t, fe.ticket_valid(true, 1, 2, 1, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 1, 3, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 2, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 0, 2, 0, 2, true))
	testing.expect(t, !fe.ticket_valid(false, 1, 2, 1, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 1, 2, false))
	testing.expect(t, !fe.is_dirty("", ""))
	testing.expect(t, fe.is_dirty("a", "ab"))
}
