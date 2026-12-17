#+test
package vim_status

import "core:testing"

@(test)
lease_lifetime :: proc(t: ^testing.T) {
 table: Lease_Table
 a, ok := lease_begin(&table, 0)
 testing.expect(t, ok && a == 1)
 b, ok2 := lease_begin(&table, 1)
 testing.expect(t, ok2 && lease_pin(&table, 0, a, 7) && lease_pin(&table, 1, b, 7))
 testing.expect(t, lease_pin(&table, 0, a, 7) && table.readers[7] == 3)
 testing.expect(t, !lease_advance(&table, 0, a, .Preparing, .Registered))
 testing.expect(t, lease_advance(&table, 0, a, .Preparing, .Ready))
 testing.expect(t, lease_advance(&table, 0, a, .Ready, .Emitted))
 testing.expect(t, lease_advance(&table, 0, a, .Emitted, .Registered))
 testing.expect(t, !lease_release(&table, 0, a, .Ready) && table.readers[7] == 3)
 testing.expect(t, lease_release(&table, 0, a, .Registered) && table.readers[7] == 2)
 next, ok3 := lease_begin(&table, 0)
 testing.expect(t, ok3 && next == 2 && !lease_release(&table, 0, a, .Preparing))
 testing.expect(t, lease_release(&table, 0, next, .Preparing))
 testing.expect(t, lease_release(&table, 1, b, .Preparing) && table.readers[7] == 0)
 table.slots[0].generation = max(u64)
 _, exhausted := lease_begin(&table, 0)
 testing.expect(t, !exhausted && table.slots[0].phase == .Free)
}
