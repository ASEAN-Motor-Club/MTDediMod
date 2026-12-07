#pragma once

#include <LuaMadeSimple/LuaMadeSimple.hpp>

namespace CompanyVehicleSpawner
{
    // Scans Server binary for BuildSpawnParams, HandoverToAI, and IsAdminCheck,
    // and extracts the admin auth offset. Safe no-op on mismatch (status.ready = false).
    bool Install();

    void Uninstall();

    // Registers MTCompanySpawnerStatus, MTListCorporations, and MTSpawnCompanyVehicle.
    void RegisterLuaFunctions(RC::LuaMadeSimple::Lua& lua);
}
