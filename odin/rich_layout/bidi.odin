package rich_layout

// Portable UAX #9 Unicode Bidirectional Algorithm for paragraph-level directional
// resolution and per-row visual reordering. Pure LTR text takes a zero-allocation
// O(N) fast path emitting one level-0 run.

import "core:unicode/utf8"

@(private)
Bidi_Class :: enum u8 {
	L,   // Left-to-Right
	R,   // Right-to-Left (Hebrew, etc.)
	AL,  // Arabic Letter
	EN,  // European Number
	ES,  // European Separator
	ET,  // European Terminator
	AN,  // Arabic Number
	CS,  // Common Separator
	NSM, // Nonspacing Mark
	BN,  // Boundary Neutral
	B,   // Paragraph Separator
	S,   // Segment Separator
	WS,  // Whitespace
	ON,  // Other Neutral
	LRE, // Left-to-Right Embedding (U+202A)
	LRO, // Left-to-Right Override (U+202D)
	RLE, // Right-to-Left Embedding (U+202B)
	RLO, // Right-to-Left Override (U+202E)
	PDF, // Pop Directional Format (U+202C)
	LRI, // Left-to-Right Isolate (U+2066)
	RLI, // Right-to-Left Isolate (U+2067)
	FSI, // First Strong Isolate (U+2068)
	PDI, // Pop Directional Isolate (U+2069)
}

Bidi_Run :: struct {
	from:  uint, // display byte start
	to:    uint, // display byte end
	level: u8,
}

Bidi_Paragraph :: struct {
	base_level: u8,
	has_rtl:    bool,
	runs:       []Bidi_Run,
}

bidi_paragraph_destroy :: proc(bp: ^Bidi_Paragraph, a: A) {
	free_slice(bp.runs, a)
	bp^ = {}
}

