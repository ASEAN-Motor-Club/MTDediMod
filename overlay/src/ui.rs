//! The overlay itself: HUD strip, bottom dock, and the floating panels the
//! dock opens.
//!
//! Layout, wording and colours follow the redesign mock (`redesign.html`):
//! same panel set, same titles, same labels, same order. Every control is a
//! bridge command; nothing here touches UObjects.

use egui::{Align2, Color32, FontId, RichText, Sense, Stroke};

use crate::bridge::{self, Command, GameState};
use crate::theme as t;
use crate::{
    any_open, layout, overlay_on, panel_open, panel_pinned, set_overlay, set_panel, teleports,
    toggle_panel, toggle_pinned, P_BUILD, P_EMOTES, P_IMPULSE, P_LOG, P_PLAYERS, P_RACECAM,
    P_TELEPORT, P_VEHICLES,
};
#[cfg(feature = "admin")]
use crate::{catalog, cmdlog, report};

/// The palette is applied to the context once, on the first frame that draws.
static THEME_READY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// One panel in the dock.
pub struct Def {
    pub id: usize,
    pub key: &'static str,
    pub title: &'static str,
    pub width: f32,
}

const DEFS: &[Def] = &[
    Def {
        id: P_IMPULSE,
        key: "impulse",
        title: "Impulse",
        width: 320.0,
    },
    Def {
        id: P_RACECAM,
        key: "racecam",
        title: "RaceCam",
        width: 290.0,
    },
    Def {
        id: P_BUILD,
        key: "build",
        title: "World builder",
        width: 360.0,
    },
    Def {
        id: P_VEHICLES,
        key: "vehicles",
        title: "Vehicles",
        width: 320.0,
    },
    Def {
        id: P_PLAYERS,
        key: "players",
        title: "Players",
        width: 600.0,
    },
    Def {
        id: P_TELEPORT,
        key: "teleport",
        title: "Teleport",
        width: 400.0,
    },
    Def {
        id: P_EMOTES,
        key: "emotes",
        title: "Emotes",
        width: 200.0,
    },
    Def {
        id: P_LOG,
        key: "log",
        title: "Command log",
        width: 340.0,
    },
];

const EMOTES: &[(&str, &str)] = &[
    ("Wave", "/Wave"),
    ("Wave Hands", "/WaveHands"),
    ("Chicken Dance", "/ChickenDance"),
    ("Horse Dance", "/HorseDance"),
    ("Pointing", "/Pointing"),
];

/// Garage props the World builder offers, verbatim from the backend's
/// `SPAWNABLE_OBJECTS` keys: `/spawn_object` rejects an unknown alias, so this
/// list is copied, not invented.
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

// ── Chip buttons, captions, segmented controls ─────────────────────────────

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Normal,
    #[cfg(feature = "admin")]
    Go,
    #[cfg(feature = "admin")]
    Red,
    /// Cyan on no fill: the mock's `.btn.link`.
    Ghost,
}

/// A 36 px chip whose colours come from the mock rather than egui's defaults,
/// so hover, disabled (40 % opacity) and the accent variants all match.
fn chip(ui: &mut egui::Ui, label: &str, kind: Kind, width: f32) -> bool {
    chip_sized(ui, label, kind, width, t::CONTROL_H)
}

fn chip_sized(ui: &mut egui::Ui, label: &str, kind: Kind, width: f32, height: f32) -> bool {
    let font = FontId::proportional(t::TEXT);
    let enabled = ui.is_enabled();
    let w = if width > 0.0 {
        width
    } else {
        ui.painter()
            .layout_no_wrap(label.to_owned(), font.clone(), t::INK)
            .size()
            .x
            + 28.0
    };
    let sense = if enabled { Sense::click() } else { Sense::hover() };
    let (rect, resp) = ui.allocate_exact_size(egui::vec2(w, height), sense);

    let (base, hover, fg) = match kind {
        Kind::Normal => (t::CHIP, t::CHIP_HOVER, t::INK),
        #[cfg(feature = "admin")]
        Kind::Go => (t::GO, t::GO_HOVER, t::INK),
        #[cfg(feature = "admin")]
        Kind::Red => (t::RED_BG, t::RED_HOVER, t::INK),
        Kind::Ghost => (Color32::TRANSPARENT, t::CHIP, t::CYAN),
    };
    let fill = if !enabled {
        if kind == Kind::Ghost {
            Color32::TRANSPARENT
        } else {
            t::CHIP.gamma_multiply(0.6)
        }
    } else if resp.hovered() {
        hover
    } else {
        base
    };
    if fill != Color32::TRANSPARENT {
        ui.painter().rect_filled(rect, 6.0, fill);
    }
    let fg = if enabled { fg } else { fg.gamma_multiply(0.4) };
    ui.painter()
        .text(rect.center(), Align2::CENTER_CENTER, label, font, fg);
    enabled && resp.clicked()
}

/// Dim 13 px caption (`.lab`, `.note`).
fn caption(ui: &mut egui::Ui, text: &str) {
    ui.label(RichText::new(text).size(t::SMALL).color(t::DIM));
}

/// Section heading inside a panel body (`.gh`).
#[cfg(feature = "admin")]
fn heading(ui: &mut egui::Ui, text: &str) {
    ui.label(RichText::new(text).size(14.0).strong().color(t::INK));
}

/// The mock's segmented radio group; returns the newly picked option.
#[cfg(feature = "admin")]
fn segmented(ui: &mut egui::Ui, current: &str, options: &[&str]) -> Option<String> {
    let mut picked = None;
    egui::Frame::none()
        .fill(t::SEG_BG)
        .rounding(7.0)
        .inner_margin(egui::Margin::symmetric(3.0, 3.0))
        .show(ui, |ui| {
            ui.spacing_mut().item_spacing.x = 2.0;
            ui.horizontal(|ui| {
                for opt in options {
                    let on = current == *opt;
                    let font = FontId::proportional(14.0);
                    let w = ui
                        .painter()
                        .layout_no_wrap((*opt).to_owned(), font.clone(), t::INK)
                        .size()
                        .x
                        + 20.0;
                    let (rect, resp) =
                        ui.allocate_exact_size(egui::vec2(w, t::SEG_H), Sense::click());
                    if on {
                        ui.painter().rect_filled(rect, 5.0, t::CYAN);
                    } else if resp.hovered() {
                        ui.painter().rect_filled(rect, 5.0, t::CHIP);
                    }
                    let fg = if on {
                        Color32::from_rgb(0x04, 0x12, 0x1a)
                    } else {
                        t::DIM
                    };
                    ui.painter()
                        .text(rect.center(), Align2::CENTER_CENTER, *opt, font, fg);
                    if resp.clicked() && !on {
                        picked = Some((*opt).to_owned());
                    }
                }
            });
        });
    picked
}

// ── Vector icons (the mock's inline SVGs) ──────────────────────────────────

