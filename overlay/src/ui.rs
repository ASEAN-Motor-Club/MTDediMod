//! The overlay's panels, laid out like a game overlay: Ctrl+Shift+F10 dims the
//! game and shows a dock along the bottom; each tool is its own panel that the
//! dock opens and closes. Tab still opens Teleport (with Emotes) on its own,
//! and the player build has only those two.
//!
//! Every action becomes a bridge Command that Lua applies; chat commands go
//! to amc-backend through `ServerSendChat`, so their replies land in game
//! chat. Each line sent is also kept in the Command log panel.
//!
//! Panels are dragged by their background or title bar and resized by the
//! corner grip; positions and sizes are saved by `layout` and restored next
//! session. A pinned panel stays on screen, faded and click-through, after the
//! overlay is closed.

// The player build has only Teleport and Emotes; the admin-only widgets stay
// compiled for it but unused.
#![cfg_attr(not(feature = "admin"), allow(dead_code))]

use std::collections::{HashMap, HashSet};
use std::sync::atomic::Ordering;

use egui::{
    vec2, Align, Align2, Color32, FontId, Layout, Margin, Pos2, Rect, RichText, Rounding, Sense,
    Stroke, Ui,
};
#[cfg(feature = "admin")]
use egui::pos2;

use crate::bridge::{self, Command, GameState};
#[cfg(feature = "admin")]
use crate::catalog;
#[cfg(feature = "admin")]
use crate::chatfeed;
#[cfg(feature = "admin")]
use crate::objects;
#[cfg(feature = "admin")]
use crate::props;
#[cfg(feature = "admin")]
use crate::report;
use crate::{layout, teleports};

// ---------------------------------------------------------------- theme

const ACCENT: Color32 = Color32::from_rgb(0, 204, 255);
const INK: Color32 = Color32::from_rgb(230, 237, 243);
const DIM: Color32 = Color32::from_rgb(147, 161, 177);
const PANEL: Color32 = Color32::from_rgba_premultiplied(16, 22, 31, 240);
const HEAD: Color32 = Color32::from_rgb(26, 36, 49);
const LINE: Color32 = Color32::from_rgb(42, 54, 70);
const EDGE: Color32 = Color32::from_rgb(59, 84, 112);
const FIELD: Color32 = Color32::from_rgb(12, 18, 26);
const CHIP: Color32 = Color32::from_rgb(34, 48, 66);
const CHIP_H: Color32 = Color32::from_rgb(44, 62, 85);
const SEL: Color32 = Color32::from_rgb(14, 92, 122);
const GO: Color32 = Color32::from_rgb(14, 92, 122);
const GO_H: Color32 = Color32::from_rgb(19, 112, 151);
const RED: Color32 = Color32::from_rgb(122, 37, 34);
const RED_H: Color32 = Color32::from_rgb(154, 47, 43);
const AMBER: Color32 = Color32::from_rgb(255, 181, 71);
const ON_ACCENT: Color32 = Color32::from_rgb(4, 18, 26);
/// Track behind a segmented control.
const TRACK: Color32 = Color32::from_rgb(15, 22, 32);

const EMOTES: &[(&str, &str)] = &[
    ("Wave", "/Wave"),
    ("Wave Hands", "/WaveHands"),
    ("Chicken Dance", "/ChickenDance"),
    ("Horse Dance", "/HorseDance"),
    ("Pointing", "/Pointing"),
];

/// Height of the Players panel's two columns. The list caps here and the
/// report tab is held to the same height, so a longer roster scrolls instead
/// of making the panel taller and the details card look short beside it.
const LIST_H: f32 = 340.0;
/// Report tab region under the Report/Moderate row, same as the list column.
const TAB_H: f32 = 340.0;

/// Labels in VehicleKey with no asset path: `/spawn <label>` fails for them,
/// so the Vehicles list leaves them out (Dealership still offers them).
#[cfg(feature = "admin")]
const NO_ASSET: &[&str] = &["Brutus Fire Engine", "Conter Lead", "Conter Rear", "Crany"];

// ---------------------------------------------------------------- panels

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
enum P {
    #[cfg(feature = "admin")]
    Impulse,
    #[cfg(feature = "admin")]
    RaceCam,
    #[cfg(feature = "admin")]
    Build,
    /// `/spawn_object`: pick a prop, see it, spawn it, then move/scale/delete
    /// the one under the crosshair.
    #[cfg(feature = "admin")]
    Props,
    #[cfg(feature = "admin")]
    Vehicles,
    #[cfg(feature = "admin")]
    Players,
    Teleport,
    Emotes,
    #[cfg(feature = "admin")]
    Log,
    /// Live in-game chat with the backend's translations (one-way SSE).
    #[cfg(feature = "admin")]
    Chat,
}

#[derive(Clone, Copy, PartialEq)]
enum Col {
    Left,
    Centre,
    Right,
}

struct Def {
    key: &'static str,
    name: &'static str,
    icon: &'static str,
    width: f32,
    /// Rough height, used only to decide what fits when opened by default.
    est_h: f32,
    col: Col,
    under: Option<P>,
    open_at_start: bool,
}

const fn d(
    key: &'static str,
    name: &'static str,
    icon: &'static str,
    width: f32,
    est_h: f32,
    col: Col,
    under: Option<P>,
    open_at_start: bool,
) -> Def {
    Def { key, name, icon, width, est_h, col, under, open_at_start }
}

fn def(p: P) -> Def {
    match p {
        #[cfg(feature = "admin")]
        P::Impulse => d("impulse", "Impulse", "↗", 320.0, 520.0, Col::Left, None, true),
        #[cfg(feature = "admin")]
        P::RaceCam => d("racecam", "RaceCam", "🎥", 290.0, 230.0, Col::Left, Some(P::Impulse), false),
        #[cfg(feature = "admin")]
        P::Build => d("build", "World builder", "🏠", 360.0, 830.0, Col::Right, None, true),
        // Wide, so it takes the centre column and is opened from the dock
        // rather than fighting the panels that are already there.
        #[cfg(feature = "admin")]
        P::Props => d(
            "props",
            "Static props",
            "🧰",
            props::BODY_WIDTH + 28.0,
            760.0,
            Col::Centre,
            None,
            false,
        ),
        #[cfg(feature = "admin")]
        P::Vehicles => d("vehicles", "Vehicles", "🚗", 320.0, 330.0, Col::Centre, Some(P::Players), true),
        #[cfg(feature = "admin")]
        P::Players => d("players", "Players", "👥", 600.0, 460.0, Col::Centre, None, true),
        #[cfg(feature = "admin")]
        P::Teleport => d("teleport", "Teleport", "📍", 400.0, 470.0, Col::Centre, None, false),
        #[cfg(not(feature = "admin"))]
        P::Teleport => d("teleport", "Teleport", "📍", 400.0, 470.0, Col::Centre, None, false),
        #[cfg(feature = "admin")]
        P::Emotes => d("emotes", "Emotes", "😃", 200.0, 260.0, Col::Right, Some(P::Build), false),
        #[cfg(not(feature = "admin"))]
        P::Emotes => d("emotes", "Emotes", "😃", 200.0, 260.0, Col::Right, None, false),
        #[cfg(feature = "admin")]
        P::Log => d("log", "Command log", "📋", 340.0, 150.0, Col::Left, Some(P::Impulse), true),
        #[cfg(feature = "admin")]
        P::Chat => d("chat", "Live chat", "💬", 420.0, 340.0, Col::Left, None, false),
    }
}

/// Dock order.
#[cfg(feature = "admin")]
const DOCK: &[P] = &[
    P::Impulse,
    P::RaceCam,
    P::Build,
    P::Props,
    P::Vehicles,
    P::Players,
    P::Teleport,
    P::Emotes,
    P::Log,
    P::Chat,
];
/// Order panels are placed (and drawn) in; a panel's `under` comes first.
#[cfg(feature = "admin")]
const ORDER: &[P] = &[
    P::Impulse,
    P::Build,
    P::Players,
    P::Props,
    P::RaceCam,
    P::Vehicles,
    P::Log,
    P::Chat,
    P::Teleport,
    P::Emotes,
];
#[cfg(not(feature = "admin"))]
const ORDER: &[P] = &[P::Teleport, P::Emotes];

fn admin_on() -> bool {
    #[cfg(feature = "admin")]
    return crate::ADMIN_OPEN.load(Ordering::Relaxed);
    #[cfg(not(feature = "admin"))]
    false
}

fn teleport_on() -> bool {
    crate::TELEPORT_OPEN.load(Ordering::Relaxed)
}

/// What a frame's panels produce: commands to send, and the rects of
/// interactive areas besides the panels (dock, popups) for input hit-tests.
#[derive(Default)]
struct Work {
    out: Vec<Command>,
    rects: Vec<Rect>,
}

#[derive(Default)]
pub struct Panels {
    started: bool,
    styled: bool,
    open: HashMap<P, bool>,
    pinned: HashSet<P>,
    dragging: HashSet<P>,
    /// Size a corner drag is currently asking for, before release saves it.
    resizing: HashMap<P, egui::Vec2>,
    /// Frames each panel has been shown (capped): egui keeps a guessed size
    /// on a window's first frame, so clamp to the screen only after that.
    frames: HashMap<P, u8>,
    /// Positions to force this frame (Reset layout).
    force: HashMap<P, Pos2>,
    rects: Vec<Rect>,
    teleport_was_open: bool,
    tp: TeleportForm,
    /// (session time, line), oldest first.
    log: Vec<(String, String)>,
    toast: Option<(String, f64)>,
    #[cfg(feature = "admin")]
    admin: Admin,
}

#[derive(Default)]
struct TeleportForm {
    filter: String,
    xyz: [String; 3],
}

/// Queue the command for Lua and apply it to our copy of the state at once,
/// so the panel does not show the old value until the next poll (~50 ms).
fn apply(cmd: Command) {
    #[cfg(feature = "admin")]
    if let Ok(mut s) = bridge::SHARED.lock() {
        let st = &mut s.state;
        match &cmd {
            Command::SetImpulseMode(v) => st.impulse_mode = v.clone(),
            Command::SetImpulseStrength(v) => st.impulse_strength = *v,
            Command::SetSpeedKmh(v) => st.speed_kmh = *v,
            Command::SetDirection(v) => st.direction = v.clone(),
            Command::SetOrigin(v) => st.origin = v.clone(),
            Command::SetRightClick(v) => st.right_click = v.clone(),
            Command::Trigger(_) | Command::Chat(_) => {}
            Command::Teleport(_) | Command::Emote(_) => {}
        }
    }
    bridge::send(cmd);
}

/// The line the Command log shows for a command.
fn describe(cmd: &Command) -> String {
    match cmd {
        #[cfg(feature = "admin")]
        Command::SetImpulseMode(v) => format!("impulse mode = {v}"),
        #[cfg(feature = "admin")]
        Command::SetImpulseStrength(v) => format!("impulse strength = {v:.0}"),
        #[cfg(feature = "admin")]
        Command::SetSpeedKmh(v) => format!("impulse speed = {v:.0} km/h"),
        #[cfg(feature = "admin")]
        Command::SetDirection(v) => format!("direction = {v}"),
        #[cfg(feature = "admin")]
        Command::SetOrigin(v) => format!("origin = {v}"),
        #[cfg(feature = "admin")]
        Command::SetRightClick(v) => format!("right click = {v}"),
        #[cfg(feature = "admin")]
        Command::Trigger(t) => format!("trigger {t}"),
        #[cfg(feature = "admin")]
        Command::Chat(line) => line.clone(),
        Command::Teleport(name) => format!("/tp {name}"),
        Command::Emote(cmd) => cmd.clone(),
    }
}

