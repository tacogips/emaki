package typeset

import "core:sync"

Compiler_Pin :: struct {
	sha256: string, // borrowed lowercase hexadecimal, empty for development installs
	size:   i64,
}

when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
	COMPILER_PIN :: Compiler_Pin{"7c4a136b377f3689400afe37b4f0fe3528d50faaa55cbb1106ac8a128f86ba1a", 45029488}
} else {
	COMPILER_PIN :: Compiler_Pin{}
}

DOCUMENT_MS :: 20_000
Document_Time :: struct {
	limit_ms: i64, // clamped to DOCUMENT_MS, which is also the default
	spent_ms: i64, // access atomically during renders
}

// Stops is owned by the session at a fixed address. Its zero value is ready.
Stops :: struct {
	lock:  sync.Mutex,
	items: [64]Stop,
	count: int,
}

@(private)
Stop_Key :: [32]u8

@(private)
Compiler_Identity :: [7]u64

@(private)
Stop :: struct {
	key:     Stop_Key,
	allowed: u64,
	reason:  Reason,
}

@(private)
FOREVER :: max(u64)

stops_clear :: proc(s: ^Stops) {
	if s == nil do return
	sync.mutex_lock(&s.lock)
	s.count = 0
	sync.mutex_unlock(&s.lock)
}

@(private)
stops_admit :: proc(items: []Stop, key: Stop_Key, ms: u64, asked: bool) -> (bool, Reason) {
	if !asked {
		for item in items {
			if item.key == key do return rerun_admitted(item.allowed, ms), item.reason
		}
	}
	return true, .None
}

// With allowed = 0, removes the key. Otherwise appends a new stop at the tail.
@(private)
stops_record :: proc(items: []Stop, count: int, record: Stop) -> int {
	count := count
	for item, i in items[:count] {
		if item.key == record.key {
			copy(items[i:count-1], items[i+1:count])
			count -= 1
			break
		}
	}
	if record.allowed == 0 do return count
	if count == len(items) {
		copy(items[:count-1], items[1:count])
		count -= 1
	}
	items[count] = record
	return count + 1
}

@(private)
stop_admit :: proc(s: ^Stops, key: Stop_Key, ms: u64, asked: bool) -> (bool, Reason) {
	sync.mutex_lock(&s.lock)
	defer sync.mutex_unlock(&s.lock)
	if asked do s.count = stops_record(s.items[:], s.count, Stop{key = key})
	return stops_admit(s.items[:s.count], key, ms, asked)
}

@(private)
stop_record :: proc(cfg: ^Config, record: Stop) {
	s := cfg.stops
	if s == nil do return
	sync.mutex_lock(&s.lock)
	defer sync.mutex_unlock(&s.lock)
	if cancelled(cfg) do return
	s.count = stops_record(s.items[:], s.count, record)
}

@(private)
cancelled :: proc(cfg: ^Config) -> bool {
	return cfg.cancel != nil && sync.atomic_load(cfg.cancel) != 0
}

@(private)
document_allowance :: proc(d: ^Document_Time, deadline: int) -> int {
	if d == nil do return deadline
	limit := d.limit_ms
	if limit <= 0 || limit > DOCUMENT_MS do limit = DOCUMENT_MS
	spent := max(0, sync.atomic_load(&d.spent_ms))
	return int(allowance(u64(deadline), u64(limit), u64(spent)))
}

@(private)
document_charge :: proc(d: ^Document_Time, ms: i64) {
	if d == nil do return
	// Bound even simultaneous charges and caller-supplied accounting.
	for {
		old := sync.atomic_load(&d.spent_ms)
		next := clamp(old, 0, DOCUMENT_MS) + clamp(ms, 1, DOCUMENT_MS)
		if _, ok := sync.atomic_compare_exchange_strong(&d.spent_ms, old, min(next, DOCUMENT_MS)); ok do return
	}
}
