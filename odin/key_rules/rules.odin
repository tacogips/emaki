package key_rules

Control :: enum {Text, Newline, Tab, Other}

printable :: proc "contextless" (r: rune) -> bool {
	return r >= 0x20 && !(0x7f <= r && r <= 0x9f) && !(0xf700 <= r && r <= 0xf8ff)
}

control_text :: proc "contextless" (s: string) -> Control {
	switch s {
	case "": return .Text
	case "\r", "\n", "\r\n", "\x03": return .Newline
	case "\t": return .Tab
	}
	for r in s {
		if printable(r) do return .Text
	}
	return .Other
}

control_value :: proc "contextless" (c: Control) -> string {
	switch c {
	case .Newline: return "\n"
	case .Tab: return "\t"
	case .Text, .Other: return ""
	}
	return ""
}