impl Panels {
    pub fn show(&mut self, ctx: &egui::Context) {
        if !self.styled {
            self.styled = true;
            install_style(ctx);
        }
        let (state, connected): (GameState, bool) = bridge::snapshot();
        // Keep the host's aim trace alive while a pinned Impulse panel is up.
        crate::set_pinned_aim(self.pinned_aim_visible());
        let screen = ctx.screen_rect();
        if !self.started {
            self.started = true;
            self.open_defaults(screen);
        }
        // A few extra frames at start let sizes and default places settle
        // (the game repaints every frame anyway; a browser only on input).
        if ctx.cumulative_pass_nr() < 6 {
            ctx.request_repaint();
        }
        // Tab opens Teleport with Emotes beside it, as the old menu did.
        let tp = teleport_on();
        if tp && !self.teleport_was_open {
            self.open.insert(P::Emotes, true);
        }
        self.teleport_was_open = tp;

        let on = admin_on();
        let mut work = Work::default();
        if on {
            hud(ctx, screen, &state, &mut work);
        }

        for &p in ORDER {
            let Some(interactive) = self.visibility(p) else {
                continue;
            };
            self.panel(ctx, p, screen, interactive, connected, &state, &mut work);
        }

        #[cfg(feature = "admin")]
        if on {
            self.dock(ctx, screen, &mut work);
        }
        self.force.clear();

        let now = ctx.input(|i| i.time);
        for cmd in work.out.drain(..) {
            let line = describe(&cmd);
            let t = now as u64;
            self.log.push((format!("{:02}:{:02}", t / 60 % 60, t % 60), line.clone()));
            if self.log.len() > 200 {
                self.log.remove(0);
            }
            self.toast = Some((line, now));
            apply(cmd);
        }
        if let Some((line, at)) = &self.toast {
            if now - at > 2.5 {
                self.toast = None;
            } else {
                toast(ctx, line);
                ctx.request_repaint_after(std::time::Duration::from_millis(200));
            }
        }
        self.rects = work.rects;
    }

    /// Rects (in points) of the overlay's interactive areas, for input
    /// hit-testing: panels that take input, the dock, open dropdowns.
    pub fn open_rects(&self, _ctx: &egui::Context) -> Vec<egui::Rect> {
        self.rects.clone()
    }

    /// Something stays on screen while every menu is closed (a pinned panel):
    /// the frame must still be drawn, but none of it takes input.
    pub fn draws_when_closed(&self) -> bool {
        !admin_on() && self.pinned.iter().any(|p| self.is_open(*p))
    }

    /// True when the Impulse panel is pinned and still drawing with the overlay
    /// closed. Only that combination needs the aim trace while closed, and only
    /// the draw path knows it, so it is reported up to `lib::set_pinned_aim`.
    pub fn pinned_aim_visible(&self) -> bool {
        #[cfg(feature = "admin")]
        {
            !admin_on()
                && self.pinned.iter().any(|p| *p == P::Impulse)
                && self.is_open(P::Impulse)
        }
        #[cfg(not(feature = "admin"))]
        {
            false
        }
    }

    fn is_open(&self, p: P) -> bool {
        if p == P::Teleport {
            return teleport_on();
        }
        self.open.get(&p).copied().unwrap_or(false)
    }

    /// None = hidden; Some(interactive).
    fn visibility(&self, p: P) -> Option<bool> {
        if !self.is_open(p) {
            return None;
        }
        let on = admin_on() || (matches!(p, P::Teleport | P::Emotes) && teleport_on());
        if on {
            Some(true)
        } else if self.pinned.contains(&p) {
            Some(false)
        } else {
            None
        }
    }

    fn set_open(&mut self, p: P, open: bool) {
        if p == P::Teleport {
            crate::set_open(&crate::TELEPORT_OPEN, "teleport menu", open);
            // Opened from the dock: Teleport alone. Only Tab (seen as a new
            // open in show()) brings Emotes with it, as the old menu did.
            self.teleport_was_open = open;
        } else {
            self.open.insert(p, open);
        }
    }

    /// Open the default set, leaving closed any panel that would not fit
    /// beside the others on this screen.
    fn open_defaults(&mut self, screen: Rect) {
        let mut placed: HashMap<P, Rect> = HashMap::new();
        for &p in ORDER {
            let def = def(p);
            if !def.open_at_start || p == P::Teleport {
                continue;
            }
            let pos = column_pos(p, screen, &placed);
            // Tall panels scroll their body, so cap the estimate at the screen.
            let h = def.est_h.min(screen.height() - 200.0);
            let rect = Rect::from_min_size(pos, vec2(def.width, h));
            let fits = rect.bottom() <= screen.bottom() - 90.0
                && !placed.values().any(|r| r.expand(6.0).intersects(rect));
            self.open.insert(p, fits);
            if fits {
                placed.insert(p, rect);
            }
        }
    }

    /// Where a panel opens when it has no saved position: its column, under
    /// its `under` panel; if that spot is taken, the first free spot.
    fn default_pos(&self, ctx: &egui::Context, p: P, screen: Rect) -> Pos2 {
        let shown: HashMap<P, Rect> = ORDER
            .iter()
            .filter(|q| **q != p && self.visibility(**q).is_some())
            .filter_map(|q| ctx.memory(|m| m.area_rect(window_id(*q))).map(|r| (*q, r)))
            .collect();
        let pos = column_pos(p, screen, &shown);
        let def = def(p);
        let h = def.est_h.min(screen.height() - 200.0);
        let rect = Rect::from_min_size(pos, vec2(def.width, h));
        if !shown.values().any(|r| r.expand(6.0).intersects(rect)) {
            return pos;
        }
        let mut y = 92.0;
        while y + h <= screen.bottom() - 90.0 {
            let mut x = 14.0;
            while x + def.width <= screen.right() - 14.0 {
                let r = Rect::from_min_size(egui::pos2(x, y), vec2(def.width, h));
                if !shown.values().any(|o| o.expand(8.0).intersects(r)) {
                    return r.min;
                }
                x += 16.0;
            }
            y += 16.0;
        }
        pos
    }

