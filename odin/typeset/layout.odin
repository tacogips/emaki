#+private
package typeset

import m "../markup"

// Page policy and the conservative guard on auto geometry. The estimates use
// fixed glyph advances and line heights for the embedded fonts, the shape
// boxes and the math extents recorded by the parser, so they bound the real
// layout from above. A request whose bound cannot be proven inside the page
// limits is rejected before any process exists.

Layout :: struct {
	width_fixed:  bool,
	height_fixed: bool,
	width_pt:     u64, // exact when fixed, otherwise an upper bound
	height_pt:    u64, // exact when fixed, otherwise the largest page bound
	min_pages:    int, // pages demanded by explicit breaks
	max_pages:    int, // estimated pages
}

// Whether the request qualifies for the absolute drawing and display equation
// rule that crops the page width to its content.
auto_width_policy :: proc(e: ^Emitter, syntax: m.Syntax) -> bool {
	if len(e.est) == 0 {
		return false
	}
	if len(e.est) == 1 && e.est[0].kind == .Math {
		return true
	}
	return syntax == .Typst_Fragment && e.est[0].kind == .Shape && !e.relative
}

plan_layout :: proc(e: ^Emitter, syntax: m.Syntax) -> (l: Layout, ok: bool) {
	if len(e.est) == 0 {
		return l, false
	}
	l.height_fixed = use_fixed_height(u64(len(e.buf)), u64(e.lines))
	l.width_fixed = !auto_width_policy(e, syntax)
	margins := u64(2 * MARGIN_PT)
	content_w := u64(FIXED_WIDTH_PT) - margins

	// Widest node bound for an auto width page.
	widest: u64
	for n in e.est {
		if n.kind != .Break && n.w > widest {
			widest = n.w
		}
	}
	if l.width_fixed {
		l.width_pt = FIXED_WIDTH_PT
	} else {
		if widest > MAX_AXIS_PT - margins {
			return l, false
		}
		l.width_pt = widest + margins
	}
	if l.height_fixed {
		l.height_pt = FIXED_HEIGHT_PT
	}

	// Per segment heights between explicit breaks.
	page_cap := u64(FIXED_HEIGHT_PT) - margins
	seg: u64
	pages_est := 0
	min_pages := 1
	pending_break, seen_content := false, false
	largest: u64
	close_segment :: proc(l: ^Layout, seg: u64, page_cap: u64, pages_est: ^int, largest: ^u64) -> bool {
		if l.height_fixed {
			pages_est^ += int((seg + page_cap - 1) / page_cap) + 1
			if seg == 0 {
				pages_est^ -= 1
			}
		} else {
			if seg > MAX_AXIS_PT - 2 * MARGIN_PT {
				return false
			}
			pages_est^ += 1
			if seg > largest^ {
				largest^ = seg
			}
		}
		return true
	}
	for n in e.est {
		if n.kind == .Break {
			close_segment(&l, seg, page_cap, &pages_est, &largest) or_return
			seg = 0
			if seen_content {
				pending_break = true
			}
			continue
		}
		if pending_break {
			min_pages += 1
			pending_break = false
		}
		seen_content = true
		h := n.h
		if n.kind == .Para || n.kind == .Heading {
			lines := u64(1)
			if l.width_fixed && n.w > content_w {
				lines = (n.w + content_w - 1) / content_w
			}
			prod, pok := mul_capped(lines, n.h, 1 << 32)
			if !pok {
				return l, false
			}
			h = prod
		} else if n.kind == .Item {
			// the marker and gutter are reserved on every wrapped line
			avail, uok := usable_width(content_w, n.gutter)
			if !uok {
				return l, false
			}
			lines, wok := wrap_lines(n.w, avail)
			if !wok {
				return l, false
			}
			prod, pok := mul_capped(lines, n.h, 1 << 32)
			if !pok {
				return l, false
			}
			h = prod
		}
		if !fits(seg, 1 << 32, h + BLOCK_GAP_PT) {
			return l, false
		}
		seg += h + BLOCK_GAP_PT
	}
	close_segment(&l, seg, page_cap, &pages_est, &largest) or_return
	if !l.height_fixed {
		l.height_pt = largest + margins
	}
	l.min_pages = min_pages
	l.max_pages = pages_est
	if pages_est < 1 || pages_est > MAX_PAGES || min_pages > MAX_PAGES {
		return l, false
	}

	// Cumulative area bound of the whole set, two pixels per point.
	pw, wok := scale_px(l.width_pt)
	ph, hok := scale_px(l.height_pt)
	if !wok || !hok || !dims_ok(pw, ph) {
		return l, false
	}
	per_page, aok := mul_capped(pw, ph, MAX_PIXELS)
	if !aok {
		return l, false
	}
	_, tok := mul_capped(per_page, u64(pages_est), MAX_PIXELS)
	if !tok {
		return l, false
	}
	return l, true
}

// The page header, a fixed template over the layout numbers.
emit_header :: proc(e: ^Emitter, l: Layout) -> bool {
	put(e, "#set page(width: ") or_return
	if l.width_fixed {
		put_milli(e, u64(l.width_pt) * 1000) or_return
		put(e, "pt") or_return
	} else {
		put(e, "auto") or_return
	}
	put(e, ", height: ") or_return
	if l.height_fixed {
		put_milli(e, u64(l.height_pt) * 1000) or_return
		put(e, "pt") or_return
	} else {
		put(e, "auto") or_return
	}
	put(e, ", margin: 14pt)\n#set text(size: 14pt)\n") or_return
	return true
}