#[derive(Clone, Copy, PartialEq)]
enum Icon {
    Impulse,
    RaceCam,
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

fn icon_for(id: usize) -> Icon {
    match id {
        P_IMPULSE => Icon::Impulse,
        P_RACECAM => Icon::RaceCam,
        P_BUILD => Icon::Build,
        P_VEHICLES => Icon::Vehicles,
        P_PLAYERS => Icon::Players,
        P_TELEPORT => Icon::Teleport,
        P_EMOTES => Icon::Emotes,
        _ => Icon::Log,
    }
}

fn draw_icon(p: &egui::Painter, r: egui::Rect, icon: Icon, c: Color32) {
    let s = Stroke::new(1.8_f32, c);
    let (l, top, rr, b) = (r.left(), r.top(), r.right(), r.bottom());
    let (mx, my) = (r.center().x, r.center().y);
    match icon {
        Icon::Impulse => {
            p.line_segment([egui::pos2(l, my), egui::pos2(mx + 1.0, my)], s);
            p.line_segment([egui::pos2(mx - 3.0, my - 4.0), egui::pos2(mx + 1.0, my)], s);
            p.line_segment([egui::pos2(mx - 3.0, my + 4.0), egui::pos2(mx + 1.0, my)], s);
            p.line_segment([egui::pos2(rr, top + 2.0), egui::pos2(rr, b - 2.0)], s);
        }
        Icon::RaceCam => {
            p.rect_stroke(
                egui::Rect::from_min_max(egui::pos2(l, top + 4.0), egui::pos2(rr - 7.0, b - 2.0)),
                2.0,
                s,
            );
            p.add(egui::Shape::convex_polygon(
                vec![
                    egui::pos2(rr - 6.0, my - 1.0),
                    egui::pos2(rr, my - 5.0),
                    egui::pos2(rr, my + 5.0),
                    egui::pos2(rr - 6.0, my + 1.0),
                ],
                c,
                Stroke::NONE,
            ));
        }
        Icon::Build => {
            p.line_segment([egui::pos2(l, b), egui::pos2(rr, b)], s);
            p.line_segment([egui::pos2(l + 2.0, b), egui::pos2(l + 2.0, my)], s);
            p.line_segment([egui::pos2(l + 2.0, my), egui::pos2(mx, top + 2.0)], s);
            p.line_segment([egui::pos2(mx, top + 2.0), egui::pos2(rr - 2.0, my)], s);
            p.line_segment([egui::pos2(rr - 2.0, my), egui::pos2(rr - 2.0, b)], s);
        }
        Icon::Vehicles => {
            p.line_segment([egui::pos2(l + 2.0, my), egui::pos2(l + 5.0, my - 5.0)], s);
            p.line_segment(
                [egui::pos2(l + 5.0, my - 5.0), egui::pos2(rr - 5.0, my - 5.0)],
                s,
            );
            p.line_segment([egui::pos2(rr - 5.0, my - 5.0), egui::pos2(rr - 2.0, my)], s);
            p.rect_stroke(
                egui::Rect::from_min_max(egui::pos2(l + 2.0, my), egui::pos2(rr - 2.0, b - 4.0)),
                1.0,
                s,
            );
        }
        Icon::Players => {
            p.circle_stroke(egui::pos2(mx - 3.0, my - 3.0), 3.5, s);
            p.circle_stroke(egui::pos2(mx + 5.0, my - 3.0), 2.5, s);
            p.add(egui::Shape::line(
                vec![
                    egui::pos2(l + 1.0, b - 2.0),
                    egui::pos2(l + 3.0, b - 7.0),
                    egui::pos2(mx - 2.0, b - 8.0),
                    egui::pos2(rr - 5.0, b - 6.0),
                    egui::pos2(rr - 1.0, b - 2.0),
                ],
                s,
            ));
        }
        Icon::Teleport => {
            p.add(egui::Shape::line(
                vec![
                    egui::pos2(mx, b - 2.0),
                    egui::pos2(l + 2.0, my + 2.0),
                    egui::pos2(l + 5.0, top + 2.0),
                    egui::pos2(rr - 5.0, top + 2.0),
                    egui::pos2(rr - 2.0, my + 2.0),
                    egui::pos2(mx, b - 2.0),
                ],
                s,
            ));
            p.circle_stroke(egui::pos2(mx, my - 1.0), 2.3, s);
        }
        Icon::Emotes => {
            p.circle_stroke(egui::pos2(mx, my), (rr - l) * 0.42, s);
            p.add(egui::Shape::line(
                vec![
                    egui::pos2(mx - 3.0, my + 2.0),
                    egui::pos2(mx, my + 4.0),
                    egui::pos2(mx + 3.0, my + 2.0),
                ],
                s,
            ));
            p.circle_filled(egui::pos2(mx - 3.0, my - 2.0), 1.0, c);
            p.circle_filled(egui::pos2(mx + 3.0, my - 2.0), 1.0, c);
        }
        Icon::Log => {
            p.rect_stroke(
                egui::Rect::from_min_max(
                    egui::pos2(l + 3.0, top + 1.0),
                    egui::pos2(rr - 3.0, b - 1.0),
                ),
                1.0,
                s,
            );
            for (i, dy) in [0.0_f32, 4.0, 8.0].iter().enumerate() {
                let x2 = if i == 2 { mx } else { rr - 5.0 };
                p.line_segment(
                    [
                        egui::pos2(l + 6.0, my - 3.0 + dy),
                        egui::pos2(x2, my - 3.0 + dy),
                    ],
                    s,
                );
            }
        }
        Icon::Pin => {
            p.add(egui::Shape::line(
                vec![
                    egui::pos2(mx - 3.0, top + 1.0),
                    egui::pos2(mx + 3.0, top + 1.0),
                    egui::pos2(mx + 2.0, my),
                    egui::pos2(mx + 5.0, my + 3.0),
                    egui::pos2(mx - 5.0, my + 3.0),
                    egui::pos2(mx - 2.0, my),
                    egui::pos2(mx - 3.0, top + 1.0),
                ],
                s,
            ));
            p.line_segment([egui::pos2(mx, my + 3.0), egui::pos2(mx, b - 1.0)], s);
        }
        Icon::Close => {
            p.line_segment([egui::pos2(l + 1.0, top + 1.0), egui::pos2(rr - 1.0, b - 1.0)], s);
            p.line_segment([egui::pos2(rr - 1.0, top + 1.0), egui::pos2(l + 1.0, b - 1.0)], s);
        }
        Icon::Reset => {
            p.circle_stroke(egui::pos2(mx, my), (rr - l) * 0.4, s);
            p.add(egui::Shape::line(
                vec![
                    egui::pos2(l + 1.0, my - 4.0),
                    egui::pos2(l + 1.0, my + 1.0),
                    egui::pos2(l + 6.0, my + 1.0),
                ],
                s,
            ));
        }
    }
}

// ── Panel state ────────────────────────────────────────────────────────────

/// Everything the panels let the operator type or pick. Kept in one place so a
/// panel body can borrow it wholesale while the window machinery borrows the
/// layout state.
#[derive(Default)]
pub struct Forms {
    // World builder
    #[cfg(feature = "admin")]
    build_mode: usize,
    #[cfg(feature = "admin")]
    garage_note: String,
    #[cfg(feature = "admin")]
    dealer: Option<String>,
    #[cfg(feature = "admin")]
    dealer_filter: String,
    #[cfg(feature = "admin")]
    pump_name: String,
    #[cfg(feature = "admin")]
    object: Option<String>,
    #[cfg(feature = "admin")]
    object_filter: String,
    #[cfg(feature = "admin")]
    raw_asset: String,
    #[cfg(feature = "admin")]
    show_advanced: bool,
    #[cfg(feature = "admin")]
    display_id: String,
    // Vehicles
    #[cfg(feature = "admin")]
    model: Option<String>,
    #[cfg(feature = "admin")]
    model_filter: String,
    #[cfg(feature = "admin")]
    reg_id: String,
    #[cfg(feature = "admin")]
    alias: String,
    // Players
    #[cfg(feature = "admin")]
    player_filter: String,
    #[cfg(feature = "admin")]
    player_sel: Option<(String, String)>,
    #[cfg(feature = "admin")]
    players_tab: usize,
    #[cfg(feature = "admin")]
    report_kind: usize,
    #[cfg(feature = "admin")]
    doc_key: String,
    #[cfg(feature = "admin")]
    place: Option<String>,
    #[cfg(feature = "admin")]
    place_filter: String,
    #[cfg(feature = "admin")]
    mute_secs: String,
    #[cfg(feature = "admin")]
    new_name: String,
    // Teleport
    tp_filter: String,
    #[cfg(feature = "admin")]
    xyz: [String; 3],
}

#[derive(Default)]
pub struct Panels {
    pos: [Option<egui::Pos2>; 8],
    frames: [u8; 8],
    dragging: [bool; 8],
    forms: Forms,
}

impl Panels {
    pub fn show(&mut self, ctx: &egui::Context) {
        if !any_open() {
            return;
        }
        if !THEME_READY.swap(true, std::sync::atomic::Ordering::Relaxed) {
            t::install(ctx);
        }
        let (state, connected) = match bridge::SHARED.lock() {
            Ok(s) => (s.state.clone(), s.connected),
            Err(_) => return,
        };
        let screen = ctx.screen_rect();
        let live = overlay_on();
        // The player build has no panel body that reads game state.
        #[cfg(not(feature = "admin"))]
        let _ = &state;

        let mut forms = std::mem::take(&mut self.forms);
        for def in DEFS {
            #[cfg(not(feature = "admin"))]
            if !matches!(def.id, P_TELEPORT | P_EMOTES) {
                continue;
            }
            if !panel_open(def.id) {
                continue;
            }
            // Pinned panels keep drawing after the overlay is closed, dimmed
            // and inert: the mock's `body:not(.on) .panel.pinned`.
            self.panel(ctx, &mut forms, def, &state, connected, screen, !live);
        }
        self.forms = forms;

        dock(ctx, live);
        hud(ctx, live);
        toast(ctx);
    }

