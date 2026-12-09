//! The overlay, drawn to the redesign mock (`redesign.html`): a dark scrim
//! over the game, the HUD strip on top, free-floating panels on a desk, and the
//! dock at the bottom.
//!
//! Everything is painted by hand (`rect_filled` / `galley` / icon textures)
//! rather than with stock egui widgets, because the mock's metrics — 36 px
//! controls, 30 px segments, 10 px panel radius, a 48 px header with 32 px
//! buttons — are not egui defaults, and fighting the theme is where the first
//! attempt drifted.

use egui::{
    Align, Color32, CursorIcon, FontId, Id, Pos2, Rect, Response, RichText, Sense, Stroke, Ui, Vec2,
};
#[cfg(feature = "admin")]
use egui::Layout;

use crate::bridge::{self, Command, GameState};
use crate::icons::{self, Icon};
use crate::theme as t;
use crate::{
    any_open, current_toast, layout, overlay_on, panel_open, panel_pinned, set_overlay, set_panel,
    teleports, toggle_pinned, P_BUILD, P_EMOTES, P_IMPULSE, P_LOG, P_PLAYERS, P_RACECAM, P_TELEPORT,
    P_VEHICLES,
};
#[cfg(feature = "admin")]
use crate::{catalog, cmdlog, report};

/// Where a panel sits by default: left column, centre column, right column.
#[derive(Copy, Clone, PartialEq, Eq)]
enum Col {
    L,
    C,
    R,
}

struct Def {
    id: usize,
    key: &'static str,
    title: &'static str,
    icon: Icon,
    width: f32,
    col: Col,
    /// Panel this one stacks under by default (the mock's `DEF` second field).
    under: Option<usize>,
    /// Open on first run, like the mock's `DEF[id][2]`.
    start_open: bool,
}

/// Dock order, which is also the mock's DOM order.
const DEFS: &[Def] = &[
    Def { id: P_IMPULSE, key: "impulse", title: "Impulse", icon: Icon::Impulse, width: 320.0, col: Col::L, under: None, start_open: true },
    Def { id: P_RACECAM, key: "racecam", title: "RaceCam", icon: Icon::Racecam, width: 290.0, col: Col::L, under: Some(P_IMPULSE), start_open: false },
    Def { id: P_BUILD, key: "build", title: "World builder", icon: Icon::Build, width: 360.0, col: Col::R, under: None, start_open: true },
    Def { id: P_VEHICLES, key: "vehicles", title: "Vehicles", icon: Icon::Vehicles, width: 320.0, col: Col::C, under: Some(P_PLAYERS), start_open: true },
    Def { id: P_PLAYERS, key: "players", title: "Players", icon: Icon::Players, width: 600.0, col: Col::C, under: None, start_open: true },
    Def { id: P_TELEPORT, key: "teleport", title: "Teleport", icon: Icon::Teleport, width: 400.0, col: Col::C, under: None, start_open: false },
    Def { id: P_EMOTES, key: "emotes", title: "Emotes", icon: Icon::Emotes, width: 200.0, col: Col::R, under: Some(P_RACECAM), start_open: false },
    Def { id: P_LOG, key: "log", title: "Command log", icon: Icon::Log, width: 340.0, col: Col::L, under: Some(P_IMPULSE), start_open: true },
];

fn def(id: usize) -> &'static Def {
    DEFS.iter().find(|d| d.id == id).expect("panel id")
}

fn index_of(id: usize) -> usize {
    DEFS.iter().position(|d| d.id == id).expect("panel id")
}

const EMOTES: &[(&str, &str)] = &[
    ("Wave", "/Wave"),
    ("Wave Hands", "/WaveHands"),
    ("Chicken Dance", "/ChickenDance"),
    ("Horse Dance", "/HorseDance"),
    ("Pointing", "/Pointing"),
];

// ---------------------------------------------------------------------------
// state
// ---------------------------------------------------------------------------

#[derive(Default)]
pub struct Forms {
    #[cfg(feature = "admin")]
    build_mode: usize,
    #[cfg(feature = "admin")]
    garage_note: String,
    #[cfg(feature = "admin")]
    pump_name: String,
    #[cfg(feature = "admin")]
    display_id: String,
    #[cfg(feature = "admin")]
    raw_asset: String,
    #[cfg(feature = "admin")]
    show_advanced: bool,
    #[cfg(feature = "admin")]
    dealer: Option<String>,
    #[cfg(feature = "admin")]
    dealer_filter: String,
    #[cfg(feature = "admin")]
    object: Option<String>,
    #[cfg(feature = "admin")]
    object_filter: String,
    #[cfg(feature = "admin")]
    model: Option<String>,
    #[cfg(feature = "admin")]
    model_filter: String,
    #[cfg(feature = "admin")]
    reg_id: String,
    #[cfg(feature = "admin")]
    alias: String,
    #[cfg(feature = "admin")]
    player_filter: String,
    #[cfg(feature = "admin")]
    player_sel: Option<(String, String)>,
    #[cfg(feature = "admin")]
    tab: usize,
    #[cfg(feature = "admin")]
    kind: usize,
    #[cfg(feature = "admin")]
    mute_secs: String,
    #[cfg(feature = "admin")]
    new_name: String,
    #[cfg(feature = "admin")]
    place_filter: String,
    #[cfg(feature = "admin")]
    place: Option<String>,
    tp_filter: String,
    #[cfg(feature = "admin")]
    xyz: [String; 3],
}

/// Deck state that is not persisted: where each panel is this session, its
/// stacking order, which one was clicked last, and its last drawn size.
pub struct Panels {
    forms: Forms,
    pos: [Option<Pos2>; DEFS.len()],
    size: [Vec2; DEFS.len()],
    z: [u32; DEFS.len()],
    next_z: u32,
    top: Option<usize>,
    drag: Option<(usize, Vec2)>,
    /// Panel the dock just opened: put it in a free spot, not on a stack.
    fresh: Option<usize>,
    theme_done: bool,
}

impl Default for Panels {
    fn default() -> Self {
        Self {
            forms: Forms::default(),
            pos: [None; DEFS.len()],
            size: [Vec2::ZERO; DEFS.len()],
            z: [0; DEFS.len()],
            next_z: 10,
            top: None,
            drag: None,
            fresh: None,
            theme_done: false,
        }
    }
}

fn area_id(key: &str) -> Id {
    Id::new(("mt_panel", key))
}

/// Open the panels the mock's `DEF` marks as open on first run.
pub fn seed_default_panels() {
    for d in DEFS.iter().filter(|d| d.start_open) {
        set_panel(d.id, true);
    }
}

// ---------------------------------------------------------------------------
// widgets — the mock's `.btn`, `.seg`, `input`, `.lab`, `.gh`
// ---------------------------------------------------------------------------

#[derive(Copy, Clone, PartialEq, Eq)]
enum Kind {
    Normal,
    #[cfg(feature = "admin")]
    Go,
    #[cfg(feature = "admin")]
    Red,
}

fn galley(ui: &Ui, text: &str, size: f32, color: Color32) -> std::sync::Arc<egui::Galley> {
    ui.painter()
        .layout_no_wrap(text.to_owned(), FontId::proportional(size), color)
}

fn galley_bold(ui: &Ui, text: &str, size: f32, color: Color32) -> std::sync::Arc<egui::Galley> {
    ui.painter()
        .layout_no_wrap(text.to_owned(), t::bold(size), color)
}

fn galley_ctx(
    ctx: &egui::Context,
    text: &str,
    size: f32,
    color: Color32,
) -> std::sync::Arc<egui::Galley> {
    ctx.fonts(|f| f.layout_no_wrap(text.to_owned(), FontId::proportional(size), color))
}

/// `.btn` — 36 px tall, 6 px radius, 6/12 padding.
fn btn(ui: &mut Ui, label: &str, kind: Kind, width: Option<f32>) -> Response {
    let enabled = ui.is_enabled();
    let text = galley(ui, label, t::FONT_BODY, t::INK);
    let w = width.unwrap_or_else(|| (text.size().x + 24.0).max(36.0));
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(w, t::BTN_H), Sense::click());
    let hovered = resp.hovered() && enabled;
    let fill = match kind {
        Kind::Normal if hovered => t::CHIP_HOVER,
        Kind::Normal => t::CHIP,
        #[cfg(feature = "admin")]
        Kind::Go if hovered => t::GO_HOVER,
        #[cfg(feature = "admin")]
        Kind::Go => t::GO,
        #[cfg(feature = "admin")]
        Kind::Red if hovered => t::RED_HOVER,
        #[cfg(feature = "admin")]
        Kind::Red => t::RED_BG,
    };
    let color = if enabled { t::INK } else { t::INK.gamma_multiply(0.4) };
    let p = ui.painter();
    p.rect_filled(rect, t::rounding(t::RADIUS_BTN), fill);
    if !enabled {
        // `.btn:disabled{opacity:.4}` dims the whole control, not just the text.
        p.rect_filled(rect, t::rounding(t::RADIUS_BTN), Color32::from_black_alpha(90));
    }
    p.galley(rect.center() - text.size() / 2.0, text, color);
    if resp.hovered() {
        ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
    }
    resp
}

#[cfg(feature = "admin")]
fn enabled_btn(ui: &mut Ui, on: bool, label: &str, kind: Kind, width: Option<f32>) -> bool {
    let mut hit = false;
    ui.add_enabled_ui(on, |ui| {
        hit = btn(ui, label, kind, width).clicked();
    });
    hit
}

