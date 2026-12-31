package emaki_draw_gate

FIRST_MS :: 100
LIMIT_MS :: 3200
STRIKES_MAX :: 5

Gate :: struct {
	refused, asked: bool,
	strikes: u8,
	at: u64,
}

delay :: proc(strikes: u8) -> u64 {
	return u64(FIRST_MS) << min(strikes, STRIKES_MAX)
}

@(private)
deadline :: proc(now, wait: u64) -> u64 {
	return min(now, max(u64) - wait) + wait
}

refuse :: proc(g: ^Gate, now: u64) {
	if g.refused && now < g.at {return}
	g.at = deadline(now, delay(g.strikes))
	g.strikes = min(g.strikes, STRIKES_MAX - 1) + 1
	g.refused, g.asked = true, false
}

ready :: proc(g: Gate, now: u64) -> bool {
	return !g.refused || now >= g.at
}

pending :: proc(g: Gate) -> bool {
	return g.refused && !g.asked
}

due :: proc(g: ^Gate, now: u64) -> bool {
	if !pending(g^) || now < g.at {return false}
	g.asked = true
	return true
}

postpone :: proc(g: ^Gate, now: u64) {
	if !g.refused || !g.asked {return}
	g.at, g.asked = deadline(now, FIRST_MS), false
}

clear :: proc(g: ^Gate) {
	g^ = {}
}

TEXT_MAX :: 160
Text :: struct {
	buf: [TEXT_MAX]u8,
	n: int,
}

text_set :: proc(t: ^Text, s: string) -> bool {
	n := min(len(s), TEXT_MAX)
	for n < len(s) && n > 0 && (s[n] & 0xc0) == 0x80 {n -= 1}
	slice := s[:n]
	if text_of(t) == slice {return false}
	copy(t.buf[:], slice)
	t.n = n
	return true
}

// lifetime: borrows the owner's fixed buffer until the next write.
text_of :: proc(t: ^Text) -> string {
	return string(t.buf[:t.n])
}
