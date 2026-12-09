//! The overlay's windows. Same controls as the UMG widgets they replace
//! (AdminPanel.lua, TeleportWidget.lua + EmoteWidget.lua), but immediate-mode:
//! no widget tree to build against the HUD, no label refresh, no click
//! polling. Every action becomes a bridge Command that Lua applies.
//!
//! Every window can be dragged by its title bar; positions are saved by
//! `layout` and restored next session.

use std::sync::atomic::{AtomicBool, Ordering};

use egui::{Align2, Color32, RichText};

use crate::bridge::{self, Command, GameState};
#[cfg(feature = "admin")]
use crate::catalog;
#[cfg(feature = "admin")]
use crate::report;
use crate::{layout, teleports};

const TITLE: Color32 = Color32::from_rgb(0, 204, 255);

const EMOTES: &[(&str, &str)] = &[
    ("Wave", "/Wave"),
    ("Wave Hands", "/WaveHands"),
    ("Chicken Dance", "/ChickenDance"),
    ("Horse Dance", "/HorseDance"),
    ("Pointing", "/Pointing"),
];

struct WindowDef {
    key: &'static str,
    flag: &'static AtomicBool,
}

#[cfg(feature = "admin")]
const ADMIN: WindowDef = WindowDef { key: "admin", flag: &crate::ADMIN_OPEN };
#[cfg(feature = "admin")]
const REPORT: WindowDef = WindowDef { key: "report", flag: &crate::REPORT_OPEN };
const TELEPORT: WindowDef = WindowDef { key: "teleport", flag: &crate::TELEPORT_OPEN };

fn window_id(def: &WindowDef) -> egui::Id {
    egui::Id::new(("mt_overlay", def.key))
}

#[derive(Default)]
pub struct Panels {
    teleport_filter: String,
    #[cfg(feature = "admin")]
    report_filter: String,
    /// (guid, name) picked in the report window; drives what Parts/Mods ask for.
    #[cfg(feature = "admin")]
    report_sel: Option<(String, String)>,
    #[cfg(feature = "admin")]
    form: AdminForm,
    /// Window keys being dragged; saved to the layout when the drag ends.
    dragging: std::collections::HashSet<&'static str>,
    /// Pivot each window was first placed with. egui stores the pivot's
    /// position, so the pivot must not change for the session or the window
    /// jumps (e.g. right-centre point reread as top-left after a save).
    pivots: std::collections::HashMap<&'static str, Align2>,
    /// Frames each window has been shown this session (capped).
    frames: std::collections::HashMap<&'static str, u8>,
}

/// Queue the command for Lua and apply it to our copy of the state at once,
/// so the panel does not show the old value until the next poll (~50 ms).
fn apply(cmd: Command) {
    #[cfg(feature = "admin")]
    if let Ok(mut s) = bridge::SHARED.lock() {
        let st = &mut s.state;
        match &cmd {
            #[cfg(feature = "admin")]
            Command::SetImpulseMode(v) => st.impulse_mode = v.clone(),
            #[cfg(feature = "admin")]
            Command::SetImpulseStrength(v) => st.impulse_strength = *v,
            #[cfg(feature = "admin")]
            Command::SetSpeedKmh(v) => st.speed_kmh = *v,
            #[cfg(feature = "admin")]
            Command::SetDirection(v) => st.direction = v.clone(),
            #[cfg(feature = "admin")]
            Command::SetOrigin(v) => st.origin = v.clone(),
            #[cfg(feature = "admin")]
            Command::SetRightClick(v) => st.right_click = v.clone(),
            #[cfg(feature = "admin")]
            Command::Trigger(_) => {}
            #[cfg(feature = "admin")]
            Command::Chat(_) => {}
            Command::Teleport(_) | Command::Emote(_) => {}
        }
    }
    #[cfg(not(feature = "admin"))]
    match &cmd {
        Command::Teleport(_) | Command::Emote(_) => {}
    }
    bridge::send(cmd);
}