/// `.pair{grid-template-columns:1fr 1fr}`.
#[cfg(feature = "admin")]
fn pair(ui: &mut Ui, left: impl FnOnce(&mut Ui), right: impl FnOnce(&mut Ui)) {
    let each = (ui.available_width() - 6.0) * 0.5;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        ui.allocate_ui_with_layout(
            Vec2::new(each, t::BTN_H),
            Layout::left_to_right(Align::Center),
            |ui| {
                ui.set_width(each);
                left(ui);
            },
        );
        ui.allocate_ui_with_layout(
            Vec2::new(each, t::BTN_H),
            Layout::left_to_right(Align::Center),
            |ui| {
                ui.set_width(each);
                right(ui);
            },
        );
    });
}

/// `.seg` — a 30 px track holding mutually exclusive options.
#[cfg(feature = "admin")]
fn seg(ui: &mut Ui, id: &str, options: &[&str], current: usize, full: bool) -> Option<usize> {
    ui.scope(|ui| {
        ui.spacing_mut().item_spacing = Vec2::ZERO;
        let track = ui.available_width();
        let pad = 3.0;
        let gal: Vec<_> = options
            .iter()
            .map(|o| galley(ui, o, t::FONT_BODY, t::DIM))
            .collect();
        let mut widths: Vec<f32> = if full {
            let each =
                (track - 2.0 * pad - 2.0 * (options.len() as f32 - 1.0)) / options.len() as f32;
            vec![each; options.len()]
        } else {
            gal.iter().map(|g| g.size().x + 22.0).collect()
        };
        // Never let a segment row widen the panel: shave the button padding by
        // the few points a fractionally-measured label can overshoot.
        if !full {
            let sum: f32 =
                widths.iter().sum::<f32>() + 2.0 * pad + 2.0 * (options.len() as f32 - 1.0);
            if sum > track && track > 0.0 {
                let excess = (sum - track) / options.len() as f32;
                for w in widths.iter_mut() {
                    *w = (*w - excess).max(10.0);
                }
            }
        }
        let total: f32 =
            widths.iter().sum::<f32>() + 2.0 * pad + 2.0 * (options.len() as f32 - 1.0);
        let (rect, _) = ui.allocate_exact_size(
            Vec2::new(if full { track } else { total }, t::SEG_H),
            Sense::hover(),
        );
        ui.painter().rect_filled(rect, t::rounding(7.0), t::SEG_BG);
        let mut picked = None;
        let mut x = rect.min.x + pad;
        for (i, (label, w)) in options.iter().zip(&widths).enumerate() {
            let cell = Rect::from_min_size(
                Pos2::new(x, rect.min.y + pad),
                Vec2::new(*w, t::SEG_H - 2.0 * pad),
            );
            let resp = ui.interact(cell, Id::new(("mt_seg", id, i)), Sense::click());
            let on = i == current;
            if on {
                ui.painter().rect_filled(cell, t::rounding(5.0), t::CYAN);
            } else if resp.hovered() {
                ui.painter()
                    .rect_filled(cell, t::rounding(5.0), t::CHIP.gamma_multiply(0.6));
            }
            let color = if on { t::ON_INK } else { t::DIM };
            let g = galley(ui, label, t::FONT_BODY, color);
            ui.painter().galley(cell.center() - g.size() / 2.0, g, color);
            if resp.clicked() {
                picked = Some(i);
            }
            if resp.hovered() {
                ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
            }
            x += w + 2.0;
        }
        picked
    })
    .inner
}

/// `input[type=text|search|number]` — 36 px, 6 px radius, `--line` border,
/// `#0c121a` fill, 10 px side padding.
fn field(ui: &mut Ui, text: &mut String, hint: &str, width: f32, right: bool) -> Response {
    let width = width.max(40.0);
    let inner = width - 22.0;
    egui::Frame::none()
        .fill(t::FIELD)
        .stroke(Stroke::new(1.0_f32, t::LINE))
        .rounding(t::rounding(t::RADIUS_BTN))
        .inner_margin(egui::Margin {
            left: 10.0,
            right: 10.0,
            top: 0.0,
            bottom: 0.0,
        })
        .show(ui, |ui| {
            ui.set_width(inner);
            ui.spacing_mut().item_spacing = Vec2::ZERO;
            let mut edit = egui::TextEdit::singleline(text)
                .hint_text(hint)
                .frame(false)
                .font(FontId::proportional(t::FONT_INPUT))
                .desired_width(inner)
                .vertical_align(Align::Center);
            if right {
                edit = edit.horizontal_align(Align::RIGHT);
            }
            ui.add_sized([inner, t::INPUT_H - 2.0], edit)
        })
        .inner
}

/// `.lab` — the 13 px dim caption above a control.
#[cfg(feature = "admin")]
fn lab(ui: &mut Ui, text: &str) {
    let g = galley(ui, text, t::FONT_SMALL, t::DIM);
    let (rect, _) = ui.allocate_exact_size(Vec2::new(g.size().x, g.size().y + 2.0), Sense::hover());
    ui.painter().galley(rect.min, g, t::DIM);
}

/// `.gh` — 14 px semibold heading inside a `.grp`.
#[cfg(feature = "admin")]
fn gh(ui: &mut Ui, text: &str) {
    let g = galley_bold(ui, text, t::FONT_GH, t::INK);
    let (rect, _) = ui.allocate_exact_size(Vec2::new(g.size().x, g.size().y + 2.0), Sense::hover());
    ui.painter().galley(rect.min, g, t::INK);
}

/// `.note` — a wrapped 13 px dim paragraph.
fn note(ui: &mut Ui, text: &str) {
    ui.add(egui::Label::new(RichText::new(text).size(t::FONT_SMALL).color(t::DIM)).wrap());
}

fn dim_text(ui: &mut Ui, text: &str) {
    note(ui, text);
}

/// `.rrow` — title + command name on the left, a button on the right.
#[cfg(feature = "admin")]
fn rrow(ui: &mut Ui, title: &str, cmd: &str, action: &str, red: bool) -> bool {
    let mut hit = false;
    ui.horizontal(|ui| {
        let action_w = 96.0;
        let text_w = ui.available_width() - action_w - 10.0;
        // Two lines of text set the row height (`.rrow>div{display:grid}`),
        // with the button centred against them rather than stretching the row.
        let title_g = galley(ui, title, t::FONT_BODY, t::INK);
        let cmd_g = galley(ui, cmd, t::FONT_MONO, t::DIM);
        let text_h = title_g.size().y + cmd_g.size().y;
        let row_h = text_h.max(t::BTN_H);
        ui.allocate_ui_with_layout(
            Vec2::new(text_w, row_h),
            Layout::top_down(Align::Min),
            |ui| {
                ui.set_width(text_w);
                ui.spacing_mut().item_spacing.y = 0.0;
                let (r, _) = ui.allocate_exact_size(Vec2::new(text_w, title_g.size().y), Sense::hover());
                ui.painter().galley(r.min, title_g, t::INK);
                let (r2, _) =
                    ui.allocate_exact_size(Vec2::new(text_w, cmd_g.size().y), Sense::hover());
                ui.painter().galley(r2.min, cmd_g, t::DIM);
            },
        );
        let kind = if red { Kind::Red } else { Kind::Normal };
        let pad = (row_h - t::BTN_H) * 0.5;
        if pad > 0.5 {
            ui.add_space(0.0);
        }
        hit = btn(ui, action, kind, Some(action_w)).clicked();
    });
    hit
}

/// A 32 px header button (pin / close) at an explicit rect.
fn hdr_button(ui: &mut Ui, rect: Rect, icon: Icon, active: bool, id: &str) -> Response {
    let resp = ui.interact(rect, Id::new(("mt_hdr", id)), Sense::click());
    let hovered = resp.hovered();
    if hovered {
        ui.painter()
            .rect_filled(rect, t::rounding(t::RADIUS_BTN), t::CHIP);
        ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
    }
    let color = if active {
        t::AMBER
    } else if hovered {
        t::INK
    } else {
        t::DIM
    };
    let box_ = Rect::from_center_size(rect.center(), Vec2::splat(t::HDR_BTN_ICON));
    icons::draw(ui.ctx(), ui.painter(), box_, icon, color);
    resp
}

fn capitalize(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut up = true;
    for c in s.chars() {
        if up {
            out.extend(c.to_uppercase());
        } else {
            out.push(c);
        }
        up = c == ' ';
    }
    out
}

// ---------------------------------------------------------------------------
// the desk
// ---------------------------------------------------------------------------

impl Panels {
    pub fn show(&mut self, ctx: &egui::Context) {
        if !self.theme_done {
            // `Context::set_fonts` only takes effect on the *next* frame, so
            // the first frame after installing would still lay out with the
            // old families — including the semibold one, which does not exist
            // yet. Skip that frame instead of panicking inside epaint.
            t::install(ctx);
            self.theme_done = true;
            return;
        }
        if !any_open() {
            return;
        }
        let state: GameState = match bridge::SHARED.lock() {
            Ok(s) => s.state.clone(),
            Err(_) => return,
        };
        let screen = ctx.screen_rect();
        let live = overlay_on();

        // The scrim, HUD and dock exist only while the overlay is on; pinned
        // panels keep drawing (dimmed, inert) after it closes.
        if live {
            self.scrim(ctx, screen);
            self.hud(ctx, screen);
        }

        for d in DEFS {
            let open = panel_open(d.id);
            let pinned = panel_pinned(d.id);
            if !open && !(pinned && !live) {
                continue;
            }
            let interactive = live && open;
            let mut pos = self.position(d, screen);
            if let Some((id, grab)) = self.drag {
                if id == d.id {
                    if let Some(p) = ctx.input(|i| i.pointer.hover_pos()) {
                        pos = p - grab;
                    }
                }
            }
            if self.fresh == Some(d.id) {
                // The mock leaves a dock-opened panel where `freeSpot()` put
                // it, so that spot is saved rather than recomputed each frame.
                if let Some(spot) = self.free_spot(d, screen) {
                    layout::set(d.key, spot);
                    pos = spot;
                }
                self.fresh = None;
            }
            let rect = self.panel(ctx, d, pos, &state, interactive, !live, pinned);
            let idx = index_of(d.id);
            self.pos[idx] = Some(rect.min);
            self.size[idx] = rect.size();
        }

        if let Some((id, _)) = self.drag {
            if !ctx.input(|i| i.pointer.any_down()) {
                let idx = index_of(id);
                if let Some(p) = self.pos[idx] {
                    layout::set(def(id).key, p);
                }
                self.drag = None;
            }
        }

        if live {
            self.dock(ctx, screen);
        }
        self.toast(ctx, screen);
    }

