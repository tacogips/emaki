#+test
package element_host

import "core:testing"

// Host lifecycle: admission, revisions, hide/undo, bounded retirement and isolation.

Rig :: struct {
	p:  Probe,
	rt: Renderer,
	r:  Registry,
	h:  Host,
}

rig_init :: proc(t: ^testing.T, g: ^Rig, kinds: ..string) {
	g.rt = make_renderer(&g.p)
	testing.expect_value(t, init(&g.r, context.allocator), Error.None)
	for k in kinds {
		testing.expect_value(t, register(&g.r, k, &g.rt), Error.None)
	}
	err: Error
	g.h, err = open(&g.r)
	testing.expect_value(t, err, Error.None)
}

rig_free :: proc(t: ^testing.T, g: ^Rig) {
	testing.expect_value(t, destroy(&g.r), Error.None)
	probe_free(&g.p)
}

fifo_ids :: proc(g: ^Rig) -> []u64 {
	snap, _ := inspect(&g.r, g.h)
	out := make([]u64, snap.fifo_len, context.temp_allocator)
	for i in 0 ..< snap.fifo_len {
		k, _ := snapshot_fifo(snap, i)
		out[i] = k.id
	}
	return out
}

row_serials :: proc(g: ^Rig) -> []u64 {
	snap, _ := inspect(&g.r, g.h)
	out := make([]u64, snap.rows_len, context.temp_allocator)
	for i in 0 ..< snap.rows_len {
		_, s := snapshot_row(snap, i)
		out[i] = s
	}
	return out
}

expect_ids :: proc(t: ^testing.T, got: []u64, want: []u64, loc := #caller_location) {
	testing.expect_value(t, len(got), len(want), loc)
	if len(got) == len(want) {
		for i in 0 ..< len(got) {
			testing.expect_value(t, got[i], want[i], loc)
		}
	}
}

mk :: proc(id: u64, payload := "p") -> Key {
	return Key{id, "a", payload}
}

@(test)
report_checks_revision_then_shape_then_duplicates_and_changes_nothing_on_failure :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	testing.expect_value(t, report(&g.r, g.h, 3, []Key{mk(1)}), Error.None)
	// lower revision is Stale even with malformed keys
	testing.expect_value(t, report(&g.r, g.h, 2, []Key{{1, "", ""}}), Error.Stale)
	// shapes are checked before duplicates, for the newer revision and the same one
	bad := []Key{{1, "a", ""}, {1, "", ""}}
	testing.expect_value(t, report(&g.r, g.h, 4, bad), Error.Invalid)
	testing.expect_value(t, report(&g.r, g.h, 3, bad), Error.Invalid)
	testing.expect_value(t, report(&g.r, g.h, 3, []Key{{1, "a", "\xff"}}), Error.Invalid)
	testing.expect_value(t, report(&g.r, g.h, 3, []Key{mk(1), mk(1)}), Error.Duplicate_Id)
	testing.expect_value(t, report(&g.r, g.h, 3, []Key{mk(1), mk(1, "other")}), Error.Duplicate_Id)
	snap, _ := inspect(&g.r, g.h)
	testing.expect(t, snap.has_rev)
	testing.expect_value(t, snap.rev, u64(3))
	testing.expect_value(t, snap.rows_len, 1)
	testing.expect_value(t, len(g.p.docs), 1) // failed reports notify nobody
}