    /// Rects of the panels currently drawn, for input hit-testing.
    pub fn open_rects(&self, ctx: &egui::Context) -> Vec<egui::Rect> {
        DEFS.iter()
            .filter(|d| panel_open(d.id))
            .filter_map(|d| ctx.memory(|m| m.area_rect(panel_id(d))))
            .collect()
    }

    #[allow(clippy::too_many_arguments)]
    fn panel(
        &mut self,
        ctx: &egui::Context,
        forms: &mut Forms,
        def: &Def,
        state: &GameState,
        connected: bool,
        screen: egui::Rect,
        inert: bool,
    ) {
        let idx = def.id;
        #[cfg(not(feature = "admin"))]
        let _ = state;
        let frames = self.frames[idx].saturating_add(1).min(3);
        self.frames[idx] = frames;

        let mut pos = self.pos[idx]
            .or_else(|| layout::get(def.key))
            .unwrap_or_else(|| default_pos(idx, def.width, screen));
        let mut pinned = panel_pinned(idx);
        let mut close = false;
        let mut drag = false;

        let frame = egui::Frame::none()
            .fill(t::GLASS)
            .rounding(t::rounding(10.0))
            .stroke(Stroke::new(1.0_f32, t::LINE))
            .inner_margin(egui::Margin::ZERO);

        egui::Window::new(def.title)
            .id(panel_id(def))
            .title_bar(false)
            .resizable(false)
            .collapsible(false)
            .constrain(frames > 2)
            .current_pos(pos)
            .frame(frame)
            .show(ctx, |ui| {
                ui.set_width(def.width);
                ui.spacing_mut().item_spacing = egui::vec2(6.0, 8.0);

                // Header band: icon, title, pin, close. Dragging is ours
                // because this is not egui's title bar.
                let (hdr, hdr_resp) =
                    ui.allocate_exact_size(egui::vec2(def.width, 46.0), Sense::click_and_drag());
                ui.painter().rect_filled(
                    hdr,
                    egui::Rounding {
                        nw: 10.0,
                        ne: 10.0,
                        sw: 0.0,
                        se: 0.0,
                    },
                    t::HEAD,
                );
                let icon_rect = egui::Rect::from_center_size(
                    egui::pos2(hdr.left() + 22.0, hdr.center().y),
                    egui::vec2(20.0, 20.0),
                );
                draw_icon(ui.painter(), icon_rect, icon_for(idx), t::CYAN);
                ui.painter().text(
                    egui::pos2(hdr.left() + 40.0, hdr.center().y),
                    Align2::LEFT_CENTER,
                    def.title,
                    FontId::proportional(t::TITLE_SIZE),
                    t::CYAN,
                );
                let close_rect = egui::Rect::from_center_size(
                    egui::pos2(hdr.right() - 20.0, hdr.center().y),
                    egui::vec2(28.0, 28.0),
                );
                let pin_rect = egui::Rect::from_center_size(
                    egui::pos2(hdr.right() - 52.0, hdr.center().y),
                    egui::vec2(28.0, 28.0),
                );
                let pin_resp = ui.interact(pin_rect, panel_id(def).with("pin"), Sense::click());
                let close_resp = ui.interact(close_rect, panel_id(def).with("close"), Sense::click());
                if pin_resp.hovered() || close_resp.hovered() {
                    let hovered = if pin_resp.hovered() { pin_rect } else { close_rect };
                    ui.painter().rect_filled(hovered, 6.0, t::CHIP);
                }
                draw_icon(
                    ui.painter(),
                    pin_rect.shrink(7.0),
                    Icon::Pin,
                    if pinned { t::AMBER } else { t::DIM },
                );
                draw_icon(
                    ui.painter(),
                    close_rect.shrink(7.0),
                    Icon::Close,
                    if close_resp.hovered() { t::INK } else { t::DIM },
                );
                if pin_resp.clicked() {
                    pinned = !pinned;
                }
                if close_resp.clicked() {
                    close = true;
                }
                if hdr_resp.dragged() {
                    drag = true;
                    pos += hdr_resp.drag_delta();
                }

                let body = egui::Frame::none().inner_margin(egui::Margin {
                    left: 14.0,
                    right: 14.0,
                    top: 12.0,
                    bottom: 14.0,
                });
                body.show(ui, |ui| {
                    ui.set_width(def.width - 28.0);
                    ui.spacing_mut().item_spacing = egui::vec2(6.0, 8.0);
                    ui.add_enabled_ui(!inert, |ui| {
                        #[cfg(feature = "admin")]
                        match idx {
                            P_IMPULSE => impulse(ui, state, connected),
                            P_RACECAM => racecam(ui, state),
                            P_BUILD => build(ui, forms),
                            P_VEHICLES => vehicles(ui, forms),
                            P_PLAYERS => players(ui, forms, state),
                            P_TELEPORT => teleport(ui, forms, connected),
                            P_EMOTES => emotes(ui),
                            P_LOG => log(ui),
                            _ => {}
                        }
                        #[cfg(not(feature = "admin"))]
                        match idx {
                            P_TELEPORT => teleport(ui, forms, connected),
                            P_EMOTES => emotes(ui),
                            _ => {}
                        }
                    });
                });
            });

        if drag {
            self.dragging[idx] = true;
            self.pos[idx] = Some(pos);
        } else if self.dragging[idx] {
            self.dragging[idx] = false;
            layout::set(def.key, pos);
        }
        if let Some(p) = self.pos[idx] {
            if !drag {
                self.pos[idx] = Some(p);
            }
        }
        if pinned != panel_pinned(idx) {
            toggle_pinned(idx);
        }
        if close {
            set_panel(idx, false);
        }
    }
}

fn panel_id(def: &Def) -> egui::Id {
    egui::Id::new(("mt_panel", def.key))
}

/// Column layout of the mock: Impulse/RaceCam/Log left, Players and Vehicles
/// centred, World builder and Emotes right.
fn default_pos(id: usize, width: f32, screen: egui::Rect) -> egui::Pos2 {
    let left = screen.left() + 14.0;
    let right = screen.right() - width - 14.0;
    let centre = (screen.center().x - width * 0.5).max(14.0);
    let top = screen.top() + 92.0;
    // One lane per column, each panel below the one above it: the mock's
    // `DEF` (l/c/r + "under") with fixed gaps, since heights are unknown until
    // the first frame and every panel opens in a predictable place.
    match id {
        P_IMPULSE => egui::pos2(left, top),
        P_LOG => egui::pos2(left, top + 470.0),
        P_RACECAM => egui::pos2(left, top + 740.0),
        P_PLAYERS => egui::pos2(centre, top),
        P_VEHICLES => egui::pos2(centre, top + 480.0),
        P_TELEPORT => egui::pos2(centre, top),
        P_BUILD => egui::pos2(right, top),
        P_EMOTES => egui::pos2(right, top + 430.0),
        _ => egui::pos2(centre, top),
    }
}

// ── HUD, dock, toast ───────────────────────────────────────────────────────

fn hud(ctx: &egui::Context, live: bool) {
    if !live {
        return;
    }
    let screen = ctx.screen_rect();
    egui::Area::new(egui::Id::new("mt_hud"))
        .fixed_pos(egui::pos2(screen.left() + 20.0, screen.top() + 14.0))
        .order(egui::Order::Foreground)
        .interactable(true)
        .show(ctx, |ui| {
            ui.set_width(screen.width() - 40.0);
            ui.horizontal(|ui| {
                // The mark sits centred between the two edges of the strip.
                let mark_w = 260.0;
                ui.add_space(((screen.width() - 40.0 - mark_w) * 0.5).max(0.0));
                ui.vertical(|ui| {
                    ui.label(
                        RichText::new("MOTOR TOWN ADMIN")
                            .size(26.0)
                            .strong()
                            .color(t::INK),
                    );
                    ui.label(
                        RichText::new("Ctrl+Shift+F10 toggles · Tab opens Teleport")
                            .size(12.0)
                            .color(t::CYAN),
                    );
                });
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Min), |ui| {
                    let (rect, resp) =
                        ui.allocate_exact_size(egui::vec2(44.0, 44.0), Sense::click());
                    let fill = if resp.hovered() { t::CHIP_HOVER } else { t::CHIP };
                    ui.painter().rect_filled(rect, 8.0, fill);
                    draw_icon(ui.painter(), rect.shrink(12.0), Icon::Close, t::INK);
                    if resp.clicked() {
                        set_overlay(false);
                    }
                    ui.vertical(|ui| {
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Min), |ui| {
                            ui.label(RichText::new("Back to game").size(17.0).strong());
                        });
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Min), |ui| {
                            ui.label(
                                RichText::new("Pinned panels stay visible")
                                    .size(13.0)
                                    .color(t::DIM),
                            );
                        });
                    });
                });
            });
        });
}

