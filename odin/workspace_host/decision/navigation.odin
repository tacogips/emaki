package emaki_workspace_decision

refit_on_layout :: proc(manual, changed_size, dragging: bool) -> bool {
	return !manual && changed_size && !dragging
}

accept_page :: proc(live, activation, same_owner: bool, generation, event_generation, source, event_source: u64, requested, count: u32) -> bool {
	return live && activation && same_owner && generation == event_generation &&
	       source == event_source && requested < count
}

can_close_pair :: proc(subscriptions, submitted, prepared: int) -> bool {
	return subscriptions == 2 && submitted == 0 && prepared == 0
}

// One keyboard step of a focused page reader. Up and PageUp move to the previous page,
// Down and PageDown to the next. Endpoints stay put and an empty source stays at zero.
page_step :: proc(cur, count: u32, next: bool) -> u32 {
	if count == 0 {return 0}
	last := count - 1
	c := min(cur, last)
	if next {return c + 1 if c < last else last}
	return c - 1 if c > 0 else 0
}

// A reader-only Scans pane has no catalog subscription. Close needs no submitted or
// prepared frame.
can_close_scans :: proc(submitted, prepared: int) -> bool {
	return submitted == 0 && prepared == 0
}
