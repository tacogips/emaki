package main

// Seeded hop and decor rows of lean_oracle/hop_decor.rs at 6937479, described
// in hop-decor.md. Inputs and answers both come from the production packages.
// HopDecorOracle.lean builds the same stream on its own and compare.awk
// compares complete rows. Offsets are printed as Unicode scalar offsets.

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "core:fmt"
import "../../odin/decor"
import "../../odin/document"
import "../../odin/hop"

HOP_CASES :: 240
DECOR_CASES :: 240

// The number of scalars before a byte offset that must be a scalar boundary.
scalar_offset :: proc(text: string, at: uint) -> int {
	ensure(at <= uint(len(text)), "offset past the end of the text")
	ensure(utf8.valid_string(text), "text is not valid UTF-8")
	ensure(at == uint(len(text)) || utf8.rune_start(text[at]), "offset inside a scalar")
	return utf8.rune_count_in_string(text[:at])
}

// `position length scalar...` for every live target, in rank order.
write_pairs :: proc(b: ^strings.Builder, s: ^hop.Session, text: string) {
	for i in 0 ..< hop.session_count(s) {
		target, ok := hop.session_target(s, i)
		ensure(ok, "live target is missing")
		suffix := hop.session_suffix(s, i)
		fmt.sbprintf(b, " %d %d", scalar_offset(text, target.byte), len(suffix))
		for r in suffix {
			fmt.sbprintf(b, " %d", int(r))
		}
	}
}

run_hop :: proc() {
	seed := SEED
	for i in 0 ..< HOP_CASES {
		advance(&seed)
		words := strings.repeat(" word", int(3 + seed % 35), context.temp_allocator)
		text := strings.concatenate({"漢", words}, context.temp_allocator)

		doc: document.Document
		ensure(document.document_init(&doc, text) == .None)
		defer document.document_destroy(&doc)
		session: hop.Session
		ensure(hop.session_init(&session, hop.DEFAULT_KEYS, context.allocator, .Rust) == .None)
		defer hop.session_destroy(&session)

		scan := hop.Scan{row_from = 0, row_to = max(uint), head = 0}
		res, err := hop.session_start(&session, &doc, .Word, scan, 1)
		ensure(err == .None && res.kind == .Pending, "seeded hop case did not start")

		count := hop.session_count(&session)
		input := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&input, "%d", count)
		write_pairs(&input, &session, text)

		// The code is borrowed from the session, so copy it before feeding.
		code := hop.session_code(&session, uint((seed >> 8) % u64(count)))
		keys := make([dynamic]rune, context.temp_allocator)
		switch i % 4 {
		case 0:
		case 1: append(&keys, code[0])
		case 2: append(&keys, ..code)
		case 3: append(&keys, '!')
		}
		fmt.sbprintf(&input, " %d", len(keys))
		for key in keys {
			fmt.sbprintf(&input, " %d", int(key))
		}

		for key in keys {
			res, err = hop.session_feed(&session, &doc, key, 1)
			ensure(err == .None, "hop feed failed")
			if res.kind != .Pending {
				break
			}
		}

		output := strings.builder_make(context.temp_allocator)
		switch res.kind {
		case .Pending:
			fmt.sbprintf(&output, "0 %d", hop.session_count(&session))
			write_pairs(&output, &session, text)
		case .Jump:
			fmt.sbprintf(&output, "1 %d", scalar_offset(text, res.byte))
		case .Cancel:
			strings.write_string(&output, "2")
		}
		row(strings.to_string(input), strings.to_string(output))
	}
}

run_decor :: proc() {
	TEXT := "a漢😀bc\ufffcde"
	offsets := make([dynamic]uint)
	defer delete(offsets)
	for _, at in TEXT {
		append(&offsets, uint(at))
	}
	append(&offsets, uint(len(TEXT)))
	ensure(len(offsets) == 9, "the decor text has eight scalars")

	seed := SEED
	for i in 0 ..< DECOR_CASES {
		advance(&seed)
		a := uint(seed % 9)
		b := uint((seed >> 8) % 9)
		c := uint((seed >> 16) % 9)
		d := uint((seed >> 24) % 9)
		f, t := min(a, b), max(a, b)
		mf, mt := min(c, d), max(c, d)
		keep := i % 2 == 0
		alpha := 250 * uint((seed >> 32) % 5)
		beta := 250 * uint((seed >> 40) % 5)

		doc: document.Document
		ensure(document.document_init(&doc, TEXT) == .None)
		defer document.document_destroy(&doc)
		edit := document.Edit{from = offsets[f], to = offsets[t], insert = "漢"}
		applied, err := document.document_apply_edit(&doc, edit)
		ensure(applied && err == .None, "decor edit was rejected")
		want := strings.concatenate({TEXT[:offsets[f]], "漢", TEXT[offsets[t]:]}, context.temp_allocator)
		edited := document.document_text(&doc)
		ensure(edited == want, "edited text differs from prefix, insertion and suffix")

		mark := decor.Mark{from = offsets[mf], to = offsets[mt]}
		if keep {
			mark.style.min_width = f32(1)
		}
		mapped, kept, ok := decor.mark_map_through(mark, edit)
		ensure(ok, "mark mapping failed")
		combined := decor.combine_opacity(f32(alpha) / 1000, f32(beta) / 1000)
		opacity := int(math.floor(combined * 1000))

		output := fmt.tprintf("0 %d", opacity)
		if kept {
			output = fmt.tprintf("1 %d %d %d", scalar_offset(edited, mapped.from), scalar_offset(edited, mapped.to), opacity)
		}
		row(fmt.tprintf("%d %d %d %d %d %d %d", f, t, mf, mt, 1 if keep else 0, alpha, beta), output)
	}
}
