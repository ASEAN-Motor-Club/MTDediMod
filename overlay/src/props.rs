//! Static props panel: one panel, two tabs.
//!
//! * **Spawn**: the `/spawn_object` menu. Search and filter amc-backend's
//!   object aliases, look at the picked one in a 3D preview (drag to turn
//!   it), then spawn it at the crosshair or at your feet.
//! * **Edit at crosshair**: move, rotate or scale the prop under the
//!   crosshair, duplicate it or delete it.
//!
//! This file is only the panel's body, like the other `*_ui` functions in
//! `ui.rs`: the panel system draws the frame, title bar, pin and close. The
//! body is `BODY_WIDTH` wide (panel width 776).
//!
//! The 3D preview is drawn with egui's painter: each object is a few boxes,
//! projected in perspective, back faces culled, sorted far to near and shaded
//! by one light. It needs no GPU 3D and no render target. The block models
//! below are rough stand-ins, not the game's meshes.
//!
//! Every action is one chat line for amc-backend, pushed to `out`; the host
//! sends each as `Command::Chat`. Coordinates are game world coordinates in
//! Unreal units (cm).
//!
//! ```text
//! /spawn_object <obj> <x> <y> <z>             at the crosshair hit point,
//!                                             or where you stand
//! /transform_object <id> pos <x> <y> <z>      move to
//! /transform_object <id> rot <yaw> <pitch> <roll>   degrees
//! /transform_object <id> scale <len> <wid> <hgt>    factors
//! /delete_object <id>
//! ```
//!
//! Each `/transform_object` carries the whole new value, so a lost line cannot
//! leave an object half-moved. The panel shows positions in metres. How the
//! game learns an object's id is still open (see HANDOFF.md).

use egui::{vec2, Align2, Color32, FontId, Margin, Pos2, Rect, RichText, Sense, Shape, Stroke, Ui};

pub const BODY_WIDTH: f32 = 748.0;
/// The two columns under the tabs, and the gap between them.
const LEFT_COL: f32 = 372.0;
const COL_GAP: f32 = 16.0;

// Same colours as ui.rs.
const ACCENT: Color32 = Color32::from_rgb(0, 204, 255);
const INK: Color32 = Color32::from_rgb(230, 237, 243);
const DIM: Color32 = Color32::from_rgb(147, 161, 177);
const LINE: Color32 = Color32::from_rgb(42, 54, 70);
/// Edge of an unticked checkbox: a little lighter than LINE, so the box reads.
const EDGE_BOX: Color32 = Color32::from_rgb(74, 90, 110);
const FIELD: Color32 = Color32::from_rgb(12, 18, 26);
const CHIP: Color32 = Color32::from_rgb(34, 48, 66);
const CHIP_H: Color32 = Color32::from_rgb(44, 62, 85);
const SEL: Color32 = Color32::from_rgb(14, 92, 122);
const GO: Color32 = Color32::from_rgb(14, 92, 122);
const GO_H: Color32 = Color32::from_rgb(19, 112, 151);
const RED: Color32 = Color32::from_rgb(122, 37, 34);
const RED_H: Color32 = Color32::from_rgb(154, 47, 43);
const ON_ACCENT: Color32 = Color32::from_rgb(4, 18, 26);
const TRACK: Color32 = Color32::from_rgb(15, 22, 32);
const GROUND: Color32 = Color32::from_rgb(15, 24, 34);
/// Axis colours: X, Y (sideways, drawn along the model's z) and height.
const AXIS: [Color32; 3] = [
    Color32::from_rgb(255, 107, 107),
    Color32::from_rgb(90, 162, 255),
    Color32::from_rgb(74, 222, 128),
];

// ---------------------------------------------------------------- props

/// One box of a block model, in centimetres: centre x, centre height,
/// centre z, then length (x), height, width (z), then colour.
type Part = (f32, f32, f32, f32, f32, f32, u32);

/// One `/spawn_object` alias with a block model to preview it by.
pub struct PropDef {
    /// The alias `/spawn_object` takes (amc-backend spawnable_objects.py).
    pub alias: &'static str,
    pub name: &'static str,
    pub category: &'static str,
    parts: &'static [Part],
}

const CATEGORIES: [&str; 6] = [
    "All",
    "Garage equipment",
    "Car parts & fluids",
    "Garage structure",
    "Shelving",
    "Interactive",
];

const RED_PAINT: u32 = 0xc0392b;
const STEEL: u32 = 0x8c939b;
const DARK: u32 = 0x3a3f45;
const RUBBER: u32 = 0x202326;
const WOOD: u32 = 0x9b7b52;

