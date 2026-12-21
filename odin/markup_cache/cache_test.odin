#+test
package markup_cache

// Budget policy and single-threaded behavior. Real-thread behavior is in
// concurrency_test.odin, Rust fixtures in fixtures_test.odin, fault injection in
// fault_test.odin.

import "core:strings"
import "core:sync"
import "core:testing"
import m "../markup"

// ---- budget policy -------------------------------------------------------------

@(test)
budget_rejects_oversized_without_eviction :: proc(t: ^testing.T) {
	p := plan_admit(PRODUCTION_LIMITS, {5, 6}, 11, MAX_ENTRY_BYTES + 1)
	testing.expect(t, !p.ok)
	p = plan_admit(PRODUCTION_LIMITS, {}, 0, MAX_ENTRY_BYTES)
	testing.expect(t, p.ok && p.drops == 0)
	p = plan_admit(PRODUCTION_LIMITS, {}, 0, MAX_ENTRY_BYTES - 1)
	testing.expect(t, p.ok && p.drops == 0)
}

@(test)
budget_total_eviction_matches_rust_fixture :: proc(t: ^testing.T) {
	E :: MAX_ENTRY_BYTES
	// a,b at E fill T; c of 1 evicts a only.
	p := plan_admit(PRODUCTION_LIMITS, {E, E}, 2 * E, 1)
	testing.expect_value(t, p, Plan{ok = true, drops = 1})
	// T-1 used leaves room for exactly 1.
	p = plan_admit(PRODUCTION_LIMITS, {E, E - 1}, 2 * E - 1, 1)
	testing.expect_value(t, p, Plan{ok = true, drops = 0})
	// T-1 used and 2 requested evicts exactly the head.
	p = plan_admit(PRODUCTION_LIMITS, {E, E - 1}, 2 * E - 1, 2)
	testing.expect_value(t, p, Plan{ok = true, drops = 1})
}

@(test)
budget_count_cap_with_zero_cost_entries :: proc(t: ^testing.T) {
	zeros: [MAX_ENTRIES]int
	p := plan_admit(PRODUCTION_LIMITS, zeros[:], 0, 0)
	testing.expect_value(t, p, Plan{ok = true, drops = 1})
	p = plan_admit(PRODUCTION_LIMITS, zeros[:MAX_ENTRIES - 1], 0, 0)
	testing.expect_value(t, p, Plan{ok = true, drops = 0})
	// Several zero heads in front of two large pages are all dropped when needed.
	p = plan_admit(PRODUCTION_LIMITS, {0, 0, 0, MAX_ENTRY_BYTES, MAX_ENTRY_BYTES}, 2 * MAX_ENTRY_BYTES, 1)
	testing.expect_value(t, p, Plan{ok = true, drops = 4})
}

@(test)
budget_fails_closed_on_inconsistent_input :: proc(t: ^testing.T) {
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {10}, 5, 1).ok) // head > bytes
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {}, -1, 0).ok)
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {}, 0, -1).ok)
	testing.expect(t, !plan_admit(Limits{count = 0, entry = 1, total = 1}, {}, 0, 0).ok)
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {}, max(int), 1).ok)
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {1, -1}, 0, 0).ok)
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {}, 0, max(int)).ok)
	// An already-invalid entry must not be preserved or used to plan eviction.
	testing.expect(t, !plan_admit(PRODUCTION_LIMITS, {MAX_ENTRY_BYTES + 1}, MAX_ENTRY_BYTES + 1, 0).ok)
}

@(test)
budget_charge_fold_is_checked :: proc(t: ^testing.T) {
	s, ok := charge_of({9, 18}, 27)
	testing.expect(t, ok && s == 27)
	_, ok = charge_of({9, 19}, 27)
	testing.expect(t, !ok)
	_, ok = charge_of({-1}, 27)
	testing.expect(t, !ok)
	_, ok = charge_of({max(int), max(int)}, max(int))
	testing.expect(t, !ok)
	s, ok = charge_of({}, 0)
	testing.expect(t, ok && s == 0)
	_, ok = charge_of({}, -1)
	testing.expect(t, !ok)
}

@(test)
garbage_batch_retains_each_owner_at_capacity :: proc(t: ^testing.T) {
	g: Garbage
	entries: [MAX_ENTRIES + 2]Entry
	garbage_add(&g, nil)
	testing.expect_value(t, g.n, 0)
	for i in 0 ..< len(entries) {
		garbage_add(&g, &entries[i])
	}
	testing.expect_value(t, g.n, len(entries))
	for i in 0 ..< len(entries) {
		testing.expect(t, g.items[i] == &entries[i])
	}
}

@(test)
reader_pin_release_preserves_index_and_retired_owner :: proc(t: ^testing.T) {
	st: State
	g: Garbage
	e := Entry{refs = 1, indexed = true}
	testing.expect(t, pin(&st, &e))
	testing.expect(t, pin(&st, &e))
	testing.expect(t, st.pins == 2 && e.refs == 3)
	unpin(&st, &g, &e)
	testing.expect(t, st.pins == 1 && e.refs == 2 && g.n == 0)
	e.indexed = false
	unref(&g, &e) // eviction drops the index reference, leaving the reader
	testing.expect(t, st.pins == 1 && e.refs == 1 && g.n == 0)
	unpin(&st, &g, &e)
	testing.expect(t, st.pins == 0 && e.refs == 0 && g.n == 1 && g.items[0] == &e)
}

