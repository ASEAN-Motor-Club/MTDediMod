//! The redesign's palette and metrics, taken from the mock's stylesheet
//! (`redesign.html`): `:root` for the colours, `.panel` / `.ph` / `.btn` /
//! `.seg` / `.dock` for the sizes. Nothing here is invented, so the egui panels
//! and the mock measure the same.

use egui::{Color32, Stroke};

// ---- :root ----------------------------------------------------------------
/// `--glass: rgba(17,24,33,.94)`
pub const GLASS: Color32 = Color32::from_rgba_premultiplied(16, 23, 31, 240);
pub const HEAD: Color32 = Color32::from_rgb(0x1a, 0x24, 0x31);
pub const LINE: Color32 = Color32::from_rgb(0x2a, 0x36, 0x46);
/// `.panel.top{border-color:#3b5470}` — the panel that was clicked last.
pub const LINE_TOP: Color32 = Color32::from_rgb(0x3b, 0x54, 0x70);
pub const INK: Color32 = Color32::from_rgb(0xe6, 0xed, 0xf3);
pub const DIM: Color32 = Color32::from_rgb(0x93, 0xa1, 0xb1);
pub const CYAN: Color32 = Color32::from_rgb(0x00, 0xcc, 0xff);
pub const AMBER: Color32 = Color32::from_rgb(0xff, 0xb5, 0x47);
#[cfg(feature = "admin")]
pub const RED: Color32 = Color32::from_rgb(0xe0, 0x52, 0x4d);
pub const CHIP: Color32 = Color32::from_rgb(0x22, 0x30, 0x42);
pub const CHIP_HOVER: Color32 = Color32::from_rgb(0x2c, 0x3e, 0x55);
/// `.btn.go`
#[cfg(feature = "admin")]
pub const GO: Color32 = Color32::from_rgb(0x0e, 0x5c, 0x7a);
#[cfg(feature = "admin")]
pub const GO_HOVER: Color32 = Color32::from_rgb(0x13, 0x70, 0x97);
/// `.btn.red`
#[cfg(feature = "admin")]
pub const RED_BG: Color32 = Color32::from_rgb(0x7a, 0x25, 0x22);
#[cfg(feature = "admin")]
pub const RED_HOVER: Color32 = Color32::from_rgb(0x9a, 0x2f, 0x2b);
/// `.seg` track and `input` fill.
#[cfg(feature = "admin")]
pub const SEG_BG: Color32 = Color32::from_rgb(0x0f, 0x16, 0x20);
pub const FIELD: Color32 = Color32::from_rgb(0x0c, 0x12, 0x1a);
/// `.seg button[aria-pressed=true]` — cyan track, near-black label.
#[cfg(feature = "admin")]
pub const ON_INK: Color32 = Color32::from_rgb(0x04, 0x12, 0x1a);
/// `.dock button[aria-pressed=true]`
pub const TILE_ON: Color32 = Color32::from_rgb(0x1d, 0x3a, 0x4d);
pub const TILE_RING: Color32 = Color32::from_rgba_premultiplied(0, 71, 89, 89);
/// `.dock` container
pub const DOCK_BG: Color32 = Color32::from_rgba_premultiplied(9, 12, 17, 217);
/// `.toast`
pub const TOAST: Color32 = Color32::from_rgb(0x0e, 0x5c, 0x7a);
/// `.list button[aria-pressed=true]`
#[cfg(feature = "admin")]
pub const ROW_ON: Color32 = Color32::from_rgb(0x0e, 0x5c, 0x7a);
/// The scrim the game is seen through while the overlay is open; the mock dims
/// its scene to `brightness(.35)`.
pub const SCRIM: Color32 = Color32::from_black_alpha(170);

// ---- metrics --------------------------------------------------------------
pub const BTN_H: f32 = 36.0;
#[cfg(feature = "admin")]
pub const SEG_H: f32 = 30.0;
pub const INPUT_H: f32 = 36.0;
pub const HEADER_H: f32 = 48.0;
pub const TILE: f32 = 48.0;
pub const TILE_GAP: f32 = 6.0;
pub const DOCK_PAD: f32 = 8.0;
pub const DOCK_BOTTOM: f32 = 16.0;
pub const RADIUS_PANEL: f32 = 10.0;
pub const RADIUS_BTN: f32 = 6.0;
pub const ICON: f32 = 22.0;
pub const HDR_BTN: f32 = 32.0;
pub const HDR_BTN_ICON: f32 = 18.0;
pub const FONT_BODY: f32 = 15.0;
pub const FONT_SMALL: f32 = 13.0;
pub const FONT_TITLE: f32 = 17.0;
#[cfg(feature = "admin")]
pub const FONT_GH: f32 = 14.0;
#[cfg(feature = "admin")]
pub const FONT_METER: f32 = 26.0;
pub const FONT_MONO: f32 = 13.0;


pub fn rounding(r: f32) -> egui::Rounding {
    egui::Rounding::same(r)
}

/// The mock's `font-weight:600` (headers, `.gh`, the meter, the HUD mark).
/// Resolves to the semibold face when one could be loaded, else bold-less.
pub fn bold(size: f32) -> egui::FontId {
    egui::FontId::new(size, egui::FontFamily::Name("semibold".into()))
}

