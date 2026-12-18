package vim_status

import "../vim"

// Line borrows the snapshot's strings until its controller is next mutated.
Line :: struct {
 left: [3]string,
 message: string,
 pending: string,
 prompt: bool,
}

line :: proc(s: vim.Snapshot) -> Line {
 l: Line
 if s.has_prompt {
  l.prompt = true
  switch s.prompt_kind {
  case .Ex: l.left[0] = ":"
  case .Search_Forward: l.left[0] = "/"
  case .Search_Backward: l.left[0] = "?"
  }
  l.left[1] = s.prompt_text
 } else {
  l.left = {"-- ", s.label, " --"}
 }
 if s.has_message && len(s.message) > 0 { l.message = s.message }
 if len(s.pending) > 0 { l.pending = s.pending }
 return l
}

// write_left is atomic on insufficient capacity; dst remains unchanged.
write_left :: proc(l: Line, dst: []u8) -> (n: int, ok: bool) {
 remaining := len(dst)
 for span in l.left {
  if len(span) > remaining { return 0, false }
  remaining -= len(span)
 }
 for span in l.left {
  copy(dst[n:], transmute([]u8)span)
  n += len(span)
 }
 return n, true
}
