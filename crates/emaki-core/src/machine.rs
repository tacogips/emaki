//! Explicit state-machine fencing tokens and inline-allocated effect lists.
//!
//! Adapted from Anomaly's `rune-core::machine` (MIT): timed states and async
//! requests carry an [`Attempt`] issued by [`Seq`] so stale timers or
//! out-of-order background replies are rejected cleanly without raw counters.

/// A fencing token for an async request, background render, or debounced timer.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Attempt(pub u64);

/// Monotonic generator of [`Attempt`] fencing tokens.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Seq(u64);

impl Seq {
    /// Issues the next fencing token.
    #[must_use]
    pub fn issue(&mut self) -> Attempt {
        self.0 = self.0.wrapping_add(1);
        Attempt(self.0)
    }

    /// The most recently issued fencing token.
    #[must_use]
    pub const fn current(self) -> Attempt {
        Attempt(self.0)
    }

    /// Returns `true` when `attempt` still matches the latest issued token.
    #[must_use]
    pub const fn is_current(self, attempt: Attempt) -> bool {
        self.0 == attempt.0
    }
}

/// Effects requested by a pure state transition. Up to two effects stay inline
/// without heap allocation.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum Effects<E> {
    #[default]
    None,
    One(E),
    Two(E, E),
    Many(Vec<E>),
}

impl<E> Effects<E> {
    #[must_use]
    pub const fn none() -> Self {
        Self::None
    }

    #[must_use]
    pub const fn one(e: E) -> Self {
        Self::One(e)
    }

    #[must_use]
    pub const fn two(a: E, b: E) -> Self {
        Self::Two(a, b)
    }

    #[must_use]
    pub const fn is_empty(&self) -> bool {
        match self {
            Self::None => true,
            Self::Many(effects) => effects.is_empty(),
            Self::One(_) | Self::Two(..) => false,
        }
    }

    /// Appends `e` in order.
    pub fn push(&mut self, e: E) {
        *self = match std::mem::take(self) {
            Self::None => Self::One(e),
            Self::One(a) => Self::Two(a, e),
            Self::Two(a, b) => Self::Many(vec![a, b, e]),
            Self::Many(mut v) => {
                v.push(e);
                Self::Many(v)
            }
        };
    }
}

impl<E> Extend<E> for Effects<E> {
    fn extend<I: IntoIterator<Item = E>>(&mut self, iter: I) {
        for e in iter {
            self.push(e);
        }
    }
}

impl<E> IntoIterator for Effects<E> {
    type Item = E;
    type IntoIter = EffectsIter<E>;

    fn into_iter(self) -> EffectsIter<E> {
        match self {
            Self::None => EffectsIter::Inline(None, None),
            Self::One(a) => EffectsIter::Inline(Some(a), None),
            Self::Two(a, b) => EffectsIter::Inline(Some(a), Some(b)),
            Self::Many(v) => EffectsIter::Many(v.into_iter()),
        }
    }
}

/// Owning iterator over [`Effects`].
pub enum EffectsIter<E> {
    Inline(Option<E>, Option<E>),
    Many(std::vec::IntoIter<E>),
}

impl<E> Iterator for EffectsIter<E> {
    type Item = E;

    fn next(&mut self) -> Option<E> {
        match self {
            Self::Inline(a, b) => a.take().or_else(|| b.take()),
            Self::Many(it) => it.next(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seq_issues_distinct_fencing_tokens() {
        let mut seq = Seq::default();
        let a = seq.issue();
        assert!(seq.is_current(a));
        let b = seq.issue();
        assert_ne!(a, b);
        assert!(!seq.is_current(a));
        assert!(seq.is_current(b));
        assert_eq!(seq.current(), b);
    }

    #[test]
    fn effects_preserve_order_across_inline_and_heap() {
        let mut eff = Effects::none();
        assert!(eff.is_empty());
        eff.push(1);
        eff.push(2);
        eff.push(3);
        eff.push(4);
        assert!(!eff.is_empty());
        let collected: Vec<_> = eff.into_iter().collect();
        assert_eq!(collected, vec![1, 2, 3, 4]);
    }
}
