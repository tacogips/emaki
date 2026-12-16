package decisions

Region_Effect :: struct { phase: Phase, bound, cancel: bool }

// An invisible or failed draw leaves the imported ticket ready for cleanup.
region_effect :: proc(phase: Phase, ok, encoded: bool) -> Region_Effect {
	if phase != .Ready {return {phase = phase}}
	if ok && encoded {return {phase = .Bound, bound = true}}
	return {phase = .Ready, cancel = true}
}