@(private)
bidi_class :: proc "contextless" (ch: rune) -> Bidi_Class {
	if ch < 0x80 {
		switch ch {
		case 'A' ..= 'Z', 'a' ..= 'z':
			return .L
		case '0' ..= '9':
			return .EN
		case '+', '-':
			return .ES
		case '#', '$', '%':
			return .ET
		case ',', '.', '/', ':':
			return .CS
		case ' ', 0x0C:
			return .WS
		case '\t', 0x0B, 0x1F:
			return .S
		case '\n', '\r', 0x1C ..= 0x1E:
			return .B
		case 0x00 ..= 0x08, 0x0E ..= 0x1B, 0x7F:
			return .BN
		case:
			return .ON
		}
	}
	switch ch {
	// Bidi explicit controls & isolates
	case 0x200E:
		return .L
	case 0x200F:
		return .R
	case 0x202A:
		return .LRE
	case 0x202B:
		return .RLE
	case 0x202C:
		return .PDF
	case 0x202D:
		return .LRO
	case 0x202E:
		return .RLO
	case 0x2066:
		return .LRI
	case 0x2067:
		return .RLI
	case 0x2068:
		return .FSI
	case 0x2069:
		return .PDI
	case 0x200B ..= 0x200D, 0x2060 ..= 0x2064, 0xFEFF:
		return .BN
	case 0x0085, 0x2029:
		return .B
	case 0x2028, 0x1680, 0x2000 ..= 0x200A, 0x205F, 0x3000:
		return .WS
	case 0x00A0, 0x202F:
		return .CS
	case 0x00A2 ..= 0x00A5, 0x00B0, 0x00B1, 0x20A0 ..= 0x20CF, 0x2212:
		return .ET
	case 0x00B2, 0x00B3, 0x00B9:
		return .EN
	// Combining marks (NSM)
	case 0x0300 ..= 0x036F, 0x0483 ..= 0x0489, 0x0591 ..= 0x05BD, 0x05BF,
	     0x05C1, 0x05C2, 0x05C4, 0x05C5, 0x05C7, 0x0610 ..= 0x061A,
	     0x064B ..= 0x065F, 0x0670, 0x06D6 ..= 0x06DC, 0x06DF ..= 0x06E4,
	     0x06E7, 0x06E8, 0x06EA ..= 0x06ED, 0x1AB0 ..= 0x1AFF,
	     0x1DC0 ..= 0x1DFF, 0x20D0 ..= 0x20FF, 0xFE00 ..= 0xFE0F,
	     0xFE20 ..= 0xFE2F, 0xE0100 ..= 0xE01EF:
		return .NSM
	// Arabic numbers & separators
	case 0x0660 ..= 0x0669, 0x066B, 0x066C:
		return .AN
	case 0x06F0 ..= 0x06F9:
		return .EN
	case 0x066A:
		return .ET
	case 0x060C:
		return .CS
	// Hebrew (R)
	case 0x05BE, 0x05C0, 0x05C3, 0x05C6, 0x05D0 ..= 0x05FF, 0xFB1D, 0xFB1F ..= 0xFB28, 0xFB2A ..= 0xFB4F:
		return .R
	// Arabic Letter (AL)
	case 0x0608, 0x060B, 0x060D, 0x061B ..= 0x064A, 0x066D ..= 0x066F, 0x0671 ..= 0x06D5,
	     0x06E5, 0x06E6, 0x06EE, 0x06EF, 0x06FA ..= 0x06FF, 0x0750 ..= 0x077F,
	     0x08A0 ..= 0x08FF, 0xFB50 ..= 0xFDFF, 0xFE70 ..= 0xFEFC:
		return .AL
	// Other RTL scripts (Syriac, Thaana, NKo, Samaritan, Mandaic, SMP RTL)
	case 0x0700 ..= 0x074F, 0x0780 ..= 0x07BF, 0x07C0 ..= 0x089F,
	     0x10800 ..= 0x10FFF, 0x1E800 ..= 0x1EFFF:
		return .R
	// Common punctuation/symbols (ON)
	case 0x00A1, 0x00A6 ..= 0x00A9, 0x00AB ..= 0x00AF, 0x00B4, 0x00B6 ..= 0x00B8,
	     0x00BB ..= 0x00BF, 0x00D7, 0x00F7, 0x2010 ..= 0x2027, 0x2030 ..= 0x205E,
	     0x2190 ..= 0x2BFF, 0x3001 ..= 0x3004, 0x3008 ..= 0x3020, 0x3030,
	     0xFE30 ..= 0xFE6F, 0xFF01 ..= 0xFF0F, 0xFF1A ..= 0xFF20, 0xFF3B ..= 0xFF40,
	     0xFF5B ..= 0xFF65, 0x1F000 ..= 0x1FAFF:
		return .ON
	}
	return .L
}

@(private)
is_bidi_trigger :: proc "contextless" (ch: rune) -> bool {
	if ch < 0x0590 {
		return false
	}
	switch ch {
	case 0x0590 ..= 0x08FF, 0x200E ..= 0x200F, 0x202A ..= 0x202E, 0x2066 ..= 0x2069,
	     0xFB1D ..= 0xFDFF, 0xFE70 ..= 0xFEFF, 0x10800 ..= 0x10FFF, 0x1E800 ..= 0x1EFFF:
		return true
	}
	return false
}

