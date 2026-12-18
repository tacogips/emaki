#+test
package vim_status

import "core:testing"

@(test)
cache_reader_protection :: proc(t: ^testing.T) {
 c: Cache_Index
 leases: Lease_Table
 key: Cache_Key
 key.text[0] = 'x'
 key.length = 1
 key.color = {1, 1, 1, 1}
 key.scale = {1, 1}
 c.keys[0], c.valid[0] = key, true
 generation, ok := lease_begin(&leases, 0)
 testing.expect(t, ok && lease_pin(&leases, 0, generation, 0))
 testing.expect(t, cache_find(&c, &key) == 0 && cache_victim(&c, &leases) == 1)
 for i in 1 ..< 16 { c.valid[i] = true; leases.readers[i] = 2 }
 testing.expect(t, cache_victim(&c, &leases) == -1)
 changed := key
 changed.scale.x = 2
 testing.expect(t, cache_find(&c, &changed) == -1)
 changed = key
 changed.text[0] = 'y'
 testing.expect(t, cache_find(&c, &changed) == -1)
 testing.expect(t, lease_release(&leases, 0, generation, .Preparing))
 testing.expect(t, cache_victim(&c, &leases) == 0)
}

@(private)
admit_count :: proc(user: rawptr, page: int, key: ^Cache_Key) -> bool {
 count := (^int)(user)
 count^ += 1
 return page >= 0 && key.length > 0
}

@(test)
cache_two_pass_admission :: proc(t: ^testing.T) {
 c: Cache_Index
 leases: Lease_Table
 existing: Cache_Key
 existing.length = 1
 existing.text[0] = 'a'
 c.keys[0], c.valid[0] = existing, true
 // Fill the cache so an unpinned old match would be the first victim.
 for i in 1 ..< 16 { c.valid[i] = true; c.keys[i].length = 1; c.keys[i].text[0] = u8(i + 65) }
 missing := existing
 missing.text[0] = 'z'
 keys := [3]Cache_Key{missing, existing, missing}
 pages: [3]int
 generation, ok := lease_begin(&leases, 0)
 calls := 0
 testing.expect(t, ok && cache_admit(&c, &leases, 0, generation, keys[:], pages[:], admit_count, &calls))
 testing.expect(t, pages[1] == 0 && pages[0] == pages[2] && pages[0] != 0 && calls == 1)
 testing.expect(t, c.hits == 2 && c.misses == 1 && c.evictions == 1)
 testing.expect(t, leases.readers[pages[0]] == 1 && leases.readers[0] == 1)
 testing.expect(t, lease_release(&leases, 0, generation, .Preparing))
}

@(private)
admit_fail :: proc(user: rawptr, page: int, key: ^Cache_Key) -> bool {
 count := (^int)(user)
 count^ += 1
 return false
}

// A failed replacement must not publish the victim, and cancellation must
// release the hits pinned during the first pass without disturbing other slots.
@(test)
cache_failed_admission_and_cancellation :: proc(t: ^testing.T) {
 c: Cache_Index
 leases: Lease_Table
 hit: Cache_Key
 hit.length = 1
 hit.text[0] = 'h'
 c.keys[0], c.valid[0] = hit, true
 other_generation, other_ok := lease_begin(&leases, 1)
 testing.expect(t, other_ok && lease_pin(&leases, 1, other_generation, 0))
 generation, ok := lease_begin(&leases, 0)
 miss := hit
 miss.text[0] = 'm'
 keys := [2]Cache_Key{miss, hit}
 pages: [2]int
 calls := 0
 testing.expect(t, ok && !cache_admit(&c, &leases, 0, generation, keys[:], pages[:], admit_fail, &calls))
 testing.expect_value(t, calls, 1)
 testing.expect(t, c.hits == 1 && c.misses == 1 && c.evictions == 0)
 testing.expect_value(t, cache_find(&c, &miss), -1)
 testing.expect_value(t, cache_find(&c, &hit), 0)
 testing.expect_value(t, leases.readers[0], u8(3))
 testing.expect(t, lease_release(&leases, 0, generation, .Preparing))
 testing.expect_value(t, leases.readers[0], u8(2))
 testing.expect(t, lease_release(&leases, 1, other_generation, .Preparing))
 testing.expect_value(t, leases.readers[0], u8(0))
}

@(test)
cache_counters_saturate :: proc(t: ^testing.T) {
 n := max(u64) - 1
 cache_count(&n)
 cache_count(&n)
 testing.expect_value(t, n, max(u64))
}
