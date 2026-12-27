#+test
package document_blocks_players

import "core:testing"

@(private = "file")
live_elements :: proc(p: ^Pool) -> (out: [MAX_PLAYERS]int) {
	for x, i in p.players {
		out[i] = int(x.element) if x.phase == .Live else -1
	}
	return
}

@(test)
eviction_order :: proc(t: ^testing.T) {
	p: Pool
	list := []u64{1, 2, 3}
	testing.expect_value(t, reconcile(&p, list), [MAX_PLAYERS]Effect{.Start, .Start})
	testing.expect_value(t, live_elements(&p), [MAX_PLAYERS]int{1, 2})
	want(&p, 3)
	// The lowest player goes first and nothing starts until it is drained.
	testing.expect_value(t, reconcile(&p, list), [MAX_PLAYERS]Effect{.Dispose, .None})
	testing.expect_value(t, reconcile(&p, list), [MAX_PLAYERS]Effect{.None, .None})
	testing.expect(t, drained(&p, 0))
	testing.expect_value(t, reconcile(&p, list), [MAX_PLAYERS]Effect{.Start, .None})
	testing.expect_value(t, live_elements(&p), [MAX_PLAYERS]int{3, 2})
	testing.expect(t, !p.has_wanted)
}

@(test)
sticky_while_visible :: proc(t: ^testing.T) {
	p: Pool
	_ = reconcile(&p, []u64{5, 6})
	testing.expect_value(t, reconcile(&p, []u64{4, 5, 6}), [MAX_PLAYERS]Effect{.None, .None})
	testing.expect_value(t, live_elements(&p), [MAX_PLAYERS]int{5, 6})
	testing.expect_value(t, reconcile(&p, []u64{6}), [MAX_PLAYERS]Effect{.Dispose, .None})
	testing.expect_value(t, live_elements(&p), [MAX_PLAYERS]int{-1, 6})
	// Element zero is a real element.
	testing.expect(t, drained(&p, 0))
	testing.expect_value(t, reconcile(&p, []u64{0, 6}), [MAX_PLAYERS]Effect{.Start, .None})
	testing.expect_value(t, live_elements(&p), [MAX_PLAYERS]int{0, 6})
}

@(test)
shut_is_final :: proc(t: ^testing.T) {
	p: Pool
	_ = reconcile(&p, []u64{1, 2})
	testing.expect_value(t, shut(&p), [MAX_PLAYERS]Effect{.Dispose, .Dispose})
	want(&p, 1)
	testing.expect(t, !p.has_wanted)
	testing.expect(t, drained(&p, 0) && drained(&p, 1))
	testing.expect_value(t, reconcile(&p, []u64{1, 2}), [MAX_PLAYERS]Effect{.None, .None})
}

@(test)
drained_only_from_draining :: proc(t: ^testing.T) {
	p: Pool
	testing.expect(t, !drained(&p, 0))
	_ = reconcile(&p, []u64{1})
	testing.expect(t, !drained(&p, 0))
	testing.expect(t, !drained(&p, -1) && !drained(&p, MAX_PLAYERS))
	testing.expect_value(t, fail(&p, 0), Effect.Dispose)
	testing.expect_value(t, fail(&p, 0), Effect.None)
	testing.expect(t, drained(&p, 0))
	testing.expect(t, !drained(&p, 0))
}
