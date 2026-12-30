#+test
package editor_video_decisions

import "core:testing"

@(test)
reconcile_capacity_and_identity :: proc(t: ^testing.T) {
	a := Demand_Key{id = 1, src = "/a"}
	b := Demand_Key{id = 2, src = "/b"}
	slots := [MAX_RESIDENTS]Resident_Key{{state = .Live, id = 1, src = "/a"}, {state = .Draining},
		{state = .Draining}, {state = .Draining}}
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

@(test)
four_fit_a_fifth_waits :: proc(t: ^testing.T) {
	candidates := [?]Candidate{{1, true, true}, {2, true, true}, {3, true, true}, {4, true, true}, {5, true, true}}
	demand := [?]Demand_Key{{id = 1, src = "/a"}, {id = 2, src = "/b"}, {id = 3, src = "/c"},
		{id = 4, src = "/d"}, {id = 5, src = "/e"}}
	selected, valid := select_candidates(candidates[:])
	testing.expect(t, valid && selected.count == MAX_RESIDENTS && selected.indices == [MAX_RESIDENTS]int{0, 1, 2, 3})
	slots: [MAX_RESIDENTS]Resident_Key
	plan, ok := plan_reconcile(slots, demand[:selected.count])
	testing.expect(t, ok && !plan.blocked && plan.admit == selected.indices)
	for &slot, i in slots {slot = {state = .Live, id = demand[i].id, src = demand[i].src}}
	plan, ok = plan_reconcile(slots, demand[1:])
	testing.expect(t, ok && plan.blocked && plan.revoke[0] && plan.admit[0] == -1)
	slots[0] = {state = .Draining}
	plan, ok = plan_reconcile(slots, demand[1:])
	testing.expect(t, ok && plan.blocked && plan.admit[0] == -1)
	slots[0] = {}
	plan, ok = plan_reconcile(slots, demand[1:])
	testing.expect(t, ok && !plan.blocked && plan.admit[0] == 3)
}