    /// The game, dimmed and out of reach: a full-screen scrim that swallows
    /// pointer input so a click never lands in the world behind the overlay.
    fn scrim(&self, ctx: &egui::Context, screen: Rect) {
        egui::Area::new(Id::new("mt_scrim"))
            .order(egui::Order::Middle)
            .fixed_pos(screen.min)
            .interactable(true)
            .show(ctx, |ui| {
                let (rect, _) = ui.allocate_exact_size(screen.size(), Sense::click_and_drag());
                ui.painter().rect_filled(rect, t::rounding(0.0), t::SCRIM);
            });
    }

    fn hud(&mut self, ctx: &egui::Context, screen: Rect) {
        let width = screen.width() - 40.0;
        egui::Area::new(Id::new("mt_hud"))
            .order(egui::Order::Foreground)
            .fixed_pos(Pos2::new(screen.min.x + 20.0, screen.min.y + 14.0))
            .interactable(true)
            .show(ctx, |ui| {
                ui.set_width(width);
                ui.spacing_mut().item_spacing = Vec2::ZERO;
                let mark = galley_bold(ui, "MOTOR TOWN ADMIN", 26.0, t::INK);
                let sub = galley(
                    ui,
                    "Ctrl+Shift+F10 toggles · Tab opens Teleport",
                    12.0,
                    t::CYAN,
                );
                let (row, _) = ui.allocate_exact_size(
                    Vec2::new(width, mark.size().y + sub.size().y + 4.0),
                    Sense::hover(),
                );
                ui.painter().galley(
                    Pos2::new(row.min.x + (row.width() - mark.size().x) * 0.5, row.min.y),
                    mark.clone(),
                    t::INK,
                );
                ui.painter().galley(
                    Pos2::new(
                        row.min.x + (row.width() - sub.size().x) * 0.5,
                        row.min.y + mark.size().y + 4.0,
                    ),
                    sub,
                    t::CYAN,
                );

                // `.back` — the label block and the X, right-aligned.
                let x_rect = Rect::from_min_size(
                    Pos2::new(row.max.x - 44.0, row.min.y - 2.0),
                    Vec2::splat(44.0),
                );
                if hdr_button(ui, x_rect, Icon::Close, false, "close-overlay").clicked() {
                    set_overlay(false);
                }
                let title = galley_bold(ui, "Back to game", 17.0, t::INK);
                let sub2 = galley(ui, "Pinned panels stay visible", t::FONT_SMALL, t::DIM);
                let right = x_rect.min.x - 12.0;
                ui.painter().galley(
                    Pos2::new(right - title.size().x, row.min.y + 6.0),
                    title,
                    t::INK,
                );
                ui.painter().galley(
                    Pos2::new(right - sub2.size().x, row.min.y + 26.0),
                    sub2,
                    t::DIM,
                );
            });
    }

    fn dock(&mut self, ctx: &egui::Context, screen: Rect) {
        let tiles = DEFS.len() as f32;
        let inner = tiles * t::TILE + (tiles - 1.0) * t::TILE_GAP + 5.0 + t::TILE_GAP;
        let w = inner + 2.0 * t::DOCK_PAD;
        let h = t::TILE + 2.0 * t::DOCK_PAD;
        let rect = Rect::from_min_size(
            Pos2::new((screen.width() - w) * 0.5, screen.max.y - t::DOCK_BOTTOM - h),
            Vec2::new(w, h),
        );
        let mut hovered: Option<(usize, Rect)> = None;
        egui::Area::new(Id::new("mt_dock"))
            .order(egui::Order::Foreground)
            .fixed_pos(rect.min)
            .interactable(true)
            .show(ctx, |ui| {
                ui.spacing_mut().item_spacing = Vec2::ZERO;
                let (r, _) = ui.allocate_exact_size(rect.size(), Sense::hover());
                ui.painter().rect_filled(r, t::rounding(14.0), t::DOCK_BG);
                ui.painter()
                    .rect_stroke(r, t::rounding(14.0), Stroke::new(1.0_f32, t::LINE));

                let mut x = r.min.x + t::DOCK_PAD;
                let y = r.min.y + t::DOCK_PAD;
                for d in DEFS {
                    let cell = Rect::from_min_size(Pos2::new(x, y), Vec2::splat(t::TILE));
                    let open = panel_open(d.id);
                    let resp = ui.interact(cell, Id::new(("mt_dock_tile", d.key)), Sense::click());
                    let fill = if open {
                        t::TILE_ON
                    } else if resp.hovered() {
                        t::CHIP_HOVER
                    } else {
                        t::CHIP
                    };
                    let p = ui.painter();
                    p.rect_filled(cell, t::rounding(t::RADIUS_PANEL), fill);
                    if open {
                        p.rect_stroke(
                            cell,
                            t::rounding(t::RADIUS_PANEL),
                            Stroke::new(1.0_f32, t::TILE_RING),
                        );
                        // The 4 px dot under an open tile.
                        p.circle_filled(Pos2::new(cell.center().x, cell.max.y - 6.0), 2.0, t::CYAN);
                    }
                    let color = if open {
                        t::CYAN
                    } else if resp.hovered() {
                        t::INK
                    } else {
                        t::DIM
                    };
                    icons::draw(
                        ctx,
                        p,
                        Rect::from_center_size(
                            cell.center() - Vec2::new(0.0, 1.0),
                            Vec2::splat(t::ICON),
                        ),
                        d.icon,
                        color,
                    );
                    if resp.hovered() {
                        ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
                        hovered = Some((d.id, cell));
                    }
                    if resp.clicked() {
                        if open {
                            set_panel(d.id, false);
                        } else {
                            self.fresh = Some(d.id);
                            set_panel(d.id, true);
                            self.raise(d.id);
                        }
                    }
                    x += t::TILE + t::TILE_GAP;
                }

                // `.dock hr` — a 1 px rule with 4 px vertical margin.
                let sep_x = x + 2.0;
                ui.painter().line_segment(
                    [
                        Pos2::new(sep_x, r.min.y + t::DOCK_PAD + 4.0),
                        Pos2::new(sep_x, r.max.y - t::DOCK_PAD - 4.0),
                    ],
                    Stroke::new(1.0_f32, t::LINE),
                );
                x += 5.0 + t::TILE_GAP;

                let reset_cell = Rect::from_min_size(Pos2::new(x, y), Vec2::splat(t::TILE));
                let rr = ui.interact(reset_cell, Id::new(("mt_dock_reset", "reset")), Sense::click());
                let p = ui.painter();
                p.rect_filled(
                    reset_cell,
                    t::rounding(t::RADIUS_PANEL),
                    if rr.hovered() { t::CHIP_HOVER } else { t::CHIP },
                );
                icons::draw(
                    ctx,
                    p,
                    Rect::from_center_size(reset_cell.center(), Vec2::splat(t::ICON)),
                    Icon::Reset,
                    if rr.hovered() { t::INK } else { t::DIM },
                );
                if rr.hovered() {
                    ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
                    hovered = Some((usize::MAX, reset_cell));
                }
                if rr.clicked() {
                    self.reset_layout();
                }
            });

        // Tooltip above the hovered tile, in the panels' own glass.
        if let Some((id, cell)) = hovered {
            let label = if id == usize::MAX {
                "Reset layout"
            } else {
                def(id).title
            };
            let g = galley_ctx(ctx, label, t::FONT_SMALL, t::INK);
            let pad = Vec2::new(10.0, 6.0);
            let size = g.size() + pad * 2.0;
            let rect = Rect::from_min_size(
                Pos2::new(cell.center().x - size.x * 0.5, cell.min.y - 12.0 - size.y),
                size,
            );
            let p = ctx.layer_painter(egui::LayerId::new(
                egui::Order::Tooltip,
                Id::new("mt_dock_tip"),
            ));
            p.rect_filled(rect, t::rounding(7.0), t::HEAD);
            p.rect_stroke(rect, t::rounding(7.0), Stroke::new(1.0_f32, t::LINE));
            p.galley(rect.min + pad, g, t::INK);
        }
    }

    fn toast(&self, ctx: &egui::Context, screen: Rect) {
        let Some(msg) = current_toast() else {
            return;
        };
        let g = galley_ctx(ctx, &msg, t::FONT_BODY, t::INK);
        let size = g.size() + Vec2::new(28.0, 16.0);
        let rect = Rect::from_min_size(
            Pos2::new((screen.width() - size.x) * 0.5, screen.max.y - 92.0 - size.y),
            size,
        );
        let p = ctx.layer_painter(egui::LayerId::new(
            egui::Order::Tooltip,
            Id::new("mt_toast"),
        ));
        p.rect_filled(rect, t::rounding(8.0), t::TOAST);
        p.galley(rect.min + Vec2::new(14.0, 8.0), g, t::INK);
    }