@(test)
revisions_zero_ids_and_extremes :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	// unreported host: nothing is admitted and no visibility change applies
	_, err := render_element(&g.r, Context{g.h, 0, mk(0)}, small_req())
	testing.expect_value(t, err, Error.Stale)
	testing.expect_value(t, set_visible(&g.r, g.h, 0, false), Error.Stale)
	snap, _ := inspect(&g.r, g.h)
	testing.expect(t, !snap.has_rev)
	testing.expect(t, snap.visible)
	// revision 0 and id 0 are ordinary values
	testing.expect_value(t, report(&g.r, g.h, 0, []Key{mk(0)}), Error.None)
	draw_key(t, &g.r, g.h, 0, mk(0))
	testing.expect_value(t, report(&g.r, g.h, max(u64), []Key{mk(max(u64))}), Error.None)
	draw_key(t, &g.r, g.h, max(u64), mk(max(u64)))
	testing.expect_value(t, report(&g.r, g.h, max(u64) - 1, nil), Error.Stale) // unsigned compare
	testing.expect_value(t, set_visible(&g.r, g.h, max(u64) - 1, false), Error.Stale)
	_, err = render_element(&g.r, Context{g.h, 0, mk(0)}, small_req())
	testing.expect_value(t, err, Error.Stale)
	// a draw never advances the revision
	_, err = render_element(&g.r, Context{g.h, max(u64), mk(max(u64))}, small_req())
	testing.expect_value(t, err, Error.None)
	snap, _ = inspect(&g.r, g.h)
	testing.expect_value(t, snap.rev, max(u64))
}

@(test)
admission_needs_every_key_component_byte_for_byte :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a", "b")
	defer rig_free(t, &g)
	base := Key{5, "a", "a\x00b"}
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{base}), Error.None)
	variants := []Key{
		{6, "a", "a\x00b"}, // id
		{5, "b", "a\x00b"}, // kind (also a registered kind)
		{5, "a", "a\x00c"}, // equal length, unequal byte after an embedded zero
		{5, "a", "a"}, // prefix
		{5, "a", "a\x00b\x00"}, // extension
		{5, "a", "a\x00B"}, // case
	}
	for v in variants {
		_, err := render_element(&g.r, Context{g.h, 1, v}, small_req())
		testing.expect_value(t, err, Error.Stale)
	}
	testing.expect_value(t, g.p.mounts, 0)
	draw_key(t, &g.r, g.h, 1, base)
	// multibyte prefixes: "é" (two bytes) is not "e"
	testing.expect_value(t, report(&g.r, g.h, 2, []Key{{1, "a", "é"}}), Error.None)
	_, err := render_element(&g.r, Context{g.h, 2, Key{1, "a", "e"}}, small_req())
	testing.expect_value(t, err, Error.Stale)
	_, err = render_element(&g.r, Context{g.h, 2, Key{1, "a", "\xc3"}}, small_req())
	testing.expect_value(t, err, Error.Invalid) // malformed UTF-8 in a context key
}

@(test)
changed_payload_is_a_deletion_plus_a_cold_key_and_undo_restores_the_old_mount :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	k1 := mk(1, "v1")
	k2 := mk(1, "v2")
	_ = report(&g.r, g.h, 1, []Key{k1})
	draw_key(t, &g.r, g.h, 1, k1)
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{k2}), Error.None)
	testing.expect_value(t, len(g.p.hidden), 1)
	expect_ids(t, row_serials(&g), {0})
	expect_ids(t, fifo_ids(&g), {1})
	draw_key(t, &g.r, g.h, 1, k2) // cold -> second mount, serial 2
	expect_ids(t, row_serials(&g), {2})
	// undo the edit: k1 returns with its original mount, k2 is hidden in turn
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{k1}), Error.None)
	expect_ids(t, row_serials(&g), {1})
	testing.expect_value(t, len(g.p.shown), 1)
	testing.expect_value(t, g.p.shown[0], uintptr(1))
	testing.expect_value(t, g.p.mounts, 2)
	// never two copies of one complete key: the FIFO now holds only the v2 variant
	expect_ids(t, fifo_ids(&g), {1})
	snap, _ := inspect(&g.r, g.h)
	fk, fs := snapshot_fifo(snap, 0)
	testing.expect_value(t, fk.payload, "v2")
	testing.expect_value(t, fs, u64(2))
}

