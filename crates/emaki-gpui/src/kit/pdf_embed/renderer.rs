//! Revision-scoped PDF custom element renderer.
use super::host_embeds::{EmbedEffect, EmbedKey, HostEmbeds, Lookup};
use crate::kit::custom_element::{
    CustomElementCtx, CustomElementRegistry, CustomElementRenderer, HostDocument,
};
use emaki_page_core::PageHighlight;
use emaki_pdf_gpui::{
    cache::PageBitmapCache,
    embed::{EmbedOutcome, PdfBookEmbed, PdfPageEmbed, PdfSourceResolver, resolve_embed},
};
use gpui::{
    AnyElement, App, AppContext, Entity, EntityId, IntoElement, ParentElement, SharedString,
    Styled, Window, div,
};
use std::{cell::RefCell, collections::HashMap, rc::Rc};

enum EmbedSlot {
    Page(Entity<PdfPageEmbed>),
    Book(Entity<PdfBookEmbed>),
    Fallback(SharedString),
}
impl EmbedSlot {
    fn set_visible(&mut self, visible: bool, cx: &mut App) {
        match self {
            Self::Page(view) => view.update(cx, |view, cx| view.set_visible(visible, cx)),
            Self::Book(view) => view.update(cx, |view, cx| view.set_visible(visible, cx)),
            Self::Fallback(_) => {}
        }
    }
    fn element(&self) -> AnyElement {
        match self {
            Self::Page(view) => view.clone().into_any_element(),
            Self::Book(view) => view.clone().into_any_element(),
            Self::Fallback(message) => div().size_full().child(message.clone()).into_any_element(),
        }
    }
}

fn apply_effects<S>(
    host: &mut HostEmbeds<S>,
    effects: Vec<(EmbedEffect, Option<S>)>,
    mut visible: impl FnMut(&mut S, bool),
) {
    for (effect, retired) in effects {
        match effect {
            EmbedEffect::Retire(_) => drop(retired),
            EmbedEffect::Hide(key) => {
                if let Some(state) = host.get_mut(&key) {
                    visible(state, false);
                }
            }
            EmbedEffect::Show(key) => {
                if let Some(state) = host.get_mut(&key) {
                    visible(state, true);
                }
            }
        }
    }
}

