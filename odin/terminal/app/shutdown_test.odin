#+test
#+build darwin
package main

import "core:testing"
import "core:time"

@(test)
interactive_shutdown_joins_once :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t,host_init(&h,.Interactive,"/a","/",1)) {return}
	defer host_teardown(&h)
	if !testing.expect(t,host_use_real(&h)) {return}
	testing.expect(t,h.adapter.cfg.shutdown_deadline == 35*time.Second)
	// No job is submitted. Close and final teardown must share the same join.
	host_close(&h)
	testing.expect(t,h.closed && !h.failed && h.adapter.stats.workers_joined == 1)
	testing.expect(t,host_teardown(&h))
	testing.expect(t,h.adapter.stats.workers_joined == 1 && h.up == {})
}

@(test)
shutdown_refusal_pins_held_result_until_retry :: proc(t: ^testing.T) {
	s: PH_State
	defer ph_cleanup(&s)
	if !testing.expect(t,ph_init(&s,{1,"init",1}) &&
	   ph_step(&s,{1,"key",5}) && ph_step(&s,{1,"hold",0})) {return}
	h := &s.h
	if !testing.expect(t,h.has_held && h.held.serial == 1) {return}
	shutdown := h.runner.shutdown
	h.runner.shutdown = proc(ctx: rawptr) -> bool {return false}
	host_close(h)
	testing.expect(t,h.closed && h.failed && h.has_held && h.fake.releases == 0)
	testing.expect(t,!host_teardown(h))
	testing.expect(t,h.has_held && h.held.serial == 1 && h.fake.releases == 0)
	testing.expect(t,.Fake in h.up && .Session in h.up)
	h.runner.shutdown = shutdown
	testing.expect(t,host_teardown(h) && !h.has_held && h.up == {})
	testing.expect(t,host_teardown(h))
}
