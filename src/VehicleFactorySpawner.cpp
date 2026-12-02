#include "VehicleFactorySpawner.h"

#include <string>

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
            UObject* ratio = ReadObjectProp(spawn_point, STR("InventoryRatioComponent"));
            if (!ratio)
            {
                l.set_string("spawned=" + to_string(spawn_point->GetName()) +
                             " veh_set=" + (veh_set ? "1" : "0") + " err:no-ratio-component");
                return 1;
            }

            const bool dp_set = SetObjectProp(ratio, STR("DeliveryPoint"), dp);
            const bool key_set = SetNameProp(ratio, STR("CargoKey"), to_wstring(cargo_key).c_str());

            std::string status = "spawned=" + to_string(spawn_point->GetName());
            status += " veh_set=" + std::string(veh_set ? "1" : "0");
            status += " veh=" + PropText(spawn_point, STR("VehicleClass"));
            status += " dp_set=" + std::string(dp_set ? "1" : "0");
            status += " ratio_dp=" + PropText(ratio, STR("DeliveryPoint"));
            status += " key_set=" + std::string(key_set ? "1" : "0");
            status += " ratio_key=" + PropText(ratio, STR("CargoKey"));
            status += " ratio_input=" + PropText(ratio, STR("bInputInventory"));
            status += " ratio_auto=" + PropText(ratio, STR("bAutoFindNearestDeliveryPoint"));

            l.set_string(status);
            return 1;
        });
    }
}