/// The 40 aliases of amc-backend's `/spawn_object` (`spawnable_objects.py`),
/// in the same order and groups its own listing uses. The aliases are the
/// backend's, not a copy: a panel that offers an alias the registry does not
/// know replies "Unknown Alias" and spawns nothing.
/// The models are rough block stand-ins, not the game's meshes.
pub const PROPS: &[PropDef] = &[
    PropDef {
        alias: "engine_crane",
        name: "Engine crane (engine hoist)",
        category: "Garage equipment",
        parts: &[
            (0.0, 4.0, 0.0, 110.0, 8.0, 70.0, RED_PAINT),
            (-45.0, 70.0, 0.0, 10.0, 130.0, 10.0, RED_PAINT),
            (0.0, 135.0, 0.0, 100.0, 10.0, 10.0, RED_PAINT),
            (45.0, 115.0, 0.0, 4.0, 30.0, 4.0, DARK),
        ],
    },
    PropDef {
        alias: "engine_stand",
        name: "Engine stand",
        category: "Garage equipment",
        parts: &[
            (0.0, 4.0, 0.0, 70.0, 8.0, 60.0, RED_PAINT),
            (0.0, 45.0, 0.0, 8.0, 80.0, 8.0, RED_PAINT),
            (18.0, 85.0, 0.0, 40.0, 32.0, 32.0, 0x7f8c8d),
        ],
    },
    PropDef {
        alias: "mechanic_lift",
        name: "Mechanic vehicle lift",
        category: "Garage equipment",
        parts: &[
            (-140.0, 100.0, 0.0, 22.0, 200.0, 22.0, 0x2f6fd6),
            (140.0, 100.0, 0.0, 22.0, 200.0, 22.0, 0x2f6fd6),
            (-80.0, 40.0, 0.0, 100.0, 8.0, 30.0, 0x9aa4ad),
            (80.0, 40.0, 0.0, 100.0, 8.0, 30.0, 0x9aa4ad),
            (0.0, 205.0, 0.0, 302.0, 10.0, 16.0, 0x2f6fd6),
        ],
    },
    PropDef {
        alias: "car_jack",
        name: "Car jack",
        category: "Garage equipment",
        parts: &[
            (0.0, 14.0, 0.0, 90.0, 16.0, 34.0, RED_PAINT),
            (0.0, 30.0, 0.0, 40.0, 18.0, 26.0, RED_PAINT),
            (0.0, 44.0, 0.0, 8.0, 14.0, 8.0, DARK),
            (30.0, 8.0, 12.0, 20.0, 10.0, 8.0, DARK),
            (30.0, 8.0, -12.0, 20.0, 10.0, 8.0, DARK),
            (-30.0, 8.0, 12.0, 20.0, 10.0, 8.0, DARK),
            (-30.0, 8.0, -12.0, 20.0, 10.0, 8.0, DARK),
        ],
    },
    PropDef {
        alias: "car_ramp",
        name: "Car ramp",
        category: "Garage equipment",
        parts: &[
            (-80.0, 7.5, 0.0, 80.0, 15.0, 200.0, STEEL),
            (0.0, 15.0, 0.0, 80.0, 30.0, 200.0, STEEL),
            (80.0, 22.5, 0.0, 80.0, 45.0, 200.0, STEEL),
        ],
    },
    PropDef {
        alias: "creeper",
        name: "Mechanic creeper board",
        category: "Garage equipment",
        parts: &[
            (0.0, 6.0, 0.0, 110.0, 4.0, 50.0, RED_PAINT),
            (0.0, 14.0, 26.0, 30.0, 16.0, 8.0, DARK),
            (-40.0, 12.0, 0.0, 20.0, 10.0, 44.0, RUBBER),
            (40.0, 12.0, 0.0, 20.0, 10.0, 44.0, RUBBER),
        ],
    },
    PropDef {
        alias: "workbench",
        name: "Workbench with drawers",
        category: "Garage equipment",
        parts: &[
            (0.0, 90.0, 0.0, 180.0, 6.0, 70.0, WOOD),
            (0.0, 20.0, 0.0, 170.0, 4.0, 60.0, 0x7a6040),
            (-84.0, 44.0, -30.0, 6.0, 86.0, 6.0, DARK),
            (84.0, 44.0, -30.0, 6.0, 86.0, 6.0, DARK),
            (-84.0, 44.0, 30.0, 6.0, 86.0, 6.0, DARK),
            (84.0, 44.0, 30.0, 6.0, 86.0, 6.0, DARK),
            (-50.0, 45.0, 0.0, 70.0, 60.0, 60.0, 0x8a939b),
        ],
    },
    PropDef {
        alias: "workbench_small",
        name: "Small workbench",
        category: "Garage equipment",
        parts: &[
            (0.0, 88.0, 0.0, 120.0, 6.0, 60.0, WOOD),
            (-52.0, 44.0, -24.0, 6.0, 84.0, 6.0, DARK),
            (52.0, 44.0, -24.0, 6.0, 84.0, 6.0, DARK),
            (-52.0, 44.0, 24.0, 6.0, 84.0, 6.0, DARK),
            (52.0, 44.0, 24.0, 6.0, 84.0, 6.0, DARK),
            (0.0, 20.0, 0.0, 110.0, 4.0, 54.0, 0x7a6040),
        ],
    },
    PropDef {
        alias: "work_table",
        name: "Work table with vice",
        category: "Garage equipment",
        parts: &[
            (0.0, 86.0, 0.0, 150.0, 6.0, 75.0, WOOD),
            (-66.0, 42.0, -30.0, 6.0, 84.0, 6.0, DARK),
            (66.0, 42.0, -30.0, 6.0, 84.0, 6.0, DARK),
            (-66.0, 42.0, 30.0, 6.0, 84.0, 6.0, DARK),
            (66.0, 42.0, 30.0, 6.0, 84.0, 6.0, DARK),
            (56.0, 96.0, 0.0, 22.0, 14.0, 20.0, 0x3f4750),
            (56.0, 112.0, 0.0, 6.0, 20.0, 6.0, STEEL),
        ],
    },
    PropDef {
        alias: "tool_cabinet",
        name: "Tool cabinet",
        category: "Garage equipment",
        parts: &[
            (0.0, 55.0, 0.0, 80.0, 110.0, 50.0, RED_PAINT),
            (0.0, 95.0, 26.0, 74.0, 3.0, 1.0, 0x7d1f17),
            (0.0, 70.0, 26.0, 74.0, 3.0, 1.0, 0x7d1f17),
            (0.0, 45.0, 26.0, 74.0, 3.0, 1.0, 0x7d1f17),
        ],
    },
    PropDef {
        alias: "tool_wall",
        name: "Tool wall panel",
        category: "Garage equipment",
        parts: &[
            (0.0, 60.0, 0.0, 160.0, 120.0, 6.0, 0x4a5058),
            (0.0, 90.0, 4.0, 150.0, 4.0, 3.0, STEEL),
            (0.0, 60.0, 4.0, 150.0, 4.0, 3.0, STEEL),
            (0.0, 30.0, 4.0, 150.0, 4.0, 3.0, STEEL),
            (-40.0, 60.0, 5.0, 16.0, 40.0, 4.0, RED_PAINT),
            (30.0, 90.0, 5.0, 16.0, 40.0, 4.0, RED_PAINT),
        ],
    },
    PropDef {
        alias: "tool_box",
        name: "Toolbox",
        category: "Garage equipment",
        parts: &[
            (0.0, 12.0, 0.0, 50.0, 24.0, 22.0, RED_PAINT),
            (0.0, 27.0, 0.0, 30.0, 4.0, 4.0, DARK),
        ],
    },
    PropDef {
        alias: "lift_tool",
        name: "Lift tool",
        category: "Garage equipment",
        parts: &[
            (0.0, 9.0, 0.0, 80.0, 14.0, 30.0, RED_PAINT),
            (-36.0, 18.0, 0.0, 14.0, 6.0, 20.0, DARK),
            (70.0, 30.0, 0.0, 70.0, 4.0, 4.0, STEEL),
        ],
    },
    PropDef {
        alias: "tyre_rack",
        name: "Tyre rack (empty)",
        category: "Garage equipment",
        parts: &[
            (-78.0, 60.0, 0.0, 4.0, 120.0, 40.0, STEEL),
            (78.0, 60.0, 0.0, 4.0, 120.0, 40.0, STEEL),
            (0.0, 10.0, 0.0, 160.0, 4.0, 40.0, STEEL),
            (0.0, 70.0, 0.0, 160.0, 4.0, 40.0, STEEL),
            (0.0, 120.0, 0.0, 160.0, 4.0, 4.0, STEEL),
        ],
    },
    PropDef {
        alias: "tyre_rack_full",
        name: "Tyre rack with tyres",
        category: "Garage equipment",
        parts: &[
            (-78.0, 60.0, 0.0, 4.0, 120.0, 40.0, STEEL),
            (78.0, 60.0, 0.0, 4.0, 120.0, 40.0, STEEL),
            (0.0, 10.0, 0.0, 160.0, 4.0, 40.0, STEEL),
            (0.0, 70.0, 0.0, 160.0, 4.0, 40.0, STEEL),
            (-45.0, 40.0, 0.0, 22.0, 56.0, 56.0, RUBBER),
            (0.0, 40.0, 0.0, 22.0, 56.0, 56.0, RUBBER),
            (45.0, 40.0, 0.0, 22.0, 56.0, 56.0, RUBBER),
            (-20.0, 100.0, 0.0, 22.0, 56.0, 56.0, RUBBER),
            (25.0, 100.0, 0.0, 22.0, 56.0, 56.0, RUBBER),
        ],
    },
    PropDef {
        alias: "tyre_stack",
        name: "Tyre stack",
        category: "Garage equipment",
        parts: &[
            (0.0, 10.0, 0.0, 70.0, 20.0, 70.0, RUBBER),
            (0.0, 31.0, 0.0, 70.0, 20.0, 70.0, 0x2b2f33),
            (0.0, 52.0, 0.0, 70.0, 20.0, 70.0, RUBBER),
            (0.0, 62.5, 0.0, 34.0, 1.0, 34.0, 0x0c0d0e),
        ],
    },
    PropDef {
        alias: "tyre_single",
        name: "Single tyre",
        category: "Garage equipment",
        parts: &[
            (0.0, 12.0, 0.0, 66.0, 24.0, 66.0, RUBBER),
            (0.0, 12.0, 0.0, 28.0, 26.0, 28.0, 0x8a8f94),
        ],
    },
    PropDef {
        alias: "parts_washer",
        name: "Parts washer",
        category: "Garage equipment",
        parts: &[
            (0.0, 40.0, 0.0, 100.0, 80.0, 60.0, 0x2f6fd6),
            (0.0, 84.0, 0.0, 104.0, 10.0, 64.0, 0x286db5),
            (0.0, 60.0, 32.0, 60.0, 6.0, 2.0, STEEL),
        ],
    },
    PropDef {
        alias: "air_compressor",
        name: "Air compressor tank",
        category: "Garage equipment",
        parts: &[
            (0.0, 25.0, 0.0, 90.0, 40.0, 40.0, RED_PAINT),
            (-12.0, 56.0, 0.0, 40.0, 22.0, 30.0, DARK),
            (30.0, 52.0, 0.0, 14.0, 14.0, 14.0, STEEL),
        ],
    },
    PropDef {
        alias: "car_battery",
        name: "Car battery",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 12.0, 0.0, 30.0, 24.0, 18.0, 0x1b2735),
            (0.0, 26.0, 0.0, 26.0, 4.0, 14.0, 0x2b3a4a),
            (-8.0, 28.0, 0.0, 6.0, 4.0, 6.0, STEEL),
            (8.0, 28.0, 0.0, 6.0, 4.0, 6.0, RED_PAINT),
        ],
    },
    PropDef {
        alias: "radiator",
        name: "Radiator",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 30.0, 0.0, 70.0, 60.0, 6.0, 0x9aa4ad),
            (0.0, 30.0, 4.0, 64.0, 54.0, 2.0, 0x5f6670),
            (0.0, 58.0, 0.0, 20.0, 8.0, 10.0, DARK),
            (-20.0, 8.0, 0.0, 10.0, 16.0, 6.0, DARK),
            (20.0, 8.0, 0.0, 10.0, 16.0, 6.0, DARK),
        ],
    },
    PropDef {
        alias: "turbo",
        name: "Turbocharger",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 22.0, 0.0, 34.0, 34.0, 30.0, STEEL),
            (0.0, 22.0, 0.0, 20.0, 40.0, 20.0, 0x6d7378),
            (26.0, 22.0, 0.0, 20.0, 16.0, 16.0, 0x4a5058),
            (-20.0, 42.0, 0.0, 14.0, 6.0, 14.0, DARK),
        ],
    },
    PropDef {
        alias: "piston",
        name: "Piston",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 28.0, 0.0, 26.0, 20.0, 26.0, STEEL),
            (0.0, 10.0, 0.0, 10.0, 26.0, 10.0, 0x6d7378),
            (0.0, 50.0, 0.0, 8.0, 30.0, 8.0, 0x9aa4ad),
        ],
    },
    PropDef {
        alias: "camshaft",
        name: "Camshaft",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 10.0, 0.0, 90.0, 12.0, 12.0, 0x8c939b),
            (-30.0, 20.0, 0.0, 12.0, 12.0, 12.0, STEEL),
            (0.0, 20.0, 0.0, 12.0, 12.0, 12.0, STEEL),
            (30.0, 20.0, 0.0, 12.0, 12.0, 12.0, STEEL),
        ],
    },
    PropDef {
        alias: "spark_plug",
        name: "Spark plug",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 6.0, 0.0, 8.0, 12.0, 8.0, STEEL),
            (0.0, 16.0, 0.0, 6.0, 12.0, 6.0, 0xd9d2c5),
            (0.0, 24.0, 0.0, 10.0, 4.0, 10.0, STEEL),
        ],
    },
    PropDef {
        alias: "suspension",
        name: "Suspension strut",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 40.0, 0.0, 12.0, 80.0, 12.0, STEEL),
            (0.0, 20.0, 0.0, 34.0, 8.0, 34.0, DARK),
            (0.0, 40.0, 0.0, 30.0, 50.0, 30.0, 0x2f6fd6),
            (0.0, 70.0, 0.0, 34.0, 8.0, 34.0, DARK),
        ],
    },
    PropDef {
        alias: "brake_pad",
        name: "Brake pad",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 6.0, 0.0, 26.0, 12.0, 20.0, 0x4a3b2f),
            (0.0, 14.0, 0.0, 24.0, 4.0, 18.0, 0x8c939b),
        ],
    },
    PropDef {
        alias: "air_filter",
        name: "Air filter",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 14.0, 0.0, 34.0, 28.0, 24.0, 0xd9d2c5),
            (0.0, 8.0, 0.0, 30.0, 10.0, 20.0, 0xbfb7a9),
        ],
    },
    PropDef {
        alias: "engine_block",
        name: "Old engine block",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 30.0, 0.0, 70.0, 60.0, 50.0, 0x4a5058),
            (0.0, 62.0, 0.0, 60.0, 10.0, 44.0, 0x5f6670),
            (-20.0, 20.0, 0.0, 20.0, 20.0, 54.0, 0x3f4750),
            (20.0, 20.0, 0.0, 20.0, 20.0, 54.0, 0x3f4750),
            (0.0, 14.0, 0.0, 30.0, 10.0, 20.0, STEEL),
        ],
    },
    PropDef {
        alias: "oil_can",
        name: "Oil can",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 25.0, 0.0, 35.0, 50.0, 17.0, 0x2e7d32),
            (0.0, 53.0, 0.0, 20.0, 6.0, 6.0, 0x2e7d32),
            (13.0, 54.0, 0.0, 6.0, 8.0, 6.0, DARK),
        ],
    },
    PropDef {
        alias: "gas_can",
        name: "Fuel can",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 22.0, 0.0, 38.0, 44.0, 18.0, RED_PAINT),
            (0.0, 48.0, 0.0, 22.0, 6.0, 6.0, RED_PAINT),
            (14.0, 49.0, 0.0, 6.0, 8.0, 6.0, DARK),
            (-6.0, 22.0, 4.0, 20.0, 20.0, 1.0, 0xf2f2f2),
        ],
    },
    PropDef {
        alias: "barrel_pump",
        name: "Barrel hand pump",
        category: "Car parts & fluids",
        parts: &[
            (0.0, 45.0, 0.0, 58.0, 90.0, 58.0, 0x2f6fd6),
            (0.0, 30.0, 0.0, 60.0, 3.0, 60.0, 0x24589f),
            (0.0, 60.0, 0.0, 60.0, 3.0, 60.0, 0x24589f),
            (0.0, 110.0, 0.0, 6.0, 70.0, 6.0, STEEL),
            (0.0, 150.0, 0.0, 26.0, 6.0, 6.0, DARK),
        ],
    },
    PropDef {
        alias: "garage_shell",
        name: "Garage building shell (decor)",
        category: "Garage structure",
        parts: &[
            (-180.0, 110.0, 0.0, 10.0, 220.0, 360.0, 0xb8c0c8),
            (180.0, 110.0, 0.0, 10.0, 220.0, 360.0, 0xb8c0c8),
            (0.0, 110.0, -180.0, 350.0, 220.0, 10.0, 0xb8c0c8),
            (-90.0, 215.0, 0.0, 190.0, 14.0, 370.0, 0x9aa4ad),
            (90.0, 215.0, 0.0, 190.0, 14.0, 370.0, 0x9aa4ad),
            (0.0, 2.0, 0.0, 360.0, 4.0, 360.0, 0x8a939b),
        ],
    },
    PropDef {
        alias: "garage_door",
        name: "Garage door",
        category: "Garage structure",
        parts: &[
            (0.0, 130.0, 0.0, 300.0, 260.0, 8.0, 0xb8c0c8),
            (0.0, 70.0, 4.5, 296.0, 3.0, 1.0, 0x8a939b),
            (0.0, 130.0, 4.5, 296.0, 3.0, 1.0, 0x8a939b),
            (0.0, 190.0, 4.5, 296.0, 3.0, 1.0, 0x8a939b),
        ],
    },
    PropDef {
        alias: "garage_floor",
        name: "Garage floor",
        category: "Garage structure",
        parts: &[
            (0.0, 2.0, 0.0, 400.0, 4.0, 400.0, 0x8a939b),
            (0.0, 5.0, 0.0, 380.0, 1.0, 380.0, 0x9aa4ad),
        ],
    },
    PropDef {
        alias: "garage_wall",
        name: "Garage wall",
        category: "Garage structure",
        parts: &[(0.0, 150.0, 0.0, 400.0, 300.0, 15.0, 0xc9c3b6)],
    },
    PropDef {
        alias: "shelves_tall",
        name: "Tall shelving unit",
        category: "Shelving",
        parts: &[
            (-58.0, 110.0, 0.0, 4.0, 220.0, 45.0, STEEL),
            (58.0, 110.0, 0.0, 4.0, 220.0, 45.0, STEEL),
            (0.0, 12.0, 0.0, 116.0, 3.0, 45.0, STEEL),
            (0.0, 70.0, 0.0, 116.0, 3.0, 45.0, STEEL),
            (0.0, 128.0, 0.0, 116.0, 3.0, 45.0, STEEL),
            (0.0, 186.0, 0.0, 116.0, 3.0, 45.0, STEEL),
            (-25.0, 86.0, 0.0, 40.0, 30.0, 34.0, 0xc9a26b),
            (30.0, 28.0, 0.0, 44.0, 30.0, 34.0, 0xc9a26b),
            (25.0, 144.0, 0.0, 36.0, 30.0, 34.0, 0xb08d5c),
        ],
    },
    PropDef {
        alias: "wall_shelves",
        name: "Wall shelves",
        category: "Shelving",
        parts: &[
            (0.0, 60.0, 0.0, 140.0, 4.0, 30.0, STEEL),
            (0.0, 20.0, 0.0, 140.0, 4.0, 30.0, STEEL),
            (-66.0, 40.0, -13.0, 4.0, 80.0, 4.0, STEEL),
            (66.0, 40.0, -13.0, 4.0, 80.0, 4.0, STEEL),
            (-40.0, 74.0, 0.0, 30.0, 24.0, 24.0, 0xc9a26b),
            (20.0, 34.0, 0.0, 34.0, 24.0, 24.0, 0xb08d5c),
        ],
    },
    PropDef {
        alias: "fuel_pump",
        name: "Fuel pump (interactive BP)",
        category: "Interactive",
        parts: &[
            (0.0, 50.0, 0.0, 60.0, 100.0, 46.0, 0xc0392b),
            (0.0, 120.0, 0.0, 52.0, 40.0, 40.0, 0xd9d2c5),
            (0.0, 124.0, 20.0, 34.0, 26.0, 2.0, 0x1b2735),
            (40.0, 60.0, 0.0, 10.0, 120.0, 10.0, DARK),
            (46.0, 110.0, 0.0, 8.0, 30.0, 8.0, DARK),
            (0.0, 4.0, 0.0, 70.0, 8.0, 54.0, DARK),
        ],
    },
    PropDef {
        alias: "ev_charger",
        name: "EV charger (interactive BP)",
        category: "Interactive",
        parts: &[
            (0.0, 70.0, 0.0, 36.0, 140.0, 24.0, 0x2e7d32),
            (0.0, 110.0, 13.0, 26.0, 34.0, 2.0, 0x1b2735),
            (0.0, 4.0, 0.0, 44.0, 8.0, 34.0, DARK),
            (20.0, 60.0, 0.0, 6.0, 90.0, 6.0, DARK),
            (24.0, 20.0, 0.0, 14.0, 10.0, 14.0, DARK),
        ],
    },
];