@(private)
bracket_pair :: proc "contextless" (ch: rune) -> (partner: rune, is_open: bool, ok: bool) {
	switch ch {
	case '(':
		return ')', true, true
	case ')':
		return '(', false, true
	case '[':
		return ']', true, true
	case ']':
		return '[', false, true
	case '{':
		return '}', true, true
	case '}':
		return '{', false, true
	case '<':
		return '>', true, true
	case '>':
		return '<', false, true
	case 0x2329:
		return 0x232A, true, true
	case 0x232A:
		return 0x2329, false, true
	case 0x3008:
		return 0x3009, true, true
	case 0x3009:
		return 0x3008, false, true
	case 0x300A:
		return 0x300B, true, true
	case 0x300B:
		return 0x300A, false, true
	case 0x300C:
		return 0x300D, true, true
	case 0x300D:
		return 0x300C, false, true
	case 0x300E:
		return 0x300F, true, true
	case 0x300F:
		return 0x300E, false, true
	case 0x3010:
		return 0x3011, true, true
	case 0x3011:
		return 0x3010, false, true
	case 0xFF08:
		return 0xFF09, true, true
	case 0xFF09:
		return 0xFF08, false, true
	case 0xFF3B:
		return 0xFF3D, true, true
	case 0xFF3D:
		return 0xFF3B, false, true
	case 0xFF5B:
		return 0xFF5D, true, true
	case 0xFF5D:
		return 0xFF5B, false, true
	}
	return 0, false, false
}

@(private)
is_isolate_initiator :: proc "contextless" (c: Bidi_Class) -> bool {
	return c == .LRI || c == .RLI || c == .FSI
}

@(private)
is_removed_by_x9 :: proc "contextless" (c: Bidi_Class) -> bool {
	return c == .RLE || c == .LRE || c == .RLO || c == .LRO || c == .PDF || c == .BN
}

@(private)
is_strong_class :: proc "contextless" (c: Bidi_Class) -> bool {
	return c == .L || c == .R || c == .AL
}

@(private)
strong_for_level :: proc "contextless" (level: u8) -> Bidi_Class {
	return .R if (level & 1) != 0 else .L
}

@(private)
next_even_level :: proc "contextless" (level: u8) -> u8 {
	return (level + 2) & ~u8(1)
}

@(private)
next_odd_level :: proc "contextless" (level: u8) -> u8 {
	return (level + 1) | 1
}

@(private)
first_strong_level :: proc(classes: []Bidi_Class, start, end: int) -> u8 {
	depth := 0
	for i in start ..< end {
		c := classes[i]
		if is_isolate_initiator(c) {
			depth += 1
		} else if c == .PDI {
			if depth > 0 {
				depth -= 1
			} else {
				break
			}
		} else if depth == 0 {
			if c == .L {
				return 0
			}
			if c == .R || c == .AL {
				return 1
			}
		}
	}
	return 0
}

@(private)
Bidi_Override :: enum u8 {
	Neutral,
	L,
	R,
}

@(private)
Bidi_Stack_Entry :: struct {
	level:    u8,
	override: Bidi_Override,
	isolate:  bool,
}

@(private)
MAX_BIDI_DEPTH :: 125

@(private)
Bracket_Pair :: struct {
	open:  int,
	close: int,
}