/// Text arguments for the chat-driven server commands, plus the last line
/// sent so the operator can see what actually went out (chat replies are not
/// renderable here).
#[cfg(feature = "admin")]
#[derive(Default)]
pub struct AdminForm {
    vehicle: String,
    garage: String,
    dealership: String,
    dealership_filter: String,
    display: String,
    last: String,
}

/// One chat button. Disabled unless its argument is filled in, because the
/// handler would otherwise answer with a usage popup that this panel cannot
/// show.
#[cfg(feature = "admin")]
fn send_chat(ui: &mut egui::Ui, form: &mut AdminForm, enabled: bool, label: &str, cmd: String) {
    if ui.add_enabled(enabled, egui::Button::new(label)).clicked() {
        form.last = cmd.clone();
        apply(Command::Chat(cmd));
    }
}

/// A row of mutually exclusive options; the active one is highlighted.
#[cfg(feature = "admin")]
fn radio_row(ui: &mut egui::Ui, current: &str, options: &[&str], make: fn(String) -> Command) {
    ui.horizontal(|ui| {
        for opt in options {
            if ui.selectable_label(current == *opt, *opt).clicked() && current != *opt {
                apply(make(opt.to_string()));
            }
        }
    });
}

/// Show one movable window if its flag is set. The title-bar X clears the flag.
///
/// `default` is where it first appears, as (point, which corner of the
/// window sits on that point) — window sizes are unknown until the first
/// frame, so a right-hand window must be pinned by its right edge. A saved
/// position (top-left) wins over it.
fn movable_window(
    ctx: &egui::Context,
    panels: &mut Panels,
    def: &WindowDef,
    title: &str,
    default: (egui::Pos2, Align2),
    add_contents: impl FnOnce(&mut egui::Ui),
) {
    let mut open = def.flag.load(Ordering::Relaxed);
    if !open {
        return;
    }
    // default_pos only matters on the first frame; after that egui keeps the
    // position itself, and the pivot stays whatever it started as.
    let pivot = *panels.pivots.entry(def.key).or_insert_with(|| {
        if layout::get(def.key).is_some() { Align2::LEFT_TOP } else { default.1 }
    });
    let pos = match layout::get(def.key) {
        Some(saved) if pivot == Align2::LEFT_TOP => saved,
        _ => default.0,
    };
    // On its first frame egui does not know the window's size and keeps a
    // guessed default size on screen, which shifts a saved position. Clamp
    // to the screen only once the real size is known.
    let frames = panels.frames.entry(def.key).or_insert(0);
    *frames = frames.saturating_add(1).min(3);
    let shown = egui::Window::new(RichText::new(title).color(TITLE))
        .id(window_id(def))
        .default_pos(pos)
        .pivot(pivot)
        .constrain(*frames > 2)
        .open(&mut open)
        .resizable(false)
        .collapsible(false)
        .show(ctx, add_contents);
    if !open {
        crate::set_open(def.flag, title, false);
    }
    // Save only positions the user chose: when a drag of this window ends.
    if let Some(shown) = shown {
        if shown.response.dragged() {
            panels.dragging.insert(def.key);
        } else if panels.dragging.remove(def.key) {
            // The area rect, not shown.response.rect: the area's top-left is
            // what default_pos sets, so this restores to the same spot.
            if let Some(rect) = ctx.memory(|m| m.area_rect(window_id(def))) {
                layout::set(def.key, rect.min);
            }
        }
    }
}