/// A placed prop's transform, as the game reports it.
#[derive(Clone, Copy, PartialEq)]
pub struct Xf {
    /// Metres: X, Y, height.
    pub pos: [f32; 3],
    /// Degrees: yaw, pitch, roll.
    pub rot: [f32; 3],
    /// Factor: length, width, height.
    pub scale: [f32; 3],
}

/// The prop under the crosshair (from a line trace on the game side).
/// The spawned object under the crosshair, as the game reports it.
pub struct Target {
    /// The object's id, as `/transform_object` and `/delete_object` take it.
    pub id: u32,
    /// Index into `PROPS`.
    pub prop: usize,
    pub distance_m: f32,
    pub xf: Xf,
}

// ---------------------------------------------------------------- panel state

#[derive(Clone, Copy)]
struct View {
    yaw: f32,
    pitch: f32,
    spin: bool,
}

impl View {
    const HOME: View = View {
        yaw: -0.6,
        pitch: 0.38,
        spin: false,
    };
}

struct Editing {
    id: u32,
    prop: usize,
    distance_m: f32,
    /// As it was when targeted: what Reset goes back to.
    start: Xf,
    now: Xf,
}

const MODES: [&str; 3] = ["Move", "Rotate", "Scale"];
const STEPS: [[(f32, &str); 3]; 3] = [
    [(0.1, "0.1 m"), (1.0, "1 m"), (10.0, "10 m")],
    [(5.0, "5°"), (15.0, "15°"), (90.0, "90°")],
    [(0.05, "5%"), (0.25, "25%"), (1.0, "100%")],
];
const ROWS: [[&str; 3]; 3] = [
    ["X", "Y", "Height"],
    ["Yaw", "Pitch", "Roll"],
    ["Length", "Width", "Height"],
];
const UNITS: [&str; 3] = ["m", "°", "×"];

