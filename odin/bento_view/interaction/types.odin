package bento_interaction

// Public value types: status, identities, caller content, measured slots, events and effects.

import "base:runtime"
import bg "../../bento_grid"

#assert(size_of(int) == 8, "bento_view assumes 64-bit int")

Status :: enum u8 {
	Ok,
	Bad_Argument, // nil owner, zero capacity or a nonfinite input
	Not_Ready, // the owner is not initialized
	Invalid_Input, // text is not UTF-8, a length is out of range, a dimension is not finite
	Capacity, // more panels than the catalog capacity, or a size beyond limits
	Allocation_Failed,
	Duplicate_Key, // two children of one scope share an id
	Unknown_Id,
	Grid_Failed, // the public grid refused; see View.last_grid
	Exhausted, // a counter ceiling was reached; never wrapped
	Overflow, // effect storage would overflow
	Stale, // an event identity did not match live state
	Busy,
}

// ---------------------------------------------------------------------------
// Identity

Scope :: enum u8 {
	Toolbar,
	Panel,
}

Role :: enum u8 {
	Grip,
	Hide,
	Toggle,
	Pill,
	Header_Button,
	Sidebar_Toggle,
	Icon_Button,
	Icon_Label_Button,
	Chip_Remove,
	Chip_Add,
}

// Key identifies one interactive child by value: scope, optional panel id, role and a
// stable local id. Zero and the maximum u64 are valid ids.
Key :: struct {
	scope:     Scope,
	has_panel: bool,
	panel:     u64,
	role:      Role,
	local:     u64,
}

// ---------------------------------------------------------------------------
// Caller content

Item_Kind :: enum u8 {
	Toggle,
	Pill,
	Header_Button,
	Sidebar_Toggle,
	Icon_Button,
	Icon_Label_Button,
	Badge,
	Chip,
	Add_Chip,
	Stat_Tile,
	Spinner,
	Label,
	Icon_Glyph,
}

// Tone selects a themed color for badges, labels and glyphs; Custom uses Item.color.
Tone :: enum u8 {
	Default,
	Accent,
	Positive,
	Warning,
	Critical,
	Muted,
}

Item :: struct {
	kind:        Item_Kind,
	id:          u64, // stable and unique within the scope (panel or toolbar)
	label:       string, // arbitrary UTF-8; for Stat_Tile the value is `label`
	title:       string, // Stat_Tile caption (small, muted)
	detail:      string, // optional second line (Stat_Tile detail); empty means absent
	description: string, // tooltip text; empty means none
	icon:        Icon,
	selected:    bool, // active / checked
	disabled:    bool,
	compact:     bool, // Toggle: 30x17
	collapsed:   bool, // Sidebar_Toggle: left fill omitted
	removable:   bool, // Chip: show the remove action
	tone:        Tone,
	has_color:   bool,
	color:       Hsla,
	has_target:  bool, // the key's panel id (chip lists address panels)
	target:      u64,
	width:       f32, // 0 selects the intrinsic width
	min_height:  f32, // Spinner
	phase:       f32, // Spinner angle in radians
}

Panel :: struct {
	id:           u64,
	height:       f32, // design height handed to the grid
	title:        string,
	subtitle:     string,
	has_subtitle: bool,
	items:        []Item,
}

Content :: struct {
	panels:  []Panel,
	toolbar: []Item,
	rows:    bg.Raw_Rows, // saved arrangement, normalized by grid_load
	hidden:  []u64,
}

// ---------------------------------------------------------------------------
// Metrics

View_Metrics :: struct {
	width, height:    f32, // window logical size
	scale:            f32, // device pixels per logical point
	margin:           f32,
	min_column_width: f32,
	column_gap:       f32,
	row_gap:          f32,
	force_single:     bool,
}

DEFAULT_MARGIN :: f32(16)
TOOLBAR_GAP :: f32(10)
SCROLL_LINE :: f32(16)

