//! One active typesetter bounds peak memory. Only index operations take the
//! mutex. Readers share the published result and copy owned PNGs outside it.
use super::{BlockKind, Syntax};
use std::collections::VecDeque;
use std::panic::{UnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex, OnceLock};

const MAX_ENTRIES: usize = 32;
const MAX_ENTRY_BYTES: usize = 8 * 1024 * 1024;
const MAX_TOTAL_BYTES: usize = 16 * 1024 * 1024;

type Pages = Option<Vec<BlockKind>>;

struct Entry {
    syntax: Syntax,
    source: Box<str>,
    // Empty while compiling. A completed None caches an unsupported source.
    pages: OnceLock<Pages>,
}

impl Entry {
    fn matches(&self, syntax: Syntax, source: &str) -> bool {
        self.syntax == syntax && &*self.source == source
    }
}

#[derive(Default)]
struct Index {
    active: Option<Arc<Entry>>,
    ready: VecDeque<(Arc<Entry>, usize)>,
    bytes: usize,
}

impl Index {
    fn insert(&mut self, entry: Arc<Entry>, bytes: usize) {
        if bytes > MAX_ENTRY_BYTES {
            return;
        }
        while self.ready.len() >= MAX_ENTRIES || self.bytes + bytes > MAX_TOTAL_BYTES {
            let Some((_, evicted)) = self.ready.pop_front() else {
                return;
            };
            self.bytes -= evicted;
        }
        self.ready.push_back((entry, bytes));
        self.bytes += bytes;
    }
}

#[derive(Default)]
pub(super) struct Cache(Mutex<Index>);

impl Cache {
    pub(super) fn get(
        &self,
        syntax: Syntax,
        source: &str,
        compile: impl FnOnce() -> Pages + UnwindSafe,
    ) -> Pages {
        let entry = self.entry(syntax, source, compile)?;
        // Avoid an unnecessary copy for an oversized, unshared page.
        match Arc::try_unwrap(entry) {
            Ok(entry) => entry.pages.into_inner()?,
            Err(entry) => entry.pages.wait().clone(),
        }
    }

    fn entry(
        &self,
        syntax: Syntax,
        source: &str,
        compile: impl FnOnce() -> Pages + UnwindSafe,
    ) -> Option<Arc<Entry>> {
        loop {
            let mut index = self.0.lock().ok()?;
            if let Some((hit, _)) = index.ready.iter().find(|(e, _)| e.matches(syntax, source)) {
                return Some(Arc::clone(hit));
            }
            if let Some(active) = index.active.clone() {
                drop(index);
                // Same-key callers keep this result even if it exceeds the
                // cache budget. Other misses recheck the index after the job.
                if active.matches(syntax, source) {
                    return Some(active);
                }
                active.pages.wait();
                continue;
            }
            let entry = Arc::new(Entry {
                syntax,
                source: source.into(),
                pages: OnceLock::new(),
            });
            index.active = Some(Arc::clone(&entry));
            drop(index);

            // Even an unexpected unwind must resolve the pending entry.
            // Failed compiles use the same source fallback as a worker error.
            let mut pages = catch_unwind(compile).ok().flatten();
            let bytes = pages
                .iter_mut()
                .flatten()
                .map(|page| match page {
                    BlockKind::Raster { png, .. } => {
                        // The encoder may reserve spare space. A retained
                        // allocation must fit the budget, including that slack.
                        if png.len() <= MAX_ENTRY_BYTES {
                            png.shrink_to_fit();
                        }
                        png.capacity()
                    }
                    _ => 0,
                })
                .sum();
            let mut index = self.0.lock().unwrap_or_else(|err| err.into_inner());
            index.active = None;
            index.insert(Arc::clone(&entry), bytes);
            entry.pages.set(pages).ok()?;
            return Some(entry);
        }
    }
}

#[cfg(test)]
mod tests;
