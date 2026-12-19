#+test
package diagram

import "core:math"
import "core:testing"

@(test)
camera_input_origins :: proc(t: ^testing.T) {
	// Nodetto stores the opposite of the origin. Anchor world is (24,92).
	origin := [2]f64{-13,29}
	cursor := [2]f64{74,126}
	for z,i in ([]f64{8,0.1,2}) {
		want := [3][2]f64{{14.75,76.25},{-716,-1168},origin}
		next,ok := camera_reanchor_f64(origin,cursor,2,z)
		testing.expect(t,ok)
		testing.expect_value(t,next,want[i])
		back,valid := camera_reanchor_f64(next,cursor,z,2)
		testing.expect(t,valid && back == origin)
	}
	for z in ([]f64{0,-1,math.INF_F64,math.QNAN_F64}) {
		next,ok := camera_reanchor_f64(origin,cursor,2,z)
		testing.expect(t,!ok && next == origin)
	}
	bad,ok := camera_reanchor_f64(origin,{74,1e308},2,0.1)
	testing.expect(t,!ok && bad == origin)
}

@(test)
camera_input_checked :: proc(t: ^testing.T) {
	for c in ([]Diagram_Camera{{-1300,2900,20000},{0,0,0},{7,-111,7777}}) {
		for z in ([]u32{0,500,2500,7777,10000,30000,max(u32)}) {
			for p in ([]Fp_Pt{{7400,12600},{-109,301},{0,0}}) {
				next,ok := camera_zoom_at_checked(c,p,z)
				testing.expect(t,ok && next == camera_zoom_at(c,p,z))
				a,va := camera_screen_to_world_checked(c,p)
				b,vb := camera_screen_to_world_checked(next,p)
				testing.expect(t,va && vb && a == b)
			}
		}
	}
	// Reject overflow of either the old anchor or the new origin atomically.
	c := Diagram_Camera{1,max(i64),10000}
	_,valid := camera_screen_to_world_checked(c,{11,1})
	testing.expect(t,!valid)
	for p in ([]Fp_Pt{{11,1},{11,-1}}) {
		next,ok := camera_zoom_at_checked(c,p,500)
		testing.expect(t,!ok && c == next)
	}
}

@(test)
camera_drag_ticks :: proc(t: ^testing.T) {
	initial := [2]f64{80,100}
	press := [2]f64{90,110}
	for scale in ([]u32{100,10000}) {
		preview,ok := camera_drag_origin(initial,press,{130,140},scale,scale)
		testing.expect(t,ok && preview == [2]f64{120,130})
		end,valid := camera_drag_origin(initial,press,{150,150},scale,scale)
		testing.expect(t,valid && end == [2]f64{140,140})
		home,same := camera_drag_origin(initial,press,press,scale,scale)
		testing.expect(t,same && home == initial)
	}
	bad,ok := camera_drag_origin(initial,press,{120,math.INF_F64},100,100)
	testing.expect(t,!ok && bad == initial)
}

@(test)
rectangle_hits_match_even_odd :: proc(t:^testing.T) {
	for x0 in -2..=2 {
		for y0 in -2..=2 {
			for w in 0..=3 {
				for h in 0..=3 {
					l,r := f64(x0),f64(x0+w)
					a,b := f64(y0),f64(y0+h)
					box := World_Rect{l,a,r,b}
					points := [4][2]f64{{l,a},{r,a},{r,b},{l,b}}
					for i in -1..=2*w+1 {
						for j in -1..=2*h+1 {
							x,y := l+f64(i)/2,a+f64(j)/2
							hit := rect_hit_half_open(box,x,y)
							testing.expect_value(t,hit,point_in_polygon_evenodd(x,y,points[:]))
							if hit {testing.expect(t,rect_contains_point(box,x,y))}
						}
					}
				}
			}
		}
	}
	box := World_Rect{0,0,100,60}
	testing.expect(t,!rect_hit_half_open(box,100,30) && rect_contains_point(box,100,30))
	testing.expect(t,!rect_hit_half_open(box,math.QNAN_F64,0))
}
