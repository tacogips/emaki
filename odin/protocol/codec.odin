package emaki_protocol

// Canonical command bytes, version 1 (see design.md for the table).
//
//   frame   = 'E' 'M' 'P' 0x01 tag payload
//   U = u64 LE, I = i32 LE, L = i64 LE, B = one byte 0|1,
//   S = u32 LE length + that many valid UTF-8 bytes
//
// One slice is one frame. Decoding is strict: a first pass without any
// allocation consumes the whole frame and validates every tag, flag, length,
// scalar and UTF-8 field; a second pass over the owned copy builds the typed
// command with the same reader, so the passes cannot disagree.

import "base:runtime"
import "core:unicode/utf8"
import lasso "../lasso"
import rich "../rich"

// Encoded owns the exact bytes of one frame.
Encoded :: struct {
	bytes:     []u8,
	allocator: runtime.Allocator,
}

// Decoded owns a copy of the frame and the typed lasso arrays. Strings in
// `command` borrow `frame`. A view of `command` expires when this value is
// replaced by a successful decode or destroyed.
Decoded :: struct {
	command:   Command,
	frame:     []u8,
	points:    []lasso.Point,
	targets:   []Lasso_Target,
	allocator: runtime.Allocator,
}

encoded_destroy :: proc(e: ^Encoded) {
	if len(e.bytes) > 0 {
		delete(e.bytes, e.allocator)
	}
	e^ = {}
}

decoded_destroy :: proc(d: ^Decoded) {
	if len(d.frame) > 0 {
		delete(d.frame, d.allocator)
	}
	if len(d.points) > 0 {
		delete(d.points, d.allocator)
	}
	if len(d.targets) > 0 {
		delete(d.targets, d.allocator)
	}
	d^ = {}
}

// ---------------------------------------------------------------------------
// Size and direct validation

@(private)
str_size :: proc(s: string) -> (int, Error) {
	if len(s) > MAX_STRING {
		return 0, .Limit_Exceeded
	}
	if !utf8.valid_string(s) {
		return 0, .Invalid_Utf8
	}
	return 4 + len(s), .None
}

@(private)
media_size :: proc(m: Media) -> (n: int, err: Error) {
	n = 1
	switch v in m {
	case rich.Image:
		a := str_size(v.src) or_return
		b := str_size(v.alt) or_return
		return n + a + b, .None
	case rich.Video:
		a := str_size(v.src) or_return
		n += a + 1
		if v.poster.present {
			p := str_size(v.poster.value) or_return
			n += p
		} else if len(v.poster.value) != 0 {
			return 0, .Invalid_Data
		}
		return n + 8 + 1 + 8, .None
	case rich.Custom:
		a := str_size(v.kind) or_return
		b := str_size(v.payload) or_return
		return n + a + b, .None
	}
	return 0, .Invalid_Command
}

// command_size validates `c` with exactly the checks encode applies and
// returns the encoded frame length. It never allocates.
command_size :: proc(c: Command) -> (size: int, err: Error) {
	n := HEADER_LEN
	switch v in c {
	case Insert_Text:
		n += str_size(v.text) or_return
	case Delete_Backward, Delete_Forward, Undo, Redo, Canvas_Undo, Canvas_Redo, Submit, Start_Stream:
	case Set_Selection:
		n += 16
	case Scroll_To:
		n += 8
	case Insert_Element:
		n += 8
		n += media_size(v.media) or_return
	case Seek_Video:
		n += 16
	case Canvas_Add_Rect:
		n += 16
	case Canvas_Delete:
		n += 8
	case Composer_Insert:
		n += str_size(v.text) or_return
	case Append_Stream:
		n += 8
		n += str_size(v.chunk) or_return
	case Finish_Stream:
		n += 8
	case Navigate_History:
		n += 8
	case Lasso_Select:
		if len(v.poly) > MAX_LASSO || len(v.targets) > MAX_LASSO {
			return 0, .Limit_Exceeded
		}
		n += 4 + 8 * len(v.poly) + 4
		for t in v.targets {
			switch _ in t.hit {
			case Text_Span:
				n += 16 + 1 + 24
			case Media_Element:
				n += 16 + 1 + 8
			case:
				return 0, .Invalid_Command
			}
		}
	case:
		return 0, .Invalid_Command
	}
	if n > MAX_FRAME {
		return 0, .Limit_Exceeded
	}
	return n, .None
}

