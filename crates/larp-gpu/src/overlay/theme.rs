//! VORTEX Crimson signature color palette shared across the F10 settings menu
//! (Classic & Modern), F9 performance overlay (Mini & Full), and pipeline warmup bar.

/// Complete sRGB palette for Classic/Grid panels, Modern full-screen F10, and Painted F9 Mini.
#[derive(Clone, Copy, Debug)]
pub struct Palette {
    // Classic grid & F9 Full (`overlay.rs`, `perf.rs`)
    pub background: [u8; 3],
    pub border: [u8; 3],
    pub accent: [u8; 3],
    pub title_band: [u8; 3],
    pub selected_band: [u8; 3],
    pub rule: [u8; 3],
    pub mark: [u8; 3],
    pub heading: [u8; 3],
    pub text: [u8; 3],
    pub dim: [u8; 3],
    pub value: [u8; 3],
    pub fixed: [u8; 3],
    pub now: [u8; 3],
    pub later: [u8; 3],
    pub generated: [u8; 3],

    // Modern full-screen F10 (`look.rs`)
    pub grad_tl: (u8, u8, u8),
    pub grad_bl: (u8, u8, u8),
    pub grad_tr: (u8, u8, u8),
    pub grad_br: (u8, u8, u8),
    pub look_white: (u8, u8, u8),
    pub look_ivory: (u8, u8, u8),
    pub look_secondary: (u8, u8, u8),
    pub look_ink: (u8, u8, u8),
    pub look_accent: (u8, u8, u8),
    pub look_dim: (u8, u8, u8),
    pub look_track_picked: (u8, u8, u8),
    pub look_track_idle: (u8, u8, u8),
    pub look_rule_end: (u8, u8, u8),

    // Painted mini F9 strip (`painted/small.rs`, `panels.rs`)
    pub small_bg: [[f32; 3]; 4],
    pub small_white: [u8; 3],
    pub small_label: [u8; 3],
    pub small_accent: [u8; 3],
}

/// VORTEX signature Crimson palette — matte carbon surfaces with crisp rose-crimson accent.
pub const CRIMSON: Palette = Palette {
    background: [13, 12, 14],
    border: [38, 33, 41],
    accent: [244, 63, 94],
    title_band: [21, 19, 23],
    selected_band: [46, 20, 28],
    rule: [38, 33, 41],
    mark: [245, 243, 244],
    heading: [245, 243, 244],
    text: [224, 218, 221],
    dim: [165, 155, 161],
    value: [251, 113, 133],
    fixed: [251, 191, 36],
    now: [74, 222, 128],
    later: [251, 182, 64],
    generated: [74, 222, 128],

    grad_tl: (0x0D, 0x0C, 0x0E),
    grad_bl: (0x09, 0x08, 0x0A),
    grad_tr: (0x28, 0x13, 0x1B),
    grad_br: (0x16, 0x0E, 0x13),
    look_white: (0xF5, 0xF3, 0xF4),
    look_ivory: (0xF7, 0xF4, 0xF5),
    look_secondary: (0xDC, 0xD2, 0xD6),
    look_ink: (0x14, 0x0B, 0x0E),
    look_accent: (0xF4, 0x3F, 0x5E),
    look_dim: (0xA5, 0x9B, 0xA1),
    look_track_picked: (0xB4, 0x88, 0x93),
    look_track_idle: (0x3A, 0x31, 0x3E),
    look_rule_end: (0x2E, 0x14, 0x1C),

    small_bg: [[13.0, 12.0, 14.0], [34.0, 18.0, 24.0], [9.0, 8.0, 10.0], [22.0, 13.0, 17.0]],
    small_white: [245, 243, 244],
    small_label: [165, 155, 161],
    small_accent: [244, 63, 94],
};

/// Returns the VORTEX Crimson palette.
#[inline]
pub const fn palette() -> &'static Palette {
    &CRIMSON
}

/// Static theme epoch (constant with single locked palette).
#[inline]
pub const fn epoch() -> u64 {
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crimson_palette_has_high_contrast_surfaces() {
        let p = palette();
        assert_eq!(p.accent, [244, 63, 94]);
        assert!(p.heading[0] > 240 && p.background[0] < 20);
        assert_eq!(p.look_accent, (0xF4, 0x3F, 0x5E));
    }
}