// ---- lookups ---------------------------------------------------------------------

@(test)
flight_preparation_obeys_cancellation_and_ownership :: proc(t: ^testing.T) {
	st: State
	f := elect(&st, Key{text = "borrowed"})
	if !testing.expect(t, f != nil) {return}
	cand := Entry{key = Key{text = "owned"}}
	testing.expect_value(t, prepare_flight(f, nil), Failure.Out_Of_Memory)
	testing.expect_value(t, f.key.text, "borrowed")
	testing.expect_value(t, prepare_flight(f, &cand), Failure.None)
	testing.expect_value(t, f.key.text, "owned")
	cancel_pending(&st, .Cancelled)
	cand.key.text = "different"
	testing.expect_value(t, prepare_flight(f, &cand), Failure.Cancelled)
	testing.expect_value(t, prepare_flight(f, nil), Failure.Cancelled)
	testing.expect_value(t, f.key.text, "owned")
	st.active = nil
	leave_flight(f)
}

@(test)
flight_cancelled_before_preparation_keeps_borrowed_key :: proc(t: ^testing.T) {
	reasons := [2]Failure{.Cancelled, .Closed}
	for reason in reasons {
		st: State
		f := elect(&st, Key{text = "borrowed"})
		if !testing.expect(t, f != nil) {return}
		attach(f)
		cancel_pending(&st, reason)
		cand := Entry{key = Key{text = "candidate"}}
		testing.expect_value(t, prepare_flight(f, &cand), reason)
		testing.expect_value(t, prepare_flight(f, nil), reason)
		testing.expect_value(t, f.key.text, "borrowed")
		entry, _, failure := deliver_flight(f)
		testing.expect(t, entry == nil && failure == reason && f.refs == 1 && f.used)
		st.active = nil
		leave_flight(f)
		testing.expect(t, !f.used)
	}
}

@(test)
flight_delivery_transfers_terminal_decision :: proc(t: ^testing.T) {
	e: Entry
	f := Flight{used = true, refs = 1, entry = &e, status = .Pages}
	entry, status, failure := deliver_flight(&f)
	testing.expect(t, entry == nil && failure == .Busy && f.used && f.refs == 1)
	f.decision = .Done
	entry, status, failure = deliver_flight(&f)
	testing.expect(t, entry == &e && status == .Pages && failure == .None && !f.used)
	f = Flight{used = true, refs = 1, decision = .Failed, failure = .Cancelled}
	entry, _, failure = deliver_flight(&f)
	testing.expect(t, entry == nil && failure == .Cancelled && !f.used)
}

@(test)
flight_reservation_retains_attached_readers :: proc(t: ^testing.T) {
	st: State
	st.epoch = 7
	first := elect(&st, Key{text = "first"})
	if !testing.expect(t, first != nil) {return}
	testing.expect(t, elect(&st, Key{text = "other"}) == nil)
	attach(first)
	first.decision = .Done
	st.active = nil
	leave_flight(first) // leader leaves while the attached reader is delayed
	second := elect(&st, Key{text = "second"})
	if !testing.expect(t, second != nil) {return}
	testing.expect(t, first != second && first.used && first.refs == 1)
	testing.expect(t, first.decision == .Done && first.epoch == 7)
	leave_flight(first)
	testing.expect(t, !first.used && second.used)
	st.active = nil
	leave_flight(second)
}

@(test)
warm_hit_does_not_call_host_and_results_are_independent :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	r1, f1 := render(&c, &d, 0, p)
	testing.expect_value(t, f1, Failure.None)
	r2, f2 := render(&c, &d, 0, p)
	testing.expect_value(t, f2, Failure.None)
	testing.expect_value(t, h.calls, 1)
	k1, _ := marker_of(&r1)
	k2, _ := marker_of(&r2)
	testing.expect_value(t, k1, u8(2))
	testing.expect_value(t, k2, u8(2))
	v := m.view(&r1)
	testing.expect(t, raw_data(v.pages[0].png) != raw_data(m.view(&r2).pages[0].png))
	v.pages[0].png[8] = 99 // mutate one owner
	r3, _ := render(&c, &d, 0, p)
	k3, _ := marker_of(&r3)
	testing.expect_value(t, k3, u8(2))
	m.result_destroy(&r1)
	m.result_destroy(&r2)
	m.result_destroy(&r3)
	testing.expect_value(t, c.state.pins, 0)
}

