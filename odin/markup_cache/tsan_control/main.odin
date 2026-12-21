package main

// ThreadSanitizer control for check.py. Two threads meet at a barrier and then both increment
// one counter: `race` does it without synchronization and must be reported by
// `-sanitize:thread` as a data race (nonzero exit); `sync` does it atomically and must run
// clean (exit 0). Used only to prove the detector is present and effective.

import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"

Shared :: struct {
	barrier: sync.Barrier,
	counter: int,
	atomic:  bool,
}

worker :: proc(th: ^thread.Thread) {
	s := (^Shared)(th.data)
	sync.barrier_wait(&s.barrier)
	if s.atomic {
		sync.atomic_add(&s.counter, 1)
	} else {
		s.counter += 1
	}
}

main :: proc() {
	if len(os.args) != 2 || (os.args[1] != "race" && os.args[1] != "sync") {
		fmt.eprintln("usage: tsan_control race|sync")
		os.exit(2)
	}
	s := Shared {
		atomic = os.args[1] == "sync",
	}
	sync.barrier_init(&s.barrier, 2)
	ts: [2]^thread.Thread
	for i in 0 ..< 2 {
		ts[i] = thread.create(worker)
		ts[i].data = &s
		thread.start(ts[i])
	}
	for t in ts {
		thread.join(t)
		thread.destroy(t)
	}
	fmt.printfln("tsan_control: %s counter=%d", os.args[1], s.counter)
}
