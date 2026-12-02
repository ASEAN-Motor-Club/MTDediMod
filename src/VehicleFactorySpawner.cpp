#include "VehicleFactorySpawner.h"

#include <string>
#include <vector>

#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UClass.hpp>
#include <Unreal/AActor.hpp>
#include <Unreal/World.hpp>
#include <Unreal/FString.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/NameTypes.hpp>
#include <Unreal/UnrealCoreStructs.hpp>
#include <LuaType/LuaUObject.hpp>

using namespace RC;
using namespace RC::Unreal;

namespace VehicleFactorySpawner
{
    namespace
    {
        // Read a reflected property's value as text. FProperty::ExportTextItem is the
        // same path the mod already uses for struct dumping, and it works for object
        // references and FNames alike, so the returned status line is real evidence
        // rather than "the setter returned ok".
        auto PropText(UObject* object, const TCHAR* prop_name) -> std::string
        {
            if (!object)
            {
                return "<no-object>";
            }
            auto* prop = object->GetPropertyByNameInChain(prop_name);
            if (!prop)
            {
                return "<no-prop>";
            }
            void* value_ptr = prop->ContainerPtrToValuePtr<void>(object);
            if (!value_ptr)
            {
                return "<no-value-ptr>";
            }
            FString text;
            prop->ExportTextItem(text, value_ptr, nullptr, object, 0);
            return to_string(*text);
        }

        auto SetObjectProp(UObject* object, const TCHAR* prop_name, UObject* value) -> bool
        {
            if (!object)
            {
                return false;
            }
            auto* prop = object->GetPropertyByNameInChain(prop_name);
            if (!prop)
            {
                return false;
            }
            void* value_ptr = prop->ContainerPtrToValuePtr<void>(object);
            if (!value_ptr)
            {
                return false;
            }
            *static_cast<UObject**>(value_ptr) = value;
            return true;
        }

        auto SetNameProp(UObject* object, const TCHAR* prop_name, const TCHAR* value) -> bool
        {
            if (!object)
            {
                return false;
            }
            auto* prop = object->GetPropertyByNameInChain(prop_name);
            if (!prop)
            {
                return false;
            }
            void* value_ptr = prop->ContainerPtrToValuePtr<void>(object);
            if (!value_ptr)
            {
                return false;
            }
            *static_cast<FName*>(value_ptr) = FName(value);
            return true;
        }

        auto ReadObjectProp(UObject* object, const TCHAR* prop_name) -> UObject*
        {
            if (!object)
            {
                return nullptr;
            }
            auto* prop = object->GetPropertyByNameInChain(prop_name);
            if (!prop)
            {
                return nullptr;
            }
            void* value_ptr = prop->ContainerPtrToValuePtr<void>(object);
            if (!value_ptr)
            {
                return nullptr;
            }
            return *static_cast<UObject**>(value_ptr);
        }

        auto IsLive(UObject* object) -> bool
        {
            return object != nullptr &&
                   !object->HasAnyFlags(static_cast<EObjectFlags>(RF_BeginDestroyed | RF_FinishDestroyed));
        }

        struct PendingEntry
        {
            UObject* spawn_point;
            UObject* delivery_point;
            std::string cargo_key;
        };

        std::vector<PendingEntry> g_pending;

        // Wire DeliveryPoint + CargoKey on the live ratio component.
        // Empty string means "component not there yet"; otherwise a status line.
        auto Wire(UObject* spawn_point, UObject* delivery_point, const TCHAR* cargo_key) -> std::string
        {
            UObject* ratio = ReadObjectProp(spawn_point, STR("InventoryRatioComponent"));
            if (!ratio)
            {
                return {};
            }

            const bool dp_set = SetObjectProp(ratio, STR("DeliveryPoint"), delivery_point);
            const bool key_set = SetNameProp(ratio, STR("CargoKey"), cargo_key);

            std::string out = "dp_set=" + std::string(dp_set ? "1" : "0");
            out += " ratio_dp=" + PropText(ratio, STR("DeliveryPoint"));
            out += " key_set=" + std::string(key_set ? "1" : "0");
            out += " ratio_key=" + PropText(ratio, STR("CargoKey"));
            out += " ratio_input=" + PropText(ratio, STR("bInputInventory"));
            out += " ratio_auto=" + PropText(ratio, STR("bAutoFindNearestDeliveryPoint"));
            return out;
        }
    }