// bidi_resolve_paragraph runs UAX #9 paragraph resolution over `text` (display
// bytes after tab expansion) and emits compact merged logical level runs.
bidi_resolve_paragraph :: proc(text: string, a: A) -> (Bidi_Paragraph, Error) {
	total := uint(len(text))
	if total == 0 {
		return Bidi_Paragraph{base_level = 0, has_rtl = false, runs = nil}, .None
	}
	// Fast O(N) scan: pure LTR text needs no per-scalar bidi tables.
	has_trigger := false
	scan := 0
	for scan < len(text) {
		ch, sz := utf8.decode_rune_in_string(text[scan:])
		if is_bidi_trigger(ch) {
			has_trigger = true
			break
		}
		scan += sz
	}
	if !has_trigger {
		runs, ok := alloc_slice(Bidi_Run, 1, a)
		if !ok {
			return {}, .Out_Of_Memory
		}
		runs[0] = Bidi_Run{from = 0, to = total, level = 0}
		return Bidi_Paragraph{base_level = 0, has_rtl = false, runs = runs}, .None
	}

	// Decode scalars.
	count := 0
	scan = 0
	for scan < len(text) {
		_, sz := utf8.decode_rune_in_string(text[scan:])
		scan += sz
		count += 1
	}

	starts, ok1 := alloc_slice(uint, count + 1, a)
	if !ok1 {
		return {}, .Out_Of_Memory
	}
	defer free_slice(starts, a)
	runes, ok2 := alloc_slice(rune, count, a)
	if !ok2 {
		return {}, .Out_Of_Memory
	}
	defer free_slice(runes, a)
	orig, ok3 := alloc_slice(Bidi_Class, count, a)
	if !ok3 {
		return {}, .Out_Of_Memory
	}
	defer free_slice(orig, a)
	types, ok4 := alloc_slice(Bidi_Class, count, a)
	if !ok4 {
		return {}, .Out_Of_Memory
	}
	defer free_slice(types, a)
	levels, ok5 := alloc_slice(u8, count, a)
	if !ok5 {
		return {}, .Out_Of_Memory
	}
	defer free_slice(levels, a)

	scan = 0
	for i in 0 ..< count {
		starts[i] = uint(scan)
		ch, sz := utf8.decode_rune_in_string(text[scan:])
		runes[i] = ch
		cls := bidi_class(ch)
		orig[i] = cls
		types[i] = cls
		scan += sz
	}
	starts[count] = total

	// P2/P3: paragraph embedding level.
	base_level := first_strong_level(orig, 0, count)

	// X1-X8: explicit levels and directions.
	stack: [MAX_BIDI_DEPTH + 2]Bidi_Stack_Entry
	sp := 0
	stack[0] = Bidi_Stack_Entry{level = base_level, override = .Neutral, isolate = false}
	overflow_isolate := 0
	overflow_embed := 0
	valid_isolates := 0

	for i in 0 ..< count {
		c := orig[i]
		cur := stack[sp]
		#partial switch c {
		case .RLE, .LRE, .RLO, .LRO:
			next_lvl := next_odd_level(cur.level) if (c == .RLE || c == .RLO) else next_even_level(cur.level)
			ov := Bidi_Override.Neutral
			if c == .LRO {
				ov = .L
			} else if c == .RLO {
				ov = .R
			}
			if next_lvl <= MAX_BIDI_DEPTH && overflow_isolate == 0 && overflow_embed == 0 {
				sp += 1
				stack[sp] = Bidi_Stack_Entry{level = next_lvl, override = ov, isolate = false}
			} else if overflow_isolate == 0 {
				overflow_embed += 1
			}
			levels[i] = cur.level
		case .RLI, .LRI, .FSI:
			levels[i] = cur.level
			if cur.override == .L {
				types[i] = .L
			} else if cur.override == .R {
				types[i] = .R
			}
			dir_rtl := c == .RLI || (c == .FSI && first_strong_level(orig, i + 1, count) == 1)
			next_lvl := next_odd_level(cur.level) if dir_rtl else next_even_level(cur.level)
			if next_lvl <= MAX_BIDI_DEPTH && overflow_isolate == 0 && overflow_embed == 0 {
				valid_isolates += 1
				sp += 1
				stack[sp] = Bidi_Stack_Entry{level = next_lvl, override = .Neutral, isolate = true}
			} else {
				overflow_isolate += 1
			}
		case .PDI:
			if overflow_isolate > 0 {
				overflow_isolate -= 1
			} else if valid_isolates == 0 {
				// unmatched PDI: ignore
			} else {
				overflow_embed = 0
				for sp > 0 && !stack[sp].isolate {
					sp -= 1
				}
				if sp > 0 {
					sp -= 1
				}
				valid_isolates -= 1
			}
			cur = stack[sp]
			levels[i] = cur.level
			if cur.override == .L {
				types[i] = .L
			} else if cur.override == .R {
				types[i] = .R
			}
		case .PDF:
			levels[i] = cur.level
			if overflow_isolate > 0 {
				// ignore inside overflow isolate
			} else if overflow_embed > 0 {
				overflow_embed -= 1
			} else if !cur.isolate && sp > 0 {
				sp -= 1
			}
		case .B:
			levels[i] = base_level
		case:
			levels[i] = cur.level
			if cur.override == .L {
				types[i] = .L
			} else if cur.override == .R {
				types[i] = .R
			}
		}
	}

	// X10: resolve each contiguous non-X9 level run (with isolate-sequence sos/eos).
	seq, seq_err := make([dynamic]int, 0, 64, a)
	if seq_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(seq)

	// Build matching isolate links so isolating run sequences span matching PDI.
	pdi_of, pdi_ok := alloc_slice(int, count, a)
	if !pdi_ok {
		return {}, .Out_Of_Memory
	}
	defer free_slice(pdi_of, a)
	for &v in pdi_of {
		v = -1
	}
	iso_stack, iso_err := make([dynamic]int, 0, 16, a)
	if iso_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(iso_stack)
	for i in 0 ..< count {
		if is_isolate_initiator(orig[i]) {
			if !push(&iso_stack, i) {
				return {}, .Out_Of_Memory
			}
		} else if orig[i] == .PDI && len(iso_stack) > 0 {
			open_idx := iso_stack[len(iso_stack) - 1]
			pop(&iso_stack)
			if levels[open_idx] == levels[i] {
				pdi_of[open_idx] = i
			}
		}
	}

	// Partition non-X9 indices into level runs.
	Run_Span :: struct {
		start, end: int, // half-open over index array `non_x9`
		level:      u8,
		next_run:   int, // -1 if none
		is_cont:    bool,
	}
	non_x9, nx_err := make([dynamic]int, 0, count, a)
	if nx_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(non_x9)
	for i in 0 ..< count {
		if !is_removed_by_x9(orig[i]) {
			if !push(&non_x9, i) {
				return {}, .Out_Of_Memory
			}
		}
	}
	lruns, lr_err := make([dynamic]Run_Span, 0, 16, a)
	if lr_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(lruns)

	pos := 0
	for pos < len(non_x9) {
		lvl := levels[non_x9[pos]]
		end := pos + 1
		for end < len(non_x9) && levels[non_x9[end]] == lvl {
			// Isolate initiator ends a level run; PDI starts a level run.
			if is_isolate_initiator(orig[non_x9[end - 1]]) {
				break
			}
			if orig[non_x9[end]] == .PDI {
				break
			}
			end += 1
		}
		if !push(&lruns, Run_Span{start = pos, end = end, level = lvl, next_run = -1}) {
			return {}, .Out_Of_Memory
		}
		pos = end
	}

	// Link isolate initiator runs to their matching PDI run.
	for r_idx in 0 ..< len(lruns) {
		last_ch := non_x9[lruns[r_idx].end - 1]
		if is_isolate_initiator(orig[last_ch]) && pdi_of[last_ch] >= 0 {
			target := pdi_of[last_ch]
			for cand := r_idx + 1; cand < len(lruns); cand += 1 {
				if non_x9[lruns[cand].start] == target {
					lruns[r_idx].next_run = cand
					lruns[cand].is_cont = true
					break
				}
			}
		}
	}

	// Resolve W1-W7, N0-N2, I1-I2 per isolating run sequence.
	brackets_buf, br_err := make([dynamic]Bracket_Pair, 0, 16, a)
	if br_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(brackets_buf)

	for r_idx in 0 ..< len(lruns) {
		if lruns[r_idx].is_cont {
			continue
		}
		clear(&seq)
		lvl := lruns[r_idx].level
		first_idx := lruns[r_idx].start
		last_r := r_idx
		for cur_r := r_idx; cur_r >= 0; cur_r = lruns[cur_r].next_run {
			last_r = cur_r
			for k in lruns[cur_r].start ..< lruns[cur_r].end {
				if !push(&seq, non_x9[k]) {
					return {}, .Out_Of_Memory
				}
			}
		}
		if len(seq) == 0 {
			continue
		}
		prev_lvl := base_level
		if first_idx > 0 {
			prev_lvl = levels[non_x9[first_idx - 1]]
		}
		next_lvl := base_level
		last_end := lruns[last_r].end
		if !is_isolate_initiator(orig[non_x9[last_end - 1]]) && last_end < len(non_x9) {
			next_lvl = levels[non_x9[last_end]]
		}
		sos := strong_for_level(max(prev_lvl, lvl))
		eos := strong_for_level(max(next_lvl, lvl))

		// W1: NSM takes previous type (or sos), or ON after isolate/PDI.
		prev_t := sos
		for idx in seq {
			if types[idx] == .NSM {
				if is_isolate_initiator(orig[idx]) || orig[idx] == .PDI {
					types[idx] = .ON
				} else if is_isolate_initiator(prev_t) || prev_t == .PDI {
					types[idx] = .ON
				} else {
					types[idx] = prev_t
				}
			}
			prev_t = types[idx]
		}

		// W2: EN -> AN when previous strong type is AL.
		last_strong := sos
		for idx in seq {
			t := types[idx]
			if is_strong_class(t) {
				last_strong = t
			} else if t == .EN && last_strong == .AL {
				types[idx] = .AN
			}
		}

		// W3: AL -> R.
		for idx in seq {
			if types[idx] == .AL {
				types[idx] = .R
			}
		}

		// W4: single ES between ENs -> EN; single CS between ENs or ANs -> EN/AN.
		for k := 1; k + 1 < len(seq); k += 1 {
			t := types[seq[k]]
			tp := types[seq[k - 1]]
			tn := types[seq[k + 1]]
			if t == .ES && tp == .EN && tn == .EN {
				types[seq[k]] = .EN
			} else if t == .CS && ((tp == .EN && tn == .EN) || (tp == .AN && tn == .AN)) {
				types[seq[k]] = tp
			}
		}

		// W5: sequence of ET adjacent to EN -> EN.
		k := 0
		for k < len(seq) {
			if types[seq[k]] != .ET {
				k += 1
				continue
			}
			end_k := k + 1
			for end_k < len(seq) && types[seq[end_k]] == .ET {
				end_k += 1
			}
			adj_en := (k > 0 && types[seq[k - 1]] == .EN) || (end_k < len(seq) && types[seq[end_k]] == .EN)
			if adj_en {
				for j in k ..< end_k {
					types[seq[j]] = .EN
				}
			}
			k = end_k
		}

		// W6: remaining separators and terminators -> ON.
		for idx in seq {
			if types[idx] == .ES || types[idx] == .ET || types[idx] == .CS {
				types[idx] = .ON
			}
		}

		// W7: EN -> L when previous strong type is L.
		last_strong = sos
		for idx in seq {
			t := types[idx]
			if t == .L || t == .R {
				last_strong = t
			} else if t == .EN && last_strong == .L {
				types[idx] = .L
			}
		}

		// N0: paired brackets (BD16).
		clear(&brackets_buf)
		Open_Entry :: struct {
			pos:     int,
			closing: rune,
		}
		open_stack: [63]Open_Entry
		osp := 0
		for si in 0 ..< len(seq) {
			idx := seq[si]
			if types[idx] != .ON {
				continue
			}
			partner, is_open, is_br := bracket_pair(runes[idx])
			if !is_br {
				continue
			}
			if is_open {
				if osp >= len(open_stack) {
					break
				}
				open_stack[osp] = Open_Entry{pos = si, closing = partner}
				osp += 1
			} else {
				for s := osp - 1; s >= 0; s -= 1 {
					if open_stack[s].closing == runes[idx] {
						if !push(&brackets_buf, Bracket_Pair{open = open_stack[s].pos, close = si}) {
							return {}, .Out_Of_Memory
						}
						osp = s
						break
					}
				}
			}
		}
		// Sort bracket pairs by opening index (insertion sort; tiny).
		for i := 1; i < len(brackets_buf); i += 1 {
			cur_b := brackets_buf[i]
			j := i - 1
			for j >= 0 && brackets_buf[j].open > cur_b.open {
				brackets_buf[j + 1] = brackets_buf[j]
				j -= 1
			}
			brackets_buf[j + 1] = cur_b
		}
		embed_dir := strong_for_level(lvl)
		opp_dir := Bidi_Class.L if embed_dir == .R else Bidi_Class.R
		for pair in brackets_buf {
			found_embed := false
			found_opp := false
			for si in pair.open + 1 ..< pair.close {
				st := types[seq[si]]
				if st == .EN || st == .AN {
					st = .R
				}
				if st == embed_dir {
					found_embed = true
					break
				}
				if st == opp_dir {
					found_opp = true
				}
			}
			resolved := Bidi_Class.ON
			if found_embed {
				resolved = embed_dir
			} else if found_opp {
				// Check preceding strong type before pair.open.
				ctx := sos
				for si := pair.open - 1; si >= 0; si -= 1 {
					st := types[seq[si]]
					if st == .EN || st == .AN {
						st = .R
					}
					if st == .L || st == .R {
						ctx = st
						break
					}
				}
				resolved = ctx
			}
			if resolved != .ON {
				types[seq[pair.open]] = resolved
				types[seq[pair.close]] = resolved
				// Also update trailing NSMs immediately after open/close.
				for si := pair.open + 1; si < len(seq) && orig[seq[si]] == .NSM; si += 1 {
					types[seq[si]] = resolved
				}
				for si := pair.close + 1; si < len(seq) && orig[seq[si]] == .NSM; si += 1 {
					types[seq[si]] = resolved
				}
			}
		}

		// N1, N2: resolve neutrals & isolates.
		is_ni :: proc "contextless" (c: Bidi_Class) -> bool {
			return c == .B || c == .S || c == .WS || c == .ON || c == .FSI || c == .LRI || c == .RLI || c == .PDI
		}
		k = 0
		for k < len(seq) {
			if !is_ni(types[seq[k]]) {
				k += 1
				continue
			}
			end_k := k + 1
			for end_k < len(seq) && is_ni(types[seq[end_k]]) {
				end_k += 1
			}
			left_s := sos
			if k > 0 {
				t := types[seq[k - 1]]
				left_s = .R if (t == .R || t == .AN || t == .EN) else .L
			}
			right_s := eos
			if end_k < len(seq) {
				t := types[seq[end_k]]
				right_s = .R if (t == .R || t == .AN || t == .EN) else .L
			}
			fill := left_s if left_s == right_s else embed_dir
			for j in k ..< end_k {
				types[seq[j]] = fill
			}
			k = end_k
		}

		// I1, I2: implicit levels.
		for idx in seq {
			t := types[idx]
			if (lvl & 1) == 0 {
				if t == .R {
					levels[idx] = lvl + 1
				} else if t == .AN || t == .EN {
					levels[idx] = lvl + 2
				}
			} else {
				if t == .L || t == .EN || t == .AN {
					levels[idx] = lvl + 1
				}
			}
		}
	}

	// Merge contiguous scalars of equal resolved level into compact Bidi_Runs.
	out_runs, or_err := make([dynamic]Bidi_Run, 0, 16, a)
	if or_err != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(out_runs)
	has_rtl := (base_level & 1) != 0
	run_start := uint(0)
	run_lvl := levels[0]
	if (run_lvl & 1) != 0 {
		has_rtl = true
	}
	for i in 1 ..< count {
		if (levels[i] & 1) != 0 {
			has_rtl = true
		}
		if levels[i] != run_lvl {
			if !push(&out_runs, Bidi_Run{from = run_start, to = starts[i], level = run_lvl}) {
				return {}, .Out_Of_Memory
			}
			run_start = starts[i]
			run_lvl = levels[i]
		}
	}
	if !push(&out_runs, Bidi_Run{from = run_start, to = total, level = run_lvl}) {
		return {}, .Out_Of_Memory
	}

	exact, exact_ok := exact_copy(out_runs[:], a)
	if !exact_ok {
		return {}, .Out_Of_Memory
	}
	return Bidi_Paragraph{base_level = base_level, has_rtl = has_rtl, runs = exact}, .None
}

