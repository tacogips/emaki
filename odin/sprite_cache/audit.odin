#+build darwin
package emaki_sprite_cache

// Slow explicit audit, never part of a timed operation. It re-derives every structural
// property from the raw cells instead of trusting lookup: link reciprocity, bucket
// placement, key uniqueness, dense/free partition, marker suffix versus stamps, pin sums and
// byte totals. Every traversal is bounded.

verify_invariants :: proc(c: ^Cache) -> (ok: bool, why: string) {
	if c == nil || !c.ready {
		return false, "cache is not ready"
	}
	capacity := c.limits.capacity
	if len(c.cells) != capacity + 1 || len(c.buckets) != 2 * capacity || len(c.dense) != capacity {
		return false, "slab lengths"
	}
	live := len(c.entries)
	if live < 0 || live > capacity {
		return false, "live count outside capacity"
	}
	if raw_data(c.entries) != raw_data(c.dense) {
		return false, "entries is not the dense prefix"
	}
	if c.bytes < 0 || c.bytes > c.limits.max_bytes {
		return false, "retained bytes outside the limit"
	}

	// Dense slice and live cells are a bijection.
	live_cells := 0
	bytes_sum := 0
	pins_sum := u64(0)
	for i in 0 ..< capacity {
		cell := &c.cells[i]
		if !cell.live {
			continue
		}
		live_cells += 1
		if cell.live_index < 0 || cell.live_index >= live || c.entries[cell.live_index] != &cell.entry {
			return false, "live cell is not at its dense index"
		}
		if cell.bytes < 0 {
			return false, "negative charge"
		}
		bytes_sum += cell.bytes
		if !key_valid(Key{text = cell.text, size = cell.size, rgba = cell.rgba, scale = cell.scale, flags = cell.flags}) {
			return false, "live key is invalid"
		}
		if cell.hash != hash_of(c, Key{text = cell.text, size = cell.size, rgba = cell.rgba, scale = cell.scale, flags = cell.flags}) {
			return false, "stored hash differs from the key"
		}
		row_sum := u64(0)
		if c.policy.mode == .Slots {
			if len(cell.pins) != c.policy.slots {
				return false, "pin row length"
			}
			for p in cell.pins {
				row_sum += u64(p)
			}
		} else if cell.pins != nil || cell.total != 0 {
			return false, "frame cell has pins"
		}
		if row_sum != u64(cell.total) {
			return false, "cell pin total differs from its row"
		}
		pins_sum += row_sum
	}
	if live_cells != live {
		return false, "live cell count differs from entries"
	}
	for i in 0 ..< live {
		e := c.entries[i]
		if e == nil {
			return false, "nil dense entry"
		}
		at, found := entry_cell(c, e)
		if !found || c.cells[at].live_index != i {
			return false, "dense entry does not map to its cell"
		}
	}
	if bytes_sum != c.bytes {
		return false, "retained bytes differ from the sum of charges"
	}
	if pins_sum != u64(c.total_pins) {
		return false, "aggregate pins differ from the sum of rows"
	}
	if c.policy.mode == .Frame && c.total_pins != 0 {
		return false, "frame mode holds slot pins"
	}

	// Free list: exactly the non-live cells, no cycle.
	free_count := 0
	for i := c.free_head; i != -1; i = c.cells[i].next_free {
		if i < 0 || i >= capacity || c.cells[i].live {
			return false, "free list holds a live or foreign cell"
		}
		free_count += 1
		if free_count > capacity {
			return false, "free list cycle"
		}
	}
	if free_count + live != capacity {
		return false, "free and live cells do not partition the slab"
	}

	// Recency list: reciprocal links, every live cell once, the marker iff a frame is active.
	marker_linked := c.phase != .Idle
	want := live + (1 if marker_linked else 0)
	seen := 0
	prev := -1
	seen_marker := false
	suffix_after_marker := 0
	for i := c.lhead; i != -1; i = c.cells[i].lnext {
		if i < 0 || i > capacity {
			return false, "recency link outside the slab"
		}
		seen += 1
		if seen > want {
			return false, "recency list longer than its members"
		}
		cell := &c.cells[i]
		if cell.lprev != prev {
			return false, "recency links are not reciprocal"
		}
		if i == c.marker {
			if !marker_linked || seen_marker {
				return false, "marker linked outside an active frame"
			}
			seen_marker = true
		} else {
			if !cell.live {
				return false, "recency list holds a free cell"
			}
			if seen_marker {
				suffix_after_marker += 1
				if c.policy.mode != .Frame || cell.stamp != c.active {
					return false, "entry after the marker is not stamped"
				}
			}
		}
		prev = i
	}
	if prev != c.ltail {
		return false, "recency tail"
	}
	if seen != want || (marker_linked && !seen_marker) {
		return false, "recency list misses members"
	}
	if c.policy.mode == .Frame {
		stamped := 0
		for i in 0 ..< capacity {
			cell := &c.cells[i]
			if cell.live && c.active != 0 && cell.stamp == c.active {
				stamped += 1
			}
		}
		if stamped != suffix_after_marker {
			return false, "stamped entries differ from the marker suffix"
		}
		if (c.phase == .Idle) != (c.active == 0) {
			return false, "active id does not match the phase"
		}
		if c.active > c.last_id {
			return false, "active id beyond the last id"
		}
	} else if c.phase != .Idle || c.active != 0 || c.last_id != 0 {
		return false, "slot mode holds frame state"
	}

	// Buckets: each live cell once, in the bucket of its hash, no duplicate key in a chain.
	chained := 0
	for b in 0 ..< len(c.buckets) {
		prev_cell := -1
		steps := 0
		for i := c.buckets[b]; i != -1; i = c.cells[i].bnext {
			if i < 0 || i >= capacity || !c.cells[i].live {
				return false, "bucket chain holds a free or foreign cell"
			}
			steps += 1
			if steps > live {
				return false, "bucket chain cycle"
			}
			cell := &c.cells[i]
			if cell.bprev != prev_cell {
				return false, "bucket links are not reciprocal"
			}
			if bucket_of(c, cell.hash) != b {
				return false, "cell is in the wrong bucket"
			}
			inner := 0
			for j := cell.bnext; j != -1; j = c.cells[j].bnext {
				inner += 1
				if j < 0 || j >= capacity || inner > live {
					return false, "bucket chain leaves the slab or cycles"
				}
				if c.cells[j].hash == cell.hash && key_equal(&c.cells[j].entry, Key{text = cell.text, size = cell.size, rgba = cell.rgba, scale = cell.scale, flags = cell.flags}) {
					return false, "duplicate key in a chain"
				}
			}
			prev_cell = i
			chained += 1
		}
	}
	if chained != live {
		return false, "bucket chains do not hold every live cell once"
	}
	return true, ""
}
