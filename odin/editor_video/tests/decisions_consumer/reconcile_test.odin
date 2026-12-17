#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

@(test)
reconcile_external_capacity_and_rejections :: proc(t: ^testing.T) {
	a := decisions.Demand_Key{id = 1, src = "/a"}
	b := decisions.Demand_Key{id = 2, src = "/b"}
	slots := [2]decisions.Resident_Key{{state = .Failed, id = 1, src = "/a"}, {state = .Free}}
	plan, ok := decisions.plan_reconcile(slots, []decisions.Demand_Key{b, a})
	testing.expect(t, ok && !plan.revoke[0] && !plan.blocked)
	testing.expect_value(t, plan.admit[0], -1)
	testing.expect_value(t, plan.admit[1], 0)

	// A revoked resident still occupies its slot until draining completes.
	plan, ok = decisions.plan_reconcile(slots, []decisions.Demand_Key{b})
	testing.expect(t, ok && plan.revoke[0] && !plan.blocked && plan.admit[1] == 0)
	slots[1].state = .Draining
	plan, ok = decisions.plan_reconcile(slots, []decisions.Demand_Key{b})
	testing.expect(t, ok && plan.revoke[0] && plan.blocked && plan.admit[0] == -1 && plan.admit[1] == -1)

	slots[1] = {state = .Live, id = 1, src = "/other"}
	_, ok = decisions.plan_reconcile(slots, nil)
	testing.expect(t, !ok)
	slots[1].state = .Starting
	_, ok = decisions.plan_reconcile(slots, nil)
	testing.expect(t, !ok)
	slots[1].state = .Free
	_, ok = decisions.plan_reconcile(slots, []decisions.Demand_Key{a, a})
	testing.expect(t, !ok)
	_, ok = decisions.plan_reconcile(slots, []decisions.Demand_Key{a, b, {id = 3, src = "/c"}})
	testing.expect(t, !ok)
	_, ok = decisions.plan_reconcile(slots, []decisions.Demand_Key{{id = 3, src = "relative"}})
	testing.expect(t, !ok)
}

@(test)
reconcile_external_rejects_unknown_states :: proc(t: ^testing.T) {
	invalid_states := [3]int{-1, 5, 100}
	for bad in invalid_states {
		for index in 0..<2 {
			slots := [2]decisions.Resident_Key{{state = .Free}, {state = .Free}}
			_, baseline := decisions.plan_reconcile(slots, nil)
			testing.expect(t, baseline)
			slots[index].state = decisions.Slot_State(bad)
			_, accepted := decisions.plan_reconcile(slots, nil)
			testing.expect(t, !accepted)
			slots[index].state = .Free
			_, restored := decisions.plan_reconcile(slots, nil)
			testing.expect(t, restored)
		}
	}
}
