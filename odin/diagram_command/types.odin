// types.odin: typed commands, structured errors and move-only results of the headless diagram
// command layer (command.rs). No UI, no Metal, no files, no transport.
//
// Ownership summary (details in design.md):
//   * A Command borrows everything it points at (including `[]edit.Reducer_Op`).
//   * A Result, Json_Result, Decoded_Command and Reload_Result own their memory through one
//     edit.Region taken from the caller's result allocator. They are move-only and must stay at
//     one address from the call that fills them until their destroy call. Destroy is safe on a
//     zero value and after a failed call. Results survive edits, reloads and session
//     destruction while that allocator lives.
//   * Every failure is exactly one of: a command error (Status.Command_Error, `error` filled) or
//     a native failure (the other non-Ok statuses, nothing else filled).
package emaki_diagram_command

import dg "../diagram"
import edit "../diagram_edit"
import io "../diagram_io"
import "core:mem"

Status :: enum u8 {
	Ok,
	Command_Error, // `error` carries one of the 13 wire codes
	Out_Of_Memory,
	Capacity, // a count, depth or size does not fit
	Generation_Exhausted, // the edit generation would wrap
	Geometry, // a geometry helper reported a failure other than memory
	Invalid_Input, // a document or catalog failed typed-boundary validation
}

// The 13 wire codes, in the order of command.rs CommandErrorCode.
Error_Code :: enum u8 {
	Invalid_Json,
	Unknown_Command,
	Unknown_Op,
	Unknown_Field,
	Missing_Field,
	Invalid_Value,
	Not_Found,
	Ambiguous_Id,
	Duplicate_Id,
	Invalid_Shape,
	Invalid_Port,
	Invalid_Geometry,
	Cycle_Detected,
}

error_code_name :: proc(c: Error_Code) -> string {
	switch c {
	case .Invalid_Json:
		return "invalid_json"
	case .Unknown_Command:
		return "unknown_command"
	case .Unknown_Op:
		return "unknown_op"
	case .Unknown_Field:
		return "unknown_field"
	case .Missing_Field:
		return "missing_field"
	case .Invalid_Value:
		return "invalid_value"
	case .Not_Found:
		return "not_found"
	case .Ambiguous_Id:
		return "ambiguous_id"
	case .Duplicate_Id:
		return "duplicate_id"
	case .Invalid_Shape:
		return "invalid_shape"
	case .Invalid_Port:
		return "invalid_port"
	case .Invalid_Geometry:
		return "invalid_geometry"
	case .Cycle_Detected:
		return "cycle_detected"
	}
	return "?"
}

// `field` is absent (nil) or a possibly empty name. `candidates` is sorted and complete for
// ambiguous_id and empty otherwise.
Command_Error :: struct {
	code:       Error_Code,
	op_index:   Maybe(int),
	field:      Maybe(string),
	message:    string,
	candidates: []string,
}

// ---------------------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------------------

Outline_Mode :: enum u8 {
	Short,
	Full,
}

Cmd_Apply_Ops :: struct {
	ops: []edit.Reducer_Op,
}
Cmd_Undo :: struct {}
Cmd_Redo :: struct {}
Cmd_Set_Camera :: struct {
	pan_x, pan_y, zoom: f64,
}
Cmd_Zoom_At :: struct {
	screen_x, screen_y, zoom: f64,
}
Cmd_Fit_To_Content :: struct {
	viewport_w, viewport_h: f64,
	margin:                 Maybe(f64),
}
Cmd_List_Shapes :: struct {
	namespace, category: Maybe(string),
}
Cmd_Scene_Outline :: struct {
	scene: Maybe(string),
	ids:   Maybe(Outline_Mode),
}
Cmd_Get_Element :: struct {
	id: string,
}
Cmd_Export_Svg :: struct {
	scene:      Maybe(string),
	padding:    Maybe(f64),
	background: Maybe(string),
}
Cmd_Export_Jsonl :: struct {}

// A nil command is rejected as invalid_value.
Command :: union {
	Cmd_Apply_Ops,
	Cmd_Undo,
	Cmd_Redo,
	Cmd_Set_Camera,
	Cmd_Zoom_At,
	Cmd_Fit_To_Content,
	Cmd_List_Shapes,
	Cmd_Scene_Outline,
	Cmd_Get_Element,
	Cmd_Export_Svg,
	Cmd_Export_Jsonl,
}

// ---------------------------------------------------------------------------------------
// Responses
// ---------------------------------------------------------------------------------------

Applied :: struct {
	created:  []edit.Created, // ordered (ref or nil, full ID)
	touched:  int,
	can_undo: bool,
	can_redo: bool,
}

History :: struct {
	changed:  bool,
	can_undo: bool,
	can_redo: bool,
}

Camera_View :: struct {
	pan_x, pan_y, zoom: f64,
}

Port_Summary :: struct {
	id:       string,
	has_span: bool,
}

Shape_Summary :: struct {
	id:          string,
	name:        string,
	category:    Maybe(string),
	default_size: [2]f64,
	av_lst:      []dg.Adjust_Value,
	ah_lst:      []dg.Adjust_Handle,
	ports:       []Port_Summary,
	label_slots: []dg.Label_Slot_Def,
}

Shapes :: struct {
	shapes: []Shape_Summary,
}

Outline :: struct {
	text:            string,
	element_count:   int,
	connector_count: int,
}

// The enriched item object (element or connector), owned by the result region.
Detail :: struct {
	value: io.Value,
}

Svg_Text :: struct {
	svg: string,
}

Jsonl_Text :: struct {
	jsonl: string,
}

