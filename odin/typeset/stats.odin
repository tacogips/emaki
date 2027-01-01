package typeset

import "core:sync"

// Process-wide accounting for resource balance and render progress. Every
// counter is monotonic. Acquired minus released is zero when nothing is outstanding.
Stats :: struct {
	launches:        u64, // children started
	launch_fails:    u64, // launches refused or injected to fail
	reaped:          u64, // children waited for, exactly once each
	lost:            u64, // waits the owning flight could not confirm
	remembered:      u64, // requests refused by the stop history
	killed:          u64, // children killed on timeout, abort or cancellation
	fds_opened:      u64,
	fds_closed:      u64,
	dirs_made:       u64,
	dirs_removed:    u64,
	published:       u64, // flights that published pages
	injected:        u64, // controlled test faults applied
	pages_validated: u64, // completed page validation calls, including failures
	images_decoded:  u64, // completed decode_image calls, including failures
}

@(private)
g_stats: Stats

stats_snapshot :: proc() -> Stats {
	return Stats {
		launches = sync.atomic_load(&g_stats.launches),
		launch_fails = sync.atomic_load(&g_stats.launch_fails),
		reaped = sync.atomic_load(&g_stats.reaped),
		killed = sync.atomic_load(&g_stats.killed),
		lost = sync.atomic_load(&g_stats.lost),
		remembered = sync.atomic_load(&g_stats.remembered),
		fds_opened = sync.atomic_load(&g_stats.fds_opened),
		fds_closed = sync.atomic_load(&g_stats.fds_closed),
		dirs_made = sync.atomic_load(&g_stats.dirs_made),
		dirs_removed = sync.atomic_load(&g_stats.dirs_removed),
		published = sync.atomic_load(&g_stats.published),
		injected = sync.atomic_load(&g_stats.injected),
		pages_validated = sync.atomic_load(&g_stats.pages_validated),
		images_decoded = sync.atomic_load(&g_stats.images_decoded),
	}
}

// Whether every child, descriptor and scratch directory has been released.
stats_balanced :: proc(s: Stats) -> bool {
	return s.launches == s.reaped && s.fds_opened == s.fds_closed && s.dirs_made == s.dirs_removed
}

@(private)
bump :: proc(p: ^u64) {
	sync.atomic_add(p, 1)
}
