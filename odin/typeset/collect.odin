#+private
package typeset

import "core:fmt"
import "core:strings"
import m "../markup"

page_number :: proc "contextless" (digits: string) -> (number: u64, ok: bool) {
	if len(digits) == 0 || len(digits) > 9 || digits[0] == '0' {
		return 0, false
	}
	for i in 0 ..< len(digits) {
		if digits[i] < '0' || digits[i] > '9' do return 0, false
		number = number * 10 + u64(digits[i] - '0')
	}
	return number, true
}

page_name :: proc(name: string) -> (u64, u64, bool) {
	if !strings.has_prefix(name, "page-") || !strings.has_suffix(name, ".png") || len(name) < 9 {
		return 0, 0, false
	}
	digits := name[5:len(name)-4]
	delimiter := strings.index(digits, "-of-")
	if delimiter < 0 do return 0, 0, false
	first, last := digits[:delimiter], digits[delimiter+4:]
	page, p_ok := page_number(first)
	total, t_ok := page_number(last)
	return page, total, p_ok && t_ok
}

// Reads and validates the whole set. Any violation refuses the whole set.
collect_pages :: proc(f: ^Frame, fl: ^Flight, outdir: string, job: Job) {
	l: Dir_List
	fs_list(outdir, &l, f.hooks.io)
	if l.failed {
		step(fl, Action{op = .Page, kind = 1})
		step(fl, Action{op = .Validate})
		return
	}
	pages, totals: [LIST_CAP]u64
	unexpected := l.overflow
	too_many := false
	for i in 0 ..< l.count {
		page, total, ok := page_name(list_name(&l, i))
		pages[i], totals[i] = page, total
		unexpected ||= !ok
		too_many ||= total > MAX_PAGES
	}
	total, complete := page_set(pages[:l.count], totals[:l.count])
	switch {
	case unexpected:
		detail_refuse(&f.detail, .Bad_Output, message = "the compiler wrote an unexpected file")
	case too_many:
		detail_refuse(&f.detail, .Too_Many_Pages)
	case !complete:
		buf: [128]u8
		message := fmt.bprintf(buf[:], "the compiler wrote %d of %d pages", l.count, total)
		detail_refuse(&f.detail, .Bad_Output, message = message)
	}
	complete = complete && !unexpected && !too_many
	if complete {
		for n in 1 ..= total {
			name_buf: [PATH_CAP]u8
			name_tmp: [24]u8
			nc := Carve {
				buf = name_tmp[:],
			}
			carve(&nc, "page-")
			carve_u64(&nc, n)
			carve(&nc, "-of-")
			carve_u64(&nc, total)
			file, _ := carve(&nc, ".png")
			_ = file
			path := join_into(&name_buf, outdir, string(name_tmp[:nc.n]))
			remaining := u64(MAX_PNG_TOTAL) - fl.totals.bytes
			data, rerr := fs_read_regular(path, remaining, f.a, f.hooks.io)
			kind: u8
			ok := rerr == .None
			// The listing was complete, so a page that is gone or changes size
			// while it is read is retried, not remembered as invalid.
			#partial switch rerr {
			case .Oom:
				kind = 1
				detail_refuse(&f.detail, .Out_Of_Memory)
			case .Transient, .Missing, .Short, .Long:
				kind = 1
				detail_refuse(&f.detail, .Scratch)
			case .Oversized:
				if remaining < MAX_PNG_TOTAL {
					detail_refuse(&f.detail, .Output)
				}
			}
			info: Png_Info
			if ok {
				perr: Png_Error
				info, perr = png_validate(data, f.a)
				bump(&g_stats.pages_validated)
				ok = perr == .None
				if perr == .Oom {
					kind = 1
					detail_refuse(&f.detail, .Out_Of_Memory)
				} else if perr == .Limit {
					detail_refuse(&f.detail, .Too_Large)
				}
			}
			if ok && !job.typst {
				// The source was generated, so a fixed axis must match exactly. A
				// document may set its own Typst page, which only the limits check.
				ok = (!job.layout.width_fixed || axis_matches(true, job.layout.width_pt, u64(info.width))) &&
				     (!job.layout.height_fixed || axis_matches(true, job.layout.height_pt, u64(info.height)))
			}
			if ok {
				if _, admitted := admit_page(fl.totals, u64(info.width), u64(info.height), u64(len(data))); !admitted {
					detail_refuse(&f.detail, .Too_Large)
				}
			}
			before := fl.totals.pages
			step(fl, Action{op = .Page, ok = ok, kind = kind, w = u64(info.width), h = u64(info.height), n = u64(len(data))})
			if ok && fl.totals.pages == before + 1 {
				// the set takes ownership of the encoded bytes
				if _, aerr := append(&f.pages, m.Page{png = data, width = info.width, height = info.height}); aerr != nil {
					delete(data, f.a)
					fl.bad = true
					detail_refuse(&f.detail, .Out_Of_Memory)
					fl.verdict = .Temporary
					fl.totals = {}
					break
				}
			} else {
				if data != nil {
					delete(data, f.a)
				}
				break
			}
		}
	}
	step(fl, Action{op = .Validate, ok = complete && !fl.bad, n = total})
}