impl Panels {
    pub fn show(&mut self, ctx: &egui::Context) {
        let (_state, connected): (GameState, bool) = match bridge::SHARED.lock() {
            Ok(s) => (s.state.clone(), s.connected),
            Err(_) => return,
        };
        let screen = ctx.screen_rect();

        // Defaults match the UMG widgets: admin on the right edge, vertically
        // centred; teleport centred horizontally, above the lower third.
        #[cfg(feature = "admin")]
        {
            let mut form = std::mem::take(&mut self.form);
            movable_window(
                ctx,
                self,
                &ADMIN,
                "Admin Tools",
                (egui::pos2(screen.max.x - 40.0, screen.center().y), Align2::RIGHT_CENTER),
                |ui| admin_contents(ui, &_state, connected, &mut form),
            );
            self.form = form;
        }

        let mut filter = std::mem::take(&mut self.teleport_filter);
        movable_window(
            ctx,
            self,
            &TELEPORT,
            "Teleport",
            (egui::pos2(screen.center().x, screen.max.y * 0.75), Align2::CENTER_BOTTOM),
            |ui| teleport_contents(ui, &mut filter, connected),
        );
        self.teleport_filter = filter;

        #[cfg(feature = "admin")]
        {
            let mut filter = std::mem::take(&mut self.report_filter);
            let mut sel = std::mem::take(&mut self.report_sel);
            movable_window(
                ctx,
                self,
                &REPORT,
                "Parts report",
                (
                    egui::pos2(screen.center().x, screen.center().y),
                    Align2::CENTER_CENTER,
                ),
                |ui| report_contents(ui, &mut filter, &mut sel, &_state, connected),
            );
            self.report_filter = filter;
            self.report_sel = sel;
        }
    }

    /// Rects (in points) of the windows currently open, for input hit-testing.
    pub fn open_rects(&self, ctx: &egui::Context) -> Vec<egui::Rect> {
        #[cfg(feature = "admin")]
        let defs = [ADMIN, TELEPORT, REPORT];
        #[cfg(not(feature = "admin"))]
        let defs = [TELEPORT];
        defs.iter()
            .filter(|d| d.flag.load(Ordering::Relaxed))
            .filter_map(|d| ctx.memory(|m| m.area_rect(window_id(d))))
            .collect()
    }
}