    #[allow(clippy::too_many_arguments)]
    fn panel(
        &mut self,
        ctx: &egui::Context,
        p: P,
        screen: Rect,
        interactive: bool,
        connected: bool,
        state: &GameState,
        work: &mut Work,
    ) {
        let def = def(p);
        let id = window_id(p);
        let stored_size = layout::size(def.key);
        let user_size = self
            .resizing
            .get(&p)
            .copied()
            .or(stored_size)
            .map(|s| clamp_panel_size(&def, s, screen));
        let pos = match layout::get(def.key) {
            Some(saved) => saved,
            None => self.default_pos(ctx, p, screen),
        };
        let saved = layout::get(def.key).is_some();
        let frames = self.frames.entry(p).or_insert(0);
        *frames = frames.saturating_add(1).min(4);
        let settled = *frames > 2;
        // Panel sizes are only known after a frame or two; until then keep a
        // panel without a saved spot on its computed default, so one placed
        // under another lands below that one's real height.
        let follow_default = !saved && *frames <= 3;
        let pinned = self.pinned.contains(&p);
        let can_pin = cfg!(feature = "admin") && p != P::Teleport;

        let frame = egui::Frame::none()
            .fill(PANEL)
            .stroke(Stroke::new(1.0_f32, if pinned { EDGE } else { LINE }))
            .rounding(10.0)
            .shadow(egui::Shadow {
                offset: vec2(0.0, 14.0),
                blur: 40.0,
                spread: 0.0,
                color: Color32::from_black_alpha(140),
            });
        let mut window = egui::Window::new(def.name)
            .id(id)
            .title_bar(false)
            .frame(frame)
            .resizable(false)
            .auto_sized()
            .collapsible(false)
            .default_pos(pos)
            .constrain(settled)
            .interactable(interactive);
        if let Some(force) = self.force.get(&p) {
            window = window.current_pos(*force);
        } else if follow_default {
            window = window.current_pos(pos);
        }
        let body_max = (screen.height() - 230.0).max(160.0);
        let (mut close, mut pin) = (false, false);
        let mut tp = std::mem::take(&mut self.tp);
        #[cfg(feature = "admin")]
        let mut admin = std::mem::take(&mut self.admin);
        let log = &self.log;
        let w = user_size.map(|s| s.x).unwrap_or(def.width);
        let mut grip_drag: Option<egui::Vec2> = None;
        let mut grip_release = false;
        let mut grip_size: Option<egui::Vec2> = None;
        let shown = window.show(ctx, |ui| {
            if !interactive {
                ui.multiply_opacity(0.82);
            }
            ui.set_width(w);
            ui.spacing_mut().item_spacing = vec2(8.0, 0.0);
            let header_top = ui.cursor().top();
            header(ui, &def, w, interactive, can_pin, pinned, &mut pin, &mut close);
            let header_h = ui.cursor().top() - header_top;
            egui::Frame::none()
                .inner_margin(Margin { left: 14.0, right: 14.0, top: 12.0, bottom: 14.0 })
                .show(ui, |ui| {
                    ui.set_width(w - 28.0);
                    ui.spacing_mut().item_spacing = vec2(8.0, 8.0);
                    // A user-resized panel fills the height the user dragged it
                    // to; content-sized panels keep their natural height.
                    let body_h = user_size.map(|s| (s.y - header_h - 26.0).max(40.0));
                    if let Some(h) = body_h {
                        ui.set_min_height(h);
                    }
                    #[cfg(feature = "admin")]
                    let needs_game = !matches!(p, P::Log | P::Chat);
                    #[cfg(not(feature = "admin"))]
                    let needs_game = true;
                    if needs_game && !connected {
                        ui.colored_label(AMBER, "Waiting for the Lua mod...");
                        return;
                    }
                    egui::ScrollArea::vertical()
                        .id_salt(("body", def.key))
                        .max_height(body_h.unwrap_or(body_max))
                        .show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            let extra =
                                user_size.map(|s| (s.y - def.est_h).max(0.0)).unwrap_or(0.0);
                            #[cfg(not(feature = "admin"))]
                            let _ = extra;
                            match p {
                                #[cfg(feature = "admin")]
                                P::Impulse => impulse_ui(ui, state, work),
                                #[cfg(feature = "admin")]
                                P::RaceCam => racecam_ui(ui, state, work),
                                #[cfg(feature = "admin")]
                                P::Build => build_ui(ui, &mut admin, work),
                                #[cfg(feature = "admin")]
                                P::Props => props_ui(ui, state, &mut admin, work),
                                #[cfg(feature = "admin")]
                                P::Vehicles => vehicles_ui(ui, &mut admin, work),
                                #[cfg(feature = "admin")]
                                P::Players => players_ui(ui, &mut admin, state, work, extra),
                                P::Teleport => teleport_ui(ui, &mut tp, work, body_h),
                                P::Emotes => emotes_ui(ui, work),
                                #[cfg(feature = "admin")]
                                P::Log => log_ui(ui, log, body_h.unwrap_or(150.0)),
                                #[cfg(feature = "admin")]
                                P::Chat => chat_ui(ui, body_h.unwrap_or(320.0)),
                            }
                        });
                });
            if interactive {
                // Corner grip: drag to resize, saved on release.
                let content = ui.min_rect();
                let grip = Rect::from_min_size(content.max - vec2(18.0, 18.0), vec2(18.0, 18.0));
                let resp = ui.interact(grip, id.with("resize_grip"), Sense::drag());
                let colour = if resp.dragged() {
                    ACCENT
                } else if resp.hovered() {
                    INK
                } else {
                    DIM
                };
                let painter = ui.painter();
                for k in 0..3 {
                    let off = 4.0 + k as f32 * 4.0;
                    painter.line_segment(
                        [
                            egui::pos2(content.right() - off, content.bottom() - 2.0),
                            egui::pos2(content.right() - 2.0, content.bottom() - off),
                        ],
                        Stroke::new(1.5_f32, colour),
                    );
                }
                if resp.hovered() || resp.dragged() {
                    ui.ctx().set_cursor_icon(egui::CursorIcon::ResizeNwSe);
                }
                grip_size = Some(vec2(w, content.height()));
                if resp.dragged() {
                    grip_drag = Some(resp.drag_delta());
                } else if resp.drag_stopped() {
                    grip_release = true;
                }
            }
        });
        if let Some(delta) = grip_drag {
            // Start from what is actually on screen (content minimums can hold a
            // panel larger than the requested size), then accumulate the drag.
            let base = self
                .resizing
                .get(&p)
                .copied()
                .or(grip_size)
                .unwrap_or_else(|| stored_size.unwrap_or(vec2(def.width, def.est_h)));
            self.resizing
                .insert(p, clamp_panel_size(&def, base + delta, screen));
        }
        if grip_release {
            if let Some(size) = self.resizing.remove(&p) {
                layout::set_size(def.key, size);
            }
        }
        let _ = (state, log);
        self.tp = tp;
        #[cfg(feature = "admin")]
        {
            self.admin = admin;
        }
        if close {
            self.set_open(p, false);
        }
        if pin && !self.pinned.remove(&p) {
            self.pinned.insert(p);
        }
        let Some(shown) = shown else { return };
        if interactive {
            work.rects.push(shown.response.rect);
        }
        // Content minimums (fixed-width controls / wrapping notes) can hold a
        // panel larger than the dragged size; store the real size so the next
        // frame's width matches what is on screen (no unpainted header strip).
        if let Some(us) = user_size {
            if !self.resizing.contains_key(&p) {
                let actual = shown.response.rect.size();
                if (actual.x - us.x).abs() > 1.0 || (actual.y - us.y).abs() > 1.0 {
                    layout::set_size(def.key, actual);
                }
            }
        }
        // Save only positions the user chose: when a drag of this panel ends.
        if shown.response.dragged() {
            self.dragging.insert(p);
        } else if self.dragging.remove(&p) {
            if let Some(rect) = ctx.memory(|m| m.area_rect(id)) {
                layout::set(def.key, rect.min);
            }
        }
    }

    #[cfg(feature = "admin")]
    fn dock(&mut self, ctx: &egui::Context, screen: Rect, work: &mut Work) {
        let mut toggle: Option<P> = None;
        let mut reset = false;
        let shown = egui::Area::new(egui::Id::new("mt_overlay_dock"))
            .order(egui::Order::Foreground)
            .anchor(Align2::CENTER_BOTTOM, vec2(0.0, -16.0))
            .show(ctx, |ui| {
                egui::Frame::none()
                    .fill(PANEL)
                    .stroke(Stroke::new(1.0_f32, LINE))
                    .rounding(14.0)
                    .inner_margin(8.0)
                    .show(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 6.0;
                            for &p in DOCK {
                                let def = def(p);
                                if dock_tile(ui, def.icon, self.is_open(p)).on_hover_text(def.name).clicked() {
                                    toggle = Some(p);
                                }
                            }
                            ui.add(egui::Separator::default().vertical().spacing(10.0));
                            if dock_tile(ui, "⟲", false).on_hover_text("Reset layout").clicked() {
                                reset = true;
                            }
                        });
                    });
            });
        work.rects.push(shown.response.rect);
        if let Some(p) = toggle {
            let open = !self.is_open(p);
            self.set_open(p, open);
        }
        if reset {
            self.reset_layout(ctx, screen);
        }
    }

    /// Back to the default panels and places; saved positions are replaced.
    #[cfg(feature = "admin")]
    fn reset_layout(&mut self, ctx: &egui::Context, screen: Rect) {
        self.pinned.clear();
        self.open.clear();
        // Forget what was saved, then write the fresh defaults back below, so a
        // panel that is closed when the reset happens does not keep its old
        // place next session.
        layout::reset();
        crate::set_open(&crate::TELEPORT_OPEN, "teleport menu", false);
        self.open_defaults(screen);
        let mut placed: HashMap<P, Rect> = HashMap::new();
        for &p in ORDER {
            if !self.is_open(p) {
                continue;
            }
            let pos = column_pos(p, screen, &placed);
            let size = ctx
                .memory(|m| m.area_rect(window_id(p)))
                .map(|r| r.size())
                .unwrap_or(vec2(def(p).width, def(p).est_h));
            placed.insert(p, Rect::from_min_size(pos, size));
            layout::set(def(p).key, pos);
            self.force.insert(p, pos);
        }
    }
}

fn window_id(p: P) -> egui::Id {
    egui::Id::new(("mt_overlay", def(p).key))
}

/// Top-left of a panel in its default column, under its `under` panel when
/// that one is placed.
fn column_pos(p: P, screen: Rect, placed: &HashMap<P, Rect>) -> Pos2 {
    let def = def(p);
    let x = match def.col {
        Col::Left => screen.left() + 14.0,
        Col::Right => screen.right() - def.width - 14.0,
        Col::Centre => (screen.center().x - def.width / 2.0).max(14.0),
    };
    let y = def
        .under
        .and_then(|u| placed.get(&u))
        .map(|r| r.bottom() + 12.0)
        .unwrap_or(screen.top() + 92.0);
    egui::pos2(x, y)
}

/// Keep a user-picked panel size sane: at least a usable width/height and
/// inside the screen, so a corner dragged past the edge cannot lose the panel.
fn clamp_panel_size(def: &Def, s: egui::Vec2, screen: Rect) -> egui::Vec2 {
    // 240 px keeps the header title, a three-way segmented control and the
    // report tabs legible; panels designed narrower (Emotes) keep their width.
    let min_w = 240.0_f32.min(def.width);
    let max_w = (screen.width() - 28.0).max(def.width);
    // Floor stays below the shortest content-sized panel (RaceCam/props can be
    // ~70-85 px), so grabbing the grip does not jump the size on the first frame.
    let max_h = (screen.height() - 60.0).max(60.0);
    vec2(s.x.clamp(min_w, max_w), s.y.clamp(60.0, max_h))
}

// ---------------------------------------------------------------- look

/// Dark overlay theme; the system UI font (Segoe UI) when it can be read.
fn install_style(ctx: &egui::Context) {
    #[cfg(windows)]
    {
        // Segoe UI for Latin, then the standard Windows CJK/Thai faces as
        // fallbacks — without them Chinese/Japanese/Korean/Thai chat is tofu.
        let faces = [
            ("system", "segoeui.ttf"),
            ("zh", "msyh.ttc"),
            ("ja", "YuGothM.ttc"),
            ("ko", "malgun.ttf"),
            ("th", "leelawui.ttf"),
        ];
        let mut fonts = egui::FontDefinitions::default();
        let mut loaded = Vec::new();
        for (name, file) in faces {
            if let Ok(bytes) = std::fs::read(format!(r"C:\Windows\Fonts\{file}")) {
                fonts.font_data.insert(name.into(), egui::FontData::from_owned(bytes));
                loaded.push(name);
            }
        }
        if !loaded.is_empty() {
            if let Some(list) = fonts.families.get_mut(&egui::FontFamily::Proportional) {
                for name in loaded.into_iter().rev() {
                    list.insert(0, name.into());
                }
            }
            ctx.set_fonts(fonts);
        }
    }
    let mut style = (*ctx.style()).clone();
    use egui::{FontFamily, TextStyle};
    style.text_styles = [
        (TextStyle::Small, FontId::new(12.5, FontFamily::Proportional)),
        (TextStyle::Body, FontId::new(15.0, FontFamily::Proportional)),
        (TextStyle::Button, FontId::new(15.0, FontFamily::Proportional)),
        (TextStyle::Heading, FontId::new(17.0, FontFamily::Proportional)),
        (TextStyle::Monospace, FontId::new(13.0, FontFamily::Monospace)),
    ]
    .into();
    style.interaction.selectable_labels = false;
    style.spacing.item_spacing = vec2(8.0, 8.0);
    style.spacing.button_padding = vec2(12.0, 6.0);
    style.spacing.interact_size.y = 32.0;
    let v = &mut style.visuals;
    v.dark_mode = true;
    v.override_text_color = None;
    v.window_fill = PANEL;
    v.panel_fill = PANEL;
    v.extreme_bg_color = FIELD;
    v.faint_bg_color = FIELD;
    v.window_rounding = Rounding::same(10.0);
    v.window_stroke = Stroke::new(1.0_f32, LINE);
    v.menu_rounding = Rounding::same(8.0);
    v.selection.bg_fill = SEL;
    v.selection.stroke = Stroke::new(1.0_f32, ACCENT);
    v.hyperlink_color = ACCENT;
    v.text_cursor.stroke = Stroke::new(2.0_f32, ACCENT);
    let w = &mut v.widgets;
    w.noninteractive.bg_fill = PANEL;
    w.noninteractive.weak_bg_fill = PANEL;
    w.noninteractive.bg_stroke = Stroke::new(1.0_f32, LINE);
    w.noninteractive.fg_stroke = Stroke::new(1.0_f32, INK);
    for (st, fill, edge) in [
        (&mut w.inactive, CHIP, LINE),
        (&mut w.hovered, CHIP_H, EDGE),
        (&mut w.active, SEL, ACCENT),
        (&mut w.open, CHIP_H, EDGE),
    ] {
        st.bg_fill = fill;
        st.weak_bg_fill = fill;
        st.bg_stroke = Stroke::new(1.0_f32, edge);
        st.fg_stroke = Stroke::new(1.5_f32, INK);
        st.rounding = Rounding::same(6.0);
        st.expansion = 0.0;
    }
    // Text fields: dark well with a cyan edge while typing.
    w.inactive.bg_fill = FIELD;
    w.hovered.bg_fill = FIELD;
    w.active.bg_fill = FIELD;
    ctx.set_style(style);
}

