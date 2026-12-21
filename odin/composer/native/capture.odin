#+build darwin
package composer_native

import win "../../../vendor/gekko/window"

// Stage only after the draw callback has ended its encoders and stored the
// complete window attachment. The caller polls the returned ID on the main thread.
stage_frame_capture :: proc(a: ^Adapter) -> (win.Capture_Info, win.Capture_Status) {
 if a == nil {return {}, .Disabled}
 return win.stage_frame_capture(a.window)
}

poll_frame_capture :: proc(a: ^Adapter, id: win.Capture_ID) -> win.Capture_Status {
 if a == nil {return .Stale}
 return win.poll_frame_capture(a.window, id)
}

take_frame_capture :: proc(a: ^Adapter, id: win.Capture_ID, allocator := context.allocator) -> (win.Capture_Image, win.Capture_Status) {
 if a == nil {return {}, .Stale}
 return win.take_frame_capture(a.window, id, allocator)
}

release_frame_capture :: proc(a: ^Adapter, id: win.Capture_ID) -> win.Capture_Status {
 if a == nil {return .Stale}
 return win.release_frame_capture(a.window, id)
}
