package vim_status

// Fixed owned candidates sever the controller borrow before any rendering work.
Run_Role :: enum u8 { Badge, Prefix, Body, Message, Pending }
@(private)
Text_Run :: struct { role: Run_Role, text: Bounded_Text }
@(private)
Text_Runs :: struct { runs: [4]Text_Run, count: int }

// Called only after a raster attempt reports Too_Large. The fallback is tried
// at most once; ordinary retries strictly reduce the current byte length.
@(private)
retry_text :: proc(current_value: Bounded_Text, suffix, badge: bool) -> (next: Bounded_Text, replaced, ok: bool) {
 current := current_value
 if current.length <= 0 || current.length > len(current.bytes) { return {}, false, false }
 if current.length == 1 && current.bytes[0] == '?' { return {}, false, false }
 if !badge {
  shorter, valid := bounded_text(string(current.bytes[:current.length]), current.length / 2, suffix)
  if !valid { return {}, false, false }
  if shorter.length > 0 && shorter.length < current.length {
   shorter.truncated = true
   return shorter, false, true
  }
 }
 next.bytes[0] = '?'
 next.length = 1
 next.truncated = true
 return next, true, true
}

@(private)
prepare_text :: proc(l: Line) -> (result: Text_Runs, ok: bool) {
 if l.prompt {
  prefix, valid := bounded_text(l.left[0], 512, false)
  if !valid { return {}, false }
  if prefix.length > 0 {
   result.runs[result.count] = {role = .Prefix, text = prefix}; result.count += 1
  }
  body, body_valid := bounded_text(l.left[1], 512, true)
  if !body_valid { return {}, false }
  if body.length > 0 {
   result.runs[result.count] = {role = .Body, text = body}; result.count += 1
  }
 } else {
  label, valid := bounded_text(l.left[1], 506, false)
  if !valid { return {}, false }
  badge: Bounded_Text
  badge.bytes[0], badge.bytes[1], badge.bytes[2] = '-', '-', ' '
  copy(badge.bytes[3:], label.bytes[:label.length])
  badge.bytes[3+label.length], badge.bytes[4+label.length], badge.bytes[5+label.length] = ' ', '-', '-'
  badge.length = label.length + 6
  badge.truncated = label.truncated
  result.runs[result.count] = {role = .Badge, text = badge}; result.count += 1
 }
 message, message_valid := bounded_text(l.message, 512, false)
 if !message_valid { return {}, false }
 if message.length > 0 {
  result.runs[result.count] = {role = .Message, text = message}; result.count += 1
 }
 pending, pending_valid := bounded_text(l.pending, 512, true)
 if !pending_valid { return {}, false }
 if pending.length > 0 {
  result.runs[result.count] = {role = .Pending, text = pending}; result.count += 1
 }
 return result, true
}
