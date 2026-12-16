#+test
package editor_video_decisions

import "core:testing"
import "core:math"

@(test)
pixel_centers_preserve_scale_and_fractional_origins :: proc(t: ^testing.T) {
	r,s := project_axis(-1.25,4.25,5,2,7,10)
	testing.expect_value(t,s,Axis_Status.Visible)
	testing.expect_value(t,r,Region_Axis{-3,11,2,5})
	_,s = project_axis(0.01,0.49,1,0,1,1)
	testing.expect_value(t,s,Axis_Status.Empty)
	_,s = project_axis(1,2,1,0,1,1)
	testing.expect_value(t,s,Axis_Status.Empty)
}

@(test)
reject_bad_extents_before_integer_conversion :: proc(t: ^testing.T) {
	for x in ([4]f64{math.nan_f64(),math.inf_f64(1),-1,0}) {
		_,s := project_axis(0,1,x,0,1,1)
		testing.expect_value(t,s,Axis_Status.Invalid)
	}
	for x in ([3]f64{math.nan_f64(),math.inf_f64(1),1e308}) {
		_,s := project_axis(0,x,1,0,1,1)
		testing.expect_value(t,s,Axis_Status.Invalid)
	}
	_,s := region_axis(min(i64),max(i64),0,1,1)
	testing.expect_value(t,s,Axis_Status.Invalid)
}