pub struct PropsPanel {
    tab: usize,
    // Spawn
    query: String,
    category: usize,
    picked: usize,
    view: View,
    place: usize,
    // Edit
    edit: Option<Editing>,
    lock: bool,
    mode: usize,
    step: [usize; 3],
    uniform: bool,
    texts: [String; 3],
    edit_view: View,
    last: String,
}

impl Default for PropsPanel {
    fn default() -> Self {
        Self {
            tab: 0,
            query: String::new(),
            category: 0,
            picked: 16,
            view: View::HOME,
            place: 0,
            edit: None,
            lock: true,
            mode: 0,
            step: [1, 1, 1],
            uniform: true,
            texts: Default::default(),
            edit_view: View::HOME,
            last: String::new(),
        }
    }
}

impl PropsPanel {
    /// Draws the body. `aim` is where the crosshair's line trace hits and
    /// `feet` where the player stands, both in game world coordinates (cm), if
    /// known; `target` is the object under the crosshair, if any. Chat lines
    /// to send are pushed to `out`.
    pub fn ui(
        &mut self,
        ui: &mut Ui,
        aim: Option<[f32; 3]>,
        feet: Option<[f32; 3]>,
        target: Option<&Target>,
        out: &mut Vec<String>,
    ) {
        ui.set_width(BODY_WIDTH);
        // Both tabs take the Spawn tab's height, so the panel does not jump.
        ui.set_min_height(614.0);
        self.follow(target);
        ui.add_space(3.0);
        if let Some(t) = tabs(ui, ["Spawn", "Edit at crosshair"], self.tab) {
            self.tab = t;
        }
        ui.add_space(7.0);
        if self.tab == 0 {
            self.spawn_tab(ui, aim, feet, out);
        } else {
            self.edit_tab(ui, out);
        }
    }

    /// Picks up a new target unless the current one is locked.
    fn follow(&mut self, target: Option<&Target>) {
        let keep = self.lock && self.edit.is_some();
        let same = |e: &Editing, t: &Target| e.id == t.id;
        match target {
            Some(t) if !keep && !self.edit.as_ref().is_some_and(|e| same(e, t)) => {
                self.edit = Some(Editing {
                    id: t.id,
                    prop: t.prop.min(PROPS.len() - 1),
                    distance_m: t.distance_m,
                    start: t.xf,
                    now: t.xf,
                });
                self.last.clear();
            }
            Some(t) => {
                if let Some(e) = self.edit.as_mut().filter(|e| same(e, t)) {
                    e.distance_m = t.distance_m;
                }
            }
            None if !keep => self.edit = None,
            None => {}
        }
    }

    // ------------------------------------------------------------ Spawn tab