fn dock(ctx: &egui::Context, live: bool) {
    if !live {
        return;
    }
    egui::Area::new(egui::Id::new("mt_dock"))
        .anchor(Align2::CENTER_BOTTOM, egui::vec2(0.0, -16.0))
        .order(egui::Order::Foreground)
        .show(ctx, |ui| {
            egui::Frame::none()
                .fill(Color32::from_rgba_premultiplied(10, 14, 20, 217))
                .rounding(t::rounding(14.0))
                .stroke(Stroke::new(1.0_f32, t::LINE))
                .inner_margin(egui::Margin::same(8.0))
                .show(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 6.0;
                        for def in DEFS {
                            #[cfg(not(feature = "admin"))]
                            if !matches!(def.id, P_TELEPORT | P_EMOTES) {
                                continue;
                            }
                            dock_tile(ui, def);
                        }
                        let (sep, _) =
                            ui.allocate_exact_size(egui::vec2(1.0, 40.0), Sense::hover());
                        ui.painter().rect_filled(sep, 0.0, t::LINE);
                        let (rect, resp) =
                            ui.allocate_exact_size(egui::vec2(48.0, 48.0), Sense::click());
                        let fill = if resp.hovered() { t::CHIP_HOVER } else { t::CHIP };
                        ui.painter().rect_filled(rect, 10.0, fill);
                        draw_icon(ui.painter(), rect.shrink(13.0), Icon::Reset, t::DIM);
                        if resp.hovered() {
                            tooltip(ctx, rect, "Reset layout");
                        }
                        if resp.clicked() {
                            layout::reset();
                            crate::toast("Layout reset");
                        }
                    });
                });
        });
}

fn dock_tile(ui: &mut egui::Ui, def: &Def) {
    let open = panel_open(def.id);
    let (rect, resp) = ui.allocate_exact_size(egui::vec2(48.0, 48.0), Sense::click());
    let fill = if open {
        t::DOCK_ON
    } else if resp.hovered() {
        t::CHIP_HOVER
    } else {
        t::CHIP
    };
    ui.painter().rect_filled(rect, 10.0, fill);
    if open {
        ui.painter().rect_stroke(
            rect,
            10.0,
            Stroke::new(1.0_f32, Color32::from_rgba_premultiplied(0, 204, 255, 90)),
        );
    }
    let color = if open {
        t::CYAN
    } else if resp.hovered() {
        t::INK
    } else {
        t::DIM
    };
    draw_icon(ui.painter(), rect.shrink(13.0), icon_for(def.id), color);
    if open {
        ui.painter()
            .circle_filled(egui::pos2(rect.center().x, rect.bottom() - 6.0), 2.0, t::CYAN);
    }
    if resp.hovered() {
        tooltip(ui.ctx(), rect, def.title);
    }
    if resp.clicked() {
        toggle_panel(def.id);
    }
}

/// The dock's hover label: same glass as the panels, above the tile.
fn tooltip(ctx: &egui::Context, anchor: egui::Rect, text: &str) {
    egui::Area::new(egui::Id::new(("mt_tip", text)))
        .fixed_pos(egui::pos2(anchor.center().x, anchor.top() - 12.0))
        .pivot(Align2::CENTER_BOTTOM)
        .order(egui::Order::Tooltip)
        .interactable(false)
        .show(ctx, |ui| {
            egui::Frame::none()
                .fill(t::HEAD)
                .rounding(t::rounding(7.0))
                .stroke(Stroke::new(1.0_f32, t::LINE))
                .inner_margin(egui::Margin::symmetric(10.0, 6.0))
                .show(ui, |ui| {
                    ui.label(RichText::new(text).size(13.0).color(t::INK));
                });
        });
}

fn toast(ctx: &egui::Context) {
    if !overlay_on() {
        return;
    }
    if let Some(msg) = crate::current_toast() {
        egui::Area::new(egui::Id::new("mt_toast"))
            .anchor(Align2::CENTER_BOTTOM, egui::vec2(0.0, -92.0))
            .order(egui::Order::Foreground)
            .interactable(false)
            .show(ctx, |ui| {
                egui::Frame::none()
                    .fill(t::GO)
                    .rounding(t::rounding(8.0))
                    .inner_margin(egui::Margin::symmetric(14.0, 8.0))
                    .show(ui, |ui| {
                        ui.label(RichText::new(msg).size(14.0).color(t::INK));
                    });
            });
    }
}

// ── Panel bodies ───────────────────────────────────────────────────────────

/// Send one chat line through the bridge and record it in the Command log.
#[cfg(feature = "admin")]
fn send_chat(cmd: String) {
    bridge::apply(Command::Chat(cmd));
}

