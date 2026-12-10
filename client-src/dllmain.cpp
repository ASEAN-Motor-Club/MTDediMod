// MotorTownClientMods — the client-side game-thread host for mt_overlay.dll.
//
// Why this exists: the overlay (Rust, egui) used to talk to the game through
// Lua — two named pipes, one JSON line each way, a 50 ms blocking round trip on
// the game thread, 20 times a second even when nothing was on screen. This mod
// replaces that path: the overlay calls a C function, the call lands in a
// queue, and an engine-tick callback runs the action on the game thread. The
// idle cost is one atomic load per frame.
//
// Layering (see client-src/mt_client_api.h):
//   overlay → enqueue/read_state/set_flags   (any thread, no UObjects)
//   tick    → drain → ProcessEvent           (game thread only)
//
// Deliberately NOT the server mod: this target has its own translation units
// and never imports src/. The server's dllmain.cpp starts LuaHttpServer and
// registers server gameplay hooks; none of that may reach a player machine.
//
// Every step logs at Verbose. The client package ships with
// MT_CLIENT_VERBOSE_LOG defined (CMakeLists) so a test run produces a full
// trace; flip it off for a release build once the path is proven.

#define NOMINMAX
#include <windows.h>
// UEPseudo/UE4SS use qualified names that the Windows SDK defines as macros;
// include <windows.h> first, then drop the collisions before any UE4SS header
// is parsed or Hooks.hpp → UObjectArray.hpp fails to compile.
#ifdef InterlockedCompareExchangePointer
#undef InterlockedCompareExchangePointer
#endif
#ifdef MemoryBarrier
#undef MemoryBarrier
#endif
#ifdef max
#undef max
#endif
#ifdef min
#undef min
#endif

#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include <DynamicOutput/DynamicOutput.hpp>
#include <Helpers/String.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#include <Mod/CppUserModBase.hpp>
#include <UE4SSProgram.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/FString.hpp>
#include <Unreal/Hooks.hpp>
#include <Unreal/UEngine.hpp>
#include <Unreal/UFunction.hpp>
#include <Unreal/Core/Containers/Array.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>

#include "mt_client_api.h"

using namespace RC;
using namespace RC::Unreal;

namespace
{
    constexpr auto kModName = STR("MotorTownClientMods");
    constexpr auto kModVersion = STR("0.9.0");
    constexpr uint64_t kMaxQueueDepth = 512;

    // ── logging ──────────────────────────────────────────────────────────────
    // One prefix for every line so a grep on the player's UE4SS.log finds the
    // whole story: `grep MTClient UE4SS.log`.
    // Verbose tracing is opt-in (CMake option MT_CLIENT_VERBOSE_LOG, OFF by
    // default) and always compiled out of a release build: it is the only thing
    // that would otherwise add per-command formatting to the game thread.
#if defined(MT_CLIENT_VERBOSE_LOG) && MT_CLIENT_VERBOSE_LOG
#define MTC_V(fmt, ...) Output::send<LogLevel::Verbose>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#else
#define MTC_V(...) ((void)0)
#endif
#define MTC_N(fmt, ...) Output::send<LogLevel::Normal>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#define MTC_W(fmt, ...) Output::send<LogLevel::Warning>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#define MTC_E(fmt, ...) Output::send<LogLevel::Error>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)

    // ── shared state (all of it guarded; see the threading rules below) ──────
    //
    //  queue      : producer = overlay UI thread(s) via HostEnqueue
    //               consumer = game thread inside the tick callback
    //  snapshot   : producer = game thread after each drain
    //               consumer = overlay UI thread(s) via HostReadState
    //  want flags : producer = overlay UI thread(s) via HostSetFlags
    //               consumer = game thread (applied once per change)
    //
    // No lock is ever held while calling into the engine: the drain swaps the
    // vector out, releases the mutex, and only then runs the commands.
    std::mutex g_queue_mutex;
    std::vector<mt_cmd> g_queue;
    std::atomic<bool> g_has_work{false};

    std::mutex g_state_mutex;
    mt_state g_state{};

    std::atomic<uint32_t> g_want_flags{0};
    std::atomic<uint32_t> g_applied_flags{0};