@(test)
key_fields_select_distinct_entries :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	// Equal body "x", equal syntax, different placement: inline then display.
	d, dok := parse1(t, "$`x`\n\n$$`x`\n", .Djot)
	if !dok {return}
	defer m.destroy(&d)
	rs := m.requests(&d)
	if !testing.expect_value(t, len(rs), 2) {return}
	testing.expect_value(t, rs[0].text, "x")
	testing.expect_value(t, rs[1].text, "x")
	h := Host {
		marker = 2,
		status = .Pages,
	}
	base := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	expect_calls :: proc(t: ^testing.T, c: ^Cache, d: ^m.Document, i: int, p: Provider, h: ^Host, want: int, what: string) {
		r, f := render(c, d, i, p)
		testing.expect_value(t, f, Failure.None)
		m.result_destroy(&r)
		testing.expect_value(t, h.calls, want)
		testing.expect(t, true, what)
	}
	expect_calls(t, &c, &d, 0, base, &h, 1, "inline cold")
	expect_calls(t, &c, &d, 1, base, &h, 2, "placement differs: display is a new key")
	expect_calls(t, &c, &d, 0, base, &h, 2, "inline warm")
	expect_calls(t, &c, &d, 1, base, &h, 2, "display warm")
	g2 := base
	g2.generation = 2
	expect_calls(t, &c, &d, 0, g2, &h, 3, "generation differs")
	i2 := base
	i2.identity = 2
	expect_calls(t, &c, &d, 0, i2, &h, 4, "identity differs")
	// A provider with an inline callback routes the inline request there: another key.
	hi := Host {
		marker = 7,
		status = .Text,
		text   = "formula",
	}
	both := Provider {
		identity    = 1,
		generation  = 1,
		data        = &hi,
		inline_math = host_invoke,
		typeset     = host_invoke,
	}
	r, f := render(&c, &d, 0, both)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Text)
	testing.expect_value(t, m.view(&r).text, "formula")
	m.result_destroy(&r)
	testing.expect_value(t, hi.calls, 1)
	// Display is not inline-routed: that key is still the typeset one.
	r, f = render(&c, &d, 1, both)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
	testing.expect_value(t, hi.calls, 1)
}

@(test)
syntaxes_and_placements_are_all_reached :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	sources := [?]struct {
		src: string,
		f:   m.Format,
	}{{DJOT_EMBEDS, .Djot}, {"= Test", .Typst}, {"\\section{A}", .Latex}}
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	seen_syntax: [m.Syntax]bool
	seen_place: [m.Placement]bool
	total := 0
	for s in sources {
		d, dok := parse1(t, s.src, s.f)
		if !dok {return}
		defer m.destroy(&d)
		for rq, i in m.requests(&d) {
			seen_syntax[rq.syntax] = true
			seen_place[rq.placement] = true
			r, f := render(&c, &d, i, p)
			testing.expect_value(t, f, Failure.None)
			testing.expect_value(t, m.view(&r).status, m.Status.Pages)
			m.result_destroy(&r)
			total += 1
		}
	}
	for s in m.Syntax {
		testing.expect(t, seen_syntax[s], "syntax reached")
	}
	for pl in m.Placement {
		testing.expect(t, seen_place[pl], "placement reached")
	}
	testing.expect_value(t, h.calls, total)
}

@(test)
rejected_is_cached_and_temporary_is_not :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Worker_Failed,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	for _ in 0 ..< 2 {
		r, f := render(&c, &d, 0, p)
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
		testing.expect_value(t, m.view(&r).text, "a") // the caller's own fallback
		m.result_destroy(&r)
	}
	testing.expect_value(t, h.calls, 1)

	h2 := Host {
		outcome = .Temporary,
	}
	p2 := Provider {
		identity   = 2,
		generation = 1,
		data       = &h2,
		typeset    = host_invoke,
	}
	for _ in 0 ..< 2 {
		r, f := render(&c, &d, 0, p2)
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Unsupported)
		m.result_destroy(&r)
	}
	testing.expect_value(t, h2.calls, 2)
	testing.expect_value(t, c.state.count, 1) // only the Rejected entry was indexed
}

@(test)
failures_are_cached_per_syntax :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	typ, ok1 := parse1(t, "invalid", .Typst)
	if !ok1 {return}
	defer m.destroy(&typ)
	lat, ok2 := parse1(t, "invalid", .Latex)
	if !ok2 {return}
	defer m.destroy(&lat)
	bad := Host {
		outcome = .Worker_Failed,
	}
	good := Host {
		marker = 2,
		status = .Pages,
	}
	pbad := Provider {
		identity   = 1,
		generation = 1,
		data       = &bad,
		typeset    = host_invoke,
	}
	pgood := Provider {
		identity   = 1,
		generation = 1,
		data       = &good,
		typeset    = host_invoke,
	}
	for _ in 0 ..< 2 {
		r, f := render(&c, &typ, 0, pbad)
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
		m.result_destroy(&r)
	}
	testing.expect_value(t, bad.calls, 1)
	// The same bytes under the other syntax are a different key and succeed.
	r, f := render(&c, &lat, 0, pgood)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
	testing.expect_value(t, good.calls, 1)
	// The cached Typst failure is not replaced by a later successful provider.
	r, f = render(&c, &typ, 0, pgood)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
	m.result_destroy(&r)
	testing.expect_value(t, good.calls, 1)
}

@(test)
cancellation_frees_the_slot :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Cancelled,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	r, f := render(&c, &d, 0, p)
	testing.expect_value(t, f, Failure.Cancelled)
	testing.expect(t, r.storage == nil)
	testing.expect(t, c.state.active == nil)
	testing.expect_value(t, c.state.count, 0)
	h.outcome = .Reply
	h.marker = 3
	h.status = .Pages
	r, f = render(&c, &d, 0, p)
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 2)
}

