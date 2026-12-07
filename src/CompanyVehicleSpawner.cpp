#include "CompanyVehicleSpawner.h"

// UE4SS/Unreal headers must be parsed before windows.h: windows.h defines
// min/max as macros, which breaks std::numeric_limits<T>::max().
#include <DynamicOutput/DynamicOutput.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/AActor.hpp>
#include <Unreal/UClass.hpp>
#include <Unreal/UFunction.hpp>
#include <Unreal/UScriptStruct.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/CoreUObject/UObject/UnrealType.hpp>
#include <Unreal/UnrealCoreStructs.hpp>
#include <Unreal/Rotator.hpp>
#include <Unreal/World.hpp>
#include <Unreal/Core/Containers/ScriptArray.hpp>
#include <Unreal/Core/HAL/UnrealMemory.hpp>
#include "PropertyCache.h"

#pragma push_macro("check")
#undef check
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#pragma pop_macro("check")

#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <format>
#include <string>
#include <unordered_map>
#include <vector>

using namespace RC;
using namespace RC::Unreal;

namespace
{
    using BuildSpawnParamsFn = void* (__fastcall*)(
        void* outSpawnParams,
        void* worldContext,
        const void* ownVehicle,
        const void* partsTArray);

    struct alignas(8) EmptyActorSet
    {
        uint64_t data = 0;         // +0x00
        uint64_t numMax = 0;       // +0x08
        uint64_t inlineBits[2]{};  // +0x10
        uint64_t alloc = 0;        // +0x20
        int32_t  numBits = 0;      // +0x28
        int32_t  maxBits = 0x80;   // +0x2C
        int32_t  firstFree = -1;   // +0x30
        int32_t  numFree = 0;      // +0x34
        uint64_t pad = 0;          // +0x38
        uint64_t hash = 0;         // +0x40
        int32_t  hashSize = 0;     // +0x48
        int32_t  pad2 = 0;         // +0x4C
    };
    static_assert(sizeof(EmptyActorSet) == 0x50, "EmptyActorSet must be 0x50 bytes");

    using SpawnVehicleInternalFn = void(__fastcall*)(
        void* pc,
        const void* spawnParams,
        uint8_t spawnMode,
        void* instigatorPC,
        uint8_t bNotifyClient,
        const void* ignoredActorsSet);
    using HandoverToAIFn = void(__fastcall*)(void* companySystem, void* vehicleActor);
    using IsAdminCheckFn = uint8_t(__fastcall*)(void* pc);

    struct RawTArrayView
    {
        void* Data = nullptr;
        int32_t Num = 0;
        int32_t Max = 0;
    };

    struct OwnVehicleMeta
    {
        float condition = 0.0f;
        float fuel = 0.0f;
        const uint8_t* raw = nullptr;
    };

    std::atomic<bool> g_ready{false};
    uintptr_t g_module_base = 0;
    BuildSpawnParamsFn g_build_spawn_params = nullptr;
    SpawnVehicleInternalFn g_spawn_vehicle_internal = nullptr;
    HandoverToAIFn g_handover_to_ai = nullptr;
    uint8_t* g_is_admin_check = nullptr;
    uint32_t g_admin_auth_offset = 0;
    std::string g_init_error;

    UObject* g_helper_pc = nullptr;
    UObject* g_helper_ps = nullptr;
    UWorld* g_helper_world = nullptr;