    fn raise(&mut self, id: usize) {
        self.next_z += 1;
        self.z[index_of(id)] = self.next_z;
        self.top = Some(id);
    }

    fn reset_layout(&mut self) {
        layout::reset();
        self.pos = [None; DEFS.len()];
        self.size = [Vec2::ZERO; DEFS.len()];
        self.drag = None;
        self.top = None;
    }

    /// Where this panel draws this frame. A dragged or dock-placed panel has a
    /// saved position; everything else follows the mock's `defPos()` live, so
    /// a panel that sits "under" another moves down as that one grows.
    fn position(&self, d: &Def, screen: Rect) -> Pos2 {
        if let Some(p) = layout::get(d.key) {
            return p;
        }
        self.default_pos(d, screen)
    }

    /// The mock's `defPos()`: a column and the panel it sits under.
    fn default_pos(&self, d: &Def, screen: Rect) -> Pos2 {
        let idx = index_of(d.id);
        let w = if self.size[idx].x > 0.0 {
            self.size[idx].x
        } else {
            d.width
        };
        let x = match d.col {
            Col::L => screen.min.x + 14.0,
            Col::R => screen.max.x - w - 14.0,
            Col::C => (screen.width() - w) * 0.5,
        };
        let y = match d.under {
            Some(under) if panel_open(under) => {
                let u = index_of(under);
                self.pos[u].map_or(92.0, |p| p.y) + self.size[u].y + 12.0
            }
            _ => 92.0,
        };
        // `Math.max(76, …)`: never under the HUD strip.
        Pos2::new(x, y.max(92.0))
    }

    /// First 16 px grid spot that covers no other open panel (`freeSpot()`).
    fn free_spot(&self, d: &Def, screen: Rect) -> Option<Pos2> {
        let others: Vec<Rect> = DEFS
            .iter()
            .filter(|o| o.id != d.id && panel_open(o.id))
            .filter_map(|o| {
                let idx = index_of(o.id);
                let p = self.pos[idx]?;
                Some(Rect::from_min_size(p, self.size[idx]))
            })
            .collect();
        let h = 320.0f32.max(self.size[index_of(d.id)].y);
        let mut y = 92.0;
        while y + h <= screen.height() - 90.0 {
            let mut x = 14.0;
            while x + width_of(d) <= screen.width() - 14.0 {
                let test = Rect::from_min_size(Pos2::new(x, y), Vec2::new(width_of(d), h)).expand(8.0);
                if !others.iter().any(|o| o.intersects(test)) {
                    return Some(Pos2::new(x, y));
                }
                x += 16.0;
            }
            y += 16.0;
        }
        None
    }

    /// One panel. Returns its rect.
    fn panel(
        &mut self,
        ctx: &egui::Context,
        d: &Def,
        pos: Pos2,
        state: &GameState,
        interactive: bool,
        dimmed: bool,
        pinned: bool,
    ) -> Rect {
        let width = d.width;
        let focused = self.top == Some(d.id);
        let previous = self.size[index_of(d.id)];
        let draw_pos = pos.round();

        let area = egui::Area::new(area_id(d.key))
            .order(egui::Order::Foreground)
            .fixed_pos(draw_pos)
            .interactable(interactive);
        let shown = area.show(ctx, |ui| {
            ui.set_width(width);
            ui.spacing_mut().item_spacing = Vec2::ZERO;

            // Soft drop shadow from the previous frame's rect: epaint has no
            // blur, so three offset rounded rects stand in for one CSS shadow.
            if previous.y > 0.0 {
                let base = Rect::from_min_size(draw_pos, previous).translate(Vec2::new(0.0, 10.0));
                for (grow, alpha) in [(10.0, 24u8), (6.0, 28), (2.0, 34)] {
                    ui.painter().rect_filled(
                        base.expand(grow),
                        t::rounding(t::RADIUS_PANEL + grow),
                        Color32::from_black_alpha(alpha),
                    );
                }
            }

            // `.panel{max-height:calc(100vh - 170px)}` + `.pb{overflow:auto}`:
            // a panel taller than the desk scrolls instead of running off it.
            // `set_max_height` also resets the Ui's cursor to the area's top,
            // so it has to run before the header is allocated, not after.
            let max_body = (ctx.screen_rect().height() - 170.0 - t::HEADER_H - 26.0).max(120.0);
            ui.set_max_height(max_body + t::HEADER_H + 26.0);

            // ── header ───────────────────────────────────────────────────
            let (hdr, hdr_resp) =
                ui.allocate_exact_size(Vec2::new(width, t::HEADER_H), Sense::click_and_drag());
            let top_round = egui::Rounding {
                nw: t::RADIUS_PANEL,
                ne: t::RADIUS_PANEL,
                sw: 0.0,
                se: 0.0,
            };
            ui.painter().rect_filled(hdr, top_round, t::HEAD);

            // `.ph{padding:8px 8px 8px 14px}`, 22 px icon, 8 px gaps.
            let icon_box = Rect::from_min_size(
                Pos2::new(hdr.min.x + 14.0, hdr.center().y - t::ICON * 0.5),
                Vec2::splat(t::ICON),
            );
            icons::draw(ctx, ui.painter(), icon_box, d.icon, t::INK);
            let title = galley_bold(ui, d.title, t::FONT_TITLE, t::CYAN);
            ui.painter().galley(
                Pos2::new(icon_box.max.x + 8.0, hdr.center().y - title.size().y * 0.5),
                title,
                t::CYAN,
            );

            let close_rect = Rect::from_min_size(
                Pos2::new(
                    hdr.max.x - 8.0 - t::HDR_BTN,
                    hdr.center().y - t::HDR_BTN * 0.5,
                ),
                Vec2::splat(t::HDR_BTN),
            );
            let pin_rect = close_rect.translate(Vec2::new(-t::HDR_BTN - 8.0, 0.0));
            if interactive {
                if hdr_button(ui, close_rect, Icon::Close, false, d.key).clicked() {
                    set_panel(d.id, false);
                }
                if hdr_button(ui, pin_rect, Icon::Pin, pinned, d.key).clicked() {
                    toggle_pinned(d.id);
                }
                if hdr_resp.dragged() {
                    if self.drag.is_none() {
                        let grab = hdr_resp
                            .interact_pointer_pos()
                            .map(|p| p - hdr.min)
                            .unwrap_or(Vec2::new(width * 0.5, 20.0));
                        self.drag = Some((d.id, grab));
                        self.raise(d.id);
                    }
                    ctx.set_cursor_icon(CursorIcon::Grabbing);
                } else if hdr_resp.hovered() {
                    ctx.set_cursor_icon(CursorIcon::Grab);
                }
                if hdr_resp.clicked() {
                    self.raise(d.id);
                }
            } else if pinned {
                // `body:not(.on) .panel.pinned .ph button{display:none}`
                icons::draw(
                    ctx,
                    ui.painter(),
                    Rect::from_center_size(pin_rect.center(), Vec2::splat(t::HDR_BTN_ICON)),
                    Icon::Pin,
                    t::AMBER,
                );
            }

            // ── body ─────────────────────────────────────────────────────
            let inner_w = width - 28.0;
            let body = egui::Frame::none().inner_margin(egui::Margin {
                left: 14.0,
                right: 14.0,
                top: 12.0,
                bottom: 14.0,
            });
            let body_shown = body.show(ui, |ui| {
                ui.set_width(inner_w);
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 12.0);
                egui::ScrollArea::vertical()
                    .id_salt(("mt_panel_body", d.key))
                    .max_height(max_body)
                    .auto_shrink([false, true])
                    .show(ui, |ui| {
                        ui.set_width(inner_w);
                        ui.spacing_mut().item_spacing = Vec2::new(6.0, 12.0);
                        if dimmed {
                            // `body:not(.on) .panel.pinned{pointer-events:none}`
                            ui.add_enabled_ui(false, |ui| {
                                self.body(ui, d.id, state);
                            });
                        } else {
                            self.body(ui, d.id, state);
                        }
                    });
            });
            hdr.union(body_shown.response.rect)
        });

        let rect = shown.inner;
        // Border and dimming go on after the content so they sit on top.
        let layer = egui::LayerId::new(egui::Order::Foreground, area_id(d.key));
        let p = ctx.layer_painter(layer);
        let border = if focused { t::LINE_TOP } else { t::LINE };
        p.rect_stroke(rect, t::rounding(t::RADIUS_PANEL), Stroke::new(1.0_f32, border));
        if dimmed {
            p.rect_filled(rect, t::rounding(t::RADIUS_PANEL), Color32::from_black_alpha(46));
        }
        if self.z[index_of(d.id)] > 0 {
            ctx.move_to_top(layer);
        }
        rect
    }
}

fn width_of(d: &Def) -> f32 {
    d.width
}

// ---------------------------------------------------------------------------
// bodies
// ---------------------------------------------------------------------------

impl Panels {
    fn body(&mut self, ui: &mut Ui, id: usize, state: &GameState) {
        // Only the admin bodies read the game state.
        #[cfg(not(feature = "admin"))]
        let _ = state;
        match id {
            #[cfg(feature = "admin")]
            P_IMPULSE => impulse_body(ui, state),
            #[cfg(feature = "admin")]
            P_RACECAM => racecam_body(ui, state),
            #[cfg(feature = "admin")]
            P_BUILD => self.build_body(ui),
            #[cfg(feature = "admin")]
            P_VEHICLES => self.vehicles_body(ui),
            #[cfg(feature = "admin")]
            P_PLAYERS => self.players_body(ui, state),
            P_TELEPORT => self.teleport_body(ui),
            P_EMOTES => self.emotes_body(ui),
            #[cfg(feature = "admin")]
            P_LOG => log_body(ui),
            _ => {}
        }
    }

