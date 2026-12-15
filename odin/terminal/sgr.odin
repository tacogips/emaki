package emaki_terminal

// SGR pen transitions and the streaming output decoder.
//
// The pen transition function follows proofs/Emaki/Sgr.lean at 6937479 (loop,
// extended, one). The decoder is an append-only shell transcript filter, not a
// VT emulator: text and LF and TAB are kept; every other control event, OSC, DCS,
// APC, PM, SOS and non-SGR CSI is consumed and ignored without acting on its
// contents. Rust handled only 0, 1 and 31-36; this keeps those colors and adds
// the rest of the Lean pen.

import "base:runtime"

Color_Kind :: enum u8 {
	Default,
	Indexed,
	Rgb,
}

// Color is comparable: unused fields are always zero.
Color :: struct {
	kind:  Color_Kind,
	index: u8,
	r:     u8,
	g:     u8,
	b:     u8,
}

Attr :: enum u8 {
	Bold,
	Dim,
	Italic,
	Underline,
	Blink,
	Inverse,
	Conceal,
	Strike,
}

Attrs :: bit_set[Attr;u8]

Pen :: struct {
	fg:    Color,
	bg:    Color,
	attrs: Attrs,
}

// A value of an SGR parameter list. `colon` is true when the parameter followed a
// ':' separator (a sub-parameter of the previous one).
Param :: struct {
	value: u32,
	colon: bool,
}

color_indexed :: proc(n: u32) -> Color {
	return Color{kind = .Indexed, index = u8(n % 256)}
}

color_rgb :: proc(r, g, b: u32) -> Color {
	return Color{kind = .Rgb, r = u8(r % 256), g = u8(g % 256), b = u8(b % 256)}
}

// The Rust palette for 31-36 (Nord) extended to the sixteen ANSI colors, the 6x6x6
// cube and the grey ramp. Returns RGB bytes.
color_resolve :: proc(c: Color, default: [3]u8) -> [3]u8 {
	switch c.kind {
	case .Default:
		return default
	case .Rgb:
		return {c.r, c.g, c.b}
	case .Indexed:
		n := int(c.index)
		if n < 16 {
			return ANSI16[n]
		}
		if n < 232 {
			v := n - 16
			levels := [6]u8{0, 95, 135, 175, 215, 255}
			return {levels[v / 36], levels[(v / 6) % 6], levels[v % 6]}
		}
		g := u8(8 + (n - 232) * 10)
		return {g, g, g}
	}
	return default
}

@(private)
ANSI16 := [16][3]u8 {
	{59, 66, 82}, // black   #3b4252
	{191, 97, 106}, // red     #bf616a
	{163, 190, 140}, // green   #a3be8c
	{235, 203, 139}, // yellow  #ebcb8b
	{129, 161, 193}, // blue    #81a1c1
	{180, 142, 173}, // magenta #b48ead
	{136, 192, 208}, // cyan    #88c0d0
	{229, 233, 240}, // white   #e5e9f0
	{76, 86, 106},
	{208, 135, 112},
	{143, 188, 130},
	{240, 220, 160},
	{143, 177, 215},
	{200, 160, 190},
	{143, 188, 187},
	{236, 239, 244},
}

// The pen used for stderr and diagnostics (Rust \x1b[31m).
pen_error :: proc() -> Pen {
	return Pen{fg = color_indexed(1)}
}

@(private)
sgr_one :: proc(pen: Pen, code: u32, has_sub: bool, sub: u32) -> Pen {
	p := pen
	switch {
	case code == 0:
		return Pen{}
	case code == 1:
		p.attrs += {.Bold}
	case code == 2:
		p.attrs += {.Dim}
	case code == 3:
		p.attrs += {.Italic}
	case code == 4:
		if has_sub && sub == 0 {
			p.attrs -= {.Underline}
		} else {
			p.attrs += {.Underline}
		}
	case code == 5 || code == 6:
		p.attrs += {.Blink}
	case code == 7:
		p.attrs += {.Inverse}
	case code == 8:
		p.attrs += {.Conceal}
	case code == 9:
		p.attrs += {.Strike}
	case code == 21:
		p.attrs += {.Underline}
	case code == 22:
		p.attrs -= {.Bold, .Dim}
	case code == 23:
		p.attrs -= {.Italic}
	case code == 24:
		p.attrs -= {.Underline}
	case code == 25:
		p.attrs -= {.Blink}
	case code == 27:
		p.attrs -= {.Inverse}
	case code == 28:
		p.attrs -= {.Conceal}
	case code == 29:
		p.attrs -= {.Strike}
	case code >= 30 && code <= 37:
		p.fg = color_indexed(code - 30)
	case code == 39:
		p.fg = Color{}
	case code >= 40 && code <= 47:
		p.bg = color_indexed(code - 40)
	case code == 49:
		p.bg = Color{}
	case code >= 90 && code <= 97:
		p.fg = color_indexed(code - 90 + 8)
	case code >= 100 && code <= 107:
		p.bg = color_indexed(code - 100 + 8)
	}
	return p
}

