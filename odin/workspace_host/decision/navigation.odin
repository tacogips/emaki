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
