#+test
package vim_status

import "core:testing"
import text "../../vendor/gekko/text"

@(test)
test_overlong_suffix_uses_full_advance :: proc(t: ^testing.T) {
 advance, ok := advance_pixels(text.Metrics{advance = 250.25}, 2)
 testing.expect(t, ok)
 testing.expect_value(t, advance, 501)
 // The right edge of the measured run must meet the cell's right edge,
 // even when its advance is much wider than the entire drawable.
 cell := Interval{lo = 70, hi = 100}
 pen := suffix_pen(cell, advance)
 testing.expect_value(t, pen + advance, cell.hi)
 testing.expect_value(t, suffix_pen(cell, 10), cell.lo)
 _, valid := advance_pixels(text.Metrics{advance = -1}, 1)
 testing.expect(t, !valid)
}

@(test)
test_presenter_ticket_lifecycle :: proc(t: ^testing.T) {
 p: Presenter
 p.ready = true
 gen, ok := lease_begin(&p.leases, 0)
 testing.expect(t, ok)
 testing.expect(t, lease_pin(&p.leases, 0, gen, 3))
 testing.expect(t, lease_advance(&p.leases, 0, gen, .Preparing, .Ready))
 ticket := Ticket{owner = &p, slot = 0, generation = gen}
 testing.expect_value(t, register(&p, ticket), Error.Wrong_Phase)
 testing.expect_value(t, retire(&p, ticket), Error.Wrong_Phase)
 testing.expect_value(t, destroy(&p), Error.Busy)
 testing.expect_value(t, p.leases.readers[3], u8(1))
 testing.expect(t, lease_advance(&p.leases, 0, gen, .Ready, .Emitted))
 testing.expect_value(t, register(&p, ticket), Error.None)
 testing.expect_value(t, cancel(&p, ticket), Error.Wrong_Phase)
 testing.expect_value(t, retire(&p, ticket), Error.None)
 testing.expect_value(t, p.leases.readers[3], u8(0))
 next, next_ok := lease_begin(&p.leases, 0)
 testing.expect(t, next_ok && next > gen)
 testing.expect_value(t, cancel(&p, ticket), Error.Invalid_Ticket)
 testing.expect(t, lease_release(&p.leases, 0, next, .Preparing))
}