/// Dims the game and shows the title and the Back-to-game button.
fn hud(ctx: &egui::Context, screen: Rect, state: &GameState, work: &mut Work) {
    let painter = ctx.layer_painter(egui::LayerId::background());
    painter.rect_filled(screen, 0.0, Color32::from_black_alpha(120));
    if !state.self_name.is_empty() {
        painter.text(
            egui::pos2(screen.left() + 20.0, 16.0),
            Align2::LEFT_TOP,
            &state.self_name,
            FontId::proportional(15.0),
            DIM,
        );
    }
    painter.text(
        egui::pos2(screen.center().x, 14.0),
        Align2::CENTER_TOP,
        "MOTOR TOWN ADMIN",
        FontId::proportional(26.0),
        INK,
    );
    painter.text(
        egui::pos2(screen.center().x, 46.0),
        Align2::CENTER_TOP,
        "Ctrl+Shift+F10 toggles · Tab opens Teleport · Esc closes",
        FontId::proportional(12.5),
        ACCENT,
    );
    #[cfg(feature = "admin")]
    {
        let shown = egui::Area::new(egui::Id::new("mt_overlay_back"))
            .order(egui::Order::Foreground)
            .anchor(Align2::RIGHT_TOP, vec2(-20.0, 14.0))
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 12.0;
                    // Right-aligned text without a right-to-left layout, which
                    // would take the whole screen width inside this Area.
                    let (rect, _) = ui.allocate_exact_size(vec2(170.0, 44.0), Sense::hover());
                    let p = ui.painter();
                    p.text(rect.right_top() + vec2(0.0, 3.0), Align2::RIGHT_TOP, "Back to game", FontId::proportional(17.0), INK);
                    p.text(rect.right_bottom() - vec2(0.0, 3.0), Align2::RIGHT_BOTTOM, "Pinned panels stay visible", FontId::proportional(13.0), DIM);
                    let close = egui::Button::new(RichText::new("🗙").size(18.0).color(INK))
                        .fill(CHIP)
                        .rounding(8.0)
                        .min_size(vec2(44.0, 44.0));
                    if ui.add(close).clicked() {
                        crate::set_open(&crate::ADMIN_OPEN, "admin panel", false);
                    }
                });
            });
        work.rects.push(shown.response.rect);
    }
    #[cfg(not(feature = "admin"))]
    let _ = work;
}

fn toast(ctx: &egui::Context, line: &str) {
    egui::Area::new(egui::Id::new("mt_overlay_toast"))
        .order(egui::Order::Tooltip)
        .interactable(false)
        .anchor(Align2::CENTER_BOTTOM, vec2(0.0, -96.0))
        .show(ctx, |ui| {
            egui::Frame::none()
                .fill(HEAD)
                .stroke(Stroke::new(1.0_f32, EDGE))
                .rounding(8.0)
                .inner_margin(Margin::symmetric(14.0, 8.0))
                .show(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.label(RichText::new("Sent").color(DIM));
                        ui.label(RichText::new(line).monospace().color(INK));
                    });
                });
        });
}

fn header(
    ui: &mut Ui,
    def: &Def,
    width: f32,
    interactive: bool,
    can_pin: bool,
    pinned: bool,
    pin: &mut bool,
    close: &mut bool,
) {
    egui::Frame::none()
        .fill(HEAD)
        .rounding(Rounding { nw: 10.0, ne: 10.0, sw: 0.0, se: 0.0 })
        .inner_margin(Margin { left: 14.0, right: 8.0, top: 6.0, bottom: 6.0 })
        .show(ui, |ui| {
            ui.set_width(width - 22.0);
            ui.horizontal(|ui| {
                ui.set_min_height(32.0);
                ui.spacing_mut().item_spacing.x = 6.0;
                // Reserve the pin/close width first, then give the title what is
                // left and truncate it: a narrow panel must not draw the title
                // over the buttons.
                let buttons_w = if !interactive {
                    0.0
                } else if can_pin {
                    2.0 * 32.0 + 2.0
                } else {
                    32.0
                };
                ui.label(RichText::new(def.icon).size(16.0).color(ACCENT));
                let title_w = (ui.available_width() - buttons_w - 6.0).max(24.0);
                ui.allocate_ui_with_layout(
                    vec2(title_w, 32.0),
                    Layout::left_to_right(Align::Center),
                    |ui| {
                        ui.add(
                            egui::Label::new(RichText::new(def.name).size(17.0).color(ACCENT))
                                .truncate(),
                        );
                    },
                );
                if !interactive {
                    return;
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    ui.spacing_mut().item_spacing.x = 2.0;
                    if icon_button(ui, "🗙", false).on_hover_text("Close").clicked() {
                        *close = true;
                    }
                    if can_pin {
                        let tip = if pinned { "Unpin" } else { "Pin: keep visible in game" };
                        if icon_button(ui, "📌", pinned).on_hover_text(tip).clicked() {
                            *pin = true;
                        }
                    }
                });
            });
        });
}

fn icon_button(ui: &mut Ui, icon: &str, on: bool) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(32.0, 32.0), Sense::click());
    let hovered = resp.hovered();
    if hovered || on {
        ui.painter().rect_filled(rect, 6.0, CHIP);
    }
    let colour = if on { ACCENT } else if hovered { INK } else { DIM };
    ui.painter().text(rect.center(), Align2::CENTER_CENTER, icon, FontId::proportional(15.0), colour);
    resp
}

#[cfg(feature = "admin")]
fn dock_tile(ui: &mut Ui, icon: &str, open: bool) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(48.0, 48.0), Sense::click());
    let hovered = resp.hovered();
    let fill = if open || hovered { CHIP_H } else { CHIP };
    let tile = if open { rect.translate(vec2(0.0, -2.0)) } else { rect };
    ui.painter().rect_filled(tile, 10.0, fill);
    if open {
        ui.painter().rect_stroke(tile, 10.0, Stroke::new(1.0_f32, EDGE));
        ui.painter().circle_filled(egui::pos2(rect.center().x, rect.bottom() - 6.0), 2.0, ACCENT);
    }
    let colour = if open { ACCENT } else if hovered { INK } else { DIM };
    ui.painter().text(tile.center() - vec2(0.0, 1.0), Align2::CENTER_CENTER, icon, FontId::proportional(20.0), colour);
    resp
}

// ---------------------------------------------------------------- widgets

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Plain,
    Go,
    Red,
}

/// A 36 px button, label centred; `width` 0 = fit the label,
/// f32::INFINITY = fill the row. Disabled ones are drawn at 40 %.
fn btn(ui: &mut Ui, label: &str, kind: Kind, enabled: bool, width: f32) -> bool {
    let (fill, hover) = match kind {
        Kind::Plain => (CHIP, CHIP_H),
        Kind::Go => (GO, GO_H),
        Kind::Red => (RED, RED_H),
    };
    let font = FontId::proportional(15.0);
    let text_w = ui.fonts(|f| f.layout_no_wrap(label.to_string(), font.clone(), INK).size().x);
    let width = if width.is_infinite() {
        ui.available_width()
    } else if width == 0.0 {
        text_w + 28.0
    } else {
        width
    };
    let sense = if enabled { Sense::click() } else { Sense::hover() };
    let (rect, resp) = ui.allocate_exact_size(vec2(width, 36.0), sense);
    let alpha = if enabled { 1.0 } else { 0.4 };
    let bg = if enabled && resp.hovered() { hover } else { fill };
    ui.painter().rect_filled(rect, 6.0, bg.gamma_multiply(alpha));
    ui.painter().text(rect.center(), Align2::CENTER_CENTER, label, font, INK.gamma_multiply(alpha));
    enabled && resp.clicked()
}

fn seg(ui: &mut Ui, options: &[&str], current: usize, full: bool) -> Option<usize> {
    let mut picked = None;
    // Dark track with 3 px padding; `full` makes it span the row and split it
    // equally between the options, as in the mockup.
    egui::Frame::none()
        .fill(TRACK)
        .rounding(7.0)
        .inner_margin(3.0)
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 2.0;
                let n = options.len() as f32;
                let each = if full { Some(((ui.available_width() - 2.0 * (n - 1.0)) / n).floor()) } else { None };
                for (i, opt) in options.iter().enumerate() {
                    let on = i == current;
                    let font = FontId::proportional(14.0);
                    let text_w = ui.fonts(|f| f.layout_no_wrap(opt.to_string(), font.clone(), INK).size().x);
                    let w = each.unwrap_or(text_w + 22.0);
                    let (rect, resp) = ui.allocate_exact_size(vec2(w, 30.0), Sense::click());
                    if on {
                        ui.painter().rect_filled(rect, 5.0, ACCENT);
                    } else if resp.hovered() {
                        ui.painter().rect_filled(rect, 5.0, CHIP);
                    }
                    let colour = if on { ON_ACCENT } else if resp.hovered() { INK } else { DIM };
                    ui.painter().text(rect.center(), Align2::CENTER_CENTER, *opt, font, colour);
                    if resp.clicked() && !on {
                        picked = Some(i);
                    }
                }
            });
        });
    picked
}

/// A label in a fixed 76 px column, then a segmented control filling the row.
/// When the row is too narrow for the option labels, the label sits above the
/// control instead, so the options never draw over each other.
fn option_row(ui: &mut Ui, label: &str, options: &[&str], current: usize) -> Option<usize> {
    let mut picked = None;
    let font = FontId::proportional(14.0);
    // Width the row needs for the full-width segment to keep every option's
    // text inside its own segment: label 76 + gap 12, frame 6, gaps, and one
    // option cell per label (widest text + 4 px breathing room).
    let n = options.len() as f32;
    let max_w = options
        .iter()
        .map(|o| ui.fonts(|f| f.layout_no_wrap((*o).to_string(), font.clone(), INK).size().x))
        .fold(0.0_f32, f32::max);
    let need = 76.0 + 12.0 + 6.0 + 2.0 * (n - 1.0) + n * (max_w + 4.0);
    if ui.available_width() >= need {
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 12.0;
            let (rect, _) = ui.allocate_exact_size(vec2(76.0, 36.0), Sense::hover());
            ui.painter().text(rect.left_center(), Align2::LEFT_CENTER, label, FontId::proportional(13.0), DIM);
            picked = seg(ui, options, current, true);
        });
    } else {
        ui.vertical(|ui| {
            ui.label(RichText::new(label).size(13.0).color(DIM));
            picked = seg(ui, options, current, true);
        });
    }
    picked
}

fn field(ui: &mut Ui, text: &mut String, hint: &str, width: f32) -> egui::Response {
    let width = if width.is_infinite() { ui.available_width() } else { width };
    // desired_width is the text area; the frame adds the margin on each side.
    let width = (width - 16.0).max(24.0);
    ui.add(
        egui::TextEdit::singleline(text)
            .hint_text(RichText::new(hint).color(DIM))
            .font(FontId::proportional(16.0))
            .desired_width(width)
            .margin(Margin::symmetric(8.0, 8.0)),
    )
}

fn heading(ui: &mut Ui, text: &str) {
    ui.label(RichText::new(text).size(15.0).color(INK).strong());
}

fn note(ui: &mut Ui, text: &str) {
    ui.label(RichText::new(text).size(13.0).color(DIM));
}

/// A line of dim text with one monospace command in it.
fn sends(ui: &mut Ui, cmd: &str) {
    ui.horizontal_wrapped(|ui| {
        ui.spacing_mut().item_spacing.x = 4.0;
        ui.label(RichText::new("Sends").size(13.0).color(DIM));
        ui.label(RichText::new(cmd).monospace().color(INK));
    });
}

/// Name with its command under it, and one button on the right.
fn cmd_row(ui: &mut Ui, name: &str, cmd: &str, label: &str, kind: Kind) -> bool {
    let mut hit = false;
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing.y = 0.0;
            ui.label(RichText::new(name).color(INK));
            ui.label(RichText::new(cmd).monospace().size(12.0).color(DIM));
        });
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
            hit = btn(ui, label, kind, true, 92.0);
        });
    });
    hit
}

