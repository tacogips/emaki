#+test
#+build darwin
package typeset

import "core:testing"
import spawn_attrs "../../vendor/gekko/spawn_attrs"

@(private = "file")
Fault :: enum {None, Init, Borrow, Launch, Destroy}

@(private = "file", thread_local)
fault: Fault
@(private = "file", thread_local)
inits, borrows, launches, destroys: int

@(private = "file")
init_double :: proc(attrs: ^spawn_attrs.Attrs, config: spawn_attrs.Config) -> spawn_attrs.Error {
	inits += 1
	if fault == .Init {return {status = .Native, operation = .Init, code = 12}}
	return spawn_attrs.attrs_init(attrs, config)
}

@(private = "file")
borrow_double :: proc(attrs: ^spawn_attrs.Attrs) -> (^rawptr, spawn_attrs.Error) {
	borrows += 1
	if fault == .Borrow {return nil, {status = .Not_Initialized}}
	return spawn_attrs.attrs_borrow(attrs)
}

@(private = "file")
destroy_double :: proc(attrs: ^spawn_attrs.Attrs) -> spawn_attrs.Error {
	destroys += 1
	err := spawn_attrs.attrs_destroy(attrs)
	if fault == .Destroy {return {status = .Native, operation = .Destroy, code = 22}}
	return err
}

// Stands in for waitpid on the made-up PID: it has already exited with status zero.
@(private = "file")
wait_double :: proc(data: rawptr, pid: i32, status: ^i32, options: i32) -> (rc: i32, errno: i32) {
	(^int)(data)^ += 1
	status^ = 0
	return pid, 0
}

// Starts nothing: records the call and hands out a made-up PID.
@(private = "file")
launch_probe :: proc "c" (pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32 {
	launches += 1
	if fault == .Launch || attr == nil || attr^ == nil {return 2}
	pid^ = 4242
	return 0
}

@(test)
spawn_attribute_failures_never_launch_and_keep_a_live_pid :: proc(t: ^testing.T) {
	seam := Spawn_Seam{init_double, borrow_double, destroy_double, launch_probe}
	Want :: struct {fault: Fault, borrows, launches, destroys: int, ok: bool}
	before := stats_snapshot()
	for w in ([?]Want{
		{.None, 1, 1, 1, true},
		{.Init, 0, 0, 0, false}, // no launch and nothing to clean up
		{.Borrow, 1, 0, 1, false},
		{.Launch, 1, 1, 1, false},
		{.Destroy, 1, 1, 1, true}, // the spawned PID survives a failed cleanup
	}) {
		fault, inits, borrows, launches, destroys = w.fault, 0, 0, 0, 0
		child, ok := proc_spawn_with(seam, "/bin/echo", {"/bin/echo"}, {}, "/", context.allocator)
		testing.expectf(t, ok == w.ok, "%v: ok %v", w.fault, ok)
		testing.expectf(t, child.owned == w.ok && child.pid == (4242 if w.ok else 0), "%v: pid %d", w.fault, child.pid)
		testing.expectf(t, inits == 1 && borrows == w.borrows && launches == w.launches && destroys == w.destroys,
			"%v: init %d borrow %d launch %d destroy %d", w.fault, inits, borrows, launches, destroys)
		if child.owned { // reap the made-up PID through the double, never natively
			waits := 0
			child.wait, child.wait_data = wait_double, &waits
			state, code := proc_poll(&child)
			testing.expectf(t, state == .Exited && code == 0 && child.reaped && !child.owned && waits == 1,
				"%v: %v code %d, waits %d", w.fault, state, code, waits)
			_, _ = proc_poll(&child)
			testing.expectf(t, waits == 1, "%v: a reaped child was waited for again", w.fault)
		}
	}
	// The two made-up PIDs (success and destroy failure) must not stay in the process counters.
	now := stats_snapshot()
	testing.expectf(t, now.launches - before.launches == 2 && now.reaped - before.reaped == 2,
		"launched %d reaped %d", now.launches - before.launches, now.reaped - before.reaped)
	testing.expect(t, stats_balanced(now), "child, descriptor or directory leaked")
}
