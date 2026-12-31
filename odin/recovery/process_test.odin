#+test
#+build darwin
package recovery

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

RACE_REPEATS :: 200

@(test)
store_process_race :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	key := Key{"text", digest("same synthetic document"), false}
	if mode == "seed" {
		for i in 0..<RACE_REPEATS {
			s: Store
			if !testing.expect_value(t, open(&s, root, fmt.tprintf("round-%d", i)), Error.None) do return
			defer close(&s)
			ref: Ref
			if !testing.expect_value(t, keep(&s, key, {committed = "seed"}, &ref), Error.None) do return
		}
		return
	}
	writer := mode == "writer-a" || mode == "writer-b"
	if !testing.expect(t, writer) do return
	for i in 0..<RACE_REPEATS {
		s: Store
		if !testing.expect_value(t, open(&s, root, fmt.tprintf("round-%d", i)), Error.None) do return
		defer close(&s)
		found, err := find(&s, "text", key.document, 1)
		defer found_destroy(&found)
		if !testing.expect(t, err == .None && len(found.records) == 1 && found.records[0].committed == "seed") do return
		ref := found.records[0].ref
		tag := "a" if mode == "writer-a" else "b"
		peer := "b" if tag == "a" else "a"
		marker := fmt.tprintf("%s/round-%d/%s.ready", root, i, tag)
		other := fmt.tprintf("%s/round-%d/%s.ready", root, i, peer)
		if !testing.expect_value(t, os.write_entire_file(marker, ""), nil) do return
		start := time.tick_now()
		for !os.exists(other) && time.tick_since(start) < 15 * time.Second do time.sleep(time.Millisecond)
		if !testing.expect(t, os.exists(other), "other writer did not reach the comparison barrier") do return
		testing.expect_value(t, keep(&s, key, {committed = tag}, &ref), Error.None)
	}
}

@(test)
store_live_offer_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	s: Store
	if !testing.expect_value(t, open(&s, root, "records"), Error.None) do return
	defer close(&s)
	found, err := find(&s, "text", nil, 1)
	defer found_destroy(&found)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, found.total, 1 if strings.has_prefix(mode, "ended") else 0)
	if found.total == 1 do testing.expect_value(t, found.records[0].committed, "aé日\n")
}