pub struct PdfEmbedRenderer {
    resolver: Rc<dyn PdfSourceResolver>,
    cache: Entity<PageBitmapCache>,
    highlights: Rc<dyn Fn(u64) -> Vec<PageHighlight>>,
    hosts: RefCell<HashMap<EntityId, HostEmbeds<EmbedSlot>>>,
}
impl PdfEmbedRenderer {
    pub fn new(
        resolver: Rc<dyn PdfSourceResolver>,
        cache: Entity<PageBitmapCache>,
        highlights: Rc<dyn Fn(u64) -> Vec<PageHighlight>>,
    ) -> Self {
        Self {
            resolver,
            cache,
            highlights,
            hosts: RefCell::new(HashMap::new()),
        }
    }
    pub fn register(self: Rc<Self>, registry: &CustomElementRegistry) {
        let renderer: Rc<dyn CustomElementRenderer> = self;
        registry.register("pdf-page", renderer.clone());
        registry.register("pdf-book", renderer);
    }
    pub fn set_host_visible(&self, host: EntityId, visible: bool, cx: &mut App) {
        let mut hosts = self.hosts.borrow_mut();
        let state = hosts.entry(host).or_default();
        for key in state.set_visible(visible) {
            if let Some(slot) = state.get_mut(&key) {
                slot.set_visible(visible, cx);
            }
        }
    }
}
impl CustomElementRenderer for PdfEmbedRenderer {
    fn render(&self, _: &str, _: &str, _: &mut Window, _: &mut App) -> AnyElement {
        div()
            .size_full()
            .child("PDF embed needs a host context")
            .into_any_element()
    }
    fn render_element(
        &self,
        ctx: CustomElementCtx,
        kind: &str,
        payload: &str,
        window: &mut Window,
        cx: &mut App,
    ) -> AnyElement {
        let key = EmbedKey {
            element_id: ctx.element_id,
            kind: kind.into(),
            payload: payload.into(),
        };
        let mut hosts = self.hosts.borrow_mut();
        let host = hosts.entry(ctx.host).or_default();
        match host.lookup(ctx.document_rev, &key) {
            Lookup::Stale => div().size_full().into_any_element(),
            Lookup::Live => host.get_mut(&key).map_or_else(
                || div().size_full().into_any_element(),
                |slot| slot.element(),
            ),
            Lookup::MayCreate => {
                let mut slot = match resolve_embed(kind, payload, self.resolver.as_ref()) {
                    EmbedOutcome::Page { source, page, crop } => {
                        let highlights = (self.highlights)(source.source_id());
                        let view = cx.new(|cx| {
                            PdfPageEmbed::new(
                                source,
                                page,
                                crop,
                                self.cache.clone(),
                                ctx.element_id,
                                window,
                                cx,
                            )
                        });
                        view.update(cx, |view, _| view.set_highlights(highlights));
                        EmbedSlot::Page(view)
                    }
                    EmbedOutcome::Book {
                        source,
                        range,
                        view,
                    } => {
                        let highlights = (self.highlights)(source.source_id());
                        let entity = cx.new(|cx| {
                            PdfBookEmbed::new(
                                source,
                                range,
                                view,
                                self.cache.clone(),
                                ctx.element_id,
                                window,
                                cx,
                            )
                        });
                        entity.update(cx, |view, cx| view.set_highlights(highlights, cx));
                        EmbedSlot::Book(entity)
                    }
                    EmbedOutcome::Fallback(message) => EmbedSlot::Fallback(message.into()),
                };
                slot.set_visible(host.visible(), cx);
                let element = slot.element();
                host.insert(key, slot);
                element
            }
        }
    }
    fn host_document(&self, doc: &HostDocument, cx: &mut App) {
        let mut hosts = self.hosts.borrow_mut();
        let host = hosts.entry(doc.host).or_default();
        let effects = host.host_document(doc.document_rev, &doc.live);
        apply_effects(host, effects, |slot, visible| slot.set_visible(visible, cx));
    }
    fn release_host(&self, host: EntityId, _: &mut App) {
        self.hosts.borrow_mut().remove(&host);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{cell::Cell, rc::Rc};
    struct State {
        visibility: Rc<RefCell<Vec<bool>>>,
        drops: Rc<Cell<u32>>,
    }
    impl Drop for State {
        fn drop(&mut self) {
            self.drops.set(self.drops.get() + 1);
        }
    }
    #[test]
    fn pdf_embed_effects_hide_show_and_retire() {
        let key = EmbedKey {
            element_id: 1,
            kind: "pdf-page".into(),
            payload: "a.pdf#page=1".into(),
        };
        let mut host = HostEmbeds::new();
        let visibility = Rc::new(RefCell::new(Vec::new()));
        let drops = Rc::new(Cell::new(0));
        host.host_document(1, std::slice::from_ref(&key));
        host.insert(
            key.clone(),
            State {
                visibility: visibility.clone(),
                drops: drops.clone(),
            },
        );
        let effects = host.host_document(1, &[]);
        apply_effects(&mut host, effects, |s, v| s.visibility.borrow_mut().push(v));
        let effects = host.host_document(1, std::slice::from_ref(&key));
        apply_effects(&mut host, effects, |s, v| s.visibility.borrow_mut().push(v));
        assert_eq!(*visibility.borrow(), vec![false, true]);
        let effects = host.host_document(2, &[]);
        apply_effects(&mut host, effects, |s, v| s.visibility.borrow_mut().push(v));
        assert_eq!(drops.get(), 1);
    }
}