    #[cfg(feature = "admin")]
    fn build_body(&mut self, ui: &mut Ui) {
        if catalog::idle() {
            catalog::ensure_fetched();
        }
        let f = &mut self.forms;
        let w = ui.available_width();
        if let Some(pick) = seg(ui, "what", &["Garage", "Dealership", "Fuel pump", "Object"], f.build_mode, true) {
            f.build_mode = pick;
        }
        match f.build_mode {
            0 => {
                lab(ui, "Garage name");
                field(ui, &mut f.garage_note, "overlay", w, false);
            }
            1 => {
                lab(ui, "Vehicle this dealership sells");
                let (labels, note_) = catalog::current();
                combo(ui, "dealer", &mut f.dealer_filter, "Search 182 vehicles", &labels, &mut f.dealer, w);
                if let Some(n) = note_ {
                    dim_text(ui, &n);
                }
            }
            2 => {
                lab(ui, "Fuel pump name");
                field(ui, &mut f.pump_name, "e.g. harbor_pump", w, false);
            }
            _ => {
                lab(ui, "Object (40 garage props and fittings)");
                let items: Vec<String> = OBJECTS.iter().map(|(a, _)| (*a).to_string()).collect();
                combo(ui, "object", &mut f.object_filter, "Search objects", &items, &mut f.object, w);
                let toggle = ui
                    .add(
                        egui::Label::new(
                            RichText::new(if f.show_advanced {
                                "Raw asset path instead  ▾"
                            } else {
                                "Raw asset path instead  ▸"
                            })
                            .size(t::FONT_SMALL)
                            .color(t::CYAN),
                        )
                        .sense(Sense::click()),
                    )
                    .clicked();
                if toggle {
                    f.show_advanced = !f.show_advanced;
                }
                if f.show_advanced {
                    field(ui, &mut f.raw_asset, "/Game/…/BP_Thing.BP_Thing_C", w, false);
                }
            }
        }

        // The button and the line it sends follow the mode, as in the mock.
        let (label, line, ready) = match f.build_mode {
            0 => {
                let name = if f.garage_note.trim().is_empty() {
                    "overlay".to_string()
                } else {
                    f.garage_note.trim().to_string()
                };
                ("Place garage here".to_string(), format!("/spawn_garage {name}"), true)
            }
            1 => {
                let picked = f.dealer.clone().unwrap_or_default();
                (
                    "Place dealership here".to_string(),
                    format!("/spawn_dealership {picked}"),
                    !picked.is_empty(),
                )
            }
            2 => {
                let name = f.pump_name.trim().to_string();
                let line = if name.is_empty() {
                    "/spawn_fuel_pump".to_string()
                } else {
                    format!("/spawn_fuel_pump {name}")
                };
                ("Place fuel pump here".to_string(), line, !name.is_empty())
            }
            _ => {
                let alias = f.object.clone().unwrap_or_default();
                let raw = f.raw_asset.trim().to_string();
                let line = if !raw.is_empty() {
                    format!("/spawn_asset {raw}")
                } else if alias.is_empty() {
                    "/spawn_object".to_string()
                } else {
                    format!("/spawn_object {alias}")
                };
                let ready = !alias.is_empty() || !raw.is_empty();
                ("Place object here".to_string(), line, ready)
            }
        };
        if enabled_btn(ui, ready, &label, Kind::Go, Some(w)) {
            send_chat(line.clone());
        }
        note(ui, &format!("Sends {line}"));

        // `.grp` — remove near me
        group_block(ui, |ui| {
            gh(ui, "Remove near me (within 10 m)");
            if rrow(ui, "Garages", "/remove_garage", "Remove", true) {
                send_chat("/remove_garage".into());
            }
            if rrow(ui, "Fuel pumps", "/remove_fuel_pump", "Remove", true) {
                send_chat("/remove_fuel_pump".into());
            }
        });

        // `.grp` — restore after a restart
        group_block(ui, |ui| {
            gh(ui, "Restore after a server restart");
            note(ui, "Recreates everything flagged to spawn on restart.");
            if rrow(ui, "Garages", "/spawn_garages", "Restore", false) {
                send_chat("/spawn_garages".into());
            }
            if rrow(ui, "Dealerships", "/spawn_dealerships", "Restore", false) {
                send_chat("/spawn_dealerships".into());
            }
            let id = f.display_id.trim().to_string();
            let line = if id.is_empty() {
                "/spawn_displays".to_string()
            } else {
                format!("/spawn_displays {id}")
            };
            if rrow(ui, "Display vehicles", &line, "Restore", false) {
                send_chat(line.clone());
            }
            field(ui, &mut f.display_id, "all, or one id", w, false);
            if rrow(ui, "World assets", "/spawn_assets", "Restore", false) {
                send_chat("/spawn_assets".into());
            }
            if rrow(ui, "Vehicle decals", "/apply_world_vehicles", "Reapply", false) {
                send_chat("/apply_world_vehicles".into());
            }
        });

        note(
            ui,
            "Chat commands for amc-backend (prod). Replies show in game chat; every line sent is in the Command log.",
        );
    }

    #[cfg(feature = "admin")]
    fn vehicles_body(&mut self, ui: &mut Ui) {
        if catalog::idle() {
            catalog::ensure_fetched();
        }
        let f = &mut self.forms;
        let w = ui.available_width();
        let (labels, cat_note) = catalog::current();

        gh(ui, "Spawn a model at my position");
        let spawn_w = 84.0;
        let row_w = ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            combo(
                ui,
                "model",
                &mut f.model_filter,
                "Search 182 models",
                &labels,
                &mut f.model,
                w - spawn_w - 6.0,
            );
            let ready = f.model.is_some();
            if enabled_btn(ui, ready, "Spawn", Kind::Go, Some(spawn_w)) {
                if let Some(m) = f.model.clone() {
                    send_chat(format!("/spawn {m}"));
                }
            }
        });
        let _ = row_w;
        if let Some(n) = cat_note {
            dim_text(ui, &n);
        }
        let line = match &f.model {
            Some(m) => format!("Sends /spawn {m}"),
            None => "Sends /spawn <model>".to_string(),
        };
        note(ui, &line);

        gh(ui, "Registered vehicle by id");
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            field(ui, &mut f.reg_id, "e.g. 4412", w - spawn_w - 6.0, true);
            let id = f.reg_id.trim().to_string();
            let numeric = !id.is_empty() && id.chars().all(|c| c.is_ascii_digit());
            if enabled_btn(ui, numeric, "Spawn", Kind::Go, Some(spawn_w)) {
                send_chat(format!("/spawn {id}"));
            }
        });

        gh(ui, "My saved vehicles");
        let save_w = 96.0;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            field(ui, &mut f.alias, "Name", w - spawn_w - save_w - 12.0, false);
            let name = f.alias.trim().to_string();
            let ready = !name.is_empty();
            if enabled_btn(ui, ready, "Spawn", Kind::Go, Some(spawn_w)) {
                send_chat(format!("/spawn_vehicle {name}"));
            }
            if enabled_btn(ui, ready, "Save mine", Kind::Normal, Some(save_w)) {
                send_chat(format!("/save_vehicle {name}"));
            }
        });
    }

    #[cfg(feature = "admin")]
    fn players_body(&mut self, ui: &mut Ui, state: &GameState) {
        if report::players_idle() {
            report::ensure_players(&state.api_url);
        }
        let (players, players_note) = report::players();
        let f = &mut self.forms;
        let self_guid = state.self_guid.clone();
        let state_name = state.self_name.clone();

        let total = ui.available_width();
        let left_w = 170.0;
        let right_w = total - left_w - 14.0;
        ui.horizontal_top(|ui| {
            ui.spacing_mut().item_spacing.x = 14.0;
            ui.allocate_ui_with_layout(
                Vec2::new(left_w, 0.0),
                Layout::top_down(Align::Min),
                |ui| {
                    ui.set_width(left_w);
                    ui.spacing_mut().item_spacing.y = 6.0;
                    field(ui, &mut f.player_filter, "Filter players", left_w, false);
                    if let Some(n) = players_note {
                        dim_text(ui, &n);
                    }
                    let needle = f.player_filter.to_lowercase();
                    let mut pick: Option<(String, String)> = None;
                    egui::ScrollArea::vertical()
                        .id_salt("mt_players")
                        .max_height(340.0)
                        .auto_shrink([false, true])
                        .show(ui, |ui| {
                            ui.set_width(left_w);
                            ui.spacing_mut().item_spacing = Vec2::new(0.0, 2.0);
                            if !self_guid.is_empty() {
                                let me = players
                                    .iter()
                                    .find(|p| p.guid == self_guid)
                                    .map(|p| p.name.clone())
                                    .unwrap_or_else(|| {
                                        if state_name.is_empty() {
                                            "me".into()
                                        } else {
                                            state_name.clone()
                                        }
                                    });
                                let on = f.player_sel.as_ref().is_some_and(|(g, _)| *g == self_guid);
                                if row(ui, left_w, &format!("{me} (me)"), on) {
                                    pick = Some((self_guid.clone(), me));
                                }
                            }
                            for p in players.iter().filter(|p| {
                                p.guid != self_guid && p.name.to_lowercase().contains(&needle)
                            }) {
                                let on = f.player_sel.as_ref().is_some_and(|(g, _)| *g == p.guid);
                                if row(ui, left_w, &p.name, on) {
                                    pick = Some((p.guid.clone(), p.name.clone()));
                                }
                            }
                        });
                    if let Some(p) = pick {
                        f.player_sel = Some(p);
                    }
                },
            );
            ui.allocate_ui_with_layout(
                Vec2::new(right_w, 0.0),
                Layout::top_down(Align::Min),
                |ui| {
                    ui.set_width(right_w);
                    ui.spacing_mut().item_spacing.y = 10.0;
                    moderation(ui, f, &state_name, right_w);
                },
            );
        });
    }

    fn teleport_body(&mut self, ui: &mut Ui) {
        let f = &mut self.forms;
        let (names, note_) = teleports::current();
        let w = ui.available_width();
        field(ui, &mut f.tp_filter, "Search locations", w, false);
        if let Some(n) = note_ {
            dim_text(ui, &n);
        }
        let needle = f.tp_filter.to_lowercase();
        let cols = (((w + 6.0) / (132.0 + 6.0)).floor() as usize).max(1);
        let cell_w = (w - 6.0 * (cols as f32 - 1.0)) / cols as f32;
        let mut go: Option<String> = None;
        egui::ScrollArea::vertical()
            .id_salt("mt_tp_list")
            .max_height(300.0)
            .auto_shrink([false, true])
            .show(ui, |ui| {
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 6.0);
                let items: Vec<&String> = names
                    .iter()
                    .filter(|n| n.to_lowercase().contains(&needle))
                    .collect();
                for chunk in items.chunks(cols) {
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 6.0;
                        for name in chunk {
                            // `.tp .btn{text-transform:capitalize}`
                            let label = capitalize(name);
                            let g = galley(ui, &label, t::FONT_BODY, t::INK);
                            let (rect, resp) =
                                ui.allocate_exact_size(Vec2::new(cell_w, t::BTN_H), Sense::click());
                            let p = ui.painter();
                            p.rect_filled(
                                rect,
                                t::rounding(t::RADIUS_BTN),
                                if resp.hovered() { t::CHIP_HOVER } else { t::CHIP },
                            );
                            let pos = Pos2::new(rect.min.x + 12.0, rect.center().y - g.size().y * 0.5);
                            p.with_clip_rect(rect).galley(pos, g, t::INK);
                            if resp.hovered() {
                                ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
                            }
                            if resp.clicked() {
                                go = Some((*name).clone());
                            }
                        }
                    });
                }
            });
        if let Some(name) = go {
            bridge::send(Command::Teleport(name));
        }

        // `.xyz` — the coordinates row. `/tp x y z` is an admin chat command,
        // so the player build has no row to offer.
        #[cfg(feature = "admin")]
        {
        let each = (w - 12.0 - 44.0 - 18.0 - 66.0) / 3.0;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            lab(ui, "Coordinates");
            for (i, hint) in ["X", "Y", "Z"].iter().enumerate() {
                field(ui, &mut f.xyz[i], hint, each, true);
            }
            let ready = f
                .xyz
                .iter()
                .all(|v| !v.trim().is_empty() && v.trim().parse::<f64>().is_ok());
            if enabled_btn(ui, ready, "Go", Kind::Normal, Some(44.0)) {
                send_chat(format!(
                    "/tp {} {} {}",
                    f.xyz[0].trim(),
                    f.xyz[1].trim(),
                    f.xyz[2].trim()
                ));
            }
        });
        }
    }

    fn emotes_body(&mut self, ui: &mut Ui) {
        let w = ui.available_width();
        ui.spacing_mut().item_spacing.y = 6.0;
        for (label, cmd) in EMOTES {
            if btn(ui, label, Kind::Normal, Some(w)).clicked() {
                bridge::send(Command::Emote((*cmd).into()));
            }
        }
    }
}

