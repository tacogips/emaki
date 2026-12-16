package main

// Supplemental replay of the current two-slot model. The complete lifecycle
// model and its receipt and command observations are still required.
import "core:fmt"
import "core:mem"
import "core:os"
import d "../../decisions"
import q "../../../../vendor/raven/quint-odin"

Action :: struct {op: string, index: int, ok, encoded, cleanup: bool}
Slot :: struct {phase: d.Phase, gen, stamp: int}
State :: struct {
 slots: [2]Slot,
 imports, retired, binds, commands, current, published: int,
}
Expected_Slot :: struct {phase, gen, stamp: int}
Expected :: struct {slots: [2]Expected_Slot, imports, retired, binds, commands, current, published: int}

get_int :: proc(r: q.Record, name: string) -> (value: int, err: q.Decode_Error) {
 return q.expect_int(q.require_field(r, name) or_return, int)
}
get_bool :: proc(r: q.Record, name: string) -> (value: bool, err: q.Decode_Error) {
 return q.expect_bool(q.require_field(r, name) or_return)
}
get_rec :: proc(r: q.Record, name: string) -> (value: q.Record, err: q.Decode_Error) {
 return q.expect_record(q.require_field(r, name) or_return)
}
decode_action :: proc(row: q.Record, alloc: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
 q.require_exact_fields(row, {"op", "index", "ok", "encoded", "cleanup", "s"}) or_return
 op := q.expect_string(q.require_field(row, "op") or_return) or_return
 a.op = fmt.aprintf("%s", op, allocator = alloc)
 a.index = get_int(row, "index") or_return
 a.ok = get_bool(row, "ok") or_return
 a.encoded = get_bool(row, "encoded") or_return
 a.cleanup = get_bool(row, "cleanup") or_return
 return a, {}
}
decode_expected :: proc(row: q.Record, alloc: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
 s := get_rec(row, "s") or_return
 q.require_exact_fields(s, {"a", "b", "imports", "retired", "binds", "commands", "current", "published"}) or_return
 slot_names := [2]string{"a", "b"}
 for name, i in slot_names {
  slot := get_rec(s, name) or_return
  q.require_exact_fields(slot, {"phase", "gen", "stamp"}) or_return
  phase := get_int(slot, "phase") or_return
  e.slots[i].phase = phase
  e.slots[i].gen = get_int(slot, "gen") or_return
  e.slots[i].stamp = get_int(slot, "stamp") or_return
 }
 e.imports = get_int(s, "imports") or_return
 e.retired = get_int(s, "retired") or_return
 e.binds = get_int(s, "binds") or_return
 e.commands = get_int(s, "commands") or_return
 e.current = get_int(s, "current") or_return
 e.published = get_int(s, "published") or_return
 return e, {}
}
initialize :: proc(st: ^State, a: Action) -> bool {
 if a.op != "init" || a.index != 0 || a.ok || a.encoded || a.cleanup {return false}
 st^ = {current = 1}
 return true
}
// Construct the receipt from the live simulated slot, never from the trace's
// expected state. This exercises the production gate before retiring a debt.
gate :: proc(st: ^State, index: int, op: d.Operation) -> d.Gate_Status {
 slots: [2]d.Slot
 for s, i in st.slots {
  slots[i] = {generation = u64(s.gen), phase = s.phase,
              stamp = {session = u64(s.stamp)}, route = 1}
 }
 s := slots[index]
 receipt := d.Receipt{owner = 1, generation = s.generation, slot = u32(index),
                      stamp = s.stamp, route = s.route}
 return d.receipt_gate(1, slots[:], receipt, op)
}
step :: proc(st: ^State, a: Action) -> bool {
 if a.index < 0 || a.index > 1 {return false}
 slot := &st.slots[a.index]
 switch a.op {
 case "draw":
  if slot.phase != .Vacant {return false}
  used := 0
  for s in st.slots {if s.phase != .Vacant {used += 1}}
  if d.preflight(true, used, len(st.slots)) != .Ok {return false}
  imported := d.import_effect(u64(slot.gen + 1), {}, 1, true)
  effect := d.region_effect(imported.phase, a.ok, a.encoded)
  slot^ = {effect.phase, slot.gen + 1, st.current}
  st.imports += 1
  if effect.bound {st.binds += 1; st.commands += 1}
  if effect.cancel {
   retired := d.cancel_effect(slot.phase, a.cleanup)
   slot.phase = retired.phase
   if retired.retired {slot.stamp = 0; st.retired += 1}
  }
 case "cancel":
  if slot.phase == .Vacant || a.ok || a.encoded {return false}
  if gate(st, a.index, .Discard) != .Ok {return false}
  old := slot.phase
  effect := d.cancel_effect(old, a.cleanup)
  slot.phase = effect.phase
  if effect.retired {
   slot.stamp = 0
   st.retired += 1
   if old == .Bound {st.commands -= 1}
  }
 case "finish":
  if slot.phase != .Bound || a.encoded || a.cleanup {return false}
  if gate(st, a.index, .Poll) != .Ok {return false}
  result := d.Poll_Result.GPU_Error
  if a.ok {result = .Ok}
  effect := d.poll_effect(slot.phase, result, slot.stamp == st.current)
  slot.phase = effect.phase
  if effect.retired {slot.stamp = 0; st.retired += 1; st.commands -= 1}
  if effect.publishable {st.published += 1}
 case "pending":
  if slot.phase != .Bound || a.ok || a.encoded || a.cleanup {return false}
  if gate(st, a.index, .Poll) != .Ok {return false}
  effect := d.poll_effect(slot.phase, .Pending, slot.stamp == st.current)
  slot.phase = effect.phase
  if effect.retired {slot.stamp = 0; st.retired += 1; st.commands -= 1}
  if effect.publishable {st.published += 1}
 case "seek":
  if a.index != 0 || a.ok || a.encoded || a.cleanup {return false}
  st.current += 1
 case: return false
 }
 return true
}
compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
 ok := true
 names := [2][3]string{{"a.phase", "a.gen", "a.stamp"}, {"b.phase", "b.gen", "b.stamp"}}
 for fields, i in names {
  ok = q.check_field(diffs, fields[0], e.slots[i].phase, int(st.slots[i].phase)) && ok
  ok = q.check_field(diffs, fields[1], e.slots[i].gen, st.slots[i].gen) && ok
  ok = q.check_field(diffs, fields[2], e.slots[i].stamp, st.slots[i].stamp) && ok
 }
 ok = q.check_field(diffs, "imports", e.imports, st.imports) && ok
 ok = q.check_field(diffs, "retired", e.retired, st.retired) && ok
 ok = q.check_field(diffs, "binds", e.binds, st.binds) && ok
 ok = q.check_field(diffs, "commands", e.commands, st.commands) && ok
 ok = q.check_field(diffs, "current", e.current, st.current) && ok
 ok = q.check_field(diffs, "published", e.published, st.published) && ok
 return ok
}
cleanup :: proc(st: ^State) {}
name :: proc(a: Action) -> string {return a.op}
main :: proc() {
 driver := q.Driver(State, Expected, Action){name = "region", decode_action = decode_action,
  decode_expected = decode_expected, apply_init = initialize, apply_step = step,
  compare = compare, cleanup = cleanup, action_name = name}
 os.exit(q.run_cli(driver))
}
