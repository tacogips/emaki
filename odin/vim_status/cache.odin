package vim_status

// Cache keys contain only owned values; a role is intentionally not part of the
// key so equal runs with equal retry policy, color and scale can share a page.
@(private)
Cache_Key :: struct {
 text: [512]u8,
 length: int,
 suffix, badge: bool,
 color: [4]f32,
 scale: [2]f64,
}

@(private)
Cache_Index :: struct {
 keys: [16]Cache_Key,
 valid: [16]bool,
 hits, misses, evictions: u64,
}

@(private)
cache_count :: proc(n: ^u64) {
 if n^ < max(u64) { n^ += 1 }
}

@(private)
cache_find :: proc(c: ^Cache_Index, key: ^Cache_Key) -> int {
 if c == nil || key == nil || key.length <= 0 || key.length > len(key.text) { return -1 }
 for i in 0 ..< len(c.keys) {
  if !c.valid[i] { continue }
  old := &c.keys[i]
  if old.length != key.length || old.suffix != key.suffix || old.badge != key.badge || old.color != key.color || old.scale != key.scale { continue }
  same := true
  for j in 0 ..< key.length {
   if old.text[j] != key.text[j] { same = false; break }
  }
  if same { return i }
 }
 return -1
}

// Existing matches must be pinned before calling this, so a miss cannot evict
// a page required by a later run. The caller invalidates and releases a victim
// before creating its replacement, and publishes only after upload succeeds.
@(private)
cache_victim :: proc(c: ^Cache_Index, leases: ^Lease_Table) -> int {
 if c == nil || leases == nil { return -1 }
 for i in 0 ..< len(c.keys) {
  if !c.valid[i] && leases.readers[i] == 0 { return i }
 }
 for i in 0 ..< len(c.keys) {
  if leases.readers[i] == 0 { return i }
 }
 return -1
}

// Admit a frame's keys in two passes. Existing pages are pinned before any
// eviction; newly admitted duplicate keys are then shared. The callback must
// dispose the victim's old resource and publish its replacement only on success.
// On failure the caller releases the Preparing lease and any resources created.
@(private)
Cache_Admission :: proc(ctx: rawptr, page: int, key: ^Cache_Key) -> bool

@(private)
cache_admit :: proc(c: ^Cache_Index, leases: ^Lease_Table, slot: int, generation: u64, keys: []Cache_Key, pages: []int, callback: Cache_Admission, user: rawptr) -> bool {
 if c == nil || leases == nil || callback == nil || len(keys) > 4 || len(pages) != len(keys) { return false }
 if slot < 0 || slot >= len(leases.slots) { return false }
 lease := &leases.slots[slot]
 if lease.phase != .Preparing || lease.generation != generation { return false }
 for i in 0 ..< len(keys) {
  if keys[i].length <= 0 || keys[i].length > len(keys[i].text) { return false }
 }
 for i in 0 ..< len(keys) {
  pages[i] = cache_find(c, &keys[i])
  if pages[i] >= 0 {
   cache_count(&c.hits)
   if !lease_pin(leases, slot, generation, pages[i]) { return false }
  }
 }
 for i in 0 ..< len(keys) {
  if pages[i] >= 0 { continue }
  page := cache_find(c, &keys[i])
  if page < 0 {
   cache_count(&c.misses)
   page = cache_victim(c, leases)
   if page < 0 { return false }
   if c.valid[page] { cache_count(&c.evictions) }
   c.valid[page] = false
   if !callback(user, page, &keys[i]) { return false }
   c.keys[page] = keys[i]
   c.valid[page] = true
  } else {
   cache_count(&c.hits)
  }
  if !lease_pin(leases, slot, generation, page) { return false }
  pages[i] = page
 }
 return true
}