#[cfg(feature = "admin")]
fn impulse(ui: &mut egui::Ui, state: &GameState, connected: bool) {
    if !connected {
        ui.colored_label(t::AMBER, "Waiting for the Lua mod...");
        return;
    }
    egui::Frame::none()
        .fill(t::FIELD)
        .rounding(t::rounding(8.0))
        .inner_margin(egui::Margin::symmetric(12.0, 10.0))
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    ui.label(RichText::new("Aimed actor").size(t::SMALL).color(t::DIM));
                    let mass = match state.aimed_mass_kg {
                        Some(kg) if kg > 0.0 => format!("{kg:.0} kg"),
                        _ => "—".to_string(),
                    };
                    ui.label(RichText::new(mass).size(26.0).strong());
                });
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let who = if state.aimed_class.is_empty() {
                        "nothing".to_string()
                    } else {
                        state.aimed_class.clone()
                    };
                    let text = match state.aimed_distance_m {
                        Some(d) => format!("{who} · {d:.0} m"),
                        None => who,
                    };
                    ui.label(RichText::new(text).size(t::SMALL).color(t::DIM));
                });
            });
        });

    let speed = state.impulse_mode == "speed";
    caption(ui, "Strength");
    ui.horizontal(|ui| {
        if chip(ui, "−", Kind::Normal, 36.0) {
            if speed {
                bridge::apply(Command::SetSpeedKmh(state.speed_kmh - 5.0));
            } else {
                bridge::apply(Command::SetImpulseStrength(state.impulse_strength * 0.5));
            }
        }
        let mut v = if speed {
            state.speed_kmh
        } else {
            state.impulse_strength
        };
        let w = (ui.available_width() - 84.0).max(60.0);
        if ui
            .add_sized(
                [w, t::CONTROL_H],
                egui::DragValue::new(&mut v).speed(if speed { 0.5 } else { 1000.0 }),
            )
            .changed()
        {
            if speed {
                bridge::apply(Command::SetSpeedKmh(v));
            } else {
                bridge::apply(Command::SetImpulseStrength(v));
            }
        }
        if chip(ui, "+", Kind::Normal, 36.0) {
            if speed {
                bridge::apply(Command::SetSpeedKmh(state.speed_kmh + 5.0));
            } else {
                bridge::apply(Command::SetImpulseStrength(state.impulse_strength * 2.0));
            }
        }
    });
    caption(
        ui,
        if speed {
            "km/h target speed · ± steps 5"
        } else {
            "raw impulse · − halves, + doubles"
        },
    );

    egui::Grid::new("mt_impulse_opts")
        .num_columns(2)
        .spacing(egui::vec2(12.0, 6.0))
        .show(ui, |ui| {
            caption(ui, "Mode");
            if let Some(v) = segmented(ui, &state.impulse_mode, &["raw", "speed"]) {
                bridge::apply(Command::SetImpulseMode(v));
            }
            ui.end_row();
            caption(ui, "Direction");
            if let Some(v) = segmented(ui, &state.direction, &["angled", "ray", "up"]) {
                bridge::apply(Command::SetDirection(v));
            }
            ui.end_row();
            caption(ui, "Origin");
            if let Some(v) = segmented(ui, &state.origin, &["impact", "com"]) {
                bridge::apply(Command::SetOrigin(v));
            }
            ui.end_row();
            caption(ui, "Right click");
            if let Some(v) = segmented(ui, &state.right_click, &["despawn", "trunk", "engine"]) {
                bridge::apply(Command::SetRightClick(v));
            }
            ui.end_row();
        });

    caption(ui, "Act on aimed actor");
    let half = (ui.available_width() - 6.0) * 0.5;
    ui.horizontal(|ui| {
        if chip(ui, "Impulse", Kind::Go, half) {
            bridge::apply(Command::Trigger("impulse".into()));
        }
        if chip(ui, "Despawn", Kind::Normal, half) {
            bridge::apply(Command::Trigger("despawn".into()));
        }
    });
    ui.horizontal(|ui| {
        if chip(ui, "Door", Kind::Normal, half) {
            bridge::apply(Command::Trigger("door".into()));
        }
        if chip(ui, "Engine", Kind::Normal, half) {
            bridge::apply(Command::Trigger("engine".into()));
        }
    });
}

#[cfg(feature = "admin")]
fn racecam(ui: &mut egui::Ui, state: &GameState) {
    let Some(rc) = &state.racecam else {
        caption(ui, "RaceCam is not loaded on this instance.");
        return;
    };
    let (text, fill, fg) = if rc.armed {
        ("ARMED", t::AMBER, Color32::from_rgb(0x1d, 0x13, 0x00))
    } else {
        ("STANDBY", t::CHIP, t::DIM)
    };
    ui.horizontal(|ui| {
        egui::Frame::none()
            .fill(fill)
            .rounding(t::rounding(99.0))
            .inner_margin(egui::Margin::symmetric(10.0, 2.0))
            .show(ui, |ui| ui.label(RichText::new(text).size(14.0).strong().color(fg)));
        caption(ui, &format!("plan {}", rc.plan_id));
    });
    let event = rc
        .current_event
        .clone()
        .unwrap_or_else(|| "none".to_string());
    ui.horizontal(|ui| {
        caption(ui, "Live event:");
        ui.label(RichText::new(event).size(14.0).color(t::INK));
    });
    let w = ui.available_width();
    let load = if rc.current_event.is_some() {
        Kind::Go
    } else {
        Kind::Normal
    };
    if chip(ui, "Load current event & open panel", load, w) {
        bridge::apply(Command::Trigger("racecam_load_event".into()));
    }
    let half = (w - 6.0) * 0.5;
    ui.horizontal(|ui| {
        if chip(ui, "Open panel", Kind::Normal, half) {
            bridge::apply(Command::Trigger("racecam_open".into()));
        }
        if rc.armed {
            if chip(ui, "Panic stop", Kind::Red, half) {
                bridge::apply(Command::Trigger("racecam_stop".into()));
            }
        } else {
            let _ = chip(ui, "Panic stop", Kind::Red, half);
        }
    });
    caption(ui, &format!("Panel at 127.0.0.1:{}", rc.port));
}

