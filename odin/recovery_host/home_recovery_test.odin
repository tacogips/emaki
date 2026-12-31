#+test
#+build darwin
package recovery_host

import "core:os"
import "core:testing"
import "../recovery"

@(test)
user_folder_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	buf: [4096]u8
	config, resolved := user_config(buf[:])
	valid := mode != "missing" && mode != "relative"
	if !testing.expect_value(t, resolved, valid) do return
	store: recovery.Store
	result := recovery.open(&store, config.base, config.below)
	defer recovery.close(&store)
	if mode == "new" || mode == "linked-home" {
		if !testing.expect_value(t, result, recovery.Error.None) do return
		ref: recovery.Ref
		key := recovery.Key{KIND_TEXT, recovery.document_random(), true}
		testing.expect_value(t, recovery.keep(&store, key, {committed = "private", generation = 1}, &ref), recovery.Error.None)
	} else {
		testing.expect_value(t, result, recovery.Error.Unsafe if valid else recovery.Error.Root)
	}
}