/// A full-width row in a list, text on the left, optional hint on the right.
fn list_row(ui: &mut Ui, text: &str, hint: &str, selected: bool, lit: bool) -> egui::Response {
    // Take the item gap into the row so there is no dead strip between rows:
    // same 30px look and pitch, but every pixel of the list is clickable.
    let gap = ui.spacing().item_spacing.y;
    ui.spacing_mut().item_spacing.y = 0.0;
    let (hit, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 30.0 + gap), Sense::click());
    ui.spacing_mut().item_spacing.y = gap;
    let rect = hit.shrink2(vec2(0.0, gap / 2.0));
    let fill = if selected {
        SEL
    } else if lit || resp.hovered() {
        CHIP
    } else {
        Color32::TRANSPARENT
    };
    ui.painter().rect_filled(rect, 5.0, fill);
    ui.painter().text(
        rect.left_center() + vec2(10.0, 0.0),
        Align2::LEFT_CENTER,
        text,
        FontId::proportional(15.0),
        INK,
    );
    if !hint.is_empty() {
        ui.painter().text(
            rect.right_center() - vec2(10.0, 0.0),
            Align2::RIGHT_CENTER,
            hint,
            FontId::monospace(12.0),
            DIM,
        );
    }
    resp
}

/// Searchable dropdown: a text box whose list floats above every panel
/// (Foreground order), so panel edges never clip it.
#[cfg(feature = "admin")]
#[derive(Default)]
struct Combo {
    text: String,
    picked: Option<usize>,
    open: bool,
    lit: usize,
    over_popup: bool,
    /// The arrow keys moved `lit` this frame: bring it into view once.
    /// (Scrolling to it every frame would undo the user's own scrolling.)
    scroll_to_lit: bool,
}

#[cfg(feature = "admin")]
struct Item<'a> {
    label: &'a str,
    hint: &'a str,
    group: &'a str,
}

#[cfg(feature = "admin")]
#[allow(dead_code)] // callers only need the side effects today
enum ComboEvent {
    None,
    Picked(usize),
    Cleared,
}

#[cfg(feature = "admin")]
fn combo(
    ui: &mut Ui,
    salt: &str,
    st: &mut Combo,
    items: &[Item],
    hint: &str,
    width: f32,
    work: &mut Work,
) -> ComboEvent {
    let mut event = ComboEvent::None;
    let resp = field(ui, &mut st.text, hint, width);
    // chevron
    let c = resp.rect.right_center() - vec2(14.0, 0.0);
    ui.painter().line_segment([c + vec2(-5.0, -2.5), c + vec2(0.0, 2.5)], Stroke::new(1.5_f32, DIM));
    ui.painter().line_segment([c + vec2(0.0, 2.5), c + vec2(5.0, -2.5)], Stroke::new(1.5_f32, DIM));

    if resp.gained_focus() || resp.clicked() {
        st.open = true;
        st.lit = 0;
    }
    if resp.changed() {
        st.open = true;
        st.lit = 0;
        if st.picked.take().is_some() {
            event = ComboEvent::Cleared;
        }
    }
    let needle = st.text.to_lowercase();
    let shown: Vec<usize> = if st.picked.is_some() {
        (0..items.len()).collect()
    } else {
        (0..items.len())
            .filter(|i| {
                let it = &items[*i];
                it.label.to_lowercase().contains(&needle) || it.hint.to_lowercase().contains(&needle)
            })
            .collect()
    };
    if resp.has_focus() {
        ui.input(|i| {
            if i.key_pressed(egui::Key::ArrowDown) {
                st.open = true;
                st.lit = (st.lit + 1).min(shown.len().saturating_sub(1));
                st.scroll_to_lit = true;
            }
            if i.key_pressed(egui::Key::ArrowUp) {
                st.lit = st.lit.saturating_sub(1);
                st.scroll_to_lit = true;
            }
        });
    }
    let mut pick: Option<usize> = None;
    // Enter in a single-line field ends editing: take the lit row.
    if resp.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter)) {
        pick = shown.get(st.lit).copied();
    }

    if st.open && pick.is_none() {
        let screen = ui.ctx().screen_rect();
        let below = screen.bottom() - resp.rect.bottom() - 12.0;
        let above = resp.rect.top() - screen.top() - 12.0;
        let up = below < 200.0 && above > below;
        let max_h = (if up { above } else { below }).clamp(120.0, 280.0);
        let (anchor, pivot) = if up {
            (resp.rect.left_top() - vec2(0.0, 4.0), Align2::LEFT_BOTTOM)
        } else {
            (resp.rect.left_bottom() + vec2(0.0, 4.0), Align2::LEFT_TOP)
        };
        let popup = egui::Area::new(ui.id().with(("combo", salt)))
            .order(egui::Order::Foreground)
            .fixed_pos(anchor)
            .pivot(pivot)
            .show(ui.ctx(), |ui| {
                egui::Frame::none()
                    .fill(Color32::from_rgb(18, 26, 36))
                    .stroke(Stroke::new(1.0_f32, EDGE))
                    .rounding(8.0)
                    .inner_margin(4.0)
                    .shadow(egui::Shadow {
                        offset: vec2(0.0, 10.0),
                        blur: 28.0,
                        spread: 0.0,
                        color: Color32::from_black_alpha(150),
                    })
                    .show(ui, |ui| {
                        ui.set_width(resp.rect.width() - 8.0);
                        ui.spacing_mut().item_spacing.y = 2.0;
                        egui::ScrollArea::vertical().max_height(max_h).show(ui, |ui| {
                            ui.set_width(resp.rect.width() - 8.0);
                            if shown.is_empty() {
                                note(ui, "Nothing matches.");
                            }
                            let mut group = "";
                            for (n, i) in shown.iter().enumerate() {
                                let it = &items[*i];
                                if !it.group.is_empty() && it.group != group {
                                    group = it.group;
                                    ui.add_space(4.0);
                                    ui.label(RichText::new(group).size(12.0).color(DIM).strong());
                                }
                                let row = list_row(ui, it.label, it.hint, st.picked == Some(*i), n == st.lit);
                                if n == st.lit && st.scroll_to_lit {
                                    row.scroll_to_me(None);
                                    st.scroll_to_lit = false;
                                }
                                if row.clicked() {
                                    pick = Some(*i);
                                }
                            }
                        });
                    });
            });
        work.rects.push(popup.response.rect);
        // The popup lives on its own Foreground layer, so the panel's
        // `rect_contains_pointer` (which checks the panel's layer) is always
        // false here. Test the pointer position against the popup directly.
        let r = popup.response.rect;
        st.over_popup = ui.input(|i| i.pointer.latest_pos().is_some_and(|p| r.contains(p)));
    }

    if let Some(i) = pick {
        st.picked = Some(i);
        st.text = items[i].label.to_string();
        st.open = false;
        st.over_popup = false;
        ui.memory_mut(|m| m.surrender_focus(resp.id));
        event = ComboEvent::Picked(i);
    } else if st.open && !resp.has_focus() && !st.over_popup {
        st.open = false;
        if st.picked.is_none() {
            st.text.clear();
        }
    }
    event
}

// ---------------------------------------------------------------- admin panels

#[cfg(feature = "admin")]
#[derive(Default)]
struct Admin {
    // World builder
    place: usize,
    garage: String,
    pump: String,
    asset: String,
    dealer: Combo,
    display: String,
    // Static props
    props: props::PropsPanel,
    // Vehicles
    model: Combo,
    vehicle_id: String,
    alias: String,
    // Players
    filter: String,
    sel: Option<(String, String)>,
    tab: usize,
    kind: usize,
    /// Report view: 0 Summary, 1 Parts, 2 Mods (the parts modes), 3 Power.
    view: usize,
    dest: Combo,
    mute_secs: String,
    new_name: String,
}

#[cfg(feature = "admin")]
fn impulse_ui(ui: &mut Ui, state: &GameState, work: &mut Work) {
    egui::Frame::none()
        .fill(FIELD)
        .rounding(8.0)
        .inner_margin(Margin::symmetric(12.0, 10.0))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing.y = 2.0;
            note(ui, "Aimed actor");
            match state.aimed_mass_kg {
                Some(kg) if kg > 0.0 => {
                    ui.label(RichText::new(format!("{} kg", thousands(kg))).size(26.0).color(INK));
                }
                _ => {
                    ui.label(RichText::new("Nothing with mass").size(17.0).color(DIM));
                }
            }
            // What it is and how far: `Shortcuts.lua` reports both, and the
            // mock's meter carries them under the mass.
            let mut meta: Vec<String> = Vec::new();
            if !state.aimed_class.is_empty() {
                meta.push(state.aimed_class.clone());
            }
            if let Some(m) = state.aimed_distance_m {
                meta.push(format!("{m:.0} m"));
            }
            if !meta.is_empty() {
                ui.label(RichText::new(meta.join(" · ")).size(12.0).color(DIM));
            }
        });

    note(ui, "Strength");
    let speed = state.impulse_mode == "speed";
    ui.horizontal(|ui| {
        if btn(ui, "−", Kind::Plain, true, 36.0) {
            work.out.push(if speed {
                Command::SetSpeedKmh((state.speed_kmh - 5.0).max(0.0))
            } else {
                Command::SetImpulseStrength(state.impulse_strength * 0.5)
            });
        }
        let mut v = if speed { state.speed_kmh } else { state.impulse_strength };
        let w = ui.available_width() - 44.0;
        let drag = egui::DragValue::new(&mut v).speed(if speed { 0.5 } else { 1000.0 }).max_decimals(0);
        if ui.add_sized([w, 34.0], drag).changed() {
            work.out.push(if speed { Command::SetSpeedKmh(v) } else { Command::SetImpulseStrength(v) });
        }
        if btn(ui, "+", Kind::Plain, true, 36.0) {
            work.out.push(if speed {
                Command::SetSpeedKmh(state.speed_kmh + 5.0)
            } else {
                Command::SetImpulseStrength(state.impulse_strength * 2.0)
            });
        }
    });
    note(ui, if speed { "km/h target speed · ± steps 5" } else { "raw impulse · ± halves and doubles" });

    {
        let rows: [(&str, &[&str], &String, fn(String) -> Command); 4] = [
            ("Mode", &["raw", "speed"], &state.impulse_mode, Command::SetImpulseMode),
            ("Direction", &["angled", "ray", "up"], &state.direction, Command::SetDirection),
            ("Origin", &["impact", "com"], &state.origin, Command::SetOrigin),
            ("Right click", &["despawn", "trunk", "engine"], &state.right_click, Command::SetRightClick),
        ];
        for (label, options, current, make) in rows {
            let cur = options.iter().position(|o| o == current).unwrap_or(usize::MAX);
            if let Some(i) = option_row(ui, label, options, cur) {
                work.out.push(make(options[i].to_string()));
            }
        }
    }

    note(ui, "Act on aimed actor");
    let half = (ui.available_width() - 8.0) / 2.0;
    for pair in [[("Impulse", "impulse", Kind::Go), ("Despawn", "despawn", Kind::Plain)], [("Door", "door", Kind::Plain), ("Engine", "engine", Kind::Plain)]] {
        ui.horizontal(|ui| {
            for (label, action, kind) in pair {
                if btn(ui, label, kind, true, half) {
                    work.out.push(Command::Trigger(action.into()));
                }
            }
        });
    }
}

