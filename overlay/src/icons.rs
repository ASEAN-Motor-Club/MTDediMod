//! The overlay's icons, rasterised from the redesign mock's own SVG paths.
//!
//! `redesign.html` draws every icon as a 24×24 stroke path (1.8 px, round caps
//! and joins) — the same shapes lucide ships. Reproducing stroked SVG paths in
//! epaint by hand is where the first attempt went wrong (arcs became boxes), so
//! the paths are rendered once, off-line, into `assets/icons.rgba`
//! (64×64 RGBA, white on transparent, 12 icons stacked vertically) and drawn
//! here as tinted textures.
//!
//! Regenerate with `overlay/assets/render-icons.sh` after editing the paths.

use std::sync::Mutex;

use egui::{Color32, Painter, Rect, TextureHandle, TextureOptions};

#[derive(Copy, Clone, PartialEq, Eq, Debug)]
pub enum Icon {
    Impulse = 0,
    Racecam,
    Build,
    Vehicles,
    Players,
    Teleport,
    Emotes,
    Log,
    Pin,
    Close,
    Reset,
}

const COUNT: usize = 12;
const SIDE: usize = 64;

/// White-on-transparent, straight (un-premultiplied) RGBA.
static ATLAS: &[u8] = include_bytes!("../assets/icons.rgba");

static TEXTURE: Mutex<Option<TextureHandle>> = Mutex::new(None);

fn texture(ctx: &egui::Context) -> TextureHandle {
    let mut slot = TEXTURE.lock().unwrap_or_else(|e| e.into_inner());
    slot.get_or_insert_with(|| {
        let image = egui::ColorImage::from_rgba_unmultiplied([SIDE, SIDE * COUNT], ATLAS);
        ctx.load_texture("mt_overlay_icons", image, TextureOptions::LINEAR)
    })
    .clone()
}

/// Draw `icon` centred in `rect`, tinted `tint`. `rect` is square in practice;
/// a non-square one squashes the icon, as the mock's CSS would.
pub fn draw(ctx: &egui::Context, painter: &Painter, rect: Rect, icon: Icon, tint: Color32) {
    let index = icon as usize as f32;
    let uv = Rect::from_min_max(
        egui::pos2(0.0, index / COUNT as f32),
        egui::pos2(1.0, (index + 1.0) / COUNT as f32),
    );
    painter.image(texture(ctx).id(), rect, uv, tint);
}
