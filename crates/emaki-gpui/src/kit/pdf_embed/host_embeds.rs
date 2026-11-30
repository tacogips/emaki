//! Revision-scoped, display-independent embed lifecycle bookkeeping.

use std::collections::{HashMap, HashSet, VecDeque};

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct EmbedKey {
    pub element_id: u64,
    pub kind: String,
    pub payload: String,
}

pub const TOMBSTONE_LIMIT: usize = 16;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EmbedEffect {
    Retire(EmbedKey),
    Hide(EmbedKey),
    Show(EmbedKey),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lookup {
    Live,
    MayCreate,
    Stale,
}

pub struct HostEmbeds<S> {
    rev: Option<u64>,
    reported: HashSet<EmbedKey>,
    reported_ids: HashSet<u64>,
    live: HashMap<EmbedKey, S>,
    tombstones: VecDeque<(EmbedKey, S)>,
    visible: bool,
}

impl<S> Default for HostEmbeds<S> {
    fn default() -> Self {
        Self::new()
    }
}

impl<S> HostEmbeds<S> {
    pub fn new() -> Self {
        Self {
            rev: None,
            reported: HashSet::new(),
            reported_ids: HashSet::new(),
            live: HashMap::new(),
            tombstones: VecDeque::new(),
            visible: true,
        }
    }

    pub fn host_document(&mut self, rev: u64, live: &[EmbedKey]) -> Vec<(EmbedEffect, Option<S>)> {
        if self.rev.is_some_and(|current| rev < current) {
            return Vec::new();
        }
        let mut effects = Vec::new();
        if self.rev.is_some_and(|current| rev > current) {
            effects.extend(
                self.live
                    .drain()
                    .map(|(key, state)| (EmbedEffect::Retire(key), Some(state))),
            );
            effects.extend(
                self.tombstones
                    .drain(..)
                    .map(|(key, state)| (EmbedEffect::Retire(key), Some(state))),
            );
            self.reported_ids.clear();
        }
        self.rev = Some(rev);
        self.reported = live.iter().cloned().collect();
        self.reported_ids
            .extend(live.iter().map(|key| key.element_id));

        let removed: Vec<_> = self
            .live
            .keys()
            .filter(|key| !self.reported.contains(*key))
            .cloned()
            .collect();
        for key in removed {
            if let Some(state) = self.live.remove(&key) {
                effects.push((EmbedEffect::Hide(key.clone()), None));
                self.tombstones.push_back((key, state));
            }
        }
        let mut index = 0;
        while index < self.tombstones.len() {
            if self.reported.contains(&self.tombstones[index].0) {
                if let Some((key, state)) = self.tombstones.remove(index) {
                    if self.visible {
                        effects.push((EmbedEffect::Show(key.clone()), None));
                    }
                    self.live.insert(key, state);
                }
            } else {
                index += 1;
            }
        }
        while self.tombstones.len() > TOMBSTONE_LIMIT {
            if let Some((key, state)) = self.tombstones.pop_front() {
                effects.push((EmbedEffect::Retire(key), Some(state)));
            }
        }
        effects
    }

    pub fn lookup(&self, rev: u64, key: &EmbedKey) -> Lookup {
        if let Some(current) = self.rev {
            if rev < current {
                return Lookup::Stale;
            }
            if rev == current {
                if self.live.contains_key(key) {
                    return Lookup::Live;
                }
                return if self.reported.contains(key)
                    || !self.reported_ids.contains(&key.element_id)
                {
                    Lookup::MayCreate
                } else {
                    Lookup::Stale
                };
            }
        }
        Lookup::MayCreate
    }

    pub fn insert(&mut self, key: EmbedKey, state: S) {
        self.live.insert(key, state);
    }

    pub fn get_mut(&mut self, key: &EmbedKey) -> Option<&mut S> {
        self.live.get_mut(key).or_else(|| {
            self.tombstones
                .iter_mut()
                .find(|(candidate, _)| candidate == key)
                .map(|(_, state)| state)
        })
    }

    pub fn set_visible(&mut self, visible: bool) -> Vec<EmbedKey> {
        self.visible = visible;
        self.live.keys().cloned().collect()
    }

    pub fn visible(&self) -> bool {
        self.visible
    }

    pub fn release(&mut self) -> Vec<S> {
        self.reported.clear();
        self.reported_ids.clear();
        self.rev = None;
        self.live
            .drain()
            .map(|(_, state)| state)
            .chain(self.tombstones.drain(..).map(|(_, state)| state))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(id: u64, payload: &str) -> EmbedKey {
        EmbedKey {
            element_id: id,
            kind: "pdf-page".into(),
            payload: payload.into(),
        }
    }

    #[test]
    fn host_embeds_revision_retires_and_first_mount_creates() {
        let mut host = HostEmbeds::new();
        let a = key(1, "a.pdf");
        let b = key(1, "b.pdf");
        assert!(host.host_document(1, std::slice::from_ref(&a)).is_empty());
        assert_eq!(host.lookup(1, &a), Lookup::MayCreate);
        host.insert(a.clone(), 42);
        assert_eq!(host.lookup(1, &a), Lookup::Live);
        assert_eq!(
            host.host_document(2, std::slice::from_ref(&b)),
            vec![(EmbedEffect::Retire(a.clone()), Some(42))]
        );
        assert_eq!(host.lookup(1, &a), Lookup::Stale);
        assert_eq!(host.lookup(2, &b), Lookup::MayCreate);
    }

    #[test]
    fn host_embeds_delete_undo_reuse_and_visibility() {
        let mut host = HostEmbeds::new();
        let a = key(1, "a.pdf");
        let b = key(1, "b.pdf");
        host.host_document(1, std::slice::from_ref(&a));
        host.insert(a.clone(), 7);
        assert_eq!(
            host.host_document(1, &[]),
            vec![(EmbedEffect::Hide(a.clone()), None)]
        );
        assert_eq!(host.lookup(1, &a), Lookup::Stale);
        assert_eq!(host.get_mut(&a), Some(&mut 7));
        host.set_visible(false);
        assert!(host.host_document(1, std::slice::from_ref(&a)).is_empty());
        assert_eq!(host.set_visible(true), vec![a.clone()]);
        host.host_document(1, &[]);
        assert_eq!(
            host.host_document(1, std::slice::from_ref(&a)),
            vec![(EmbedEffect::Show(a.clone()), None)]
        );
        host.host_document(1, &[]);
        host.host_document(1, std::slice::from_ref(&b));
        assert_eq!(host.lookup(1, &b), Lookup::MayCreate);
        host.insert(b, 8);
        let mut released = host.release();
        released.sort();
        assert_eq!(released, vec![7, 8]);
    }

    #[test]
    fn host_embeds_bound_clear_and_empty_revision() {
        let mut host = HostEmbeds::new();
        let keys: Vec<_> = (0..17).map(|id| key(id, "a.pdf")).collect();
        host.host_document(1, &keys);
        for (i, key) in keys.iter().enumerate() {
            host.insert(key.clone(), i);
        }
        let effects = host.host_document(1, &[]);
        assert_eq!(
            effects
                .iter()
                .filter(|(effect, _)| matches!(effect, EmbedEffect::Hide(_)))
                .count(),
            17
        );
        assert_eq!(
            effects
                .iter()
                .filter(|(effect, _)| matches!(effect, EmbedEffect::Retire(_)))
                .count(),
            1
        );
        let effects = host.host_document(1, &keys);
        assert_eq!(
            effects
                .iter()
                .filter(|(effect, _)| matches!(effect, EmbedEffect::Show(_)))
                .count(),
            16
        );
        assert_eq!(host.host_document(2, &[]).len(), 16);
    }
}
