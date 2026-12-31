#+build darwin
#+private
package typeset

import "base:runtime"
import "core:sync"

// The SDK's CC_SHA256_CTX contains 2 count, 8 hash and 16 buffer words.
// CommonCrypto is re-exported by libSystem and does not pull in a framework.
SHA256_State :: struct {
	count: [2]u32,
	hash:  [8]u32,
	wbuf:  [16]u32,
}

foreign import system "system:System"

@(default_calling_convention = "c")
foreign system {
	CC_SHA256_Init :: proc(state: ^SHA256_State) -> i32 ---
	CC_SHA256_Update :: proc(state: ^SHA256_State, bytes: rawptr, len: u32) -> i32 ---
	CC_SHA256_Final :: proc(digest: ^Stop_Key, state: ^SHA256_State) -> i32 ---
}

Compiler_Memo :: struct {
	file:     Compiler_Identity,
	pin:      Stop_Key,
	size:     i64,
	verdict:  Reason,
	used:     bool,
}

@(private = "file")
compiler_memo: [4]Compiler_Memo
@(private = "file")
compiler_next: int
@(private = "file")
compiler_lock: sync.Mutex

@(private = "file")
compiler_stat :: proc(fd: i32) -> (Compiler_Identity, bool) {
	stat: Stat
	if c_fstat(fd, &stat) != 0 || stat.mode & S_IFMT != S_IFREG ||
	   stat.mode & 0o100 == 0 || stat.size > u64(max(i64)) {
		return {}, false
	}
	return {
		u64(stat.device), stat.inode, stat.size,
		u64(stat.modified.seconds), u64(stat.modified.nanoseconds), u64(stat.changed.seconds), u64(stat.changed.nanoseconds),
	}, true
}

@(private = "file")
hex_nibble :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' do return c - '0', true
	if c >= 'a' && c <= 'f' do return c - 'a' + 10, true
	return 0, false
}

// lifetime: the resolved path borrows the calling flight's path buffer.
compiler_admit :: proc(cfg: ^Config, buf: ^[PATH_CAP]u8, a: runtime.Allocator) -> (string, Compiler_Identity, Reason) {
	if cancelled(cfg) do return "", {}, .Cancelled
	pin := cfg.pin
	expected: Stop_Key
	if pin.sha256 == "" {
		if pin.size != 0 do return "", {}, .No_Compiler
	} else {
		if len(pin.sha256) != 2 * len(expected) || pin.size <= 0 do return "", {}, .No_Compiler
		for &b, i in expected {
			hi, hi_ok := hex_nibble(pin.sha256[i*2])
			lo, lo_ok := hex_nibble(pin.sha256[i*2+1])
			if !hi_ok || !lo_ok do return "", {}, .No_Compiler
			b = hi << 4 | lo
		}
	}
	real, resolved := fs_real(cfg.compiler, buf)
	if !resolved || !path_ok(real) do return "", {}, .No_Compiler
	path_buf: [PATH_CAP]u8
	path, terminated := cpath(&path_buf, real)
	if !terminated do return "", {}, .No_Compiler
	fd := c_open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 do return "", {}, .No_Compiler
	bump(&g_stats.fds_opened)
	defer close_fd(fd)
	file, ok := compiler_stat(fd)
	if !ok do return "", {}, .No_Compiler
	if pin.sha256 == "" do return real, file, .None
	if file[2] != u64(pin.size) do return "", {}, .No_Compiler

	sync.mutex_lock(&compiler_lock)
	for entry in compiler_memo {
		if entry.used && entry.file == file && entry.pin == expected && entry.size == pin.size {
			sync.mutex_unlock(&compiler_lock)
			if cancelled(cfg) do return "", {}, .Cancelled
			return real, file, entry.verdict
		}
	}
	sync.mutex_unlock(&compiler_lock)

	chunk, err := make([]u8, 1 << 20, a)
	if err != nil do return "", {}, .Out_Of_Memory
	defer delete(chunk, a)
	hash: SHA256_State
	if CC_SHA256_Init(&hash) != 1 do return "", {}, .Compiler_Failed
	left := pin.size
	for left > 0 {
		if cancelled(cfg) do return "", {}, .Cancelled
		n := c_read(fd, raw_data(chunk), uint(min(i64(len(chunk)), left)))
		if n < 0 && c_errno()^ == EINTR do continue
		if n <= 0 do return "", {}, .No_Compiler
		if !hash_bytes(&hash, chunk[:n]) do return "", {}, .Compiler_Failed
		left -= i64(n)
	}
	actual: Stop_Key
	if CC_SHA256_Final(&actual, &hash) != 1 do return "", {}, .Compiler_Failed
	after, stable := compiler_stat(fd)
	if cancelled(cfg) do return "", {}, .Cancelled
	if !stable || after != file do return "", {}, .No_Compiler
	verdict := Reason.None if actual == expected else Reason.No_Compiler
	sync.mutex_lock(&compiler_lock)
	defer sync.mutex_unlock(&compiler_lock)
	if cancelled(cfg) do return "", {}, .Cancelled
	compiler_memo[compiler_next] = {file, expected, pin.size, verdict, true}
	compiler_next = (compiler_next + 1) % len(compiler_memo)
	return real, file, verdict
}

// The digest carries no borrowed data through to the stop table.
stop_key :: proc(cfg: ^Config, file: Compiler_Identity, job: Job) -> (Stop_Key, bool) {
	hash: SHA256_State
	if CC_SHA256_Init(&hash) != 1 do return {}, false
	for word in ([?]u64{1, cfg.generation, u64(cfg.pin.size)}) {
		if !hash_word(&hash, word) do return {}, false
	}
	if !hash_part(&hash, transmute([]u8)cfg.pin.sha256) do return {}, false
	for word in file {
		if !hash_word(&hash, word) do return {}, false
	}
	for font in job.fonts {
		if !hash_part(&hash, transmute([]u8)font) do return {}, false
	}
	if !hash_part(&hash, job.source) do return {}, false
	key: Stop_Key
	ok := CC_SHA256_Final(&key, &hash) == 1
	return key, ok
}

@(private = "file")
hash_word :: proc(h: ^SHA256_State, value: u64) -> bool {
	bytes := transmute([8]u8)u64le(value)
	return hash_bytes(h, bytes[:])
}

@(private = "file")
hash_bytes :: proc(h: ^SHA256_State, bytes: []u8) -> bool {
	if len(bytes) == 0 do return true
	// lifetime: the caller owns the slice until the synchronous update returns.
	return u64(len(bytes)) <= u64(max(u32)) && CC_SHA256_Update(h, raw_data(bytes), u32(len(bytes))) == 1
}

@(private = "file")
hash_part :: proc(h: ^SHA256_State, data: []u8) -> bool {
	return hash_word(h, u64(len(data))) && hash_bytes(h, data)
}