Config :: struct {
	max_panels:    int,
	counter_limit: u64, // grid counter ceiling; 0 means max(u64)
}

// ---------------------------------------------------------------------------
// Measurement

Font :: enum u8 {
	Xs, // 12 on 16
	Xs_Semibold,
	Lg_Semibold, // 18 on 28
}

font_size :: proc(f: Font) -> f32 {
	switch f {
	case .Xs, .Xs_Semibold:
		return 12
	case .Lg_Semibold:
		return 18
	}
	return 12
}

font_line_height :: proc(f: Font) -> f32 {
	switch f {
	case .Xs, .Xs_Semibold:
		return 16
	case .Lg_Semibold:
		return 28
	}
	return 16
}

font_bold :: proc(f: Font) -> bool {
	return f != .Xs
}

// Measurer answers with the font that is drawn. fit returns the byte length of the longest
// prefix, ending at a composed character boundary, whose width is at most max_width.
Measurer :: struct {
	user:  rawptr,
	width: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32,
	fit:   proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int,
}

// ---------------------------------------------------------------------------
// Measured geometry

Str :: struct {
	off, len: u32,
}

Align :: enum u8 {
	Left,
	Center,
	Right,
}

Slot_Kind :: enum u8 {
	Grip,
	Hide,
	Header, // inert title and subtitle
	Toggle,
	Pill,
	Header_Button,
	Sidebar_Toggle,
	Icon_Button,
	Icon_Label_Button,
	Badge,
	Chip_Body,
	Chip_Remove,
	Add_Chip,
	Stat_Tile,
	Spinner,
	Label,
	Icon_Glyph,
}

// Text_Place is one measured text field: the source bytes, how many are shown, whether an
// ellipsis follows, and the line box to center the glyphs in.
Text_Place :: struct {
	src:      Str,
	shown:    u32,
	ellipsis: bool,
	box:      Rect, // content or screen space like the owning slot
	font:     Font,
	align:    Align,
}

MAX_TEXTS :: 3

Slot :: struct {
	kind:        Slot_Kind,
	key:         Key, // meaningful when interactive
	interactive: bool, // can be hit and focused (when enabled)
	enabled:     bool,
	rect:        Rect,
	clip:        Rect, // allocated slot ∩ card ∩ parent clips (same space as rect)
	icon:        Icon,
	icon_rect:   Rect,
	item:        i32, // Item_Rec index, -1 for panel chrome
	panel:       i32, // catalog panel index, -1 for the toolbar
	ntext:       u8,
	texts:       [MAX_TEXTS]Text_Place,
}

// Panel_Layout is one visible card in a draw bank. A placeholder has no slots.
Panel_Layout :: struct {
	id:          u64,
	panel:       i32,
	cell:        Rect, // content space
	placeholder: bool,
	first:       int,
	count:       int,
}

// ---------------------------------------------------------------------------
// Events and effects

Pointer_Kind :: enum u8 {
	Enter,
	Leave,
	Move,
	Down,
	Drag,
	Up,
}

Pointer_Event :: struct {
	kind: Pointer_Kind,
	x, y: f64,
}

Scroll_Event :: struct {
	x, y:    f64,
	dx, dy:  f64,
	precise: bool,
}

Key_Code :: enum u8 {
	Other,
	Tab,
	Space,
	Return,
	Escape,
	Up,
	Down,
	Left,
	Right,
}

Key_Event :: struct {
	code:      Key_Code,
	shift:     bool,
	is_repeat: bool,
	down:      bool, // false: key up
}

Focus_Event :: struct {
	active: bool,
}

// Cancel releases capture, press and hover (close, blur).
Cancel_Event :: struct {}

Event :: union {
	Pointer_Event,
	Scroll_Event,
	Key_Event,
	Focus_Event,
	Cancel_Event,
}

Cancel_Reason :: enum u8 {
	None,
	Escape,
	Released_Outside,
	No_Target,
	Focus_Lost,
	Wheel,
	Resize,
	Content_Changed,
	Closed,
	Grid_Rejected,
}

