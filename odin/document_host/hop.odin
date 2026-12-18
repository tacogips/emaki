package document_host

import pq "core:container/priority_queue"
import "core:unicode/utf8"

import "../document"
import dv "../document_view"
import "../vim"

// Hop jump labels (Cmd+J), following odin/hop/scan.odin and labels.odin
// without importing hop: visible word starts ranked nearest first, labelled
// with equal-depth base-N codes over HOP_KEYS, typed to narrow to one jump.

HOP_KEYS :: "asdghklqwertyuiopzxcvbnmfj"
HOP_MAX_TARGETS :: 4096
HOP_MAX_DEPTH :: 3
#assert(len(HOP_KEYS) * len(HOP_KEYS) * len(HOP_KEYS) >= HOP_MAX_TARGETS)

// Hop_Target is one labelled jump destination in rank order.
Hop_Target :: struct {
	byte:  uint,
	label: [HOP_MAX_DEPTH]rune,
	depth: int,
}

@(private)
Hop_Cand :: struct {
	byte:                    uint,
	line_dist, col_dist:     uint,
	backward:                bool,
}

@(private)
hop_clear :: proc(s: ^State) {
	if s.hop_targets != nil {
		delete(s.hop_targets, s.allocator)
		s.hop_targets = nil
	}
	s.hop_active = false
	s.hop_count = 0
}

// hop_targets borrows the active labelled targets in rank order.
hop_targets :: proc(h: ^Host) -> ([]Hop_Target, bool) {
	if h == nil || h.s == nil || h.s.busy || !h.s.hop_active {
		return nil, false
	}
	return h.s.hop_targets[:h.s.hop_count], true
}

@(private)
hop_depth :: proc(n: int) -> int {
	if n <= 1 {
		return 1
	}
	k := uint(len(HOP_KEYS))
	d := 1
	m := uint(n - 1)
	for m >= k {
		m /= k
		d += 1
	}
	return d
}

@(private)
hop_label_for :: proc(rank: int, depth: int) -> [HOP_MAX_DEPTH]rune {
	out: [HOP_MAX_DEPTH]rune
	k := uint(len(HOP_KEYS))
	r := uint(rank)
	keys := HOP_KEYS
	for j := depth - 1; j >= 0; j -= 1 {
		out[j] = rune(keys[r % k])
		r /= k
	}
	return out
}

@(private)
start_hop :: proc(s: ^State) -> Result {
	hop_clear(s)
	if !layout_current(s) || !s.configured {
		return Result{consumed = true, needs_layout = true, err = .Needs_Layout}
	}
	body, ok := dv.text(&s.view)
	if !ok {
		return Result{consumed = true, err = .Missing_Source}
	}
	scroll, scroll_ok := dv.scroll_top(&s.view)
	if !scroll_ok {
		return Result{consumed = true, err = .Unavailable}
	}
	sel, _ := dv.selection(&s.view)
	head := sel.head
	rows := s.layout.rows
	head_row := row_of_byte(s, head)
	// Compute the head column from the logical line start across soft wraps.
	head_line: uint
	head_col: uint
	{
		line_no, line_start: uint
		for i in 0 ..< len(rows) {
			if rows[i].wrap_index == 0 && i > 0 {
				line_no += 1
				line_start = rows[i].start
			}
			if i == head_row {
				head_line = line_no
				for off := line_start; off < head; {
					_, w := utf8.decode_rune_in_string(body[off:])
					if w <= 0 {
						w = 1
					}
					off += uint(w)
					head_col += 1
				}
				break
			}
		}
	}
	// Rows are disjoint half-open ranges, so each byte is offered at most once.
	// Keep the worst retained candidate at the root even on very long lines.
	cands: pq.Priority_Queue(Hop_Cand)
	if pq.init(&cands, hop_worse, pq.default_swap_proc(Hop_Cand), allocator = s.allocator) != nil {
		return Result{consumed = true, err = .Out_Of_Memory}
	}
	defer pq.destroy(&cands)
	prev_word := false
	line_no, col: uint
	visible_top := f64(scroll)
	visible_bottom := visible_top + f64(s.metrics.height)
	for row, ri in rows {
		if row.wrap_index == 0 {
			if ri > 0 {
				line_no += 1
			}
			prev_word = false
			col = 0
		}
		if row.y >= visible_bottom { break }
		visible := row.y + row.h > visible_top
		// Only a continuation of this logical line can need predecessor context.
		if !visible && (ri+1 == len(rows) || rows[ri+1].wrap_index == 0) { continue }
		for off := row.start; off < row.end; {
			r, w := utf8.decode_rune_in_string(body[off:])
			if w <= 0 {
				w = 1
			}
			is_word := vim.is_word_char(r)
			if visible && is_word && !prev_word && off != head {
				ld := line_no - head_line if line_no >= head_line else head_line - line_no
				cd := col - head_col if col >= head_col else head_col - col
				cand := Hop_Cand{byte = off, line_dist = ld, col_dist = cd, backward = off < head}
				if pq.len(cands) < HOP_MAX_TARGETS {
					if pq.push(&cands, cand) != nil {
						return Result{consumed = true, err = .Out_Of_Memory}
					}
				} else if hop_worse(pq.peek(cands), cand) {
					cands.queue[0] = cand
					pq.fix(&cands, 0)
				}
			}
			prev_word = is_word
			col += 1
			off += uint(w)
		}
	}
	count := pq.len(cands)
	if count == 0 {
		return Result{consumed = true, redraw = true}
	}
	if count == 1 {
		target := pq.peek(cands).byte
		return set_sel(s, document.Selection{target, target})
	}
	targets, aerr := make([]Hop_Target, count, s.allocator)
	if aerr != nil {
		return Result{consumed = true, err = .Out_Of_Memory}
	}
	depth := hop_depth(count)
	for at := count - 1; at >= 0; at -= 1 {
		c := pq.pop(&cands)
		targets[at] = Hop_Target{byte = c.byte, label = hop_label_for(at, depth), depth = depth}
	}
	s.hop_targets = targets
	s.hop_active = true
	s.hop_count = count
	return Result{consumed = true, redraw = true}
}

@(private)
hop_key :: proc(s: ^State, r: rune) -> Result {
	if !s.hop_active {
		return {}
	}
	// Compact in rank order. Keep the original allocation for hop_clear.
	matches := 0
	for t in s.hop_targets[:s.hop_count] {
		if t.depth == 0 || t.label[0] != r { continue }
		next := t
		next.depth -= 1
		for j in 0 ..< next.depth { next.label[j] = t.label[j+1] }
		next.label[next.depth] = 0
		s.hop_targets[matches] = next
		matches += 1
	}
	s.hop_count = matches
	if matches == 0 {
		hop_clear(s)
		return Result{consumed = true, redraw = true}
	}
	if matches == 1 {
		only := s.hop_targets[0].byte
		hop_clear(s)
		return set_sel(s, document.Selection{only, only})
	}
	return Result{consumed = true, redraw = true}
}

@(private)
hop_worse :: proc(a, b: Hop_Cand) -> bool {
	if a.line_dist != b.line_dist { return a.line_dist > b.line_dist }
	if a.col_dist != b.col_dist { return a.col_dist > b.col_dist }
	if a.backward != b.backward { return a.backward }
	return a.byte > b.byte
}
