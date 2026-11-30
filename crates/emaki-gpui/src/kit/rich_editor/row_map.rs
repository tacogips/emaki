//! Byte-to-pixel mapping for a single justified visual row.

#[derive(Clone)]
pub(super) struct RowXMap {
    stops: Vec<(usize, f32)>,
}

/// Allocate integer-pixel slack to whitespace gaps from left to right.
pub(super) fn justify_row(
    natural_stops: &[(usize, f32)],
    gap_bytes: &[usize],
    natural_width: f32,
    wrap_width: f32,
    justify: bool,
) -> RowXMap {
    let slack = if justify && !gap_bytes.is_empty() {
        (wrap_width - natural_width).max(0.0).floor() as usize
    } else {
        0
    };
    let gaps = gap_bytes.len();
    let stops = natural_stops
        .iter()
        .map(|&(byte, x)| {
            let extra = if gaps == 0 {
                0
            } else {
                gap_bytes
                    .iter()
                    .enumerate()
                    .filter(|(_, gap)| **gap < byte)
                    .map(|(index, _)| slack / gaps + usize::from(index < slack % gaps))
                    .sum::<usize>()
            };
            (byte, x + extra as f32)
        })
        .collect();
    RowXMap { stops }
}

impl RowXMap {
    pub(super) fn x_for_byte(&self, byte: usize) -> f32 {
        self.stops
            .iter()
            .rev()
            .find(|(candidate, _)| *candidate <= byte)
            .or_else(|| self.stops.first())
            .map_or(0.0, |(_, x)| *x)
    }

    pub(super) fn byte_for_x(&self, x: f32) -> usize {
        self.stops
            .iter()
            .min_by(|a, b| (a.1 - x).abs().total_cmp(&(b.1 - x).abs()))
            .map_or(0, |(byte, _)| *byte)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_gap_shifts_second_word_and_inverse_hit() {
        let stops = [
            (0, 0.0),
            (1, 10.0),
            (2, 20.0),
            (3, 30.0),
            (4, 40.0),
            (5, 50.0),
        ];
        let map = justify_row(&stops, &[1], 50.0, 70.0, true);
        assert_eq!(map.x_for_byte(2), 40.0);
        assert_eq!(map.byte_for_x(map.x_for_byte(2) + 1.0), 2);
        assert_eq!(map.x_for_byte(5), 70.0);
    }

    #[test]
    fn final_and_gapless_rows_are_identity() {
        let stops = [(0, 0.0), (1, 10.0), (2, 20.0)];
        for map in [
            justify_row(&stops, &[1], 20.0, 40.0, false),
            justify_row(&stops, &[], 20.0, 40.0, true),
            justify_row(&stops, &[1], 20.0, 10.0, true),
        ] {
            for (byte, x) in stops {
                assert_eq!(map.x_for_byte(byte), x);
                assert_eq!(map.byte_for_x(x), byte);
            }
        }
    }

    #[test]
    fn remainder_goes_to_leftmost_gaps() {
        let stops = [(0, 0.0), (1, 10.0), (2, 20.0), (3, 30.0), (4, 40.0)];
        let map = justify_row(&stops, &[0, 1, 2], 40.0, 47.0, true);
        assert_eq!(map.x_for_byte(1), 13.0);
        assert_eq!(map.x_for_byte(2), 25.0);
        assert_eq!(map.x_for_byte(3), 37.0);
        assert_eq!(map.x_for_byte(4), 47.0);
    }
}
