#+build darwin
package recovery_host

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import "../recovery"
import "../../vendor/gekko/dialogs"
import "../../vendor/gekko/window"

Question :: enum u8 {Changed_File, Untitled, Not_Kept}
Answer :: enum u8 {Later, Restore, Discard, Try_Again, Close_Anyway, Keep_Editing}
Facts :: struct {
	saved_at: i64,
	count, damaged: int,
	file_changed: bool,
	reason: recovery.Error,
}
Ask :: proc(user: rawptr, question: Question, facts: Facts) -> Answer
Config :: struct {
	base, below: string, // borrowed by guard_open and copied into the keeper
	ask: Ask,
	user: rawptr, // lifetime: borrowed until guard_close returns
}

Guard :: struct {
	keeper: recovery.Keeper,
	timer: window.Service_Timer,
	configured, asking, ended, timer_failed: bool,
	prompt: Ask,
	prompt_user: rawptr, // lifetime: belongs to the caller until guard_close returns
	step: Step,
	step_user: rawptr, // lifetime: belongs to the host until its timer is released
	origin: time.Tick,
	message, previous_message: string, // static texts
	last_reason: recovery.Error,
	status: [160]u8,
}
Step :: proc(user: rawptr, now_ns: i64)

user_config :: proc(buf: []u8) -> (Config, bool) {
	suffix :: "/Library/Application Support"
	if len(buf) <= len(suffix) do return {}, false
	home := os.get_env(buf[:len(buf) - len(suffix)], "HOME")
	if home == "" do return {below = "Emaki/recovery"}, false
	n := len(home)
	copy(buf[n:], suffix)
	return {base = string(buf[:n + len(suffix)]), below = "Emaki/recovery"}, true
}

guard_open :: proc(g: ^Guard, config: Config, allocator := context.allocator) {
	if config.below == "" do return
	g.configured = true
	g.last_reason = .None
	g.prompt, g.prompt_user = config.ask, config.user
	g.origin = time.tick_now()
	_ = recovery.keeper_open(&g.keeper, config.base, config.below, allocator)
}

guard_on :: proc(g: ^Guard) -> bool {
	return g.configured
}

@(private)
guard_tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	g := (^Guard)(user)
	if !g.asking && !g.ended do g.step(g.step_user, i64(time.tick_since(g.origin)))
}

guard_start :: proc(g: ^Guard, step: Step, user: rawptr) -> bool {
	if !guard_on(g) do return true
	g.step, g.step_user = step, user
	// lifetime: the host pins g until both invalidation and release succeed.
	err := window.timer_start(&g.timer, f64(recovery.TICK_NS) / 1e9, guard_tick, g, true)
	g.timer_failed = err != .None
	return !g.timer_failed
}

guard_stop :: proc(g: ^Guard) {
	if !guard_held(g) do return
	window.timer_invalidate(&g.timer)
	_ = window.timer_release(&g.timer)
}

guard_held :: proc(g: ^Guard) -> bool {
	return g.timer != {}
}

guard_close :: proc(g: ^Guard) -> bool {
	guard_stop(g)
	if guard_held(g) do return false
	recovery.keeper_close(&g.keeper)
	g^ = {}
	return true
}

@(private)
choose :: proc(g: ^Guard, q: Question, f: Facts) -> (Answer, bool) {
	if g.asking do return .Later, false
	g.asking = true
	defer { g.asking = false }
	if g.prompt != nil do return g.prompt(g.prompt_user, q, f), true
	buffer: [320]u8
	title, detail := words(q, f, buffer[:])
	offer_labels := [?]string{"Restore", "Discard", "Later"}
	close_labels := [?]string{"Try Again", "Close Anyway", "Keep Editing"}
	labels := close_labels[:] if q == .Not_Kept else offer_labels[:]
	index, result := dialogs.choose(title, detail, labels)
	if result == .Cancelled do return (.Keep_Editing if q == .Not_Kept else .Later), true
	if result != .Accepted do return .Later, false
	if q == .Not_Kept do return (.Try_Again if index == 0 else .Close_Anyway), true
	return (.Restore if index == 0 else .Discard), true
}

