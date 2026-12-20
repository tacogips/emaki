#+test
package document_host

import "core:testing"
import dv "../document_view"

@(test)
preview_bind_keeps_source_and_selection_ranges :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t,host_init(&h),Error.None)
	defer host_destroy(&h)
	src := dv.Text_Source{text="絵a東京"}
	input := []Preview{{3,4,200,100},{4,10,20,10}}
	testing.expect_value(t,bind_previews(&h,src,input).err,Error.None)
	input[0].from = 1
	for bad in ([]Preview{{1,4,10,10},{0,2,10,10},{4,4,10,10},{0,11,10,10},{3,4,0,10}}) {
		testing.expect_value(t,bind_previews(&h,src,[]Preview{bad}).err,Error.Invalid_Data)
	}
	testing.expect_value(t,bind_previews(&h,{text="a\nb"},[]Preview{{0,3,10,10}}).err,Error.Invalid_Data)
	testing.expect_value(t,bind_previews(&h,src,[]Preview{{0,4,20,10},{3,4,20,10}}).err,Error.Invalid_Data)
	testing.expect_value(t,configure(&h,{width=100,height=150,scale=1,fit=true}),Error.None)
	stops := []Stop{{byte=0,x=0},{byte=10,x=40}}
	testing.expect_value(t,install_rows(&h,[]Row{{start=0,end=10,y=0,h=20,stops=stops}}),Error.None)
	slots,ok := media_slots(&h)
	if !testing.expect(t,ok && len(slots)==2) {return}
	testing.expect(t,slots[0].marker_from==3 && slots[0].marker_to==4 && slots[0].y==20 && slots[0].h==50)
	testing.expect(t,slots[1].marker_from==4 && slots[1].marker_to==10 && slots[1].y==70)
	testing.expect_value(t,bind(&h,src).err,Error.None)
	testing.expect_value(t,len(media_anchors(&h)),0)
}
