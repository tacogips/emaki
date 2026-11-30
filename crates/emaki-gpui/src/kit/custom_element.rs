//! Custom embedded content contract; see design-gpui-port.md §3.7.
use gpui::{AnyElement, App, IntoElement, ParentElement, Window, div};
use std::{cell::RefCell, collections::HashMap, rc::Rc};

pub trait CustomElementRenderer: 'static {
    fn render(&self, kind: &str, payload: &str, window: &mut Window, cx: &mut App) -> AnyElement;
}
#[derive(Clone, Default)]
pub struct CustomElementRegistry {
    renderers: Rc<RefCell<HashMap<String, Rc<dyn CustomElementRenderer>>>>,
}
impl CustomElementRegistry {
    pub fn register(&self, kind: impl Into<String>, renderer: Rc<dyn CustomElementRenderer>) {
        self.renderers.borrow_mut().insert(kind.into(), renderer);
    }
    pub fn render_or_placeholder(
        &self,
        kind: &str,
        payload: &str,
        window: &mut Window,
        cx: &mut App,
    ) -> AnyElement {
        let renderer = self.renderers.borrow().get(kind).cloned();
        match renderer {
            Some(renderer) => renderer.render(kind, payload, window, cx),
            None => div()
                .child(format!("Unsupported element: {kind}"))
                .into_any_element(),
        }
    }
}
