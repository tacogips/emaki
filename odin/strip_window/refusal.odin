#+build darwin
package emaki_strip_window

import controls "../controls"
import "core:fmt"
import ctl "../strip_controller"
import retry_gate "../draw_gate"

Refusal_Stage :: enum u8 {None, Draw, Encode, Layout, Frame, Metrics, Chrome, Text_Budget, Block, Register}

Refusal :: struct {
	stage: Refusal_Stage,
	pane: Pane_Id,
	seq: u32,
	count: u64,
	retry_ms: u64,
	text: retry_gate.Text,
}

host_note :: proc(h: ^Host, id: Pane_Id, why: string) {
	if ri := find_rec(h, id); ri >= 0 && h.recs[ri].note.n == 0 {
		retry_gate.text_set(&h.recs[ri].note, why)
	}
}

host_last_refusal :: proc(h: ^Host) -> Refusal {
	return h.refusal
}

// A clock-driven refresh can share a waiting retry. Input still uses host_damage.
host_refresh :: proc(h: ^Host) {
	if !h.gate.refused {host_damage(h)}
}

// lifetime: the returned reason borrows the refusal's fixed buffer.
refusal_text :: proc(r: ^Refusal) -> string {
	return retry_gate.text_of(&r.text)
}

host_refuse_pane :: proc(h: ^Host, id: Pane_Id, now: u64) {
	if ri := find_rec(h, id); ri >= 0 {
		rec := &h.recs[ri]
		record_refusal(h, &rec.gate, now, id, .Layout, retry_gate.text_of(&rec.note))
		rec.drawn = false
		rec.hold = true
	}
}

@(private)
record_refusal :: proc(h: ^Host, retry: ^retry_gate.Gate, now: u64, pane: Pane_Id, stage: Refusal_Stage, why: string) {
	if h.failed {return}
	if h.cnt.refusals == max(u64) {
		host_fail(h)
		return
	}
	h.cnt.refusals += 1
	first := !retry.refused
	retry_gate.refuse(retry, now)
	// lifetime: the gate and reason belong to the host or its pane record.
	r := &h.refusal
	changed := r.pane != pane || r.stage != stage
	changed = retry_gate.text_set(&r.text, why) || changed
	r.stage, r.pane, r.seq, r.count = stage, pane, h.attempt_seq, h.cnt.refusals
	r.retry_ms = retry.at - min(retry.at, now)
	if h.env.refused != nil && (first || changed) {h.env.refused(h.env.user, r)}
}

REFUSAL_COLOR :: [4]f32{0.26, 0.11, 0.14, 1}

@(private)
paint_refusal :: proc(h: ^Host, c: ^Canvas, rec: ^Pane_Rec, mark: List_Mark) -> bool {
	if !canvas_fill(c, c.clip, REFUSAL_COLOR) {return false}
	// lifetime: title borrows the strip controller. The canvas copies the formatted text.
	title, _ := ctl.column_title(&h.ctl, rec.placed.column)
	if title == "" {title = "Pane"}
	buffer: [256]u8
	why := retry_gate.text_of(&rec.note)
	if why == "" {why = "draw refused"}
	line := fmt.bprintf(buffer[:], "%s cannot be drawn: %s", title, why)
	if _, ok := canvas_label(c, line, {c.clip.x, c.clip.y, c.clip.width, controls.SIZES[.Compact].row_h}, {align = .Start, pad = controls.EDGE}, TITLE_SIZE, TITLE_COLOR); !ok {
		slot_rollback(h, c.slot, mark)
		c.failed, c.text_status = false, .Ok
		return canvas_fill(c, c.clip, REFUSAL_COLOR)
	}
	return true
}