    std::atomic<uint32_t> g_cmd_seq{0};
    std::atomic<uint64_t> g_ticks{0};
    std::atomic<uint64_t> g_commands_run{0};
    std::atomic<uint64_t> g_commands_failed{0};
    std::atomic<bool> g_overlay_attached{false};
    std::atomic<bool> g_tick_registered{false};

    Hook::GlobalCallbackId g_tick_callback_id = Hook::ERROR_ID;
    HMODULE g_overlay_module = nullptr;
    mt_overlay_open_url_fn g_overlay_open_url = nullptr;

    // ── small helpers ────────────────────────────────────────────────────────
    // fmt cannot print a void* directly and fmt::ptr drags in a header this TU
    // does not otherwise need; a hex cast reads the same in a log.
    auto ptr_of(const void* p) -> uintptr_t { return reinterpret_cast<uintptr_t>(p); }

    auto copy_into(char* dst, size_t cap, const char* src) -> void
    {
        if (!dst || cap == 0) return;
        if (!src)
        {
            dst[0] = '\0';
            return;
        }
        std::strncpy(dst, src, cap - 1);
        dst[cap - 1] = '\0';
    }

    [[maybe_unused]] auto read_string_prop(UObject* obj, const TCHAR* name) -> std::wstring
    {
        if (!obj) return {};
        auto* prop = obj->GetPropertyByNameInChain(name);
        if (!prop) return {};
        auto* value = prop->ContainerPtrToValuePtr<FString>(obj);
        if (!value) return {};
        const auto& chars = value->GetCharArray();
        if (!chars.GetData() || chars.Num() <= 0) return {};
        return std::wstring(chars.GetData(), static_cast<size_t>(chars.Num() - 1));
    }

    auto read_object_prop(UObject* obj, const TCHAR* name) -> UObject*
    {
        if (!obj) return nullptr;
        auto* prop = static_cast<FObjectProperty*>(obj->GetPropertyByNameInChain(name));
        if (!prop) return nullptr;
        auto* slot = prop->ContainerPtrToValuePtr<UObject*>(obj);
        return slot ? *slot : nullptr;
    }

    auto class_name_of(UObject* obj) -> std::wstring
    {
        if (!obj) return {};
        auto* cls = obj->GetClassPrivate();
        return cls ? cls->GetFullName() : std::wstring{};
    }

    auto class_is(UObject* obj, const wchar_t* needle) -> bool
    {
        return obj && class_name_of(obj).find(needle) != std::wstring::npos;
    }

    // The local player's controller, reached by walking engine-owned pointers:
    //
    //   engine -> GameViewport -> World -> OwningGameInstance
    //          -> LocalPlayers[0] -> PlayerController
    //
    // Never by object search: UObjectGlobals::FindFirstOf walks the whole
    // GUObjectArray (~110 ms over 1.16M objects once a match is late in the
    // array) and this runs on the game thread for every command and every
    // cursor change. Five property reads, no scan, no caching: a reconnect or
    // map change invalidates the pointers and keeping one is how a mod crashes.
    auto resolve_local_pc(UEngine* engine) -> UObject*
    {
        if (!engine)
        {
            MTC_W("resolve_local_pc: no engine pointer on this tick");
            return nullptr;
        }

        UObject* viewport = read_object_prop(engine, STR("GameViewport"));
        if (!viewport)
        {
            MTC_W("resolve_local_pc: engine has no GameViewport yet");
            return nullptr;
        }

        UObject* world = read_object_prop(viewport, STR("World"));
        if (!world)
        {
            MTC_V("resolve_local_pc: viewport has no World yet");
            return nullptr;
        }

        UObject* game_instance = read_object_prop(world, STR("OwningGameInstance"));
        if (!game_instance)
        {
            MTC_V("resolve_local_pc: world has no OwningGameInstance yet");
            return nullptr;
        }

        auto* players_prop =
            static_cast<FArrayProperty*>(game_instance->GetPropertyByNameInChain(STR("LocalPlayers")));
        if (!players_prop)
        {
            MTC_W("resolve_local_pc: GameInstance has no LocalPlayers property");
            return nullptr;
        }
        auto* players = players_prop->ContainerPtrToValuePtr<TArray<UObject*>>(game_instance);
        if (!players || players->Num() <= 0)
        {
            MTC_V("resolve_local_pc: LocalPlayers is empty");
            return nullptr;
        }

        UObject* local_player = (*players)[0];
        if (!local_player)
        {
            MTC_V("resolve_local_pc: LocalPlayers[0] is null");
            return nullptr;
        }

        UObject* pc = read_object_prop(local_player, STR("PlayerController"));
        if (!pc)
        {
            MTC_V("resolve_local_pc: LocalPlayer has no PlayerController yet");
            return nullptr;
        }
        if (!class_is(pc, STR("MotorTownPlayerController")))
        {
            MTC_W("resolve_local_pc: controller is not a MotorTownPlayerController ({})",
                  class_name_of(pc));
            return nullptr;
        }

        MTC_V("resolve_local_pc: -> 0x{:x}", ptr_of(pc));
        return pc;
    }