    void RegisterLuaFunctions(RC::LuaMadeSimple::Lua& lua)
    {
        // MTVehSpawner_Attach(delivery_point_object, x, y, z, vehicle_class_path, cargo_key)
        // -> status string naming every value read back after the write.
        lua.register_function("MTVehSpawner_Attach", [](const RC::LuaMadeSimple::Lua& l) -> int {
            if (l.get_stack_size() < 6)
            {
                l.set_string("err:need 6 args (dp, x, y, z, vehicleClassPath, cargoKey)");
                return 1;
            }

            auto& dp_ud = l.get_userdata<RC::LuaType::UObject>();
            auto* dp = dp_ud.get_remote_cpp_object();
            const double x = l.get_number();
            const double y = l.get_number();
            const double z = l.get_number();
            const std::string vehicle_class_path = std::string(l.get_string());
            const std::string cargo_key = std::string(l.get_string());

            if (!dp)
            {
                l.set_string("err:no-delivery-point");
                return 1;
            }

            UWorld* world = dp->GetWorld();
            if (!world)
            {
                l.set_string("err:no-world");
                return 1;
            }

            auto* sp_class = UObjectGlobals::StaticFindObject<UClass*>(
                nullptr, nullptr, STR("/Script/MotorTown.MTDealerVehicleSpawnPoint"));
            if (!sp_class)
            {
                l.set_string("err:no-spawn-point-class");
                return 1;
            }

            auto* vehicle_class = UObjectGlobals::StaticFindObject<UClass*>(
                nullptr, nullptr, to_wstring(vehicle_class_path).c_str());
            if (!vehicle_class)
            {
                l.set_string("err:no-vehicle-class " + vehicle_class_path);
                return 1;
            }

            FVector location{};
            location.SetX(x);
            location.SetY(y);
            location.SetZ(z);
            FRotator rotation{};

            AActor* spawn_point = world->SpawnActor(sp_class, &location, &rotation);
            if (!spawn_point)
            {
                l.set_string("err:spawn-failed");
                return 1;
            }

            const bool veh_set = SetObjectProp(spawn_point, STR("VehicleClass"), vehicle_class);

            std::string status = "spawned=" + to_string(spawn_point->GetName());
            status += " veh_set=" + std::string(veh_set ? "1" : "0");
            status += " veh=" + PropText(spawn_point, STR("VehicleClass"));

            // The ratio component is created at runtime (BeginPlay), so a freshly
            // spawned actor does not have it yet. Keep the pair queued and let
            // MTVehSpawner_Poll retry until it appears.
            const std::string wire_status = Wire(spawn_point, dp, to_wstring(cargo_key).c_str());
            if (wire_status.empty())
            {
                g_pending.push_back({spawn_point, dp, cargo_key});
                status += " ratio=pending";
            }
            else
            {
                status += " " + wire_status;
            }

            l.set_string(status);
            return 1;
        });

        // MTVehSpawner_Wire(spawn_point, delivery_point, cargo_key) -> status
        // Adopt a spawn point that already exists (e.g. one spawned before a mod
        // reload) instead of spawning a duplicate.
        lua.register_function("MTVehSpawner_Wire", [](const RC::LuaMadeSimple::Lua& l) -> int {
            if (l.get_stack_size() < 3)
            {
                l.set_string("err:need 3 args (spawnPoint, dp, cargoKey)");
                return 1;
            }
            auto& sp_ud = l.get_userdata<RC::LuaType::UObject>();
            auto* sp = sp_ud.get_remote_cpp_object();
            auto& dp_ud = l.get_userdata<RC::LuaType::UObject>();
            auto* dp = dp_ud.get_remote_cpp_object();
            const std::string cargo_key = std::string(l.get_string());

            if (!IsLive(sp) || !IsLive(dp))
            {
                l.set_string("err:dead-object");
                return 1;
            }

            const std::string wire_status = Wire(sp, dp, to_wstring(cargo_key).c_str());
            if (wire_status.empty())
            {
                g_pending.push_back({sp, dp, cargo_key});
                l.set_string("adopted=" + to_string(sp->GetName()) + " ratio=pending");
                return 1;
            }
            l.set_string("adopted=" + to_string(sp->GetName()) + " " + wire_status);
            return 1;
        });

        // MTVehSpawner_Poll() -> status of any pending spawn points that have since
        // grown their InventoryRatioComponent ("none" when the queue is empty).
        lua.register_function("MTVehSpawner_Poll", [](const RC::LuaMadeSimple::Lua& l) -> int {
            std::string out;
            for (auto it = g_pending.begin(); it != g_pending.end();)
            {
                if (!IsLive(it->spawn_point) || !IsLive(it->delivery_point))
                {
                    it = g_pending.erase(it);
                    continue;
                }
                const std::string wire_status = Wire(it->spawn_point, it->delivery_point, to_wstring(it->cargo_key).c_str());
                if (wire_status.empty())
                {
                    ++it;
                    continue;
                }
                out += "[" + to_string(it->spawn_point->GetName()) + " " + wire_status + "]";
                it = g_pending.erase(it);
            }
            l.set_string(out.empty() ? std::string("none") : out);
            return 1;
        });
    }
}
