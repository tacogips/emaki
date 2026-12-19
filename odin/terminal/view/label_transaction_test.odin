#+test
#+build darwin
package terminal_view

import "base:runtime"
import "core:testing"
import "core:strings"
import "../../vim"
import term ".."

@(test)
prompt_tint_follows_role :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		g: Rig
		if !rig_open(t, &g) {return}
		defer rig_close(t, &g)
		needle :: "████"
		term.session_insert_text(&g.s, needle)
		before, ok := render(t, &g, LW, LH, scale)
		if !ok {return}
		p, exists := locate(&g, needle)
		if !testing.expect(t, exists && p.e.prompt) {return}
		prompt := proc(c: [4]int) -> bool {return near(c, {160.0/255,192.0/255,208.0/255,1})}
		plain := proc(c: [4]int) -> bool {return near(c, {216.0/255,222.0/255,233.0/255,1})}
		box := span_box(&g, p, scale)
		testing.expect(t, count(before, box, prompt) > 20 && count(before, box, plain) == 0)
		warm := g.v.cache[0]
		req, status, _ := term.session_submit(&g.s, 2)
		defer term.request_destroy(&req)
		if !testing.expect(t, status == .Dispatched) {return}
		after, drawn := render(t, &g, LW, LH, scale)
		if !drawn {return}
		q, found := locate(&g, needle)
		if !testing.expect(t, found && !q.e.prompt) {return}
		box = span_box(&g, q, scale)
		testing.expect(t, count(after, box, plain) > 20 && count(after, box, prompt) == 0)
		testing.expect(t, warm != nil && g.v.cache[0] == warm)
	}
}

@(test)
vim_prompt_header :: proc(t: ^testing.T) {
	buf: [513]u8
	long := strings.repeat("😀", 128, context.temp_allocator)
	body := strings.concatenate({"省略", long}, context.temp_allocator)
	for kind in vim.Prompt_Kind {
		value := vim_prompt_suffix(&buf, vim.Snapshot{prompt_kind = kind, prompt_text = body})
		testing.expect(t, value[0] == u8(vim.prompt_prefix(kind)) && value[1:] == long)
	}
	for scale in ([2]f64{1, 2}) {
		g: Rig
		if !rig_open(t, &g) {return}
		defer rig_close(t, &g)
		term.session_key(&g.s, "escape", false)
		idle, ok := render(t, &g, LW, LH, scale)
		if !ok {return}
		term.session_key(&g.s, "/", false)
		term.session_key(&g.s, "日", false)
		active, showing := render(t, &g, LW, LH, scale)
		if !showing {return}
		snap := term.session_vim_snapshot(&g.s)
		testing.expect(t, snap.has_prompt && snap.prompt_text == "日")
		label := view_label(&g.v, "/日", .Muted)
		used := false
		for draw in g.v.draws {
			if label != nil && draw.sprite == &label.sprite {used = true}
		}
		testing.expect(t, used)
		term.session_key(&g.s, "escape", false)
		restored, ended := render(t, &g, LW, LH, scale)
		if !ended {return}
		changed := 0
		for y in 0 ..< int(HEADER_H*scale) {
			for x in 0 ..< idle.w {
				if pixel(idle,x,y) != pixel(active,x,y) {changed += 1}
				if !testing.expect(t, pixel(idle,x,y) == pixel(restored,x,y)) {return}
			}
		}
		testing.expect(t, changed > 100)
	}
}

@(test)
warm_label_and_failed_encode :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	button := view_label(v, "Hop Jump (f)", .Button)
	if !testing.expect(t, button != nil && button.sprite.texture != nil) {return}
	original := v.allocator
	v.allocator = runtime.nil_allocator()
	warm := view_label(v, "Hop Jump (f)", .Button)
	miss := view_label(v, "new", .Button)
	v.allocator = original
	testing.expect(t, warm == button && miss == nil)
	before := v.stats
	for i in 1 ..= 2 {
		width := f64(LW) if i == 1 else 0
		testing.expect(t, !view_encode(v, nil, nil, width, LH))
		testing.expect(t, len(v.quads) == 0 && len(v.draws) == 0)
		testing.expect(t, int(v.stats.frames_rejected-before.frames_rejected) == i)
		testing.expect_value(t, v.stats.frames_encoded, before.frames_encoded)
	}
	_, ok := render(t, &g, LW, LH, 1)
	testing.expect(t, ok && v.stats.labels_made == before.labels_made)
}

@(test)
only_transient_failures_can_defer :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	view_collect(v, {settled = true})
	tmp := context.temp_allocator
	context.temp_allocator = runtime.nil_allocator()
	encoded := encode_unsubmitted(t, &g)
	context.temp_allocator = tmp
	testing.expect(t, !encoded && v.failure == .Allocation && can_defer(v.failure))
	testing.expect(t, len(v.retired) == 0 && !v.pending_retry)
	testing.expect(t, len(v.draws) == 0 && len(v.quads) == 0)
	reject_frame(v, .Permanent)
	testing.expect(t, v.failure == .Allocation)
	testing.expect(t, !view_encode(v, nil, nil, 0, LH) && v.failure == .Permanent && !can_defer(v.failure))
	testing.expect(t, !encode_nil_command(t, &g) && v.failure == .Encode && !can_defer(v.failure))
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	testing.expect(t, v.failure == .None)

	// Two stale labels compete for one pin. The refused owner must survive intact.
	a := view_label(v, "alpha", .Muted)
	b := view_label(v, "beta", .Muted)
	if !testing.expect(t, a != nil && b != nil) {return}
	v.retire_cap = 1
	a.scale, b.scale = {}, {}
	old := b.sprite.texture
	testing.expect(t, view_label(v, "alpha", .Muted) != nil)
	testing.expect(t, view_label(v, "beta", .Muted) == nil && v.failure == .Retained && can_defer(v.failure))
	testing.expect(t, b.sprite.texture == old && old != nil)
	testing.expect(t, view_collect(v, {settled = true}) == 1)
	testing.expect(t, view_label(v, "beta", .Muted) != nil)
	testing.expect(t, view_collect(v, {settled = true}) == 1)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	testing.expect(t, v.failure == .None)
}

@(test)
narrow_prompt_shows_newest_input :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		g: Rig
		if !rig_open(t, &g) {return}
		defer rig_close(t, &g)
		term.session_key(&g.s, "escape", false)
		term.session_key(&g.s, "/", false)
		for _ in 0..<150 {term.session_key(&g.s, "日", false)}
		width :: 420
		before, ok := render(t, &g, width, LH, scale)
		if !ok {return}
		term.session_key(&g.s, "W", false)
		after, drawn := render(t, &g, width, LH, scale)
		if !drawn {return}
		bx, _, _, _ := button_rect(width)
		end := int((bx-8)*scale)
		left, changed := 0, 0
		sigil := view_label(&g.v, "/", .Muted)
		if !testing.expect(t, sigil != nil) {return}
		for d in g.v.draws {
			if d.sprite == &sigil.sprite {left = int((d.baseline.x + sigil.w)*scale)}
		}
		testing.expect(t, left > 0)
		for y in 0..<int(HEADER_H*scale) {
			for x in 0..<after.w {
				if pixel(before,x,y) == pixel(after,x,y) {continue}
				if x >= end || x < left {
					testing.expect(t, false, "prompt damaged the prefix, mode or button")
					return
				}
				if x >= end-int(15*scale) {changed += 1}
			}
		}
		testing.expect(t, changed > 5, "last typed glyph is clipped off-screen")
	}
}
