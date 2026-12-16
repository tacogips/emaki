package video_pass_decisions

// Publication is separate from resource retirement. Both entries are checked,
// including the unused suffix; an issued entry must have retired successfully
// and still represent the current display. The caller supplies fresh authority
// observations, never a receipt reconstructed from an element ID.
Publication_Entry :: struct {
	issued, retired, publishable, current: bool,
}

Publication_State :: struct {
	encoded, terminal_success, painter_retired, debt_free: bool,
	authority_current: bool,
	damage_generation, current_damage_generation: u64,
	entries: [2]Publication_Entry,
}

publication_allowed :: proc(s: Publication_State) -> bool {
	if !s.encoded || !s.terminal_success || !s.painter_retired || !s.debt_free ||
	   !s.authority_current || s.damage_generation != s.current_damage_generation {
		return false
	}
	for entry in s.entries {
		if entry.issued && (!entry.retired || !entry.publishable || !entry.current) {
			return false
		}
	}
	return true
}
