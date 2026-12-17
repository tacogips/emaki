#+test
package widgets

import "core:math"
import "core:testing"

@(test)
unsnapped_button_and_clip_neighbors :: proc(t: ^testing.T) {
	for scale in 1..=2 {
		for clipped in 0..=1 {
			s: State
			if !testing.expect_value(t, init(&s, context.allocator), Error.None) { return }
			defer close(&s)
			items := [?]Item{button(7,"x",9)}
			clip := Rect{0,0,64,64}
			lo,hi := f32(4.25),f32(28.25)
			if clipped == 1 {
				clip = {6.125,6.125,17.875,17.875}
				lo,hi = 6.125,17.875
			}
			rows := [?]Row{toolbar({4.25,4.25},clip,items[:])}
			metrics := [?]Metric{{8,16}}
			testing.expect_value(t,stage(&s,{64,64},scale,rows[:],metrics[:]),Error.None)
			_, err := publish(&s)
			testing.expect_value(t,err,Error.None)
			for axis in 0..=1 {
				for boundary in ([2]f32{lo,hi}) {
					neighbors := [?]f32{math.nextafter(boundary,f32(0)),boundary,math.nextafter(boundary,f32(64))}
					for value in neighbors {
						point := [2]f32{12,12}
						point[axis] = value
						inside := value >= lo && value < hi
						_, moved := event(&s,{.Move,point})
						testing.expect(t,moved == .None && (inspect(&s).hot == 7) == inside)
						_, pressed := event(&s,{.Down,point})
						testing.expect(t,pressed == .None && (inspect(&s).capture == 7) == inside)
						out, release := event(&s,{.Up,point})
						testing.expect(t,release == .None && out.activated == inside && inspect(&s).capture == 0)
						_, _ = event(&s,{.Down,{12,12}})
						out, release = event(&s,{.Up,point})
						testing.expect(t,release == .None && out.activated == inside)
					}
				}
				for bad in ([3]f32{0h7fc00000,0h7f800000,0hff800000}) {
					point := [2]f32{12,12}
					point[axis] = bad
					before := inspect(&s)
					_, _ = event(&s,{.Down,point})
					testing.expect(t,inspect(&s) == before)
					_, _ = event(&s,{.Down,{12,12}})
					armed := inspect(&s)
					_, _ = event(&s,{.Move,point})
					testing.expect(t,inspect(&s) == armed)
					out, release := event(&s,{.Up,point})
					testing.expect(t,release == .None && !out.activated && out.effects.count == 1 &&
						out.effects.items[0].kind == .Cancel && inspect(&s).capture == 0 && inspect(&s).armed == 0)
				}
			}
		}
	}
}
