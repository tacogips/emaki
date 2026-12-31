#+test
#+build darwin
package recovery

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private)
Draft :: struct {
	text: string,
	generation: u64,
}

@(private)
draft_gen :: proc(user: rawptr) -> u64 {
	return (^Draft)(user).generation
}

@(private)
draft_capture :: proc(user: rawptr, out: ^Snapshot, allocator: runtime.Allocator) -> Capture {
	d := (^Draft)(user)
	text, err := strings.clone(d.text, allocator)
	if err != nil do return .Failed
	out^ = {generation = d.generation, committed = text}
	return .Ready
}

@(test)
keeper_continuous_typing :: proc(t: ^testing.T) {
	for count in ([3]int{1, 3, 5}) {
		root, ok := test_root(t)
		if !ok do return
		defer os.remove_all(root)
		drafts: [5]Draft
		keeper: Keeper
		if !testing.expect_value(t, keeper_open(&keeper, root, "recovery"), Error.None) do return
		defer keeper_close(&keeper)
		keeper.single_capture = true
		variants: [5][201]u64
		for &d in drafts[:count] {
			key := Key{"text", document_random(), true}
			_ = owner_bind(&keeper, {&d, draft_gen, draft_capture}, key, "", {})
		}
		if !testing.expect(t, wait_pending(&keeper, time.tick_now(), 2_000_000_000)) do return
		for now in 1..=200 {
			for &d in drafts[:count] {
				d.generation = u64(now)
				d.text = fmt.tprintf("version %d", now)
			}
			if now % 4 == 0 {
				tick(&keeper, i64(now) * 50_000_000)
				if !testing.expect(t, wait_pending(&keeper, time.tick_now(), 2_000_000_000)) do return
			}
			for i in 0..<count {
				status, e, gen := state(&keeper, i)
				if status == .Kept && e == .None do variants[i][now] = gen
				// Model 500 ms of disk time for up to three owners and 200 ms
				// of the five-owner budget. The worker wait makes completion deterministic.
				disk_ticks := 4 if count == 5 else 10
				visible := variants[i][max(0, now - disk_ticks)]
				testing.expectf(t, u64(now) - visible <= 40,
					"generation %d at tick %d is older than two seconds", visible, now)
			}
		}
		keeper_close(&keeper)
		s: Store
		if !testing.expect_value(t, open(&s, root, "recovery"), Error.None) do return
		defer close(&s)
		found, err := find(&s, "text", nil, count)
		defer found_destroy(&found)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, found.total, count)
	}
}

@(test)
keeper_failed_write_and_committed_save :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	draft: Draft
	keeper: Keeper
	if !testing.expect_value(t, keeper_open(&keeper, root, "recovery"), Error.None) do return
	defer keeper_close(&keeper)
	key := Key{"text", document_random(), true}
	id := owner_bind(&keeper, {&draft, draft_gen, draft_capture}, key, "", {})
	draft = {"aé日\n", 1}
	if !testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None) do return
	keeper.fault = .No_Space
	draft = {"aé日\nx", 2}
	testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.Full)
	status, err := owner_status(&keeper, id)
	testing.expect_value(t, status, Status.Failed)
	testing.expect_value(t, err, Error.Full)
	keeper.fault = .None
	if !testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None) do return

	keeper.fault = .Remove
	owner_discard(&keeper, id)
	testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.Io)
	keeper.fault = .None
	testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None)
	status, err = owner_status(&keeper, id)
	testing.expect_value(t, status, Status.Clean)
	draft = {"third", 3}
	if !testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None) do return
	saved, alloc_err := strings.clone(draft.text)
	if !testing.expect_value(t, alloc_err, nil) do return
	owner_saved(&keeper, id, key, "", {generation = 3, committed = saved})
	testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None)
	keeper_close(&keeper)

	s: Store
	if !testing.expect_value(t, open(&s, root, "recovery"), Error.None) do return
	defer close(&s)
	found, find_err := find(&s, "text", nil, RECORDS_MAX)
	defer found_destroy(&found)
	testing.expect_value(t, find_err, Error.None)
	testing.expect_value(t, found.total, 0)
}

@(test)
keeper_one_mebibyte_main_thread :: proc(t: ^testing.T) {
	root, ok := test_root(t)
	if !ok do return
	defer os.remove_all(root)
	buf, alloc_err := make([]u8, 1024 * 1024)
	if !testing.expect_value(t, alloc_err, nil) do return
	defer delete(buf)
	for &c in buf do c = 'x'
	draft: Draft
	keeper: Keeper
	if !testing.expect_value(t, keeper_open(&keeper, root, "records"), Error.None) do return
	defer keeper_close(&keeper)
	_ = owner_bind(&keeper, {&draft, draft_gen, draft_capture}, {"text", document_random(), true}, "", {})
	if !testing.expect_value(t, flush(&keeper, 2_000_000_000), Error.None) do return
	variations: [50]time.Duration
	for &elapsed, i in variations {
		buf[0] = 'a' + u8(i % 26)
		draft = {string(buf), u64(i + 1)}
		start := time.tick_now()
		tick(&keeper, i64(i) * 1_000_000_000)
		elapsed = time.tick_since(start)
		if !testing.expect(t, wait_pending(&keeper, time.tick_now(), 2_000_000_000)) do return
	}
	for i in 1..<len(variations) {
		for j := i; j > 0 && variations[j] < variations[j - 1]; j -= 1 {
			variations[j], variations[j - 1] = variations[j - 1], variations[j]
		}
	}
	median := (variations[24] + variations[25]) / 2
	fmt.printfln("1 MiB main-thread tick median %.3f ms", time.duration_milliseconds(median))
	testing.expect(t, median <= 2 * time.Millisecond)
}