Response :: union {
	Applied,
	History,
	Camera_View,
	Shapes,
	Outline,
	Detail,
	Svg_Text,
	Jsonl_Text,
}

// Typed result of one command. Exactly one of: success (status Ok, `response` set), command
// error (`error` set) or native failure (neither set).
Result :: struct {
	region:   edit.Region,
	status:   Status,
	error:    Command_Error,
	response: Response,
}

result_destroy :: proc(r: ^Result) {
	edit.region_free(&r.region)
	r^ = Result{}
}

// Result of execute_json: the complete success text, or the typed error. Bytes are one exact
// allocation from the result allocator. Serialize an error with encode_error.
Json_Result :: struct {
	region:    edit.Region, // owns `error`
	allocator: mem.Allocator,
	status:    Status,
	error:     Command_Error,
	bytes:     []byte,
}

json_result_destroy :: proc(r: ^Json_Result) {
	edit.region_free(&r.region)
	if len(r.bytes) > 0 {mem.free_bytes(r.bytes, r.allocator)}
	r^ = Json_Result{}
}

// A command decoded from request text. It owns a copy of the input and the decoded tree.
Decoded_Command :: struct {
	region:  edit.Region,
	status:  Status,
	error:   Command_Error,
	command: Command,
}

decoded_destroy :: proc(d: ^Decoded_Command) {
	edit.region_free(&d.region)
	d^ = Decoded_Command{}
}

// Wire bytes (compact UTF-8 JSON) of an encoded command, response or error.
Wire :: struct {
	allocator: mem.Allocator,
	status:    Status,
	bytes:     []byte,
}

wire_destroy :: proc(w: ^Wire) {
	if len(w.bytes) > 0 {mem.free_bytes(w.bytes, w.allocator)}
	w^ = Wire{}
}

// Outcome of a catalog replacement. `warnings` (connector order, first stale endpoint per
// connector) belong to `inner`.
Reload_Result :: struct {
	status:     Status,
	generation: u64,
	warnings:   []edit.Stale_Warning,
	inner:      edit.Catalog_Result,
}

reload_result_destroy :: proc(r: ^Reload_Result) {
	edit.catalog_result_destroy(&r.inner)
	r^ = Reload_Result{}
}

// ---------------------------------------------------------------------------------------
// Status mapping
// ---------------------------------------------------------------------------------------

map_edit_status :: proc(s: edit.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Invalid_Input:
		return .Invalid_Input
	case .Generation_Exhausted:
		return .Generation_Exhausted
	case .Geometry:
		return .Geometry
	}
	return .Invalid_Input
}

map_dg_status :: proc(s: dg.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Insufficient_Space, .Scratch_Too_Small, .Overflow:
		return .Geometry
	}
	return .Geometry
}

map_failure :: proc(f: edit.Failure) -> Status {
	switch f {
	case .None:
		return .Ok
	case .Reducer:
		return .Command_Error
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Generation_Exhausted:
		return .Generation_Exhausted
	case .Geometry:
		return .Geometry
	case .Invalid_Input, .Stale_Generation:
		return .Invalid_Input
	}
	return .Invalid_Input
}

map_reducer_code :: proc(c: edit.Error_Code) -> Error_Code {
	switch c {
	case .Unknown_Field:
		return .Unknown_Field
	case .Missing_Field:
		return .Missing_Field
	case .Invalid_Value:
		return .Invalid_Value
	case .Not_Found:
		return .Not_Found
	case .Ambiguous_Id:
		return .Ambiguous_Id
	case .Duplicate_Id:
		return .Duplicate_Id
	case .Invalid_Shape:
		return .Invalid_Shape
	case .Invalid_Port:
		return .Invalid_Port
	case .Invalid_Geometry:
		return .Invalid_Geometry
	case .Cycle_Detected:
		return .Cycle_Detected
	}
	return .Invalid_Value
}

// Borrowing view of a reducer diagnostic (op index, field, message and candidates unchanged).
from_reducer :: proc(e: edit.Reducer_Error) -> Command_Error {
	return Command_Error {
		code = map_reducer_code(e.code),
		op_index = e.op_index,
		field = e.field,
		message = e.message,
		candidates = e.candidates,
	}
}

// ---------------------------------------------------------------------------------------
// Result plumbing
// ---------------------------------------------------------------------------------------

result_begin :: proc(out: ^Result, allocator: mem.Allocator) {
	out^ = Result{}
	edit.region_init(&out.region, allocator)
}

// Native failure: frees everything, keeps an empty result carrying only the status.
result_native :: proc(out: ^Result, st: Status) {
	backing := out.region.backing
	chunk := out.region.chunk
	edit.region_free(&out.region)
	out^ = Result{}
	edit.region_init(&out.region, backing, chunk)
	out.status = st
}

// Deep copies a borrowed diagnostic into the result region.
result_error :: proc(out: ^Result, e: Command_Error) {
	ra := edit.region_allocator(&out.region)
	msg, ok1 := edit.cl_str(ra, e.message)
	field, ok2 := edit.cl_mstr(ra, e.field)
	cands, ok3 := edit.cl_strs(ra, e.candidates)
	if !ok1 || !ok2 || !ok3 {
		result_native(out, .Out_Of_Memory)
		return
	}
	out.response = nil
	out.status = .Command_Error
	out.error = Command_Error {
		code       = e.code,
		op_index   = e.op_index,
		field      = field,
		message    = msg,
		candidates = cands,
	}
}

// Command error with static text.
result_fail :: proc(out: ^Result, code: Error_Code, field: Maybe(string), message: string) {
	result_error(out, Command_Error{code = code, field = field, message = message})
}
