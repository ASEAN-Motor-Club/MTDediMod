#pragma once

#include <LuaMadeSimple/LuaMadeSimple.hpp>

// Native half of the AMC vehicle-factory mechanic.
//
// Lua can create a native MTDealerVehicleSpawnPoint but cannot configure its
// InventoryRatioComponent: reading a float property off the handle the Lua API
// returns yields a stray UObject, and object/FName writes silently land nowhere,
// so the component keeps its defaults and the point spawns a car unconditionally.
// Here the same component is reached through the reflected property on the real
// instance, which is what the engine reads.
namespace VehicleFactorySpawner
{
    void RegisterLuaFunctions(RC::LuaMadeSimple::Lua& lua);
}