    fn spawn_tab(
        &mut self,
        ui: &mut Ui,
        aim: Option<[f32; 3]>,
        feet: Option<[f32; 3]>,
        out: &mut Vec<String>,
    ) {
        let needle = self.query.trim().to_lowercase();
        let shown: Vec<usize> = (0..PROPS.len())
            .filter(|&i| {
                let p = &PROPS[i];
                (self.category == 0 || p.category == CATEGORIES[self.category])
                    && (needle.is_empty()
                        || p.name.to_lowercase().contains(&needle)
                        || p.alias.contains(&needle))
            })
            .collect();
        let counts: Vec<String> = CATEGORIES
            .iter()
            .enumerate()
            .map(|(i, c)| {
                let n = if i == 0 {
                    PROPS.len()
                } else {
                    PROPS.iter().filter(|p| p.category == *c).count()
                };
                format!("{c} {n}")
            })
            .collect();

        ui.horizontal_top(|ui| {
            ui.spacing_mut().item_spacing.x = 16.0;
            // Left: find and pick.
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.x = 8.0;
                ui.set_width(372.0);
                field(
                    ui,
                    &mut self.query,
                    &format!("Search {} objects", PROPS.len()),
                    f32::INFINITY,
                );
                let labels: Vec<&str> = counts.iter().map(|s| s.as_str()).collect();
                if let Some(c) = chips(ui, &labels, self.category) {
                    self.category = c;
                }
                egui::ScrollArea::vertical()
                    .id_salt("props_grid")
                    .max_height(446.0)
                    .min_scrolled_height(446.0)
                    .show(ui, |ui| {
                        ui.set_width(372.0);
                        if shown.is_empty() {
                            note(ui, "Nothing matches. Try another word or pick All.");
                        }
                        for row in shown.chunks(3) {
                            ui.horizontal(|ui| {
                                ui.spacing_mut().item_spacing.x = 9.0;
                                for &i in row {
                                    if prop_card(ui, i, i == self.picked).clicked() {
                                        self.picked = i;
                                    }
                                }
                            });
                        }
                    });
            });
            // Right: look, choose where, spawn.
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.x = 8.0;
                ui.set_width(360.0);
                let prop = &PROPS[self.picked];
                preview(ui, vec2(360.0, 300.0), prop.parts, &mut self.view, None);
                ui.horizontal(|ui| {
                    ui.label(RichText::new(prop.name).size(17.0).color(INK).strong());
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        ui.label(RichText::new(prop.alias).monospace().color(DIM));
                    });
                });
                if let Some(v) =
                    option_row(ui, "Spawn", &["At crosshair", "At my feet"], self.place)
                {
                    self.place = v;
                }
                // Both choices send a point in game coordinates: where the
                // crosshair hits, or where you stand.
                let point = if self.place == 0 { aim } else { feet };
                let cmd = point.map(|p| {
                    format!(
                        "/spawn_object {} {:.0} {:.0} {:.0}",
                        prop.alias, p[0], p[1], p[2]
                    )
                });
                match (self.place, point) {
                    (0, Some(p)) => note(
                        ui,
                        &format!(
                            "Crosshair hits X {:.0} · Y {:.0} · Z {:.0}",
                            p[0], p[1], p[2]
                        ),
                    ),
                    (0, None) => note(
                        ui,
                        "Your crosshair is not on anything. Aim at the ground or a surface.",
                    ),
                    (_, Some(p)) => note(
                        ui,
                        &format!("You stand at X {:.0} · Y {:.0} · Z {:.0}", p[0], p[1], p[2]),
                    ),
                    (_, None) => note(ui, "Your position is not known yet."),
                }
                if btn(
                    ui,
                    &format!("Spawn {}", prop.name),
                    Kind::Go,
                    cmd.is_some(),
                    f32::INFINITY,
                ) {
                    if let Some(c) = &cmd {
                        out.push(c.clone());
                    }
                }
                sends(
                    ui,
                    cmd.as_deref()
                        .unwrap_or("/spawn_object <alias> <x> <y> <z>"),
                );
            });
        });
    }

    // ------------------------------------------------------------ Edit tab

    fn edit_tab(&mut self, ui: &mut Ui, out: &mut Vec<String>) {
        let Some(e) = self.edit.as_mut() else {
            let (rect, _) = ui.allocate_exact_size(vec2(BODY_WIDTH, 300.0), Sense::hover());
            ui.painter().rect_filled(rect, 8.0, FIELD);
            ui.painter().text(
                rect.center() - vec2(0.0, 12.0),
                Align2::CENTER_CENTER,
                "Point your crosshair at a prop to edit it.",
                FontId::proportional(16.0),
                INK,
            );
            ui.painter().text(
                rect.center() + vec2(0.0, 14.0),
                Align2::CENTER_CENTER,
                "Only props are picked up: vehicles, players and buildings are skipped.",
                FontId::proportional(13.0),
                DIM,
            );
            return;
        };
        let prop = &PROPS[e.prop];
        let mode = self.mode;
        let mut send: Vec<String> = Vec::new();

        ui.horizontal_top(|ui| {
            ui.spacing_mut().item_spacing.x = 16.0;
            // Left: what you are editing.
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.x = 8.0;
                ui.set_width(372.0);
                let gizmo = Gizmo { local: mode == 2 };
                preview(
                    ui,
                    vec2(372.0, 430.0),
                    prop.parts,
                    &mut self.edit_view,
                    Some((&e.now, gizmo)),
                );
                note(ui, "Under your crosshair");
                ui.label(RichText::new(prop.name).size(17.0).color(INK).strong());
                ui.label(
                    RichText::new(format!(
                        "#{} · {} · {:.1} m away",
                        e.id, prop.alias, e.distance_m
                    ))
                    .monospace()
                    .color(DIM),
                );
                check(ui, &mut self.lock, "Keep this prop when I look away");
            });
            // Right: the controls.
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.x = 8.0;
                ui.set_width(360.0);
                if let Some(m) = seg(ui, &MODES, mode, true) {
                    self.mode = m;
                }
                let mode = self.mode;
                let step_labels: Vec<&str> = STEPS[mode].iter().map(|s| s.1).collect();
                // The values, with the − / + step as a small control in their
                // header: it only sets how far a press goes.
                ui.add_space(4.0);
                // One line, everything on its centre: title left, step right.
                let (row, _) =
                    ui.allocate_exact_size(vec2(ui.available_width(), 30.0), Sense::hover());
                ui.painter().text(
                    row.left_center(),
                    Align2::LEFT_CENTER,
                    ["Position", "Rotation", "Scale"][mode],
                    FontId::proportional(15.0),
                    INK,
                );
                let seg_w = mini_seg_width(ui, &step_labels);
                let seg_rect = Rect::from_center_size(
                    egui::pos2(row.right() - seg_w / 2.0, row.center().y),
                    vec2(seg_w, 28.0),
                );
                ui.painter().text(
                    egui::pos2(seg_rect.left() - 8.0, row.center().y),
                    Align2::RIGHT_CENTER,
                    "Step",
                    FontId::proportional(12.5),
                    DIM,
                );
                let picked = ui
                    .allocate_new_ui(egui::UiBuilder::new().max_rect(seg_rect), |ui| {
                        mini_seg(ui, &step_labels, self.step[mode])
                    })
                    .inner;
                if let Some(s) = picked {
                    self.step[mode] = s;
                }
                let step = STEPS[mode][self.step[mode]].0;
                for i in 0..3 {
                    let id = ui.make_persistent_id(("prop_axis", mode, i));
                    let value = get(&e.now, mode)[i];
                    if !ui.memory(|m| m.has_focus(id)) {
                        self.texts[i] = fmt(value, mode);
                    }
                    // Yaw turns about height, pitch about Y, roll about X.
                    let colour = if mode == 1 {
                        AXIS[[2, 1, 0][i]]
                    } else {
                        AXIS[i]
                    };
                    let hit = axis_row(
                        ui,
                        ROWS[mode][i],
                        colour,
                        UNITS[mode],
                        &mut self.texts[i],
                        id,
                    );
                    let new = match hit {
                        AxisHit::Down => Some(value - step),
                        AxisHit::Up => Some(value + step),
                        AxisHit::Typed(v) => Some(v),
                        AxisHit::None => None,
                    };
                    if let Some(v) = new {
                        let next = set_axis(&e.now, mode, i, v, self.uniform);
                        if next != e.now {
                            send.push(transform_cmd(e.id, mode, &next));
                            e.now = next;
                        }
                    }
                }
                if mode == 2 {
                    check(ui, &mut self.uniform, "Scale all three together");
                }
                ui.add_space(2.0);
                let (r, _) = ui.allocate_exact_size(vec2(360.0, 1.0), Sense::hover());
                ui.painter().rect_filled(r, 0.0, LINE);
                ui.add_space(2.0);
                ui.horizontal(|ui| {
                    let w = (360.0 - 8.0) / 2.0;
                    let what = ["Reset position", "Reset rotation", "Reset scale"][mode];
                    let start = get(&e.start, mode);
                    if btn(ui, what, Kind::Plain, get(&e.now, mode) != start, w) {
                        let next = put(&e.now, mode, start);
                        send.push(transform_cmd(e.id, mode, &next));
                        e.now = next;
                    }
                    if btn(ui, "Delete", Kind::Red, true, w) {
                        send.push(format!("/delete_object {}", e.id));
                    }
                });
                if let Some(line) = send.last() {
                    self.last = line.clone();
                }
                if self.last.is_empty() {
                    note(ui, "Each change is sent at once:");
                    sends(
                        ui,
                        &format!(
                            "/transform_object {} {} …",
                            e.id,
                            ["pos", "rot", "scale"][mode]
                        ),
                    );
                } else {
                    sends(ui, &self.last);
                }
            });
        });
        let deleted = send.iter().any(|l| l.starts_with("/delete_object"));
        out.extend(send);
        if deleted {
            self.edit = None;
            self.last.clear();
        }
    }
}

// ---------------------------------------------------------------- transforms

fn get(x: &Xf, mode: usize) -> [f32; 3] {
    [x.pos, x.rot, x.scale][mode]
}

fn put(x: &Xf, mode: usize, v: [f32; 3]) -> Xf {
    let mut n = *x;
    match mode {
        0 => n.pos = v,
        1 => n.rot = v,
        _ => n.scale = v,
    }
    n
}

fn tidy(v: f32, mode: usize) -> f32 {
    match mode {
        0 => (v * 10.0).round() / 10.0,
        1 => {
            let d = v.round() % 360.0;
            if d > 180.0 {
                d - 360.0
            } else if d <= -180.0 {
                d + 360.0
            } else {
                d
            }
        }
        _ => ((v.clamp(0.05, 10.0)) * 100.0).round() / 100.0,
    }
}

fn fmt(v: f32, mode: usize) -> String {
    match mode {
        0 => format!("{v:.1}"),
        1 => format!("{v:.0}"),
        _ => format!("{v:.2}"),
    }
}

/// The new transform after one axis changes; uniform scale keeps proportions.
fn set_axis(x: &Xf, mode: usize, i: usize, v: f32, uniform: bool) -> Xf {
    let mut cur = get(x, mode);
    if mode == 2 && uniform {
        let k = v.clamp(0.05, 10.0) / cur[i].max(0.05);
        cur = cur.map(|c| tidy(c * k, 2));
    } else {
        cur[i] = tidy(v, mode);
    }
    put(x, mode, cur)
}

/// `/transform_object <id> pos|rot|scale <a> <b> <c>`: the whole new value.
/// Positions go in game cm, like `/spawn_object`'s.
fn transform_cmd(id: u32, mode: usize, to: &Xf) -> String {
    let v = get(to, mode);
    let n = |k: usize| {
        if mode == 0 {
            format!("{:.0}", v[k] * 100.0)
        } else {
            fmt(v[k], mode)
        }
    };
    format!(
        "/transform_object {id} {} {} {} {}",
        ["pos", "rot", "scale"][mode],
        n(0),
        n(1),
        n(2)
    )
}