@(test)
malformed_replies_are_cached_status_only_and_match_direct_render :: proc(t: ^testing.T) {
	bad_sig := [9]u8{1, 2, 3, 4, 5, 6, 7, 8, 9}
	good := PNG
	zero_dim := [1]m.Page{{png = good[:], width = 0, height = 3}}
	bad_png := [1]m.Page{{png = bad_sig[:], width = 4, height = 3}}
	ok_page := [1]m.Page{{png = good[:], width = 4, height = 3}}
	cases := [?]m.Reply {
		{status = .Text, text = "x"}, // text on the typeset route
		{status = .Pages, pages = bad_png[:]},
		{status = .Pages, pages = zero_dim[:]},
		{status = .Pages, text = "t", pages = ok_page[:]},
		{status = .Pages},
		{status = .Invalid_Result},
		{status = .Limited},
		{status = .Unsupported},
		{status = .Rejected, text = "ignored"},
	}
	for rep in cases {
		c, ok := new_cache(t)
		if !ok {return}
		d, dok := parse1(t, "a")
		if !dok {
			destroy(&c)
			return
		}
		h := Host {
			use_reply = true,
			reply     = rep,
		}
		p := Provider {
			identity   = 1,
			generation = 1,
			data       = &h,
			typeset    = host_invoke,
		}
		want, werr := m.render(&d, 0, m.Provider{data = &h, typeset = plain_reply}, context.allocator)
		testing.expect_value(t, werr, m.Error.None)
		for _ in 0 ..< 2 {
			r, f := render(&c, &d, 0, p)
			testing.expect_value(t, f, Failure.None)
			testing.expect(t, same_reply(m.view(&r), m.view(&want)), "cached result equals direct render")
			m.result_destroy(&r)
		}
		testing.expect_value(t, h.calls, 2) // one direct call plus one cached miss
		m.result_destroy(&want)
		m.destroy(&d)
		testing.expect_value(t, destroy(&c), Failure.None)
	}
}

@(test)
reuse_is_anchor_independent_and_survives_document_destruction :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	h := Host {
		marker = 5,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	d1, ok1 := parse1(t, "= A\n")
	if !ok1 {return}
	r1, f1 := render(&c, &d1, 0, p)
	testing.expect_value(t, f1, Failure.None)
	m.result_destroy(&r1)
	m.destroy(&d1) // the first document and its buffers are gone
	h.png = {}
	h.pages = {}
	d2, ok2 := parse1(t, "= A\n")
	if !ok2 {return}
	defer m.destroy(&d2)
	r2, f2 := render(&c, &d2, 0, p)
	testing.expect_value(t, f2, Failure.None)
	mk, _ := marker_of(&r2)
	testing.expect_value(t, mk, u8(5))
	m.result_destroy(&r2)
	testing.expect_value(t, h.calls, 1)

	// Equal request bytes in a quote and in plain text: one entry, each caller keeps its own fallback.
	hr := Host {
		outcome = .Worker_Failed,
	}
	pr := Provider {
		identity   = 2,
		generation = 1,
		data       = &hr,
		typeset    = host_invoke,
	}
	q, okq := parse1(t, "> ::: typst\n> #rect(\n> :::\n", .Djot)
	if !okq {return}
	defer m.destroy(&q)
	pl, okp := parse1(t, "::: typst\n#rect(\n:::\n", .Djot)
	if !okp {return}
	defer m.destroy(&pl)
	rq, fq := render(&c, &q, 0, pr)
	testing.expect_value(t, fq, Failure.None)
	m.result_destroy(&rq)
	rp, fp := render(&c, &pl, 0, pr)
	testing.expect_value(t, fp, Failure.None)
	testing.expect_value(t, hr.calls, 1)
	direct, derr := m.render(&pl, 0, m.Provider{data = &hr, typeset = plain_reply}, context.allocator)
	testing.expect_value(t, derr, m.Error.None)
	testing.expect(t, same_reply(m.view(&rp), m.view(&direct)), "fallback is the caller's own")
	m.result_destroy(&rp)
	m.result_destroy(&direct)
}

@(test)
preflight_limits_bypass_the_cache :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	for i in 0 ..< m.MAX_RENDER_REQUESTS + 2 {
		strings.write_string(&b, "::: typst\nx")
		strings.write_int(&b, i)
		strings.write_string(&b, "\n:::\n\n")
	}
	d, dok := parse1(t, strings.to_string(b), .Djot)
	if !dok {return}
	defer m.destroy(&d)
	if !testing.expect_value(t, len(m.requests(&d)), m.MAX_RENDER_REQUESTS + 2) {return}
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	for i in m.MAX_RENDER_REQUESTS ..< m.MAX_RENDER_REQUESTS + 2 {
		r, f := render(&c, &d, i, p)
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, m.view(&r).status, m.Status.Limited)
		m.result_destroy(&r)
	}
	testing.expect_value(t, h.calls, 0)
	testing.expect_value(t, c.state.count, 0)
	r, f := render(&c, &d, m.MAX_RENDER_REQUESTS - 1, p) // the 64th request still reaches the host
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 1)

	// A body over the limit is Limited before any lookup.
	long := make([]u8, m.MAX_RENDER_BODY_BYTES + 1)
	defer delete(long)
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	dl, lok := parse1(t, string(long), .Typst)
	if !lok {return}
	defer m.destroy(&dl)
	r, f = render(&c, &dl, 0, p)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Limited)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 1)
}

