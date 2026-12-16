#+test
package avfoundation

import "core:testing"
import mp ".."

@(test)
final_sample_uses_only_video_timing :: proc(t: ^testing.T) {
	pts := Rat{3,5}
	track := Rat{4,5}
	end, err := sample_end(pts, {}, track, 10)
	testing.expect_value(t, err, mp.Error.None)
	testing.expect_value(t, end, track)
	s := sel_init(10,0)
	for i in 0 ..< 4 {
		_, _, e := sel_push(&s, {i128(i),5})
		testing.expect_value(t,e,mp.Error.None)
	}
	first, count, e := sel_finish(&s,end)
	testing.expect(t,e == .None && first == 6 && count == 2)
	// Prefer an explicit duration, including when shorter than the track.
	short, se := sample_end(pts,{1,20},track,10)
	testing.expect(t,se == .None && short == Rat{13,20})
	for invalid in ([3]Rat{{},pts,{1,2}}) {
		tick, te := sample_end(pts,{},invalid,10)
		testing.expect(t,te == .None && tick == Rat{7,10})
	}
}
