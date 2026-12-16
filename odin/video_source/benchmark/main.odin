#+build darwin
package main

import "core:fmt"
import "core:os"
import av "../../media_playback/avfoundation"
import v "../validation"
import gt "../../../vendor/gekko/gputest"

main :: proc() {
	v.check(len(os.args) == 2,"supply an unused absolute .mov path")
	f: gt.Fixture
	v.check(gt.init(&f) == .Ok,"device")
	name, s := gt.device_name(&f)
	v.check(s == .Ok,"device name")
	defer delete(name)
	fmt.println("GPU",name)
	c := v.Clip{path = os.args[1], size = {1280,720}, samples = 35}
	v.write(c)
	for round in 0 ..< 6 {
		for k in 0 ..< 2 {
			mode := av.Output_Mode.Prefer_Native if (round+k)%2 == 1 else av.Output_Mode.Software
			v.run(&f,c,{mode = mode,validate = round == 0,round = round,warmup = 10})
		}
	}
	v.check(gt.destroy(&f) == .Ok,"destroy")
	when v.MEMORY_PROFILE {
		fmt.println("PASS 5 pairs 600 profiled frames")
	} else {
		fmt.println("PASS 5 pairs 600 timed frames")
	}
}
