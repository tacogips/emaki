#+test
#+build darwin
package ffmpeg_source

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

// Starts nothing: records the call and hands out a made-up PID.
@(private = "file")
launch_probe :: proc "c" (pid: ^i32, path: cstring, fa: ^rawptr, attr: ^rawptr, argv: [^]cstring, envp: [^]cstring) -> i32 {
	launches += 1
	if fault == .Launch || attr == nil || attr^ == nil {return 2}
	pid^ = 4243
	return 0
}

@(test)
test_spawn_attributes :: proc(t: ^testing.T) {
	// The first run refuses the fixture's storage, the retry covers the five fault cases.
	expect_setup_refusal(t, "spawn_cases", size_of(Args), spawn_cases)
}

@(private = "file")
spawn_cases :: proc(t: ^testing.T) {
	seam := Spawn_Seam{init_double, borrow_double, destroy_double, launch_probe}
	args, args_err := new(Args)
	if !testing.expect(t, args_err == nil && args != nil, "setup: argument allocation") {return}
	defer free(args)
	args.ptrs[0] = "/bin/echo"
	args.count = 1
	Want :: struct {fault: Fault, borrows, launches, destroys: int, ok: bool}
	for w in ([?]Want{
		{.None, 1, 1, 1, true},
		{.Init, 0, 0, 0, false}, // no launch and nothing to clean up
		{.Borrow, 1, 0, 1, false},
		{.Launch, 1, 1, 1, false},
		{.Destroy, 1, 1, 1, true}, // the spawned PID survives a failed cleanup
	}) {
		fault, inits, borrows, launches, destroys = w.fault, 0, 0, 0, 0
		pid, ok := launch_with(seam, args, 1)
		testing.expectf(t, ok == w.ok && pid == (4243 if w.ok else 0), "%v: ok %v pid %d", w.fault, ok, pid)
		testing.expectf(t, inits == 1 && borrows == w.borrows && launches == w.launches && destroys == w.destroys,
			"%v: init %d borrow %d launch %d destroy %d", w.fault, inits, borrows, launches, destroys)
	}
}