// ---------------------------------------------------------------------------
// bodies that do not touch `Panels`
// ---------------------------------------------------------------------------

#[cfg(feature = "admin")]
fn impulse_body(ui: &mut Ui, state: &GameState) {
    let w = ui.available_width();

    // `.meter` — aimed actor on the left, class and range on the right.
    let mass = match state.aimed_mass_kg {
        Some(kg) if kg > 0.0 => format!("{kg:.0} kg"),
        _ => "—".to_string(),
    };
    let right = if state.aimed_class.is_empty() {
        "nothing".to_string()
    } else {
        match state.aimed_distance_m {
            Some(d) => format!("{} · {d:.0} m", state.aimed_class),
            None => state.aimed_class.clone(),
        }
    };
    let (rect, _) = ui.allocate_exact_size(Vec2::new(w, 62.0), Sense::hover());
    let p = ui.painter();
    p.rect_filled(rect, t::rounding(8.0), t::FIELD);
    let cap = galley(ui, "Aimed actor", t::FONT_SMALL, t::DIM);
    p.galley(rect.min + Vec2::new(12.0, 9.0), cap, t::DIM);
    let big = galley_bold(ui, &mass, t::FONT_METER, t::INK);
    p.galley(rect.min + Vec2::new(12.0, 25.0), big, t::INK);
    let side = galley(ui, &right, t::FONT_SMALL, t::DIM);
    p.galley(
        Pos2::new(rect.max.x - 12.0 - side.size().x, rect.min.y + 28.0),
        side,
        t::DIM,
    );

    // Strength: − [value] +, unit line underneath.
    lab(ui, "Strength");
    let speed = state.impulse_mode == "speed";
    let value = if speed {
        state.speed_kmh
    } else {
        state.impulse_strength
    };
    let step_w = 44.0;
    let field_w = w - step_w * 2.0 - 12.0;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        if btn(ui, "−", Kind::Normal, Some(step_w)).clicked() {
            bridge::apply(if speed {
                Command::SetSpeedKmh((value - 5.0).max(0.0))
            } else {
                Command::SetImpulseStrength(value * 0.5)
            });
        }
        let mut text = format!("{value:.0}");
        if field(ui, &mut text, "", field_w, true).changed() {
            if let Ok(v) = text.trim().parse::<f64>() {
                bridge::apply(if speed {
                    Command::SetSpeedKmh(v)
                } else {
                    Command::SetImpulseStrength(v)
                });
            }
        }
        if btn(ui, "+", Kind::Normal, Some(step_w)).clicked() {
            bridge::apply(if speed {
                Command::SetSpeedKmh(value + 5.0)
            } else {
                Command::SetImpulseStrength(value * 2.0)
            });
        }
    });
    note(
        ui,
        if speed {
            "km/h target speed · ± steps 5"
        } else {
            "raw impulse · − halves, + doubles"
        },
    );

    // `.grid2` — label column beside the segment column.
    let rows: [(&str, &[&str], usize); 4] = [
        ("Mode", &["raw", "speed"], if speed { 1 } else { 0 }),
        (
            "Direction",
            &["angled", "ray", "up"],
            match state.direction.as_str() {
                "ray" => 1,
                "up" => 2,
                _ => 0,
            },
        ),
        (
            "Origin",
            &["impact", "com"],
            if state.origin == "com" { 1 } else { 0 },
        ),
        (
            "Right click",
            &["despawn", "trunk", "engine"],
            match state.right_click.as_str() {
                "trunk" => 1,
                "engine" => 2,
                _ => 0,
            },
        ),
    ];
    // `.grid2{grid-template-columns:auto 1fr}`: the label column is as wide as
    // its widest label, so the segments start at the same x on every row.
    let lab_w = rows
        .iter()
        .map(|(l, _, _)| galley(ui, l, t::FONT_SMALL, t::DIM).size().x)
        .fold(0.0f32, f32::max);
    for (label, options, current) in rows {
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 12.0;
            let slab = galley(ui, label, t::FONT_SMALL, t::DIM);
            let (r, _) =
                ui.allocate_exact_size(Vec2::new(lab_w, t::SEG_H), Sense::hover());
            ui.painter()
                .galley(Pos2::new(r.min.x, r.center().y - slab.size().y * 0.5), slab, t::DIM);
            if let Some(pick) = seg(ui, label, options, current, false) {
                let v = options[pick].to_string();
                match label {
                    "Mode" => bridge::apply(Command::SetImpulseMode(v)),
                    "Direction" => bridge::apply(Command::SetDirection(v)),
                    "Origin" => bridge::apply(Command::SetOrigin(v)),
                    _ => bridge::apply(Command::SetRightClick(v)),
                }
            }
        });
    }

    // `.acts` — 2 × 2.
    lab(ui, "Act on aimed actor");
    let each = (w - 6.0) * 0.5;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        if btn(ui, "Impulse", Kind::Go, Some(each)).clicked() {
            bridge::apply(Command::Trigger("impulse".into()));
        }
        if btn(ui, "Despawn", Kind::Normal, Some(each)).clicked() {
            bridge::apply(Command::Trigger("despawn".into()));
        }
    });
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        if btn(ui, "Door", Kind::Normal, Some(each)).clicked() {
            bridge::apply(Command::Trigger("door".into()));
        }
        if btn(ui, "Engine", Kind::Normal, Some(each)).clicked() {
            bridge::apply(Command::Trigger("engine".into()));
        }
    });
}

