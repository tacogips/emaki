//! Nodetto-style interactive vector drawing canvas model (`proofs/Emaki/Canvas.lean`).
//! Supports freehand strokes, rectangles, ellipses, lines, arrows, text labels,
//! camera pan/zoom, hit-testing, undo/redo, and SVG export.

use crate::palette::Rgba;

#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Pt {
    pub x: f32,
    pub y: f32,
}

impl Pt {
    pub const fn new(x: f32, y: f32) -> Self {
        Self { x, y }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BBox {
    pub min_x: f32,
    pub min_y: f32,
    pub max_x: f32,
    pub max_y: f32,
}

impl BBox {
    pub fn from_corners(a: Pt, b: Pt) -> Self {
        Self {
            min_x: a.x.min(b.x),
            min_y: a.y.min(b.y),
            max_x: a.x.max(b.x),
            max_y: a.y.max(b.y),
        }
    }

    pub fn contains(self, p: Pt, pad: f32) -> bool {
        p.x >= self.min_x - pad
            && p.x <= self.max_x + pad
            && p.y >= self.min_y - pad
            && p.y <= self.max_y + pad
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DrawTool {
    Select,
    Pen,
    Rect,
    Ellipse,
    Line,
    Arrow,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ShapeKind {
    Freehand(Vec<Pt>),
    Rect {
        a: Pt,
        b: Pt,
    },
    Ellipse {
        a: Pt,
        b: Pt,
    },
    Line {
        a: Pt,
        b: Pt,
    },
    Arrow {
        a: Pt,
        b: Pt,
    },
    Text {
        origin: Pt,
        w: f32,
        h: f32,
        label: String,
    },
}

impl ShapeKind {
    pub fn bbox(&self) -> Option<BBox> {
        match self {
            Self::Freehand(pts) => {
                let first = *pts.first()?;
                let mut b = BBox::from_corners(first, first);
                for &p in &pts[1..] {
                    b.min_x = b.min_x.min(p.x);
                    b.min_y = b.min_y.min(p.y);
                    b.max_x = b.max_x.max(p.x);
                    b.max_y = b.max_y.max(p.y);
                }
                Some(b)
            }
            Self::Rect { a, b }
            | Self::Ellipse { a, b }
            | Self::Line { a, b }
            | Self::Arrow { a, b } => Some(BBox::from_corners(*a, *b)),
            Self::Text { origin, w, h, .. } => Some(BBox {
                min_x: origin.x,
                min_y: origin.y,
                max_x: origin.x + *w,
                max_y: origin.y + *h,
            }),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Shape {
    pub id: u64,
    pub kind: ShapeKind,
    pub stroke: Rgba,
    pub fill: Option<Rgba>,
    pub stroke_width: f32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CanvasCamera {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
}

impl Default for CanvasCamera {
    fn default() -> Self {
        Self {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 1.0,
        }
    }
}

impl CanvasCamera {
    pub fn set_zoom(&mut self, zoom: f32) {
        self.zoom = zoom.clamp(0.2, 4.0);
    }

    pub fn world_to_screen(&self, p: Pt) -> Pt {
        Pt::new(
            (p.x - self.pan_x) * self.zoom,
            (p.y - self.pan_y) * self.zoom,
        )
    }

    pub fn screen_to_world(&self, p: Pt) -> Pt {
        Pt::new(p.x / self.zoom + self.pan_x, p.y / self.zoom + self.pan_y)
    }
}

/// Interactive Nodetto-style drawing canvas document (`Emaki.Canvas.CanvasDoc`).
#[derive(Debug, Clone)]
pub struct CanvasDoc {
    pub id: u64,
    pub title: String,
    pub tool: DrawTool,
    pub active_color: Rgba,
    pub stroke_width: f32,
    pub camera: CanvasCamera,
    pub selected_id: Option<u64>,
    shapes: Vec<Shape>,
    undo: Vec<Vec<Shape>>,
    redo: Vec<Vec<Shape>>,
    next_shape_id: u64,
}

/// A persisted canvas has invalid or exhausted shape IDs.
#[derive(Debug, PartialEq, Eq)]
pub enum RestoreError {
    DuplicateId(u64),
    IdSpaceExhausted,
}

impl CanvasDoc {
    pub fn restore(
        id: u64,
        title: String,
        camera: CanvasCamera,
        shapes: Vec<Shape>,
    ) -> Result<Self, RestoreError> {
        let mut ids = std::collections::BTreeSet::new();
        for shape in &shapes {
            if !ids.insert(shape.id) {
                return Err(RestoreError::DuplicateId(shape.id));
            }
        }
        let next_shape_id = ids
            .last()
            .copied()
            .unwrap_or(0)
            .checked_add(1)
            .ok_or(RestoreError::IdSpaceExhausted)?;
        let mut doc = Self::new(id, title);
        doc.camera = camera;
        doc.shapes = shapes;
        doc.next_shape_id = next_shape_id;
        Ok(doc)
    }

    pub fn new(id: u64, title: impl Into<String>) -> Self {
        Self {
            id,
            title: title.into(),
            tool: DrawTool::Pen,
            active_color: Rgba::from_u8(136, 192, 208, 255),
            stroke_width: 2.5,
            camera: CanvasCamera::default(),
            selected_id: None,
            shapes: Vec::new(),
            undo: Vec::new(),
            redo: Vec::new(),
            next_shape_id: 1,
        }
    }

    pub fn shapes(&self) -> &[Shape] {
        &self.shapes
    }

    pub fn add_shape(&mut self, kind: ShapeKind, fill: Option<Rgba>) -> u64 {
        self.undo.push(self.shapes.clone());
        self.redo.clear();
        let id = self.next_shape_id;
        self.next_shape_id += 1;
        self.shapes.push(Shape {
            id,
            kind,
            stroke: self.active_color,
            fill,
            stroke_width: self.stroke_width.max(1.0),
        });
        id
    }

    pub fn delete_shape(&mut self, id: u64) -> bool {
        if !self.shapes.iter().any(|s| s.id == id) {
            return false;
        }
        self.undo.push(self.shapes.clone());
        self.redo.clear();
        self.shapes.retain(|s| s.id != id);
        if self.selected_id == Some(id) {
            self.selected_id = None;
        }
        true
    }

    pub fn clear(&mut self) {
        if self.shapes.is_empty() {
            return;
        }
        self.undo.push(self.shapes.clone());
        self.redo.clear();
        self.shapes.clear();
        self.selected_id = None;
    }

    pub fn undo(&mut self) -> bool {
        let Some(prev) = self.undo.pop() else {
            return false;
        };
        self.redo.push(std::mem::replace(&mut self.shapes, prev));
        true
    }

    pub fn redo(&mut self) -> bool {
        let Some(next) = self.redo.pop() else {
            return false;
        };
        self.undo.push(std::mem::replace(&mut self.shapes, next));
        true
    }

    /// Hit-test topmost shape containing world point `pt`.
    pub fn hit_test(&self, pt: Pt) -> Option<u64> {
        self.shapes.iter().rev().find_map(|s| {
            let b = s.kind.bbox()?;
            b.contains(pt, 0.0).then_some(s.id)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canvas_restore_ids() {
        let mut source = CanvasDoc::new(1, "source");
        for _ in 0..7 {
            source.add_shape(ShapeKind::Freehand(vec![]), None);
        }
        let shapes = vec![source.shapes()[2].clone(), source.shapes()[6].clone()];
        let mut restored =
            CanvasDoc::restore(1, "restored".into(), source.camera, shapes.clone()).unwrap();
        assert_eq!(restored.add_shape(ShapeKind::Freehand(vec![]), None), 8);
        assert_eq!(
            CanvasDoc::restore(
                1,
                String::new(),
                source.camera,
                vec![shapes[0].clone(), shapes[0].clone()]
            )
            .unwrap_err(),
            RestoreError::DuplicateId(3)
        );
        let mut max_shape = shapes[0].clone();
        max_shape.id = u64::MAX;
        assert_eq!(
            CanvasDoc::restore(1, String::new(), source.camera, vec![max_shape]).unwrap_err(),
            RestoreError::IdSpaceExhausted
        );
        let mut empty = CanvasDoc::restore(1, String::new(), source.camera, vec![]).unwrap();
        assert_eq!(empty.add_shape(ShapeKind::Freehand(vec![]), None), 1);
    }

    #[test]
    fn hit_test_excludes_outside_bbox() {
        let mut doc = CanvasDoc::new(1, "test");
        let id = doc.add_shape(
            ShapeKind::Rect {
                a: Pt::new(0.0, 0.0),
                b: Pt::new(10.0, 10.0),
            },
            None,
        );
        assert_eq!(doc.hit_test(Pt::new(10.0, 5.0)), Some(id));
        assert_eq!(doc.hit_test(Pt::new(12.0, 5.0)), None);
    }

    #[test]
    fn canvas_add_hit_test_and_undo_redo() {
        let mut c = CanvasDoc::new(1, "Sketch");
        let id = c.add_shape(
            ShapeKind::Rect {
                a: Pt::new(10.0, 10.0),
                b: Pt::new(100.0, 60.0),
            },
            None,
        );
        assert_eq!(c.hit_test(Pt::new(50.0, 30.0)), Some(id));
        assert_eq!(c.hit_test(Pt::new(200.0, 200.0)), None);
        assert!(c.undo());
        assert!(c.shapes().is_empty());
        assert!(c.redo());
        assert_eq!(c.shapes().len(), 1);
    }
}