#[cfg(feature = "admin")]
fn build(ui: &mut egui::Ui, f: &mut Forms) {
    heading(ui, "Place at my position");
    let modes = ["Garage", "Dealership", "Fuel pump", "Object"];
    let w = ui.available_width();
    let each = (w - 6.0) / 4.0;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 2.0;
        for (i, m) in modes.iter().enumerate() {
            let on = f.build_mode == i;
            let kind = if on { Kind::Go } else { Kind::Normal };
            if chip_sized(ui, m, kind, each, t::SEG_H) && !on {
                f.build_mode = i;
            }
        }
    });

    match f.build_mode {
        0 => {
            caption(ui, "Garage name");
            ui.add_sized(
                [ui.available_width(), t::CONTROL_H],
                egui::TextEdit::singleline(&mut f.garage_note).hint_text("overlay"),
            );
        }
        1 => {
            caption(ui, "Vehicle this dealership sells");
            if catalog::idle() {
                catalog::ensure_fetched();
            }
            let (labels, note) = catalog::current();
            picker(
                ui,
                "mt_dealer",
                &mut f.dealer_filter,
                &labels,
                "Search vehicles",
                &mut f.dealer,
            );
            if let Some(note) = note {
                caption(ui, &note);
            }
            if labels.is_empty() && chip(ui, "Reload vehicle list", Kind::Ghost, 0.0) {
                catalog::reset();
            }
        }
        2 => {
            caption(ui, "Fuel pump name");
            ui.add_sized(
                [ui.available_width(), t::CONTROL_H],
                egui::TextEdit::singleline(&mut f.pump_name).hint_text("e.g. harbor_pump"),
            );
        }
        _ => {
            caption(ui, "Object (40 garage props and fittings)");
            ui.add_sized(
                [ui.available_width(), t::CONTROL_H],
                egui::TextEdit::singleline(&mut f.object_filter).hint_text("Search objects"),
            );
            let needle = f.object_filter.to_lowercase();
            let mut pick = None;
            egui::ScrollArea::vertical()
                .id_salt("mt_objects")
                .max_height(150.0)
                .show(ui, |ui| {
                    for (v, label) in OBJECTS {
                        if !needle.is_empty() && !label.to_lowercase().contains(&needle) {
                            continue;
                        }
                        let on = f.object.as_deref() == Some(*v);
                        if ui.selectable_label(on, *label).clicked() {
                            pick = Some((*v).to_string());
                        }
                    }
                });
            if let Some(v) = pick {
                f.object = Some(v);
            }
            if chip(ui, "Raw asset path instead", Kind::Ghost, 0.0) {
                f.show_advanced = !f.show_advanced;
            }
            if f.show_advanced {
                ui.add_sized(
                    [ui.available_width(), t::CONTROL_H],
                    egui::TextEdit::singleline(&mut f.raw_asset)
                        .hint_text("/Game/…/BP_Thing.BP_Thing_C"),
                );
            }
        }
    }

    // The exact line the button sends, previewed under it (`#preview`).
    let (label, cmd, ready) = match f.build_mode {
        0 => {
            let note = if f.garage_note.trim().is_empty() {
                "overlay".to_string()
            } else {
                f.garage_note.trim().to_string()
            };
            (
                "Place garage here".to_string(),
                format!("/spawn_garage {note}"),
                true,
            )
        }
        1 => match &f.dealer {
            Some(d) => (
                "Place dealership here".to_string(),
                format!("/spawn_dealership {d}"),
                true,
            ),
            None => (
                "Place dealership here".to_string(),
                "/spawn_dealership <pick a vehicle>".to_string(),
                false,
            ),
        },
        2 => {
            let name = f.pump_name.trim().to_string();
            if name.is_empty() {
                (
                    "Place fuel pump here".to_string(),
                    "/spawn_fuel_pump <name>".to_string(),
                    false,
                )
            } else {
                (
                    "Place fuel pump here".to_string(),
                    format!("/spawn_fuel_pump {name}"),
                    true,
                )
            }
        }
        _ => {
            if !f.raw_asset.trim().is_empty() {
                (
                    "Spawn asset here".to_string(),
                    format!("/spawn_asset {}", f.raw_asset.trim()),
                    true,
                )
            } else {
                match &f.object {
                    Some(v) => (
                        "Place object here".to_string(),
                        format!("/spawn_object {v}"),
                        true,
                    ),
                    None => (
                        "Place object here".to_string(),
                        "/spawn_object <pick an object>".to_string(),
                        false,
                    ),
                }
            }
        }
    };
    let w = ui.available_width();
    if ready {
        if chip(ui, &label, Kind::Go, w) {
            send_chat(cmd.clone());
        }
    } else {
        let _ = chip(ui, &label, Kind::Normal, w);
    }
    caption(ui, &format!("Sends {cmd}"));

    ui.separator();
    heading(ui, "Remove near me (within 10 m)");
    chat_row(ui, "Garages", "/remove_garage", "Remove");
    chat_row(ui, "Fuel pumps", "/remove_fuel_pump", "Remove");

    ui.separator();
    heading(ui, "Restore after a server restart");
    caption(ui, "Recreates everything flagged to spawn on restart.");
    chat_row(ui, "Garages", "/spawn_garages", "Restore");
    chat_row(ui, "Dealerships", "/spawn_dealerships", "Restore");
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.label(RichText::new("Display vehicles").size(14.0).strong());
            ui.add_sized(
                [150.0, 30.0],
                egui::TextEdit::singleline(&mut f.display_id).hint_text("all, or one id"),
            );
        });
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let cmd = if f.display_id.trim().is_empty() {
                "/spawn_displays".to_string()
            } else {
                format!("/spawn_displays {}", f.display_id.trim())
            };
            if chip(ui, "Restore", Kind::Normal, 92.0) {
                send_chat(cmd);
            }
        });
    });
    chat_row(ui, "World assets", "/spawn_assets", "Restore");
    chat_row(ui, "Vehicle decals", "/apply_world_vehicles", "Reapply");

    caption(
        ui,
        "Chat commands for amc-backend (prod). Replies show in game chat; every line sent is in the Command log.",
    );
}

/// Label / command-name row with its button on the right (`.rrow`).
#[cfg(feature = "admin")]
fn chat_row(ui: &mut egui::Ui, name: &str, cmd: &str, action: &str) {
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.label(RichText::new(name).size(14.0).strong());
            ui.label(RichText::new(cmd).size(12.0).monospace().color(t::DIM));
        });
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let kind = if action == "Remove" {
                Kind::Red
            } else {
                Kind::Normal
            };
            if chip(ui, action, kind, 92.0) {
                send_chat(cmd.to_string());
            }
        });
    });
}

/// Searchable picker over an authoritative list (the backend's own labels).
#[cfg(feature = "admin")]
fn picker(
    ui: &mut egui::Ui,
    id: &str,
    filter: &mut String,
    labels: &[String],
    hint: &str,
    picked: &mut Option<String>,
) {
    ui.add_sized(
        [ui.available_width(), t::CONTROL_H],
        egui::TextEdit::singleline(filter).hint_text(hint),
    );
    let needle = filter.to_lowercase();
    let mut pick: Option<String> = None;
    egui::ScrollArea::vertical()
        .id_salt(id)
        .max_height(170.0)
        .show(ui, |ui| {
            for label in labels.iter().filter(|l| l.to_lowercase().contains(&needle)) {
                let on = picked.as_deref() == Some(label.as_str());
                if ui.selectable_label(on, label.as_str()).clicked() {
                    pick = Some(label.clone());
                }
            }
        });
    if let Some(label) = pick {
        *picked = Some(label);
    }
}

#[cfg(feature = "admin")]
fn vehicles(ui: &mut egui::Ui, f: &mut Forms) {
    heading(ui, "Spawn a model at my position");
    if catalog::idle() {
        catalog::ensure_fetched();
    }
    let (labels, note) = catalog::current();
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 92.0).max(80.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.model_filter)
                .hint_text(format!("Search {} models", labels.len())),
        );
        let ready = f.model.is_some();
        if ready {
            if chip(ui, "Spawn", Kind::Go, 84.0) {
                if let Some(m) = f.model.clone() {
                    send_chat(format!("/spawn {m}"));
                }
            }
        } else {
            let _ = chip(ui, "Spawn", Kind::Normal, 84.0);
        }
    });
    if let Some(note) = note {
        caption(ui, &note);
    }
    if labels.is_empty() && chip(ui, "Reload model list", Kind::Ghost, 0.0) {
        catalog::reset();
    }
    let needle = f.model_filter.to_lowercase();
    let mut pick = None;
    egui::ScrollArea::vertical()
        .id_salt("mt_models")
        .max_height(140.0)
        .show(ui, |ui| {
            for label in labels.iter().filter(|l| l.to_lowercase().contains(&needle)) {
                let on = f.model.as_deref() == Some(label.as_str());
                if ui.selectable_label(on, label.as_str()).clicked() {
                    pick = Some(label.clone());
                }
            }
        });
    if let Some(l) = pick {
        f.model = Some(l);
    }
    caption(
        ui,
        &format!(
            "Sends /spawn {}",
            f.model.clone().unwrap_or_else(|| "<model>".to_string())
        ),
    );

    ui.separator();
    heading(ui, "Registered vehicle by id");
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 92.0).max(80.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.reg_id).hint_text("e.g. 4412"),
        );
        let id: Option<i64> = f.reg_id.trim().parse().ok().filter(|v| *v > 0);
        if let Some(id) = id {
            if chip(ui, "Spawn", Kind::Go, 84.0) {
                send_chat(format!("/spawn {id}"));
            }
        } else {
            let _ = chip(ui, "Spawn", Kind::Normal, 84.0);
        }
    });

    ui.separator();
    heading(ui, "My saved vehicles");
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 190.0).max(70.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.alias).hint_text("Name"),
        );
        let ready = !f.alias.trim().is_empty();
        if ready {
            if chip(ui, "Spawn", Kind::Go, 84.0) {
                send_chat(format!("/spawn_vehicle {}", f.alias.trim()));
            }
            if chip(ui, "Save mine", Kind::Normal, 96.0) {
                send_chat(format!("/save_vehicle {}", f.alias.trim()));
            }
        } else {
            let _ = chip(ui, "Spawn", Kind::Normal, 84.0);
            let _ = chip(ui, "Save mine", Kind::Normal, 96.0);
        }
    });
}