@(test)
absent_callbacks_are_unsupported_without_retry :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	r, f := render(&c, &d, 0, Provider{identity = 1, generation = 1})
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Unsupported)
	testing.expect_value(t, m.view(&r).text, "a")
	m.result_destroy(&r)
	testing.expect_value(t, c.state.count, 0)
	// Only an inline callback: a standalone request has no route and is not retried.
	h := Host {
		marker = 2,
		status = .Pages,
	}
	r, f = render(&c, &d, 0, Provider{identity = 1, generation = 1, data = &h, inline_math = host_invoke})
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Unsupported)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 0)
}

// ---- lifecycle -------------------------------------------------------------------

// Each independent owner prevents destruction, including a physically active
// flight whose logical decision has already been cancelled.
@(test)
drain_requires_all_owners_to_leave :: proc(t: ^testing.T) {
	st: State
	testing.expect(t, drained(&st))
	st.ops = 1
	testing.expect(t, !drained(&st))
	st.ops = 0
	f := elect(&st, Key{text = "pending"})
	if !testing.expect(t, f != nil) {return}
	cancel_pending(&st, .Cancelled)
	testing.expect(t, !drained(&st))
	st.active = nil
	leave_flight(f)
	st.pins = 1
	testing.expect(t, !drained(&st))
	st.pins = 0
	testing.expect(t, drained(&st))
}

@(test)
invalidate_forces_recompute_and_lifecycle_errors :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	r, _ := render(&c, &d, 0, p)
	m.result_destroy(&r)
	testing.expect_value(t, invalidate(&c), Failure.None)
	testing.expect_value(t, invalidate(&c), Failure.None) // repeated clears are harmless
	testing.expect_value(t, c.state.count, 0)
	testing.expect_value(t, c.state.bytes, 0)
	r, _ = render(&c, &d, 0, p)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 2)
	_, f := render(&c, &d, 5, p)
	testing.expect_value(t, f, Failure.Bad_Index)
	_, f = render(&c, &d, -1, p)
	testing.expect_value(t, f, Failure.Bad_Index)
	testing.expect_value(t, init(&c, context.allocator), Failure.Busy)
	close(&c)
	close(&c)
	_, f = render(&c, &d, 0, p)
	testing.expect_value(t, f, Failure.Closed)
	testing.expect_value(t, invalidate(&c), Failure.Closed)
	testing.expect_value(t, destroy(&c), Failure.None)
	testing.expect_value(t, destroy(&c), Failure.None)
	testing.expect(t, c.state == nil)
	_, f = render(&c, &d, 0, p)
	testing.expect_value(t, f, Failure.Closed)
	testing.expect_value(t, init(nil, context.allocator), Failure.Closed)
	zero: Cache
	testing.expect_value(t, init(&zero, {}), Failure.Out_Of_Memory)
	testing.expect(t, zero.state == nil)
	_, f = render(nil, &d, 0, p)
	testing.expect_value(t, f, Failure.Closed)
	_, f = render(nil, nil, 0, p)
	testing.expect_value(t, f, Failure.Bad_Index)
	// A destroyed cache can be initialized again.
	testing.expect_value(t, init(&c, context.allocator), Failure.None)
	testing.expect_value(t, destroy(&c), Failure.None)
}

@(test)
epoch_exhaustion_closes_instead_of_wrapping :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	r, _ := render(&c, &d, 0, p)
	m.result_destroy(&r)
	c.state.epoch = max(u64) - 1
	testing.expect_value(t, invalidate(&c), Failure.None)
	testing.expect_value(t, c.state.epoch, max(u64))
	testing.expect_value(t, invalidate(&c), Failure.Exhausted)
	testing.expect(t, c.state.closed)
	testing.expect_value(t, c.state.epoch, max(u64)) // never wrapped
	_, f := render(&c, &d, 0, p)
	testing.expect_value(t, f, Failure.Closed)
	testing.expect_value(t, invalidate(&c), Failure.Closed)
}

// Drives the real resolve step (finish_leader) with a staged valid success after the host's
// recheck and an invalidation before the resolve: the candidate must be discarded.
@(test)
cancelled_flight_decision_survives_close :: proc(t: ^testing.T) {
	st: State
	f := elect(&st, Key{text = "a"})
	if !testing.expect(t, f != nil) {return}
	attach(f)
	g: Garbage
	testing.expect_value(t, invalidate_locked(&st, &g), Failure.None)
	testing.expect_value(t, f.decision, Decision.Failed)
	testing.expect_value(t, f.failure, Failure.Cancelled)
	testing.expect_value(t, st.epoch, u64(1))
	close_locked(&st, &g)
	testing.expect_value(t, f.decision, Decision.Failed)
	testing.expect_value(t, f.failure, Failure.Cancelled)
	testing.expect_value(t, f.refs, 2)
	leave_flight(f)
	testing.expect(t, f.used)
	leave_flight(f)
	testing.expect(t, !f.used)
}

