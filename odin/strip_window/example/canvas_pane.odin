#+build darwin
package emaki_strip_window_example

// A graphical pane: a drawing.Canvas_Doc edited through drawing_input and painted by
// drawing_view through the host's typed custom operation (prepare while the document borrow
// is valid, encode into the shared encoder, retire after the slot's completion). The host
// itself never imports drawing or drawing_view.

import "base:runtime"
import d "../../drawing"
import gin "../../drawing_input"
import v "../../drawing_view"
import sw ".."
import gm "../../../vendor/gekko/metal"
import paths "../../../vendor/gekko/paths"
import gtext "../../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"

CANVAS_OPS :: 4
CANVAS_BG :: [4]f32{0.09, 0.11, 0.15, 1}

Op_Slot :: struct {
	owner: ^Canvas_Pane,
	frame: v.Frame,
	sub:   v.Submission,
	busy:  bool,
}

Canvas_Pane :: struct {
	allocator:    runtime.Allocator,
	doc:          d.Canvas_Doc,
	ctrl:         gin.Controller,
	pp:           paths.Painter,
	tp:           ^gtext.Painter,
	renderer:     ^gm.Renderer,
	ops:          [CANVAS_OPS]Op_Slot,
	ready:        bool,
	has_pp:       bool,
	tier:         sw.Tier,
	focused:      bool,
	visibility:   int, // visibility callbacks seen
	layouts:      int,
	draws:        int,
	events:       int,
	synthetic:    int,
	cancels:      int,
}

canvas_pane_new :: proc(renderer: ^gm.Renderer, tp: ^gtext.Painter, allocator := context.allocator) -> ^Canvas_Pane {
	p := new(Canvas_Pane, allocator)
	if p == nil {
		return nil
	}
	p.allocator = allocator
	p.tp = tp
	p.renderer = renderer
	for i in 0 ..< CANVAS_OPS {
		p.ops[i].owner = p
	}
	if d.canvas_init(&p.doc, 1, "canvas", allocator) != .None {
		free(p, allocator)
		return nil
	}
	if gin.init(&p.ctrl, &p.doc, true, allocator) != .None {
		d.canvas_destroy(&p.doc)
		free(p, allocator)
		return nil
	}
	if renderer != nil {
		if paths.painter_init(&p.pp, renderer) != .None {
			gin.destroy(&p.ctrl)
			d.canvas_destroy(&p.doc)
			free(p, allocator)
			return nil
		}
		p.has_pp = true
	}
	p.doc.tool = .Rect
	p.ready = true
	return p
}

canvas_shapes :: proc(p: ^Canvas_Pane) -> int {
	return len(d.shapes(&p.doc))
}

canvas_ops :: proc() -> sw.Pane_Ops {
	return sw.Pane_Ops {
		visibility = canvas_visibility,
		layout = canvas_layout,
		draw = canvas_draw,
		focus = canvas_focus,
		event = canvas_event,
		destroy = canvas_destroy,
	}
}

canvas_visibility :: proc(id: sw.Pane_Id, user: rawptr, tier: sw.Tier) {
	p := (^Canvas_Pane)(user)
	p.tier = tier
	p.visibility += 1
}

canvas_layout :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement) {
	p := (^Canvas_Pane)(user)
	p.layouts += 1
	b := gin.Bounds {
		origin = {0, 0},
		size   = {f32(pl.bounds.width), f32(pl.bounds.height)},
	}
	_ = gin.dispatch(&p.ctrl, gin.Set_Bounds{bounds = d.Opt(gin.Bounds){present = true, value = b}})
}

canvas_focus :: proc(id: sw.Pane_Id, user: rawptr, active: bool) {
	p := (^Canvas_Pane)(user)
	p.focused = active
}

op_prepare :: proc(user: rawptr, viewport, clip: sw.Rect, target: paths.Target) -> bool {
	s := (^Op_Slot)(user)
	p := s.owner
	pv, has := gin.preview(&p.ctrl)
	pvp: ^gin.Preview
	if has {
		pvp = &pv
	}
	in_ := v.Prepare_Input {
		doc      = &p.doc,
		preview  = pvp,
		camera   = p.doc.camera,
		viewport = viewport,
		clip     = clip,
		target   = target,
	}
	painters := v.Painters {
		renderer      = p.renderer,
		paths_painter = &p.pp,
		text_painter  = p.tp,
	}
	return v.frame_prepare(&s.frame, painters, in_, p.allocator) == .None
}