// bidi_row_visual_runs clips `bp` to row display range [row_from, row_to),
// applies UAX #9 L1 trailing-whitespace reset and L2 level reversal, and writes
// the visual left-to-right directional runs into `out`.
bidi_row_visual_runs :: proc(
	text: string,
	bp: Bidi_Paragraph,
	row_from, row_to: uint,
	out: ^[dynamic]Bidi_Run,
) -> bool {
	clear(out)
	if row_from >= row_to {
		return true
	}
	if !bp.has_rtl && bp.base_level == 0 {
		return push(out, Bidi_Run{from = row_from, to = row_to, level = 0})
	}

	// Find first run ending after row_from via binary search.
	lo, hi := 0, len(bp.runs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bp.runs[mid].to <= row_from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}

	// Collect logical clipped runs.
	for i := lo; i < len(bp.runs) && bp.runs[i].from < row_to; i += 1 {
		r := bp.runs[i]
		f := max(r.from, row_from)
		t := min(r.to, row_to)
		if f < t {
			if !push(out, Bidi_Run{from = f, to = t, level = r.level}) {
				return false
			}
		}
	}
	if len(out) == 0 {
		return push(out, Bidi_Run{from = row_from, to = row_to, level = bp.base_level})
	}

	// L1: reset trailing whitespace / isolate / BN characters at the end of the row to base_level.
	trim := row_to
	for trim > row_from {
		ch, sz := utf8.decode_last_rune_in_string(text[row_from:trim])
		c := bidi_class(ch)
		if c == .WS || c == .FSI || c == .LRI || c == .RLI || c == .PDI || is_removed_by_x9(c) || c == .S || c == .B {
			trim -= uint(sz)
		} else {
			break
		}
	}
	if trim < row_to {
		// Truncate/split any runs past `trim` and append one trailing base_level run.
		kept := len(out)
		for kept > 0 && out[kept - 1].from >= trim {
			kept -= 1
		}
		resize(out, kept)
		if kept > 0 && out[kept - 1].to > trim {
			out[kept - 1].to = trim
		}
		if len(out) > 0 && out[len(out) - 1].level == bp.base_level && out[len(out) - 1].to == trim {
			out[len(out) - 1].to = row_to
		} else if !push(out, Bidi_Run{from = trim, to = row_to, level = bp.base_level}) {
			return false
		}
	}

	// L2: reverse contiguous subsequences of runs at level >= k from max_level down to min_odd_level.
	max_lvl: u8 = 0
	min_odd: u8 = 255
	for r in out {
		if r.level > max_lvl {
			max_lvl = r.level
		}
		if (r.level & 1) != 0 && r.level < min_odd {
			min_odd = r.level
		}
	}
	if min_odd == 255 {
		return true
	}
	for lvl := int(max_lvl); lvl >= int(min_odd); lvl -= 1 {
		i := 0
		for i < len(out) {
			if int(out[i].level) < lvl {
				i += 1
				continue
			}
			j := i + 1
			for j < len(out) && int(out[j].level) >= lvl {
				j += 1
			}
			a_idx, b_idx := i, j - 1
			for a_idx < b_idx {
				out[a_idx], out[b_idx] = out[b_idx], out[a_idx]
				a_idx += 1
				b_idx -= 1
			}
			i = j
		}
	}
	return true
}