@(test)
stale_success_after_recheck_is_not_published :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	st := c.state
	sync.mutex_lock(&st.mu)
	epoch, rf := register(st, false)
	f := &st.flights[0]
	f^ = Flight {
		used  = true,
		refs  = 1,
		epoch = st.epoch,
	}
	st.active = f
	sync.mutex_unlock(&st.mu)
	testing.expect_value(t, rf, Failure.None)
	cand := prepare_candidate(
		st,
		Key{identity = 1, generation = 1, syntax = .Typst, placement = .Standalone, text = "a"},
	)
	ctx := Ctx {
		st      = st,
		d       = &d,
		index   = 0,
		p       = prov(&h),
		epoch   = epoch,
		leader  = f,
		cand    = cand,
		outcome = .Reply,
	}
	staged, merr := m.render(&d, 0, m.Provider{data = &h, typeset = plain_reply}, context.allocator)
	testing.expect_value(t, merr, m.Error.None)
	testing.expect_value(t, invalidate(&c), Failure.None) // between the host recheck and the resolve
	res, fl := finish_leader(&ctx, staged, merr)
	testing.expect_value(t, fl, Failure.Cancelled)
	testing.expect(t, res.storage == nil, "no result for a stale leader")
	testing.expect_value(t, st.count, 0)
	testing.expect_value(t, st.bytes, 0)
	testing.expect(t, st.active == nil)
	sync.mutex_lock(&st.mu)
	deregister(st)
	sync.mutex_unlock(&st.mu)
	// A fresh call recomputes and publishes normally.
	r, f2 := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f2, Failure.None)
	m.result_destroy(&r)
	testing.expect_value(t, st.count, 1)
}

Recur :: struct {
	c:     ^Cache,
	d:     ^m.Document,
	inner: Failure,
	close: bool,
	busy:  Failure,
}

recur_invoke :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	h := (^Recur)(data)
	if h.close {
		close(h.c)
	}
	p := Provider {
		identity   = 9,
		generation = 1,
		typeset    = nil,
	}
	_, h.inner = render(h.c, h.d, 0, p)
	h.busy = destroy(h.c)
	return {}, .Worker_Failed
}

@(test)
recursion_is_rejected_and_closed_wins_over_recursion :: proc(t: ^testing.T) {
	for closing in ([?]bool{false, true}) {
		c, ok := new_cache(t)
		if !ok {return}
		d, dok := parse1(t, "a")
		if !dok {
			destroy(&c)
			return
		}
		rc := Recur {
			c     = &c,
			d     = &d,
			close = closing,
		}
		p := Provider {
			identity   = 1,
			generation = 1,
			data       = &rc,
			typeset    = recur_invoke,
		}
		r, f := render(&c, &d, 0, p)
		if closing {
			// The leader was cancelled by the close: no partial publication.
			testing.expect_value(t, f, Failure.Closed)
			testing.expect_value(t, rc.inner, Failure.Closed)
		} else {
			testing.expect_value(t, f, Failure.None)
			testing.expect_value(t, rc.inner, Failure.Recursive)
		}
		// destroy from inside a registered render is Busy and changes nothing.
		testing.expect_value(t, rc.busy, Failure.Busy)
		m.result_destroy(&r)
		m.destroy(&d)
		testing.expect_value(t, destroy(&c), Failure.None)
	}
}

@(test)
oversized_leader_is_not_indexed_and_recomputes :: proc(t: ^testing.T) {
	c, ok := new_cache(t, Limits{count = 2, entry = 8, total = 16})
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	} // 9 bytes > entry limit 8
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	for _ in 0 ..< 2 {
		r, f := render(&c, &d, 0, p)
		testing.expect_value(t, f, Failure.None)
		testing.expect_value(t, len(m.view(&r).pages), 1)
		m.result_destroy(&r)
	}
	testing.expect_value(t, h.calls, 2)
	testing.expect_value(t, c.state.count, 0)
	testing.expect_value(t, c.state.bytes, 0)
}

@(test)
fifo_has_no_hit_promotion :: proc(t: ^testing.T) {
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Worker_Failed,
	}
	one :: proc(t: ^testing.T, c: ^Cache, d: ^m.Document, h: ^Host, id: u64, calls: int) {
		p := Provider {
			identity   = id,
			generation = 1,
			data       = h,
			typeset    = host_invoke,
		}
		r, f := render(c, d, 0, p)
		testing.expect_value(t, f, Failure.None)
		m.result_destroy(&r)
		testing.expect_value(t, h.calls, calls)
	}
	for i in 0 ..< MAX_ENTRIES {
		one(t, &c, &d, &h, u64(i), i + 1)
	}
	testing.expect_value(t, c.state.count, MAX_ENTRIES)
	one(t, &c, &d, &h, 0, MAX_ENTRIES) // hit on the oldest, no promotion
	one(t, &c, &d, &h, MAX_ENTRIES, MAX_ENTRIES + 1) // evicts identity 0
	one(t, &c, &d, &h, 1, MAX_ENTRIES + 1) // identity 1 is still ready
	one(t, &c, &d, &h, 0, MAX_ENTRIES + 2) // identity 0 was the one evicted
}

big_reply :: proc(t: ^testing.T, c: ^Cache, d: ^m.Document, h: ^Host, n: int, marker: u8) {
	buf := make_png(context.allocator, n, marker)
	defer delete(buf)
	h.big = buf
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = h,
		typeset    = host_invoke,
	}
	r, f := render(c, d, 0, p)
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, len(m.view(&r).pages), 1)
	m.result_destroy(&r)
	h.big = nil
}

