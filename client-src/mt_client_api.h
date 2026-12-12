// mt_client_api.h — shared C ABI between mt_overlay.dll (Rust) and
// MotorTownClientMods (the UE4SS C++ client mod).
//
// The C++ mod owns the game thread: it loads the overlay, hands it this table,
// drains a command queue from an engine-tick callback and publishes a state
// snapshot. Everything here is POD and fixed-size so both sides can assert on
// the layout at build time.
//
// Threading contract (enforced by the C++ side, see dllmain.cpp):
//   enqueue     — any thread. Never touches UObjects. 0 = queued, -1 = rejected.
//   read_state  — any thread. Copies the whole latest snapshot.
//   set_flags   — any thread. MT_WANT_* bits; the tick applies them.
//
// Bumping MT_API_VERSION is a breaking change: mt_overlay_attach returns the
// version it was built with and the caller refuses to use a mismatch.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MT_API_VERSION 2u

typedef enum
{
    MT_CMD_TELEPORT = 1,         /* str = point name, sent as "/tp <name>" */
    MT_CMD_EMOTE,                /* str = "/Wave" etc. */
    MT_CMD_CHAT,                 /* admin only; str = any chat line */
    MT_CMD_IMPULSE_AIMED,
    MT_CMD_DESPAWN_AIMED,
    MT_CMD_DOOR_AIMED,
    MT_CMD_ENGINE_AIMED,
    MT_CMD_SET_IMPULSE_MODE,     /* str */
    MT_CMD_SET_IMPULSE_STRENGTH, /* num */
    MT_CMD_SET_SPEED_KMH,        /* num */
    MT_CMD_SET_DIRECTION,        /* str */
    MT_CMD_SET_ORIGIN,           /* str */
    MT_CMD_SET_RIGHT_CLICK,      /* str */
    MT_CMD_LUA_EVENT,            /* str = "racecam_open" | ... */
    MT_CMD_SAMPLE_AIM,           /* host -> Lua: run the centre trace now */
    MT_CMD_MENU_CLOSED           /* host -> Lua: the overlay hid its windows */
} mt_cmd_kind;

typedef struct
{
    uint32_t kind;    /* mt_cmd_kind */
    double   num;     /* numeric payload (settings) */
    char     str[256];/* NUL-terminated text payload; may be empty */
    uint32_t seq;     /* monotonically increasing, for log correlation */
} mt_cmd;

typedef struct
{
    uint32_t seq;              /* bumped on every state write */

    char   impulse_mode[32];
    char   direction[32];
    char   origin[32];
    char   right_click[32];
    double impulse_strength;
    double speed_kmh;

    double  aimed_mass_kg;
    uint8_t has_aimed_mass;
    char    aimed_class[128];  /* "" = nothing aimed */
    double  aimed_distance_m;
    uint8_t has_aimed_distance;

    char    self_name[64];
    char    self_guid[40];
    char    api_url[256];

    uint8_t racecam_armed;

    /* Phase 5 preparation: the values the pipe reply used to carry. Lua pushes
       them; the overlay reads them from this snapshot, so removing the pipe
       costs a deletion rather than a redesign. */
    char     racecam_status[192];   /* JSON blob, "" when RaceCam is not loaded */
    char     teleport_points[1024]; /* newline-separated point names, "" until pushed */
    char     events[512];           /* newline-separated "<seq>\t<kind>\t<payload>" */
    uint32_t events_seq;            /* count of events ever pushed */
} mt_state;

/* set_flags bits */
#define MT_WANT_VISIBLE 1u  /* a menu is open: show the cursor */
#define MT_WANT_AIM     2u  /* the aim meter is on screen */

typedef struct MtHostApi
{
    uint32_t api_version;  /* MT_API_VERSION of the host */
    uint32_t state_size;   /* sizeof(mt_state) as compiled by the host */
    uint32_t cmd_size;     /* sizeof(mt_cmd) as compiled by the host */
    uint32_t reserved;     /* keeps the function pointers 8-byte aligned */

    int  (*enqueue)(const mt_cmd* cmd);  /* any thread; 0 = ok, -1 = rejected */
    void (*read_state)(mt_state* out);   /* any thread; whole snapshot */
    void (*set_flags)(uint32_t flags);   /* any thread; MT_WANT_* */
} MtHostApi;

/* Exported by mt_overlay.dll. Returns the MT_API_VERSION the DLL was built
 * with, so the host can refuse a stale DLL instead of corrupting memory. */
typedef uint32_t (*mt_overlay_attach_fn)(const MtHostApi* host);

/* Exported by mt_overlay.dll. Shell-opens a loopback URL (RaceCam panel).
 * The URL carries "#token=": never log it. */
typedef void (*mt_overlay_open_url_fn)(const char* url);

#ifdef __cplusplus
} /* extern "C" */

/* Layout guards: the Rust side asserts the same numbers in host.rs. */
static_assert(sizeof(mt_cmd) == 280, "mt_cmd layout drifted");
static_assert(sizeof(mt_state) == 2400, "mt_state layout drifted");
static_assert(sizeof(MtHostApi) == 40, "MtHostApi layout drifted");
#endif
