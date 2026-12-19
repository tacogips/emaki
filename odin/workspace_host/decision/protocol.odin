package emaki_workspace_decision

// The strip can deliver an input reply while a lifecycle callback is still
// on the stack. Authority is spent on entry, the borrow only on unwind.
Authority :: struct {
	key, token, interval, kind: u64,
	blocked: bool,
}

Terminal :: struct {
	key, token, interval, button, kind: u64,
}

Action :: enum {
	tier, window, resize, select, key, close, permit, draw, retire, shutdown,
	imeBegin, imeEnd, bridgeGone, synthetic,
	beginPress, endPress, down, downReply, move, moveReply, up, cancel,
	queueUp, queueLoss, queueUpLoss, drainTerminal, terminalCallback,
	endTerminalScope, unwindCallback,
}

Outcome :: struct {
	using effects: Effects,
	pair, acquired, disposition, controller_up, controller_category: u64,
	terminal_delivery, offer_cleanup: u64,
	limit, pressure, acknowledge, interval_limit, terminal_missing: bool,
}

apply :: proc{apply_short, transition}

blocked :: proc(s: ^State) -> bool {
	return s.authorization.kind != 0 || s.callback_borrow.kind != 0
}

can_release :: proc(s: ^State, p: Pane) -> bool {
	return !p.live && p.permitted && p.bridge_gone && !p.ime_pinned && debt(p) == 0 &&
	       s.authorization.key != p.key && s.callback_borrow.key != p.key
}

classify :: proc(p: Pane, serial, inc, observation: u64) -> u64 {
	if serial == 0 || inc == 0 || observation < 1 || observation > 3 {return 0}
	if (serial == p.x && inc == p.x_inc) || (serial == p.y && inc == p.y_inc) {
		return observation
	}
	return 0
}

@(private)
update_pane :: proc(p: ^Pane, op: Action, n: i128, inc, w: u64, focused: bool, f: ^Outcome) {
	#partial switch op {
	case .retire:
		if n <= 0 || n > i128(max(u64)) {return}
		f.disposition = classify(p^, u64(n), inc, w)
		if f.disposition == 0 {return}
		if p.x == u64(n) {p.x, p.x_inc = 0, 0} else {p.y, p.y_inc = 0, 0}
		p.retired += 1
		f.done, f.acknowledge = 1, f.disposition == 2
	case .permit: if !p.live {p.permitted = true}
	case .imeEnd: p.ime_pinned = false
	case .bridgeGone: if !p.live && !p.ime_pinned && n == 1 {p.bridge_gone = true}
	case .imeBegin: if focused && p.live && !p.bridge_gone && n == 1 {p.ime_pinned = true}
	case .close: p.live, p.tier = false, 0
	case .tier: if p.live && n >= 0 && n <= 2 {p.tier = int(n)}
	case .draw:
		if !p.live || p.tier == 0 || n != 1 || inc == 0 {return}
		if p.issued == max(u64) {f.limit = true; return}
		if debt(p^) == 2 {f.pressure = true; return}
		p.issued += 1
		f.pin = p.issued
		if p.x == 0 {p.x, p.x_inc = f.pin, inc} else {p.y, p.y_inc = f.pin, inc}
	}
}

// Each interval admits one Up per raw button and one loss. Keep raw
// identity until delivery, even for two buttons in the Other category.
@(private)
enqueue :: proc(s: ^State, op: Action, key: u64, button: i128, token: u64) {
	if !s.active {return}
	target := token != 0 && key != 0 && ((key == s.held && token == s.token) ||
	          (key == s.offered && token == s.offer_token))
	count := 0
	won, cancelled, duplicate := false, false, false
	for e in s.queue[:s.count] {
		if e.interval != s.interval {continue}
		s.queue[count] = e
		count += 1
		won = won || (e.key == key && e.token == token && e.kind >= 2)
		cancelled = cancelled || e.kind == 3
		duplicate = duplicate || (e.kind != 3 && i128(e.button) == button)
	}
	s.count = count
	loss := op == .queueLoss || (op == .queueUpLoss && button != 0)
	if target && loss && !won && !cancelled {
		s.queue[s.count] = {key, token, s.interval, 0, 3}
		s.count += 1
	}
	if op != .queueLoss && button >= 0 && button < 64 && !duplicate {
		kind := u64(2) if button == 0 && target && !won else u64(1)
		s.queue[s.count] = {key, token, s.interval, u64(button), kind}
		s.count += 1
	}
}

@(private)
exact :: proc(a: Authority, i, inc, w: u64) -> bool {
	return a.kind != 0 && a.key == i && a.token == inc && a.interval == w
}

