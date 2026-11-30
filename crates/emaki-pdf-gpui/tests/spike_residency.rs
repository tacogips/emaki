use std::collections::{HashSet, VecDeque};

use gpui::RenderImage;
use image::{Frame, RgbaImage};

const CAPACITY: usize = 24;
const WIDTH: u32 = 8;
const HEIGHT: u32 = 8;
const BYTES: usize = (WIDTH * HEIGHT * 4) as usize;

struct Entry {
    key: (u32, u8),
    image: RenderImage,
    painted: bool,
}

#[derive(Default)]
struct Recorder {
    cpu_bytes: Vec<usize>,
    in_flight: Vec<usize>,
    atlas_resident: Vec<usize>,
    evicted_painted: Vec<(u32, u8)>,
    dropped: Vec<(u32, u8)>,
}

impl Recorder {
    fn sample(&mut self, entries: &VecDeque<Entry>, in_flight: usize) {
        self.cpu_bytes.push(entries.len() * BYTES);
        self.in_flight.push(in_flight);
        self.atlas_resident
            .push(entries.iter().filter(|entry| entry.painted).count());
    }

    fn evict(&mut self, entry: Entry) {
        if entry.painted {
            self.evicted_painted.push(entry.key);
            // This records the drop_image delivery that a window-backed cache must perform.
            self.dropped.push(entry.key);
        }
        drop(entry.image);
    }
}

fn image_for(page: u32, zoom: u8) -> RenderImage {
    let rgba = [page as u8, zoom, 99, 255];
    let bgra = [rgba[2], rgba[1], rgba[0], rgba[3]];
    let pixels = bgra.repeat((WIDTH * HEIGHT) as usize);
    let buffer = RgbaImage::from_raw(WIDTH, HEIGHT, pixels).expect("fixed image dimensions");
    RenderImage::new(vec![Frame::new(buffer)])
}

fn visit(entries: &mut VecDeque<Entry>, recorder: &mut Recorder, key: (u32, u8)) {
    if let Some(index) = entries.iter().position(|entry| entry.key == key) {
        let entry = entries.remove(index).expect("existing LRU index");
        entries.push_back(entry);
    } else {
        recorder.sample(entries, 1);
        if entries.len() == CAPACITY {
            recorder.evict(entries.pop_front().expect("full LRU"));
        }
        entries.push_back(Entry {
            key,
            image: image_for(key.0, key.1),
            painted: true,
        });
    }
    recorder.sample(entries, 0);
}

#[test]
fn s5_scripted_scroll_zoom_and_close_records_bounded_residency() {
    let mut entries = VecDeque::new();
    let mut recorder = Recorder::default();
    for page in 0..120 {
        visit(&mut entries, &mut recorder, (page, 1));
    }
    // Revisit a visible range at a second zoom, producing distinct image identities.
    for page in 100..120 {
        visit(&mut entries, &mut recorder, (page, 2));
    }
    while let Some(entry) = entries.pop_front() {
        recorder.evict(entry);
    }
    recorder.sample(&entries, 0);

    assert_eq!(recorder.cpu_bytes.len(), recorder.in_flight.len());
    assert_eq!(recorder.cpu_bytes.len(), recorder.atlas_resident.len());
    assert_eq!(recorder.cpu_bytes.len(), 281);
    assert!(
        recorder
            .cpu_bytes
            .iter()
            .all(|bytes| *bytes <= CAPACITY * BYTES)
    );
    assert!(recorder.in_flight.contains(&1));
    assert!(
        recorder
            .atlas_resident
            .iter()
            .all(|count| *count <= CAPACITY)
    );
    assert_eq!(recorder.evicted_painted, recorder.dropped);
    assert_eq!(recorder.dropped.len(), 140);
    assert_eq!(
        recorder
            .dropped
            .iter()
            .copied()
            .collect::<HashSet<_>>()
            .len(),
        140
    );
    assert_eq!(recorder.cpu_bytes.last(), Some(&0));
    assert_eq!(recorder.in_flight.last(), Some(&0));
    assert_eq!(recorder.atlas_resident.last(), Some(&0));
}
