#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import ObjC "core:sys/darwin/ObjectiveC"
import v "../validation"
import gt "../../../vendor/gekko/gputest"
import "../../../vendor/gekko/gpu"

class_name :: proc(obj: rawptr) -> string {
	if obj == nil {return ""}
	return string(ObjC.class_getName(ObjC.object_getClass(ObjC.id(obj))))
}

// Inspect only class names via public borrowed handles, never use backend methods.
inspect :: proc(f: ^gt.Fixture, cmd: ^gt.Command) {
	dev := class_name(rawptr(gpu.borrow_device(gt.renderer(f))))
	command := class_name(rawptr(gt.handle(cmd)))
	fmt.printfln("VALIDATION device_class=%s command_class=%s",dev,command)
	v.check(strings.contains(dev,"Debug") && strings.contains(command,"Debug"),"Metal API Validation")
}

clip :: proc(dir, file: string, w, rotation, variant: int) -> v.Clip {
	path := fmt.aprintf("%s/%s.mov",dir,file,allocator = context.temp_allocator)
	c := v.Clip{path = path, size = {w,192}, samples = 4, rotation = rotation, variant = variant}
	v.write(c)
	return c
}

main :: proc() {
	v.check(len(os.args) == 2,"supply a private fixture directory")
	dir := os.args[1]
	f: gt.Fixture
	v.check(gt.init(&f) == .Ok,"device")
	a := clip(dir,"upright",320,0,0)
	b := clip(dir,"alternate",320,0,2)
	pad := clip(dir,"padded",318,0,0)
	opt := v.Options{mode = .Prefer_Native, inspect = inspect, validate = true}
	v.run(&f,a,opt)
	v.run(&f,b,opt)
	v.run(&f,pad,opt)
	opt.resize = {160,96}
	v.run(&f,pad,opt)
	opt.resize = {176,88}
	v.run(&f,a,opt)
	for rotation in ([3]int{90,180,270}) {
		file := fmt.aprintf("rot%d",rotation,allocator = context.temp_allocator)
		c := clip(dir,file,320,rotation,0)
		opt.resize = {}
		v.run(&f,c,opt)
		opt.resize = {176,88}
		v.run(&f,c,opt)
	}
	opt.resize = {}
	opt.mode = .Software
	v.run(&f,a,opt)
	threaded(&f,a,b,true)
	threaded(&f,a,b,false)
	v.check(gt.destroy(&f) == .Ok,"destroy")
	fmt.println("PASS 12 AVC cases 96 readbacks")
}