@(test)
integrated_budgets_match_rust_cache_test :: proc(t: ^testing.T) {
	E :: MAX_ENTRY_BYTES
	T :: MAX_TOTAL_BYTES
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	da, oka := parse1(t, "a")
	db, okb := parse1(t, "b")
	dc, okc := parse1(t, "c")
	dl, okl := parse1(t, "large")
	if !(oka && okb && okc && okl) {return}
	defer m.destroy(&da)
	defer m.destroy(&db)
	defer m.destroy(&dc)
	defer m.destroy(&dl)
	big_reply(t, &c, &da, &h, E, 1)
	big_reply(t, &c, &db, &h, E, 2)
	testing.expect_value(t, c.state.bytes, T)
	testing.expect_value(t, c.state.count, 2)
	// c of the smallest valid page evicts only the oldest.
	big_reply(t, &c, &dc, &h, 9, 3)
	testing.expect_value(t, c.state.bytes, E + 9)
	testing.expect_value(t, c.state.count, 2)
	testing.expect_value(t, c.state.fifo[c.state.head].key.text, "b")
	// An entry over E is delivered, never indexed, and recomputed next time.
	calls := h.calls
	big_reply(t, &c, &dl, &h, E + 1, 4)
	big_reply(t, &c, &dl, &h, E + 1, 4)
	testing.expect_value(t, h.calls, calls + 2)
	testing.expect_value(t, c.state.bytes, E + 9)
	testing.expect_value(t, c.state.count, 2)
	// Thirty-two numbered failures evict everything else and cost no bytes.
	hf := Host {
		outcome = .Worker_Failed,
	}
	for i in 0 ..< MAX_ENTRIES {
		p := Provider {
			identity   = u64(100 + i),
			generation = 1,
			data       = &hf,
			typeset    = host_invoke,
		}
		r, f := render(&c, &da, 0, p)
		testing.expect_value(t, f, Failure.None)
		m.result_destroy(&r)
	}
	testing.expect_value(t, c.state.count, MAX_ENTRIES)
	testing.expect_value(t, c.state.bytes, 0)
}

@(test)
small_limits_exercise_count_and_byte_eviction :: proc(t: ^testing.T) {
	c, ok := new_cache(t, Limits{count = 32, entry = 18, total = 27})
	if !ok {return}
	defer destroy(&c)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	da, oka := parse1(t, "a")
	db, okb := parse1(t, "b")
	dc, okc := parse1(t, "c")
	dd, okd := parse1(t, "d")
	if !(oka && okb && okc && okd) {return}
	defer m.destroy(&da)
	defer m.destroy(&db)
	defer m.destroy(&dc)
	defer m.destroy(&dd)
	big_reply(t, &c, &da, &h, 18, 1)
	testing.expect_value(t, c.state.bytes, 18)
	big_reply(t, &c, &db, &h, 9, 2)
	testing.expect_value(t, c.state.bytes, 27)
	big_reply(t, &c, &dc, &h, 9, 3) // 36 > 27: evicts a only
	testing.expect_value(t, c.state.bytes, 18)
	testing.expect_value(t, c.state.count, 2)
	testing.expect_value(t, c.state.fifo[c.state.head].key.text, "b")
	big_reply(t, &c, &dd, &h, 19, 4) // E + 1: bypasses insertion without eviction
	testing.expect_value(t, c.state.bytes, 18)
	testing.expect_value(t, c.state.count, 2)
}

// A non-admitted positive result is kept alive by the leader and both followers.
// Each delivery transfers exactly one preloaded pin; the final release retires it.
@(test)
oversized_publication_transfers_follower_pins :: proc(t: ^testing.T) {
	st: State
	f := elect(&st, Key{text = "shared"})
	if !testing.expect(t, f != nil) {return}
	attach(f)
	attach(f)
	candidate := Entry{charge = 19}
	g: Garbage
	_, failure, leader_pin := resolve_leader(&st, f, &candidate, &g, {}, .None, true, true, false, .Pages)
	testing.expect_value(t, failure, Failure.None)
	testing.expect(t, leader_pin == &candidate)
	testing.expect(t, st.active == nil)
	testing.expect_value(t, st.count, 0)
	testing.expect_value(t, st.pins, 3)
	testing.expect_value(t, candidate.refs, 3)
	testing.expect(t, !candidate.indexed)
	first, first_status, first_failure := deliver_flight(f)
	testing.expect(t, first == &candidate)
	testing.expect_value(t, first_status, m.Status.Pages)
	testing.expect_value(t, first_failure, Failure.None)
	testing.expect(t, f.used)
	second, second_status, second_failure := deliver_flight(f)
	testing.expect(t, second == &candidate)
	testing.expect_value(t, second_status, m.Status.Pages)
	testing.expect_value(t, second_failure, Failure.None)
	testing.expect(t, !f.used)
	unpin(&st, &g, first)
	unpin(&st, &g, leader_pin)
	testing.expect_value(t, st.pins, 1)
	testing.expect_value(t, candidate.refs, 1)
	testing.expect_value(t, g.n, 0)
	unpin(&st, &g, second)
	testing.expect_value(t, st.pins, 0)
	testing.expect_value(t, candidate.refs, 0)
	testing.expect_value(t, g.n, 1)
	testing.expect(t, g.items[0] == &candidate)
}