// ---------------------------------------------------------------------------
// Encoding

@(private)
Writer :: struct {
	buf: []u8,
	pos: int,
}

@(private)
put_u8 :: proc(w: ^Writer, v: u8) {
	w.buf[w.pos] = v
	w.pos += 1
}

@(private)
put_uint :: proc(w: ^Writer, v: u64, width: int) {
	for i in 0 ..< width {
		w.buf[w.pos + i] = u8(v >> (8 * uint(i)))
	}
	w.pos += width
}

@(private)
put_u64 :: proc(w: ^Writer, v: u64) {
	put_uint(w, v, 8)
}

@(private)
put_i32 :: proc(w: ^Writer, v: i32) {
	put_uint(w, u64(u32(v)), 4)
}

@(private)
put_str :: proc(w: ^Writer, s: string) {
	put_uint(w, u64(len(s)), 4)
	copy(w.buf[w.pos:], s)
	w.pos += len(s)
}

// encode builds the canonical frame for `c` into `dst`. The new bytes are
// produced before the old ones are retired, so `c` may borrow from the very
// Encoded being replaced. On error `dst` is unchanged.
encode :: proc(c: Command, dst: ^Encoded, allocator := context.allocator) -> Error {
	size := command_size(c) or_return
	buf, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	w := Writer{buf, 0}
	put_u8(&w, 'E')
	put_u8(&w, 'M')
	put_u8(&w, 'P')
	put_u8(&w, VERSION)
	put_u8(&w, command_tag(c))
	switch v in c {
	case Insert_Text:
		put_str(&w, v.text)
	case Delete_Backward, Delete_Forward, Undo, Redo, Canvas_Undo, Canvas_Redo, Submit, Start_Stream:
	case Set_Selection:
		put_u64(&w, u64(v.anchor))
		put_u64(&w, u64(v.head))
	case Scroll_To:
		put_u64(&w, u64(v.top))
	case Insert_Element:
		put_u64(&w, u64(v.anchor))
		switch m in v.media {
		case rich.Image:
			put_u8(&w, 1)
			put_str(&w, m.src)
			put_str(&w, m.alt)
		case rich.Video:
			put_u8(&w, 2)
			put_str(&w, m.src)
			put_u8(&w, 1 if m.poster.present else 0)
			if m.poster.present {
				put_str(&w, m.poster.value)
			}
			put_u64(&w, m.duration_ms)
			put_u8(&w, 1 if m.playing else 0)
			put_u64(&w, m.position_ms)
		case rich.Custom:
			put_u8(&w, 3)
			put_str(&w, m.kind)
			put_str(&w, m.payload)
		}
	case Seek_Video:
		put_u64(&w, v.id)
		put_u64(&w, v.t_ms)
	case Canvas_Add_Rect:
		put_i32(&w, v.x0)
		put_i32(&w, v.y0)
		put_i32(&w, v.x1)
		put_i32(&w, v.y1)
	case Canvas_Delete:
		put_u64(&w, v.id)
	case Composer_Insert:
		put_str(&w, v.text)
	case Append_Stream:
		put_u64(&w, v.id)
		put_str(&w, v.chunk)
	case Finish_Stream:
		put_u64(&w, v.id)
	case Navigate_History:
		put_u64(&w, u64(v.index))
	case Lasso_Select:
		put_uint(&w, u64(len(v.poly)), 4)
		for p in v.poly {
			put_i32(&w, p.x)
			put_i32(&w, p.y)
		}
		put_uint(&w, u64(len(v.targets)), 4)
		for t in v.targets {
			put_i32(&w, t.box.x0)
			put_i32(&w, t.box.y0)
			put_i32(&w, t.box.x1)
			put_i32(&w, t.box.y1)
			switch h in t.hit {
			case Text_Span:
				put_u8(&w, 1)
				put_u64(&w, h.block_id)
				put_u64(&w, u64(h.from))
				put_u64(&w, u64(h.to))
			case Media_Element:
				put_u8(&w, 2)
				put_u64(&w, h.id)
			}
		}
	}
	assert(w.pos == size, "encoded size mismatch")
	old := dst^
	dst^ = Encoded{buf, allocator}
	encoded_destroy(&old)
	return .None
}