#[cfg(feature = "admin")]
fn players(ui: &mut egui::Ui, f: &mut Forms, state: &GameState) {
    if !state.api_url.is_empty() && report::players_idle() {
        report::ensure_players(&state.api_url);
    }
    let (list, note) = report::players();
    let me_guid = state.self_guid.clone();

    ui.horizontal_top(|ui| {
        ui.vertical(|ui| {
            ui.set_width(170.0);
            ui.add_sized(
                [170.0, t::CONTROL_H],
                egui::TextEdit::singleline(&mut f.player_filter).hint_text("Filter players"),
            );
            let needle = f.player_filter.to_lowercase();
            let mut pick = None;
            egui::ScrollArea::vertical()
                .id_salt("mt_player_list")
                .max_height(340.0)
                .show(ui, |ui| {
                    for pl in list
                        .iter()
                        .filter(|pl| pl.name.to_lowercase().contains(&needle))
                    {
                        let on = f.player_sel.as_ref().map(|(g, _)| g.as_str()) == Some(&pl.guid);
                        let label = if pl.guid == me_guid {
                            format!("{}  (me)", pl.name)
                        } else {
                            pl.name.clone()
                        };
                        if ui.selectable_label(on, label).clicked() {
                            pick = Some((pl.guid.clone(), pl.name.clone()));
                        }
                    }
                });
            if let Some(v) = pick {
                f.player_sel = Some(v);
                f.doc_key.clear();
            }
            if note.is_some() && chip(ui, "Retry", Kind::Ghost, 0.0) {
                report::reset_players();
            }
            if let Some(note) = note {
                caption(ui, &note);
            }
        });

        ui.add_space(14.0);

        ui.vertical(|ui| {
            ui.set_width(388.0);
            ui.horizontal(|ui| {
                let current = if f.players_tab == 0 { "Report" } else { "Moderate" };
                if let Some(v) = segmented(ui, current, &["Report", "Moderate"]) {
                    f.players_tab = if v == "Report" { 0 } else { 1 };
                }
                let who = f
                    .player_sel
                    .as_ref()
                    .map(|(_, n)| n.clone())
                    .unwrap_or_else(|| "No player picked".to_string());
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    caption(ui, &who);
                });
            });

            if f.players_tab == 0 {
                let current = if f.report_kind == 0 { "Parts" } else { "Mods" };
                if let Some(v) = segmented(ui, current, &["Parts", "Mods"]) {
                    f.report_kind = if v == "Parts" { 0 } else { 1 };
                    f.doc_key.clear();
                }
                doc_pane(ui, f);
            } else {
                moderate_pane(ui, f, state);
            }
        });
    });
}

#[cfg(feature = "admin")]
fn doc_pane(ui: &mut egui::Ui, f: &mut Forms) {
    let kind = if f.report_kind == 0 { "parts" } else { "mods" };
    let key = match &f.player_sel {
        Some((guid, who)) => format!("{guid}:{kind}:{who}"),
        None => String::new(),
    };
    if !key.is_empty() && key != f.doc_key {
        if let Some((guid, who)) = f.player_sel.clone() {
            report::fetch(&guid, &who, kind);
            f.doc_key = key;
        }
    }
    let report = report::current();
    egui::Frame::none()
        .fill(t::FIELD)
        .rounding(t::rounding(8.0))
        .inner_margin(egui::Margin::symmetric(12.0, 10.0))
        .show(ui, |ui| {
            ui.set_min_height(220.0);
            ui.set_max_height(330.0);
            egui::ScrollArea::vertical()
                .id_salt("mt_doc")
                .show(ui, |ui| match report {
                    report::Report::Idle => {
                        caption(
                            ui,
                            "Pick a player to see the same report /check_parts sends to chat.",
                        );
                    }
                    report::Report::Loading(who) => {
                        caption(ui, &format!("Loading {who}..."));
                    }
                    report::Report::Failed(who, why) => {
                        ui.colored_label(t::RED, format!("{who}: {why}"));
                    }
                    report::Report::Loaded(_who, doc) => {
                        ui.label(RichText::new(&doc.title).size(16.0).strong());
                        if !doc.subtitle.is_empty() {
                            caption(ui, &doc.subtitle);
                        }
                        for section in &doc.sections {
                            ui.add_space(4.0);
                            ui.label(
                                RichText::new(&section.heading)
                                    .size(15.0)
                                    .strong()
                                    .color(t::CYAN),
                            );
                            ui.label(RichText::new(section.lines.join("\n")).monospace().size(13.0));
                        }
                        if !doc.footer.is_empty() {
                            ui.add_space(6.0);
                            caption(ui, &doc.footer);
                        }
                    }
                });
        });
}