// ---------------------------------------------------------------- 3D preview

/// Model-space size in cm: length (x), height (y), width (z).
fn bounds(parts: &[Part]) -> [f32; 3] {
    let mut b = [0.0f32; 3];
    for p in parts {
        b[0] = b[0].max(p.0.abs() + p.3 / 2.0);
        b[1] = b[1].max(p.1 + p.4 / 2.0);
        b[2] = b[2].max(p.2.abs() + p.5 / 2.0);
    }
    [b[0] * 2.0, b[1], b[2] * 2.0]
}

/// Lowest and highest corner of the object, in cm (x, height, z).
fn extent(parts: &[Part]) -> ([f32; 3], [f32; 3]) {
    let mut lo = [f32::MAX; 3];
    let mut hi = [f32::MIN; 3];
    for p in parts {
        let (c, h) = ([p.0, p.1, p.2], [p.3 / 2.0, p.4 / 2.0, p.5 / 2.0]);
        for i in 0..3 {
            lo[i] = lo[i].min(c[i] - h[i]);
            hi[i] = hi[i].max(c[i] + h[i]);
        }
    }
    (lo, hi)
}

/// Yaw about y, then pitch about z (nose up), then roll about x; degrees.
fn rotate(v: [f32; 3], rot: [f32; 3]) -> [f32; 3] {
    let (yaw, pitch, roll) = (
        rot[0].to_radians(),
        rot[1].to_radians(),
        rot[2].to_radians(),
    );
    // roll about x
    let (s, c) = roll.sin_cos();
    let v = [v[0], v[1] * c - v[2] * s, v[1] * s + v[2] * c];
    // pitch about z
    let (s, c) = pitch.sin_cos();
    let v = [v[0] * c - v[1] * s, v[0] * s + v[1] * c, v[2]];
    // yaw about y
    let (s, c) = yaw.sin_cos();
    [v[0] * c + v[2] * s, v[1], -v[0] * s + v[2] * c]
}

struct Camera {
    centre: Pos2,
    yaw: (f32, f32),
    pitch: (f32, f32),
    lift: f32,
}

const FOCAL: f32 = 900.0;

impl Camera {
    /// World (px) to view space; z grows toward the viewer.
    fn view(&self, p: [f32; 3]) -> [f32; 3] {
        let (sy, cy) = self.yaw;
        let (sp, cp) = self.pitch;
        let y = p[1] - self.lift;
        let x1 = p[0] * cy + p[2] * sy;
        let z1 = -p[0] * sy + p[2] * cy;
        [x1, y * cp - z1 * sp, y * sp + z1 * cp]
    }
    fn screen(&self, v: [f32; 3]) -> Pos2 {
        let k = FOCAL / (FOCAL - v[2]).max(60.0);
        Pos2::new(self.centre.x + v[0] * k, self.centre.y - v[1] * k)
    }
}

#[derive(Clone, Copy)]
struct Gizmo {
    local: bool,
}

/// Draws a prop in `rect`: ground grid, shaded boxes, optional transform and axes.
/// Draws an object centred in `rect` (the middle of its box turns on the
/// spot): a round ground grid, shaded boxes, optional transform and axes.
fn draw_model(
    painter: &egui::Painter,
    rect: Rect,
    parts: &[Part],
    view: View,
    xf: Option<(&Xf, Gizmo)>,
    grid: bool,
) {
    let b = bounds(parts);
    // Middle of the object's box, in cm: what the view turns around.
    let (lo, hi) = extent(parts);
    let mid = [
        (lo[0] + hi[0]) / 2.0,
        (lo[1] + hi[1]) / 2.0,
        (lo[2] + hi[2]) / 2.0,
    ];
    let s = (rect.width() * 0.56 / b[0].max(b[2])).min(rect.height() * 0.56 / b[1]);
    let (rot, scale) = match xf {
        Some((x, _)) => (x.rot, x.scale),
        None => ([0.0; 3], [1.0; 3]),
    };
    let cam = Camera {
        centre: rect.center(),
        yaw: view.yaw.sin_cos(),
        pitch: view.pitch.sin_cos(),
        lift: 0.0,
    };
    let world = |p: [f32; 3]| {
        let p = [
            (p[0] - mid[0] * s) * scale[0],
            (p[1] - mid[1] * s) * scale[2],
            (p[2] - mid[2] * s) * scale[1],
        ];
        rotate(p, rot)
    };
    // The ground under the object, in the same space.
    let ground = -mid[1] * s * scale[2];

    if grid {
        // A round patch of ground, so it never runs into the frame's edge.
        let r = b[0].max(b[2]) * s * 0.75;
        let n = 6;
        let line = Stroke::new(1.0_f32, GROUND.gamma_multiply(2.2));
        for k in -n..=n {
            let t = r * k as f32 / n as f32;
            let half = (r * r - t * t).max(0.0).sqrt();
            for (a, c) in [
                ([t, ground, -half], [t, ground, half]),
                ([-half, ground, t], [half, ground, t]),
            ] {
                painter.line_segment([cam.screen(cam.view(a)), cam.screen(cam.view(c))], line);
            }
        }
        let ring: Vec<Pos2> = (0..64)
            .map(|i| {
                let a = i as f32 / 64.0 * std::f32::consts::TAU;
                cam.screen(cam.view([r * a.cos(), ground, r * a.sin()]))
            })
            .collect();
        painter.add(Shape::closed_line(ring, line));
    }

    let light = {
        let l = [-0.35f32, 0.85, 0.4];
        let n = (l[0] * l[0] + l[1] * l[1] + l[2] * l[2]).sqrt();
        [l[0] / n, l[1] / n, l[2] / n]
    };
    // (depth, points, colour)
    let mut faces: Vec<(f32, [Pos2; 4], Color32)> = Vec::new();
    for p in parts {
        let (hx, hy, hz) = (p.3 / 2.0, p.4 / 2.0, p.5 / 2.0);
        let corner = |i: usize| {
            let x = p.0 + if i & 1 != 0 { hx } else { -hx };
            let y = p.1 + if i & 2 != 0 { hy } else { -hy };
            let z = p.2 + if i & 4 != 0 { hz } else { -hz };
            cam.view(world([x * s, y * s, z * s]))
        };
        let c: Vec<[f32; 3]> = (0..8).map(corner).collect();
        // Quads with their outward normal in model space.
        const QUADS: [([usize; 4], [f32; 3]); 6] = [
            ([1, 3, 7, 5], [1.0, 0.0, 0.0]),
            ([0, 4, 6, 2], [-1.0, 0.0, 0.0]),
            ([2, 6, 7, 3], [0.0, 1.0, 0.0]),
            ([0, 1, 5, 4], [0.0, -1.0, 0.0]),
            ([4, 5, 7, 6], [0.0, 0.0, 1.0]),
            ([0, 2, 3, 1], [0.0, 0.0, -1.0]),
        ];
        let base = Color32::from_rgb((p.6 >> 16) as u8, (p.6 >> 8) as u8, p.6 as u8);
        for (q, n) in QUADS {
            let nw = rotate(n, rot);
            let nv = cam.view(nw);
            let mid = q.iter().fold([0.0f32; 3], |a, &i| {
                [
                    a[0] + c[i][0] / 4.0,
                    a[1] + c[i][1] / 4.0,
                    a[2] + c[i][2] / 4.0,
                ]
            });
            let to_eye = [-mid[0], -mid[1], FOCAL - mid[2]];
            if nv[0] * to_eye[0] + nv[1] * to_eye[1] + nv[2] * to_eye[2] <= 0.0 {
                continue;
            }
            let lit =
                0.42 + 0.58 * (nw[0] * light[0] + nw[1] * light[1] + nw[2] * light[2]).max(0.0);
            let colour = Color32::from_rgb(
                (base.r() as f32 * lit) as u8,
                (base.g() as f32 * lit) as u8,
                (base.b() as f32 * lit) as u8,
            );
            faces.push((mid[2], q.map(|i| cam.screen(c[i])), colour));
        }
    }
    faces.sort_by(|a, b| a.0.total_cmp(&b.0));
    for (_, pts, colour) in faces {
        painter.add(Shape::convex_polygon(
            pts.to_vec(),
            colour,
            Stroke::new(1.0_f32, Color32::from_black_alpha(45)),
        ));
    }

    if let Some((_, g)) = xf {
        let len = b[0].max(b[1]).max(b[2]) * s * 0.55;
        // Game X, Y, height are model x, z, y.
        let dirs = [[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0]];
        // From the object's origin: the middle of its base.
        let base = world([mid[0] * s, 0.0, mid[2] * s]);
        let o = cam.screen(cam.view(base));
        for (k, d) in dirs.iter().enumerate() {
            let d = if g.local { rotate(*d, rot) } else { *d };
            let tip = cam.screen(cam.view([
                base[0] + d[0] * len,
                base[1] + d[1] * len,
                base[2] + d[2] * len,
            ]));
            painter.line_segment([o, tip], Stroke::new(2.5_f32, AXIS[k]));
            painter.circle_filled(tip, 3.5, AXIS[k]);
            let name = ["X", "Y", "H"][k];
            painter.text(
                tip + (tip - o).normalized() * 10.0,
                Align2::CENTER_CENTER,
                name,
                FontId::proportional(12.0),
                AXIS[k],
            );
        }
    }
}