    // ── game actions (game thread only) ──────────────────────────────────────
    //
    // /tp and emotes are chat commands, exactly as the Lua bridge sent them:
    // PC:ServerSendChat(text, 0). One RPC, no reflection beyond the lookup.
    auto send_chat_line(const std::string& text, UEngine* engine) -> bool
    {
        MTC_V("send_chat_line: '{}'", to_wstring(text));

        UObject* pc = resolve_local_pc(engine);
        if (!pc)
        {
            MTC_W("send_chat_line: no local player controller, dropping '{}'", to_wstring(text));
            return false;
        }

        UFunction* fn = pc->GetFunctionByNameInChain(STR("ServerSendChat"));
        if (!fn)
        {
            MTC_W("send_chat_line: ServerSendChat not found on {}", class_name_of(pc));
            return false;
        }

        // (FString Message, EMTChatCategory Category) — Category is 0 = normal
        // chat, the same value the Lua bridge passed. The struct keeps the
        // 8-byte alignment of FString and leaves the enum byte zeroed.
        struct ServerSendChatParams
        {
            FString Message;
            uint8_t Category;
            uint8_t pad[7];
        };

        alignas(16) ServerSendChatParams params{};
        params.Message = FString(to_wstring(text));
        params.Category = 0;

        MTC_V("send_chat_line: ProcessEvent ServerSendChat fn=0x{:x} len={}", ptr_of(fn), text.size());
        pc->ProcessEvent(fn, &params);
        MTC_V("send_chat_line: returned");
        return true;
    }

    // The game hides the cursor while driving; a menu needs it back.
    auto apply_cursor_visible(bool visible, UEngine* engine) -> void
    {
        UObject* pc = resolve_local_pc(engine);
        if (!pc)
        {
            MTC_V("apply_cursor_visible({}): no PC", visible);
            return;
        }
        auto* prop = static_cast<FBoolProperty*>(pc->GetPropertyByNameInChain(STR("bShowMouseCursor")));
        if (!prop)
        {
            MTC_W("apply_cursor_visible: bShowMouseCursor not found on {}", class_name_of(pc));
            return;
        }
        const bool before = prop->GetPropertyValueInContainer(pc);
        prop->SetPropertyValueInContainer(pc, visible);
        MTC_V("apply_cursor_visible: {} -> {} (was {})", visible, visible, before);
    }