#[cfg(feature = "admin")]
fn admin_contents(
    ui: &mut egui::Ui,
    state: &GameState,
    connected: bool,
    form: &mut AdminForm,
) {
    ui.set_width(300.0);
    if !connected {
        ui.colored_label(Color32::YELLOW, "Waiting for the Lua mod...");
        return;
    }

    match state.aimed_mass_kg {
        Some(kg) if kg > 0.0 => ui.label(format!("aimed: {kg:.0} kg")),
        _ => ui.weak("aimed: nothing with mass"),
    };
    ui.separator();

    ui.label("Impulse");
    ui.horizontal(|ui| {
        if state.impulse_mode == "speed" {
            if ui.button(" - ").clicked() {
                apply(Command::SetSpeedKmh(state.speed_kmh - 5.0));
            }
            let mut v = state.speed_kmh;
            if ui.add(egui::DragValue::new(&mut v).speed(0.5).suffix(" km/h")).changed() {
                apply(Command::SetSpeedKmh(v));
            }
            if ui.button(" + ").clicked() {
                apply(Command::SetSpeedKmh(state.speed_kmh + 5.0));
            }
        } else {
            if ui.button(" - ").clicked() {
                apply(Command::SetImpulseStrength(state.impulse_strength * 0.5));
            }
            let mut v = state.impulse_strength;
            if ui.add(egui::DragValue::new(&mut v).speed(1000.0).suffix(" raw")).changed() {
                apply(Command::SetImpulseStrength(v));
            }
            if ui.button(" + ").clicked() {
                apply(Command::SetImpulseStrength(state.impulse_strength * 2.0));
            }
        }
    });

    egui::Grid::new("impulse_opts").num_columns(2).show(ui, |ui| {
        ui.label("Mode");
        radio_row(ui, &state.impulse_mode, &["raw", "speed"], Command::SetImpulseMode);
        ui.end_row();
        ui.label("Direction");
        radio_row(ui, &state.direction, &["angled", "ray", "up"], Command::SetDirection);
        ui.end_row();
        ui.label("Origin");
        radio_row(ui, &state.origin, &["impact", "com"], Command::SetOrigin);
        ui.end_row();
    });
    ui.separator();

    ui.label("Right click does:");
    radio_row(ui, &state.right_click, &["despawn", "trunk", "engine"], Command::SetRightClick);
    ui.separator();

    ui.label("Aimed actor");
    ui.horizontal(|ui| {
        for (label, action) in [
            ("Impulse", "impulse"),
            ("Despawn", "despawn"),
            ("Door", "door"),
            ("Engine", "engine"),
        ] {
            if ui.button(label).clicked() {
                apply(Command::Trigger(action.into()));
            }
        }
    });
    // RaceCam is admin-only and optional: no module in the Lua build (or an
    // older Lua that never sends the field) means no section at all.
    if let Some(rc) = &state.racecam {
        ui.separator();
        ui.label(RichText::new("RaceCam Broadcast").strong());
        ui.horizontal(|ui| {
            let (text, colour) = if rc.armed {
                ("ARMED", Color32::from_rgb(80, 210, 120))
            } else {
                ("STANDBY", Color32::from_gray(150))
            };
            ui.label(RichText::new(text).color(colour).strong());
            ui.weak(format!("plan {}", rc.plan_id));
        });
        if let Some(event) = &rc.current_event {
            ui.weak(format!("event: {event}"));
        }
        // Highlight the load action when a live event is available, but keep
        // it clickable otherwise: the panel has other track sources too.
        let load = egui::Button::new("Load Current Event & Open Panel");
        let load = if rc.current_event.is_some() {
            load.fill(Color32::from_rgb(24, 92, 72))
        } else {
            load
        };
        if ui.add(load).clicked() {
            apply(Command::Trigger("racecam_load_event".into()));
        }
        ui.horizontal(|ui| {
            if ui.button("Open Panel").clicked() {
                apply(Command::Trigger("racecam_open".into()));
            }
            let stop = egui::Button::new("Panic Stop").fill(Color32::from_rgb(150, 45, 45));
            if ui.add_enabled(rc.armed, stop).clicked() {
                apply(Command::Trigger("racecam_stop".into()));
            }
        });
        ui.weak(format!("panel 127.0.0.1:{}", rc.port));
    }
    ui.separator();

    // Chat-driven backend admin commands. The reply lands in game chat: this
    // panel cannot render it, so every button names the exact line it sends
    // and the last one is echoed below.
    ui.label("Vehicles");
    ui.horizontal(|ui| {
        ui.add(
            egui::TextEdit::singleline(&mut form.vehicle)
                .hint_text("alias")
                .desired_width(80.0),
        );
        let alias = form.vehicle.trim().to_string();
        let ready = !alias.is_empty();
        send_chat(ui, form, ready, "Save current", format!("/save_vehicle {alias}"));
        send_chat(ui, form, ready, "Spawn", format!("/spawn_vehicle {alias}"));
    });
    ui.weak("alias from /save_vehicle; Spawn uses the registered DB vehicle.");
    ui.separator();

    ui.label("Garages");
    ui.horizontal(|ui| {
        ui.add(
            egui::TextEdit::singleline(&mut form.garage)
                .hint_text("note")
                .desired_width(80.0),
        );
        // The handler requires a name; it is only a note, so blank is fine.
        let note = if form.garage.trim().is_empty() {
            "overlay".to_string()
        } else {
            form.garage.trim().to_string()
        };
        send_chat(ui, form, true, "Spawn here", format!("/spawn_garage {note}"));
        send_chat(ui, form, true, "Remove nearby", "/remove_garage".to_string());
    });
    ui.horizontal(|ui| {
        send_chat(ui, form, true, "Respawn flagged", "/spawn_garages".to_string());
        send_chat(ui, form, true, "Spawn assets", "/spawn_assets".to_string());
    });
    ui.weak("Spawn here builds one garage at your feet; flagged = spawn_on_restart rows only.");
    ui.separator();

    // /spawn_dealership resolves through VehicleKeyByLabel, so the panel must
    // offer exactly VehicleKey labels — a scrollable list from the public
    // catalog, never a free-text box the operator can get wrong.
    ui.label("Dealerships");
    if catalog::idle() {
        catalog::ensure_fetched();
    }
    let (labels, note) = catalog::current();
    ui.horizontal(|ui| {
        ui.add(
            egui::TextEdit::singleline(&mut form.dealership_filter)
                .hint_text("filter vehicles")
                .desired_width(150.0),
        );
        if ui.button("Reload").clicked() {
            catalog::reset();
        }
    });
    if let Some(note) = note {
        ui.weak(note);
    }
    let needle = form.dealership_filter.to_lowercase();
    let mut pick: Option<String> = None;
    egui::ScrollArea::vertical()
        .max_height(140.0)
        .show(ui, |ui| {
            for label in labels.iter().filter(|l| l.to_lowercase().contains(&needle)) {
                if ui
                    .selectable_label(form.dealership == *label, label.as_str())
                    .clicked()
                {
                    pick = Some(label.clone());
                }
            }
        });
    if let Some(label) = pick {
        form.dealership = label;
    }
    ui.horizontal(|ui| {
        let ready = !form.dealership.is_empty();
        let label = form.dealership.clone();
        send_chat(
            ui,
            form,
            ready,
            "Spawn here",
            format!("/spawn_dealership {label}"),
        );
        send_chat(ui, form, true, "Respawn flagged", "/spawn_dealerships".to_string());
    });
    ui.weak("Pick a label above; Spawn builds one dealership pad at your feet.");
    ui.separator();

    ui.label("Displays");
    ui.horizontal(|ui| {
        ui.add(
            egui::TextEdit::singleline(&mut form.display)
                .hint_text("id (blank = all)")
                .desired_width(80.0),
        );
        let id = form.display.trim().to_string();
        let cmd = if id.is_empty() {
            "/spawn_displays".to_string()
        } else {
            format!("/spawn_displays {id}")
        };
        send_chat(ui, form, true, "Spawn", cmd);
    });
    ui.weak("Flagged display vehicles only; decals: reapply below.");
    ui.horizontal(|ui| {
        send_chat(
            ui,
            form,
            true,
            "Reapply decals",
            "/apply_world_vehicles".to_string(),
        );
    });
    ui.weak("Needs chat forwarded to amc-backend (prod).");
    if !form.last.is_empty() {
        ui.weak(format!("sent: {}", form.last));
    }
    ui.separator();

    ui.label("Reports");
    if ui.button("Parts / mods report").clicked() {
        crate::set_open(&crate::REPORT_OPEN, "parts report", true);
    }
    ui.separator();
    ui.weak(format!("overlay build {}", env!("MT_OVERLAY_BUILD")));
    ui.weak("Ctrl+Shift+F10 or Esc to close");
}

