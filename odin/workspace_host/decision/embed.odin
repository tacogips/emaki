package emaki_workspace_decision

// A release outside the pressed button is encoded as zero.
turn_embed :: proc(index, count: u32, down, up: int) -> u32 {
	if down != up || index >= count {return index}
	if up == 1 && index+1 < count {return index+1}
	if up == -1 && index > 0 {return index-1}
	return index
}
