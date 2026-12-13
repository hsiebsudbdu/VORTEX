//! The small performance panel: one line in the style of the others, the frame rate (and with frame
//! generation the rate shown), then unless hidden the frame time and the 1 % low.

use super::super::panels::{self, Part};
use super::super::theme;
use super::canvas::{Align, Canvas};
use super::paint::Snapshot;

/// The reference's height: layouts are drawn for a screen of this many pixels and scaled to the
/// screen's own.
const REF_H: f32 = 941.0;

/// Reference units to pixels for a screen `height` high.
pub(super) fn scale(height: u32) -> f32 {
    (height as f32 / REF_H).max(0.5)
}

/// The small panel: one line in the VORTEX theme style, with a crisp left accent bar,
/// frame rate (and FG rate when active), frame time, and 1% low.
pub(super) fn paint(s: &Snapshot, height: u32) -> Canvas {
    let pal = theme::palette();
    let k = scale(height) * panels::scale();
    let mut parts: Vec<(String, i32, [u8; 3])> = vec![
        ("VORTEX".into(), 600, pal.small_accent),
        (format!("{:.0}", s.fps), 600, pal.small_white),
        ("FPS".into(), 400, pal.small_label),
    ];
    if s.generation.0 > 1 {
        parts.push(("FG".into(), 400, pal.small_label));
        parts.push((format!("{:.0}", s.screen_fps), 600, pal.small_accent));
    }
    if panels::shows(Part::SmallDetail) {
        parts.push((format!("{:.1}", s.frame_ms), 600, pal.small_white));
        parts.push(("ms".into(), 400, pal.small_label));
        if s.counted {
            parts.push(("1%".into(), 400, pal.small_label));
            parts.push((format!("{:.0}", s.low1_fps), 600, pal.small_white));
        }
    }
    let size = 18.0;
    let pad = 16.0;
    let gaps: Vec<f32> = parts
        .iter()
        .enumerate()
        .map(|(i, p)| {
            if i == 0 {
                0.0
            } else if i == 1 {
                12.0
            } else if p.1 == 600
                && parts[i - 1].1 == 400
                && parts[i - 1].0 != "FG"
                && parts[i - 1].0 != "1%"
            {
                14.0
            } else {
                6.0
            }
        })
        .collect();
    // Drawn on a wide picture first, then cut to what it took: the same room at both ends.
    let h = ((16.0 + 18.0) * k).ceil() as u32;
    let mut c = Canvas::new((1400.0 * k).ceil() as u32, h);
    c.k = k;
    let mut x = pad;
    for (i, (t, weight, colour)) in parts.iter().enumerate() {
        x += gaps[i];
        // (Each text's middle on the box's: the figures are drawn larger than the size asked,
        // `canvas::FIGURES`, and Bahnschrift sits a little lower in its cell.)
        let (drawn, lift) = if *weight >= 600 && i > 0 {
            (size * super::canvas::FIGURES, 1.5)
        } else {
            (size, 0.0)
        };
        let font_sz = if i == 0 { size * 0.78 } else { size };
        let mid = (8.0 + 9.0) - lift;
        x += c.text(
            x * k,
            (mid - drawn * 0.62) * k,
            font_sz * k,
            *weight,
            *colour,
            1.0,
            Align::Left,
            t,
        ) / k;
    }
    let w = (((x + pad) * k).ceil() as u32).min(c.w);
    let mut out = Canvas::new(w, h);
    out.k = k;
    for row in 0..h {
        let from = (row * c.w * 4) as usize;
        let to = (row * w * 4) as usize;
        out.px[to..to + (w * 4) as usize].copy_from_slice(&c.px[from..from + (w * 4) as usize]);
    }
    // Crisp 3 px left accent bar in the active VORTEX theme color (premultiplied RGBA).
    let bar_w = (3.0 * k).round().max(2.0) as u32;
    let [ar, ag, ab] = pal.small_accent;
    for row in 0..h {
        for col in 0..bar_w.min(w) {
            let idx = ((row * w + col) * 4) as usize;
            out.px[idx] = ar;
            out.px[idx + 1] = ag;
            out.px[idx + 2] = ab;
            out.px[idx + 3] = 255;
        }
    }
    out
}
