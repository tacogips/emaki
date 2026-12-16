// Package rows implements the reviewed cold history segmentation rule.
// Text is borrowed until iteration ends and must be valid UTF-8.
package rows

import "core:unicode/utf8"

Iterator :: struct {
 text: string,
 start, pos: int,
 done: bool,
}

Row :: struct {
 start, end: int, // Source byte range, excluding LF but including CR.
 lf: bool,
}

init :: proc(text: string) -> (Iterator, bool) {
 if !utf8.valid_string(text) { return {}, false }
 return Iterator{text = text}, true
}

// next returns a final empty row after a trailing LF, including for empty text.
// A continuation has no separator and never splits a UTF-8 scalar.
next :: proc(it: ^Iterator) -> (Row, bool) {
 if it.done { return {}, false }
 for it.pos < len(it.text) {
  if it.text[it.pos] == '\n' {
   row := Row{it.start, it.pos, true}
   it.pos += 1
   it.start = it.pos
   return row, true
  }
  _, width := utf8.decode_rune_in_string(it.text[it.pos:])
  if it.pos - it.start > 256 - width {
   row := Row{it.start, it.pos, false}
   it.start = it.pos
   return row, true
  }
  it.pos += width
 }
 it.done = true
 return Row{it.start, it.pos, false}, true
}

// Incremental is a byte-offset cursor for independently valid UTF-8 chunks.
// Completed rows are emitted during feed; tail describes the still-open row.
// The caller owns any emitted index and must stage it before committing a feed.
Incremental :: struct {
 start, pos: int,
}

Emit :: #type proc(user: rawptr, row: Row)

// A rejected chunk leaves the cursor unchanged and emits nothing. The callback
// must not reenter or modify the cursor. An empty chunk has no effect.
feed :: proc(cursor: ^Incremental, chunk: string, emit: Emit, user: rawptr) -> bool {
 if cursor == nil || emit == nil { return false }
 // Validate public cursor state before arithmetic, including the open-row cap.
 if cursor.start < 0 || cursor.pos < cursor.start || cursor.pos - cursor.start > 256 ||
    !utf8.valid_string(chunk) || len(chunk) > max(int) - cursor.pos {
  return false
 }
 for offset := 0; offset < len(chunk); {
  if chunk[offset] == '\n' {
   emit(user, Row{cursor.start, cursor.pos, true})
   cursor.pos += 1
   cursor.start = cursor.pos
   offset += 1
   continue
  }
  _, width := utf8.decode_rune_in_string(chunk[offset:])
  if cursor.pos - cursor.start > 256 - width {
   emit(user, Row{cursor.start, cursor.pos, false})
   cursor.start = cursor.pos
  }
  cursor.pos += width
  offset += width
 }
 return true
}

tail :: proc(cursor: Incremental) -> Row {
 return Row{cursor.start, cursor.pos, false}
}
