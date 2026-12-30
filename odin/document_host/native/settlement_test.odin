#+build darwin
#+test
package document_host_native

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import rf "../../../vendor/gekko/gputest/frame"
import rl "../../rich_layout"
import rp "../../rich_paint"

// Only event and stale are inputs. The remaining columns are checked after
// calling production code. GPU work is drained before any simulated terminal.
replay_draws :: proc(t: ^testing.T, fixture: ^gt.Fixture, painter: ^rp.Painter, view: rl.View) {
	path := os.get_env("DOCUMENT_DRAW_TRACES", context.temp_allocator)
	if path == "" {
		return
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(data)
	input := string(data)
	tr := new(rf.Frame, context.temp_allocator)
	draw: Draw
	generations, releases, failures, traces, steps: int
	last: u64
	// Discarded uncommitted commands occupy Metal queue slots until
	// autorelease. Bound those slots to a single trace.
	pool := NS.AutoreleasePool.alloc()->init()
	defer {pool->drain()}
	for line in strings.split_lines_iterator(&input) {
		if line == "" {continue}
		f := strings.fields(line, context.temp_allocator)
		if !testing.expect(t, len(f) == 7) {return}
		event, stale := f[0], f[1] == "1"
		seq := draw.sequence
		if stale {seq = last}
		effect := "none"
		status: rp.Error
		switch event {
		case "init":
			drain_trace(t, &draw, tr)
			pool->drain()
			pool = NS.AutoreleasePool.alloc()->init()
			generations, releases, failures = 0, 0, 0
			traces += 1
		case "encode":
			if draw.sequence == 0 {
				if !testing.expect_value(t, rf.begin(tr, fixture, {200, 100}), gt.Status.Ok) {return}
			}
			dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, tr.size, LOGICAL}
			id, e := encode_draw(&draw, painter, dst, view, {0, 0, 0, 1}, 1)
			if e == .None {
				testing.expect(t, id > last)
				generations += 1
				effect = "reserve"
			} else {
				testing.expect(t, e == .Busy && id == 0)
			}
		case "discard":
			status = abandoned(&draw, seq)
			if status == .None {effect = "abort"}
		case "submitted", "pollDone", "pollFailure", "failed", "complete":
			if !stale && seq != 0 && !tr.submitted && (event == "submitted" || event == "pollDone" || event == "pollFailure") {
				if !testing.expect_value(t, rf.finish(tr), gt.Status.Ok) {return}
			}
			if event == "submitted" {
				status = submitted(&draw, seq)
				if status == .None {effect = "submit"}
			} else {
				switch event {
				case "pollDone":
					status = poll_window(&draw, seq, {submitted = 1, finished = 1, completed = 1, settled = true})
				case "pollFailure":
					status = poll_window(&draw, seq, {submitted = 1, finished = 1, failed = 1})
				case "failed", "complete":
					status = settle(&draw, seq, .Failed if event == "failed" else .Completed)
				}
				if status == .None {effect = "release"}
				if status == .Metal {
					failures += 1
					effect = "releaseError"
				}
			}
		case "pending":
			status = settle(&draw, seq, .Unknown)
		case:
			testing.fail_now(t, "unknown draw event")
		}
		if event != "init" {steps += 1}
		if stale {testing.expect_value(t, status, rp.Error.Stale)}
		if effect == "abort" || effect == "release" || effect == "releaseError" {
			releases += 1
			last = seq
			rf.release(tr)
		}
		phase := "idle" if draw.sequence == 0 else ("submitted" if draw.committed else "encoded")
		actual := fmt.tprintf("%s %s %d %d %d", effect, phase, generations, releases, failures)
		expected := strings.join(f[2:], " ", context.temp_allocator)
		if !testing.expectf(t, actual == expected, "draw mismatch trace=%d step=%d event=%s actual=%s expected=%s", traces, steps, event, actual, expected) {
			drain_trace(t, &draw, tr)
			return
		}
	}
	drain_trace(t, &draw, tr)
	fmt.printf("document_host draw replay: traces=%d steps=%d\n", traces, steps)
}

drain_trace :: proc(t: ^testing.T, draw: ^Draw, tr: ^rf.Frame) {
	if draw.sequence == 0 {return}
	if draw.committed {
		testing.expect_value(t, settle(draw, draw.sequence, .Completed), rp.Error.None)
	} else {
		testing.expect_value(t, abandoned(draw, draw.sequence), rp.Error.None)
	}
	rf.release(tr)
}