#[cfg(feature = "admin")]
fn racecam_ui(ui: &mut Ui, state: &GameState, work: &mut Work) {
    // No RaceCam module in the Lua build (or an older Lua) sends no status.
    let Some(rc) = &state.racecam else {
        note(ui, "RaceCam is not loaded in this Lua build.");
        return;
    };
    ui.horizontal(|ui| {
        let (text, colour) = if rc.armed {
            ("LIVE", Color32::from_rgb(63, 207, 142))
        } else {
            ("STANDBY", DIM)
        };
        egui::Frame::none()
            .fill(CHIP)
            .rounding(10.0)
            .inner_margin(Margin::symmetric(10.0, 3.0))
            .show(ui, |ui| ui.label(RichText::new(text).size(12.5).color(colour).strong()));
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| note(ui, &format!("plan {}", rc.plan_id)));
    });
    match &rc.current_event {
        Some(event) => note(ui, &format!("Live event: {event}")),
        None => note(ui, "No live event."),
    }
    if btn(ui, "Load current event & open panel", Kind::Go, true, f32::INFINITY) {
        work.out.push(Command::Trigger("racecam_load_event".into()));
    }
    let half = (ui.available_width() - 8.0) / 2.0;
    ui.horizontal(|ui| {
        if btn(ui, "Open panel", Kind::Plain, true, half) {
            work.out.push(Command::Trigger("racecam_open".into()));
        }
        if btn(ui, "Panic stop", Kind::Red, rc.armed, half) {
            work.out.push(Command::Trigger("racecam_stop".into()));
        }
    });
    note(ui, &format!("Panel at 127.0.0.1:{}", rc.port));
}

/// Vehicle labels from the public catalog (fetched once per session), plus
/// a note when they are not loaded.
#[cfg(feature = "admin")]
fn labels() -> (Vec<String>, Option<String>) {
    if catalog::idle() {
        catalog::ensure_fetched();
    }
    catalog::current()
}

#[cfg(feature = "admin")]
fn props_ui(ui: &mut Ui, state: &GameState, a: &mut Admin, work: &mut Work) {
    // The panel works in game cm throughout.
    let cm = |p: Option<bridge::Point>| p.map(bridge::Point::cm);
    // The object under the crosshair comes from the backend's list of spawns:
    // its id, and the transform as the backend has it.
    let target = objects::target(
        state.hit_actor.map(|p| [p.x, p.y, p.z]),
        state.feet.map(|p| [p.x, p.y, p.z]),
    );
    let mut lines: Vec<String> = Vec::new();
    a.props
        .ui(ui, cm(state.aim), cm(state.feet), target.as_ref(), &mut lines);
    for line in lines {
        work.out.push(Command::Chat(line));
    }
}

#[cfg(feature = "admin")]
fn build_ui(ui: &mut Ui, a: &mut Admin, work: &mut Work) {
    heading(ui, "Place at my position");
    // Objects moved to their own panel (Static props), which also previews them
    // and can move/scale/delete what is already placed. Keep `place` inside the
    // three that remain: it is persisted per session and 3 used to be Object.
    a.place = a.place.min(2);
    if let Some(i) = seg(ui, &["Garage", "Dealership", "Fuel pump"], a.place, true) {
        a.place = i;
    }
    let (labels, label_note) = labels();
    let (button, cmd): (&str, Option<String>) = match a.place {
        0 => {
            note(ui, "Garage name");
            field(ui, &mut a.garage, "overlay", f32::INFINITY);
            let name = a.garage.trim();
            ("Place garage here", Some(format!("/spawn_garage {}", if name.is_empty() { "overlay" } else { name })))
        }
        1 => {
            note(ui, "Vehicle this dealership sells");
            let items: Vec<Item> = labels.iter().map(|l| Item { label: l, hint: "", group: "" }).collect();
            combo(ui, "dealer", &mut a.dealer, &items, &format!("Search {} vehicles", labels.len()), f32::INFINITY, work);
            if let Some(n) = &label_note {
                ui.horizontal(|ui| {
                    note(ui, n);
                    if btn(ui, "Reload", Kind::Plain, true, 0.0) {
                        catalog::reset();
                    }
                });
            }
            let cmd = a.dealer.picked.and_then(|i| labels.get(i)).map(|l| format!("/spawn_dealership {l}"));
            ("Place dealership here", cmd)
        }
        _ => {
            note(ui, "Fuel pump name");
            field(ui, &mut a.pump, "e.g. harbor_pump", f32::INFINITY);
            let name = a.pump.trim();
            ("Place fuel pump here", (!name.is_empty()).then(|| format!("/spawn_fuel_pump {name}")))
        }
    };
    if btn(ui, button, Kind::Go, cmd.is_some(), f32::INFINITY) {
        if let Some(cmd) = &cmd {
            work.out.push(Command::Chat(cmd.clone()));
        }
    }
    let placeholder = ["", "/spawn_dealership <pick a vehicle>", "/spawn_fuel_pump <name>"];
    sends(ui, cmd.as_deref().unwrap_or(placeholder[a.place.min(2)]));

    // A raw blueprint path is not one of the object aliases, so it stays here
    // rather than moving with them: `/spawn_asset` spawns any world asset.
    egui::CollapsingHeader::new(RichText::new("Spawn a raw asset path instead").size(13.0).color(DIM))
        .id_salt("raw_asset")
        .show(ui, |ui| {
            field(ui, &mut a.asset, "/Game/…/BP_Thing.BP_Thing_C", f32::INFINITY);
            let path = a.asset.trim();
            let cmd = (!path.is_empty()).then(|| format!("/spawn_asset {path}"));
            if btn(ui, "Spawn asset here", Kind::Go, cmd.is_some(), f32::INFINITY) {
                if let Some(cmd) = cmd.clone() {
                    work.out.push(Command::Chat(cmd));
                }
            }
            sends(ui, cmd.as_deref().unwrap_or("/spawn_asset <path>"));
        });
    ui.separator();

    heading(ui, "Remove near me (within 10 m)");
    for (name, cmd) in [("Garages", "/remove_garage"), ("Fuel pumps", "/remove_fuel_pump")] {
        if cmd_row(ui, name, cmd, "Remove", Kind::Red) {
            work.out.push(Command::Chat(cmd.into()));
        }
    }
    ui.separator();

    heading(ui, "Restore after a server restart");
    note(ui, "Recreates everything flagged to spawn on restart.");
    for (name, cmd, label) in [
        ("Garages", "/spawn_garages", "Restore"),
        ("Dealerships", "/spawn_dealerships", "Restore"),
    ] {
        if cmd_row(ui, name, cmd, label, Kind::Plain) {
            work.out.push(Command::Chat(cmd.into()));
        }
    }
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing.y = 2.0;
            ui.label(RichText::new("Display vehicles").color(INK));
            field(ui, &mut a.display, "all, or one id", 150.0);
        });
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
            if btn(ui, "Restore", Kind::Plain, true, 92.0) {
                let id = a.display.trim();
                let cmd = if id.is_empty() { "/spawn_displays".to_string() } else { format!("/spawn_displays {id}") };
                work.out.push(Command::Chat(cmd));
            }
        });
    });
    for (name, cmd, label) in [
        ("World assets", "/spawn_assets", "Restore"),
        ("Vehicle decals", "/apply_world_vehicles", "Reapply"),
    ] {
        if cmd_row(ui, name, cmd, label, Kind::Plain) {
            work.out.push(Command::Chat(cmd.into()));
        }
    }
    note(ui, "Chat commands for amc-backend (prod). Replies show in game chat; every line sent is in the Command log.");
}

#[cfg(feature = "admin")]
fn vehicles_ui(ui: &mut Ui, a: &mut Admin, work: &mut Work) {
    let (labels, label_note) = labels();
    let models: Vec<&String> = labels.iter().filter(|l| !NO_ASSET.contains(&l.as_str())).collect();

    heading(ui, "Spawn a model at my position");
    let picked = a.model.picked.and_then(|i| models.get(i)).map(|l| l.to_string());
    ui.horizontal(|ui| {
        let items: Vec<Item> = models.iter().map(|l| Item { label: l, hint: "", group: "" }).collect();
        let w = ui.available_width() - 88.0;
        combo(ui, "model", &mut a.model, &items, &format!("Search {} models", models.len()), w, work);
        if btn(ui, "Spawn", Kind::Go, picked.is_some(), 80.0) {
            if let Some(l) = &picked {
                work.out.push(Command::Chat(format!("/spawn {l}")));
            }
        }
    });
    match &picked {
        Some(l) => sends(ui, &format!("/spawn {l}")),
        None => sends(ui, "/spawn <model>"),
    }
    if let Some(n) = &label_note {
        note(ui, n);
    }
    note(ui, "Bongo gives the bus and Nimo the taxi: their labels are shared.");
    ui.separator();

    heading(ui, "Registered vehicle by id");
    let id: Option<u64> = a.vehicle_id.trim().parse().ok().filter(|n| *n > 0);
    ui.horizontal(|ui| {
        let w = ui.available_width() - 88.0;
        field(ui, &mut a.vehicle_id, "e.g. 4412", w)
            .on_hover_text("Database vehicle with its parts and paint, tagged spawned_vehicles");
        if btn(ui, "Spawn", Kind::Go, id.is_some(), 80.0) {
            if let Some(id) = id {
                work.out.push(Command::Chat(format!("/spawn {id}")));
            }
        }
    });
    ui.separator();

    heading(ui, "My saved vehicles");
    let alias = a.alias.trim().to_string();
    ui.horizontal(|ui| {
        let w = ui.available_width() - 190.0;
        field(ui, &mut a.alias, "Name", w)
            .on_hover_text("Stored in the backend under your character; case does not matter");
        if btn(ui, "Spawn", Kind::Go, !alias.is_empty(), 80.0) {
            work.out.push(Command::Chat(format!("/spawn_vehicle {alias}")));
        }
        if btn(ui, "Save mine", Kind::Plain, !alias.is_empty(), 94.0) {
            work.out.push(Command::Chat(format!("/save_vehicle {alias}")));
        }
    });
}

