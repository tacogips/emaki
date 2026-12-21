package emaki_workspace_decision

// One observation of the real process and the owned native window. Nothing
// here is derived from options: the host fills it from AppKit state.
Inert_Sample :: struct {
	accessory, active, running: bool,
	key_window, main_window, visible: bool,
	app_key, listed: bool, // application key window exists; owned window occlusion state reports it on screen
	forbidden: u32, // Gekko forbidden-call counter
}

inert_ok :: proc(s: Inert_Sample) -> bool {
	return s.accessory && !s.active && !s.running && !s.key_window && !s.main_window &&
	       !s.visible && !s.app_key && !s.listed && s.forbidden == 0
}

Inert_Phase :: enum u8 {Init, Service, Draw, Close}
Inert_Phases :: bit_set[Inert_Phase; u8]

// A phase is observed when a sample was taken there and every sample held.
Inert_Log :: struct {
	seen: Inert_Phases,
	violated: bool,
}

inert_record :: proc(l: ^Inert_Log, phase: Inert_Phase, s: Inert_Sample) -> bool {
	l.seen += {phase}
	if !inert_ok(s) {l.violated = true}
	return !l.violated
}

// Coverage is required in addition to the absence of violations.
inert_accepts :: proc(l: Inert_Log, required: Inert_Phases) -> bool {
	return !l.violated && required <= l.seen
}