// The color after 38 or 48 and the number of parameters it consumed.
@(private)
sgr_extended :: proc(rest: []Param) -> (color: Color, ok: bool, used: int) {
	if len(rest) == 0 {
		return {}, false, 0
	}
	if rest[0].colon {
		n := 0
		for n < len(rest) && rest[n].colon {
			n += 1
		}
		used = n
		switch {
		case rest[0].value == 5 && n >= 2:
			return color_indexed(rest[1].value), true, used
		case rest[0].value == 2 && n == 4:
			return color_rgb(rest[1].value, rest[2].value, rest[3].value), true, used
		case rest[0].value == 2 && n >= 5:
			return color_rgb(rest[2].value, rest[3].value, rest[4].value), true, used
		}
		return {}, false, used
	}
	if len(rest) >= 2 && rest[0].value == 5 && !rest[1].colon {
		return color_indexed(rest[1].value), true, 2
	}
	if len(rest) >= 4 && rest[0].value == 2 && !rest[1].colon && !rest[2].colon && !rest[3].colon {
		return color_rgb(rest[1].value, rest[2].value, rest[3].value), true, 4
	}
	return {}, false, 0
}

// sgr_apply is Emaki.Sgr.apply: an empty list means [0]. Unknown codes leave the
// pen unchanged. Each round consumes at least one parameter.
sgr_apply :: proc(pen: Pen, params: []Param) -> Pen {
	zero := [1]Param{}
	ps := params
	if len(ps) == 0 {
		ps = zero[:]
	}
	p := pen
	i := 0
	for i < len(ps) {
		code := ps[i].value
		i += 1
		if code == 38 || code == 48 {
			color, ok, used := sgr_extended(ps[i:])
			if ok {
				if code == 38 {
					p.fg = color
				} else {
					p.bg = color
				}
			}
			i += used
		} else {
			j := i
			for j < len(ps) && ps[j].colon {
				j += 1
			}
			has_sub := j > i
			sub := u32(0)
			if has_sub {
				sub = ps[i].value
			}
			p = sgr_one(p, code, has_sub, sub)
			i = j
		}
	}
	return p
}

// ---------------------------------------------------------------------------
// Streaming decoder

Decode_State :: enum u8 {
	Ground,
	Esc,
	Esc_Inter,
	Csi,
	Str, // OSC, DCS, SOS, PM or APC payload
	Str_Esc,
}

// A pen run in decoder-relative clean bytes.
Run :: struct {
	from: uint,
	to:   uint,
	pen:  Pen,
}

// Decoder turns raw bytes into clean UTF-8 and coalesced pen runs. Feeding a
// stream in any chunking produces the same bytes and runs as feeding it whole,
// within the same budgets. Every field is private to the package.
Decoder :: struct {
	allocator:      runtime.Allocator,
	out:            [dynamic]u8,
	runs:           [dynamic]Run,
	pen:            Pen,
	run_start:      uint,
	state:          Decode_State,
	str_osc:        bool,
	u8_buf:         [4]u8,
	u8_len:         int,
	u8_need:        int,
	u8_lo:          u8,
	u8_hi:          u8,
	params:         [MAX_SGR_PARAMS]Param,
	nparams:        int,
	cur:            u32,
	cur_colon:      bool,
	csi_bad:        bool,
	max_out:        uint,
	max_runs:       uint,
	truncated:      bool, // stop at the first scalar that cannot fit
	runs_truncated: bool, // pen runs were dropped at max_runs
	failed:         bool, // sticky allocation failure; the contents are unusable
}

