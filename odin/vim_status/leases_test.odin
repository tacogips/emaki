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
 lease_shared_pages_and_stale_completion(t)
 lease_invalid_requests_preserve_readers(t)
 lease_retirement_orders(t)
 lease_transition_and_cancel_matrix(t)
}

// Only the three forward edges are legal. Failed transitions and cancellation
// with the wrong phase must leave the live page and slot untouched.
lease_transition_and_cancel_matrix :: proc(t: ^testing.T) {
 phases := [5]Lease_Phase{.Free, .Preparing, .Ready, .Emitted, .Registered}
 for current in 1..<len(phases) {
  for target in 0..<len(phases) {
   table: Lease_Table
   generation, ok := lease_begin(&table, 0)
   testing.expect(t, ok && lease_pin(&table, 0, generation, 3))
   if current >= 2 { testing.expect(t, lease_advance(&table, 0, generation, .Preparing, .Ready)) }
   if current >= 3 { testing.expect(t, lease_advance(&table, 0, generation, .Ready, .Emitted)) }
   if current >= 4 { testing.expect(t, lease_advance(&table, 0, generation, .Emitted, .Registered)) }
   accepted := lease_advance(&table, 0, generation, phases[current], phases[target])
   legal := current < 4 && target == current + 1
   testing.expect_value(t, accepted, legal)
   expected := phases[current]
   if legal { expected = phases[target] }
   testing.expect(t, table.slots[0].phase == expected && table.slots[0].pages == 8 && table.readers[3] == 1)
   testing.expect(t, !lease_release(&table, 0, generation, .Free))
   testing.expect(t, !lease_release(&table, 0, generation + 1, expected))
   testing.expect(t, table.slots[0].phase == expected && table.readers[3] == 1)
   testing.expect(t, lease_release(&table, 0, generation, expected))
   testing.expect(t, table.slots[0].phase == .Free && table.slots[0].pages == 0 && table.readers[3] == 0)
  }
 }
}

// Out-of-order GPU completion must retain precisely the remaining readers.
// Enumerate all 24 orders, and try a stale completion after each slot reuse.
lease_retirement_orders :: proc(t: ^testing.T) {
 for a in 0..<4 { for b in 0..<4 { for c in 0..<4 { for d in 0..<4 {
  if a == b || a == c || a == d || b == c || b == d || c == d { continue }
  order := [4]int{a, b, c, d}
  table: Lease_Table
  generations: [4]u64
  for slot in 0..<4 {
   generation, ok := lease_begin(&table, slot)
   testing.expect(t, ok)
   generations[slot] = generation
   for page in 0..<16 { testing.expect(t, lease_pin(&table, slot, generation, page)) }
   testing.expect(t, lease_advance(&table, slot, generation, .Preparing, .Ready))
   testing.expect(t, lease_advance(&table, slot, generation, .Ready, .Emitted))
   testing.expect(t, lease_advance(&table, slot, generation, .Emitted, .Registered))
  }
  remaining := u8(15)
  for slot in order {
   testing.expect(t, lease_release(&table, slot, generations[slot], .Registered))
   remaining &= ~(u8(1) << u8(slot))
   for readers in table.readers { testing.expect_value(t, readers, remaining) }
   next, ok := lease_begin(&table, slot)
   testing.expect(t, ok && next == generations[slot] + 1)
   testing.expect(t, lease_pin(&table, slot, next, 0))
   testing.expect(t, !lease_release(&table, slot, generations[slot], .Registered))
   testing.expect_value(t, table.readers[0], remaining | (u8(1) << u8(slot)))
   testing.expect(t, lease_release(&table, slot, next, .Preparing))
  }
 }}}}
}

// Invalid indices and stale generations must not disturb a live lease.
lease_invalid_requests_preserve_readers :: proc(t: ^testing.T) {
 table: Lease_Table
 generation, ok := lease_begin(&table, 2)
 testing.expect(t, ok && lease_pin(&table, 2, generation, 15))
 testing.expect(t, !lease_pin(&table, -1, generation, 15))
 testing.expect(t, !lease_pin(&table, 4, generation, 15))
 testing.expect(t, !lease_pin(&table, 2, generation, -1))
 testing.expect(t, !lease_pin(&table, 2, generation, 16))
 testing.expect(t, !lease_pin(&table, 2, generation + 1, 0))
 testing.expect(t, !lease_release(&table, 2, generation + 1, .Preparing))
 testing.expect(t, table.readers[15] == 4 && table.readers[0] == 0)
 testing.expect(t, table.slots[2].pages == 0x8000 && table.slots[2].phase == .Preparing)
 testing.expect(t, lease_release(&table, 2, generation, .Preparing))
 testing.expect(t, table.readers[15] == 0)
}

// Every frame slot can share every page. Retiring one frame must preserve all
// other readers, and a completion from the retired generation cannot release
// the next lease even after that slot has been reused.
lease_shared_pages_and_stale_completion :: proc(t: ^testing.T) {
 table: Lease_Table
 generations: [4]u64
 for slot in 0..<4 {
  generation, ok := lease_begin(&table, slot)
  testing.expect(t, ok)
  generations[slot] = generation
  for page in 0..<16 {
   testing.expect(t, lease_pin(&table, slot, generation, page))
  }
  testing.expect(t, lease_advance(&table, slot, generation, .Preparing, .Ready))
  testing.expect(t, lease_advance(&table, slot, generation, .Ready, .Emitted))
  testing.expect(t, lease_advance(&table, slot, generation, .Emitted, .Registered))
 }
 for page in 0..<16 { testing.expect(t, table.readers[page] == 0x0f) }
 for slot in 0..<4 {
  testing.expect(t, lease_release(&table, slot, generations[slot], .Registered))
  expected := u8(0x0f) & ~(u8(1) << u8(slot))
  // Slots already retired in earlier iterations are no longer readers.
  expected &= u8(0x0f) << u8(slot)
  for page in 0..<16 { testing.expect(t, table.readers[page] == expected) }
  next, ok := lease_begin(&table, slot)
  testing.expect(t, ok && next == generations[slot] + 1)
  testing.expect(t, lease_pin(&table, slot, next, slot))
  testing.expect(t, !lease_release(&table, slot, generations[slot], .Preparing))
  testing.expect(t, table.readers[slot] & (u8(1) << u8(slot)) != 0)
  testing.expect(t, lease_release(&table, slot, next, .Preparing))
 }
 for page in 0..<16 { testing.expect(t, table.readers[page] == 0) }
}