@(test)
cold_keys_leave_no_history_and_hidden_hosts_do_not_flap_visibility :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	_ = report(&g.r, g.h, 1, []Key{mk(1), mk(2)})
	draw_key(t, &g.r, g.h, 1, mk(1))
	testing.expect_value(t, set_visible(&g.r, g.h, 1, false), Error.None)
	testing.expect_value(t, set_visible(&g.r, g.h, 1, false), Error.None) // repeated: silent
	testing.expect_value(t, len(g.p.hidden), 1)
	// delete both while hidden: the cold key leaves nothing, the mounted one is not hidden again
	_ = report(&g.r, g.h, 1, nil)
	testing.expect_value(t, len(g.p.hidden), 1)
	expect_ids(t, fifo_ids(&g), {1})
	// undo while hidden: attached again but not shown
	_ = report(&g.r, g.h, 1, []Key{mk(1)})
	testing.expect_value(t, len(g.p.shown), 0)
	expect_ids(t, row_serials(&g), {1})
	testing.expect_value(t, set_visible(&g.r, g.h, 1, true), Error.None)
	testing.expect_value(t, set_visible(&g.r, g.h, 1, true), Error.None)
	testing.expect_value(t, len(g.p.shown), 1)
	_, err := render_element(&g.r, Context{g.h, 1, mk(1)}, small_req())
	testing.expect_value(t, err, Error.None)
}

@(test)
visibility_edges_visit_mounted_rows_in_report_order :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	_ = report(&g.r, g.h, 1, []Key{mk(3), mk(1), mk(2)})
	draw_key(t, &g.r, g.h, 1, mk(2)) // handle 1
	draw_key(t, &g.r, g.h, 1, mk(3)) // handle 2
	testing.expect_value(t, set_visible(&g.r, g.h, 1, false), Error.None)
	testing.expect_value(t, len(g.p.hidden), 2)
	// report order is 3,1,2 so id 3 (handle 2) goes first
	testing.expect_value(t, g.p.hidden[0], uintptr(2))
	testing.expect_value(t, g.p.hidden[1], uintptr(1))
	_, err := render_element(&g.r, Context{g.h, 1, mk(2)}, small_req())
	testing.expect_value(t, err, Error.Hidden)
}

@(test)
seventeen_mounted_deletions_retire_exactly_the_oldest :: proc(t: ^testing.T) {
	for n in ([]int{15, 16, 17, 40}) {
		g: Rig
		rig_init(t, &g, "a")
		keys := make([]Key, n, context.temp_allocator)
		for i in 0 ..< n {
			keys[i] = mk(u64(i))
		}
		_ = report(&g.r, g.h, 1, keys)
		for k in keys {
			draw_key(t, &g.r, g.h, 1, k)
		}
		testing.expect_value(t, report(&g.r, g.h, 1, nil), Error.None)
		excess := max(0, n - TOMBSTONES)
		want_ret := make([]u64, excess, context.temp_allocator)
		for i in 0 ..< excess {
			want_ret[i] = u64(i)
		}
		expect_ids(t, retired_ids(&g.p), want_ret)
		want_fifo := make([]u64, n - excess, context.temp_allocator)
		for i in 0 ..< len(want_fifo) {
			want_fifo[i] = u64(excess + i)
		}
		expect_ids(t, fifo_ids(&g), want_fifo)
		// every deleted mount was hidden exactly once, in report order
		testing.expect_value(t, len(g.p.hidden), n)
		testing.expect_value(t, destroy(&g.r), Error.None)
		testing.expect_value(t, len(g.p.retired), n) // teardown retires the rest, each once
		probe_free(&g.p)
	}
}

