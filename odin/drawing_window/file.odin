#+build darwin
package emaki_drawing_window

// File rules of the drawing window. odin/document_file owns the transaction. The limit is the
// codec's, the parent is walked component by component with no-follow opens, a writable open
// refuses hard links, foreign ownership and protected metadata up front, the staged sibling
// is verified, and the parent is synced before the published file is read. The host keeps the
// exact original bytes as the disk baseline, separately from the canonical rich-codec
// encoding used to decide whether the document is modified.

import df "../document_file"

MAX_FILE_BYTES :: 64 * 1024 * 1024 // the codec's input and output limit

FILE_POLICY :: df.Policy {
	max_bytes = MAX_FILE_BYTES,
	walk_parent_nofollow = true,
	require_dir_group = true,
	verify_staged = true,
	sync_before_verify = true,
	metadata_text = "file has metadata that replacement would lose (hard link, ACL, extended attributes, file flags, owner or group)",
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
Ident :: df.Ident
S_IFMT :: df.S_IFMT
S_IFREG :: df.S_IFREG
sys_fchmod :: df.sys_fchmod
sys_renameat :: df.sys_renameat
sys_geteuid :: df.sys_geteuid
sys_random :: df.sys_random

// Opens `path`, returning owned validated bytes (the caller frees them) and the retained
// state, under this host's rules.
file_open :: proc(
	fs: ^File_State,
	path: string,
	allocator := context.allocator,
	writable := false,
) -> (
	data: []u8,
	err: File_Error,
) {
	return df.file_open(fs, path, FILE_POLICY, allocator, strict = writable)
}

file_error_text :: proc(e: File_Error) -> string {
	return df.error_text(FILE_POLICY, e)
}
