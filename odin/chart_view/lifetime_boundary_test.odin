#+test
#+build darwin
package chart_view

import "core:testing"

@(test)
last_generation_retires_without_wrapping :: proc(t: ^testing.T) {
	n := max(u64) - 1
	l := Life{owner = 1, gen = n, acquired = n, retired = n}
	token, result := life_reserve(&l)
	testing.expect_value(t, result, Life_Result.Ok)
	testing.expect(t, life_safe(&l))
	testing.expect_value(t, life_staged(&l, token), Life_Result.Ok)
	testing.expect_value(t, life_encoded(&l, token, max(u32)), Life_Result.Ok)
	testing.expect_value(t, life_reconcile(&l, max(u32), true, false), Life_Result.Ok)
	testing.expect_value(t, l.reason, Retire_Reason.Completed)
	testing.expect_value(t, l.retired, max(u64))
	testing.expect(t, life_safe(&l))
	before := l
	_, result = life_reserve(&l)
	testing.expect_value(t, result, Life_Result.Overflow)
	testing.expect_value(t, l, before)
}
