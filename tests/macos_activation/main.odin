#+build darwin
package main

// The foreground helper only yields its own activation to the harness's
// unreaped child. Never simulate input, request focus again or change
// another application's activation policy. The child's own observations
// determine success, including any later loss of key-window status.

import "base:intrinsics"
import "core:os"
import "core:strconv"
import "core:sys/posix"
import "core:time"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"

main :: proc() {
	posix.alarm(8)
	if len(os.args) != 2 {os.exit(2)}
	pid, ok := strconv.parse_int(os.args[1])
	if !ok || pid <= 1 || pid > int(max(i32)) {os.exit(2)}
	NS.scoped_autoreleasepool()
	app := AK.Application.sharedApplication()
	app->finishLaunching()
	me := AK.RunningApplication.currentApplication()
	start := time.tick_now()
	Id :: ^NS.Object
	loop := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSRunLoop")), "currentRunLoop")
	for time.tick_since(start) < 5*time.Second {
		target := AK.RunningApplication.runningApplicationWithProcessIdentifier(posix.pid_t(pid))
		if target != nil && target->activationPolicy() == .Regular && me->isActive() {
			app->yieldActivationToApplication(target)
			if target->activateFromApplication(me, {}) {return}
			os.exit(3)
		}
		date := intrinsics.objc_send(Id, Id(intrinsics.objc_find_class("NSDate")), "dateWithTimeIntervalSinceNow:", f64(0.02))
		intrinsics.objc_send(nil, loop, "runUntilDate:", date)
	}
	return
}
