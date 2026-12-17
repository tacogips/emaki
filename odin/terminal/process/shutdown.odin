#+build darwin
#+private
package terminal_process

import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"

// Owned by the adapter. The watchdog never borrows the ledger, worker,
// wake pipe or their lock. Only the shutdown caller joins and destroys it.
Shutdown_Watch :: struct {
	started: time.Tick,
	limit: time.Duration,
	cancel: u32,
}

shutdown_expired :: proc() {
	fmt.eprintln("terminal adapter: shutdown deadline expired")
	os.exit(1)
}

shutdown_watch_main :: proc(t: ^thread.Thread) {
	w := (^Shutdown_Watch)(t.data)
	for sync.atomic_load(&w.cancel) == 0 {
		left := w.limit - time.tick_diff(w.started,time.tick_now())
		if left <= 0 {
			if sync.atomic_load(&w.cancel) == 0 {shutdown_expired()}
			return
		}
		time.sleep(min(left,10*time.Millisecond))
	}
}

shutdown_arm :: proc(w: ^Shutdown_Watch, limit: time.Duration) -> ^thread.Thread {
	if limit <= 0 {return nil}
	w^ = {started=time.tick_now(),limit=limit}
	t := thread.create(shutdown_watch_main)
	if t == nil {
		fmt.eprintln("terminal adapter: cannot arm shutdown watchdog")
		os.exit(1)
	}
	t.data = w
	thread.start(t)
	return t
}

shutdown_disarm :: proc(w: ^Shutdown_Watch, t: ^thread.Thread) {
	if t == nil {return}
	// The worker may finish before the watchdog gets its first time slice.
	if time.tick_diff(w.started,time.tick_now()) >= w.limit {shutdown_expired()}
	sync.atomic_store(&w.cancel,1)
	thread.join(t)
	thread.destroy(t)
}
