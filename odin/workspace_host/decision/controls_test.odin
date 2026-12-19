#+test
package emaki_workspace_decision

import "core:testing"

@(test)
stale_focus :: proc(t: ^testing.T) {
	rows: [2]Pane
	s := init(rows[:], []u64{1,2}, 1)
	for id in ([2]u64{1,2}) {_ = apply(&s,.tier,id,2,0,0)}
	_ = apply(&s,.select,2,0,0,0)
	testing.expect(t, apply(&s,.key,1,0,0,0).delivered == 0, "stale_focus")
}

@(test)
wrong_visibility :: proc(t: ^testing.T) {
	rows: [1]Pane
	s := init(rows[:], []u64{1}, 1)
	_ = apply(&s,.tier,1,2,0,0)
	_ = apply(&s,.tier,1,0,0,0)
	testing.expect(t, apply(&s,.draw,1,1,1,0).pin == 0, "wrong_visibility")
}

@(test)
early_release :: proc(t: ^testing.T) {
	rows: [2]Pane
	s := init(rows[:], []u64{1,2}, 1)
	for &p in rows {p.bridge_gone = true}
	_ = apply(&s,.tier,1,2,0,0)
	_ = apply(&s,.draw,1,1,9,0)
	_ = apply(&s,.close,1,0,0,0)
	permission := apply(&s,.permit,1,0,0,0)
	close := apply(&s,.close,2,0,0,0)
	testing.expect(t, permission.release == 0 && !rows[0].freed && close.release == 0 && !rows[1].freed, "early_release")
}