Effect_Kind :: enum u8 {
	None,
	Activated, // an enabled control fired; flag carries the intended new state
	Chip_Remove, // id is the chip's panel (or local id)
	Chip_Add,
	Hide_Panel, // id is the panel
	Drag_Started,
	Drag_Committed, // flag: the arrangement changed
	Drag_Cancelled,
	Hover_Changed, // key valid when flag
	Focus_Changed,
	Scrolled, // value is the new offset
}

// Effect carries identifiers and intended changes, never child indices.
Effect :: struct {
	kind:     Effect_Kind,
	key:      Key,
	id:       u64,
	flag:     bool,
	value:    f32,
	modality: bg.Modality,
	reason:   Cancel_Reason,
}

// MAX_EFFECTS bounds the effects of one dispatch. The deepest dispatch emits hover, focus,
// a drag cancel, an activation and a scroll, so capacity is checked before any mutation.
MAX_EFFECTS :: 12

Result :: struct {
	status:   Status, // view-level status
	grid:     bg.Status, // status of the last public grid call made by the dispatch
	changed:  bool, // the grid outcome's changed flag
	consumed: bool,
	redraw:   bool,
	effects:  []Effect, // borrowed until the next dispatch
}

// ---------------------------------------------------------------------------
// Capture

Capture_Kind :: enum u8 {
	Idle,
	Armed, // a control is pressed and awaits its release
	Pointer_Drag,
	Keyboard_Drag,
}

Capture :: struct {
	kind:       Capture_Kind,
	key:        Key, // Armed: the pressed control; drags: the grip
	token:      u64,
	dragged:    u64,
	anchor:     u64, // keyboard drag: the last navigated anchor
	has_anchor: bool,
	point:      [2]f32, // pointer drag: the real pointer, screen space
	seq:        u64, // capture sequence, never wrapped
	rev:        u64, // grid revision observed when the drag began
}

// ---------------------------------------------------------------------------
// Tooltip

Tooltip :: struct {
	active: bool,
	rect:   Rect, // screen space, inside the window
	text:   Str,
	key:    Key,
}

// ---------------------------------------------------------------------------
// Snapshot (read-only, borrowed until the next successful mutation or destroy)

Snapshot :: struct {
	theme:       Bento_Theme,
	icon_theme:  Icon_Theme,
	metrics:     View_Metrics,
	suspended:   bool,
	viewport:    Rect, // screen space
	toolbar:     Rect, // screen space
	scroll:      f32,
	max_scroll:  f32,
	origin:      [2]f32, // screen = origin + content, scroll already applied
	tool_slots:  []Slot, // screen space
	panels:      []Panel_Layout, // draw bank, paint order
	slots:       []Slot, // content space
	dragging:    bool,
	dragged:     u64,
	modality:    bg.Modality,
	has_target:  bool,
	has_ghost:   bool,
	ghost:       Rect, // screen space, positioned by the real pointer
	focus:       Key,
	has_focus:   bool,
	focus_visible: bool,
	hover:       Key,
	has_hover:   bool,
	pointer_cursor: bool, // an enabled interactive control is hovered: show a pointing hand
	pressed:     Key,
	has_pressed: bool,
	tooltip:     Tooltip,
	spinner_phase: f32,
	stamp:       u64, // changes whenever anything visible changes
	grid_revision: u64,
	narrow:      bool,
	height:      f32, // committed content height
}

Stats :: struct {
	layouts:      u64,
	events:       u64,
	grid_calls:   u64,
	focus_repairs: u64,
	cancels:      u64,
	measure_calls: u64,
}

// Layout_Stamp is everything a layout depends on.
Layout_Stamp :: struct {
	content_rev:  u64,
	metrics_rev:  u64,
	grid_rev:     u64,
	scale:        f32,
	scroll:       f32,
	preview_token: u64,
	preview_has:  bool,
	preview_target: bg.Placement,
}

Allocator :: runtime.Allocator
