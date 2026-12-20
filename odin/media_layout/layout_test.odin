#+test
package media_layout

import "core:testing"

@(test)
letterbox :: proc(t:^testing.T) {
	r,ok:=contain({10,40,640,400},1280,720)
	testing.expect(t,ok && r==Rect{10,60,640,360})
	p,fit:=contain({0,0,600,300},1,1)
	testing.expect(t,fit && p==Rect{150,0,300,300})
	_,invalid:=contain({0,0,600,300},0,1)
	testing.expect(t,!invalid)
}
