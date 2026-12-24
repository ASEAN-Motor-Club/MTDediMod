#include "BuildingDPGuid.h"

// UE4SS/Unreal headers must be parsed before windows.h: windows.h defines
// min/max as macros, which breaks std::numeric_limits<T>::max() inside them.
#include <DynamicOutput/DynamicOutput.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UClass.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/UnrealCoreStructs.hpp>
#include "PropertyCache.h"

#pragma push_macro("check")
#undef check
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#pragma pop_macro("check")

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <format>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

using namespace RC;
using namespace RC::Unreal;

namespace
{
    using SetDeliveryPointGuidFn = void(__fastcall*)(void* dp, const FGuid* guid);
    using ApplyBuildingStepFn = void(__fastcall*)(void* building, void* stepPtr, void* arg3);

    struct InlineHook
    {
        uint8_t* target = nullptr;
        uint8_t* trampoline = nullptr;
        uint8_t orig_bytes[32]{};
        size_t stolen_len = 0;
        bool installed = false;
    };

    SetDeliveryPointGuidFn g_set_dp_guid = nullptr;
    ApplyBuildingStepFn g_orig_apply_step = nullptr;
    InlineHook g_apply_step_hook{};
    std::pair<int, int> g_onrep_hook_ids{0, 0};
    bool g_onrep_hook_registered = false;
    std::atomic<bool> g_installed{false};

    bool is_enabled()
    {
        const char* val = getenv("MOD_BUILDING_DP_GUID_ENABLE");
        if (val && val[0] == '0' && val[1] == '\0')
        {
            return false;
        }
        return true;
    }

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

    size_t decode_x64_insn_len(const uint8_t* p)
    {
        size_t i = 0;
        bool has_66 = false;
        while (p[i] == 0x66 || p[i] == 0x67 || p[i] == 0xF2 || p[i] == 0xF3 || p[i] == 0x2E || p[i] == 0x3E)
        {
            if (p[i] == 0x66) has_66 = true;
            ++i;
        }
        uint8_t rex = 0;
        if ((p[i] & 0xF0) == 0x40)
        {
            rex = p[i++];
        }
        uint8_t op = p[i++];
        if ((op >= 0x50 && op <= 0x5F) || op == 0x90 || op == 0xC3)
        {
            return i;
        }
        if (op == 0x0F)
        {
            uint8_t op2 = p[i++];
            if (op2 >= 0x80 && op2 <= 0x8F) return i + 4;
            if (op2 == 0x10 || op2 == 0x11 || op2 == 0x28 || op2 == 0x29 || op2 == 0xB6 || op2 == 0xB7 || op2 == 0xAF || op2 == 0x1F)
            {
                uint8_t modrm = p[i++];
                uint8_t mod = (modrm >> 6) & 3;
                uint8_t rm = modrm & 7;
                if (mod != 3 && rm == 4) ++i;
                if (mod == 1) i += 1;
                else if (mod == 2 || (mod == 0 && rm == 5)) i += 4;
                return i;
            }
            return 0;
        }
        if (op == 0xE8 || op == 0xE9) return i + 4;
        if (op == 0xEB || (op >= 0x70 && op <= 0x7F)) return i + 1;
        if (op >= 0xB8 && op <= 0xBF) return i + ((rex & 8) ? 8 : (has_66 ? 2 : 4));
        if (op == 0x81 || op == 0x83 || op == 0x85 || op == 0x89 || op == 0x8B || op == 0x8D ||
            op == 0x33 || op == 0x39 || op == 0x3B || op == 0x63 || op == 0xC7 || op == 0x80 ||
            op == 0x88 || op == 0x8A || op == 0x69 || op == 0x6B)
        {
            uint8_t modrm = p[i++];
            uint8_t mod = (modrm >> 6) & 3;
            uint8_t rm = modrm & 7;
            if (mod != 3 && rm == 4) ++i;
            if (mod == 1) i += 1;
            else if (mod == 2 || (mod == 0 && rm == 5)) i += 4;
            if (op == 0x83 || op == 0x80 || op == 0x6B) i += 1;
            else if (op == 0x81 || op == 0xC7 || op == 0x69) i += 4;
            return i;
        }
        return 0;
    }

