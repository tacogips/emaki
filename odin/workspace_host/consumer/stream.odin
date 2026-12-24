#+build darwin
package main

// The consumer's reply source for the Stream pane. It stands where a live
// provider would: after a submission it waits, then appends an echo through the
// three public stream calls, so nothing leaves the process.

import "base:runtime"
import "core:strings"
import host "emaki:workspace_host"

ECHO_DELAY_MS :: u64(300)

Echo_Job :: struct {
	key, id: u64,
	text:    string, // owned
	due:     u64, // zero until the first service call
	sent:    int, // appends applied: the prefix, then the text
}

Echo :: struct {
	ws:        ^host.Workspace,
	jobs:      [dynamic]Echo_Job,
	allocator: runtime.Allocator,
}

echo_init :: proc(e: ^Echo, ws: ^host.Workspace, allocator := context.allocator) {
	e^ = {ws = ws, jobs = make([dynamic]Echo_Job, allocator), allocator = allocator}
}

// Frees the jobs that never ran.
echo_destroy :: proc(e: ^Echo) {
	for job in e.jobs {delete(job.text, e.allocator)}
	delete(e.jobs)
	e^ = {}
}

echo_submitted :: proc(user: rawptr, index: int, key, id: u64, text: string) {
	e := (^Echo)(user)
	reply, err := host.stream_start(e.ws, key)
	if err != .None {return}
	copied, clone_err := strings.clone(text, e.allocator)
	if clone_err == nil {
		if _, append_err := append(&e.jobs, Echo_Job{key = key, id = reply, text = copied}); append_err == nil {return}
		delete(copied, e.allocator)
	}
	_, _ = host.stream_finish(e.ws, key, reply)
}

// One step for each job of the pane. It returns true while one remains.
echo_service :: proc(user: rawptr, key: u64, now: u64) -> bool {
	e := (^Echo)(user)
	remaining := false
	for i := 0; i < len(e.jobs); {
		job := &e.jobs[i]
		if job.key != key {
			i += 1
			continue
		}
		if job.due == 0 {
			job.due = now + ECHO_DELAY_MS
		} else if now >= job.due && !echo_step(e, job) {
			delete(job.text, e.allocator)
			ordered_remove(&e.jobs, i)
			continue
		}
		remaining = true
		i += 1
	}
	return remaining
}

// It reports false once the job is over. A busy pane or a lack of memory keeps
// the job, and the step is retried on the next call.
echo_step :: proc(e: ^Echo, job: ^Echo_Job) -> bool {
	if job.sent < 2 {
		applied, err := host.stream_append(e.ws, job.key, job.id, "Echo: " if job.sent == 0 else job.text)
		if err == .Busy || err == .Allocation {return true}
		if !applied {return false}
		job.sent += 1
		if job.sent == 1 {return true}
	}
	_, err := host.stream_finish(e.ws, job.key, job.id)
	return err == .Busy || err == .Allocation
}