op_encode :: proc(user: rawptr, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, target: paths.Target) -> bool {
	s := (^Op_Slot)(user)
	sub, err := v.frame_encode(&s.frame, enc, attachment, target)
	s.sub = sub // a returned submission is a debt even when err is set
	return err == .None
}

op_retire :: proc(user: rawptr) {
	s := (^Op_Slot)(user)
	if s.sub.frame != nil {
		_ = v.frame_done(s.sub)
		s.sub = {}
	}
	s.busy = false
}

canvas_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	p := (^Canvas_Pane)(user)
	p.draws += 1
	_ = sw.canvas_fill(c, pl.bounds, CANVAS_BG)
	if !p.has_pp {
		return .Ok
	}
	slot: ^Op_Slot
	for i in 0 ..< CANVAS_OPS {
		if !p.ops[i].busy {
			slot = &p.ops[i]
			break
		}
	}
	if slot == nil {
		return .Failed
	}
	slot.busy = true
	op := sw.Custom_Op {
		user    = slot,
		prepare = op_prepare,
		encode  = op_encode,
		retire  = op_retire,
	}
	if !sw.canvas_custom(c, op) {
		slot.busy = false
		return .Failed
	}
	return .Ok
}

reply_of :: proc(r: gin.Result, capture: sw.Capture_Request) -> sw.Reply {
	return sw.Reply{handled = true, damage = r.events != {}, capture = capture}
}

canvas_event :: proc(id: sw.Pane_Id, user: rawptr, e: sw.Event) -> sw.Reply {
	p := (^Canvas_Pane)(user)
	p.events += 1
	switch ev in e {
	case sw.Pointer_Event:
		if ev.source == .Synthetic {
			p.synthetic += 1
		}
		pt := d.Pt{f32(ev.local[0]), f32(ev.local[1])}
		token := gin.state(&p.ctrl).left
		switch ev.phase {
		case .Down:
			if ev.button != .Left || ev.source == .Synthetic {
				return {}
			}
			return reply_of(gin.dispatch(&p.ctrl, gin.Down{button = .Left, position = pt}), .Acquire)
		case .Move:
			if token == 0 {
				return {}
			}
			return reply_of(gin.dispatch(&p.ctrl, gin.Move{capture = token, position = pt}), .None)
		case .Up:
			if token == 0 {
				return {}
			}
			return reply_of(gin.dispatch(&p.ctrl, gin.Up{button = .Left, capture = token, position = pt}), .Release)
		}
	case sw.Key_Event:
		if .Command in ev.mods && ev.code == 6 { // Z
			action := gin.Action.Redo if .Shift in ev.mods else gin.Action.Undo
			return reply_of(gin.dispatch(&p.ctrl, gin.Toolbar{action = action}), .None)
		}
	case sw.Text_Event:
		tool: d.Draw_Tool
		switch ev.text {
		case "0":
			tool = .Select
		case "1":
			tool = .Pen
		case "2":
			tool = .Rect
		case "3":
			tool = .Ellipse
		case "4":
			tool = .Line
		case "5":
			tool = .Arrow
		case:
			return {}
		}
		return reply_of(gin.dispatch(&p.ctrl, gin.Set_Tool{tool = tool}), .None)
	case sw.Cancel_Event:
		p.cancels += 1
		return reply_of(gin.dispatch(&p.ctrl, gin.Cancel{}), .None)
	case sw.Wheel_Event:
	}
	return {}
}

canvas_destroy :: proc(id: sw.Pane_Id, user: rawptr) {
	p := (^Canvas_Pane)(user)
	for i in 0 ..< CANVAS_OPS {
		_ = v.frame_destroy(&p.ops[i].frame)
	}
	if p.has_pp {
		paths.painter_destroy(&p.pp)
	}
	gin.destroy(&p.ctrl)
	d.canvas_destroy(&p.doc)
	a := p.allocator
	free(p, a)
}
