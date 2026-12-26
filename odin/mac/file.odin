#+build darwin
package main

// File rules of the text editor. odin/document_file owns the transaction. The baseline is
// the engine's clean text and the parent is opened as given.

import "base:runtime"
import "core:c"
import df "../document_file"

MAX_FILE_BYTES :: 1 << 28 // 256 MiB

FILE_POLICY :: df.Policy {
	max_bytes = MAX_FILE_BYTES,
}

File_Error :: df.File_Error
File_State :: df.File_State
File_Hooks :: df.File_Hooks
Meta_Phase :: df.Meta_Phase
Save_Outcome :: df.Save_Outcome
file_state_destroy :: df.file_state_destroy
file_save :: df.file_save
O_RDONLY :: df.O_RDONLY
O_WRONLY :: df.O_WRONLY
O_CREAT :: df.O_CREAT
O_EXCL :: df.O_EXCL
O_CLOEXEC :: df.O_CLOEXEC
Stat :: df.Stat
sys_open :: df.sys_open
sys_close :: df.sys_close
sys_write :: df.sys_write
sys_mkdir :: df.sys_mkdir
split_path :: df.split_path
sys_read :: df.sys_read
sys_fstat :: df.sys_fstat

// Opens `path`, returning owned validated bytes (the caller frees them) and the retained
// state, under this host's rules.
file_open :: proc(
	fs: ^File_State,
	path: string,
	allocator := context.allocator,
) -> (
	data: []u8,
	err: File_Error,
) {
	return df.file_open(fs, path, FILE_POLICY, allocator)
}

file_error_text :: df.file_error_text

read_exact :: proc(fd: c.int, size: i64, allocator: runtime.Allocator) -> (data: []u8, err: File_Error) {
	return df.read_exact(fd, size, MAX_FILE_BYTES, allocator)
}

read_destination :: proc(dirfd: c.int, base: cstring, allocator: runtime.Allocator) -> (data: []u8, ident: df.Ident, err: File_Error) {
	return df.read_destination(dirfd, base, MAX_FILE_BYTES, allocator)
}