#[cfg(feature = "admin")]
fn moderate_pane(ui: &mut egui::Ui, f: &mut Forms, state: &GameState) {
    let Some((_, who)) = f.player_sel.clone() else {
        caption(ui, "Pick a player on the left.");
        return;
    };
    let me = state.self_name.clone();
    // Two different backend rules, both read off the handlers:
    //  - multi-argument commands split every name but the last on whitespace,
    //    so a spaced name must not be spliced into them;
    //  - /exit, /cargo, /mute, /unmute, /clear_forced_name and
    //    /exclusive_unbreak match the stored PlayerName EXACTLY, so a club tag
    //    prefix (`[P2] Bob`) reaches those handlers and finds nobody, while the
    //    fuzzy ones (/tpto, /setwanted, /noteleport, /tp) still work.
    let spaced = who.contains(' ');
    let tagged = who.contains('[') || who.contains(']');
    for warning in [
        spaced.then_some(
            "This name has a space. Commands that take more after the name read only its first word, so those buttons are off.",
        ),
        tagged.then_some(
            "This name carries a tag prefix. Force exit, check cargo, mute, unmute, name lock and re-arm match the stored name exactly, so those buttons are off.",
        ),
    ]
    .into_iter()
    .flatten()
    {
        egui::Frame::none()
            .fill(Color32::from_rgba_premultiplied(255, 181, 71, 31))
            .rounding(t::rounding(6.0))
            .inner_margin(egui::Margin::symmetric(10.0, 8.0))
            .show(ui, |ui| {
                ui.label(RichText::new(warning).size(t::SMALL).color(t::AMBER));
            });
    }

    heading(ui, "Teleport");
    let half = (ui.available_width() - 6.0) * 0.5;
    ui.horizontal(|ui| {
        if !spaced {
            if chip(ui, "Go to them", Kind::Normal, half) {
                send_chat(format!("/tpto {who}"));
            }
            if chip(ui, "Bring to me", Kind::Normal, half) && !me.is_empty() {
                send_chat(format!("/tpto {who} {me}"));
            }
        } else {
            let _ = chip(ui, "Go to them", Kind::Normal, half);
            let _ = chip(ui, "Bring to me", Kind::Normal, half);
        }
    });
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 92.0).max(80.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.place_filter).hint_text("Send them to…"),
        );
        let ready = !spaced && f.place.is_some();
        if ready {
            if chip(ui, "Send", Kind::Go, 84.0) {
                if let Some(place) = f.place.clone() {
                    send_chat(format!("/tp {who} {place}"));
                }
            }
        } else {
            let _ = chip(ui, "Send", Kind::Normal, 84.0);
        }
    });
    let (places, _) = teleports::current();
    let needle = f.place_filter.to_lowercase();
    let mut pick = None;
    egui::ScrollArea::horizontal()
        .id_salt("mt_places")
        .max_height(40.0)
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                for place in places
                    .iter()
                    .filter(|l| l.to_lowercase().contains(&needle))
                    .take(12)
                {
                    let on = f.place.as_deref() == Some(place.as_str());
                    if ui.selectable_label(on, place.as_str()).clicked() {
                        pick = Some(place.clone());
                    }
                }
            });
        });
    if let Some(v) = pick {
        f.place = Some(v);
    }

    ui.separator();
    heading(ui, "Vehicle");
    ui.horizontal(|ui| {
        if !tagged {
            if chip(ui, "Force exit", Kind::Normal, half) {
                send_chat(format!("/exit {who}"));
            }
            if chip(ui, "Check cargo", Kind::Normal, half) {
                send_chat(format!("/cargo {who}"));
            }
        } else {
            let _ = chip(ui, "Force exit", Kind::Normal, half);
            let _ = chip(ui, "Check cargo", Kind::Normal, half);
        }
    });

    ui.separator();
    heading(ui, "Chat");
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 190.0).max(70.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.mute_secs).hint_text("Seconds (blank: always)"),
        );
        if !tagged {
            if chip(ui, "Mute", Kind::Red, 84.0) {
                let secs = f.mute_secs.trim().to_string();
                let line = if secs.is_empty() {
                    format!("/mute {who}")
                } else {
                    format!("/mute {who} {secs}")
                };
                send_chat(line);
            }
            if chip(ui, "Unmute", Kind::Normal, 96.0) {
                send_chat(format!("/unmute {who}"));
            }
        } else {
            let _ = chip(ui, "Mute", Kind::Red, 84.0);
            let _ = chip(ui, "Unmute", Kind::Normal, 96.0);
        }
    });

    ui.separator();
    heading(ui, "Police and locks");
    ui.horizontal(|ui| {
        if chip(ui, "Set wanted", Kind::Normal, half) {
            send_chat(format!("/setwanted {who}"));
        }
        if chip(ui, "No-teleport lock", Kind::Normal, half) {
            send_chat(format!("/noteleport {who}"));
        }
    });
    // /noteleport is a toggle, not a set: pressing it on a locked player
    // unlocks them, and the backend sends no state back to confirm either way.
    caption(ui, "No-teleport lock toggles — it unlocks a player who is already locked.");
    caption(ui, "Set wanted only applies to a player who is not wanted yet.");

    ui.separator();
    heading(ui, "Name and progression");
    ui.horizontal(|ui| {
        let w = (ui.available_width() - 96.0).max(70.0);
        ui.add_sized(
            [w, t::CONTROL_H],
            egui::TextEdit::singleline(&mut f.new_name).hint_text("New name (max 20)"),
        );
        let ready = !spaced && !tagged && !f.new_name.trim().is_empty();
        if ready {
            if chip(ui, "Force rename", Kind::Normal, 96.0) {
                send_chat(format!("/force_rename {who} {}", f.new_name.trim()));
            }
        } else {
            let _ = chip(ui, "Force rename", Kind::Normal, 96.0);
        }
    });
    ui.horizontal(|ui| {
        if !tagged {
            if chip(ui, "Clear name lock", Kind::Normal, half) {
                send_chat(format!("/clear_forced_name {who}"));
            }
            if chip(ui, "Re-arm exclusive", Kind::Normal, half) {
                send_chat(format!("/exclusive_unbreak {who}"));
            }
        } else {
            let _ = chip(ui, "Clear name lock", Kind::Normal, half);
            let _ = chip(ui, "Re-arm exclusive", Kind::Normal, half);
        }
    });
}

fn teleport(ui: &mut egui::Ui, f: &mut Forms, connected: bool) {
    if !connected {
        ui.colored_label(t::AMBER, "Waiting for the Lua mod...");
        return;
    }
    let (points, note) = teleports::current();
    ui.add_sized(
        [ui.available_width(), t::CONTROL_H],
        egui::TextEdit::singleline(&mut f.tp_filter)
            .hint_text(format!("Search {} locations", points.len())),
    );
    if let Some(note) = note {
        caption(ui, &note);
    }
    let needle = f.tp_filter.to_lowercase();
    let each = (ui.available_width() - 12.0) / 3.0;
    egui::ScrollArea::vertical()
        .id_salt("mt_tp_list")
        .max_height(300.0)
        .show(ui, |ui| {
            let matches: Vec<&String> = points
                .iter()
                .filter(|l| l.to_lowercase().contains(&needle))
                .collect();
            for chunk in matches.chunks(3) {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 6.0;
                    for name in chunk {
                        if chip(ui, name, Kind::Normal, each) {
                            bridge::apply(Command::Teleport((*name).clone()));
                        }
                    }
                });
            }
        });

    #[cfg(feature = "admin")]
    ui.horizontal(|ui| {
        caption(ui, "Coordinates");
        for (i, hint) in ["X", "Y", "Z"].iter().enumerate() {
            ui.add_sized(
                [62.0, t::CONTROL_H],
                egui::TextEdit::singleline(&mut f.xyz[i]).hint_text(*hint),
            );
        }
        let ok = f.xyz.iter().all(|v| v.trim().parse::<f64>().is_ok());
        if ok {
            if chip(ui, "Go", Kind::Normal, 56.0) {
                let parts: Vec<String> = f
                    .xyz
                    .iter()
                    .filter_map(|v| v.trim().parse::<f64>().ok())
                    .map(|n| format!("{n:.0}"))
                    .collect();
                send_chat(format!("/tp {}", parts.join(" ")));
            }
        } else {
            let _ = chip(ui, "Go", Kind::Normal, 56.0);
        }
    });
}

fn emotes(ui: &mut egui::Ui) {
    let w = ui.available_width();
    for (label, cmd) in EMOTES {
        if chip(ui, label, Kind::Normal, w) {
            bridge::apply(Command::Emote((*cmd).to_string()));
        }
    }
}

#[cfg(feature = "admin")]
fn log(ui: &mut egui::Ui) {
    let rows = cmdlog::snapshot();
    egui::Frame::none()
        .fill(t::FIELD)
        .rounding(t::rounding(8.0))
        .inner_margin(egui::Margin::symmetric(8.0, 6.0))
        .show(ui, |ui| {
            ui.set_min_height(120.0);
            egui::ScrollArea::vertical()
                .id_salt("mt_log")
                .max_height(150.0)
                .show(ui, |ui| {
                    if rows.is_empty() {
                        caption(ui, "Every command sent from any panel lands here.");
                    }
                    for (clock, line) in &rows {
                        ui.horizontal(|ui| {
                            ui.label(
                                RichText::new(clock)
                                    .size(12.0)
                                    .monospace()
                                    .color(t::DIM),
                            );
                            ui.label(RichText::new(line).size(13.0).monospace());
                        });
                    }
                });
        });
    ui.horizontal(|ui| {
        caption(ui, &format!("overlay build {}", env!("MT_OVERLAY_BUILD")));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if chip(ui, "Copy log", Kind::Normal, 96.0) {
                if cmdlog::copy_to_clipboard() {
                    crate::toast("Log copied");
                } else {
                    crate::toast("Copy refused");
                }
            }
        });
    });
}