/// The mock sets `input{font-size:16px}`; everything else is 15.
pub const FONT_INPUT: f32 = 16.0;

/// Use the platform UI font the mock asks for: `system-ui` is Segoe UI on
/// Windows, and egui's built-in face (Ubuntu) measures differently, which
/// changes where every label wraps. Falls back to egui's fonts when the file
/// is missing (a stripped Windows install, or the Linux render harness).
fn install_fonts(ctx: &egui::Context) {
    let mut fonts = egui::FontDefinitions::default();
    let root = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".to_string());
    let read = |name: &str| std::fs::read(std::path::Path::new(&root).join("Fonts").join(name));

    let mut loaded = false;
    if let Ok(bytes) = read("segoeui.ttf") {
        fonts
            .font_data
            .insert("segoe".to_owned(), egui::FontData::from_owned(bytes));
        if let Some(list) = fonts.families.get_mut(&egui::FontFamily::Proportional) {
            list.insert(0, "segoe".to_owned());
        }
        loaded = true;
    }
    if let Ok(bytes) = read("segoeuib.ttf") {
        fonts
            .font_data
            .insert("segoe_bold".to_owned(), egui::FontData::from_owned(bytes));
        fonts.families.insert(
            egui::FontFamily::Name("semibold".into()),
            vec!["segoe_bold".to_owned()],
        );
    } else {
        // No semibold face: the named family falls back to the body face so
        // `bold()` still renders text rather than nothing.
        fonts.families.insert(
            egui::FontFamily::Name("semibold".into()),
            fonts
                .families
                .get(&egui::FontFamily::Proportional)
                .cloned()
                .unwrap_or_default(),
        );
    }
    ctx.set_fonts(fonts);
    if !loaded {
        crate::log::info("Segoe UI not found; using egui's built-in fonts");
    }
}

/// Apply the mock's type scale and the widget visuals egui still draws by
/// itself (focus ring, selection, text-edit chrome). Called once, from the
/// first frame that draws anything.
pub fn install(ctx: &egui::Context) {
    install_fonts(ctx);
    let mut style = (*ctx.style()).clone();
    style.text_styles = [
        (egui::TextStyle::Body, egui::FontId::proportional(FONT_BODY)),
        (egui::TextStyle::Button, egui::FontId::proportional(FONT_BODY)),
        (egui::TextStyle::Small, egui::FontId::proportional(FONT_SMALL)),
        (
            egui::TextStyle::Monospace,
            egui::FontId::monospace(FONT_MONO),
        ),
        (
            egui::TextStyle::Heading,
            egui::FontId::proportional(FONT_TITLE),
        ),
    ]
    .into();

    let v = &mut style.visuals;
    v.dark_mode = true;
    v.override_text_color = Some(INK);
    v.panel_fill = Color32::TRANSPARENT;
    v.window_fill = GLASS;
    v.extreme_bg_color = FIELD;
    v.faint_bg_color = CHIP;
    v.selection.bg_fill = CYAN.gamma_multiply(0.35);
    v.selection.stroke = Stroke::new(1.0_f32, CYAN);
    v.hyperlink_color = CYAN;
    v.window_stroke = Stroke::new(1.0_f32, LINE);
    v.window_rounding = rounding(RADIUS_PANEL);
    // No epaint shadows: `Shadow` has no blur, and the mock's soft drop shadow
    // is drawn by hand under each panel instead.
    v.window_shadow = egui::epaint::Shadow {
        offset: egui::vec2(0.0, 0.0),
        blur: 0.0,
        spread: 0.0,
        color: Color32::TRANSPARENT,
    };
    v.popup_shadow = v.window_shadow;

    let w = &mut v.widgets;
    w.noninteractive.bg_fill = GLASS;
    w.noninteractive.weak_bg_fill = GLASS;
    w.noninteractive.bg_stroke = Stroke::new(1.0_f32, LINE);
    w.noninteractive.fg_stroke = Stroke::new(1.0_f32, INK);

    w.inactive.bg_fill = CHIP;
    w.inactive.weak_bg_fill = CHIP;
    w.inactive.bg_stroke = Stroke::NONE;
    w.inactive.fg_stroke = Stroke::new(1.0_f32, INK);
    w.inactive.rounding = rounding(RADIUS_BTN);

    w.hovered.bg_fill = CHIP_HOVER;
    w.hovered.weak_bg_fill = CHIP_HOVER;
    w.hovered.bg_stroke = Stroke::NONE;
    w.hovered.fg_stroke = Stroke::new(1.0_f32, INK);
    w.hovered.rounding = rounding(RADIUS_BTN);

    w.active.bg_fill = CHIP_HOVER;
    w.active.weak_bg_fill = CHIP_HOVER;
    w.active.bg_stroke = Stroke::new(1.0_f32, CYAN);
    w.active.fg_stroke = Stroke::new(1.0_f32, INK);
    w.active.rounding = rounding(RADIUS_BTN);

    w.open.bg_fill = FIELD;
    w.open.weak_bg_fill = FIELD;
    w.open.bg_stroke = Stroke::new(1.0_f32, LINE);

    style.spacing.item_spacing = egui::vec2(6.0, 6.0);
    style.spacing.button_padding = egui::vec2(12.0, 6.0);
    style.spacing.interact_size.y = BTN_H;
    style.spacing.indent = 12.0;

    ctx.set_style(style);
}
