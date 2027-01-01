#+build darwin
package composer_native

import "core:strings"
import composer ".."
import document "../../document"
import stream "../../stream"
import sh "../../stream_history"
import vim "../../vim"
import policy "../../vim_policy"
import "../../key_rules"
import hp "../../hop/session"

@(private)
History_Vim :: struct {
	ctl: vim.Controller,
	doc: document.Document,
	starts: []int,
	query: string, // owned when supplied through history_search
	stale, use_vim_search: bool,
	ex: [policy.MSG_MAX]u8,
	ex_len: int,
}

history_vim_live :: proc(a: ^Adapter) -> bool {
	return a != nil && a.controller != nil && a.history.active &&
	       !composer.controller_marked(a.controller) && !history_hop_active(a) &&
	       stream.stream_count(&a.controller.history) != 0
}

history_search :: proc(a: ^Adapter, query: string) -> int {
	if a == nil || a.controller == nil {return 0}
	owned: string
	if query != "" {
		copied, err := strings.clone(query, a.allocator)
		if err != nil {return 0}
		owned = copied
	}
	h := &a.history_vim
	delete(h.query, a.allocator)
	h.query, h.use_vim_search = owned, false
	repaint(a)
	return sh.count_hits(&a.controller.history, owned)
}

@(private)
history_query :: proc(h: ^History_Vim) -> string {
	if h.use_vim_search {
		if h.ctl.has_search {return string(h.ctl.search[:])}
		return ""
	}
	return h.query
}

@(private)
history_vim_free :: proc(a: ^Adapter) {
	h := &a.history_vim
	if h.ctl.ready {vim.controller_destroy(&h.ctl)}
	if len(h.starts) > 0 {document.document_destroy(&h.doc)}
	delete(h.starts, a.allocator)
	delete(h.query, a.allocator)
	h^ = {}
}

@(private)
history_vim_boundary :: proc(a: ^Adapter) {
	h := &a.history_vim
	if h.ctl.ready {vim.on_document_boundary(&h.ctl)}
	h.ex_len = 0
}

@(private)
history_vim_snapshot :: proc(a: ^Adapter) -> bool {
	h := &a.history_vim
	if h.ctl.ready && len(h.starts) > 0 &&
	   (!h.stale || h.ctl.mode != .Normal || h.ctl.prompt_active || len(h.ctl.pending) != 0) {return true}
	history := &a.controller.history
	count := stream.stream_count(history)
	if count == 0 || count > uint(max(int)) {return false}
	starts, err := make([]int, int(count), a.allocator)
	if err != nil {return false}
	installed := false
	defer if !installed {delete(starts, a.allocator)}
	size := len(starts) - 1
	for i in 0 ..< len(starts) {
		entry, ok := stream.stream_entry_at(history, uint(i))
		if !ok || len(entry.content) > max(int) - size {return false}
		size += len(entry.content)
	}
	bytes, berr := make([]u8, size, a.allocator)
	if berr != nil {return false}
	defer delete(bytes, a.allocator)
	at := 0
	for &start, i in starts {
		if i > 0 {bytes[at] = '\n'; at += 1}
		start = at
		entry, _ := stream.stream_entry_at(history, uint(i))
		at += copy(bytes[at:], entry.content)
	}
	fresh: document.Document
	if document.document_init(&fresh, string(bytes), a.allocator) != .None {return false}
	if !h.ctl.ready && vim.controller_init(&h.ctl, a.allocator) != .None {
		document.document_destroy(&fresh)
		return false
	}
	if len(h.starts) > 0 {document.document_destroy(&h.doc)}
	delete(h.starts, a.allocator)
	h.doc, h.starts, h.stale = fresh, starts, false
	installed = true
	return true
}

@(private)
history_vim_offset :: proc(h: ^History_Vim, pos: sh.Pos) -> uint {
	total := document.document_len(&h.doc)
	if pos.entry >= len(h.starts) {return total}
	entry := max(0, pos.entry)
	start := h.starts[entry]
	end := h.starts[entry + 1] - 1 if entry + 1 < len(h.starts) else int(total)
	return uint(start + clamp(pos.byte, 0, end - start))
}

