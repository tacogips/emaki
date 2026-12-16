#+build darwin
#+test
package stream_composer

import "base:runtime"
import "core:testing"

Release_Probe :: struct {
 backing: runtime.Allocator,
 composer: ^Composer,
 owner: rawptr,
 observed: bool,
 read_error, destroy_error: Error,
}

release_probe_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 p := (^Release_Probe)(data)
 result, err := p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
 if mode == .Free && old == p.owner {
  p.observed = true
  _, p.read_error = draft(p.composer)
  p.destroy_error = destroy(p.composer)
 }
 return result, err
}

@(test)
final_release_reentry_is_guarded_after_owner_is_freed :: proc(t: ^testing.T) {
 c: Composer
 p := Release_Probe{backing=context.allocator, composer=&c}
 a := runtime.Allocator{procedure=release_probe_allocator, data=&p}
 err := init(&c, {mode=.Code}, a, context.allocator)
 testing.expect_value(t, err, Error.None)
 if err != .None {return}
 p.owner = c.state
 testing.expect_value(t, destroy(&c), Error.None)
 testing.expect(t, p.observed)
 testing.expect_value(t, p.read_error, Error.Busy)
 testing.expect_value(t, p.destroy_error, Error.Busy)
 _, closed := draft(&c)
 testing.expect_value(t, closed, Error.Closed)
}
