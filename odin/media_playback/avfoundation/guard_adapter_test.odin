#+build darwin
#+test
package avfoundation

import "base:intrinsics"
import "core:sync"
import "core:testing"
import "core:thread"
import mp ".."

Foreign_Case :: struct {
    st: ^Stream_State,
    token: ^mp.Cancel,
    result: mp.Item,
}

foreign_calls :: proc(data: rawptr) {
    c := cast(^Foreign_Case)data
    c.result = stream_next(c.st, c.token)
    stream_close(c.st)
}

// A Reading phase rejects both close and a queued emit before native access,
// even if the foreign-thread guard is removed. The foreign call uses the
// matching token so the separate token guard cannot mask an owner violation.
@(test)
test_adapter_foreign_and_mismatched :: proc(t: ^testing.T) {
    diag: Observed
    token, err := mp.cancel_new(context.allocator)
    if !testing.expect_value(t, err, mp.Error.None) {return}
    defer mp.cancel_free(token)
    other, err2 := mp.cancel_new(context.allocator)
    if !testing.expect_value(t, err2, mp.Error.None) {return}
    defer mp.cancel_free(other)
    st := Stream_State{owner_tid = int(sync.current_thread_id()), token = token, phase = .Reading, diag = &diag, emit_left = 1}
    item := stream_next(&st, other)
    testing.expect(t, item.kind == .Failure && item.err == .Protocol, "mismatched token rejected")
    c := Foreign_Case{st = &st, token = token}
    th := thread.create_and_start_with_data(&c, foreign_calls)
    if !testing.expect(t, th != nil) {return}
    thread.join(th)
    thread.destroy(th)
    testing.expect(t, c.result.kind == .Failure && c.result.err == .Protocol, "foreign next rejected")
    testing.expect(t, intrinsics.atomic_load(&diag.wrong_thread) == 2, "foreign next and close diagnosed")
    testing.expect(t, intrinsics.atomic_load(&diag.overlap) == 2, "foreign access counted")
    testing.expect(t, st.phase == .Reading, "foreign calls leave reader untouched")
    testing.expect(t, st.failed == .None && st.emit_left == 1, "foreign next leaves queued work untouched")
}

@(test)
test_adapter_signal_release :: proc(t: ^testing.T) {
    diag: Observed
    token, err := mp.cancel_new(context.allocator)
    if !testing.expect_value(t, err, mp.Error.None) {return}
    defer mp.cancel_free(token)
    cell, ok := new_cell(context.allocator, &diag)
    if !testing.expect(t, ok) {return}
    h := mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}
    if !testing.expect_value(t, mp.register_interrupt(token, h), mp.Error.None) {
        cell_unref_owner(cell)
        return
    }
    testing.expect(t, mp.cancel_latch(token))
    testing.expect(t, mp.service_claim(token))
    testing.expect(t, cell_stopped(cell), "signal publishes stop during admitted read")
    testing.expect(t, intrinsics.atomic_load(&diag.handle_drops) == 1 && intrinsics.atomic_load(&cell.refs) == 1, "callback releases its cell reference")
    // Keep the control safe even when a mutant omits the callback unref.
    refs := intrinsics.atomic_load(&cell.refs)
    for _ in 0 ..< refs {cell_unref_owner(cell)}
}

// A synthetic reader has no native pointers, so a broken exclusion may drain
// and release it without entering AVFoundation. The diagnostic detects that
// incorrect teardown while an admitted read is active.
@(test)
test_adapter_active_read_exclusion :: proc(t: ^testing.T) {
    diag: Observed
    st, e1 := new(Stream_State, context.allocator)
    if !testing.expect(t, e1 == nil) {return}
    sh, e2 := new(Shared, context.allocator)
    if !testing.expect(t, e2 == nil) {free(st); return}
    sh.refs = 1
    sh.alloc = context.allocator
    st.alloc = context.allocator
    st.shared = sh
    st.owner_tid = int(sync.current_thread_id())
    st.phase = .Reading
    st.diag = &diag
    stream_close(st)
    closes := intrinsics.atomic_load(&diag.closes)
    testing.expect(t, closes == 0, "active read excludes teardown")
    if closes == 0 {destroy_state(st)}
}
