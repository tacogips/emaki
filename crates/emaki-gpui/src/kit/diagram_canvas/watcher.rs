//! Polling and atomic reload of external shape libraries.

use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
    time::UNIX_EPOCH,
};

use emaki_diagram_core::shape::ShapeCatalog;

pub const DEFAULT_POLL_INTERVAL_MS: u64 = 250;
pub const BUNDLED_FLOWCHART_JSONL: &str =
    include_str!("../../../assets/shapes/flowchart.shapes.jsonl");

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileFingerprint {
    pub len: u64,
    pub modified_nanos: u128,
    pub hash: u64,
}

#[derive(Debug, Clone)]
pub struct ReloadOutcome {
    pub changed: bool,
    pub catalog: Option<ShapeCatalog>,
    pub errors: Vec<String>,
}

pub struct LibraryWatcher {
    include_bundled: bool,
    paths: Vec<PathBuf>,
    fingerprints: BTreeMap<PathBuf, FileFingerprint>,
}

fn read_file(path: &Path) -> std::io::Result<(Vec<u8>, FileFingerprint)> {
    let bytes = fs::read(path)?;
    let metadata = fs::metadata(path)?;
    let modified_nanos = metadata
        .modified()?
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let hash = bytes.iter().fold(0xcbf29ce484222325_u64, |hash, byte| {
        (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3)
    });
    Ok((
        bytes,
        FileFingerprint {
            len: metadata.len(),
            modified_nanos,
            hash,
        },
    ))
}

impl LibraryWatcher {
    pub fn new(include_bundled: bool, paths: Vec<PathBuf>) -> Self {
        Self {
            include_bundled,
            paths,
            fingerprints: BTreeMap::new(),
        }
    }

    fn load(&mut self) -> (ShapeCatalog, Vec<String>) {
        let mut catalog = ShapeCatalog::new();
        let mut errors = Vec::new();
        let mut fingerprints = BTreeMap::new();
        if self.include_bundled
            && let Err(error) = catalog.load_jsonl_str(BUNDLED_FLOWCHART_JSONL)
        {
            errors.push(format!("bundled flowchart: {error}"));
        }
        for path in &self.paths {
            match read_file(path) {
                Ok((bytes, fingerprint)) => {
                    fingerprints.insert(path.clone(), fingerprint);
                    match std::str::from_utf8(&bytes) {
                        Ok(text) => {
                            if let Err(error) = catalog.load_jsonl_str(text) {
                                errors.push(format!("{}: {error}", path.display()));
                            }
                        }
                        Err(error) => errors.push(format!("{}: {error}", path.display())),
                    }
                }
                Err(error) => errors.push(format!("{}: {error}", path.display())),
            }
        }
        self.fingerprints = fingerprints;
        (catalog, errors)
    }

    pub fn load_initial(&mut self) -> (ShapeCatalog, Vec<String>) {
        self.load()
    }

    pub fn poll_changes(&mut self) -> ReloadOutcome {
        let changed = self.paths.iter().any(|path| {
            let current = read_file(path).ok().map(|(_, fingerprint)| fingerprint);
            current.as_ref() != self.fingerprints.get(path)
        });
        if changed {
            self.force_reload()
        } else {
            ReloadOutcome {
                changed: false,
                catalog: None,
                errors: Vec::new(),
            }
        }
    }

    pub fn force_reload(&mut self) -> ReloadOutcome {
        let (catalog, errors) = self.load();
        ReloadOutcome {
            changed: true,
            catalog: errors.is_empty().then_some(catalog),
            errors,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    #[test]
    fn diagram_canvas_watcher_reload_and_recover() {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let dir = std::env::temp_dir().join(format!(
            "emaki-watcher-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("external.shapes.jsonl");
        let shape = BUNDLED_FLOWCHART_JSONL
            .lines()
            .nth(1)
            .unwrap()
            .replace("flowchart/rect", "custom/rect");
        fs::write(&path, &shape).unwrap();
        let mut watcher = LibraryWatcher::new(true, vec![path.clone()]);
        let (initial, errors) = watcher.load_initial();
        assert!(errors.is_empty(), "{errors:?}");
        assert_eq!(initial.len(), 12);
        assert!(initial.get("custom/rect").is_some());
        assert!(!watcher.poll_changes().changed);
        fs::write(&path, shape.replace("custom/rect", "custom/updated")).unwrap();
        let updated = watcher.poll_changes();
        assert!(updated.changed);
        let valid = updated.catalog.unwrap();
        assert!(valid.get("custom/updated").is_some());
        fs::write(&path, "invalid").unwrap();
        let bad = watcher.poll_changes();
        assert!(bad.changed && bad.catalog.is_none() && !bad.errors.is_empty());
        assert!(valid.get("custom/updated").is_some());
        fs::write(&path, shape).unwrap();
        assert!(watcher.poll_changes().catalog.is_some());
        fs::remove_dir_all(dir).unwrap();
    }
}
