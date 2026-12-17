#+test
#+build darwin
package terminal_process

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
WATCH_MODE :: "EMAKI_ADAPTER_WATCHDOG_CHILD"

// Only the idle expiry fixture supplies this hook as its spec factory.
// Neither fixture submits a job or invokes an external executable.
@(private = "file")
watchdog_hold :: proc(user: rawptr, job: ^Job) -> Spec {
	unreachable()
}

fixture_wait_for_shutdown :: proc(a: ^Adapter) {
	if a.cfg.spec_for != watchdog_hold {return}
	fmt.eprintln("terminal fixture: worker stopped at join gate")
	for {time.sleep(10*time.Millisecond)}
}

@(private = "file")
watchdog_child :: proc(t: ^testing.T, mode: string) {
	if !testing.expect(t,len(os.args) == 2 && os.args[1] == "-tests:adapter_shutdown_watchdog") {return}
	fmt.eprintfln("terminal fixture: watchdog child %s",mode)
	s := Script{stop_after= -1}
	ops := script_ops(&s)
	cfg := Adapter_Config{ops=&ops,shutdown_deadline=2*time.Second}
	if mode == "expiry" {
		cfg.spec_for = watchdog_hold
		cfg.shutdown_deadline = 100*time.Millisecond
	} else if !testing.expect(t,mode == "control" || mode == "arm") {return}
	a: Adapter
	if !testing.expect(t,adapter_init(&a,cfg)) {return}
	r := adapter_runner(&a)
	// Exhaust allocation only after the idle worker has started. A failed
	// thread.create must never fall back to an unbounded join.
	if mode == "arm" {
		context.allocator = runtime.nil_allocator()
		r.shutdown(r.ctx)
		testing.expect(t,false,"watchdog unexpectedly armed")
		return
	}
	testing.expect(t,r.shutdown(r.ctx))
	testing.expect(t,r.shutdown(r.ctx))
	testing.expect(t,adapter_destroy(&a))
	testing.expect(t,sync.atomic_load(&a.shutdown_watch.cancel) == 1)
	testing.expect(t,a.stats.workers == 1 && a.stats.workers_joined == 1)
	testing.expect(t,a.stats.children == 0 && a.worker == nil && a.up == {})
	testing.expect(t,stats_outstanding(&a.stats) == 0)
	fmt.eprintln("terminal fixture: watchdog disarmed, worker joined, resources balanced")
}

@(private = "file")
watchdog_parent :: proc(t: ^testing.T, mode, evidence_dir: string) {
	log,err := os.create_temp_file(evidence_dir,fmt.tprintf("terminal-watch-%s-*.log",mode))
	if !testing.expectf(t,err == nil,"watch log: %v",err) {return}
	defer os.close(log)
	fmt.println("terminal watchdog evidence",os.name(log))
	// odin test passes only the basename as argv[0] with -out. Use the
	// running executable itself so PATH cannot select a different program.
	exe,path_err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t,path_err == nil && len(exe) > 0) {return}
	child,start_err := os.process_start({
		command={exe,"-tests:adapter_shutdown_watchdog"},
		env={fmt.tprintf("%s=%s",WATCH_MODE,mode)},
		stdout=log,stderr=log,
	})
	if !testing.expectf(t,start_err == nil,"child start: %v for %q",start_err,exe) {return}
	state,wait_err := os.process_wait(child,5*time.Second)
	if wait_err != nil {
		kill_err := os.process_kill(child)
		_,reap_err := os.process_wait(child)
		testing.expectf(t,false,"child wait: %v kill: %v reap: %v",wait_err,kill_err,reap_err)
		return
	}
	data,read_err := os.read_entire_file(os.name(log),context.allocator)
	if !testing.expectf(t,read_err == nil,"read child: %v",read_err) {return}
	defer delete(data)
	out := string(data)
	expiry := mode == "expiry"
	control := mode == "control"
	testing.expectf(t,state.exited && state.signal == 0 && state.exit_code == int(!control),
	                "child %s status %v output %s",mode,state,out)
	testing.expect(t,strings.count(out,fmt.tprintf("terminal fixture: watchdog child %s",mode)) == 1)
	testing.expect(t,strings.count(out,"terminal fixture: worker stopped at join gate") == int(expiry))
	testing.expect(t,strings.count(out,"terminal adapter: shutdown deadline expired") == int(expiry))
	testing.expect(t,strings.count(out,"terminal fixture: watchdog disarmed, worker joined, resources balanced") == int(control))
	testing.expect(t,!strings.contains(out,"[ERROR]") && strings.count(out,"cannot arm shutdown watchdog") == int(mode == "arm"))
	if control {
		testing.expect(t,strings.contains(out,"Finished 1 test in ") && strings.contains(out,"The test was successful."))
	}
}

when TERMINAL_FIXTURES {
	@(test)
	adapter_shutdown_watchdog :: proc(t: ^testing.T) {
		mode := os.get_env(WATCH_MODE,context.temp_allocator)
		if mode != "" {
			watchdog_child(t,mode)
			return
		}
		evidence_dir,dir_err := os.make_directory_temp(".raven","terminal-watchdog-*",context.temp_allocator)
		if !testing.expectf(t,dir_err == nil,"evidence directory: %v",dir_err) {return}
		watchdog_parent(t,"expiry",evidence_dir)
		watchdog_parent(t,"control",evidence_dir)
		watchdog_parent(t,"arm",evidence_dir)
	}
}