decoder_init :: proc(d: ^Decoder, max_out, max_runs: uint, allocator: runtime.Allocator) {
	d^ = {}
	d.allocator = allocator
	d.out = make([dynamic]u8, 0, 0, allocator)
	d.runs = make([dynamic]Run, 0, 0, allocator)
	d.max_out = max_out
	d.max_runs = max_runs
}

decoder_destroy :: proc(d: ^Decoder) {
	delete(d.out)
	delete(d.runs)
	d^ = {}
}

// decoder_begin starts a new stream with a fresh pen. The previous stream must
// have been finished.
decoder_begin :: proc(d: ^Decoder, pen: Pen) {
	d.pen = pen
	d.run_start = uint(len(d.out))
	d.state = .Ground
	d.u8_len = 0
	d.u8_need = 0
	d.nparams = 0
	d.cur = 0
	d.cur_colon = false
	d.csi_bad = false
}

decoder_feed :: proc(d: ^Decoder, chunk: []u8) {
	for b in chunk {
		decoder_byte(d, b)
	}
}

// decoder_finish flushes an incomplete scalar as U+FFFD, drops an unfinished
// escape and closes the last run.
decoder_finish :: proc(d: ^Decoder) {
	if d.u8_need > 0 {
		emit_replacement(d)
		d.u8_len = 0
		d.u8_need = 0
	}
	d.state = .Ground
	flush_run(d)
}

// Drop control bytes in literal text without interpreting ANSI sequences.
// Their printable payload stays visible under the supplied pen.
decoder_literal :: proc(d: ^Decoder, text: string, pen: Pen) {
	decoder_begin(d, pen)
	for b in transmute([]u8)text {
		ground_byte(d, b, false)
	}
	decoder_finish(d)
}

@(private)
emit_raw :: proc(d: ^Decoder, b: u8) {
	if d.truncated || uint(len(d.out)) >= d.max_out {
		d.truncated = true
		return
	}
	if _, err := append(&d.out, b); err != nil {
		d.failed = true
	}
}

@(private)
emit_bytes :: proc(d: ^Decoder, bs: []u8) {
	if d.truncated || uint(len(d.out)) + uint(len(bs)) > d.max_out {
		d.truncated = true
		return
	}
	if _, err := append(&d.out, ..bs); err != nil {
		d.failed = true
	}
}

@(private)
emit_replacement :: proc(d: ^Decoder) {
	emit_bytes(d, {0xEF, 0xBF, 0xBD})
}

@(private)
flush_run :: proc(d: ^Decoder) {
	now := uint(len(d.out))
	if now > d.run_start && d.pen != (Pen{}) {
		push_run(d, Run{d.run_start, now, d.pen})
	}
	d.run_start = now
}

@(private)
push_run :: proc(d: ^Decoder, r: Run) {
	n := len(d.runs)
	if n > 0 && d.runs[n - 1].pen == r.pen && d.runs[n - 1].to == r.from {
		d.runs[n - 1].to = r.to
		return
	}
	if uint(n) >= d.max_runs {
		d.runs_truncated = true
		return
	}
	if _, err := append(&d.runs, r); err != nil {
		d.failed = true
	}
}

@(private)
set_pen :: proc(d: ^Decoder, np: Pen) {
	if np == d.pen {
		return
	}
	flush_run(d)
	d.pen = np
}

@(private)
decoder_byte :: proc(d: ^Decoder, b: u8) {
	switch d.state {
	case .Ground:
		ground_byte(d, b)
	case .Esc:
		esc_byte(d, b)
	case .Esc_Inter:
		switch {
		case b == 0x1B:
			d.state = .Esc
		case b == 0x18 || b == 0x1A:
			d.state = .Ground
		case b >= 0x30 && b <= 0x7E:
			d.state = .Ground
		}
	case .Csi:
		csi_byte(d, b)
	case .Str:
		switch {
		case b == 0x1B:
			d.state = .Str_Esc
		case b == 0x18 || b == 0x1A:
			d.state = .Ground
		case b == 0x07 && d.str_osc:
			d.state = .Ground
		}
	case .Str_Esc:
		if b == '\\' {
			d.state = .Ground
		} else {
			d.state = .Esc
			esc_byte(d, b)
		}
	}
}

