#+test
package document_host

import "core:testing"
import dv "../document_view"
import "../lasso"

@(test)
lasso_pending_notifications_are_lifetime_and_token_gated :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, lasso_start(&h, {-10, -10}).err, Error.None)
	testing.expect_value(t, lasso_move(&h, {50, -10}).err, Error.None)
	testing.expect_value(t, lasso_move(&h, {50, 50}).err, Error.None)
	r := lasso_release(&h, {-10, 50})
	testing.expect_value(t, r.err, Error.None)
	st, ok := snapshot(&h)
	testing.expect(t, ok)
	testing.expect_value(t, st.stroke.phase, lasso.Phase.Pending)
	id := lifetime(&h)
	testing.expect_value(t, lasso_retry(&h, id + 1, st.stroke.token, true).event.kind, lasso.Event_Kind.None)
	testing.expect_value(t, lasso_retry(&h, id, st.stroke.token + 1, true).event.kind, lasso.Event_Kind.None)
	testing.expect_value(t, lasso_retry(&h, id, st.stroke.token, false).event.kind, lasso.Event_Kind.None)
	st, _ = snapshot(&h)
	testing.expect_value(t, st.stroke.ticks, u8(0))
	testing.expect_value(t, lasso_retry(&h, id, st.stroke.token, true).event.kind, lasso.Event_Kind.None)
	r = lasso_retry(&h, id, st.stroke.token, true)
	testing.expect_value(t, r.event.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, r.event.reason, lasso.Cancel_Reason.Stale_Layout)
	st, _ = snapshot(&h)
	testing.expect_value(t, st.stroke.phase, lasso.Phase.Idle)
}
