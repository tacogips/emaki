#+test
package editor_video_decisions

import "core:testing"

@(test)
reconcile_capacity_and_identity :: proc(t: ^testing.T) {
	a := Demand_Key{id = 1, src = "/a"}
	b := Demand_Key{id = 2, src = "/b"}
	slots := [2]Resident_Key{{state = .Live, id = 1, src = "/a"}, {state = .Draining}}
	plan, ok := plan_reconcile(slots, []Demand_Key{b, a})
	testing.expect(t, ok && !plan.revoke[0] && plan.blocked && plan.admit[0] == -1 && plan.admit[1] == -1)
	slots[1].state = .Free
	plan, ok = plan_reconcile(slots, []Demand_Key{b, a})
	testing.expect(t, ok && !plan.revoke[0] && !plan.blocked && plan.admit[1] == 0)
	a.poster_present = true
	plan, ok = plan_reconcile(slots, []Demand_Key{a})
	testing.expect(t, ok && plan.revoke[0] && plan.admit[1] == 0)
	slots[1].state = .Draining
	plan, ok = plan_reconcile(slots, []Demand_Key{a})
	testing.expect(t, ok && plan.revoke[0] && plan.blocked)
	_, ok = plan_reconcile(slots, []Demand_Key{a, a})
	testing.expect(t, !ok)
	slots[0].state = Slot_State(99)
	_, ok = plan_reconcile(slots, nil)
	testing.expect(t, !ok)
}