/// The large preview: drag to turn, optional auto-turn.
fn preview(
    ui: &mut Ui,
    size: egui::Vec2,
    parts: &[Part],
    view: &mut View,
    xf: Option<(&Xf, Gizmo)>,
) {
    let (rect, resp) = ui.allocate_exact_size(size, Sense::click_and_drag());
    let resp = resp.on_hover_cursor(egui::CursorIcon::Grab);
    if resp.dragged() {
        let d = resp.drag_delta();
        view.yaw += d.x * 0.01;
        view.pitch = (view.pitch + d.y * 0.008).clamp(0.05, 1.35);
        view.spin = false;
    }
    if view.spin {
        view.yaw += ui.input(|i| i.stable_dt).min(0.1) * 0.7;
        ui.ctx().request_repaint();
    }
    let painter = ui.painter_at(rect);
    painter.rect_filled(rect, 8.0, FIELD);
    // The model between the label at the top and the buttons at the bottom.
    let stage = Rect::from_min_max(rect.min + vec2(0.0, 26.0), rect.max - vec2(0.0, 40.0));
    draw_model(&painter, stage, parts, *view, xf, true);
    painter.text(
        rect.left_top() + vec2(10.0, 8.0),
        Align2::LEFT_TOP,
        "Drag to turn",
        FontId::proportional(12.0),
        DIM,
    );
    // The same border as a text field: drawn last, on the frame's edge and
    // not clipped by it, so it is a full, even line all round.
    ui.painter()
        .rect_stroke(rect, 8.0, ui.visuals().widgets.inactive.bg_stroke);
    // View controls belong to the view: small buttons in its corner, not a
    // row of the form.
    let reset = Rect::from_min_size(
        rect.right_bottom() - vec2(8.0 + 84.0, 8.0 + 26.0),
        vec2(84.0, 26.0),
    );
    let spin = reset
        .translate(vec2(-(92.0 + 6.0), 0.0))
        .with_min_x(reset.min.x - 98.0);
    let spin_label = if view.spin {
        "Stop turning"
    } else {
        "Auto-turn"
    };
    if overlay_btn(ui, spin, ("spin", rect.min.x as i32), spin_label, view.spin) {
        view.spin = !view.spin;
    }
    if overlay_btn(ui, reset, ("reset", rect.min.x as i32), "Reset view", false) {
        *view = View::HOME;
    }
}

/// A small button drawn over the 3D view.
fn overlay_btn(ui: &mut Ui, rect: Rect, salt: (&str, i32), label: &str, on: bool) -> bool {
    let resp = ui.interact(rect, ui.id().with(salt), Sense::click());
    let fill = if on {
        SEL
    } else if resp.hovered() {
        CHIP_H
    } else {
        CHIP.gamma_multiply(0.92)
    };
    ui.painter().rect_filled(rect, 6.0, fill);
    ui.painter()
        .rect_stroke(rect, 6.0, Stroke::new(1.0_f32, LINE));
    ui.painter().text(
        rect.center(),
        Align2::CENTER_CENTER,
        label,
        FontId::proportional(12.5),
        INK,
    );
    resp.clicked()
}

/// A 118 × 120 card: thumbnail and name (up to two lines).
fn prop_card(ui: &mut Ui, i: usize, on: bool) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(118.0, 120.0), Sense::click());
    let fill = if on {
        SEL
    } else if resp.hovered() {
        CHIP_H
    } else {
        CHIP
    };
    let p = ui.painter();
    p.rect_filled(rect, 8.0, fill);
    if on {
        p.rect_stroke(rect, 8.0, Stroke::new(1.5_f32, ACCENT));
    }
    let thumb = Rect::from_min_size(rect.min + vec2(6.0, 6.0), vec2(106.0, 70.0));
    p.rect_filled(thumb, 6.0, FIELD);
    draw_model(
        &ui.painter_at(thumb),
        thumb,
        PROPS[i].parts,
        View::HOME,
        None,
        false,
    );
    let mut job = egui::text::LayoutJob::simple(
        PROPS[i].name.to_string(),
        FontId::proportional(12.5),
        INK,
        108.0,
    );
    job.halign = egui::Align::Center;
    job.wrap.max_rows = 2;
    let galley = ui.fonts(|f| f.layout_job(job));
    let top = thumb.bottom() + (rect.bottom() - thumb.bottom() - galley.size().y) / 2.0;
    p.galley(egui::pos2(rect.center().x, top), galley, INK);
    resp.on_hover_text(PROPS[i].alias)
}

/// Category filters as chips that wrap onto a second line.
fn chips(ui: &mut Ui, options: &[&str], current: usize) -> Option<usize> {
    let mut picked = None;
    ui.horizontal_wrapped(|ui| {
        ui.spacing_mut().item_spacing = vec2(6.0, 6.0);
        for (i, opt) in options.iter().enumerate() {
            let on = i == current;
            let font = FontId::proportional(13.5);
            let w = ui.fonts(|f| {
                f.layout_no_wrap(opt.to_string(), font.clone(), INK)
                    .size()
                    .x
            }) + 22.0;
            let (rect, resp) = ui.allocate_exact_size(vec2(w, 30.0), Sense::click());
            let fill = if on {
                ACCENT
            } else if resp.hovered() {
                CHIP_H
            } else {
                CHIP
            };
            ui.painter().rect_filled(rect, 15.0, fill);
            ui.painter().text(
                rect.center(),
                Align2::CENTER_CENTER,
                *opt,
                font,
                if on { ON_ACCENT } else { INK },
            );
            if resp.clicked() && !on {
                picked = Some(i);
            }
        }
    });
    picked
}

// ---------------------------------------------------------------- widgets (as in ui.rs)

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Plain,
    Go,
    Red,
}

fn btn(ui: &mut Ui, label: &str, kind: Kind, enabled: bool, width: f32) -> bool {
    let (fill, hover) = match kind {
        Kind::Plain => (CHIP, CHIP_H),
        Kind::Go => (GO, GO_H),
        Kind::Red => (RED, RED_H),
    };
    let font = FontId::proportional(15.0);
    let text_w = ui.fonts(|f| {
        f.layout_no_wrap(label.to_string(), font.clone(), INK)
            .size()
            .x
    });
    let width = if width.is_infinite() {
        ui.available_width()
    } else if width == 0.0 {
        text_w + 28.0
    } else {
        width
    };
    let sense = if enabled {
        Sense::click()
    } else {
        Sense::hover()
    };
    let (rect, resp) = ui.allocate_exact_size(vec2(width, 36.0), sense);
    let alpha = if enabled { 1.0 } else { 0.4 };
    let bg = if enabled && resp.hovered() {
        hover
    } else {
        fill
    };
    ui.painter()
        .rect_filled(rect, 6.0, bg.gamma_multiply(alpha));
    ui.painter().text(
        rect.center(),
        Align2::CENTER_CENTER,
        label,
        font,
        INK.gamma_multiply(alpha),
    );
    enabled && resp.clicked()
}

fn seg(ui: &mut Ui, options: &[&str], current: usize, full: bool) -> Option<usize> {
    let mut picked = None;
    egui::Frame::none()
        .fill(TRACK)
        .rounding(7.0)
        .inner_margin(3.0)
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 2.0;
                let n = options.len() as f32;
                let each = if full {
                    Some(((ui.available_width() - 2.0 * (n - 1.0)) / n).floor())
                } else {
                    None
                };
                for (i, opt) in options.iter().enumerate() {
                    let w = each.unwrap_or_else(|| {
                        ui.fonts(|f| {
                            f.layout_no_wrap(opt.to_string(), FontId::proportional(14.0), INK)
                                .size()
                                .x
                        }) + 22.0
                    });
                    let (rect, resp) = ui.allocate_exact_size(vec2(w, 30.0), Sense::click());
                    if seg_option(ui, rect, &resp, opt, i == current) {
                        picked = Some(i);
                    }
                }
            });
        });
    picked
}

