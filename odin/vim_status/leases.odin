package vim_status

// A lease protects each referenced page until cancellation or GPU retirement.
// All operations are serialized by the presenter on its owning thread.
@(private)
Lease_Phase :: enum u8 { Free, Preparing, Ready, Emitted, Registered }
@(private)
Lease :: struct { phase: Lease_Phase, generation: u64, pages: u16 }
@(private)
Lease_Table :: struct { slots: [4]Lease, readers: [16]u8 }

@(private)
lease_begin :: proc(t: ^Lease_Table, slot: int) -> (u64, bool) {
 if t == nil || slot < 0 || slot >= len(t.slots) { return 0, false }
 l := &t.slots[slot]
 if l.phase != .Free || l.generation == max(u64) { return 0, false }
 l.generation += 1
 l.phase = .Preparing
 return l.generation, true
}

@(private)
lease_pin :: proc(t: ^Lease_Table, slot: int, generation: u64, page: int) -> bool {
 if t == nil || slot < 0 || slot >= len(t.slots) || page < 0 || page >= len(t.readers) { return false }
 l := &t.slots[slot]
 if l.generation != generation || l.phase != .Preparing { return false }
 l.pages |= u16(1) << u16(page)
 t.readers[page] |= u8(1) << u8(slot)
 return true
}

@(private)
lease_advance :: proc(t: ^Lease_Table, slot: int, generation: u64, from, to: Lease_Phase) -> bool {
 if t == nil || slot < 0 || slot >= len(t.slots) { return false }
 l := &t.slots[slot]
 if l.generation != generation || l.phase != from { return false }
 if !((from == .Preparing && to == .Ready) || (from == .Ready && to == .Emitted) || (from == .Emitted && to == .Registered)) { return false }
 l.phase = to
 return true
}

// A failed preparation, unsubmitted frame, or completed frame releases only
// its own bits. A stale generation must never release another frame's pages.
@(private)
lease_release :: proc(t: ^Lease_Table, slot: int, generation: u64, phase: Lease_Phase) -> bool {
 if t == nil || slot < 0 || slot >= len(t.slots) { return false }
 l := &t.slots[slot]
 if l.generation != generation || l.phase != phase || phase == .Free { return false }
 for i in 0 ..< len(t.readers) {
  if l.pages & (u16(1) << u16(i)) != 0 { t.readers[i] &= ~(u8(1) << u8(slot)) }
 }
 l.pages = 0
 l.phase = .Free
 return true
}