    bool get_main_text_section(uint8_t** base_out, uint8_t** text_out, size_t* text_size_out)
    {
        HMODULE mod = GetModuleHandleW(nullptr);
        if (!mod) return false;
        auto* base = reinterpret_cast<uint8_t*>(mod);
        auto* dos = reinterpret_cast<IMAGE_DOS_HEADER*>(base);
        if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
        auto* nt = reinterpret_cast<IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
        if (nt->Signature != IMAGE_NT_SIGNATURE) return false;
        auto* sec = IMAGE_FIRST_SECTION(nt);
        for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i)
        {
            if (memcmp(sec[i].Name, ".text", 5) == 0)
            {
                *base_out = base;
                *text_out = base + sec[i].VirtualAddress;
                *text_size_out = sec[i].Misc.VirtualSize;
                return true;
            }
        }
        return false;
    }

    std::vector<uint8_t*> scan_aob(const uint8_t* start, size_t len, const uint8_t* pat, const char* mask)
    {
        std::vector<uint8_t*> hits;
        size_t plen = strlen(mask);
        if (plen == 0 || plen > len) return hits;
        size_t end = len - plen;
        for (size_t i = 0; i <= end; ++i)
        {
            bool ok = true;
            for (size_t j = 0; j < plen; ++j)
            {
                if (mask[j] == 'x' && start[i + j] != pat[j])
                {
                    ok = false;
                    break;
                }
            }
            if (ok) hits.push_back(const_cast<uint8_t*>(start + i));
        }
        return hits;
    }

    // SEH-only POD helpers: compiled with /EHa, no C++ objects with destructors inside __try.
    __declspec(noinline) bool seh_write_admin_auth(void* pc, uint32_t offset, int32_t value)
    {
        __try
        {
            auto* ptr = reinterpret_cast<int32_t*>(static_cast<uint8_t*>(pc) + offset);
            *ptr = value;
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_call_build_spawn_params(
        BuildSpawnParamsFn fn,
        void* outSpawnParams,
        void* worldContext,
        const void* ownVehicle,
        const void* partsTArray)
    {
        __try
        {
            fn(outSpawnParams, worldContext, ownVehicle, partsTArray);
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_ensure_role_authority(void* pc, uint8_t* beforeOut, uint8_t* afterOut)
    {
        __try
        {
            auto* rolePtr = static_cast<uint8_t*>(pc) + 0x170;
            *beforeOut = *rolePtr;
            if (*rolePtr != 3)
            {
                *rolePtr = 3;
            }
            *afterOut = *rolePtr;
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_read_gamestate_limits(
        void* world,
        void** gsOut,
        uint8_t* bLimitOut,
        int32_t* maxCorpOut,
        int32_t* maxTotalCorpOut)
    {
        __try
        {
            void* gs = *reinterpret_cast<void**>(static_cast<uint8_t*>(world) + 0x160);
            *gsOut = gs;
            if (gs)
            {
                *bLimitOut = *(static_cast<uint8_t*>(gs) + 0x78c);
                *maxCorpOut = *reinterpret_cast<int32_t*>(static_cast<uint8_t*>(gs) + 0x798);
                *maxTotalCorpOut = *reinterpret_cast<int32_t*>(static_cast<uint8_t*>(gs) + 0x79c);
            }
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_call_spawn_vehicle_internal(
        SpawnVehicleInternalFn fn,
        void* pc,
        const void* spawnParams,
        uint8_t spawnMode,
        void* instigatorPC,
        uint8_t bNotifyClient,
        const void* ignoredActorsSet)
    {
        __try
        {
            fn(pc, spawnParams, spawnMode, instigatorPC, bNotifyClient, ignoredActorsSet);
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_call_is_admin_check(
        IsAdminCheckFn fn,
        void* pc,
        uint8_t* outResult)
    {
        __try
        {
            *outResult = fn(pc);
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    __declspec(noinline) bool seh_call_handover_to_ai(
        HandoverToAIFn fn,
        void* companySystem,
        void* vehicleActor)
    {
        __try
        {
            fn(companySystem, vehicleActor);
            return true;
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return false;
        }
    }

    bool IsLiveUObject(UObject* obj)
    {
        if (!obj) return false;
        if (obj->HasAnyFlags(static_cast<EObjectFlags>(RF_ClassDefaultObject | RF_BeginDestroyed | RF_FinishDestroyed)))
        {
            return false;
        }
        if (obj->HasAnyInternalFlags(EInternalObjectFlags::PendingKill | EInternalObjectFlags::Unreachable))
        {
            return false;
        }
        return true;
    }

    std::string FormatGuidHex(const FGuid& g)
    {
        return std::format(
            "{:08X}{:08X}{:08X}{:08X}",
            static_cast<uint32_t>(g.A),
            static_cast<uint32_t>(g.B),
            static_cast<uint32_t>(g.C),
            static_cast<uint32_t>(g.D));
    }

    bool ParseGuidHex(const std::string& input, FGuid& out)
    {
        std::string hex;
        hex.reserve(32);
        for (char c : input)
        {
            if (c == '-') continue;
            if (!std::isxdigit(static_cast<unsigned char>(c))) return false;
            hex.push_back(c);
        }
        if (hex.size() != 32) return false;

        uint32_t parts[4]{};
        for (int i = 0; i < 4; ++i)
        {
            std::string chunk = hex.substr(i * 8, 8);
            char* endp = nullptr;
            unsigned long val = std::strtoul(chunk.c_str(), &endp, 16);
            if (endp != chunk.c_str() + 8) return false;
            parts[i] = static_cast<uint32_t>(val);
        }
        out = FGuid(parts[0], parts[1], parts[2], parts[3]);
        return true;
    }

    std::string ReadFStringUtf8(const FString* fs)
    {
        if (!fs) return {};
        const auto& arr = fs->GetCharArray();
        if (arr.Num() <= 0 || !arr.GetData()) return {};
        return to_string(arr.GetData());
    }

    bool SetObjectBoolProp(UObject* obj, const wchar_t* name, bool value)
    {
        auto* prop = static_cast<FBoolProperty*>(PropertyCache::GetObjectProp(obj, name));
        if (!prop) return false;
        prop->SetPropertyValueInContainer(obj, value);
        return true;
    }

    UObject* FindCompanySystem(UWorld** worldOut)
    {
        std::vector<UObject*> systems;
        UObjectGlobals::FindAllOf(STR("MTCompanySystem"), systems);
        for (UObject* sys : systems)
        {
            if (!IsLiveUObject(sys)) continue;
            UWorld* world = sys->GetWorld();
            if (!world || !IsLiveUObject(world)) continue;
            if (worldOut) *worldOut = world;
            return sys;
        }
        return nullptr;
    }

    bool EnsureHelperPC(UWorld* world, UObject* outerLevel, std::string& errOut)
    {
        if (!world || !IsLiveUObject(world) || !outerLevel || !IsLiveUObject(outerLevel))
        {
            errOut = "Invalid UWorld or outerLevel";
            return false;
        }

        if (g_helper_world == world && IsLiveUObject(g_helper_pc) && IsLiveUObject(g_helper_ps))
        {
            SetObjectBoolProp(g_helper_pc, STR("bReplicates"), false);
            if (auto* roleProp = PropertyCache::GetObjectProp(g_helper_pc, STR("Role")))
            {
                *roleProp->ContainerPtrToValuePtr<uint8_t>(g_helper_pc) = 3; // ROLE_Authority
            }
            if (auto* remProp = PropertyCache::GetObjectProp(g_helper_pc, STR("RemoteRole")))
            {
                *remProp->ContainerPtrToValuePtr<uint8_t>(g_helper_pc) = 0; // ROLE_None
            }
            SetObjectBoolProp(g_helper_ps, STR("bReplicates"), false);
            SetObjectBoolProp(g_helper_ps, STR("bIsAdmin"), true);
            if (auto* psProp = PropertyCache::GetObjectProp(g_helper_pc, STR("PlayerState")))
            {
                auto** psSlot = psProp->ContainerPtrToValuePtr<UObject*>(g_helper_pc);
                if (psSlot) *psSlot = g_helper_ps;
            }
            if (!seh_write_admin_auth(g_helper_pc, g_admin_auth_offset, 2))
            {
                errOut = "Failed writing admin_auth_offset on cached helperPC";
                return false;
            }
            return true;
        }

        g_helper_pc = nullptr;
        g_helper_ps = nullptr;
        g_helper_world = nullptr;

        UClass* pcClass = UObjectGlobals::StaticFindObject<UClass*>(
            nullptr, nullptr, STR("/Script/MotorTown.MotorTownPlayerController"));
        UClass* psClass = UObjectGlobals::StaticFindObject<UClass*>(
            nullptr, nullptr, STR("/Script/MotorTown.MotorTownPlayerState"));
        if (!pcClass || !psClass)
        {
            errOut = "Failed to find MotorTownPlayerController or MotorTownPlayerState UClass";
            return false;
        }

        UObject* spawned = UObjectGlobals::NewObject<UObject>(outerLevel, pcClass);
        if (!spawned || !IsLiveUObject(spawned))
        {
            errOut = "NewObject(outerLevel, MotorTownPlayerController) failed";
            return false;
        }

        if (spawned->GetWorld() != world)
        {
            errOut = "NewObject helperPC->GetWorld() != UWorld";
            return false;
        }

        SetObjectBoolProp(spawned, STR("bReplicates"), false);
        if (auto* roleProp = PropertyCache::GetObjectProp(spawned, STR("Role")))
        {
            *roleProp->ContainerPtrToValuePtr<uint8_t>(spawned) = 3; // ROLE_Authority
        }
        if (auto* remProp = PropertyCache::GetObjectProp(spawned, STR("RemoteRole")))
        {
            *remProp->ContainerPtrToValuePtr<uint8_t>(spawned) = 0; // ROLE_None
        }

        UObject* ps = UObjectGlobals::NewObject<UObject>(spawned, psClass);
        if (!ps || !IsLiveUObject(ps))
        {
            errOut = "NewObject(MotorTownPlayerState) failed";
            return false;
        }

        SetObjectBoolProp(ps, STR("bReplicates"), false);
        SetObjectBoolProp(ps, STR("bIsAdmin"), true);

        auto* psProp = PropertyCache::GetObjectProp(spawned, STR("PlayerState"));
        if (!psProp)
        {
            errOut = "PlayerState property not found on MotorTownPlayerController";
            return false;
        }
        auto** psSlot = psProp->ContainerPtrToValuePtr<UObject*>(spawned);
        if (!psSlot)
        {
            errOut = "PlayerState ContainerPtrToValuePtr failed";
            return false;
        }
        *psSlot = ps;

        if (!seh_write_admin_auth(spawned, g_admin_auth_offset, 2))
        {
            errOut = "Failed writing admin_auth_offset on newly constructed helperPC";
            return false;
        }

        uint8_t adminOk = 0;
        if (!seh_call_is_admin_check(reinterpret_cast<IsAdminCheckFn>(g_is_admin_check), spawned, &adminOk) || adminOk == 0)
        {
            errOut = std::format("IsAdminCheck(helperPC) returned {}", static_cast<int>(adminOk));
            return false;
        }

        uint8_t roleBefore = 0, roleAfter = 0;
        seh_ensure_role_authority(spawned, &roleBefore, &roleAfter);

        g_helper_pc = spawned;
        g_helper_ps = ps;
        g_helper_world = world;

        Output::send<LogLevel::Normal>(
            STR("[CompanyVehicleSpawner] Created NewObject helperPC={} helperPS={} IsAdminCheck=1 role={}->{}\n"),
            spawned->GetName(),
            ps->GetName(),
            roleBefore,
            roleAfter);
        return true;
    }

    int PushSpawnError(lua_State* L, const std::string& msg, bool alreadySpawned = false, int64_t vehicleId = 0)
    {
        lua_createtable(L, 0, 4);
        lua_pushboolean(L, 0);
        lua_setfield(L, -2, "ok");
        lua_pushboolean(L, alreadySpawned ? 1 : 0);
        lua_setfield(L, -2, "alreadySpawned");
        lua_pushinteger(L, static_cast<lua_Integer>(vehicleId));
        lua_setfield(L, -2, "vehicleId");
        lua_pushstring(L, msg.c_str());
        lua_setfield(L, -2, "error");
        return 1;
    }
}

namespace CompanyVehicleSpawner
{
    bool Install()
    {
        g_ready.store(false, std::memory_order_release);
        g_init_error.clear();
        g_build_spawn_params = nullptr;
        g_spawn_vehicle_internal = nullptr;
        g_handover_to_ai = nullptr;
        g_is_admin_check = nullptr;
        g_admin_auth_offset = 0;

        uint8_t* base = nullptr;
        uint8_t* text = nullptr;
        size_t text_size = 0;
        if (!get_main_text_section(&base, &text, &text_size))
        {
            g_init_error = "Failed to locate main PE .text section";
            Output::send<LogLevel::Error>(STR("[CompanyVehicleSpawner] Failed to locate main PE .text section\n"));
            return false;
        }
        g_module_base = reinterpret_cast<uintptr_t>(base);

        const uint8_t spawn_internal_pat[] = {
            0x40, 0x55, 0x53, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57,
            0x48, 0x8d, 0xac, 0x24, 0xe8, 0xfd, 0xff, 0xff,
            0x48, 0x81, 0xec, 0x18, 0x03, 0x00, 0x00,
            0x48, 0x8b, 0x05, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x33, 0xc4,
            0x48, 0x89, 0x85, 0xf0, 0x01, 0x00, 0x00
        };
        const char* spawn_internal_mask = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx????xxxxxxxxxx";

        const uint8_t build_pat[] = {
            0x48, 0x89, 0x54, 0x24, 0x10, 0x55, 0x53, 0x57, 0x41, 0x54, 0x41, 0x55, 0x48, 0x8d, 0x6c, 0x24,
            0xc9, 0x48, 0x81, 0xec, 0xb0, 0x00, 0x00, 0x00, 0x49, 0x8b, 0xf9, 0x49, 0x8b, 0xd8, 0x4c, 0x8b
        };
        const char* build_mask = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx";

        const uint8_t handover_pat[] = {
            0x48, 0x89, 0x5c, 0x24, 0x08, 0x57, 0x48, 0x83, 0xec, 0x50, 0x48, 0x8b, 0xda, 0x48, 0x8b, 0xf9,
            0xe8, 0x00, 0x00, 0x00, 0x00, 0x84, 0xc0, 0x74, 0x54, 0x48, 0x85, 0xdb, 0x74, 0x4f, 0x48, 0x83,
            0xbb, 0x00, 0x00, 0x00, 0x00, 0x00, 0x75, 0x45, 0x4c, 0x8b, 0x83
        };
        const char* handover_mask = "xxxxxxxxxxxxxxxxx????xxxxxxxxxxxx????xxxxxx";

        const uint8_t admin_pat[] = {
            0x48, 0x89, 0x5c, 0x24, 0x10, 0x48, 0x89, 0x74, 0x24, 0x18, 0x57, 0x48, 0x83, 0xec, 0x20, 0x48,
            0x83, 0xb9, 0xb8, 0x02, 0x00, 0x00, 0x00, 0x48, 0x8b, 0xd9, 0x74, 0x21, 0xe8, 0x00, 0x00, 0x00,
            0x00, 0x48, 0x8b, 0xd0
        };
        const char* admin_mask = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxx????xxx";

        auto build_hits = scan_aob(text, text_size, build_pat, build_mask);
        if (build_hits.size() != 1)
        {
            g_init_error = std::format("BuildSpawnParams AOB hits={} (expected 1)", build_hits.size());
            Output::send<LogLevel::Error>(
                STR("[CompanyVehicleSpawner] BuildSpawnParams AOB hits={} (expected 1)\n"),
                build_hits.size());
            return false;
        }

        auto handover_hits = scan_aob(text, text_size, handover_pat, handover_mask);
        if (handover_hits.size() != 1)
        {
            g_init_error = std::format("HandoverToAI AOB hits={} (expected 1)", handover_hits.size());
            Output::send<LogLevel::Error>(
                STR("[CompanyVehicleSpawner] HandoverToAI AOB hits={} (expected 1)\n"),
                handover_hits.size());
            return false;
        }

        auto admin_hits = scan_aob(text, text_size, admin_pat, admin_mask);
        if (admin_hits.size() != 1)
        {
            g_init_error = std::format("IsAdminCheck AOB hits={} (expected 1)", admin_hits.size());
            Output::send<LogLevel::Error>(
                STR("[CompanyVehicleSpawner] IsAdminCheck AOB hits={} (expected 1)\n"),
                admin_hits.size());
            return false;
        }

        // Extract `cmp dword ptr [rbx + disp32], 1` (83 BB <disp32> 01) inside IsAdminCheck.
        const uint8_t* fn = admin_hits[0];
        uint32_t found_off = 0;
        for (size_t i = 0; i <= 200; ++i)
        {
            if (fn[i] == 0x83 && fn[i + 1] == 0xBB && fn[i + 6] == 0x01)
            {
                int32_t disp = 0;
                memcpy(&disp, fn + i + 2, sizeof(disp));
                if (disp >= 0x1000 && disp <= 0x4000)
                {
                    found_off = static_cast<uint32_t>(disp);
                    break;
                }
            }
        }
        if (found_off == 0)
        {
            g_init_error = "Failed to extract admin_auth_offset from IsAdminCheck";
            Output::send<LogLevel::Error>(STR("[CompanyVehicleSpawner] Failed to extract admin_auth_offset from IsAdminCheck\n"));
            return false;
        }

        auto spawn_internal_hits = scan_aob(text, text_size, spawn_internal_pat, spawn_internal_mask);
        if (spawn_internal_hits.size() != 1)
        {
            g_init_error = std::format("SpawnVehicleInternal AOB hits={} (expected 1)", spawn_internal_hits.size());
            Output::send<LogLevel::Error>(
                STR("[CompanyVehicleSpawner] SpawnVehicleInternal AOB hits={} (expected 1)\n"),
                spawn_internal_hits.size());
            return false;
        }

        g_build_spawn_params = reinterpret_cast<BuildSpawnParamsFn>(build_hits[0]);
        g_spawn_vehicle_internal = reinterpret_cast<SpawnVehicleInternalFn>(spawn_internal_hits[0]);
        g_handover_to_ai = reinterpret_cast<HandoverToAIFn>(handover_hits[0]);
        g_is_admin_check = admin_hits[0];
        g_admin_auth_offset = found_off;
        g_ready.store(true, std::memory_order_release);

        Output::send<LogLevel::Normal>(
            STR("[CompanyVehicleSpawner] Ready (BuildSpawnParams RVA=0x{:X}, SpawnVehicleInternal RVA=0x{:X}, HandoverToAI RVA=0x{:X}, IsAdminCheck RVA=0x{:X}, admin_auth_offset=0x{:X})\n"),
            reinterpret_cast<uintptr_t>(build_hits[0]) - g_module_base,
            reinterpret_cast<uintptr_t>(spawn_internal_hits[0]) - g_module_base,
            reinterpret_cast<uintptr_t>(handover_hits[0]) - g_module_base,
            reinterpret_cast<uintptr_t>(admin_hits[0]) - g_module_base,
            g_admin_auth_offset);
        return true;
    }

    void Uninstall()
    {
        g_ready.store(false, std::memory_order_release);
        g_helper_pc = nullptr;
        g_helper_ps = nullptr;
        g_helper_world = nullptr;
        g_build_spawn_params = nullptr;
        g_spawn_vehicle_internal = nullptr;
        g_handover_to_ai = nullptr;
        g_is_admin_check = nullptr;
        g_admin_auth_offset = 0;
    }

    void RegisterLuaFunctions(RC::LuaMadeSimple::Lua& lua)
    {
        // MTCompanySpawnerStatus() -> { ready, buildSpawnParamsRva, spawnVehicleInternalRva, handoverToAIRva, isAdminCheckRva, adminAuthOffset, hasHelperPC, error }
        lua.register_function("MTCompanySpawnerStatus", [](const LuaMadeSimple::Lua& lua_net) -> int {
            lua_State* L = lua_net.get_lua_state();
            lua_createtable(L, 0, 8);

            lua_pushboolean(L, g_ready.load(std::memory_order_acquire) ? 1 : 0);
            lua_setfield(L, -2, "ready");

            uintptr_t build_rva = g_build_spawn_params
                ? (reinterpret_cast<uintptr_t>(g_build_spawn_params) - g_module_base) : 0;
            uintptr_t spawn_rva = g_spawn_vehicle_internal
                ? (reinterpret_cast<uintptr_t>(g_spawn_vehicle_internal) - g_module_base) : 0;
            uintptr_t handover_rva = g_handover_to_ai
                ? (reinterpret_cast<uintptr_t>(g_handover_to_ai) - g_module_base) : 0;
            uintptr_t admin_rva = g_is_admin_check
                ? (reinterpret_cast<uintptr_t>(g_is_admin_check) - g_module_base) : 0;

            lua_pushinteger(L, static_cast<lua_Integer>(build_rva));
            lua_setfield(L, -2, "buildSpawnParamsRva");
            lua_pushinteger(L, static_cast<lua_Integer>(spawn_rva));
            lua_setfield(L, -2, "spawnVehicleInternalRva");
            lua_pushinteger(L, static_cast<lua_Integer>(handover_rva));
            lua_setfield(L, -2, "handoverToAIRva");
            lua_pushinteger(L, static_cast<lua_Integer>(admin_rva));
            lua_setfield(L, -2, "isAdminCheckRva");
            lua_pushinteger(L, static_cast<lua_Integer>(g_admin_auth_offset));
            lua_setfield(L, -2, "adminAuthOffset");
            lua_pushboolean(L, (IsLiveUObject(g_helper_pc) && IsLiveUObject(g_helper_ps)) ? 1 : 0);
            lua_setfield(L, -2, "hasHelperPC");
            lua_pushstring(L, g_init_error.c_str());
            lua_setfield(L, -2, "error");
            return 1;
        });

        // MTListCorporations([includeNonCorp]) -> array of company tables
        lua.register_function("MTListCorporations", [](const LuaMadeSimple::Lua& lua_net) -> int {
            lua_State* L = lua_net.get_lua_state();
            bool includeNonCorp = false;
            if (lua_gettop(L) >= 1 && lua_isboolean(L, 1))
            {
                includeNonCorp = (lua_toboolean(L, 1) != 0);
            }

            UWorld* world = nullptr;
            UObject* companySystem = FindCompanySystem(&world);
            if (!companySystem)
            {
                lua_newtable(L);
                return 1;
            }

            auto* companiesProp = static_cast<FArrayProperty*>(
                PropertyCache::GetObjectProp(companySystem, STR("Server_Companies")));
            if (!companiesProp)
            {
                lua_newtable(L);
                return 1;
            }

            auto* companiesInner = static_cast<FStructProperty*>(companiesProp->GetInner());
            UStruct* companyStruct = companiesInner ? companiesInner->GetStruct() : nullptr;
            auto* companiesArr = companiesProp->ContainerPtrToValuePtr<FScriptArray>(companySystem);
            if (!companiesInner || !companyStruct || !companiesArr)
            {
                lua_newtable(L);
                return 1;
            }

            const int32_t companyStride = companiesInner->GetElementSize();
            const uint8_t* companyData = static_cast<const uint8_t*>(companiesArr->GetData());
            const int32_t companyCount = companiesArr->Num();

            auto* guidProp = PropertyCache::GetStructField(companyStruct, STR("Guid"));
            auto* deactProp = static_cast<FBoolProperty*>(PropertyCache::GetStructField(companyStruct, STR("bDeactivated")));
            auto* isCorpProp = static_cast<FBoolProperty*>(PropertyCache::GetStructField(companyStruct, STR("bIsCorporation")));
            auto* settingsProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(companyStruct, STR("Settings")));
            auto* ownerNameProp = PropertyCache::GetStructField(companyStruct, STR("OwnerCharacterName"));
            auto* vehArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("Vehicles")));
            auto* ownArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("OwnVehicles")));

            if (!guidProp || !vehArrProp || !ownArrProp || companyStride <= 0)
            {
                lua_newtable(L);
                return 1;
            }

            UStruct* settingsStruct = settingsProp ? settingsProp->GetStruct() : nullptr;
            FProperty* setNameProp = settingsStruct ? PropertyCache::GetStructField(settingsStruct, STR("Name")) : nullptr;
            FProperty* setShortDescProp = settingsStruct ? PropertyCache::GetStructField(settingsStruct, STR("ShortDesc")) : nullptr;

            auto* vehInner = static_cast<FStructProperty*>(vehArrProp->GetInner());
            UStruct* vehStruct = vehInner ? vehInner->GetStruct() : nullptr;
            const int32_t vehStride = vehInner ? vehInner->GetElementSize() : 0;

            auto* ownInner = static_cast<FStructProperty*>(ownArrProp->GetInner());
            UStruct* ownStruct = ownInner ? ownInner->GetStruct() : nullptr;
            const int32_t ownStride = ownInner ? ownInner->GetElementSize() : 0;

            if (!vehStruct || !ownStruct || vehStride <= 0 || ownStride <= 0)
            {
                lua_newtable(L);
                return 1;
            }

            auto* vIdProp = PropertyCache::GetStructField(vehStruct, STR("VehicleId"));
            auto* vKeyProp = PropertyCache::GetStructField(vehStruct, STR("VehicleKey"));
            auto* vSettingProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(vehStruct, STR("Setting")));
            auto* vStateProp = PropertyCache::GetStructField(vehStruct, STR("VehicleState"));
            auto* vFlagsProp = PropertyCache::GetStructField(vehStruct, STR("VehicleFlags"));
            auto* vActorProp = PropertyCache::GetStructField(vehStruct, STR("VehicleActor"));

            UStruct* vSettingStruct = vSettingProp ? vSettingProp->GetStruct() : nullptr;
            auto* vsNameProp = vSettingStruct ? PropertyCache::GetStructField(vSettingStruct, STR("VehicleName")) : nullptr;
            auto* vsRouteProp = vSettingStruct ? PropertyCache::GetStructField(vSettingStruct, STR("RouteGuid")) : nullptr;

            auto* ownIdProp = PropertyCache::GetStructField(ownStruct, STR("ID"));
            auto* ownCondProp = PropertyCache::GetStructField(ownStruct, STR("Condition"));
            auto* ownFuelProp = PropertyCache::GetStructField(ownStruct, STR("Fuel"));

            lua_newtable(L);
            int outIdx = 1;

            for (int32_t ci = 0; ci < companyCount; ++ci)
            {
                const uint8_t* comp = companyData + static_cast<size_t>(ci) * companyStride;
                const bool deactivated = deactProp ? deactProp->GetPropertyValueInContainer(comp) : false;
                if (deactivated) continue;
                const bool isCorp = isCorpProp ? isCorpProp->GetPropertyValueInContainer(comp) : false;
                if (!includeNonCorp && !isCorp) continue;

                const FGuid* compGuid = guidProp->ContainerPtrToValuePtr<FGuid>(comp);
                std::string guidHex = compGuid ? FormatGuidHex(*compGuid) : std::string("0000");

                std::string compName;
                std::string compShortDesc;
                if (settingsProp && settingsStruct)
                {
                    const uint8_t* setPtr = settingsProp->ContainerPtrToValuePtr<uint8_t>(comp);
                    if (setPtr)
                    {
                        if (setNameProp) compName = ReadFStringUtf8(setNameProp->ContainerPtrToValuePtr<FString>(setPtr));
                        if (setShortDescProp) compShortDesc = ReadFStringUtf8(setShortDescProp->ContainerPtrToValuePtr<FString>(setPtr));
                    }
                }
                std::string ownerName = ownerNameProp ? ReadFStringUtf8(ownerNameProp->ContainerPtrToValuePtr<FString>(comp)) : std::string();

                const FScriptArray* ownArr = ownArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
                const uint8_t* ownData = ownArr ? static_cast<const uint8_t*>(ownArr->GetData()) : nullptr;
                const int32_t ownCount = ownArr ? ownArr->Num() : 0;

                std::unordered_map<int64_t, OwnVehicleMeta> ownMap;
                ownMap.reserve(static_cast<size_t>(ownCount > 0 ? ownCount : 1));
                if (ownData && ownIdProp)
                {
                    for (int32_t oi = 0; oi < ownCount; ++oi)
                    {
                        const uint8_t* ov = ownData + static_cast<size_t>(oi) * ownStride;
                        const int64_t* idp = ownIdProp->ContainerPtrToValuePtr<int64_t>(ov);
                        if (!idp) continue;
                        OwnVehicleMeta meta{};
                        meta.raw = ov;
                        if (ownCondProp)
                        {
                            const float* cp = ownCondProp->ContainerPtrToValuePtr<float>(ov);
                            if (cp) meta.condition = *cp;
                        }
                        if (ownFuelProp)
                        {
                            const float* fp = ownFuelProp->ContainerPtrToValuePtr<float>(ov);
                            if (fp) meta.fuel = *fp;
                        }
                        ownMap[*idp] = meta;
                    }
                }

                const FScriptArray* vehArr = vehArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
                const uint8_t* vehData = vehArr ? static_cast<const uint8_t*>(vehArr->GetData()) : nullptr;
                const int32_t vehCount = vehArr ? vehArr->Num() : 0;

                lua_createtable(L, 0, 8);
                lua_pushstring(L, guidHex.c_str());
                lua_setfield(L, -2, "guid");
                lua_pushstring(L, compName.c_str());
                lua_setfield(L, -2, "name");
                lua_pushstring(L, compShortDesc.c_str());
                lua_setfield(L, -2, "shortDesc");
                lua_pushstring(L, ownerName.c_str());
                lua_setfield(L, -2, "ownerName");
                lua_pushboolean(L, isCorp ? 1 : 0);
                lua_setfield(L, -2, "isCorporation");
                lua_pushinteger(L, vehCount);
                lua_setfield(L, -2, "vehicleCount");
                lua_pushinteger(L, ownCount);
                lua_setfield(L, -2, "ownVehicleCount");

                lua_createtable(L, vehCount, 0);
                for (int32_t vi = 0; vi < vehCount; ++vi)
                {
                    const uint8_t* v = vehData + static_cast<size_t>(vi) * vehStride;
                    int64_t vid = vIdProp ? *vIdProp->ContainerPtrToValuePtr<int64_t>(v) : 0;
                    std::string vKey;
                    if (vKeyProp)
                    {
                        const FName* kn = vKeyProp->ContainerPtrToValuePtr<FName>(v);
                        if (kn) vKey = to_string(kn->ToString());
                    }

                    std::string vName;
                    std::string rGuid = "0000";
                    if (vSettingProp && vSettingStruct)
                    {
                        const uint8_t* vsPtr = vSettingProp->ContainerPtrToValuePtr<uint8_t>(v);
                        if (vsPtr)
                        {
                            if (vsNameProp) vName = ReadFStringUtf8(vsNameProp->ContainerPtrToValuePtr<FString>(vsPtr));
                            if (vsRouteProp)
                            {
                                const FGuid* rg = vsRouteProp->ContainerPtrToValuePtr<FGuid>(vsPtr);
                                if (rg) rGuid = FormatGuidHex(*rg);
                            }
                        }
                    }

                    int32_t vState = 0;
                    if (vStateProp)
                    {
                        const uint8_t* sp = vStateProp->ContainerPtrToValuePtr<uint8_t>(v);
                        if (sp) vState = static_cast<int32_t>(*sp);
                    }
                    uint32_t vFlags = vFlagsProp ? *vFlagsProp->ContainerPtrToValuePtr<uint32_t>(v) : 0;
                    UObject* vActor = vActorProp ? *vActorProp->ContainerPtrToValuePtr<UObject*>(v) : nullptr;
                    bool isSpawned = IsLiveUObject(vActor);

                    auto ownIt = ownMap.find(vid);
                    bool hasOwnData = (ownIt != ownMap.end());
                    double cond = hasOwnData ? static_cast<double>(ownIt->second.condition) : 0.0;
                    double fuel = hasOwnData ? static_cast<double>(ownIt->second.fuel) : 0.0;

                    lua_createtable(L, 0, 10);
                    lua_pushinteger(L, static_cast<lua_Integer>(vid));
                    lua_setfield(L, -2, "vehicleId");
                    lua_pushstring(L, vKey.c_str());
                    lua_setfield(L, -2, "vehicleKey");
                    lua_pushstring(L, vName.c_str());
                    lua_setfield(L, -2, "vehicleName");
                    lua_pushstring(L, rGuid.c_str());
                    lua_setfield(L, -2, "routeGuid");
                    lua_pushinteger(L, vState);
                    lua_setfield(L, -2, "vehicleState");
                    lua_pushinteger(L, static_cast<lua_Integer>(vFlags));
                    lua_setfield(L, -2, "vehicleFlags");
                    lua_pushboolean(L, isSpawned ? 1 : 0);
                    lua_setfield(L, -2, "isSpawned");
                    lua_pushboolean(L, hasOwnData ? 1 : 0);
                    lua_setfield(L, -2, "hasOwnData");
                    lua_pushnumber(L, cond);
                    lua_setfield(L, -2, "condition");
                    lua_pushnumber(L, fuel);
                    lua_setfield(L, -2, "fuel");

                    lua_rawseti(L, -2, vi + 1);
                }
                lua_setfield(L, -2, "vehicles");

                lua_rawseti(L, -2, outIdx++);
            }
            return 1;
        });

        // MTSpawnCompanyVehicle(companyGuidHex, vehicleId, x, y, z, yaw, handoverToAI) -> table
        lua.register_function("MTSpawnCompanyVehicle", [](const LuaMadeSimple::Lua& lua_net) -> int {
            lua_State* L = lua_net.get_lua_state();
            const int nargs = lua_gettop(L);
            if (nargs < 2 || !lua_isstring(L, 1) || !lua_isinteger(L, 2))
            {
                return PushSpawnError(L, "Usage: MTSpawnCompanyVehicle(companyGuidHex, vehicleId, x, y, z, yaw, handoverToAI)");
            }

            std::string guidStr = lua_tostring(L, 1);
            int64_t vehicleId = static_cast<int64_t>(lua_tointeger(L, 2));
            double x = (nargs >= 3 && lua_isnumber(L, 3)) ? lua_tonumber(L, 3) : 0.0;
            double y = (nargs >= 4 && lua_isnumber(L, 4)) ? lua_tonumber(L, 4) : 0.0;
            double z = (nargs >= 5 && lua_isnumber(L, 5)) ? lua_tonumber(L, 5) : 0.0;
            double yaw = (nargs >= 6 && lua_isnumber(L, 6)) ? lua_tonumber(L, 6) : 0.0;
            bool handoverToAI = (nargs >= 7 && lua_isboolean(L, 7)) ? (lua_toboolean(L, 7) != 0) : true;

            if (!g_ready.load(std::memory_order_acquire))
            {
                return PushSpawnError(L, "CompanyVehicleSpawner not ready: " + g_init_error, false, vehicleId);
            }

            FGuid targetGuid{};
            if (!ParseGuidHex(guidStr, targetGuid))
            {
                return PushSpawnError(L, "Invalid companyGuidHex: " + guidStr, false, vehicleId);
            }

            UWorld* world = nullptr;
            UObject* companySystem = FindCompanySystem(&world);
            if (!companySystem || !world)
            {
                return PushSpawnError(L, "MTCompanySystem or UWorld not found", false, vehicleId);
            }

            auto* companiesProp = static_cast<FArrayProperty*>(
                PropertyCache::GetObjectProp(companySystem, STR("Server_Companies")));
            if (!companiesProp)
            {
                return PushSpawnError(L, "Server_Companies property not found", false, vehicleId);
            }
            auto* companiesInner = static_cast<FStructProperty*>(companiesProp->GetInner());
            UStruct* companyStruct = companiesInner ? companiesInner->GetStruct() : nullptr;
            auto* companiesArr = companiesProp->ContainerPtrToValuePtr<FScriptArray>(companySystem);
            if (!companiesInner || !companyStruct || !companiesArr)
            {
                return PushSpawnError(L, "Failed to read Server_Companies array", false, vehicleId);
            }

            const int32_t companyStride = companiesInner->GetElementSize();
            const uint8_t* companyData = static_cast<const uint8_t*>(companiesArr->GetData());
            const int32_t companyCount = companiesArr->Num();

            auto* guidProp = PropertyCache::GetStructField(companyStruct, STR("Guid"));
            auto* deactProp = static_cast<FBoolProperty*>(PropertyCache::GetStructField(companyStruct, STR("bDeactivated")));
            auto* vehArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("Vehicles")));
            auto* ownArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("OwnVehicles")));
            auto* worldArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("OwnVehicleWorldData")));
            auto* partsArrProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(companyStruct, STR("OwnVehicleParts")));
            if (!guidProp || !vehArrProp || !ownArrProp || !partsArrProp || companyStride <= 0)
            {
                return PushSpawnError(L, "Missing expected MTCompany fields", false, vehicleId);
            }

            int32_t companyIdx = -1;
            for (int32_t ci = 0; ci < companyCount; ++ci)
            {
                const uint8_t* comp = companyData + static_cast<size_t>(ci) * companyStride;
                if (deactProp && deactProp->GetPropertyValueInContainer(comp)) continue;
                const FGuid* g = guidProp->ContainerPtrToValuePtr<FGuid>(comp);
                if (g && *g == targetGuid)
                {
                    companyIdx = ci;
                    break;
                }
            }
            if (companyIdx < 0)
            {
                return PushSpawnError(L, "Company GUID not found in Server_Companies", false, vehicleId);
            }

            const uint8_t* comp = companyData + static_cast<size_t>(companyIdx) * companyStride;

            // Check Vehicles entry for existing actor / state.
            auto* vehInner = static_cast<FStructProperty*>(vehArrProp->GetInner());
            UStruct* vehStruct = vehInner ? vehInner->GetStruct() : nullptr;
            const int32_t vehStride = vehInner ? vehInner->GetElementSize() : 0;
            const FScriptArray* vehArr = vehArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
            auto* vIdProp = vehStruct ? PropertyCache::GetStructField(vehStruct, STR("VehicleId")) : nullptr;
            auto* vKeyProp = vehStruct ? PropertyCache::GetStructField(vehStruct, STR("VehicleKey")) : nullptr;
            auto* vStateProp = vehStruct ? PropertyCache::GetStructField(vehStruct, STR("VehicleState")) : nullptr;
            auto* vActorProp = vehStruct ? PropertyCache::GetStructField(vehStruct, STR("VehicleActor")) : nullptr;

            if (!vehArr || !vIdProp || !vActorProp || vehStride <= 0)
            {
                return PushSpawnError(L, "Failed to inspect Company.Vehicles", false, vehicleId);
            }

            const uint8_t* vehData = static_cast<const uint8_t*>(vehArr->GetData());
            int32_t vehIdx = -1;
            std::string vehicleKeyStr;
            for (int32_t vi = 0; vi < vehArr->Num(); ++vi)
            {
                const uint8_t* v = vehData + static_cast<size_t>(vi) * vehStride;
                if (*vIdProp->ContainerPtrToValuePtr<int64_t>(v) == vehicleId)
                {
                    vehIdx = vi;
                    if (vKeyProp)
                    {
                        const FName* kn = vKeyProp->ContainerPtrToValuePtr<FName>(v);
                        if (kn) vehicleKeyStr = to_string(kn->ToString());
                    }
                    UObject* existingActor = *vActorProp->ContainerPtrToValuePtr<UObject*>(v);
                    if (IsLiveUObject(existingActor))
                    {
                        int32_t st = vStateProp ? static_cast<int32_t>(*vStateProp->ContainerPtrToValuePtr<uint8_t>(v)) : 0;
                        lua_createtable(L, 0, 5);
                        lua_pushboolean(L, 1);
                        lua_setfield(L, -2, "ok");
                        lua_pushboolean(L, 1);
                        lua_setfield(L, -2, "alreadySpawned");
                        lua_pushinteger(L, static_cast<lua_Integer>(vehicleId));
                        lua_setfield(L, -2, "vehicleId");
                        lua_pushstring(L, vehicleKeyStr.c_str());
                        lua_setfield(L, -2, "vehicleKey");
                        lua_pushinteger(L, st);
                        lua_setfield(L, -2, "vehicleState");
                        return 1;
                    }
                    break;
                }
            }
            if (vehIdx < 0)
            {
                return PushSpawnError(L, "VehicleId not found in Company.Vehicles", false, vehicleId);
            }

            // Locate OwnVehicles record.
            auto* ownInner = static_cast<FStructProperty*>(ownArrProp->GetInner());
            UStruct* ownStruct = ownInner ? ownInner->GetStruct() : nullptr;
            const int32_t ownStride = ownInner ? ownInner->GetElementSize() : 0;
            const FScriptArray* ownArr = ownArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
            auto* ownIdProp = ownStruct ? PropertyCache::GetStructField(ownStruct, STR("ID")) : nullptr;
            if (!ownArr || !ownIdProp || ownStride <= 0)
            {
                return PushSpawnError(L, "Failed to inspect Company.OwnVehicles", false, vehicleId);
            }

            const uint8_t* ownVehiclePtr = nullptr;
            const uint8_t* ownData = static_cast<const uint8_t*>(ownArr->GetData());
            for (int32_t oi = 0; oi < ownArr->Num(); ++oi)
            {
                const uint8_t* ov = ownData + static_cast<size_t>(oi) * ownStride;
                if (*ownIdProp->ContainerPtrToValuePtr<int64_t>(ov) == vehicleId)
                {
                    ownVehiclePtr = ov;
                    break;
                }
            }
            if (!ownVehiclePtr)
            {
                return PushSpawnError(L, "OwnVehicle record missing for vehicleId", false, vehicleId);
            }

            // Build non-owning filtered view of OwnVehicleParts matching InstalledVehicleId == vehicleId.
            auto* partsInner = static_cast<FStructProperty*>(partsArrProp->GetInner());
            UStruct* partStruct = partsInner ? partsInner->GetStruct() : nullptr;
            const int32_t partStride = partsInner ? partsInner->GetElementSize() : 0;
            const FScriptArray* partsArr = partsArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
            auto* partVehIdProp = partStruct ? PropertyCache::GetStructField(partStruct, STR("InstalledVehicleId")) : nullptr;
            if (!partsArr || !partVehIdProp || partStride <= 0)
            {
                return PushSpawnError(L, "Failed to inspect Company.OwnVehicleParts", false, vehicleId);
            }

            std::vector<uint8_t> filteredPartsBuf;
            int32_t filteredPartsCount = 0;
            const uint8_t* partsData = static_cast<const uint8_t*>(partsArr->GetData());
            for (int32_t pi = 0; pi < partsArr->Num(); ++pi)
            {
                const uint8_t* partElem = partsData + static_cast<size_t>(pi) * partStride;
                if (*partVehIdProp->ContainerPtrToValuePtr<int64_t>(partElem) == vehicleId)
                {
                    const size_t oldSize = filteredPartsBuf.size();
                    filteredPartsBuf.resize(oldSize + static_cast<size_t>(partStride));
                    memcpy(filteredPartsBuf.data() + oldSize, partElem, static_cast<size_t>(partStride));
                    ++filteredPartsCount;
                }
            }
            RawTArrayView filteredPartsView{};
            filteredPartsView.Data = filteredPartsCount > 0 ? filteredPartsBuf.data() : nullptr;
            filteredPartsView.Num = filteredPartsCount;
            filteredPartsView.Max = filteredPartsCount;

            // Prepare helperPC + ServerSpawnVehicle UFunction.
            std::string helperErr;
            if (!EnsureHelperPC(world, companySystem->GetOuterPrivate(), helperErr))
            {
                return PushSpawnError(L, helperErr, false, vehicleId);
            }

            UFunction* serverSpawnFn = g_helper_pc->GetFunctionByNameInChain(STR("ServerSpawnVehicle"));
            if (!serverSpawnFn)
            {
                return PushSpawnError(L, "ServerSpawnVehicle UFunction not found on MotorTownPlayerController", false, vehicleId);
            }

            auto* spawnParamsProp = static_cast<FStructProperty*>(
                PropertyCache::GetFuncParam(serverSpawnFn, STR("SpawnParams")));
            UScriptStruct* spawnParamsStruct = spawnParamsProp ? spawnParamsProp->GetStruct() : nullptr;
            if (!spawnParamsProp || !spawnParamsStruct)
            {
                return PushSpawnError(L, "SpawnParams parameter missing on ServerSpawnVehicle", false, vehicleId);
            }

            const int32_t parmsSize = serverSpawnFn->GetParmsSize();
            if (parmsSize <= 0)
            {
                return PushSpawnError(L, "Invalid ServerSpawnVehicle ParmsSize", false, vehicleId);
            }

            uint8_t* paramsBuf = static_cast<uint8_t*>(FMemory::Malloc(static_cast<size_t>(parmsSize), 16));
            memset(paramsBuf, 0, static_cast<size_t>(parmsSize));
            uint8_t* spawnParamsPtr = spawnParamsProp->ContainerPtrToValuePtr<uint8_t>(paramsBuf);

            if (!seh_call_build_spawn_params(
                    g_build_spawn_params,
                    spawnParamsPtr,
                    g_helper_pc,
                    ownVehiclePtr,
                    &filteredPartsView))
            {
                FMemory::Free(paramsBuf);
                return PushSpawnError(L, "BuildSpawnParams threw SEH exception", false, vehicleId);
            }

            // Patch OwnerCompanyGuid, AbsoluteLocation, Rotation, bResetIfCollide, CargoSpaces.
            if (auto* pOwnerGuid = PropertyCache::GetStructField(spawnParamsStruct, STR("OwnerCompanyGuid")))
            {
                *pOwnerGuid->ContainerPtrToValuePtr<FGuid>(spawnParamsPtr) = targetGuid;
            }
            if (auto* pLoc = PropertyCache::GetStructField(spawnParamsStruct, STR("AbsoluteLocation")))
            {
                auto* locPtr = pLoc->ContainerPtrToValuePtr<FVector>(spawnParamsPtr);
                if (locPtr)
                {
                    locPtr->SetX(x);
                    locPtr->SetY(y);
                    locPtr->SetZ(z);
                }
            }
            if (auto* pRot = PropertyCache::GetStructField(spawnParamsStruct, STR("Rotation")))
            {
                auto* rotPtr = pRot->ContainerPtrToValuePtr<FRotator>(spawnParamsPtr);
                if (rotPtr)
                {
                    rotPtr->SetPitch(0.0);
                    rotPtr->SetYaw(yaw);
                    rotPtr->SetRoll(0.0);
                }
            }
            if (auto* pResetCollide = static_cast<FBoolProperty*>(
                    PropertyCache::GetStructField(spawnParamsStruct, STR("bResetIfCollide"))))
            {
                pResetCollide->SetPropertyValueInContainer(spawnParamsPtr, true);
            }

            // Copy saved CargoSpaces from OwnVehicleWorldData if present.
            if (worldArrProp)
            {
                auto* wInner = static_cast<FStructProperty*>(worldArrProp->GetInner());
                UStruct* wStruct = wInner ? wInner->GetStruct() : nullptr;
                const int32_t wStride = wInner ? wInner->GetElementSize() : 0;
                const FScriptArray* wArr = worldArrProp->ContainerPtrToValuePtr<FScriptArray>(comp);
                auto* wIdProp = wStruct ? PropertyCache::GetStructField(wStruct, STR("VehicleId")) : nullptr;
                auto* wCargoProp = wStruct ? PropertyCache::GetStructField(wStruct, STR("CargoSpaces")) : nullptr;
                auto* dstCargoProp = PropertyCache::GetStructField(spawnParamsStruct, STR("CargoSpaces"));
                if (wArr && wIdProp && wCargoProp && dstCargoProp && wStride > 0)
                {
                    const uint8_t* wData = static_cast<const uint8_t*>(wArr->GetData());
                    for (int32_t wi = 0; wi < wArr->Num(); ++wi)
                    {
                        const uint8_t* wd = wData + static_cast<size_t>(wi) * wStride;
                        if (*wIdProp->ContainerPtrToValuePtr<int64_t>(wd) == vehicleId)
                        {
                            const FScriptArray* srcCargo = wCargoProp->ContainerPtrToValuePtr<FScriptArray>(wd);
                            if (srcCargo && srcCargo->Num() > 0)
                            {
                                dstCargoProp->CopyCompleteValue(
                                    dstCargoProp->ContainerPtrToValuePtr<void>(spawnParamsPtr),
                                    srcCargo);
                            }
                            break;
                        }
                    }
                }
            }

            // Re-affirm helperPC admin + Role authority and gather pre-call diagnostics.
            if (!EnsureHelperPC(world, companySystem->GetOuterPrivate(), helperErr))
            {
                spawnParamsProp->DestroyValue(spawnParamsPtr);
                FMemory::Free(paramsBuf);
                return PushSpawnError(L, helperErr, false, vehicleId);
            }

            uint8_t roleBefore = 0, roleAfter = 0;
            seh_ensure_role_authority(g_helper_pc, &roleBefore, &roleAfter);

            void* gsPtr = nullptr;
            uint8_t bLimit = 0;
            int32_t maxCorp = -1, maxTotalCorp = -1;
            seh_read_gamestate_limits(world, &gsPtr, &bLimit, &maxCorp, &maxTotalCorp);

            auto countPcSpawned = [&]() -> int32_t {
                auto* prop = static_cast<FArrayProperty*>(PropertyCache::GetObjectProp(g_helper_pc, STR("Net_SpawnedVehicles")));
                if (!prop) return -1;
                auto* arr = prop->ContainerPtrToValuePtr<FScriptArray>(g_helper_pc);
                return arr ? arr->Num() : -1;
            };
            auto countWorldVeh = [&]() -> int32_t {
                std::vector<UObject*> vs;
                UObjectGlobals::FindAllOf(STR("MTVehicle"), vs);
                int32_t n = 0;
                for (UObject* o : vs) { if (IsLiveUObject(o)) ++n; }
                return n;
            };

            int64_t spVid = 0;
            std::wstring spKeyW = STR("?");
            std::string spGuidHex = "?";
            if (auto* p = PropertyCache::GetStructField(spawnParamsStruct, STR("VehicleId")))
            {
                spVid = *p->ContainerPtrToValuePtr<int64_t>(spawnParamsPtr);
            }
            if (auto* p = PropertyCache::GetStructField(spawnParamsStruct, STR("VehicleKey")))
            {
                spKeyW = p->ContainerPtrToValuePtr<FName>(spawnParamsPtr)->ToString();
            }
            if (auto* p = PropertyCache::GetStructField(spawnParamsStruct, STR("OwnerCompanyGuid")))
            {
                spGuidHex = FormatGuidHex(*p->ContainerPtrToValuePtr<FGuid>(spawnParamsPtr));
            }

            const int32_t pcSpawnedBefore = countPcSpawned();
            const int32_t worldVehBefore = countWorldVeh();

            EmptyActorSet emptySet{};
            bool spawnCallOk = seh_call_spawn_vehicle_internal(
                g_spawn_vehicle_internal,
                g_helper_pc,
                spawnParamsPtr,
                2, // ESpawnActorCollisionHandlingMethod::AdjustIfPossibleButAlwaysSpawn
                g_helper_pc,
                0,
                &emptySet);

            // Destroy FMTVehicleSpawnParams members cleanly and free parameter buffer.
            spawnParamsProp->DestroyValue(spawnParamsPtr);
            FMemory::Free(paramsBuf);

            const int32_t pcSpawnedAfter = countPcSpawned();
            const int32_t worldVehAfter = countWorldVeh();

            Output::send<LogLevel::Normal>(
                STR("[CompanyVehicleSpawner] SpawnDiag vid={} spVid={} spKey={} spGuid={} role={}->{} gs=0x{:X} bLimit={} maxCorp={} maxTotal={} pcSpawned={}->{} worldVeh={}->{}\n"),
                vehicleId,
                spVid,
                spKeyW,
                to_wstring(spGuidHex),
                roleBefore,
                roleAfter,
                reinterpret_cast<uintptr_t>(gsPtr),
                bLimit,
                maxCorp,
                maxTotalCorp,
                pcSpawnedBefore,
                pcSpawnedAfter,
                worldVehBefore,
                worldVehAfter);

            if (!spawnCallOk)
            {
                return PushSpawnError(L, "SpawnVehicleInternal threw SEH exception", false, vehicleId);
            }

            // Re-read Server_Companies -> Vehicles entry (do not hold stale array pointers across ProcessEvent).
            const FScriptArray* companiesArr2 = companiesProp->ContainerPtrToValuePtr<FScriptArray>(companySystem);
            if (!companiesArr2 || companyIdx >= companiesArr2->Num())
            {
                return PushSpawnError(L, "Company missing after ServerSpawnVehicle", false, vehicleId);
            }
            const uint8_t* comp2 = static_cast<const uint8_t*>(companiesArr2->GetData()) +
                static_cast<size_t>(companyIdx) * companyStride;
            const FScriptArray* vehArr2 = vehArrProp->ContainerPtrToValuePtr<FScriptArray>(comp2);
            if (!vehArr2)
            {
                return PushSpawnError(L, "Company.Vehicles missing after ServerSpawnVehicle", false, vehicleId);
            }
            const uint8_t* vehData2 = static_cast<const uint8_t*>(vehArr2->GetData());
            const uint8_t* spawnedEntry = nullptr;
            for (int32_t vi = 0; vi < vehArr2->Num(); ++vi)
            {
                const uint8_t* v = vehData2 + static_cast<size_t>(vi) * vehStride;
                if (*vIdProp->ContainerPtrToValuePtr<int64_t>(v) == vehicleId)
                {
                    spawnedEntry = v;
                    break;
                }
            }
            if (!spawnedEntry)
            {
                return PushSpawnError(L, "Vehicle entry missing after ServerSpawnVehicle", false, vehicleId);
            }

            UObject* spawnedActor = *vActorProp->ContainerPtrToValuePtr<UObject*>(spawnedEntry);
            if (!IsLiveUObject(spawnedActor))
            {
                return PushSpawnError(L, "VehicleActor null after SpawnVehicleInternal", false, vehicleId);
            }

            bool handoverOk = false;
            if (handoverToAI)
            {
                handoverOk = seh_call_handover_to_ai(g_handover_to_ai, companySystem, spawnedActor);
                if (!handoverOk)
                {
                    Output::send<LogLevel::Error>(
                        STR("[CompanyVehicleSpawner] HandoverToAI threw SEH exception for vehicleId={}\n"),
                        vehicleId);
                }
            }

            int32_t finalState = vStateProp ? static_cast<int32_t>(*vStateProp->ContainerPtrToValuePtr<uint8_t>(spawnedEntry)) : 0;

            lua_createtable(L, 0, 7);
            lua_pushboolean(L, 1);
            lua_setfield(L, -2, "ok");
            lua_pushboolean(L, 0);
            lua_setfield(L, -2, "alreadySpawned");
            lua_pushinteger(L, static_cast<lua_Integer>(vehicleId));
            lua_setfield(L, -2, "vehicleId");
            lua_pushstring(L, vehicleKeyStr.c_str());
            lua_setfield(L, -2, "vehicleKey");
            lua_pushinteger(L, finalState);
            lua_setfield(L, -2, "vehicleState");
            lua_pushboolean(L, (handoverToAI && handoverOk) ? 1 : 0);
            lua_setfield(L, -2, "handoverAttempted");
            lua_pushstring(L, to_string(spawnedActor->GetName()).c_str());
            lua_setfield(L, -2, "actorName");
            return 1;
        });
    }
}