fn teleport_contents(ui: &mut egui::Ui, filter: &mut String, connected: bool) {
    if !connected {
        ui.colored_label(Color32::YELLOW, "Waiting for the Lua mod...");
        return;
    }
    let (names, note) = teleports::current();

    ui.horizontal_top(|ui| {
        ui.vertical(|ui| {
            ui.set_width(220.0);
            ui.add(
                egui::TextEdit::singleline(filter)
                    .hint_text("Search")
                    .desired_width(f32::INFINITY),
            );
            if let Some(note) = note {
                ui.weak(note);
            }
            let needle = filter.to_lowercase();
            egui::ScrollArea::vertical().max_height(320.0).show(ui, |ui| {
                for name in names.iter().filter(|n| n.to_lowercase().contains(&needle)) {
                    let button = egui::Button::new(name.as_str());
                    if ui.add_sized([ui.available_width(), 22.0], button).clicked() {
                        apply(Command::Teleport(name.clone()));
                    }
                }
            });
        });

        // Not ui.separator(): in a horizontal layout it takes all the
        // available height and stretches the window to the screen.
        ui.add_space(12.0);

        ui.vertical(|ui| {
            ui.set_width(120.0);
            ui.label("Emotes");
            for (label, cmd) in EMOTES {
                let button = egui::Button::new(*label);
                if ui.add_sized([ui.available_width(), 22.0], button).clicked() {
                    apply(Command::Emote((*cmd).into()));
                }
            }
        });
    });
    ui.separator();
    ui.weak("Tab or Esc to close");
}

