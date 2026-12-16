# Video source implementation

The owner binds one playback session to a Gekko renderer. A frame acquisition
keeps the provider alive through the pool import. The bridge releases its
consumer lease after import and retains the receipt until the host confirms
discard or polls a terminal command. A stale display cannot publish a result.
The application never constructs a Metal resource.

AVFoundation counts live readers, samples and backing references separately.
The bounded image table charges each live CoreVideo image once even when a
sample and a backing share it. The manual harness combines provider events
with pool references at encode boundaries and checks the provider cursor
stays fixed during encoding. The software path counts actual row copies.
Instrumentation can be compiled out.

The threaded test pauses during playback and requires an idle session, no
active or pending request, zero readers, balanced sample events and exactly
one retained display backing. It reacquires that backing, renders it and
checks the pixels. After disposal a new encode must fail before import.
The held frame remains independently drawable through the Gekko pool until
its consumer releases it.

The rejection tests use a real incompatible target and an unbound renderer.
The latter covers the device guard on a single-GPU host. It cannot establish
cross-device behavior between two physical GPUs. The external consumer uses
only public APIs to exercise initialization rollback and cleanup. Successful
command submission and readback run in the separate Metal harness.

The benchmark compares decode and display routes. Timings include waits
and cannot isolate a byte copy. A passing feature manifest records executed
checks only. Independent implementation review and the playback regression
suite remain separate requirements.
