#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import ObjC "core:sys/darwin/ObjectiveC"
import gt "../../../../vendor/gekko/gputest"
import gpu "../../../../vendor/gekko/gpu"

quadrants := [4][3]u8{{230,30,30},{30,200,30},{30,30,230},{230,230,30}}

check :: proc(ok: bool, message: string) {
	if !ok {
		fmt.eprintfln("FAIL consumer %s", message)
		os.exit(1)
	}
}

class_name :: proc(obj: rawptr) -> string {
	if obj == nil {return ""}
	return string(ObjC.class_getName(ObjC.object_getClass(ObjC.id(obj))))
}

main :: proc() {
	// Back temporary storage with ordinary allocations in this diagnostic
	// executable so an arena reset cannot hide a forgotten release.
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)
	{
		context.allocator = mem.tracking_allocator(&heap)
		context.temp_allocator = mem.tracking_allocator(&temp)
		probe := new(u8, context.temp_allocator)
		check(probe != nil && temp.current_memory_allocated == 1, "temporary tracker inactive")
		free(probe, context.temp_allocator)
		run_consumer()
	}
	check(heap.total_allocation_count > 0, "heap tracker inactive")
	for tracker in ([2]^mem.Tracking_Allocator{&heap, &temp}) {
		check(len(tracker.bad_free_array) == 0 && len(tracker.allocation_map) == 0 &&
		      tracker.current_memory_allocated == 0, "outstanding allocation or invalid free")
	}
	fmt.println("PASS allocators heap=1 temp=1 live=0 bad_frees=0")
}

run_consumer :: proc() {
	check(len(os.args) == 2, "movie path required")
	f: gt.Fixture
	check(gt.init(&f) == .Ok, "fixture init")
	color: gt.Color
	check(gt.make_color(&f,&color,{2,2},.Shared) == .Ok, "validation color")
	cmd: gt.Command
	check(gt.begin(&f,&cmd,&color,{2,2}) == .Ok, "validation command")
	device := class_name(rawptr(gpu.borrow_device(gt.renderer(&f))))
	command := class_name(rawptr(gt.handle(&cmd)))
	check(strings.contains(device,"Debug") && strings.contains(command,"Debug"), "validation classes")
	fmt.printfln("VALIDATION device_class=%s command_class=%s",device,command)
	check(gt.discard(&cmd) == .Ok && gt.release_color(&color) == .Ok, "validation cleanup")
	moving_regions(&f,os.args[1])
	check(gt.destroy(&f) == .Ok, "fixture destroy")
}