/// The panel's two tabs. They look like `seg`, but each tab lines up with the
/// column under it, so the tab's edges meet the search field and the preview.
/// The 3 px track sits outside the columns, as `seg`'s does around its options.
fn tabs(ui: &mut Ui, options: [&str; 2], current: usize) -> Option<usize> {
    let mut picked = None;
    let (row, _) = ui.allocate_exact_size(vec2(BODY_WIDTH, 30.0), Sense::hover());
    ui.painter().rect_filled(row.expand(3.0), 7.0, TRACK);
    let left = Rect::from_min_size(row.min, vec2(LEFT_COL, 30.0));
    let right = Rect::from_min_max(egui::pos2(left.right() + COL_GAP, row.top()), row.max);
    for (i, rect) in [left, right].into_iter().enumerate() {
        let resp = ui.interact(rect, ui.id().with(("props_tab", i)), Sense::click());
        if seg_option(ui, rect, &resp, options[i], i == current) {
            picked = Some(i);
        }
    }
    picked
}

/// Paints one option of a segmented control; true when it was just picked.
fn seg_option(ui: &Ui, rect: Rect, resp: &egui::Response, label: &str, on: bool) -> bool {
    if on {
        ui.painter().rect_filled(rect, 5.0, ACCENT);
    } else if resp.hovered() {
        ui.painter().rect_filled(rect, 5.0, CHIP);
    }
    let colour = if on {
        ON_ACCENT
    } else if resp.hovered() {
        INK
    } else {
        DIM
    };
    ui.painter().text(
        rect.center(),
        Align2::CENTER_CENTER,
        label,
        FontId::proportional(14.0),
        colour,
    );
    resp.clicked() && !on
}

/// A checkbox in the panel's own style: an 18 px box with the field's edge,
/// filled with the accent and a dark tick when on. The whole row is clickable.
fn check(ui: &mut Ui, on: &mut bool, label: &str) -> egui::Response {
    let font = FontId::proportional(14.0);
    let text_w = ui.fonts(|f| {
        f.layout_no_wrap(label.to_string(), font.clone(), INK)
            .size()
            .x
    });
    let (rect, mut resp) = ui.allocate_exact_size(vec2(18.0 + 10.0 + text_w, 28.0), Sense::click());
    if resp.clicked() {
        *on = !*on;
        resp.mark_changed();
    }
    let hover = resp.hovered();
    let boxr = Rect::from_center_size(
        egui::pos2(rect.left() + 9.0, rect.center().y),
        vec2(18.0, 18.0),
    );
    let p = ui.painter();
    if *on {
        p.rect_filled(
            boxr,
            4.0,
            if hover {
                ACCENT.gamma_multiply(0.85)
            } else {
                ACCENT
            },
        );
        let pts = [
            boxr.left_top() + vec2(4.5, 9.5),
            boxr.left_top() + vec2(7.5, 12.5),
            boxr.left_top() + vec2(13.5, 5.5),
        ];
        p.add(Shape::line(pts.to_vec(), Stroke::new(2.0_f32, ON_ACCENT)));
    } else {
        p.rect_filled(boxr, 4.0, FIELD);
        p.rect_stroke(
            boxr,
            4.0,
            Stroke::new(1.0_f32, if hover { ACCENT } else { EDGE_BOX }),
        );
    }
    p.text(
        egui::pos2(boxr.right() + 10.0, rect.center().y),
        Align2::LEFT_CENTER,
        label,
        font,
        if hover { INK } else { INK.gamma_multiply(0.92) },
    );
    resp
}

fn option_row(ui: &mut Ui, label: &str, options: &[&str], current: usize) -> Option<usize> {
    let mut picked = None;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 12.0;
        let (rect, _) = ui.allocate_exact_size(vec2(64.0, 36.0), Sense::hover());
        ui.painter().text(
            rect.left_center(),
            Align2::LEFT_CENTER,
            label,
            FontId::proportional(13.0),
            DIM,
        );
        picked = seg(ui, options, current, true);
    });
    picked
}

fn mini_seg_width(ui: &Ui, options: &[&str]) -> f32 {
    let font = FontId::proportional(12.5);
    let text: f32 = options
        .iter()
        .map(|o| ui.fonts(|f| f.layout_no_wrap(o.to_string(), font.clone(), INK).size().x) + 16.0)
        .sum();
    text + 2.0 * (options.len() as f32 - 1.0) + 4.0
}

/// A compact segmented control (24 px) for a setting that modifies a group.
fn mini_seg(ui: &mut Ui, options: &[&str], current: usize) -> Option<usize> {
    let mut picked = None;
    egui::Frame::none()
        .fill(TRACK)
        .rounding(6.0)
        .inner_margin(2.0)
        .show(ui, |ui| {
            ui.spacing_mut().interact_size.y = 24.0;
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 2.0;
                for (i, opt) in options.iter().enumerate() {
                    let on = i == current;
                    let font = FontId::proportional(12.5);
                    let w = ui.fonts(|f| {
                        f.layout_no_wrap(opt.to_string(), font.clone(), INK)
                            .size()
                            .x
                    }) + 16.0;
                    let (rect, resp) = ui.allocate_exact_size(vec2(w, 24.0), Sense::click());
                    if on {
                        ui.painter().rect_filled(rect, 4.0, ACCENT);
                    } else if resp.hovered() {
                        ui.painter().rect_filled(rect, 4.0, CHIP);
                    }
                    let colour = if on {
                        ON_ACCENT
                    } else if resp.hovered() {
                        INK
                    } else {
                        DIM
                    };
                    ui.painter()
                        .text(rect.center(), Align2::CENTER_CENTER, *opt, font, colour);
                    if resp.clicked() && !on {
                        picked = Some(i);
                    }
                }
            });
        });
    picked
}

fn field(ui: &mut Ui, text: &mut String, hint: &str, width: f32) -> egui::Response {
    let width = if width.is_infinite() {
        ui.available_width()
    } else {
        width
    };
    ui.add(
        egui::TextEdit::singleline(text)
            .hint_text(RichText::new(hint).color(DIM))
            .font(FontId::proportional(16.0))
            .desired_width((width - 16.0).max(24.0))
            .margin(Margin::symmetric(8.0, 8.0)),
    )
}

fn note(ui: &mut Ui, text: &str) {
    ui.label(RichText::new(text).size(13.0).color(DIM));
}

fn sends(ui: &mut Ui, cmd: &str) {
    ui.horizontal_wrapped(|ui| {
        ui.spacing_mut().item_spacing.x = 4.0;
        ui.label(RichText::new("Sends").size(13.0).color(DIM));
        ui.label(RichText::new(cmd).monospace().color(INK));
    });
}

enum AxisHit {
    None,
    Down,
    Up,
    Typed(f32),
}

/// Label, −, the value (type a new one, Enter to apply), +.
fn axis_row(
    ui: &mut Ui,
    label: &str,
    colour: Color32,
    unit: &str,
    text: &mut String,
    id: egui::Id,
) -> AxisHit {
    let mut hit = AxisHit::None;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 8.0;
        let (rect, _) = ui.allocate_exact_size(vec2(76.0, 36.0), Sense::hover());
        let dot = Rect::from_center_size(rect.left_center() + vec2(5.0, 0.0), vec2(10.0, 10.0));
        ui.painter().rect_filled(dot, 3.0, colour);
        let shown = ui.painter().text(
            rect.left_center() + vec2(18.0, 0.0),
            Align2::LEFT_CENTER,
            label,
            FontId::proportional(14.0),
            INK,
        );
        ui.painter().text(
            shown.right_center() + vec2(5.0, 0.0),
            Align2::LEFT_CENTER,
            unit,
            FontId::proportional(13.0),
            DIM,
        );
        if btn(ui, "−", Kind::Plain, true, 44.0) {
            hit = AxisHit::Down;
        }
        let w = ui.available_width() - 52.0;
        let resp = ui.add(
            egui::TextEdit::singleline(text)
                .id(id)
                .font(FontId::monospace(15.0))
                .horizontal_align(egui::Align::RIGHT)
                .desired_width(w - 24.0)
                .margin(Margin {
                    left: 12.0,
                    right: 12.0,
                    top: 9.0,
                    bottom: 9.0,
                }),
        );
        if resp.lost_focus() {
            if let Ok(v) = text.trim().replace(',', ".").parse::<f32>() {
                if v.is_finite() {
                    hit = AxisHit::Typed(v);
                }
            }
        }
        if btn(ui, "+", Kind::Plain, true, 44.0) {
            hit = AxisHit::Up;
        }
    });
    hit
}
