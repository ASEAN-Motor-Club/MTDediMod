//! Palette and metrics of the redesigned overlay, taken from the mock's CSS
//! custom properties so the two cannot drift apart.
//!
//! night slate glass, the mod's own cyan for titles and focus, amber for
//! "armed", red only for destructive actions.

use egui::{Color32, Stroke};

pub const GLASS: Color32 = Color32::from_rgba_premultiplied(17, 24, 33, 240);
pub const HEAD: Color32 = Color32::from_rgb(0x1a, 0x24, 0x31);
pub const LINE: Color32 = Color32::from_rgb(0x2a, 0x36, 0x46);
/// The mock's `.panel.top` border: the focused/active panel outline.
pub const LINE_TOP: Color32 = Color32::from_rgb(0x3b, 0x54, 0x70);
pub const INK: Color32 = Color32::from_rgb(0xe6, 0xed, 0xf3);
pub const DIM: Color32 = Color32::from_rgb(0x93, 0xa1, 0xb1);
pub const CYAN: Color32 = Color32::from_rgb(0x00, 0xcc, 0xff);
pub const AMBER: Color32 = Color32::from_rgb(0xff, 0xb5, 0x47);
#[cfg(feature = "admin")]
pub const RED: Color32 = Color32::from_rgb(0xe0, 0x52, 0x4d);
pub const CHIP: Color32 = Color32::from_rgb(0x22, 0x30, 0x42);
pub const CHIP_HOVER: Color32 = Color32::from_rgb(0x2c, 0x3e, 0x55);
pub const FIELD: Color32 = Color32::from_rgb(0x0c, 0x12, 0x1a);
#[cfg(feature = "admin")]
pub const SEG_BG: Color32 = Color32::from_rgb(0x0f, 0x16, 0x20);
pub const GO: Color32 = Color32::from_rgb(0x0e, 0x5c, 0x7a);
#[cfg(feature = "admin")]
pub const GO_HOVER: Color32 = Color32::from_rgb(0x13, 0x70, 0x97);
#[cfg(feature = "admin")]
pub const RED_BG: Color32 = Color32::from_rgb(0x7a, 0x25, 0x22);
#[cfg(feature = "admin")]
pub const RED_HOVER: Color32 = Color32::from_rgb(0x9a, 0x2f, 0x2b);
/// Dock tile of an open panel: `#1d3a4d`.
pub const DOCK_ON: Color32 = Color32::from_rgb(0x1d, 0x3a, 0x4d);

pub const TEXT: f32 = 15.0;
pub const SMALL: f32 = 13.0;
pub const TITLE_SIZE: f32 = 17.0;
/// Every control centres its content on this height (the mock's 36 px scale).
pub const CONTROL_H: f32 = 36.0;
#[cfg(feature = "admin")]
pub const SEG_H: f32 = 30.0;

pub fn rounding(r: f32) -> egui::Rounding {
    egui::Rounding::same(r)
}

/// Apply the palette and the control metrics to an egui context once.
pub fn install(ctx: &egui::Context) {
    let mut style = (*ctx.style()).clone();
    let v = &mut style.visuals;

    v.dark_mode = true;
    v.override_text_color = Some(INK);
    v.panel_fill = GLASS;
    v.window_fill = GLASS;
    v.extreme_bg_color = FIELD;
    v.faint_bg_color = CHIP;
    v.window_stroke = Stroke::new(1.0_f32, LINE);
    v.window_rounding = rounding(10.0);
    v.window_shadow = egui::epaint::Shadow {
        offset: egui::vec2(0.0, 18.0),
        blur: 50.0,
        spread: 0.0,
        color: Color32::from_black_alpha(160),
    };
    v.selection.bg_fill = Color32::from_rgb(0x0e, 0x5c, 0x7a);
    v.selection.stroke = Stroke::new(1.0_f32, CYAN);
    v.hyperlink_color = CYAN;

    let w = &mut v.widgets;
    w.noninteractive.bg_fill = GLASS;
    w.noninteractive.weak_bg_fill = GLASS;
    w.noninteractive.bg_stroke = Stroke::new(1.0_f32, LINE);
    w.noninteractive.fg_stroke = Stroke::new(1.0_f32, INK);

    w.inactive.bg_fill = CHIP;
    w.inactive.weak_bg_fill = CHIP;
    w.inactive.bg_stroke = Stroke::NONE;
    w.inactive.fg_stroke = Stroke::new(1.0_f32, INK);
    w.inactive.rounding = rounding(6.0);

    w.hovered.bg_fill = CHIP_HOVER;
    w.hovered.weak_bg_fill = CHIP_HOVER;
    w.hovered.bg_stroke = Stroke::NONE;
    w.hovered.fg_stroke = Stroke::new(1.0_f32, INK);
    w.hovered.rounding = rounding(6.0);

    w.active.bg_fill = GO;
    w.active.weak_bg_fill = GO;
    w.active.bg_stroke = Stroke::new(1.0_f32, CYAN);
    w.active.fg_stroke = Stroke::new(1.0_f32, INK);
    w.active.rounding = rounding(6.0);

    w.open.bg_fill = FIELD;
    w.open.weak_bg_fill = FIELD;
    w.open.bg_stroke = Stroke::new(1.0_f32, LINE_TOP);

    style.spacing.item_spacing = egui::vec2(6.0, 6.0);
    style.spacing.button_padding = egui::vec2(12.0, 6.0);
    style.spacing.interact_size.y = CONTROL_H;
    style.spacing.slider_width = 120.0;
    style.spacing.indent = 12.0;

    style.text_styles = [
        (egui::TextStyle::Heading, egui::FontId::proportional(TITLE_SIZE)),
        (egui::TextStyle::Body, egui::FontId::proportional(TEXT)),
        (egui::TextStyle::Button, egui::FontId::proportional(TEXT)),
        (egui::TextStyle::Small, egui::FontId::proportional(SMALL)),
        (
            egui::TextStyle::Monospace,
            egui::FontId::monospace(13.0),
        ),
    ]
    .into();

    ctx.set_style(style);
}