// Exercise the same atomic lookup step used by render, including rechecks
// after a different-key wait and the precedence of closed over stale.
@(test)
probe_rechecks_waiters_and_reserves_references :: proc(t: ^testing.T) {
	st: State
	a := Key{text = "a"}
	b := Key{text = "b"}
	kind, entry, flight, failure := probe(&st, 0, a)
	testing.expect_value(t, kind, Probe_Kind.Leader)
	testing.expect(t, entry == nil && flight != nil)
	testing.expect_value(t, failure, Failure.None)
	kind, entry, flight, failure = probe(&st, 0, a)
	testing.expect_value(t, kind, Probe_Kind.Join)
	testing.expect_value(t, flight.refs, 2)
	kind, entry, flight, failure = probe(&st, 0, b)
	testing.expect_value(t, kind, Probe_Kind.Wait)
	testing.expect(t, flight == nil && entry == nil)
	g: Garbage
	testing.expect_value(t, invalidate_locked(&st, &g), Failure.None)
	kind, entry, flight, failure = probe(&st, 0, b)
	testing.expect_value(t, kind, Probe_Kind.Error)
	testing.expect_value(t, failure, Failure.Cancelled)
	close_locked(&st, &g)
	kind, entry, flight, failure = probe(&st, 0, b)
	testing.expect_value(t, kind, Probe_Kind.Error)
	testing.expect_value(t, failure, Failure.Closed)
}

// A warm lookup must pin its owned entry until the reader releases it.
@(test)
probe_hit_reserves_and_releases_reader_pin :: proc(t: ^testing.T) {
	st: State
	e := Entry{key = Key{text = "ready"}, refs = 1, indexed = true}
	st.fifo[0] = &e
	st.count = 1
	kind, entry, flight, failure := probe(&st, 0, e.key)
	testing.expect_value(t, kind, Probe_Kind.Hit)
	testing.expect(t, entry == &e && flight == nil)
	testing.expect_value(t, failure, Failure.None)
	testing.expect_value(t, e.refs, 2)
	testing.expect_value(t, st.pins, 1)
	// A failed acquisition must not be followed by an unbalanced release.
	// This also lets the mutation control report the failed assertion normally.
	if entry != &e || e.refs != 2 || st.pins != 1 {return}
	g: Garbage
	unpin(&st, &g, entry)
	testing.expect_value(t, e.refs, 1)
	testing.expect_value(t, st.pins, 0)
	testing.expect_value(t, g.n, 0)
}

// A ready entry is available even while a different key owns the cold slot.
// An operation registered before an epoch change cannot acquire that entry.
@(test)
probe_warm_hit_precedes_unrelated_flight_but_not_stale_epoch :: proc(t: ^testing.T) {
	st: State
	e := Entry{key = Key{text = "ready"}, refs = 1, indexed = true}
	st.fifo[0] = &e
	st.count = 1
	active := elect(&st, Key{text = "cold"})
	if !testing.expect(t, active != nil) {return}
	kind, entry, flight, failure := probe(&st, 0, e.key)
	testing.expect_value(t, kind, Probe_Kind.Hit)
	testing.expect(t, entry == &e && flight == nil && st.active == active)
	testing.expect_value(t, failure, Failure.None)
	testing.expect_value(t, e.refs, 2)
	testing.expect_value(t, st.pins, 1)
	g: Garbage
	unpin(&st, &g, entry)
	st.epoch = 1
	kind, entry, flight, failure = probe(&st, 0, e.key)
	testing.expect_value(t, kind, Probe_Kind.Error)
	testing.expect(t, entry == nil && flight == nil && st.active == active)
	testing.expect_value(t, failure, Failure.Cancelled)
	testing.expect_value(t, e.refs, 1)
	testing.expect_value(t, st.pins, 0)
	testing.expect_value(t, active.refs, 1)
	st.active = nil
	leave_flight(active)
}

// A follower cannot consume a pending flight. Once invalidated, even a
// successful provider result must preserve cancellation and retire the key.
@(test)
cancelled_publication_delivers_failure_to_attached_follower :: proc(t: ^testing.T) {
	st: State
	f := elect(&st, Key{text = "shared"})
	if !testing.expect(t, f != nil) {return}
	attach(f)
	entry, _, failure := deliver_flight(f)
	testing.expect(t, entry == nil)
	testing.expect_value(t, failure, Failure.Busy)
	testing.expect_value(t, f.refs, 2)
	g: Garbage
	testing.expect_value(t, invalidate_locked(&st, &g), Failure.None)
	candidate := Entry{charge = 9}
	_, leader_failure, leader_pin := resolve_leader(&st, f, &candidate, &g, {}, .None, true, true, false, .Pages)
	testing.expect_value(t, leader_failure, Failure.Cancelled)
	testing.expect(t, leader_pin == nil && st.active == nil)
	testing.expect_value(t, st.count, 0)
	testing.expect_value(t, st.bytes, 0)
	testing.expect_value(t, st.pins, 0)
	testing.expect_value(t, g.n, 1)
	testing.expect(t, g.items[0] == &candidate)
	testing.expect_value(t, f.key.text, "")
	testing.expect(t, f.used)
	entry, _, failure = deliver_flight(f)
	testing.expect(t, entry == nil)
	testing.expect_value(t, failure, Failure.Cancelled)
	testing.expect(t, !f.used)
}
