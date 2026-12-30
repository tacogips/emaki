#+build darwin
package composer_native

import "core:strings"
import sh "../../stream_history"
import stream "../../stream"
import vim "../../vim"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"

@(private)
HISTORY_SEARCH_COLOR :: [4]f32{1, 214.0/255, 64.0/255, 128.0/255}

@(private)
history_paint_search :: proc(p: ^History_Under, r: Row_View, clip: gm.Rect) -> bool {
	a := p.a
	query := history_query(&a.history_vim)
	if query == "" {return true}
	content, ok := entry_content(a, r.entry)
	if !ok {return false}
	from := history_row_start(r.line, r.row)
	to := r.line.end if r.last else r.line.start + history_source_end(r.line, r.row)
	clear(&p.hits)
	if !sh.hits_in(content, r.line.start, from, to, query, &p.hits) {return false}
	for hit in p.hits {
		if !history_boxes(a, r, {r.entry, hit[0]}, {r.entry, hit[1]}, &p.boxes) {return false}
		for box in p.boxes {
			rect := gm.Rect{p.pane.x + PANE_PAD + box[0], p.pane.y + r.y, box[1] - box[0], r.height}
			if !p.sink.fill(p.sink.user, rect, clip, HISTORY_SEARCH_COLOR) {return false}
		}
	}
	return true
}

@(private)
History_Replies :: struct {
	// lifetime: the adapter and sink are borrowed during the synchronous row visit.
	a: ^Adapter,
	sink: Paint_Sink,
	pane: Pane,
}

@(private)
history_paint_replies :: proc(a: ^Adapter, sink: Paint_Sink, pane: Pane) -> bool {
	p := History_Replies{a, sink, pane}
	return history_visit(a, &p, history_reply_row)
}

@(private)
history_reply_row :: proc(user: rawptr, r: Row_View) -> bool {
	p := (^History_Replies)(user)
	if !r.last {return true}
	entry, ok := stream.stream_entry_at(&p.a.controller.history, uint(r.entry))
	if !ok || !entry.streaming || r.line.end != len(entry.content) {return true}
	metrics, err := text.font_measure(&p.a.history_layout.font, "●")
	if err != .None {return false}
	clip := history_row_clip(p.pane, r)
	return p.sink.text(p.sink.user, "●", p.pane.x + p.pane.w - 4 - metrics.advance,
	                   p.pane.y + r.y, r.height, p.a.history_layout.font_size, clip, HISTORY_FOREGROUND)
}

@(private)
history_paint_vim :: proc(a: ^Adapter, sink: Paint_Sink, pane: Pane) -> bool {
	h := &a.history_vim
	if !history_vim_live(a) || !history_vim_status_live(h) {return true}
	snap := vim.snapshot(&h.ctl)
	label := snap.label
	if snap.has_prompt {
		prefix: string
		switch snap.prompt_kind {
		case .Ex: prefix = ":"
		case .Search_Forward: prefix = "/"
		case .Search_Backward: prefix = "?"
		}
		prompt, err := strings.concatenate({prefix, snap.prompt_text}, a.allocator)
		if err != nil {return false}
		defer delete(prompt, a.allocator)
		return history_status_row(a, sink, pane, prompt)
	}
	switch {
	case h.ex_len != 0: label = string(h.ex[:h.ex_len])
	case snap.has_message: label = snap.message
	case snap.pending != "": label = snap.pending
	}
	return history_status_row(a, sink, pane, label)
}

@(private)
history_status_row :: proc(a: ^Adapter, sink: Paint_Sink, pane: Pane, label: string) -> bool {
	height := min(pane.h, a.history_layout.row)
	row := gm.Rect{pane.x, pane.y + pane.h - height, pane.w, height}
	return sink.fill(sink.user, row, row, HISTORY_BACKGROUND_RGBA) &&
	       sink.text(sink.user, label, row.x + PANE_PAD, row.y, row.height, a.history_layout.font_size, row, HISTORY_FOREGROUND)
}
