package strip_controller_consumer

import "core:testing"
import ctl ".."

@(test)
test_deferred_click_has_one_host_and_placement :: proc(t: ^testing.T) {
	a, b: Host
	defer host_close(&a)
	defer host_close(&b)
	testing.expect(t, standard_setup(&a, 4) && standard_setup(&b, 4))
	pos, _, visible := visible_center(&a)
	testing.expect(t, visible)
	down(&a, .Right, pos)
	r := up(&a, .Right, pos)
	testing.expect(t, r.has_replay && ctl.replay_valid(&a.c, r.replay))
	testing.expect(t, !ctl.replay_valid(&b.c, r.replay), "another window has the same pane IDs")
	tick(&a, 16)
	testing.expect(t, ctl.replay_valid(&a.c, r.replay), "idle paint preserves placement")
	wheel(&a, -160, 0)
	testing.expect(t, !ctl.replay_valid(&a.c, r.replay), "wheel input precedes next paint")
	host_close(&a)
	testing.expect(t, standard_setup(&a, 4))
	testing.expect(t, !ctl.replay_valid(&a.c, r.replay), "slot and pane IDs reused")
	down(&a, .Right, pos)
	fresh := up(&a, .Right, pos)
	testing.expect(t, fresh.has_replay && ctl.replay_valid(&a.c, fresh.replay))
	ctl.deactivate(&a.c, a.now)
	testing.expect(t, !ctl.replay_valid(&a.c, fresh.replay), "deactivation clears deferred input")
}
