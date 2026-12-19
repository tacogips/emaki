#+test
package emaki_workspace_decision

// Compact hand-authored sequences model an immediate accepting child,
// a host granting destruction on close, and a successful GPU completion.
// The ITF runner supplies each of those events independently.
Input :: struct {
	op: Action,
	id: u64,
	arg: int,
}

fixture_step :: proc(s: ^State, input: Input) -> Effects {
	id, n := input.id, i128(input.arg)
	#partial switch input.op {
	case .down:
		press, token := s.last_press+1, s.last_token+1
		_ = apply(s,.beginPress,0,0,press,0)
		f := apply(s,.down,id,1,token,press)
		if f.delivered != 0 {
			_ = apply(s,.downReply,id,2,token,s.interval)
			_ = apply(s,.unwindCallback,id,1,token,s.interval)
		} else {
			_ = apply(s,.endPress,0,0,press,0)
		}
		return f.effects
	case .draw: return apply(s,.draw,id,n,pane_of(s,id).issued+1,0).effects
	case .retire: return apply(s,.retire,id,n,u64(n),2).effects
	}
	f := apply(s,input.op,id,n,s.token,0)
	if a := s.authorization; a.kind == 7 {
		_ = apply(s,.terminalCallback,a.key,4,a.token,a.interval)
		_ = apply(s,.unwindCallback,a.key,0,a.token,a.interval)
	}
	if input.op == .close {
		_ = apply(s,.bridgeGone,id,1,0,0)
		f.release = apply(s,.permit,id,0,0,0).release
	}
	return f.effects
}
