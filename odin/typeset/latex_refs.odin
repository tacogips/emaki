#+private
package typeset

// \label and \ref. No Typst label is emitted, so no document text becomes one:
// the translator counts sections, figures and tables as `article` does and
// writes each referenced number as text at the offset that \ref remembered.

// What \label names. n is zero for nothing that can be referenced.
Target :: struct {
	parts:   [3]int,
	n:       int,
	section: bool,
}

Label :: struct {
	// lifetime: borrows from the request body, which outlives the emitter.
	name:   string,
	target: Target,
}

Ref :: struct {
	// lifetime: both borrow from the request body, which outlives the emitter.
	name, word: string,
	at:         int, // output offset
}

MAX_REF_NAME :: 256
// The longest number that \ref writes: three of five digits and two dots.
MAX_REF_CHARS :: 17

HEADING_NUMBERS :: "#set heading(numbering: \"1.1\")\n"

// The name of the `\label` or `\ref` whose backslash is s[cmd] and whose brace
// follows at i.
label_name :: proc(e: ^Emitter, s: string, cmd, i: int) -> (name: string, next: int, ok: bool) {
	name, next = read_group(e, s, i) or_return
	e.work += next - i
	if len(name) == 0 || len(name) > MAX_REF_NAME {
		return "", i, reject_at(e, latex_word(s, cmd))
	}
	for c in transmute([]u8)name {
		switch c {
		case '{', '}', '\\', '%', '$', '#', '&', '~', '\n', '\r':
			return "", i, reject_at(e, latex_word(s, cmd))
		}
	}
	return name, next, true
}

record_label :: proc(e: ^Emitter, name: string, target: Target) -> bool {
	if e.fail != .None {
		return false
	}
	charge_token(e) or_return
	if _, err := append(&e.labels, Label{name, target}); err != nil {
		return oom(e)
	}
	return true
}

record_ref :: proc(e: ^Emitter, name, word: string) -> bool {
	if e.fail != .None {
		return false
	}
	charge_token(e) or_return
	if _, err := append(&e.refs, Ref{name, word, len(e.buf)}); err != nil {
		return oom(e)
	}
	return true
}

// A numbered heading steps its counter and names what \label refers to.
step_section :: proc(e: ^Emitter, level: int) {
	e.sections[level - 1] += 1
	for j in level ..< len(e.sections) {
		e.sections[j] = 0
	}
	if level == 1 {
		e.in_section = true
	} else if !e.in_section {
		e.orphan = true
	}
	e.target = Target{parts = e.sections, n = level, section = true}
}

step_float :: proc(e: ^Emitter, table: bool) {
	counter := &e.tables if table else &e.figures
	counter^ += 1
	e.target = Target{parts = {counter^, 0, 0}, n = 1}
}

@(private = "file")
sift_down :: proc(labels: []Label, root, end: int) {
	r := root
	for {
		child := 2 * r + 1
		if child >= end {
			return
		}
		if child + 1 < end && labels[child].name < labels[child + 1].name {
			child += 1
		}
		if !(labels[r].name < labels[child].name) {
			return
		}
		labels[r], labels[child] = labels[child], labels[r]
		r = child
	}
}

@(private = "file")
sort_labels :: proc(labels: []Label) {
	n := len(labels)
	for i := n / 2 - 1; i >= 0; i -= 1 {
		sift_down(labels, i, n)
	}
	for end := n - 1; end > 0; end -= 1 {
		labels[0], labels[end] = labels[end], labels[0]
		sift_down(labels, 0, end)
	}
}

// The first label that is not smaller than name.
@(private = "file")
lower_bound :: proc(labels: []Label, name: string) -> int {
	lo, hi := 0, len(labels)
	for lo < hi {
		mid := (lo + hi) / 2
		if labels[mid].name < name {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// `#"1.2"` into buf; returns its length.
@(private = "file")
number_text :: proc(buf: ^[32]u8, t: Target) -> int {
	n := 0
	buf[n], buf[n + 1] = '#', '"'
	n += 2
	for k in 0 ..< t.n {
		if k > 0 {
			buf[n] = '.'
			n += 1
		}
		digits: [20]u8
		d, v := 0, t.parts[k]
		for {
			digits[d] = u8('0' + v % 10)
			d += 1
			v /= 10
			if v == 0 {
				break
			}
		}
		for d > 0 && n < len(buf) - 1 {
			d -= 1
			buf[n] = digits[d]
			n += 1
		}
	}
	buf[n] = '"'
	return n + 1
}

// Writes the number of every \ref. A document without one keeps its bytes.
resolve_refs :: proc(e: ^Emitter) -> bool {
	if e.fail != .None {
		return false
	}
	if len(e.refs) == 0 {
		return true
	}
	labels := e.labels[:]
	sort_labels(labels)
	sections := false
	added := 0
	buf: [32]u8
	for r in e.refs {
		k := lower_bound(labels, r.name)
		if k >= len(labels) || labels[k].name != r.name {
			return reject_at(e, r.word)
		}
		if k + 1 < len(labels) && labels[k + 1].name == r.name {
			return reject_at(e, r.word)
		}
		t := labels[k].target
		if t.n == 0 || (t.section && e.orphan) {
			return reject_at(e, r.word)
		}
		sections = sections || t.section
		added += number_text(&buf, t)
	}
	header := HEADING_NUMBERS if sections else ""
	total := u64(len(e.buf)) + u64(added) + u64(len(header))
	if total > MAX_EMIT {
		return reject(e)
	}
	// The old body stays owned by the emitter until the new one is complete.
	out, err := make([dynamic]u8, 0, int(total), e.allocator)
	if err != nil {
		return oom(e)
	}
	ok := false
	defer if !ok {
		delete(out)
	}
	if _, aerr := append_string(&out, header); aerr != nil {
		return oom(e)
	}
	// The references were recorded in the order of their offsets.
	prev := 0
	for r in e.refs {
		if _, aerr := append(&out, ..e.buf[prev:r.at]); aerr != nil {
			return oom(e)
		}
		n := number_text(&buf, labels[lower_bound(labels, r.name)].target)
		if _, aerr := append(&out, ..buf[:n]); aerr != nil {
			return oom(e)
		}
		prev = r.at
	}
	if _, aerr := append(&out, ..e.buf[prev:]); aerr != nil {
		return oom(e)
	}
	delete(e.buf)
	e.buf = out
	ok = true
	for c in header {
		if c == '\n' {
			e.lines += 1
		}
	}
	return true
}
