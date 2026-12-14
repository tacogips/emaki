#![allow(dead_code)]
mod canvas;
mod palette;
use canvas::{CanvasCamera, CanvasDoc, DrawTool, Pt, ShapeKind};

// Substitute only the GPUI event containers and notification sink.
type Pixels = f32;
#[derive(Clone, Copy)]
struct Point<T> { x: T, y: T }
type Bounds<T> = Point<T>;
impl Point<f32> {
    fn left(self) -> f32 { self.x }
    fn top(self) -> f32 { self.y }
}
struct MouseDownEvent { position: Point<Pixels> }
type MouseMoveEvent = MouseDownEvent;
type MouseUpEvent = MouseDownEvent;
struct FocusHandle;
struct Window;
impl Window { fn focus(&mut self, _: &FocusHandle, _: &mut Context<DrawCanvasPart>) {} }
struct Context<T> { changes: usize, marker: std::marker::PhantomData<T> }
impl<T> Context<T> {
    fn notify(&mut self) {}
    fn emit(&mut self, _: DrawCanvasEvent) { self.changes += 1; }
}
include!("handlers.rs");

fn main() {
    let tools = [DrawTool::Select, DrawTool::Pen, DrawTool::Rect, DrawTool::Ellipse, DrawTool::Line, DrawTool::Arrow];
    for seed in 0..864usize {
        let mut doc = CanvasDoc::new(1, "描画");
        doc.tool = tools[seed%6];
        doc.camera = CanvasCamera {pan_x: -3., pan_y: 2., zoom: [0.5,1.,2.][seed/6%3]};
        doc.add_shape(ShapeKind::Rect {a: Pt::new(-5.,0.), b: Pt::new(32.,35.)}, None);
        let mut state = DrawCanvasPart {doc, editable: seed/18%2 == 0, focus: FocusHandle,
            bounds: Some(Point{x: 8., y: 16.}), start: None, current: None, path: vec![], pan: None};
        let mut cx = Context{changes:0, marker:std::marker::PhantomData};
        let event = |x,y| MouseDownEvent{position: Point{x,y}};
        let start = event(20.,28.);
        state.down(&start, &mut Window, &mut cx);
        let mode = seed/36%4;
        if mode > 0 {state.moved(&event(25.,31.), &mut Window, &mut cx);}
        if mode == 2 {state.moved(&event(25.,31.), &mut Window, &mut cx);}
        if mode == 3 {state.set_editable(false);}
        let (x,y) = [(20.,28.),(20.,33.),(32.,28.),(25.,31.),(10.,18.),(40.,56.)][seed/144];
        let end = event(x,y);
        state.up(&end, &mut Window, &mut cx);
        state.up(&end, &mut Window, &mut cx);
        let doc = &mut state.doc;
        print!("{} {} {} {}",seed,cx.changes,doc.selected_id.unwrap_or(0),doc.shapes().len());
        if let Some(s) = doc.shapes().get(1) {
            let pts = match &s.kind {
                ShapeKind::Freehand(v) => v.clone(),
                ShapeKind::Rect{a,b} | ShapeKind::Ellipse{a,b} | ShapeKind::Line{a,b}
                | ShapeKind::Arrow{a,b} => vec![*a,*b],
                _ => unreachable!(),
            };
            print!(" {} {} {}",s.id,s.fill.map_or(0,|c|c.a.to_bits()),pts.len());
            for p in pts {print!(" {} {}",p.x.to_bits(),p.y.to_bits());}
        }
        println!();
    }
}