    auto run_command(const mt_cmd& cmd, UEngine* engine) -> bool
    {
        switch (cmd.kind)
        {
        case MT_CMD_TELEPORT:
        {
            const std::string line = std::string("/tp ") + cmd.str;
            MTC_V("cmd #{} TELEPORT '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(line, engine);
        }
        case MT_CMD_EMOTE:
            MTC_V("cmd #{} EMOTE '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(cmd.str, engine);
        case MT_CMD_CHAT:
#ifdef MT_CLIENT_ADMIN
            MTC_V("cmd #{} CHAT '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(cmd.str, engine);
#else
            MTC_W("cmd #{} CHAT rejected: player build", cmd.seq);
            return false;
#endif
        default:
            // Phases 2/2b/3/4 land here one command at a time.
            MTC_W("cmd #{} kind {} not implemented yet", cmd.seq, cmd.kind);
            return false;
        }
    }

    // ── host API (any thread) ────────────────────────────────────────────────
    auto host_enqueue(const mt_cmd* cmd) -> int
    {
        if (!cmd) return -1;
        if (cmd->kind == 0 || cmd->kind > MT_CMD_LUA_EVENT) return -1;

        mt_cmd copy = *cmd;
        copy.str[sizeof(copy.str) - 1] = '\0';
        copy.seq = ++g_cmd_seq;

        {
            std::lock_guard<std::mutex> lock(g_queue_mutex);
            if (g_queue.size() >= kMaxQueueDepth)
            {
                MTC_W("host_enqueue: queue full ({}), dropping kind {}", g_queue.size(), copy.kind);
                return -1;
            }
            g_queue.push_back(copy);
        }
        g_has_work.store(true, std::memory_order_release);

        // Never log the payload of MT_CMD_LUA_EVENT: its URL carries #token=.
        if (copy.kind == MT_CMD_LUA_EVENT)
        {
            MTC_V("host_enqueue: #{} kind {} (payload suppressed)", copy.seq, copy.kind);
        }
        else if (copy.kind == MT_CMD_TELEPORT || copy.kind == MT_CMD_EMOTE || copy.kind == MT_CMD_CHAT)
        {
            MTC_V("host_enqueue: #{} kind {} '{}'", copy.seq, copy.kind, to_wstring(copy.str));
        }
        else
        {
            MTC_V("host_enqueue: #{} kind {} num {}", copy.seq, copy.kind, copy.num);
        }
        return 0;
    }

    auto host_read_state(mt_state* out) -> void
    {
        if (!out) return;
        std::lock_guard<std::mutex> lock(g_state_mutex);
        *out = g_state;
    }

    auto host_set_flags(uint32_t flags) -> void
    {
        const uint32_t before = g_want_flags.exchange(flags, std::memory_order_acq_rel);
        if (before != flags)
        {
            MTC_V("host_set_flags: 0x{:x} -> 0x{:x}", before, flags);
        }
    }

    MtHostApi g_host_api{
        MT_API_VERSION,
        static_cast<uint32_t>(sizeof(mt_state)),
        static_cast<uint32_t>(sizeof(mt_cmd)),
        0,
        &host_enqueue,
        &host_read_state,
        &host_set_flags,
    };

    // ── game thread ──────────────────────────────────────────────────────────
    auto drain_once(UEngine* engine) -> void
    {
        std::vector<mt_cmd> batch;
        {
            std::lock_guard<std::mutex> lock(g_queue_mutex);
            batch.swap(g_queue);
            // A producer may have pushed while we held the lock only after the
            // swap; the flag is re-set by that producer, so clearing here is safe.
            g_has_work.store(false, std::memory_order_release);
        }
        if (batch.empty()) return;

        MTC_V("drain: {} command(s) on tick {}", batch.size(), g_ticks.load());

        for (const auto& cmd : batch)
        {
            try
            {
                if (run_command(cmd, engine))
                {
                    g_commands_run.fetch_add(1);
                }
                else
                {
                    g_commands_failed.fetch_add(1);
                }
            }
            catch (const std::exception& e)
            {
                g_commands_failed.fetch_add(1);
                MTC_E("drain: cmd #{} kind {} threw: {}", cmd.seq, cmd.kind, to_wstring(e.what()));
            }
            catch (...)
            {
                g_commands_failed.fetch_add(1);
                MTC_E("drain: cmd #{} kind {} threw a non-std exception", cmd.seq, cmd.kind);
            }
        }
    }

    auto apply_want_flags(UEngine* engine) -> void
    {
        const uint32_t want = g_want_flags.load(std::memory_order_acquire);
        if (want == g_applied_flags.load(std::memory_order_relaxed)) return;

        g_applied_flags.store(want, std::memory_order_relaxed);
        MTC_V("apply_want_flags: 0x{:x} (visible={} aim={})", want, (want & MT_WANT_VISIBLE) != 0, (want & MT_WANT_AIM) != 0);

        // bShowMouseCursor only when the visible bit actually changed, so a
        // panel that stays open does not re-resolve the controller every frame.
        if ((want & MT_WANT_VISIBLE) != 0)
        {
            apply_cursor_visible(true, engine);
        }
        else
        {
            apply_cursor_visible(false, engine);
        }

        // MT_WANT_AIM drives the 100 ms aim trace in phase 2b.
    }

    auto on_engine_tick(Hook::TCallbackIterationData<void>&, UEngine* engine, float, bool) -> void
    {
        // Idle cost: one atomic load. The pipe poll that still serves settings,
        // identity and the aim meter lives in Lua until phases 2/2b/5 are done.
        g_ticks.fetch_add(1, std::memory_order_relaxed);
        if (g_has_work.load(std::memory_order_acquire))
        {
            drain_once(engine);
        }
        apply_want_flags(engine);
    }

    auto register_tick_callback() -> void
    {
        if (g_tick_registered.exchange(true)) return;

        MTC_V("register_tick_callback: registering engine tick pre-callback");

        Hook::FCallbackOptions options{};
        options.bOnce = false;
        options.bReadonly = true;
        options.OwnerModName = kModName;
        options.HookName = STR("ClientCommandDrain");

        g_tick_callback_id = Hook::RegisterEngineTickPreCallback(&on_engine_tick, options);
        if (g_tick_callback_id == Hook::ERROR_ID)
        {
            g_tick_registered.store(false);
            MTC_E("register_tick_callback: FAILED (ERROR_ID) — the direct command path is dead, "
                  "the overlay falls back to the Lua pipe");
            return;
        }
        MTC_N("engine tick hook registered, callback id {}", g_tick_callback_id);
    }

    // ── overlay loading ──────────────────────────────────────────────────────
    auto load_overlay() -> bool
    {
        // Every UE4SS C++ mod is called main.dll, so the overlay cannot find us
        // by module name: the host loads the overlay and hands it the table.
        std::wstring path{UE4SSProgram::get_program().get_mods_directory()};
        path += STR("/MotorTownClientMod/overlay/mt_overlay.dll");
        MTC_V("load_overlay: path '{}'", path);

        g_overlay_module = LoadLibraryW(path.c_str());
        if (!g_overlay_module)
        {
            const DWORD err = GetLastError();
            MTC_W("load_overlay: LoadLibraryW failed (error {}), overlay stays Lua-driven", err);
            return false;
        }
        MTC_V("load_overlay: module 0x{:x}", ptr_of(g_overlay_module));

        auto attach = reinterpret_cast<mt_overlay_attach_fn>(
            GetProcAddress(g_overlay_module, "mt_overlay_attach"));
        if (!attach)
        {
            MTC_E("load_overlay: mt_overlay.dll has no mt_overlay_attach export (stale DLL?)");
            return false;
        }
        g_overlay_open_url = reinterpret_cast<mt_overlay_open_url_fn>(
            GetProcAddress(g_overlay_module, "mt_overlay_open_url"));
        MTC_V("load_overlay: exports resolved (open_url={})",
              g_overlay_open_url ? STR("yes") : STR("no"));

        const uint32_t dll_version = attach(&g_host_api);
        MTC_V("load_overlay: mt_overlay_attach returned api_version {}", dll_version);
        if (dll_version != MT_API_VERSION)
        {
            MTC_E("load_overlay: API mismatch (dll {} != host {}), not using the direct path",
                  dll_version, MT_API_VERSION);
            return false;
        }

        g_overlay_attached.store(true);
        MTC_N("overlay attached (api {}), direct command path active", dll_version);
        return true;
    }

    // ── state snapshot ───────────────────────────────────────────────────────
    auto publish_state() -> void
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        const uint32_t seq = g_state.seq + 1;
        g_state.seq = seq;
        // Phase 1 publishes nothing beyond the sequence: settings, identity and
        // the aim sample are still Lua-driven through the pipe.
        MTC_V("publish_state: seq {}", seq);
    }
} // namespace

// ── the mod ──────────────────────────────────────────────────────────────────
class MotorTownClientMods : public CppUserModBase
{
public:
    MotorTownClientMods() : CppUserModBase()
    {
        ModName = kModName;
        ModVersion = kModVersion;
        ModDescription = STR("In-process host for the MotorTownClientMod egui overlay");
        ModAuthors = STR("ASEAN Motor Club");

        MTC_N("{} v{} constructed", kModName, kModVersion);
    }

    ~MotorTownClientMods() override
    {
        MTC_N("~MotorTownClientMods: shutting down");
        if (g_tick_registered.exchange(false) && g_tick_callback_id != Hook::ERROR_ID)
        {
            Hook::UnregisterCallback(g_tick_callback_id);
            MTC_V("~MotorTownClientMods: tick callback {} unregistered", g_tick_callback_id);
            g_tick_callback_id = Hook::ERROR_ID;
        }
    }

    auto on_unreal_init() -> void override
    {
        // Deliberately no Output::DefaultTargets::set_default_log_level here:
        // that is a process-wide switch and would turn on verbose output for
        // every other UE4SS mod (and its file writes) in player builds too.
        // Verbose lines of this mod exist only when it was compiled with
        // MT_CLIENT_VERBOSE_LOG.
#ifdef MT_CLIENT_VERBOSE_LOG
        MTC_V("verbose tracing compiled in (MT_CLIENT_VERBOSE_LOG)");
#endif
        MTC_N("on_unreal_init: registering tick hook");
        register_tick_callback();

        MTC_N("on_unreal_init: loading overlay");
        const bool attached = load_overlay();
        if (!attached)
        {
            MTC_W("on_unreal_init: overlay not attached; Lua keeps the pipe path");
        }
        MTC_V("on_unreal_init: done (attached={})", attached);
    }

    auto on_lua_start(StringViewType mod_name,
                      LuaMadeSimple::Lua& lua,
                      LuaMadeSimple::Lua& main_lua,
                      LuaMadeSimple::Lua& async_lua,
                      LuaMadeSimple::Lua* hook_lua) -> void override
    {
        (void)lua;
        (void)async_lua;
        (void)hook_lua;

        // Register only into MotorTownClientMod's state: UE4SS calls this for
        // every Lua mod, and the table must land where OverlayBridge.lua runs.
        // No static latch, because a hot reload creates a fresh Lua state and
        // a one-shot registration would leave it without MTClient — the bridge
        // then silently falls back to the pipe.
        if (mod_name != STR("MotorTownClientMod"))
        {
            MTC_V("on_lua_start: mod '{}' is not MotorTownClientMod, skipping", mod_name);
            return;
        }

        MTC_V("on_lua_start: mod '{}', registering MTClient", mod_name);

        auto table = main_lua.prepare_new_table();
        table.add_pair("OverlayActive", [](const LuaMadeSimple::Lua& state) -> int {
            const bool active = g_overlay_attached.load();
            MTC_V("MTClient.OverlayActive() -> {}", active);
            state.set_bool(active);
            return 1;
        });
        table.add_pair("ApiVersion", [](const LuaMadeSimple::Lua& state) -> int {
            state.set_integer(static_cast<int64_t>(MT_API_VERSION));
            return 1;
        });
        table.add_pair("HostApiVersion", [](const LuaMadeSimple::Lua& state) -> int {
            state.set_integer(static_cast<int64_t>(g_host_api.api_version));
            return 1;
        });
        table.add_pair("Enqueue", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.Enqueue(kind, str, num) — for Lua code that wants the
            // direct path without going through the overlay.
            if (state.get_stack_size() < 4)
            {
                state.throw_error("MTClient.Enqueue(kind, str, num)");
                return 0;
            }
            mt_cmd cmd{};
            cmd.kind = static_cast<uint32_t>(state.get_integer(1));
            copy_into(cmd.str, sizeof(cmd.str), std::string(state.get_string(2)).c_str());
            cmd.num = state.get_number(3);
            const int rc = host_enqueue(&cmd);
            MTC_V("MTClient.Enqueue(kind={}) -> {}", cmd.kind, rc);
            state.set_bool(rc == 0);
            return 1;
        });
        table.add_pair("Stats", [](const LuaMadeSimple::Lua& state) -> int {
            auto out = state.prepare_new_table();
            out.add_pair("ticks", static_cast<long long>(g_ticks.load()));
            out.add_pair("commands_run", static_cast<long long>(g_commands_run.load()));
            out.add_pair("commands_failed", static_cast<long long>(g_commands_failed.load()));
            out.add_pair("queued", static_cast<int>(g_has_work.load() ? 1 : 0));
            out.make_global("MTClientStats");
            state.set_bool(true);
            return 1;
        });
        table.make_global("MTClient");

        MTC_N("MTClient table registered in the Lua globals");
    }

    auto on_update() -> void override
    {
        // Intentionally empty: everything happens in the tick callback. This
        // hook exists so the mod is visibly alive in a stack dump.
    }
};

// UE4SS C++ mod entry points.
extern "C"
{
    __declspec(dllexport) CppUserModBase* start_mod()
    {
        return new MotorTownClientMods();
    }

    __declspec(dllexport) void uninstall_mod(CppUserModBase* mod)
    {
        delete mod;
    }
}