#[cfg(feature = "admin")]
fn racecam_body(ui: &mut Ui, state: &GameState) {
    let w = ui.available_width();
    let Some(rc) = &state.racecam else {
        note(ui, "RaceCam is not loaded on this client.");
        return;
    };

    let (text, fill, ink) = if rc.armed {
        ("ARMED", t::AMBER, Color32::from_rgb(0x1d, 0x13, 0x00))
    } else {
        ("STANDBY", t::CHIP, t::DIM)
    };
    let g = galley_bold(ui, text, 14.0, ink);
    let pill = Vec2::new(g.size().x + 20.0, g.size().y + 4.0);
    let (rect, _) = ui.allocate_exact_size(Vec2::new(w, pill.y.max(24.0)), Sense::hover());
    let p = ui.painter();
    let pill_rect = Rect::from_min_size(rect.min, pill);
    p.rect_filled(pill_rect, t::rounding(pill.y * 0.5), fill);
    p.galley(pill_rect.min + Vec2::new(10.0, 2.0), g, ink);
    let plan = galley(ui, &format!("plan {}", rc.plan_id), t::FONT_SMALL, t::DIM);
    p.galley(
        Pos2::new(rect.max.x - plan.size().x, rect.min.y + 4.0),
        plan,
        t::DIM,
    );

    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 4.0;
        note(ui, "Live event:");
        ui.add(egui::Label::new(
            RichText::new(rc.current_event.clone().unwrap_or_else(|| "none".into()))
                .size(t::FONT_SMALL)
                .color(t::INK)
                .strong(),
        ));
    });

    let kind = if rc.current_event.is_some() {
        Kind::Go
    } else {
        Kind::Normal
    };
    if btn(ui, "Load current event & open panel", kind, Some(w)).clicked() {
        bridge::apply(Command::Trigger("racecam_load_event".into()));
    }
    pair(
        ui,
        |ui| {
            if btn(ui, "Open panel", Kind::Normal, Some(ui.available_width())).clicked() {
                bridge::apply(Command::Trigger("racecam_open".into()));
            }
        },
        |ui| {
            let on = rc.armed;
            if enabled_btn(ui, on, "Panic stop", Kind::Red, Some(ui.available_width())) {
                bridge::apply(Command::Trigger("racecam_stop".into()));
            }
        },
    );
    note(ui, &format!("Panel at 127.0.0.1:{}", rc.port));
}

/// The `.split` right-hand column: Report / Moderate tabs.
#[cfg(feature = "admin")]
fn moderation(ui: &mut Ui, f: &mut Forms, me: &str, w: f32) {
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 12.0;
        if let Some(pick) = seg(ui, "ptab", &["Report", "Moderate"], f.tab, false) {
            f.tab = pick;
        }
        let who = f
            .player_sel
            .as_ref()
            .map(|(_, n)| n.clone())
            .unwrap_or_else(|| "No player picked".to_string());
        let g = galley(ui, &who, t::FONT_SMALL, t::DIM);
        let (r, _) = ui.allocate_exact_size(Vec2::new(w - 200.0, g.size().y + 4.0), Sense::hover());
        ui.painter()
            .galley(Pos2::new(r.max.x - g.size().x, r.min.y + 2.0), g, t::DIM);
    });

    if f.tab == 0 {
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            if let Some(pick) = seg(ui, "kind", &["Parts", "Mods"], f.kind, false) {
                f.kind = pick;
            }
            let on = f.player_sel.is_some();
            if enabled_btn(ui, on, "Fetch", Kind::Normal, Some(84.0)) {
                if let Some((guid, name)) = f.player_sel.clone() {
                    report::fetch(&guid, &name, if f.kind == 0 { "parts" } else { "mods" });
                }
            }
            if enabled_btn(ui, true, "Refresh players", Kind::Normal, None) {
                report::reset_players();
            }
        });
        doc(ui, w);
        return;
    }

    let Some((_, who)) = f.player_sel.clone() else {
        note(ui, "Pick a player on the left.");
        return;
    };

    // Two backend rules, both read off the handlers: multi-argument commands
    // split every name but the last on whitespace, and `/exit`, `/cargo`,
    // `/mute`, `/unmute`, `/clear_forced_name` and `/exclusive_unbreak` match
    // the stored name exactly, so a club tag never reaches them.
    let spaced = who.contains(' ');
    let tagged = who.contains('[') || who.contains(']');
    if spaced {
        warn(ui, "This name has a space. Commands that take more after the name read only its first word, so those buttons are off.");
    }
    if tagged {
        warn(ui, "This name carries a tag prefix. Force exit, check cargo, mute, unmute, name lock and re-arm match the stored name exactly, so those buttons are off.");
    }

    gh(ui, "Teleport");
    pair(
        ui,
        |ui| {
            if enabled_btn(ui, !spaced, "Go to them", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/tpto {who}"));
            }
        },
        |ui| {
            let on = !spaced && !me.is_empty();
            if enabled_btn(ui, on, "Bring to me", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/tpto {who} {me}"));
            }
        },
    );
    let send_w = 84.0;
    let places = teleports::current().0;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        combo(
            ui,
            "place",
            &mut f.place_filter,
            "Send them to…",
            &places,
            &mut f.place,
            w - send_w - 6.0,
        );
        let ready = !spaced && f.place.is_some();
        if enabled_btn(ui, ready, "Send", Kind::Normal, Some(send_w)) {
            if let Some(place) = f.place.clone() {
                send_chat(format!("/tp {who} {place}"));
            }
        }
    });

    rule(ui, w);
    gh(ui, "Vehicle");
    pair(
        ui,
        |ui| {
            if enabled_btn(ui, !tagged, "Force exit", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/exit {who}"));
            }
        },
        |ui| {
            if enabled_btn(ui, !tagged, "Check cargo", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/cargo {who}"));
            }
        },
    );

    rule(ui, w);
    gh(ui, "Chat");
    let mute_w = 84.0;
    let unmute_w = 88.0;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        field(
            ui,
            &mut f.mute_secs,
            "Seconds (blank: always)",
            w - mute_w - unmute_w - 12.0,
            true,
        );
        if enabled_btn(ui, !tagged, "Mute", Kind::Red, Some(mute_w)) {
            let secs = f.mute_secs.trim().to_string();
            let line = if secs.is_empty() {
                format!("/mute {who}")
            } else {
                format!("/mute {who} {secs}")
            };
            send_chat(line);
        }
        if enabled_btn(ui, !tagged, "Unmute", Kind::Normal, Some(unmute_w)) {
            send_chat(format!("/unmute {who}"));
        }
    });

    rule(ui, w);
    gh(ui, "Police and locks");
    pair(
        ui,
        |ui| {
            if enabled_btn(ui, true, "Set wanted", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/setwanted {who}"));
            }
        },
        |ui| {
            if enabled_btn(ui, true, "No-teleport lock", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/noteleport {who}"));
            }
        },
    );

    rule(ui, w);
    gh(ui, "Name and progression");
    let rename_w = 104.0;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        field(ui, &mut f.new_name, "New name (max 20)", w - rename_w - 6.0, false);
        let ready = !spaced && !tagged && !f.new_name.trim().is_empty();
        if enabled_btn(ui, ready, "Force rename", Kind::Normal, Some(rename_w)) {
            let new = f.new_name.trim().to_string();
            send_chat(format!("/force_rename {who} {new}"));
        }
    });
    pair(
        ui,
        |ui| {
            if enabled_btn(ui, !tagged, "Clear name lock", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/clear_forced_name {who}"));
            }
        },
        |ui| {
            if enabled_btn(ui, !tagged, "Re-arm exclusive", Kind::Normal, Some(ui.available_width())) {
                send_chat(format!("/exclusive_unbreak {who}"));
            }
        },
    );

    note(
        ui,
        "No-teleport lock toggles, and Set wanted refuses a player who is already wanted.",
    );
}

/// `.grp{display:grid;gap:8px;padding-bottom:12px;border-bottom:1px solid}`:
/// a heading and its controls 8 px apart, ruled at the bottom.
#[cfg(feature = "admin")]
fn group_block(ui: &mut Ui, add: impl FnOnce(&mut Ui)) {
    let x0 = ui.cursor().min.x;
    let w = ui.available_width();
    ui.vertical(|ui| {
        ui.spacing_mut().item_spacing.y = 8.0;
        add(ui);
    });
    let y = ui.cursor().min.y + 12.0;
    ui.painter().line_segment(
        [Pos2::new(x0, y), Pos2::new(x0 + w, y)],
        Stroke::new(1.0_f32, t::LINE),
    );
    ui.add_space(1.0);
}

#[cfg(feature = "admin")]
fn rule(ui: &mut Ui, w: f32) {
    let y = ui.cursor().min.y - 4.0;
    let x0 = ui.cursor().min.x;
    ui.painter().line_segment(
        [Pos2::new(x0, y), Pos2::new(x0 + w, y)],
        Stroke::new(1.0_f32, t::LINE),
    );
}

#[cfg(feature = "admin")]
fn warn(ui: &mut Ui, text: &str) {
    let w = ui.available_width();
    let g = ui.painter().layout(
        text.to_owned(),
        FontId::proportional(t::FONT_SMALL),
        t::AMBER,
        w - 20.0,
    );
    let h = g.size().y + 16.0;
    let (rect, _) = ui.allocate_exact_size(Vec2::new(w, h), Sense::hover());
    let p = ui.painter();
    p.rect_filled(
        rect,
        t::rounding(6.0),
        Color32::from_rgba_unmultiplied(255, 181, 71, 31),
    );
    p.galley(rect.min + Vec2::new(10.0, 8.0), g, t::AMBER);
}