@(test)
simultaneous_restoration_and_eviction_keeps_the_restored_mount :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	first: [16]Key
	for i in 0 ..< 16 {
		first[i] = mk(u64(i))
	}
	_ = report(&g.r, g.h, 1, first[:])
	for k in first {
		draw_key(t, &g.r, g.h, 1, k)
	}
	live := []Key{mk(100), mk(101)}
	_ = report(&g.r, g.h, 1, live) // 16 tombstones, nothing evicted yet
	testing.expect_value(t, len(g.p.retired), 0)
	draw_key(t, &g.r, g.h, 1, live[0]) // handle 17
	draw_key(t, &g.r, g.h, 1, live[1]) // handle 18
	clear(&g.p.hidden)
	// restore the oldest tombstone and delete both live mounts in one report
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{mk(0)}), Error.None)
	expect_ids(t, retired_ids(&g.p), {1}) // the second oldest, not the restored one
	expect_ids(t, fifo_ids(&g), {2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 100, 101})
	expect_ids(t, row_serials(&g), {1})
	testing.expect_value(t, len(g.p.hidden), 2)
	testing.expect_value(t, g.p.hidden[0], uintptr(17))
	testing.expect_value(t, g.p.hidden[1], uintptr(18))
	testing.expect_value(t, len(g.p.shown), 1)
	testing.expect_value(t, g.p.shown[0], uintptr(1))
}

@(test)
revision_change_retires_rows_then_fifo_and_starts_cold :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	_ = report(&g.r, g.h, 1, []Key{mk(1), mk(2), mk(3)})
	for i in 1 ..= 3 {
		draw_key(t, &g.r, g.h, 1, mk(u64(i)))
	}
	_ = report(&g.r, g.h, 1, []Key{mk(1), mk(2)}) // 3 hidden in the FIFO
	hidden_before := len(g.p.hidden)
	shown_before := len(g.p.shown)
	// byte-identical keys at a higher revision are still entirely cold
	testing.expect_value(t, report(&g.r, g.h, 2, []Key{mk(1), mk(2)}), Error.None)
	expect_ids(t, retired_ids(&g.p), {1, 2, 3})
	testing.expect_value(t, len(g.p.hidden), hidden_before) // retired without hide or reuse
	testing.expect_value(t, len(g.p.shown), shown_before)
	expect_ids(t, row_serials(&g), {0, 0})
	expect_ids(t, fifo_ids(&g), {})
	// the old revision can no longer be drawn or revived
	_, err := render_element(&g.r, Context{g.h, 1, mk(1)}, small_req())
	testing.expect_value(t, err, Error.Stale)
	// the per-host mount counter never resets
	draw_key(t, &g.r, g.h, 2, mk(1))
	expect_ids(t, row_serials(&g), {4, 0})
	// an empty replacement retires everything and reports the empty set
	testing.expect_value(t, report(&g.r, g.h, 3, nil), Error.None)
	testing.expect_value(t, len(g.p.retired), 4)
	testing.expect_value(t, g.p.docs[len(g.p.docs) - 1], u64(3))
}

@(test)
release_retires_in_report_order_then_fifo_and_is_terminal :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	_ = report(&g.r, g.h, 1, []Key{mk(1), mk(2), mk(3)})
	for i in 1 ..= 3 {
		draw_key(t, &g.r, g.h, 1, mk(u64(i)))
	}
	_ = report(&g.r, g.h, 1, []Key{mk(2), mk(1)}) // rows [2,1]; FIFO [3]
	testing.expect_value(t, release(&g.r, g.h), Error.None)
	expect_ids(t, retired_ids(&g.p), {2, 1, 3})
	testing.expect_value(t, g.p.released, 1)
	testing.expect_value(t, release(&g.r, g.h), Error.Stale)
	testing.expect_value(t, report(&g.r, g.h, 9, nil), Error.Stale)
	testing.expect_value(t, set_visible(&g.r, g.h, 1, true), Error.Stale)
	_, err := render_element(&g.r, Context{g.h, 1, mk(1)}, small_req())
	testing.expect_value(t, err, Error.Stale)
	testing.expect_value(t, g.p.released, 1)
	testing.expect_value(t, len(g.p.retired), 3)
	// a reopened host gets a fresh serial and the old token stays dead
	h2, oerr := open(&g.r)
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, h2.serial, g.h.serial + 1)
	testing.expect_value(t, report(&g.r, g.h, 1, nil), Error.Stale)
	testing.expect_value(t, release(&g.r, h2), Error.None)
	rig_free(t, &g)
}

