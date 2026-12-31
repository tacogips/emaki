package typeset

// Why a request gave no pages, where in the body that was, and which drawn
// characters have no glyph. A Detail holds no pointer and is owned by the caller.

import "core:fmt"
import "core:unicode/utf8"
import m "../markup"
import mc "../markup_cache"

Reason :: enum u8 {
	None,
	Bad_Index,
	Too_Many_Requests,
	Empty,
	Too_Long,
	Bad_Text,
	Too_Deep,
	Unsupported,
	Compile_Error,
	File_Access,
	Missing_Font,
	Too_Many_Pages,
	Too_Large,
	Timed_Out,
	Memory,
	Output,
	No_Compiler,
	No_Confinement,
	Compiler_Failed,
	Bad_Output,
	Scratch,
	Out_Of_Memory,
	Cancelled,
	Cache_Refused,
	Not_Recorded,
}

Notice_Kind :: enum u8 {
	None,
	No_Glyph,
}

// line and column are 1-based in the request body, 0 unknown.
Notice :: struct {
	kind:         Notice_Kind,
	line, column: int,
	scalar:       rune,
}

MESSAGE_CAP :: 240
NOTICE_CAP :: 4

Detail :: struct {
	reason:       Reason,
	line, column: int, // 1-based in the request body, columns count characters, 0 unknown
	message:      [MESSAGE_CAP]u8, // UTF-8, cut at a character
	message_len:  int,
	notices:      [NOTICE_CAP]Notice,
	notice_count: int, // stored ones
	notice_total: int,
	remembered:   bool,
	unresolved:   bool,
}

// The message of d, borrowed from d.
detail_message :: proc(d: ^Detail) -> string {
	if d == nil {
		return ""
	}
	return string(d.message[:clamp(d.message_len, 0, MESSAGE_CAP)])
}

// lifetime: the caller owns d and buf. The result borrows buf until reuse. The
// optional location and the message are truncated at a UTF-8 boundary.
detail_text :: proc(d: ^Detail, buf: []u8) -> string {
	if d == nil {
		return ""
	}
	message := detail_message(d)
	suffix := ""
	if d.reason == .Unsupported && len(message) > 0 && message[0] == '\\' {
		suffix = " is not supported."
		name := message[1:]
		if name != "" && name[len(name) - 1] == '*' {
			name = name[:len(name) - 1]
		}
		switch name {
		case "input", "include", "includeonly", "includegraphics", "openin", "read",
		     "usepackage", "RequirePackage", "RequirePackageWithOptions", "LoadClass",
		     "LoadClassWithOptions", "InputIfFileExists", "IfFileExists", "documentclass",
		     "newfont", "PassOptionsToClass", "PassOptionsToPackage",
		     "ProvidesClass", "ProvidesFile":
			suffix = " would load a file or package, which is not allowed."
		case "def", "gdef", "edef", "xdef", "let", "newcommand", "renewcommand", "providecommand",
		     "newenvironment", "renewenvironment", "DeclareMathOperator", "newcounter",
		     "newlength", "newsavebox", "newtheorem", "ProvideTextCommandDefault",
		     "expandafter", "noexpand", "@ifstar", "ExecuteOptions", "ProcessOptions",
		     "CheckCommand", "DeclareOption", "DeclareRobustCommand",
		     "if", "ifdim", "iffalse", "ifhbox", "ifhmode", "ifinner", "ifmmode",
		     "ifnum", "ifodd", "iftrue", "ifvbox", "ifvmode", "ifvoid", "ifx", "else", "fi":
			suffix = " needs macros, which are not run."
		}
	}
	location: [64]u8
	prefix := ""
	if d.line > 0 && d.column > 0 {
		prefix = fmt.bprintf(location[:], "Line %d, column %d: ", d.line, d.column)
	} else if d.line > 0 {
		prefix = fmt.bprintf(location[:], "Line %d: ", d.line)
	}
	n := 0
	for part in ([3]string{prefix, message, suffix}) {
		for r in part {
			encoded, width := utf8.encode_rune(r)
			if width > len(buf) - n {
				return string(buf[:n])
			}
			n += copy(buf[n:], encoded[:width])
		}
	}
	return string(buf[:n])
}

// Stores s, cut at a character, with control characters as blanks.
@(private)
detail_set_message :: proc(d: ^Detail, s: string) {
	n := 0
	for r in s {
		c := r
		if c < 0x20 || (c >= 0x7F && c < 0xA0) {
			c = ' '
		}
		enc, size := utf8.encode_rune(c)
		if n + size > MESSAGE_CAP {
			break
		}
		for k in 0 ..< size {
			d.message[n + k] = enc[k]
		}
		n += size
	}
	d.message_len = n
}