@(private)
esc_byte :: proc(d: ^Decoder, b: u8) {
	switch {
	case b == '[':
		d.state = .Csi
		d.nparams = 0
		d.cur = 0
		d.cur_colon = false
		d.csi_bad = false
	case b == ']':
		d.state = .Str
		d.str_osc = true
	case b == 'P' || b == 'X' || b == '^' || b == '_':
		d.state = .Str
		d.str_osc = false
	case b == 0x1B:
		d.state = .Esc
	case b >= 0x20 && b <= 0x2F:
		d.state = .Esc_Inter
	case:
		d.state = .Ground // final byte or an aborting control: consumed
	}
}

@(private)
push_param :: proc(d: ^Decoder, next_colon: bool) {
	if d.nparams < MAX_SGR_PARAMS {
		d.params[d.nparams] = Param{d.cur, d.cur_colon}
		d.nparams += 1
	}
	d.cur = 0
	d.cur_colon = next_colon
}

@(private)
csi_byte :: proc(d: ^Decoder, b: u8) {
	switch {
	case b >= '0' && b <= '9':
		v := d.cur * 10 + u32(b - '0') // cur <= 0xFFFFFF so this cannot overflow u32
		d.cur = min(v, MAX_SGR_VALUE)
	case b == ';':
		push_param(d, false)
	case b == ':':
		push_param(d, true)
	case b >= 0x3C && b <= 0x3F: // < = > ? private markers
		d.csi_bad = true
	case b >= 0x20 && b <= 0x2F: // intermediates
		d.csi_bad = true
	case b >= 0x40 && b <= 0x7E:
		push_param(d, false)
		if b == 'm' && !d.csi_bad {
			set_pen(d, sgr_apply(d.pen, d.params[:d.nparams]))
		}
		d.state = .Ground
	case b == 0x1B:
		d.state = .Esc
	case b == 0x18 || b == 0x1A:
		d.state = .Ground
	}
	// every other byte inside a malformed sequence is consumed until its terminator
}

@(private)
ground_byte :: proc(d: ^Decoder, b: u8, allow_escape := true) {
	if d.u8_need > 0 {
		if b >= d.u8_lo && b <= d.u8_hi {
			d.u8_buf[d.u8_len] = b
			d.u8_len += 1
			d.u8_need -= 1
			d.u8_lo = 0x80
			d.u8_hi = 0xBF
			if d.u8_need == 0 {
				finish_scalar(d)
			}
			return
		}
		emit_replacement(d)
		d.u8_len = 0
		d.u8_need = 0
	}
	switch {
	case b < 0x80:
		switch {
		case b == 0x1B && allow_escape:
			d.state = .Esc
		case b == '\n' || b == '\t' || (b >= 0x20 && b != 0x7F):
			emit_raw(d, b)
		}
	case b >= 0xC2 && b <= 0xDF:
		start_scalar(d, b, 1, 0x80, 0xBF)
	case b == 0xE0:
		start_scalar(d, b, 2, 0xA0, 0xBF)
	case b == 0xED:
		start_scalar(d, b, 2, 0x80, 0x9F)
	case b >= 0xE1 && b <= 0xEF:
		start_scalar(d, b, 2, 0x80, 0xBF)
	case b == 0xF0:
		start_scalar(d, b, 3, 0x90, 0xBF)
	case b >= 0xF1 && b <= 0xF3:
		start_scalar(d, b, 3, 0x80, 0xBF)
	case b == 0xF4:
		start_scalar(d, b, 3, 0x80, 0x8F)
	case:
		emit_replacement(d)
	}
}

@(private)
start_scalar :: proc(d: ^Decoder, b: u8, need: int, lo, hi: u8) {
	d.u8_buf[0] = b
	d.u8_len = 1
	d.u8_need = need
	d.u8_lo = lo
	d.u8_hi = hi
}

@(private)
finish_scalar :: proc(d: ^Decoder) {
	// C1 controls (U+0080..U+009F) are ignored like their 7-bit forms.
	if !(d.u8_len == 2 && d.u8_buf[0] == 0xC2 && d.u8_buf[1] < 0xA0) {
		emit_bytes(d, d.u8_buf[:d.u8_len])
	}
	d.u8_len = 0
}