    uint8_t* alloc_near_trampoline(uint8_t* target)
    {
        uintptr_t base = reinterpret_cast<uintptr_t>(target);
        uintptr_t lo = (base > 0x70000000ULL) ? (base - 0x70000000ULL) : 0x10000ULL;
        uintptr_t hi = base + 0x70000000ULL;
        for (uintptr_t addr = (base & ~0xFFFFULL) - 0x10000ULL; addr >= lo; addr -= 0x10000ULL)
        {
            void* p = VirtualAlloc(reinterpret_cast<void*>(addr), 4096, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
            if (p) return reinterpret_cast<uint8_t*>(p);
            if (addr < 0x10000ULL) break;
        }
        for (uintptr_t addr = (base & ~0xFFFFULL) + 0x10000ULL; addr < hi; addr += 0x10000ULL)
        {
            void* p = VirtualAlloc(reinterpret_cast<void*>(addr), 4096, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
            if (p) return reinterpret_cast<uint8_t*>(p);
        }
        return reinterpret_cast<uint8_t*>(VirtualAlloc(nullptr, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE));
    }

    bool install_inline_hook(InlineHook* hk, uint8_t* target, void* detour, void** orig_out)
    {
        if (!target || !detour || !orig_out) return false;
        constexpr size_t kPatchLen = 14;
        size_t total = 0;
        while (total < kPatchLen)
        {
            size_t len = decode_x64_insn_len(target + total);
            if (len == 0)
            {
                Output::send<LogLevel::Error>(STR("[BuildingDPGuid] undecodable prologue opcode 0x{:02X} at +{}\n"), target[total], total);
                return false;
            }
            if (target[total] == 0xE8 || target[total] == 0xE9 || target[total] == 0xEB ||
                (target[total] >= 0x70 && target[total] <= 0x7F))
            {
                Output::send<LogLevel::Error>(STR("[BuildingDPGuid] RIP-relative branch at +{} unsupported\n"), total);
                return false;
            }
            total += len;
            if (total > sizeof(hk->orig_bytes)) return false;
        }

        uint8_t* tramp = alloc_near_trampoline(target);
        if (!tramp) return false;

        memcpy(hk->orig_bytes, target, total);
        memcpy(tramp, target, total);

        uint8_t* ret_site = target + total;
        tramp[total + 0] = 0xFF;
        tramp[total + 1] = 0x25;
        uint32_t zero = 0;
        memcpy(tramp + total + 2, &zero, 4);
        memcpy(tramp + total + 6, &ret_site, 8);

        DWORD old_prot = 0;
        if (!VirtualProtect(target, total, PAGE_EXECUTE_READWRITE, &old_prot))
        {
            VirtualFree(tramp, 0, MEM_RELEASE);
            return false;
        }

        target[0] = 0xFF;
        target[1] = 0x25;
        memcpy(target + 2, &zero, 4);
        memcpy(target + 6, &detour, 8);
        for (size_t i = kPatchLen; i < total; ++i) target[i] = 0x90;

        DWORD dummy = 0;
        VirtualProtect(target, total, old_prot, &dummy);
        FlushInstructionCache(GetCurrentProcess(), target, total);
        FlushInstructionCache(GetCurrentProcess(), tramp, total + 14);

        hk->target = target;
        hk->trampoline = tramp;
        hk->stolen_len = total;
        hk->installed = true;
        *orig_out = tramp;
        return true;
    }

    void remove_inline_hook(InlineHook* hk)
    {
        if (!hk || !hk->installed) return;
        DWORD old_prot = 0;
        if (VirtualProtect(hk->target, hk->stolen_len, PAGE_EXECUTE_READWRITE, &old_prot))
        {
            memcpy(hk->target, hk->orig_bytes, hk->stolen_len);
            DWORD dummy = 0;
            VirtualProtect(hk->target, hk->stolen_len, old_prot, &dummy);
            FlushInstructionCache(GetCurrentProcess(), hk->target, hk->stolen_len);
        }
        if (hk->trampoline)
        {
            VirtualFree(hk->trampoline, 0, MEM_RELEASE);
            hk->trampoline = nullptr;
        }
        hk->installed = false;
    }

    bool IsLiveInstance(UObject* obj)
    {
        if (!obj) return false;
        if (obj->HasAnyFlags(static_cast<EObjectFlags>(
                RF_BeginDestroyed | RF_FinishDestroyed | RF_ClassDefaultObject | RF_ArchetypeObject)))
        {
            return false;
        }
        if (obj->HasAnyInternalFlags(EInternalObjectFlags::PendingKill | EInternalObjectFlags::Unreachable))
        {
            return false;
        }
        return true;
    }

    bool IsZeroGuid(const FGuid& g)
    {
        return (g.A | g.B | g.C | g.D) == 0;
    }

    void SetActorBoolProp(UObject* obj, const wchar_t* propName, bool value)
    {
        if (auto* prop = PropertyCache::GetObjectProp(obj, propName))
        {
            if (auto* boolProp = CastField<FBoolProperty>(prop))
            {
                boolProp->SetPropertyValueInContainer(obj, value);
            }
        }
    }

    bool FGuidEquals(const FGuid& a, const FGuid& b)
    {
        return a.A == b.A && a.B == b.B && a.C == b.C && a.D == b.D;
    }

    // UE construction sites natively use Net_BuildingGuid.D + 1, and company depots use D + 2.
    // ChildActorComponent DPs start at D + 3 so tiered buildings hosting both a construction site
    // and an operational Child DP never collide.
    FGuid DeriveChildDPGuid(const FGuid& bldGuid, uint32_t slotIdx)
    {
        uint32_t nextD = static_cast<uint32_t>(bldGuid.D) + 3u + slotIdx;
        FGuid out{};
        out.A = bldGuid.A;
        out.B = bldGuid.B;
        out.C = bldGuid.C;
        out.D = static_cast<decltype(out.D)>(nextD);
        if (IsZeroGuid(out))
        {
            out.D = 1;
        }
        return out;
    }

    std::wstring FormatGuidHexW(const FGuid& guid)
    {
        return std::format(L"{:08X}{:08X}{:08X}{:08X}",
                           static_cast<uint32_t>(guid.A),
                           static_cast<uint32_t>(guid.B),
                           static_cast<uint32_t>(guid.C),
                           static_cast<uint32_t>(guid.D));
    }

    bool ContainsPtr(const std::vector<UObject*>& vec, UObject* ptr)
    {
        return std::find(vec.begin(), vec.end(), ptr) != vec.end();
    }

    void CollectActorChildDPs(
        UObject* actor,
        int depth,
        UClass* cacClass,
        UClass* dpClass,
        std::vector<std::pair<std::wstring, UObject*>>& slots,
        std::vector<UObject*>& visitedActors,
        std::vector<UObject*>& visitedComps)
    {
        if (!IsLiveInstance(actor) || ContainsPtr(visitedActors, actor)) return;
        visitedActors.push_back(actor);

        const wchar_t* compArrayProps[] = {
            STR("BlueprintCreatedComponents"),
            STR("InstanceComponents"),
        };

        for (const wchar_t* propName : compArrayProps)
        {
            auto* arrProp = PropertyCache::GetObjectProp(actor, propName);
            if (!arrProp) continue;
            const auto* comps = arrProp->ContainerPtrToValuePtr<TArray<UObject*>>(actor);
            if (!comps) continue;

            for (UObject* comp : *comps)
            {
                if (!IsLiveInstance(comp) || !comp->IsA(cacClass) || ContainsPtr(visitedComps, comp))
                {
                    continue;
                }
                visitedComps.push_back(comp);

                auto* childProp = PropertyCache::GetObjectProp(comp, STR("ChildActor"));
                if (!childProp) continue;
                UObject* const* childPtr = childProp->ContainerPtrToValuePtr<UObject*>(comp);
                UObject* child = childPtr ? *childPtr : nullptr;
                if (!IsLiveInstance(child)) continue;

                if (child->IsA(dpClass))
                {
                    slots.emplace_back(comp->GetName(), child);
                }
                else if (depth < 2)
                {
                    CollectActorChildDPs(child, depth + 1, cacClass, dpClass, slots, visitedActors, visitedComps);
                }
            }
        }

        if (depth < 2)
        {
            if (auto* childrenProp = PropertyCache::GetObjectProp(actor, STR("Children")))
            {
                if (const auto* children = childrenProp->ContainerPtrToValuePtr<TArray<UObject*>>(actor))
                {
                    for (UObject* child : *children)
                    {
                        if (!IsLiveInstance(child) || child->IsA(dpClass)) continue;
                        CollectActorChildDPs(child, depth + 1, cacClass, dpClass, slots, visitedActors, visitedComps);
                    }
                }
            }
        }
    }

    int ApplySlotsToBuilding(
        UObject* bld,
        const FGuid& bldGuid,
        std::vector<std::pair<std::wstring, UObject*>>& slots)
    {
        // Never overwrite Construction Sites (D+1) or Company Depots (D+2).
        UObject* constrDP = nullptr;
        if (auto* cProp = PropertyCache::GetObjectProp(bld, STR("Server_ConstructionDeliveryPoint")))
        {
            if (UObject* const* p = cProp->ContainerPtrToValuePtr<UObject*>(bld)) constrDP = *p;
        }
        UObject* depotDP = nullptr;
        if (auto* dProp = PropertyCache::GetObjectProp(bld, STR("Net_DepotDeliveryPoint")))
        {
            if (UObject* const* p = dProp->ContainerPtrToValuePtr<UObject*>(bld)) depotDP = *p;
        }

        std::sort(slots.begin(), slots.end(),
                  [](const auto& a, const auto& b) { return a.first < b.first; });

        int synced = 0;
        uint32_t slotIdx = 0;
        for (const auto& [compName, dp] : slots)
        {
            if (dp == constrDP || dp == depotDP) continue;

            // Dynamically spawned building ChildActor DPs default to bAlwaysRelevant=false
            // (~50m net cull radius), so distant clients see ReceiverPoint=NIL and render ""
            // for custom non-.locres MissionPointName strings. Replicating them everywhere lets
            // remote delivery boards read PointName directly from the actor.
            SetActorBoolProp(dp, STR("bAlwaysRelevant"), true);
            SetActorBoolProp(dp, STR("bNetUseOwnerRelevancy"), false);

            auto* dpGuidProp = PropertyCache::GetObjectProp(dp, STR("DeliveryPointGuid"));
            if (!dpGuidProp)
            {
                ++slotIdx;
                continue;
            }
            const FGuid* curGuid = dpGuidProp->ContainerPtrToValuePtr<FGuid>(dp);
            FGuid expected = DeriveChildDPGuid(bldGuid, slotIdx);
            if (!curGuid || !FGuidEquals(*curGuid, expected))
            {
                g_set_dp_guid(dp, &expected);
                ++synced;
                Output::send<LogLevel::Normal>(
                    STR("[BuildingDPGuid] Assigned DP {} (comp={}) -> {} from Building {}\n"),
                    dp->GetName(),
                    compName,
                    FormatGuidHexW(expected),
                    FormatGuidHexW(bldGuid));
            }
            ++slotIdx;
        }
        return synced;
    }

    int SyncBuildingChildDPs(UObject* filterBuilding)
    {
        if (!g_set_dp_guid) return 0;

        static UClass* s_bld_class = nullptr;
        static UClass* s_dp_class = nullptr;
        static UClass* s_cac_class = nullptr;
        if (!s_bld_class)
        {
            s_bld_class = UObjectGlobals::StaticFindObject<UClass*>(
                nullptr, nullptr, STR("/Script/MotorTown.MTBuilding"));
        }
        if (!s_dp_class)
        {
            s_dp_class = UObjectGlobals::StaticFindObject<UClass*>(
                nullptr, nullptr, STR("/Script/MotorTown.MTDeliveryPoint"));
        }
        if (!s_cac_class)
        {
            s_cac_class = UObjectGlobals::StaticFindObject<UClass*>(
                nullptr, nullptr, STR("/Script/Engine.ChildActorComponent"));
        }
        if (!s_bld_class || !s_dp_class || !s_cac_class) return 0;

        // Hot path (hook_apply_building_step / OnRep_BuildingGuid): inspect only this building's
        // own components and child actors so startup does not scan GUObjectArray per building.
        if (filterBuilding)
        {
            if (!IsLiveInstance(filterBuilding) || !filterBuilding->IsA(s_bld_class))
            {
                return 0;
            }

            auto* guidProp = PropertyCache::GetObjectProp(filterBuilding, STR("Net_BuildingGuid"));
            if (!guidProp) return 0;
            const FGuid* bldGuid = guidProp->ContainerPtrToValuePtr<FGuid>(filterBuilding);
            if (!bldGuid || IsZeroGuid(*bldGuid)) return 0;

            std::vector<std::pair<std::wstring, UObject*>> slots;
            std::vector<UObject*> visitedActors;
            std::vector<UObject*> visitedComps;
            CollectActorChildDPs(filterBuilding, 0, s_cac_class, s_dp_class, slots, visitedActors, visitedComps);
            if (slots.empty()) return 0;

            return ApplySlotsToBuilding(filterBuilding, *bldGuid, slots);
        }

        // Full-world sweep path (SyncAndAuditAll only).
        std::vector<UObject*> comps;
        UObjectGlobals::FindAllOf(STR("ChildActorComponent"), comps);

        std::unordered_map<UObject*, std::vector<std::pair<std::wstring, UObject*>>> byBuilding;
        for (UObject* comp : comps)
        {
            if (!IsLiveInstance(comp)) continue;

            auto* childProp = PropertyCache::GetObjectProp(comp, STR("ChildActor"));
            if (!childProp) continue;
            UObject* const* childPtr = childProp->ContainerPtrToValuePtr<UObject*>(comp);
            UObject* dp = childPtr ? *childPtr : nullptr;
            if (!IsLiveInstance(dp) || !dp->IsA(s_dp_class)) continue;

            // Walk Owner / Outer chain to find owning AMTBuilding (intermediate step actors
            // have ULevel as OuterPrivate, so Owner must be checked when present).
            UObject* ownerBld = nullptr;
            UObject* cur = comp->GetOuterPrivate();
            for (int depth = 0; depth < 8 && cur; ++depth)
            {
                if (!IsLiveInstance(cur))
                {
                    cur = nullptr;
                    break;
                }
                if (cur->IsA(s_bld_class))
                {
                    ownerBld = cur;
                    break;
                }
                UObject* next = nullptr;
                if (auto* ownerProp = PropertyCache::GetObjectProp(cur, STR("Owner")))
                {
                    if (UObject* const* ownerPtr = ownerProp->ContainerPtrToValuePtr<UObject*>(cur))
                    {
                        if (*ownerPtr && *ownerPtr != cur)
                        {
                            next = *ownerPtr;
                        }
                    }
                }
                cur = next ? next : cur->GetOuterPrivate();
            }
            if (!ownerBld) continue;

            byBuilding[ownerBld].emplace_back(comp->GetName(), dp);
        }

        int synced = 0;
        for (auto& [bld, slots] : byBuilding)
        {
            auto* guidProp = PropertyCache::GetObjectProp(bld, STR("Net_BuildingGuid"));
            if (!guidProp) continue;
            const FGuid* bldGuid = guidProp->ContainerPtrToValuePtr<FGuid>(bld);
            if (!bldGuid || IsZeroGuid(*bldGuid)) continue;

            synced += ApplySlotsToBuilding(bld, *bldGuid, slots);
        }
        return synced;
    }

    void __fastcall hook_apply_building_step(void* building, void* stepPtr, void* arg3)
    {
        g_orig_apply_step(building, stepPtr, arg3);
        if (g_installed.load(std::memory_order_acquire) && building)
        {
            SyncBuildingChildDPs(static_cast<UObject*>(building));
        }
    }
}

namespace BuildingDPGuid
{
    bool Install()
    {
        if (g_installed.load(std::memory_order_acquire)) return true;
        if (!is_enabled())
        {
            Output::send<LogLevel::Normal>(STR("[BuildingDPGuid] Disabled via MOD_BUILDING_DP_GUID_ENABLE=0\n"));
            return false;
        }

        uint8_t* base = nullptr;
        uint8_t* text = nullptr;
        size_t text_size = 0;
        if (!get_main_text_section(&base, &text, &text_size))
        {
            Output::send<LogLevel::Error>(STR("[BuildingDPGuid] Failed to locate main module .text section\n"));
            return false;
        }

        // AMTDeliveryPoint::SetDeliveryPointGuid(dp, &guid)
        const uint8_t set_guid_pat[] = {
            0x48, 0x89, 0x5C, 0x24, 0x08, 0x57, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x8B, 0xFA, 0x48, 0x8B, 0xD9,
            0xE8, 0x00, 0x00, 0x00, 0x00, 0x84, 0xC0, 0x74, 0x00, 0x0F, 0x10, 0x07, 0x48, 0x8B, 0x53, 0x28,
            0x41, 0xB8, 0x0A, 0x00, 0x00, 0x00, 0x48, 0x8B, 0xCB, 0x0F, 0x11, 0x83, 0xE0, 0x02, 0x00, 0x00,
            0xE8, 0x00, 0x00, 0x00, 0x00
        };
        const char* set_guid_mask =
            "xxxxxxxxxxxxxxxx"
            "x????xxx?xxxxxxx"
            "xxxxxxxxxxxxxxxx"
            "x????";

        // AMTBuilding::ApplyBuildingStep(building, stepPtr, arg3)
        // 0.7.21 recompiled the function (shorter prologue, no r13 push);
        // 0.7.20 prologue kept as a fallback for instances on the old build.
        const uint8_t apply_step_pat[] = {
            0x48, 0x89, 0x5C, 0x24, 0x20, 0x4C, 0x89, 0x44, 0x24, 0x18, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41,
            0x55, 0x41, 0x56, 0x41, 0x57, 0x48, 0x8B, 0xEC, 0x48, 0x81, 0xEC, 0x80, 0x00, 0x00, 0x00
        };
        const char* apply_step_mask = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx";

        const uint8_t apply_step_pat_0720[] = {
            0x48, 0x89, 0x5C, 0x24, 0x18, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57,
            0x48, 0x8D, 0x6C, 0x24, 0x80, 0x48, 0x81, 0xEC, 0x80, 0x01, 0x00, 0x00, 0x48, 0x8B, 0x05, 0x00,
            0x00, 0x00, 0x00, 0x48, 0x33, 0xC4, 0x48, 0x89, 0x45, 0x70, 0x4C, 0x8B, 0xE1, 0x4C, 0x89, 0x44,
            0x24, 0x70, 0x48, 0x8D, 0x8A, 0xE8, 0x00, 0x00, 0x00, 0x48, 0x8B, 0xF2, 0xE8
        };
        const char* apply_step_mask_0720 =
            "xxxxxxxxxxxxxxxx"
            "xxxxxxxxxxxxxxx?"
            "???xxxxxxxxxxxxx"
            "xxxxxxxxxxxxx";

        auto set_hits = scan_aob(text, text_size, set_guid_pat, set_guid_mask);
        if (set_hits.size() != 1)
        {
            Output::send<LogLevel::Error>(
                STR("[BuildingDPGuid] SetDeliveryPointGuid AOB hits={} (expected 1); not installing\n"),
                set_hits.size());
            return false;
        }

        auto step_hits = scan_aob(text, text_size, apply_step_pat, apply_step_mask);
        if (step_hits.size() != 1)
        {
            step_hits = scan_aob(text, text_size, apply_step_pat_0720, apply_step_mask_0720);
        }
        if (step_hits.size() != 1)
        {
            Output::send<LogLevel::Error>(
                STR("[BuildingDPGuid] ApplyBuildingStep AOB hits={} (expected 1); not installing\n"),
                step_hits.size());
            return false;
        }

        g_set_dp_guid = reinterpret_cast<SetDeliveryPointGuidFn>(set_hits[0]);

        void* orig_ptr = nullptr;
        if (!install_inline_hook(&g_apply_step_hook, step_hits[0], reinterpret_cast<void*>(&hook_apply_building_step), &orig_ptr))
        {
            Output::send<LogLevel::Error>(STR("[BuildingDPGuid] Failed to install ApplyBuildingStep inline hook\n"));
            g_set_dp_guid = nullptr;
            return false;
        }
        g_orig_apply_step = reinterpret_cast<ApplyBuildingStepFn>(orig_ptr);

        g_installed.store(true, std::memory_order_release);

        // Fallback hook in case Net_BuildingGuid replicates after ApplyBuildingStep.
        g_onrep_hook_ids = UObjectGlobals::RegisterHook(
            STR("/Script/MotorTown.MTBuilding:OnRep_BuildingGuid"),
            [](UnrealScriptFunctionCallableContext&, void*) {},
            [](UnrealScriptFunctionCallableContext& Context, void*) {
                if (g_installed.load(std::memory_order_acquire) && Context.Context)
                {
                    SyncBuildingChildDPs(Context.Context);
                }
            },
            nullptr);
        g_onrep_hook_registered = true;

        Output::send<LogLevel::Normal>(
            STR("[BuildingDPGuid] Installed (SetDeliveryPointGuid RVA=0x{:X}, ApplyBuildingStep RVA=0x{:X})\n"),
            static_cast<uintptr_t>(set_hits[0] - base),
            static_cast<uintptr_t>(step_hits[0] - base));
        return true;
    }

    void Uninstall()
    {
        g_installed.store(false, std::memory_order_release);
        if (g_onrep_hook_registered)
        {
            UObjectGlobals::UnregisterHook(STR("/Script/MotorTown.MTBuilding:OnRep_BuildingGuid"), g_onrep_hook_ids);
            g_onrep_hook_registered = false;
        }
        remove_inline_hook(&g_apply_step_hook);
        g_orig_apply_step = nullptr;
        g_set_dp_guid = nullptr;
    }

    AuditStats SyncAndAuditAll()
    {
        AuditStats stats{};
        stats.synced = SyncBuildingChildDPs(nullptr);

        std::vector<UObject*> dps;
        UObjectGlobals::FindAllOf(STR("MTDeliveryPoint"), dps);

        std::unordered_map<std::wstring, std::wstring> seen;
        for (UObject* dp : dps)
        {
            if (!IsLiveInstance(dp)) continue;
            auto* guidProp = PropertyCache::GetObjectProp(dp, STR("DeliveryPointGuid"));
            if (!guidProp) continue;
            const FGuid* g = guidProp->ContainerPtrToValuePtr<FGuid>(dp);
            if (!g) continue;

            ++stats.total;
            if (IsZeroGuid(*g))
            {
                ++stats.zero_guids;
                Output::send<LogLevel::Error>(
                    STR("[BuildingDPGuid] ERROR: zero DeliveryPointGuid on live DP {}\n"),
                    dp->GetName());
                continue;
            }

            std::wstring hex = FormatGuidHexW(*g);
            auto [it, inserted] = seen.emplace(hex, dp->GetName());
            if (!inserted)
            {
                ++stats.collisions;
                Output::send<LogLevel::Error>(
                    STR("[BuildingDPGuid] ERROR: duplicate DeliveryPointGuid {} on {} (already used by {})\n"),
                    hex,
                    dp->GetName(),
                    it->second);
            }
        }

        Output::send<LogLevel::Normal>(
            STR("[BuildingDPGuid] Audit: total={} synced={} zero={} collisions={}\n"),
            stats.total, stats.synced, stats.zero_guids, stats.collisions);
        return stats;
    }
}