/// The `/check_parts` + `/check_mods` answer as a readable window.
///
/// Nothing here talks to the game: the player list comes from the instance's
/// own mod API and the report from the backend, both fetched by `report`.
#[cfg(feature = "admin")]
fn report_contents(
    ui: &mut egui::Ui,
    filter: &mut String,
    sel: &mut Option<(String, String)>,
    state: &GameState,
    connected: bool,
) {
    if !connected {
        ui.colored_label(Color32::YELLOW, "Waiting for the Lua mod...");
        return;
    }
    if report::players_idle() {
        report::ensure_players(&state.api_url);
    }
    let (players, note) = report::players();
    let self_guid = state.self_guid.clone();

    ui.horizontal_top(|ui| {
        ui.vertical(|ui| {
            ui.set_width(210.0);
            ui.horizontal(|ui| {
                ui.add(
                    egui::TextEdit::singleline(filter)
                        .hint_text("Filter players")
                        .desired_width(140.0),
                );
                if ui.button("Refresh").clicked() {
                    report::reset_players();
                }
            });
            if let Some(note) = note {
                ui.weak(note);
            }
            let needle = filter.to_lowercase();
            egui::ScrollArea::vertical().max_height(360.0).show(ui, |ui| {
                let mut row = |ui: &mut egui::Ui, name: &str, guid: &str| {
                    let chosen = sel.as_ref().is_some_and(|(g, _)| g == guid);
                    let widget = egui::SelectableLabel::new(chosen, name);
                    if ui.add_sized([ui.available_width(), 22.0], widget).clicked() {
                        *sel = Some((guid.to_string(), name.to_string()));
                    }
                };
                if !self_guid.is_empty() {
                    let me = players
                        .iter()
                        .find(|p| p.guid == self_guid)
                        .map(|p| p.name.clone())
                        .unwrap_or_else(|| "me".into());
                    row(ui, &format!("{me} (me)"), &self_guid);
                }
                for p in players
                    .iter()
                    .filter(|p| p.guid != self_guid && p.name.to_lowercase().contains(&needle))
                {
                    row(ui, &p.name, &p.guid);
                }
            });
        });

        // Not ui.separator(): in a horizontal layout it takes all the
        // available height and stretches the window to the screen.
        ui.add_space(12.0);

        ui.vertical(|ui| {
            ui.set_width(440.0);
            let picked = sel.clone();
            ui.horizontal(|ui| {
                let enabled = picked.is_some();
                if ui.add_enabled(enabled, egui::Button::new("Parts")).clicked() {
                    if let Some((guid, name)) = &picked {
                        report::fetch(guid, name, "parts");
                    }
                }
                if ui.add_enabled(enabled, egui::Button::new("Mods")).clicked() {
                    if let Some((guid, name)) = &picked {
                        report::fetch(guid, name, "mods");
                    }
                }
            });
            if picked.is_none() {
                ui.weak("Pick a player on the left.");
            }
            ui.separator();

            match report::current() {
                report::Report::Idle => {
                    ui.weak("No report yet.");
                }
                report::Report::Loading(who) => {
                    ui.colored_label(Color32::YELLOW, format!("Loading {who}..."));
                }
                report::Report::Failed(who, why) => {
                    ui.colored_label(Color32::from_rgb(255, 120, 120), format!("{who}: {why}"));
                    ui.weak("Offline player, or the report endpoint is not deployed.");
                }
                report::Report::Loaded(who, doc) => {
                    let title = if doc.title.is_empty() { who } else { doc.title };
                    ui.label(RichText::new(title).strong());
                    if !doc.subtitle.is_empty() {
                        ui.weak(doc.subtitle.as_str());
                    }
                    egui::ScrollArea::vertical().max_height(330.0).show(ui, |ui| {
                        for section in &doc.sections {
                            if !section.heading.is_empty() {
                                ui.add_space(6.0);
                                ui.label(RichText::new(section.heading.as_str()).color(TITLE));
                            }
                            for line in &section.lines {
                                ui.monospace(line.as_str());
                            }
                        }
                        if !doc.footer.is_empty() {
                            ui.add_space(6.0);
                            ui.weak(doc.footer.as_str());
                        }
                    });
                }
            }
        });
    });
}