@(test)
two_hosts_are_isolated_even_with_identical_ids_and_bytes :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	h2, _ := open(&g.r)
	k := mk(1, "same")
	_ = report(&g.r, g.h, 1, []Key{k})
	testing.expect_value(t, report(&g.r, h2, 7, nil), Error.None)
	// the second host reported nothing, so the key is not admitted there
	_, err := render_element(&g.r, Context{h2, 7, k}, small_req())
	testing.expect_value(t, err, Error.Stale)
	_, err = render_element(&g.r, Context{h2, 1, k}, small_req())
	testing.expect_value(t, err, Error.Stale)
	_ = report(&g.r, h2, 8, []Key{k})
	draw_key(t, &g.r, g.h, 1, k)
	draw_key(t, &g.r, h2, 8, k)
	testing.expect_value(t, g.p.mounts, 2)
	snap2, _ := inspect(&g.r, h2)
	_, s2 := snapshot_row(snap2, 0)
	testing.expect_value(t, s2, u64(1)) // per-host counters
	testing.expect_value(t, set_visible(&g.r, h2, 8, false), Error.None)
	_, err = render_element(&g.r, Context{g.h, 1, k}, small_req())
	testing.expect_value(t, err, Error.None) // still visible on the first host
	testing.expect_value(t, release(&g.r, h2), Error.None)
	testing.expect_value(t, len(g.p.retired), 1)
	draw_key(t, &g.r, g.h, 1, k)
}

@(test)
reported_bytes_are_copied_from_mutable_caller_buffers :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	buf := [4]u8{'a', 'b', 'c', 'd'}
	k := Key{1, "a", string(buf[:])}
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{k}), Error.None)
	buf[0] = 'X'
	_, err := render_element(&g.r, Context{g.h, 1, Key{1, "a", "abcd"}}, small_req())
	testing.expect_value(t, err, Error.None)
	_, err = render_element(&g.r, Context{g.h, 1, Key{1, "a", "Xbcd"}}, small_req())
	testing.expect_value(t, err, Error.Stale)
	snap, _ := inspect(&g.r, g.h)
	row, _ := snapshot_row(snap, 0)
	testing.expect_value(t, row.payload, "abcd")
}

@(test)
unique_id_churn_retains_at_most_sixteen_tombstones :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	for i in 0 ..< 100 {
		k := mk(u64(i), "churn")
		testing.expect_value(t, report(&g.r, g.h, 1, []Key{k}), Error.None)
		draw_key(t, &g.r, g.h, 1, k)
		snap, _ := inspect(&g.r, g.h)
		testing.expect(t, snap.fifo_len <= TOMBSTONES)
	}
	testing.expect_value(t, len(g.p.retired), 100 - 1 - TOMBSTONES)
	testing.expect_value(t, report(&g.r, g.h, 2, nil), Error.None)
	testing.expect_value(t, len(g.p.retired), 100)
	seen := make([]bool, 101, context.temp_allocator)
	for h in g.p.retired {
		testing.expect(t, !seen[int(h)], "handle retired twice")
		seen[int(h)] = true
	}
}

@(test)
large_report_then_empty_report_frees_everything :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	keys := make([]Key, 500, context.temp_allocator)
	for i in 0 ..< len(keys) {
		keys[i] = mk(u64(i), "a long payload that is owned individually per key")
	}
	testing.expect_value(t, report(&g.r, g.h, 1, keys), Error.None)
	testing.expect_value(t, report(&g.r, g.h, 1, nil), Error.None) // cold keys leave no history
	snap, _ := inspect(&g.r, g.h)
	testing.expect_value(t, snap.rows_len, 0)
	testing.expect_value(t, snap.fifo_len, 0)
}
