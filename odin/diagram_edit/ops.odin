// ops.odin: the typed ReducerOp union (reducer.rs) and the diagnostics the reducer reports.
//
// Operation inputs are BORROWED for the duration of one apply_batch call and are never
// retained. An absent Maybe leaves the prior value alone; a present value replaces the whole
// field (maps, heads and styles included). For update_connector and add_connector an endpoint
// is `Endpoint`; nil means absent (and is a MissingField for add_connector).
package emaki_diagram_edit

import dg "../diagram"

MIN_PREFIX :: 6

Delete_Mode :: enum u8 {
	Cascade,
	Detach,
}

Add_Element :: struct {
	id:       Maybe(string),
	ref_name: Maybe(string), // wire key `ref`
	scene:    Maybe(string),
	shape:    string,
	x, y:     f64,
	w, h:     Maybe(f64),
	rot:      Maybe(f64),
	flip_x:   Maybe(bool), // wire key `flipX`
	flip_y:   Maybe(bool), // wire key `flipY`
	adj:      Maybe([]dg.Adj_Entry),
	class:    Maybe(string),
	style:    Maybe(Visual_Style),
	labels:   Maybe([]Label_Entry),
	z:        Maybe(string),
}

Update_Element :: struct {
	id:     string,
	shape:  Maybe(string),
	x, y:   Maybe(f64),
	w, h:   Maybe(f64),
	rot:    Maybe(f64),
	flip_x: Maybe(bool),
	flip_y: Maybe(bool),
	adj:    Maybe([]dg.Adj_Entry),
	class:  Maybe(string),
	style:  Maybe(Visual_Style),
	labels: Maybe([]Label_Entry),
	z:      Maybe(string),
	hidden: Maybe(bool),
	locked: Maybe(bool),
	name:   Maybe(string),
}

Move_Elements :: struct {
	ids:    []string,
	dx, dy: f64,
}

Delete_Elements :: struct {
	ids:  []string,
	mode: Delete_Mode,
}

Add_Connector :: struct {
	id:           Maybe(string),
	ref_name:     Maybe(string), // wire key `ref`
	scene:        Maybe(string),
	from, to:     Endpoint,
	routing:      Maybe(dg.Routing_Kind),
	axis:         Maybe(dg.Routing_Axis),
	bend, lane:   Maybe(f64),
	avoid:        Maybe(bool),
	waypoints:    Maybe([][2]f64),
	heads:        Maybe(dg.Arrowheads),
	label:        Maybe(string),
	label_pos:    Maybe(f64), // wire key `labelPos`
	label_offset: Maybe([2]f64), // wire key `labelOffset`
	class:        Maybe(string),
	style:        Maybe(Visual_Style),
	z:            Maybe(string),
}

Update_Connector :: struct {
	id:           string,
	from, to:     Endpoint,
	routing:      Maybe(dg.Routing_Kind),
	axis:         Maybe(dg.Routing_Axis),
	bend, lane:   Maybe(f64),
	avoid:        Maybe(bool),
	waypoints:    Maybe([][2]f64),
	heads:        Maybe(dg.Arrowheads),
	label:        Maybe(string),
	label_pos:    Maybe(f64),
	label_offset: Maybe([2]f64),
	class:        Maybe(string),
	style:        Maybe(Visual_Style),
	z:            Maybe(string),
}

Delete_Connectors :: struct {
	ids: []string,
}

Upsert_Style :: struct {
	id:      string,
	extends: Maybe(string),
	style:   Visual_Style,
}

Delete_Style :: struct {
	id: string,
}

Set_Scene_Meta :: struct {
	scene:   Maybe(string),
	name:    Maybe(string),
	routing: Maybe(Scene_Routing),
}

// A nil Reducer_Op is rejected by preflight as InvalidValue on `op`.
Reducer_Op :: union {
	Add_Element,
	Update_Element,
	Move_Elements,
	Delete_Elements,
	Add_Connector,
	Update_Connector,
	Delete_Connectors,
	Upsert_Style,
	Delete_Style,
	Set_Scene_Meta,
}

// Wire keys of each operation, in the order of reducer.rs. nil for an unknown tag.
known_op_fields :: proc(op_name: string) -> []string {
	switch op_name {
	case "add_element":
		return ADD_ELEMENT_FIELDS[:]
	case "update_element":
		return UPDATE_ELEMENT_FIELDS[:]
	case "move_elements":
		return MOVE_ELEMENTS_FIELDS[:]
	case "delete_elements":
		return DELETE_ELEMENTS_FIELDS[:]
	case "add_connector":
		return ADD_CONNECTOR_FIELDS[:]
	case "update_connector":
		return UPDATE_CONNECTOR_FIELDS[:]
	case "delete_connectors":
		return DELETE_CONNECTORS_FIELDS[:]
	case "upsert_style":
		return UPSERT_STYLE_FIELDS[:]
	case "delete_style":
		return DELETE_STYLE_FIELDS[:]
	case "set_scene_meta":
		return SET_SCENE_META_FIELDS[:]
	}
	return nil
}

@(private = "file")
ADD_ELEMENT_FIELDS := [?]string{"op", "id", "ref", "scene", "shape", "x", "y", "w", "h", "rot", "flipX", "flipY", "adj", "class", "style", "labels", "z"}
@(private = "file")
UPDATE_ELEMENT_FIELDS := [?]string{"op", "id", "shape", "x", "y", "w", "h", "rot", "flipX", "flipY", "adj", "class", "style", "labels", "z", "hidden", "locked", "name"}
@(private = "file")
MOVE_ELEMENTS_FIELDS := [?]string{"op", "ids", "dx", "dy"}
@(private = "file")
DELETE_ELEMENTS_FIELDS := [?]string{"op", "ids", "mode"}
@(private = "file")
ADD_CONNECTOR_FIELDS := [?]string{"op", "id", "ref", "scene", "from", "to", "routing", "axis", "bend", "lane", "avoid", "waypoints", "heads", "label", "labelPos", "labelOffset", "class", "style", "z"}
@(private = "file")
UPDATE_CONNECTOR_FIELDS := [?]string{"op", "id", "from", "to", "routing", "axis", "bend", "lane", "avoid", "waypoints", "heads", "label", "labelPos", "labelOffset", "class", "style", "z"}
@(private = "file")
DELETE_CONNECTORS_FIELDS := [?]string{"op", "ids"}
@(private = "file")
UPSERT_STYLE_FIELDS := [?]string{"op", "id", "extends", "style"}
@(private = "file")
DELETE_STYLE_FIELDS := [?]string{"op", "id"}
@(private = "file")
SET_SCENE_META_FIELDS := [?]string{"op", "scene", "name", "routing"}

// ---------------------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------------------

Error_Code :: enum u8 {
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

// Why an operation did not complete. Everything except .Reducer is reported without a
// diagnostic allocation; .Reducer carries a Reducer_Error.
Failure :: enum u8 {
	None,
	Reducer,
	Out_Of_Memory,
	Generation_Exhausted,
	Geometry, // a geometry helper reported a status other than Ok
	Invalid_Input, // a document or catalog failed typed-boundary validation
	Stale_Generation, // a gesture commit captured a generation that is no longer current
}

// Owned by the result that carries it (see Batch_Result). Candidate strings are copies.
Reducer_Error :: struct {
	code:       Error_Code,
	op_index:   Maybe(int),
	field:      Maybe(string),
	message:    string,
	candidates: []string,
}

// Static wire names, in Rust's snake_case.
error_code_name :: proc(c: Error_Code) -> string {
	switch c {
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