@(private)
transition :: proc(s: ^State, op: Action, id: u64, n: i128, incarnation, w: u64) -> (f: Outcome) {
	auth, borrow := s.authorization, s.callback_borrow
	open := !blocked(s)
	held, held_token, offer, offered_token := s.held, s.token, s.offered, s.offer_token
	active, interval := s.active, s.interval
	hit := exact(auth, id, incarnation, w)
	abandon := op == .endTerminalScope && hit && borrow.kind == 0
	action, i, inc := op, id, incarnation
	if abandon {action, f.terminal_missing = .shutdown, true}
	drain := op == .drainTerminal && s.count > 0 && open && offer == 0
	child := false
	e: Terminal
	if drain {
		e = s.queue[0]
		current := active && e.interval == interval
		child = current && e.kind >= 2 && held != 0 && held == e.key && held_token == e.token
		if current && e.kind != 3 && (e.button != 0 || held == 0 || child) {
			f.controller_up = e.button + 1
			f.controller_category = min(f.controller_up, 4)
		}
		if child {
			action = .cancel if e.kind == 3 else .up
			i, inc = e.key, e.token
		}
	}
	j := find(s,i)
	before_focus, was_mounted := focus(s), mounted(s,i)
	match := i != 0 && i == held && inc == held_token
	admit := action == .down && open && active && w != 0 && w == s.press && !s.terminated &&
	         was_mounted && held == 0 && offer == 0 && n == 1 && inc > s.last_token
	if admit || (open && ((action == .key && j >= 0 && i == before_focus) ||
	   (match && (action == .move || action == .up)))) {f.delivered = i}
	if action == .synthetic && active && open && was_mounted && held != i && offer == 0 && n == 1 && w == 3 {f.pair = i}
	late := action == .close || action == .permit || action == .retire || action == .imeEnd || action == .bridgeGone
	if j >= 0 && (!s.stopped || late) {
		if s.panes[j].live {
			if action == .select {s.selected = i}
			if action == .close && s.selected == i {s.selected = 0}
		}
		update_pane(&s.panes[j], action, n, inc, w, open && before_focus == i, &f)
	}
	f.interval_limit = !s.stopped && active && action == .window && n == 0 && interval == max(u64)
	s.stopped = s.stopped || action == .shutdown || f.limit || f.interval_limit
	if action == .window {s.active = n == 1}
	if s.stopped {s.active = false}
	if was_mounted && !mounted(s,i) {f.unmount = i}
	if !was_mounted && mounted(s,i) {f.mount = i}
	if after := focus(s); before_focus != after {f.blur, f.gain = before_focus, after}

	receipt := op == .queueUp || op == .queueUpLoss || op == .queueLoss
	begin := op == .beginPress && active && s.press == 0 && held == 0 && offer == 0 &&
	         s.count == 0 && open && inc > s.last_press
	finish := s.press != 0 && ((op == .endPress && inc == s.press) || (op == .down && j >= 0 && w == s.press))
	if finish || !s.active || op == .resize {
		s.press, s.terminated = 0, false
	} else if begin {
		s.press, s.last_press = inc, inc
	} else if receipt && s.press != 0 && w == s.press && (op != .queueUp || n == 0) {
		s.terminated = true
	}
	if s.stopped {s.count = 0} else if drain {
		copy(s.queue[:s.count-1],s.queue[1:s.count])
		s.count -= 1
	} else if receipt {enqueue(s, op, id, n, incarnation)}
	if op == .window && n == 0 && active && interval < max(u64) {s.interval += 1}

	invalid := !s.active || op == .resize
	revoke := held != 0 && (invalid || !mounted(s,held))
	revoke_offer := offer != 0 && (invalid || !mounted(s,offer) ||
	                (op == .cancel && i == offer && inc == offered_token))
	reply := op == .downReply && hit && auth.kind == 6
	cleanup := op == .downReply && hit && auth.kind == 5
	if cleanup {f.offer_cleanup = i}
	if reply && (n == 1 || n == 2) && !invalid && mounted(s,i) {
		s.held, s.token, f.acquired = i, inc, i
	} else if revoke || (open && match && (action == .up || action == .cancel || (action == .moveReply && n == 3))) {
		s.held, s.token = 0, 0
		if revoke || action == .cancel {f.cancel = held}
	}
	if admit {s.offered, s.offer_token, s.last_token = i, inc, inc} else if reply || revoke_offer {s.offered, s.offer_token = 0, 0}

	live_up := !auth.blocked && active && interval == auth.interval && was_mounted
	exact_up := hit && n == 2 && auth.kind == 2
	nested := borrow.kind == 6 && auth.kind == 7 && n == 4 && exact(borrow,auth.key,auth.token,auth.interval)
	consume := op == .terminalCallback && hit && (borrow.kind == 0 || nested) &&
	           ((n == 4 && (auth.kind == 2 || auth.kind == 3 || auth.kind == 7)) ||
	            (n == 3 && auth.kind == 3) || (exact_up && (auth.blocked || live_up)))
	if consume {f.terminal_delivery = 2 if exact_up && live_up else 3}
	if child {
		s.authorization = {e.key,e.token,e.interval,e.kind,false}
	} else if consume || cleanup || reply || abandon {
		s.authorization = {}
	} else if revoke {
		s.authorization = {held,held_token,interval,7,true}
	} else if admit {
		s.authorization = {id,incarnation,interval,6,false}
	} else if revoke_offer {
		s.authorization.kind, s.authorization.blocked = 5, true
	} else if auth.kind != 0 && (invalid || !mounted(s,auth.key)) {
		s.authorization.blocked = true
	}
	down_scope := borrow.kind == 5 || borrow.kind == 6
	if cleanup || reply || abandon || (consume && borrow.kind == 0) {
		s.callback_borrow = auth
	} else if op == .unwindCallback && exact(borrow,id,incarnation,w) && n == (1 if down_scope else 0) {
		s.callback_borrow = {}
	}
	if j >= 0 && !s.panes[j].freed && can_release(s,s.panes[j]) {
		s.panes[j].freed, f.release = true, i
	}
	return
}
