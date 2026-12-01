//! Color conversions between `emaki_core::Rgba` and `gpui::Hsla`.

use emaki_core::Rgba;
use gpui::Hsla;

pub fn to_hsla(c: Rgba) -> Hsla {
    gpui::Rgba {
        r: c.r,
        g: c.g,
        b: c.b,
        a: c.a,
    }
    .into()
}