// Records the first refusal only: a later, more general one must not replace it.
@(private)
detail_refuse :: proc(d: ^Detail, reason: Reason, line := 0, column := 0, message := "") {
	if d.reason != .None {
		return
	}
	d.reason = reason
	d.line, d.column = line, column
	detail_set_message(d, message)
}

@(private)
detail_notice :: proc(d: ^Detail, line, column: int, scalar: rune) {
	if d.notice_count < NOTICE_CAP {
		d.notices[d.notice_count] = Notice{kind = .No_Glyph, line = line, column = column, scalar = scalar}
		d.notice_count += 1
	}
	d.notice_total += 1
}

// One diagnostic of the pinned compiler in its short format. line counts from
// 1 and column from 0, in characters, both in the generated file.
@(private)
Diagnostic :: struct {
	found:        bool,
	line, column: int,
	message:      string, // borrowed from the parsed text
}

@(private)
DIAG_PREFIX :: "main.typ:"

@(private = "file")
diag_number :: proc "contextless" (s: string, i: int) -> (value, next: int, ok: bool) {
	k := i
	v := 0
	for k < len(s) && s[k] >= '0' && s[k] <= '9' {
		if v > 1_000_000 {
			return 0, k, false
		}
		v = v * 10 + int(s[k] - '0')
		k += 1
	}
	if k == i {
		return 0, k, false
	}
	return v, k, true
}

@(private = "file")
find :: proc "contextless" (s, needle: string) -> int {
	for i := 0; i + len(needle) <= len(s); i += 1 {
		if s[i:i + len(needle)] == needle {
			return i
		}
	}
	return -1
}

// The first line that starts with `main.typ:` and holds `: error: `.
@(private)
parse_diagnostic :: proc(text: string) -> (d: Diagnostic) {
	pos := 0
	for pos < len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := text[pos:end]
		pos = end + 1
		if len(line) < len(DIAG_PREFIX) || line[:len(DIAG_PREFIX)] != DIAG_PREFIX {
			continue
		}
		l, k, lok := diag_number(line, len(DIAG_PREFIX))
		if !lok || k >= len(line) || line[k] != ':' {
			continue
		}
		c, k2, cok := diag_number(line, k + 1)
		if !cok {
			continue
		}
		rest := line[k2:]
		MARK :: ": error: "
		if len(rest) < len(MARK) || rest[:len(MARK)] != MARK {
			continue
		}
		message := rest[len(MARK):]
		// The compiler names the local path it searched.
		if cut := find(message, " (searched at"); cut >= 0 {
			message = message[:cut]
		}
		return Diagnostic{found = true, line = l, column = c, message = message}
	}
	return {}
}

@(private)
file_access_message :: proc "contextless" (message: string) -> (access, package_load: bool) {
	starts :: proc "contextless" (s, p: string) -> bool {
		return len(s) >= len(p) && s[:len(p)] == p
	}
	package_load = starts(message, "failed to download package") || starts(message, "package not found")
	access = package_load || starts(message, "file not found") || starts(message, "failed to load file") ||
	         starts(message, "path `")
	return
}

// What happened to one call, for the final reason.
@(private)
Outcome_Info :: struct {
	error:     m.Error,
	failure:   mc.Failure,
	status:    m.Status,
	ran:       bool, // the provider was called by this call
	index:     int,
	body:      string, // the request body, borrowed from the document
}

@(private = "file")
replace_reason :: proc(d: ^Detail, reason: Reason) {
	d^ = {}
	d.reason = reason
}

// Invariant P2: a result without pages has a reason. The first matching row
// decides, and the error is tested before the status because the view of a
// zero Result has status Text.
@(private)
settle_detail :: proc(d: ^Detail, o: Outcome_Info) {
	switch {
	case o.error == .Bad_Index || o.failure == .Bad_Index:
		replace_reason(d, .Bad_Index)
	case o.error == .Out_Of_Memory || o.failure == .Out_Of_Memory:
		replace_reason(d, .Out_Of_Memory)
	case o.failure == .Cancelled:
		replace_reason(d, .Cancelled)
	case o.failure != .None:
		replace_reason(d, .Cache_Refused)
	case o.status == .Pages:
		if !o.ran {
			d^ = {}
		}
		// a provider that published has no reason
		d.reason, d.line, d.column, d.message_len = .None, 0, 0, 0
	case o.ran && d.reason != .None:
	case o.ran:
		replace_reason(d, .Bad_Output) // markup refused its pages
	case o.index + 1 > m.MAX_RENDER_REQUESTS:
		replace_reason(d, .Too_Many_Requests)
	case len(o.body) > m.MAX_RENDER_BODY_BYTES:
		replace_reason(d, .Too_Long)
	case len(trim_ws(o.body)) == 0:
		replace_reason(d, .Empty)
	case:
		replace_reason(d, .Not_Recorded) // a cache hit or a join
	}
}