#[cfg(feature = "admin")]
fn players_ui(ui: &mut Ui, a: &mut Admin, state: &GameState, work: &mut Work, extra: f32) {
    if report::players_idle() {
        report::ensure_players(&state.api_url);
    }
    let (players, players_note) = report::players();
    let self_guid = state.self_guid.clone();
    let me = players.iter().find(|p| p.guid == self_guid).map(|p| p.name.clone());
    let kinds = ["parts", "mods"];
    // A user-resized Players panel gives both columns the extra height.
    let list_h = LIST_H + extra;
    let tab_h = TAB_H + extra;

    ui.horizontal_top(|ui| {
        // player list
        ui.vertical(|ui| {
            ui.set_width(180.0);
            ui.horizontal(|ui| {
                field(ui, &mut a.filter, "Filter players", 140.0);
                if icon_button(ui, "⟲", false).on_hover_text("Reload the player list").clicked() {
                    report::reset_players();
                }
            });
            if let Some(n) = &players_note {
                note(ui, n);
            }
            let needle = a.filter.to_lowercase();
            egui::ScrollArea::vertical().id_salt("players").max_height(list_h).show(ui, |ui| {
                ui.set_width(180.0);
                ui.spacing_mut().item_spacing.y = 2.0;
                let mut rows: Vec<(String, String)> = Vec::new();
                if !self_guid.is_empty() {
                    rows.push((self_guid.clone(), me.clone().unwrap_or_else(|| "me".into())));
                }
                rows.extend(
                    players
                        .iter()
                        .filter(|p| p.guid != self_guid && p.name.to_lowercase().contains(&needle))
                        .map(|p| (p.guid.clone(), p.name.clone())),
                );
                for (guid, name) in rows {
                    let chosen = a.sel.as_ref().is_some_and(|(g, _)| *g == guid);
                    let hint = if guid == self_guid { "me" } else { "" };
                    if list_row(ui, &name, hint, chosen, false).clicked() && !chosen {
                        report::fetch(&guid, &name, kinds[a.kind]);
                        a.sel = Some((guid, name));
                    }
                }
            });
        });

        ui.add_space(4.0);

        ui.vertical(|ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                if let Some(t) = seg(ui, &["Report", "Moderate"], a.tab, false) {
                    a.tab = t;
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let who = a.sel.as_ref().map(|(_, n)| n.as_str()).unwrap_or("No player picked");
                    note(ui, who);
                });
            });
            // One scroller per tab, never two nested: Report owns the scroll
            // inside its card (the title stays put above it), Moderate scrolls
            // as a block. Wrapping Report in this ScrollArea as well drew a
            // second handle 24 px to the right of its own.
            if a.tab == 0 {
                let top = ui.cursor().top();
                report_tab(ui, a, kinds, tab_h);
                // Hold the tab at the height Moderate's viewport is, which is
                // also the player list's cap. A panel
                // keeps the place it was given in its first frames, so one that
                // grows when a report lands is drawn over the panel below it.
                let used = ui.cursor().top() - top;
                if used < tab_h {
                    ui.add_space(tab_h - used);
                }
            } else {
                egui::ScrollArea::vertical()
                    .id_salt("player_tab")
                    .max_height(tab_h)
                    .min_scrolled_height(tab_h)
                    .show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        moderate_tab(ui, a, me.as_deref(), work);
                    });
            }
        });
    });
}

#[cfg(feature = "admin")]
fn report_tab(ui: &mut Ui, a: &mut Admin, kinds: [&str; 2], tab_h: f32) {
    // Summary | Parts | Mods | Power, one row. The document's first section is
    // the Summary whatever the mode is (amc/parts_report.py builds it before
    // the mode branch), so Summary needs no fetch; Parts and Mods are the two
    // backend modes and each swap refetches. Power plots the document's
    // `curve` (powercalc sweep, same as Discord /power setup show_curve),
    // which every document carries, so it needs no fetch either.
    if let Some(v) = seg(ui, &["Summary", "Parts", "Mods", "Power"], a.view, false) {
        a.view = v;
    }
    let want_kind = match a.view {
        0 | 3 => a.kind,
        v => v - 1,
    };
    if want_kind != a.kind {
        a.kind = want_kind;
        if let Some((guid, name)) = &a.sel {
            report::fetch(guid, name, kinds[a.kind]);
        }
    }
    egui::Frame::none()
        .fill(FIELD)
        .rounding(8.0)
        .inner_margin(Margin::symmetric(12.0, 10.0))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            // The card fills the tab region (tab_h minus the selector row and
            // its margins), so a one-line state is as tall as a full page.
            let card_min = (tab_h - 60.0).max(120.0);
            ui.set_min_height(card_min);
            let card_top = ui.cursor().top();
            ui.spacing_mut().item_spacing.y = 4.0;
            if a.sel.is_none() {
                note(ui, "Pick a player to see the same report /check_parts sends to chat.");
                return;
            }
            match report::current() {
                report::Report::Idle => note(ui, "No report yet."),
                report::Report::Loading(who) => {
                    ui.colored_label(AMBER, format!("Loading {who}..."));
                }
                report::Report::Failed(who, why) => {
                    ui.colored_label(Color32::from_rgb(255, 120, 120), format!("{who}: {why}"));
                    note(ui, "Offline player, or the report endpoint is not deployed.");
                }
                report::Report::Loaded(who, doc) => {
                    let title = if doc.title.is_empty() { who } else { doc.title };
                    ui.label(RichText::new(title).size(16.0).color(INK));
                    if !doc.subtitle.is_empty() {
                        note(ui, &doc.subtitle);
                    }
                    if a.view == 3 {
                        power_view(ui, doc.curve.as_ref(), card_top + card_min);
                    } else {
                        let secs = &doc.sections;
                        // Summary = section 0; the part views = the sections after
                        // it. A document with nothing but a summary still shows it.
                        let shown = if a.view == 0 {
                            &secs[..secs.len().min(1)]
                        } else if secs.len() > 1 {
                            &secs[1..]
                        } else {
                            &secs[..]
                        };
                        // The card's own scroller — the only one in this tab.
                        egui::ScrollArea::vertical()
                            .id_salt("report")
                            .max_height((card_min - 44.0).max(60.0))
                            .show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            for section in shown {
                                if !section.heading.is_empty() {
                                    ui.add_space(6.0);
                                    ui.label(RichText::new(section.heading.as_str()).color(ACCENT));
                                }
                                for line in &section.lines {
                                    ui.label(RichText::new(line.as_str()).monospace().color(INK));
                                }
                            }
                            if !doc.footer.is_empty() {
                                ui.add_space(6.0);
                                note(ui, &doc.footer);
                            }
                        });
                    }
                }
            }
        });
}

/// The Power view: the report document's torque/power sweep, drawn the way
/// the Discord `/power setup show_curve` chart does. The numbers come from the
/// backend's powercalc resolution — nothing is recomputed here. `bottom` is
/// the card's content bottom, so the plot is anchored to it instead of leaving
/// dead space under the axis.
#[cfg(feature = "admin")]
fn power_view(ui: &mut Ui, curve: Option<&report::Curve>, bottom: f32) {
    let Some(curve) = curve else {
        note(ui, "No power curve in this report — the backend did not send one.");
        return;
    };
    if !curve.available || curve.points.len() < 2 {
        note(
            ui,
            if curve.reason.is_empty() {
                "No power curve for this vehicle."
            } else {
                curve.reason.as_str()
            },
        );
        return;
    }
    let top = ui.cursor().top();
    let mut meta = curve.engine_part.clone();
    meta += &format!(
        " · intake {} · turbo {}",
        curve.intake_part.as_deref().unwrap_or("stock"),
        curve.turbo_part.as_deref().unwrap_or("none")
    );
    ui.label(RichText::new(meta).monospace().size(12.0).color(DIM));
    ui.add_space(16.0);
    let note_h = if curve.note.is_empty() { 0.0 } else { 20.0 };
    let used = ui.cursor().top() - top;
    let chart_h = (bottom - top - used - note_h).max(60.0);
    let w = ui.available_width();
    curve_chart(ui, curve, w, chart_h);
    if !curve.note.is_empty() {
        note(ui, &curve.note);
    }
}

/// One plot, both curves on a SHARED numeric y-axis (like the in-game dyno
/// screen: torque in Nm and power in hp plotted against the same scale), so
/// the taller curve sets the ceiling. Each curve peaks at its own annotation.
#[cfg(feature = "admin")]
fn curve_chart(ui: &mut Ui, curve: &report::Curve, width: f32, height: f32) {
    let torque_col = Color32::from_rgb(88, 101, 242);
    let power_col = Color32::from_rgb(240, 178, 50);
    let (rect, _) = ui.allocate_exact_size(vec2(width, height), Sense::hover());
    let painter = ui.painter_at(rect);
    let pts = &curve.points;
    let max_rpm = curve.max_rpm.max(1.0);
    let max_tq = pts.iter().map(|p| p.torque_nm).fold(0.0_f64, f64::max).max(1.0);
    let max_hp = pts.iter().map(|p| p.power_hp).fold(0.0_f64, f64::max).max(1.0);
    // Shared y ceiling for both series (Nm and hp share one numeric scale).
    let y_max = max_tq.max(max_hp);

    let axis_h = 16.0_f32;
    let top = rect.top() + 2.0;
    let bottom = rect.bottom() - axis_h;
    let panel_h = (bottom - top).max(24.0);
    let left = rect.left() + 44.0;
    let right = rect.right() - 8.0;
    let plot_w = (right - left).max(10.0);
    let font = FontId::proportional(10.0);

    for i in 0..=2 {
        let y = bottom - (i as f32 / 2.0) * panel_h;
        painter.line_segment(
            [pos2(left, y), pos2(right, y)],
            Stroke::new(1.0_f32, LINE),
        );
    }
    painter.text(
        pos2(left - 6.0, top),
        Align2::RIGHT_TOP,
        format!("{:.0}", y_max),
        font.clone(),
        DIM,
    );
    painter.text(
        pos2(left - 6.0, top + 12.0),
        Align2::RIGHT_TOP,
        "Nm / hp",
        font.clone(),
        DIM,
    );
    painter.text(
        pos2(left - 6.0, bottom),
        Align2::RIGHT_BOTTOM,
        "0",
        font.clone(),
        DIM,
    );

    let series = |values: &dyn Fn(&report::CurvePoint) -> f64, max_v: f64, color: Color32| {
        let path: Vec<Pos2> = pts
            .iter()
            .map(|p| {
                let fx = (p.rpm / max_rpm).clamp(0.0, 1.0) as f32;
                let fy = (values(p) / max_v).clamp(0.0, 1.0) as f32;
                pos2(left + fx * plot_w, bottom - fy * panel_h)
            })
            .collect();
        painter.add(egui::Shape::line(path, Stroke::new(1.6_f32, color)));
    };
    series(&|p| p.torque_nm, y_max, torque_col);
    series(&|p| p.power_hp, y_max, power_col);

    let place = |peak_v: f64, peak_rpm: f64, unit: &str, color: Color32| {
        let px = left + (peak_rpm / max_rpm).clamp(0.0, 1.0) as f32 * plot_w;
        let py = bottom - (peak_v / y_max).clamp(0.0, 1.0) as f32 * panel_h;
        let label = format!("{:.0} {} @ {:.0} rpm", peak_v, unit, peak_rpm);
        let text_w = ui
            .fonts(|f| f.layout_no_wrap(label.clone(), font.clone(), color).size().x);
        // Labels of peaks in the right half sit left of the dot so they do not
        // run off the plot; everything else sits to the right.
        let lx = if peak_rpm > max_rpm * 0.6 {
            (px - 6.0 - text_w).max(left)
        } else if px + 6.0 + text_w > right {
            (right - text_w).max(left)
        } else {
            px + 6.0
        };
        let ly = (py - 12.0).max(top + 10.0);
        (pos2(px, py), lx, ly, text_w, label, color)
    };
    let (t_dot, t_lx, t_ly, t_w, t_label, t_col) =
        place(curve.peak_torque_nm, curve.peak_torque_rpm, "Nm", torque_col);
    let (p_dot, p_lx, p_ly, p_w, p_label, p_col) =
        place(curve.peak_power_hp, curve.peak_power_rpm, "hp", power_col);
    // Both peaks near the top line up on the same row; drop the power label a
    // line when their boxes would overlap so neither text is unreadable.
    let mut p_ly = p_ly;
    if (p_ly - t_ly).abs() < 12.0 && p_lx < t_lx + t_w && p_lx + p_w > t_lx {
        p_ly = (p_ly + 14.0).min(bottom - 14.0);
    }
    for (dot, lx, ly, label, col) in [
        (t_dot, t_lx, t_ly, t_label, t_col),
        (p_dot, p_lx, p_ly, p_label, p_col),
    ] {
        painter.circle_filled(dot, 2.5, col);
        painter.text(pos2(lx, ly), Align2::LEFT_TOP, label, font.clone(), col);
    }

    let axis_y = bottom + 4.0;
    painter.text(
        pos2(left, axis_y),
        Align2::LEFT_TOP,
        "0",
        font.clone(),
        DIM,
    );
    painter.text(
        pos2(left + plot_w / 2.0, axis_y),
        Align2::CENTER_TOP,
        format!("{:.0}", max_rpm / 2.0),
        font.clone(),
        DIM,
    );
    painter.text(
        pos2(right, axis_y),
        Align2::RIGHT_TOP,
        format!("{:.0} rpm", max_rpm),
        font,
        DIM,
    );
}