/// `.doc` — the report the backend renders (title, sections, footer).
#[cfg(feature = "admin")]
fn doc(ui: &mut Ui, w: f32) {
    egui::Frame::none()
        .fill(t::FIELD)
        .rounding(t::rounding(8.0))
        .inner_margin(egui::Margin {
            left: 12.0,
            right: 12.0,
            top: 10.0,
            bottom: 10.0,
        })
        .show(ui, |ui| {
            ui.set_width(w - 24.0);
            // `.doc{min-height:220px}` keeps the report area from collapsing
            // while nothing is loaded.
            ui.set_min_height(200.0);
            ui.spacing_mut().item_spacing.y = 4.0;
            match report::current() {
                report::Report::Idle => note(
                    ui,
                    "Pick a player and press Fetch to see the same report /check_parts sends to chat.",
                ),
                report::Report::Loading(who) => {
                    ui.add(egui::Label::new(
                        RichText::new(format!("Loading {who}…"))
                            .size(t::FONT_SMALL)
                            .color(t::AMBER),
                    ));
                }
                report::Report::Failed(who, why) => {
                    ui.add(egui::Label::new(
                        RichText::new(format!("{who}: {why}"))
                            .size(t::FONT_SMALL)
                            .color(t::RED),
                    ));
                    note(ui, "Offline player, or the report endpoint is not deployed.");
                }
                report::Report::Loaded(who, doc) => {
                    let title = if doc.title.is_empty() {
                        who
                    } else {
                        doc.title.clone()
                    };
                    ui.add(egui::Label::new(
                        RichText::new(title).size(16.0).color(t::INK).strong(),
                    ));
                    if !doc.subtitle.is_empty() {
                        note(ui, &doc.subtitle);
                    }
                    egui::ScrollArea::vertical()
                        .id_salt("mt_doc")
                        .max_height(240.0)
                        .auto_shrink([false, true])
                        .show(ui, |ui| {
                            ui.set_width(w - 24.0);
                            for section in &doc.sections {
                                if !section.heading.is_empty() {
                                    ui.add_space(6.0);
                                    ui.add(egui::Label::new(
                                        RichText::new(section.heading.clone())
                                            .size(t::FONT_BODY)
                                            .color(t::CYAN)
                                            .strong(),
                                    ));
                                }
                                for line in &section.lines {
                                    ui.add(egui::Label::new(
                                        RichText::new(line.clone())
                                            .monospace()
                                            .size(t::FONT_MONO),
                                    ));
                                }
                            }
                            if !doc.footer.is_empty() {
                                ui.add_space(6.0);
                                note(ui, &doc.footer);
                            }
                        });
                }
            }
        });
}

#[cfg(feature = "admin")]
fn log_body(ui: &mut Ui) {
    let w = ui.available_width();
    let rows = cmdlog::snapshot();
    egui::ScrollArea::vertical()
        .id_salt("mt_log")
        .max_height(150.0)
        .auto_shrink([false, true])
        .stick_to_bottom(true)
        .show(ui, |ui| {
            ui.set_width(w);
            ui.spacing_mut().item_spacing.y = 4.0;
            if rows.is_empty() {
                note(ui, "Every command sent from any panel lands here.");
            }
            for (clock, line) in &rows {
                let (rect, _) = ui.allocate_exact_size(Vec2::new(w, 24.0), Sense::hover());
                let p = ui.painter();
                p.rect_filled(rect, t::rounding(5.0), t::FIELD);
                let time = galley(ui, clock, t::FONT_SMALL, t::DIM);
                p.galley(rect.min + Vec2::new(8.0, 5.0), time, t::DIM);
                let body = galley(ui, line, t::FONT_MONO, t::INK);
                p.galley(rect.min + Vec2::new(70.0, 4.0), body, t::INK);
            }
        });
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        let stamp = galley(
            ui,
            &format!("overlay build {}", env!("MT_OVERLAY_BUILD")),
            t::FONT_SMALL,
            t::DIM,
        );
        let (r, _) =
            ui.allocate_exact_size(Vec2::new(w - 102.0, stamp.size().y + 12.0), Sense::hover());
        ui.painter()
            .galley(r.min + Vec2::new(0.0, 6.0), stamp, t::DIM);
        if btn(ui, "Copy log", Kind::Normal, Some(96.0)).clicked() {
            let ok = cmdlog::copy_to_clipboard();
            crate::toast(if ok { "Log copied" } else { "Copy refused" });
        }
    });
}

/// One `.list button`.
#[cfg(feature = "admin")]
fn row(ui: &mut Ui, w: f32, label: &str, selected: bool) -> bool {
    let g = galley(ui, label, t::FONT_BODY, t::INK);
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(w, 31.0), Sense::click());
    let p = ui.painter();
    p.rect_filled(
        rect,
        t::rounding(5.0),
        if selected {
            t::ROW_ON
        } else if resp.hovered() {
            t::CHIP
        } else {
            Color32::TRANSPARENT
        },
    );
    p.with_clip_rect(rect).galley(
        rect.min + Vec2::new(10.0, (31.0 - g.size().y) * 0.5),
        g,
        t::INK,
    );
    if resp.hovered() {
        ui.ctx().set_cursor_icon(CursorIcon::PointingHand);
    }
    resp.clicked()
}

/// `.combo` — an input with a dropdown of matching items while it is in use.
#[cfg(feature = "admin")]
fn combo(
    ui: &mut Ui,
    id: &str,
    filter: &mut String,
    hint: &str,
    items: &[String],
    picked: &mut Option<String>,
    width: f32,
) {
    ui.vertical(|ui| {
        ui.spacing_mut().item_spacing.y = 4.0;
        let resp = field(ui, filter, hint, width, false);
        let open = resp.has_focus() || !filter.trim().is_empty();
        if !open {
            return;
        }
        let needle = filter.to_lowercase();
        let mut choose: Option<String> = None;
        egui::Frame::none()
            .fill(Color32::from_rgb(0x12, 0x1a, 0x24))
            .stroke(Stroke::new(1.0_f32, t::LINE_TOP))
            .rounding(t::rounding(8.0))
            .inner_margin(egui::Margin::same(2.0))
            .show(ui, |ui| {
                ui.set_width(width - 4.0);
                egui::ScrollArea::vertical()
                    .id_salt(("mt_combo", id))
                    .max_height(220.0)
                    .auto_shrink([false, true])
                    .show(ui, |ui| {
                        ui.set_width(width - 4.0);
                        ui.spacing_mut().item_spacing = Vec2::new(0.0, 1.0);
                        let mut shown = 0;
                        for item in items.iter().filter(|i| i.to_lowercase().contains(&needle)) {
                            let on = picked.as_deref() == Some(item.as_str());
                            if row(ui, width - 4.0, item, on) {
                                choose = Some(item.clone());
                            }
                            shown += 1;
                            if shown >= 200 {
                                break;
                            }
                        }
                        if shown == 0 {
                            note(ui, "No match.");
                        }
                    });
            });
        if let Some(pick) = choose {
            *picked = Some(pick);
            filter.clear();
        }
        if items.is_empty() {
            // Nothing loaded yet, or the fetch failed: offer the retry the
            // mock does not have but a dead list needs.
            if btn(ui, "Reload list", Kind::Normal, Some(width)).clicked() {
                catalog::reset();
            }
        }
    });
}

#[cfg(feature = "admin")]
fn send_chat(line: String) {
    bridge::apply(Command::Chat(line));
}

impl Panels {
    /// Rects of everything drawn, in points — the WndProc swallows clicks by
    /// position, so every panel, the dock and the HUD count.
    pub fn open_rects(&self, ctx: &egui::Context) -> Vec<Rect> {
        let mut out = Vec::new();
        for d in DEFS {
            if panel_open(d.id) || panel_pinned(d.id) {
                if let Some(r) = ctx.memory(|m| m.area_rect(area_id(d.key))) {
                    out.push(r);
                }
            }
        }
        for key in ["mt_dock", "mt_hud"] {
            if let Some(r) = ctx.memory(|m| m.area_rect(Id::new(key))) {
                out.push(r);
            }
        }
        out
    }
}

// `OBJECTS` — the backend's `SPAWNABLE_OBJECTS` keys, verbatim.
#[cfg(feature = "admin")]
const OBJECTS: &[(&str, &str)] = &[
    ("engine_crane", "Engine crane (engine hoist)"),
    ("engine_stand", "Engine stand"),
    ("mechanic_lift", "Mechanic vehicle lift"),
    ("car_jack", "Car jack"),
    ("car_ramp", "Car ramp"),
    ("creeper", "Mechanic creeper board"),
    ("workbench", "Workbench with drawers"),
    ("workbench_small", "Small workbench"),
    ("work_table", "Work table with vice"),
    ("tool_cabinet", "Tool cabinet"),
    ("tool_wall", "Tool wall panel"),
    ("tool_box", "Toolbox"),
    ("lift_tool", "Lift tool"),
    ("tyre_rack", "Tyre rack (empty)"),
    ("tyre_rack_full", "Tyre rack with tyres"),
    ("tyre_stack", "Tyre stack"),
    ("tyre_single", "Single tyre"),
    ("parts_washer", "Parts washer"),
    ("air_compressor", "Air compressor tank"),
    ("car_battery", "Car battery"),
    ("radiator", "Radiator"),
    ("turbo", "Turbocharger"),
    ("piston", "Piston"),
    ("camshaft", "Camshaft"),
    ("spark_plug", "Spark plug"),
    ("suspension", "Suspension strut"),
    ("brake_pad", "Brake pad"),
    ("air_filter", "Air filter"),
    ("engine_block", "Old engine block"),
    ("oil_can", "Oil can"),
    ("gas_can", "Fuel can"),
    ("barrel_pump", "Barrel hand pump"),
    ("garage_shell", "Garage building shell (decor)"),
    ("garage_door", "Garage door"),
    ("garage_floor", "Garage floor"),
    ("garage_wall", "Garage wall"),
    ("shelves_tall", "Tall shelving unit"),
    ("wall_shelves", "Wall shelves"),
    ("fuel_pump", "Fuel pump (interactive BP)"),
    ("ev_charger", "EV charger (interactive BP)"),
];
