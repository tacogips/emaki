#+test
#+build darwin
package terminal_process

// The argument vector of the Darwin spawn under allocation failure, with a launch double: no
// process is started.

import "base:runtime"
import "core:testing"

@(private = "file")
Spawn_Allocs :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	allocs:  int,
	live:    int,
}

@(private = "file")
spawn_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Spawn_Allocs)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.allocs += 1
		if s.allocs == s.fail_at {
			return nil, .Out_Of_Memory
		}
		if old_memory == nil {
			s.live += 1
		}
	case .Free:
		if old_memory != nil {
			s.live -= 1
		}
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
Launched :: struct {
	count: int,
	argc:  int,
	text:  [256]u8,
	len:   int,
}

@(private = "file")
launched: Launched

// Records the vector up to its terminator. A test binary launches one spawn at a time here.
@(private = "file")
launch_double :: proc "c" (pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32 {
	launched.count += 1
	launched.argc, launched.len = 0, 0
	for i := 0; argv[i] != nil && i < 16; i += 1 {
		b := cast([^]u8)argv[i]
		for j := 0; b[j] != 0 && launched.len < len(launched.text) - 1; j += 1 {
			launched.text[launched.len] = b[j]
			launched.len += 1
		}
		launched.text[launched.len] = '|'
		launched.len += 1
		launched.argc += 1
	}
	pid^ = 4242
	return 0
}

@(test)
spawn_rejects_every_argument_allocation_failure_before_launch :: proc(t: ^testing.T) {
	stats: Stats
	state := Darwin_State{wake_r = -1, wake_w = -1, stats = &stats}
	spec := Spec{path = "/bin/echo", argv = {"echo", "first", "", "last"}, cwd = "/", env = .Sanitized}
	launched = {}
	// path, cwd, the vector and one clone per argument.
	total := 3 + len(spec.argv)
	for fail_at in 1 ..= total {
		allocs := Spawn_Allocs{backing = context.allocator, fail_at = fail_at}
		_, err := darwin_spawn_with(&state, &spec, {spawn_alloc_proc, &allocs}, launch_double)
		testing.expectf(t, err == .Setup, "allocation %d: %v", fail_at, err)
		testing.expectf(t, allocs.live == 0, "allocation %d leaves %d blocks", fail_at, allocs.live)
		testing.expectf(t, stats.fds_opened == stats.fds_closed, "allocation %d leaks a descriptor", fail_at)
	}
	testing.expect_value(t, launched.count, 0)

	allocs := Spawn_Allocs{backing = context.allocator}
	child, err := darwin_spawn_with(&state, &spec, {spawn_alloc_proc, &allocs}, launch_double)
	testing.expect_value(t, err, Op_Error.None)
	testing.expect_value(t, allocs.allocs, total)
	testing.expect_value(t, allocs.live, 0)
	testing.expect_value(t, launched.count, 1)
	testing.expect_value(t, launched.argc, len(spec.argv))
	testing.expect_value(t, string(launched.text[:launched.len]), "echo|first||last|")
	testing.expect_value(t, child.pid, 4242)
	// The parent kept only the two read ends.
	testing.expect_value(t, stats.fds_opened - stats.fds_closed, u64(2))
	c_close(child.out_fd)
	c_close(child.err_fd)
}