@(private)
history_vim_pos :: proc(h: ^History_Vim, offset: uint) -> sh.Pos {
	lo, hi := 0, len(h.starts)
	for lo + 1 < hi {
		mid := lo + (hi - lo) / 2
		if uint(h.starts[mid]) <= offset {lo = mid} else {hi = mid}
	}
	return {lo, int(offset) - h.starts[lo]}
}

@(private)
history_vim_status_live :: proc(h: ^History_Vim) -> bool {
	return h.ctl.ready && (h.ctl.prompt_active || h.ctl.has_message || h.ex_len != 0 ||
	       len(h.ctl.pending) != 0 || h.ctl.mode == .Visual || h.ctl.mode == .Visual_Line)
}

// lifetime: caller owns the native event and text buffers for synchronous routing.
history_command_text :: proc(a: ^Adapter, event: rawptr, plain: string, buf: ^[4]u8) -> string {
	if history_hop_active(a) {
		if hp.session_phase(&a.history_hop.session) != .Choosing {return plain}
	} else if !history_vim_live(a) || a.history_vim.ctl.ready && policy.wants_typed_text(vim.snapshot(&a.history_vim.ctl)) {
		return plain
	}
	return key_rules.command_text(event, plain, buf)
}

history_vim_key :: proc(a: ^Adapter, code: u16, chars: string, shift, control, option: bool) -> bool {
	if !history_vim_live(a) {return false}
	key, ctrl, kind := policy.decode_modal({chars = chars, key_code = code, shift = shift, control = control, option = option})
	if kind == .Unmapped {return true}
	h := &a.history_vim
	if kind == .Escape {
		// Labels, stroke and pick take precedence over the modal state.
		if history_escape_overlay(a) {return true}
		if !history_vim_status_live(h) {
			_ = history_escape(a)
			return true
		}
	}
	if key == "i" && !ctrl && h.ctl.mode == .Normal && !h.ctl.prompt_active && len(h.ctl.pending) == 0 {
		history_leave(a)
		return true
	}
	if !history_vim_snapshot(a) {return true}
	pending_last: u8
	if len(h.ctl.pending) != 0 {pending_last = h.ctl.pending[len(h.ctl.pending) - 1]}
	if !policy.read_only_allows({h.ctl.mode, h.ctl.prompt_active, pending_last}, key, ctrl) {return true}
	if !history_ready(a) {return true}
	prompt := strings.trim_space(string(h.ctl.prompt_buf[:]))
	update_query := h.ctl.prompt_active && key == "enter" &&
		(h.ctl.prompt_kind != .Ex || prompt == "noh" || prompt == "nohlsearch")
	sel := document.Selection{history_vim_offset(h, a.history.anchor), history_vim_offset(h, a.history.head)}
	_, effect, err := vim.handle_key(&h.ctl, key, ctrl, &h.doc, sel)
	if err != .None {return true}
	h.ex_len = 0
	if update_query && !h.ctl.prompt_active {h.use_vim_search = true}
	if kind == .Escape {vim.on_document_boundary(&h.ctl)}
	#partial switch effect.kind {
	case .Move:
		next := a.history
		anchor, head := history_vim_pos(h, effect.selection.anchor), history_vim_pos(h, effect.selection.head)
		sh.place(&next, anchor, false)
		sh.place(&next, head, true)
		if history_commit(a, next) {
			a.history_goal = {}
			history_reveal(a, head)
			history_pick_drop(a)
		}
	case .Ex_Command:
		action := policy.classify_ex(effect.name, effect.args, true)
		h.ex_len = len(policy.ex_message(h.ex[:], action, effect.name, effect.args))
	}
	repaint(a)
	return true
}

@(private)
history_vim_blur :: proc(a: ^Adapter) {
	if a.history_vim.ctl.ready {vim.blur(&a.history_vim.ctl)}
}
