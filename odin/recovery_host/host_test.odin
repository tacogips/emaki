#+test
#+build darwin
package recovery_host

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../recovery"

@(private)
Decision :: struct {
	guard: ^Guard, // lifetime: the test owns it through the last question
	answer: Answer,
	count: int,
}

@(private)
test_choose :: proc(user: rawptr, q: Question, f: Facts) -> Answer {
	d := (^Decision)(user)
	d.count += 1
	if q != .Not_Kept || f.reason != .Full do return .Keep_Editing
	if d.answer == .Try_Again do d.guard.keeper.fault = .None
	return d.answer
}

@(test)
close_answers_with_failed_store :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	for answer in ([3]Answer{.Keep_Editing, .Close_Anyway, .Try_Again}) {
		dir, err := os.make_directory_temp(root, "answers-XXXXXX", context.temp_allocator)
		if !testing.expect_value(t, err, nil) do return
		defer os.remove_all(dir)
		guard: Guard
		decision := Decision{guard = &guard, answer = answer}
		guard_open(&guard, {base = dir, below = "records", ask = test_choose, user = &decision})
		defer guard_close(&guard)
		gen: u64
		id := recovery.owner_bind(&guard.keeper, {
			&gen,
			proc(user: rawptr) -> u64 {return (^u64)(user)^},
			proc(user: rawptr, out: ^recovery.Snapshot, a: runtime.Allocator) -> recovery.Capture {
				s, ok := text_snapshot("private body", "", 0, 0, (^u64)(user)^, a)
				if !ok do return .Failed
				out^ = s
				return .Ready
			},
		}, {KIND_TEXT, recovery.document_random(), true}, "", {})
		if !testing.expect(t, id != 0) do return
		gen = 1
		guard.keeper.fault = .No_Space
		testing.expect_value(t, may_close(&guard), answer != .Keep_Editing)
		testing.expect_value(t, decision.count, 1)
		message, _ := note(&guard)
		testing.expect(t, !strings.contains(message, "private body") && !strings.contains(message, dir))
		if answer == .Try_Again {
			status, _ := recovery.owner_status(&guard.keeper, id)
			testing.expect_value(t, status, recovery.Status.Kept)
		}
	}
}

@(test)
offers_three_untitled_copies_once :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	dir, err := os.make_directory_temp(root, "untitled-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	defer os.remove_all(dir)
	seed: recovery.Store
	if !testing.expect_value(t, recovery.open(&seed, dir, "records"), recovery.Error.None) do return
	defer recovery.close(&seed)
	for body in ([3]string{"first", "second", "newest"}) {
		if body == "newest" do time.sleep(1100 * time.Millisecond)
		ref: recovery.Ref
		key := recovery.Key{KIND_TEXT, recovery.document_random(), true}
		if !testing.expect_value(t, recovery.keep(&seed, key, {committed = body}, &ref), recovery.Error.None) do return
	}
	recovery.close(&seed)
	Observation :: struct {
		count, asks: int,
		question: Question,
	}
	observed: Observation
	guard: Guard
	// lifetime: observed remains in scope until the deferred guard close.
	guard_open(&guard, {base = dir, below = "records", user = &observed,
		ask = proc(user: rawptr, q: Question, f: Facts) -> Answer {
			observed := (^Observation)(user)
			observed.asks += 1
			observed.count, observed.question = f.count, q
			return .Restore
		},
	})
	defer guard_close(&guard)
	row, restore := pick(&guard, KIND_TEXT, nil, "", true)
	defer recovery.record_destroy(&row)
	testing.expect(t, restore)
	testing.expect_value(t, observed.question, Question.Untitled)
	testing.expect_value(t, observed.asks, 1)
	testing.expect_value(t, observed.count, 3)
	testing.expect_value(t, row.committed, "newest")
	found, result := recovery.offer(&guard.keeper, KIND_TEXT, nil, 3)
	defer recovery.found_destroy(&found)
	testing.expect_value(t, result, recovery.Error.None)
	testing.expect(t, found.total == 3, "Restore leaves every copy in place")
}
