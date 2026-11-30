//! Custom embedded content contract; see design-gpui-port.md §3.7.
use gpui::{AnyElement, App, EntityId, IntoElement, ParentElement, Window, div};
use std::{cell::RefCell, collections::HashMap, rc::Rc};

use super::pdf_embed::host_embeds::EmbedKey;

#[derive(Clone, Copy, Debug)]
pub struct CustomElementCtx {
    pub host: EntityId,
    pub document_rev: u64,
    pub element_id: u64,
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Renderer;

    impl CustomElementRenderer for Renderer {
        fn render(
            &self,
            _kind: &str,
            _payload: &str,
            _window: &mut Window,
            _cx: &mut App,
        ) -> AnyElement {
            div().into_any_element()
        }
    }

    #[test]
    fn custom_element_registry_deduplicates_and_routes_by_kind() {
        let registry = CustomElementRegistry::default();
        let pdf: Rc<dyn CustomElementRenderer> = Rc::new(Renderer);
        let chart: Rc<dyn CustomElementRenderer> = Rc::new(Renderer);
        registry.register("pdf-page", Rc::clone(&pdf));
        registry.register("pdf-book", Rc::clone(&pdf));
        registry.register("chart", Rc::clone(&chart));

        assert_eq!(registry.distinct_renderers().len(), 2);
        let renderers = registry.renderers.borrow();
        assert!(Rc::ptr_eq(&renderers["pdf-page"], &pdf));
        assert!(Rc::ptr_eq(&renderers["pdf-book"], &pdf));
        assert!(Rc::ptr_eq(&renderers["chart"], &chart));
    }
}

pub struct HostDocument {
    pub host: EntityId,
    pub document_rev: u64,
    pub live: Vec<EmbedKey>,
}

pub trait CustomElementRenderer: 'static {
    fn render(&self, kind: &str, payload: &str, window: &mut Window, cx: &mut App) -> AnyElement;

    fn render_element(
        &self,
        _ctx: CustomElementCtx,
        kind: &str,
        payload: &str,
        window: &mut Window,
        cx: &mut App,
    ) -> AnyElement {
        self.render(kind, payload, window, cx)
    }

    fn host_document(&self, _doc: &HostDocument, _cx: &mut App) {}

    fn release_host(&self, _host: EntityId, _cx: &mut App) {}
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

    pub fn render_element_or_placeholder(
        &self,
        ctx: CustomElementCtx,
        kind: &str,
        payload: &str,
        window: &mut Window,
        cx: &mut App,
    ) -> AnyElement {
        let renderer = self.renderers.borrow().get(kind).cloned();
        match renderer {
            Some(renderer) => renderer.render_element(ctx, kind, payload, window, cx),
            None => div()
                .child(format!("Unsupported element: {kind}"))
                .into_any_element(),
        }
    }

    pub(crate) fn distinct_renderers(&self) -> Vec<Rc<dyn CustomElementRenderer>> {
        let mut distinct = Vec::new();
        for renderer in self.renderers.borrow().values() {
            if !distinct.iter().any(|other| Rc::ptr_eq(other, renderer)) {
                distinct.push(Rc::clone(renderer));
            }
        }
        distinct
    }

    pub fn notify_host_document(&self, doc: &HostDocument, cx: &mut App) {
        for renderer in self.distinct_renderers() {
            renderer.host_document(doc, cx);
        }
    }

    pub fn release_host(&self, host: EntityId, cx: &mut App) {
        for renderer in self.distinct_renderers() {
            renderer.release_host(host, cx);
        }
    }
}