// ---------------------------------------------------------------------------
// Decoding

@(private)
Reader :: struct {
	data: []u8,
	pos:  int,
}

@(private)
remaining :: proc(r: ^Reader) -> int {
	return len(r.data) - r.pos
}

@(private)
get_u8 :: proc(r: ^Reader) -> (v: u8, err: Error) {
	if remaining(r) < 1 {
		return 0, .Malformed_Frame
	}
	v = r.data[r.pos]
	r.pos += 1
	return v, .None
}

@(private)
get_uint :: proc(r: ^Reader, width: int) -> (v: u64, err: Error) {
	if remaining(r) < width {
		return 0, .Malformed_Frame
	}
	for i in 0 ..< width {
		v |= u64(r.data[r.pos + i]) << (8 * uint(i))
	}
	r.pos += width
	return v, .None
}

@(private)
get_u64 :: proc(r: ^Reader) -> (u64, Error) {
	return get_uint(r, 8)
}

@(private)
get_i32 :: proc(r: ^Reader) -> (i32, Error) {
	v, err := get_uint(r, 4)
	return i32(u32(v)), err
}

@(private)
get_bool :: proc(r: ^Reader) -> (bool, Error) {
	b, err := get_u8(r)
	if err != .None {
		return false, err
	}
	if b > 1 {
		return false, .Malformed_Frame
	}
	return b == 1, .None
}

// The returned string borrows r.data.
@(private)
get_str :: proc(r: ^Reader) -> (s: string, err: Error) {
	n := get_uint(r, 4) or_return
	if n > MAX_STRING {
		return "", .Limit_Exceeded
	}
	if u64(remaining(r)) < n {
		return "", .Malformed_Frame
	}
	s = string(r.data[r.pos:r.pos + int(n)])
	if !utf8.valid_string(s) {
		return "", .Invalid_Utf8
	}
	r.pos += int(n)
	return s, .None
}

@(private)
get_media :: proc(r: ^Reader) -> (m: Media, err: Error) {
	tag := get_u8(r) or_return
	switch tag {
	case 1:
		img: rich.Image
		img.src = get_str(r) or_return
		img.alt = get_str(r) or_return
		return img, .None
	case 2:
		v: rich.Video
		v.src = get_str(r) or_return
		if get_bool(r) or_return {
			v.poster = {true, get_str(r) or_return}
		}
		v.duration_ms = get_u64(r) or_return
		v.playing = get_bool(r) or_return
		v.position_ms = get_u64(r) or_return
		return v, .None
	case 3:
		c: rich.Custom
		c.kind = get_str(r) or_return
		c.payload = get_str(r) or_return
		return c, .None
	}
	return nil, .Malformed_Frame
}