ask :: proc(g: ^Guard, q: Question, f: Facts) -> Answer {
	answer, _ := choose(g, q, f)
	return answer
}

@(private)
report :: proc(err: recovery.Error) {
	fmt.eprintfln("%s: %s", NOT_KEPT, recovery.error_text(err))
}

may_close :: proc(g: ^Guard) -> bool {
	if !guard_on(g) do return true
	if g.asking do return false
	for {
		err := recovery.flush(&g.keeper, 2_000_000_000)
		if err == .None do return true
		answer, available := choose(g, .Not_Kept, {reason = err})
		if !available {
			report(err)
			return true
		}
		if answer == .Try_Again do continue
		return answer == .Close_Anyway
	}
}

end :: proc(g: ^Guard) {
	if !guard_on(g) || g.ended do return
	err := recovery.flush(&g.keeper, 5_000_000_000)
	recovery.seal(&g.keeper)
	if err != .None {
		report(err)
		return
	}
	g.ended = true
}

note :: proc(g: ^Guard) -> (string, bool) {
	if !guard_on(g) do return "", false
	err := recovery.Error.None
	if g.timer_failed do err = .Io
	for i in 1..=recovery.OWNERS_MAX {
		status, reason := recovery.owner_status(&g.keeper, recovery.Owner_Id(i))
		if status == .Failed {
			err = reason
			break
		}
	}
	changed := g.last_reason != err || g.message != g.previous_message
	g.last_reason, g.previous_message = err, g.message
	if err == .None do return g.message, changed
	return fmt.bprintf(g.status[:], "%s: %s", NOT_KEPT, recovery.error_text(err)), changed
}

text_snapshot :: proc(text, marked: string, from, to: int, generation: u64, allocator: runtime.Allocator) -> (recovery.Snapshot, bool) {
	committed, text_err := strings.clone(text, allocator)
	if text_err != nil do return {}, false
	mark, mark_err := strings.clone(marked, allocator)
	if mark_err != nil {
		delete(committed, allocator)
		return {}, false
	}
	return {generation = generation, committed = committed, marked = mark, mark_from = from, mark_to = to}, true
}

key_for_path :: proc(kind, path: string) -> (recovery.Key, bool) {
	if path == "" do return {kind, recovery.document_random(), true}, true
	document, ok := recovery.document_of_path(path)
	return {kind, document, false}, ok
}

// A keyed choice returns ownership of the selected record to the host on Restore.
pick :: proc(g: ^Guard, kind: string, key: Maybe(recovery.Digest), current: string, unchanged: bool,
             allocator := context.allocator, file_bytes: Maybe(string) = nil) -> (recovery.Record, bool) {
	_, named := key.?
	limit := recovery.RECORDS_MAX if !named else 1
	found, err := recovery.offer(&g.keeper, kind, key, limit, allocator)
	if err != .None {
		if err == .Corrupt do g.message = DAMAGED
		return {}, false
	}
	defer recovery.found_destroy(&found)
	if found.damaged > 0 do g.message = DAMAGED
	if len(found.records) == 0 do return {}, false
	r := &found.records[0]
	if r.marked == "" && r.mark_from == r.mark_to && r.committed == current {
		_ = recovery.drop_record(&g.keeper, r)
		return {}, false
	}
	if !unchanged {
		g.message = DEFERRED
		return {}, false
	}
	base, has_base := file_bytes.?
	if !has_base {base = current}
	q := Question.Changed_File if named else Question.Untitled
	answer := ask(g, q, {saved_at = r.saved_at, count = found.total, damaged = found.damaged,
		file_changed = named && r.base != recovery.digest(base)})
	#partial switch answer {
	case .Restore:
		result := r^
		r^ = {}
		return result, true
	case .Discard:
		for &row in found.records do _ = recovery.drop_record(&g.keeper, &row)
	case:
	}
	return {}, false
}
