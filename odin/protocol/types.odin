// Package emaki_protocol is the headless command protocol: one native Command
// union, one dispatcher, one canonical bounded byte representation and one
// observation API (Snapshot, Patch, Result). Direct execution, decoding then
// execution and snapshot patches agree by construction because both paths run
// the same dispatcher. See design.md and implementation.md.
//
// Ownership. Engine, Encoded and Decoded are zero-initializable single-owner
// values. They store a free-capable allocator that must outlive them. All
// direct command data is read-only for one call and copied when retained.
// Decoded strings borrow Decoded.frame; a command view expires when the
// Decoded is replaced or destroyed. Snapshot rows borrow the engine and expire
// on the next changed dispatch or destroy.
package emaki_protocol

import lasso "../lasso"
import rich "../rich"

#assert(size_of(uint) == 8, "protocol assumes 64-bit uint (u64 wire offsets)")

// Canonical bounds (per command, independent of accumulated state).
MAX_FRAME :: 1_048_576 // whole frame including the 5 byte header
MAX_STRING :: 262_144 // one S field
MAX_LASSO :: 4096 // points, and targets, per command
HEADER_LEN :: 5
VERSION :: u8(1)

Error :: enum u8 {
	None,
	Invalid_Command, // nil union, unknown tag
	Malformed_Frame, // truncation, trailing bytes, bad flag, bad magic/version
	Invalid_Utf8,
	Limit_Exceeded, // frame, string or lasso count bound
	Missing_Block, // a lasso hit names an unavailable text block
	Invalid_Data, // inactive data, rejected by an owner
	Id_Exhausted,
	Overflow,
	Out_Of_Memory,
}

// Media alternatives of InsertElement. Canvas is a separate command family.
Media :: union {
	rich.Image,
	rich.Video,
	rich.Custom,
}

// Text hit: half-open block-local byte span (a reversed span is legal).
Text_Span :: struct {
	block_id: u64,
	from, to: uint,
}

Media_Element :: struct {
	id: u64,
}

Lasso_Hit :: union {
	Text_Span,
	Media_Element,
}

// One hit-testable box with raw endpoints in rectangle order.
Lasso_Target :: struct {
	box: lasso.Box,
	hit: Lasso_Hit,
}

// ---- the 20 commands (tag number in the comment) -----------------------

Insert_Text :: struct { // 1
	text: string,
}
Delete_Backward :: struct {} // 2
Delete_Forward :: struct {} // 3
Set_Selection :: struct { // 4
	anchor, head: uint,
}
Undo :: struct {} // 5
Redo :: struct {} // 6
Scroll_To :: struct { // 7
	top: i64,
}
Insert_Element :: struct { // 8
	anchor: uint,
	media:  Media,
}
Seek_Video :: struct { // 9
	id, t_ms: u64,
}
Canvas_Add_Rect :: struct { // 10
	x0, y0, x1, y1: i32,
}
Canvas_Delete :: struct { // 11
	id: u64,
}
Canvas_Undo :: struct {} // 12
Canvas_Redo :: struct {} // 13
Composer_Insert :: struct { // 14
	text: string,
}
Submit :: struct {} // 15
Start_Stream :: struct {} // 16
Append_Stream :: struct { // 17
	id:    u64,
	chunk: string,
}
Finish_Stream :: struct { // 18
	id: u64,
}
Navigate_History :: struct { // 19
	index: uint,
}
Lasso_Select :: struct { // 20
	poly:    []lasso.Point,
	targets: []Lasso_Target,
}

// A nil Command is invalid.
Command :: union {
	Insert_Text,
	Delete_Backward,
	Delete_Forward,
	Set_Selection,
	Undo,
	Redo,
	Scroll_To,
	Insert_Element,
	Seek_Video,
	Canvas_Add_Rect,
	Canvas_Delete,
	Canvas_Undo,
	Canvas_Redo,
	Composer_Insert,
	Submit,
	Start_Stream,
	Append_Stream,
	Finish_Stream,
	Navigate_History,
	Lasso_Select,
}

// command_tag is the canonical tag (1..20) or 0 for a nil Command.
command_tag :: proc(c: Command) -> u8 {
	switch _ in c {
	case Insert_Text:
		return 1
	case Delete_Backward:
		return 2
	case Delete_Forward:
		return 3
	case Set_Selection:
		return 4
	case Undo:
		return 5
	case Redo:
		return 6
	case Scroll_To:
		return 7
	case Insert_Element:
		return 8
	case Seek_Video:
		return 9
	case Canvas_Add_Rect:
		return 10
	case Canvas_Delete:
		return 11
	case Canvas_Undo:
		return 12
	case Canvas_Redo:
		return 13
	case Composer_Insert:
		return 14
	case Submit:
		return 15
	case Start_Stream:
		return 16
	case Append_Stream:
		return 17
	case Finish_Stream:
		return 18
	case Navigate_History:
		return 19
	case Lasso_Select:
		return 20
	}
	return 0
}

// ---- observation --------------------------------------------------------

// Groups of the public projection F. A Patch lists exactly the groups whose
// value differs between F before and F after one command.
Group :: enum u8 {
	Document,
	Selection,
	Scroll,
	Rich,
	Canvas,
	Composer,
	Entries,
	Lasso,
}

Groups :: bit_set[Group;u8]

Patch :: struct {
	groups:   Groups,
	revision: u64, // resulting document revision (metadata, even when empty)
}

Id_Domain :: enum u8 {
	Rich,
	Canvas,
	Stream,
}

// A newly issued identity; present only on creation.
Issued :: struct {
	present: bool,
	domain:  Id_Domain,
	id:      u64,
}

Result :: struct {
	patch:  Patch,
	issued: Issued,
}