// parse_frame is the single reader. With nil output arrays it only counts
// (pass one, allocation free); otherwise it fills `points` and `targets`
// (pass two, sized from pass one). Strings borrow `frame`.
@(private)
parse_frame :: proc(frame: []u8, points: []lasso.Point, targets: []Lasso_Target, fill: bool) -> (cmd: Command, np, nt: int, err: Error) {
	if len(frame) > MAX_FRAME {
		return nil, 0, 0, .Limit_Exceeded
	}
	if len(frame) < HEADER_LEN || frame[0] != 'E' || frame[1] != 'M' || frame[2] != 'P' || frame[3] != VERSION {
		return nil, 0, 0, .Malformed_Frame
	}
	r := Reader{frame, HEADER_LEN}
	switch frame[4] {
	case 1:
		cmd = Insert_Text{get_str(&r) or_return}
	case 2:
		cmd = Delete_Backward{}
	case 3:
		cmd = Delete_Forward{}
	case 4:
		a := get_u64(&r) or_return
		h := get_u64(&r) or_return
		cmd = Set_Selection{uint(a), uint(h)}
	case 5:
		cmd = Undo{}
	case 6:
		cmd = Redo{}
	case 7:
		t := get_u64(&r) or_return
		cmd = Scroll_To{i64(t)}
	case 8:
		a := get_u64(&r) or_return
		m := get_media(&r) or_return
		cmd = Insert_Element{uint(a), m}
	case 9:
		id := get_u64(&r) or_return
		t := get_u64(&r) or_return
		cmd = Seek_Video{id, t}
	case 10:
		x0 := get_i32(&r) or_return
		y0 := get_i32(&r) or_return
		x1 := get_i32(&r) or_return
		y1 := get_i32(&r) or_return
		cmd = Canvas_Add_Rect{x0, y0, x1, y1}
	case 11:
		cmd = Canvas_Delete{get_u64(&r) or_return}
	case 12:
		cmd = Canvas_Undo{}
	case 13:
		cmd = Canvas_Redo{}
	case 14:
		cmd = Composer_Insert{get_str(&r) or_return}
	case 15:
		cmd = Submit{}
	case 16:
		cmd = Start_Stream{}
	case 17:
		id := get_u64(&r) or_return
		chunk := get_str(&r) or_return
		cmd = Append_Stream{id, chunk}
	case 18:
		cmd = Finish_Stream{get_u64(&r) or_return}
	case 19:
		cmd = Navigate_History{uint(get_u64(&r) or_return)}
	case 20:
		count := get_uint(&r, 4) or_return
		if count > MAX_LASSO {
			return nil, 0, 0, .Limit_Exceeded
		}
		// Reserve four bytes for the target count before multiplying.
		if remaining(&r) < 4 || u64(remaining(&r) - 4) / 8 < count {
			return nil, 0, 0, .Malformed_Frame
		}
		np = int(count)
		for i in 0 ..< np {
			x := get_i32(&r) or_return
			y := get_i32(&r) or_return
			if fill {
				points[i] = lasso.Point{x, y}
			}
		}
		tcount := get_uint(&r, 4) or_return
		if tcount > MAX_LASSO {
			return nil, 0, 0, .Limit_Exceeded
		}
		// Every target needs at least 25 bytes (box and a media alternative).
		if u64(remaining(&r)) / 25 < tcount {
			return nil, 0, 0, .Malformed_Frame
		}
		nt = int(tcount)
		for i in 0 ..< nt {
			c4: [4]i32
			for k in 0 ..< 4 {
				c4[k] = get_i32(&r) or_return
			}
			t := Lasso_Target {
				box = lasso.Box{c4[0], c4[1], c4[2], c4[3]},
			}
			switch get_u8(&r) or_return {
			case 1:
				b := get_u64(&r) or_return
				f := get_u64(&r) or_return
				e := get_u64(&r) or_return
				t.hit = Text_Span{b, uint(f), uint(e)}
			case 2:
				t.hit = Media_Element{get_u64(&r) or_return}
			case:
				return nil, 0, 0, .Malformed_Frame
			}
			if fill {
				targets[i] = t
			}
		}
		if fill {
			cmd = Lasso_Select{points[:np], targets[:nt]}
		} else {
			cmd = Lasso_Select{}
		}
	case:
		return nil, 0, 0, .Invalid_Command
	}
	if remaining(&r) != 0 {
		return nil, 0, 0, .Malformed_Frame
	}
	return cmd, np, nt, .None
}

// decode strictly parses one frame into `dst`. The result is built in a
// separate owner and only then replaces `dst`, so `frame` may alias the old
// contents of `dst` and a failure leaves `dst` and its views untouched.
decode :: proc(frame: []u8, dst: ^Decoded, allocator := context.allocator) -> Error {
	_, np, nt, perr := parse_frame(frame, nil, nil, false)
	if perr != .None {
		return perr
	}
	out: Decoded
	out.allocator = allocator
	failed := true
	defer if failed {
		decoded_destroy(&out)
	}
	owned, e1 := make([]u8, len(frame), allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	copy(owned, frame)
	out.frame = owned
	if np > 0 {
		pts, e2 := make([]lasso.Point, np, allocator)
		if e2 != nil {
			return .Out_Of_Memory
		}
		out.points = pts
	}
	if nt > 0 {
		tgs, e3 := make([]Lasso_Target, nt, allocator)
		if e3 != nil {
			return .Out_Of_Memory
		}
		out.targets = tgs
	}
	cmd, _, _, err := parse_frame(out.frame, out.points, out.targets, true)
	assert(err == .None, "second decode pass disagrees with the first")
	out.command = cmd
	failed = false
	old := dst^
	dst^ = out
	decoded_destroy(&old)
	return .None
}
