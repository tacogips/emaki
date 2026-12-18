package document_host

// Read-only Vim reducer. It owns only the transient command prefix. It never touches text.

COUNT_MAX :: 10000

Vim_Phase :: enum u8 {
	Idle,
	Pending_G, // saw g in Normal
	Reject_Motion, // after d, c or y
	Reject_G,
	Reject_Argument,
}

Vim_State :: struct {
	phase:  Vim_Phase,
	count:  u32, // Normal-mode count, zero when absent
	digits: bool, // a nonzero digit was swallowed in Reject_Motion
}

Motion :: enum u8 {
	None,
	Left,
	Right,
	Down,
	Up,
	Line_Start,
	Line_End,
	Word_Forward,
	Word_Back,
	Word_End,
	Doc_Start,
	Doc_End,
	Toggle_Visual,
}

Vim_Action :: enum u8 {
	Consumed, // swallowed, no effect
	Denied, // an edit was recognised and rejected
	Move, // perform motion `motion` count times
}

Vim_Step :: struct {
	state:  Vim_State,
	action: Vim_Action,
	motion: Motion,
	count:  u32, // at least 1 for Move
}

@(private)
is_edit_key :: proc(r: rune) -> bool {
	switch r {
	case 'i', 'I', 'a', 'A', 'o', 'O', 'r', 'R', 's', 'S', 'x', 'X', 'p', 'P', 'u', 'U', 'D', 'C', 'J', ':', '~':
		return true
	}
	return false
}

// vim_step reduces one unmodified printable key. ctrl_r is Redo and is always denied.
vim_step :: proc(st: Vim_State, key: rune, ctrl: bool) -> Vim_Step {
	if ctrl {
		return Vim_Step{state = {}, action = .Denied if key == 'r' else .Consumed}
	}
	switch st.phase {
	case .Reject_G, .Reject_Argument:
		return Vim_Step{state = {}, action = .Denied}
	case .Reject_Motion:
		switch key {
		case '1' ..= '9':
			return Vim_Step{state = {phase = .Reject_Motion, digits = true}, action = .Denied}
		case '0':
			if st.digits {
				return Vim_Step{state = st, action = .Denied}
			}
			return Vim_Step{state = {}, action = .Denied}
		case 'g':
			return Vim_Step{state = {phase = .Reject_G}, action = .Denied}
		case 'f', 'F', 't', 'T', 'i', 'a':
			return Vim_Step{state = {phase = .Reject_Argument}, action = .Denied}
		}
		return Vim_Step{state = {}, action = .Denied}
	case .Pending_G:
		if key == 'g' {
			return Vim_Step{state = {}, action = .Move, motion = .Doc_Start, count = 1}
		}
		return Vim_Step{state = {}, action = .Consumed}
	case .Idle:
	}
	count := max(st.count, 1)
	move :: proc(m: Motion, count: u32) -> Vim_Step {
		return Vim_Step{state = {}, action = .Move, motion = m, count = count}
	}
	switch key {
	case '1' ..= '9':
		return Vim_Step{state = {count = min(st.count * 10 + u32(key - '0'), COUNT_MAX)}, action = .Consumed}
	case '0':
		if st.count > 0 {
			return Vim_Step{state = {count = min(st.count * 10, COUNT_MAX)}, action = .Consumed}
		}
		return move(.Line_Start, 1)
	case 'd', 'c', 'y':
		return Vim_Step{state = {phase = .Reject_Motion}, action = .Denied}
	case 'g':
		return Vim_Step{state = {phase = .Pending_G, count = st.count}, action = .Consumed}
	case 'h':
		return move(.Left, count)
	case 'l':
		return move(.Right, count)
	case 'j':
		return move(.Down, count)
	case 'k':
		return move(.Up, count)
	case '$':
		return move(.Line_End, 1)
	case 'w':
		return move(.Word_Forward, count)
	case 'b':
		return move(.Word_Back, count)
	case 'e':
		return move(.Word_End, count)
	case 'G':
		return move(.Doc_End, 1)
	case 'v':
		return move(.Toggle_Visual, 1)
	}
	if is_edit_key(key) {
		return Vim_Step{state = {}, action = .Denied}
	}
	return Vim_Step{state = {}, action = .Consumed}
}