#[cfg(feature = "admin")]
fn moderate_tab(ui: &mut Ui, a: &mut Admin, me: Option<&str>, work: &mut Work) {
    let who = a.sel.as_ref().map(|(_, n)| n.clone());
    let picked = who.is_some();
    let who = who.unwrap_or_default();
    // amc-backend reads every argument but the last as one word (\S+): a
    // name with a space breaks commands that take something after it.
    let spaced = who.contains(char::is_whitespace);
    let split_ok = picked && !spaced;
    if !picked {
        note(ui, "Pick a player on the left.");
    }
    if spaced {
        egui::Frame::none()
            .fill(Color32::from_rgba_unmultiplied(255, 181, 71, 30))
            .rounding(6.0)
            .inner_margin(Margin::symmetric(10.0, 8.0))
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.label(
                    RichText::new(
                        "This name has a space. Commands that take more after the name read only its first word, so those buttons are off.",
                    )
                    .size(13.0)
                    .color(AMBER),
                );
            });
    }
    let half = (ui.available_width() - 8.0) / 2.0;
    let mut lines: Vec<String> = Vec::new();
    let mut chat = |line: String| lines.push(line);

    heading(ui, "Teleport");
    ui.horizontal(|ui| {
        if btn(ui, "Go to them", Kind::Plain, split_ok, half) {
            chat(format!("/tpto {who}"));
        }
        let bring_ok = split_ok && me.is_some();
        if btn(ui, "Bring to me", Kind::Plain, bring_ok, half) {
            chat(format!("/tpto {who} {}", me.unwrap_or_default()));
        }
    });
    teleports::ensure_fetched();
    let (points, _) = teleports::current();
    let dest = a.dest.picked.and_then(|i| points.get(i)).cloned();
    ui.horizontal(|ui| {
        let items: Vec<Item> = points.iter().map(|l| Item { label: l, hint: "", group: "" }).collect();
        let w = ui.available_width() - 88.0;
        combo(ui, "dest", &mut a.dest, &items, "Send them to…", w, work);
        if btn(ui, "Send", Kind::Plain, split_ok && dest.is_some(), 80.0) {
            if let Some(d) = &dest {
                chat(format!("/tp {who} {d}"));
            }
        }
    });
    ui.separator();

    heading(ui, "Vehicle");
    ui.horizontal(|ui| {
        if btn(ui, "Force exit", Kind::Plain, picked, half) {
            chat(format!("/exit {who}"));
        }
        if btn(ui, "Check cargo", Kind::Plain, picked, half) {
            chat(format!("/cargo {who}"));
        }
    });
    ui.separator();

    heading(ui, "Chat");
    ui.horizontal(|ui| {
        let w = ui.available_width() - 184.0;
        field(ui, &mut a.mute_secs, "Seconds (blank: always)", w)
            .on_hover_text("Leave blank to mute until unmuted");
        if btn(ui, "Mute", Kind::Red, split_ok, 80.0) {
            match a.mute_secs.trim().parse::<u32>().ok().filter(|s| *s > 0) {
                Some(s) => chat(format!("/mute {who} {s}")),
                None => chat(format!("/mute {who}")),
            }
        }
        if btn(ui, "Unmute", Kind::Plain, picked, 88.0) {
            chat(format!("/unmute {who}"));
        }
    });
    ui.separator();

    heading(ui, "Police and locks");
    ui.horizontal(|ui| {
        if btn(ui, "Set wanted", Kind::Plain, picked, half) {
            chat(format!("/setwanted {who}"));
        }
        let lock = ui.scope(|ui| btn(ui, "No-teleport lock", Kind::Plain, picked, half));
        if lock.inner {
            chat(format!("/noteleport {who}"));
        }
        lock.response.on_hover_text("Invisible lock on teleports and respawns; press again to lift");
    });
    ui.separator();

    heading(ui, "Name and progression");
    let new_name = a.new_name.trim().to_string();
    ui.horizontal(|ui| {
        let w = ui.available_width() - 136.0;
        ui.add(
            egui::TextEdit::singleline(&mut a.new_name)
                .hint_text(RichText::new("New name (max 20)").color(DIM))
                .char_limit(20)
                .desired_width(w - 16.0)
                .margin(Margin::symmetric(8.0, 7.0)),
        );
        if btn(ui, "Force rename", Kind::Plain, split_ok && !new_name.is_empty(), 128.0) {
            chat(format!("/force_rename {who} {new_name}"));
        }
    });
    ui.horizontal(|ui| {
        if btn(ui, "Clear name lock", Kind::Plain, picked, half) {
            chat(format!("/clear_forced_name {who}"));
        }
        if btn(ui, "Re-arm exclusive", Kind::Plain, picked, half) {
            chat(format!("/exclusive_unbreak {who}"));
        }
    });
    work.out.extend(lines.into_iter().map(Command::Chat));
}

#[cfg(feature = "admin")]
fn log_ui(ui: &mut Ui, log: &[(String, String)], max_h: f32) {
    egui::ScrollArea::vertical().id_salt("log").max_height(max_h).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.spacing_mut().item_spacing.y = 4.0;
        if log.is_empty() {
            note(ui, "Every command sent from any panel lands here.");
        }
        for (time, line) in log.iter().rev() {
            ui.horizontal_wrapped(|ui| {
                ui.label(RichText::new(time).monospace().size(12.0).color(DIM));
                ui.label(RichText::new(line).monospace().color(INK));
            });
        }
    });
    ui.separator();
    note(ui, &format!("overlay build {} · replies show in game chat", env!("MT_OVERLAY_BUILD")));
}

/// Live in-game chat with the backend's translation, oldest first.
#[cfg(feature = "admin")]
fn chat_ui(ui: &mut Ui, max_h: f32) {
    chatfeed::ensure_started();
    if !chatfeed::connected() {
        note(ui, "Connecting to the live chat feed...");
    }
    let lines = chatfeed::lines();
    if lines.is_empty() {
        note(ui, "In-game public chat, translated by the backend, lands here.");
        return;
    }
    // Bounded like the Command log: the panel keeps one height however many
    // lines arrive, so it cannot grow off the screen under its column.
    // Reads top to bottom (oldest first) and sticks to the newest line, as
    // in-game chat does.
    egui::ScrollArea::vertical()
        .id_salt("chatlines")
        .max_height(max_h)
        .stick_to_bottom(true)
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            for l in lines.iter() {
                // One message block: timestamp/name/message row, then its
                // translation tight underneath; blocks are separated by the
                // scroll area's own spacing.
                ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing.y = 2.0;
                    // One wrapped line: time · name · message, styled per span.
                    // A LayoutJob keeps the row tight (a horizontal_wrapped
                    // container adds ~17 px under its row) and still wraps long
                    // messages at the panel width, as in-game chat does.
                    let mut job = egui::text::LayoutJob::default();
                    job.wrap.max_width = ui.available_width();
                    let time = l.timestamp.get(11..16).unwrap_or("");
                    if !time.is_empty() {
                        job.append(
                            time,
                            0.0,
                            egui::TextFormat {
                                font_id: egui::FontId::monospace(12.0),
                                color: DIM,
                                ..Default::default()
                            },
                        );
                        job.append(" ", 0.0, egui::TextFormat::default());
                    }
                    job.append(
                        &l.player_name,
                        0.0,
                        egui::TextFormat {
                            font_id: egui::FontId::proportional(14.0),
                            color: ACCENT,
                            ..Default::default()
                        },
                    );
                    job.append(" ", 0.0, egui::TextFormat::default());
                    job.append(
                        &l.message,
                        0.0,
                        egui::TextFormat {
                            font_id: egui::FontId::proportional(14.0),
                            color: INK,
                            ..Default::default()
                        },
                    );
                    ui.label(job);
                    if let Some(translation) = l.translated_text.as_deref() {
                        if !translation.trim().is_empty() {
                            ui.label(RichText::new(translation).size(13.0).color(DIM));
                        }
                    }
                });
            }
        });
}

// ---------------------------------------------------------------- shared panels

fn teleport_ui(ui: &mut Ui, tp: &mut TeleportForm, work: &mut Work, max_h: Option<f32>) {
    let (names, source_note) = teleports::current();
    field(ui, &mut tp.filter, &format!("Search {} locations", names.len()), f32::INFINITY);
    if let Some(n) = source_note {
        note(ui, &n);
    }
    let needle = tp.filter.to_lowercase();
    let half = (ui.available_width() - 8.0) / 2.0;
    egui::ScrollArea::vertical().id_salt("teleports").max_height(max_h.unwrap_or(300.0)).show(ui, |ui| {
        let list: Vec<&String> = names.iter().filter(|n| n.to_lowercase().contains(&needle)).collect();
        for pair in list.chunks(2) {
            ui.horizontal(|ui| {
                for name in pair {
                    if btn(ui, &capitalise(name), Kind::Plain, true, half) {
                        work.out.push(Command::Teleport((*name).clone()));
                    }
                }
            });
        }
    });
    #[cfg(feature = "admin")]
    if admin_on() {
        ui.separator();
        let xyz: Vec<Option<f64>> = tp.xyz.iter().map(|s| s.trim().parse().ok()).collect();
        ui.horizontal(|ui| {
            note(ui, "Coordinates");
            let w = (ui.available_width() - 60.0 - 3.0 * 8.0) / 3.0;
            for (i, axis) in ["X", "Y", "Z"].iter().enumerate() {
                field(ui, &mut tp.xyz[i], axis, w);
            }
            if btn(ui, "Go", Kind::Plain, xyz.iter().all(Option::is_some), 52.0) {
                let v: Vec<String> = xyz.iter().map(|v| format!("{:.0}", v.unwrap_or(0.0))).collect();
                work.out.push(Command::Chat(format!("/tp {}", v.join(" "))));
            }
        });
    }
}

fn emotes_ui(ui: &mut Ui, work: &mut Work) {
    for (label, cmd) in EMOTES {
        if btn(ui, label, Kind::Plain, true, f32::INFINITY) {
            work.out.push(Command::Emote((*cmd).into()));
        }
    }
}

fn capitalise(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().chain(c).collect(),
        None => String::new(),
    }
}

#[cfg(feature = "admin")]
fn thousands(v: f64) -> String {
    let n = v.round() as i64;
    let s = n.abs().to_string();
    let mut out = String::new();
    for (i, ch) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push(',');
        }
        out.push(ch);
    }
    if n < 0 {
        format!("-{out}")
    } else {
        out
    }
}
