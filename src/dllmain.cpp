#include "dllmain.h"
#include <cmath>
#include <Mod/CppUserModBase.hpp>
#include <DynamicOutput/DynamicOutput.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UScriptStruct.hpp>
#include <Unreal/Property/FStructProperty.hpp>
#include <Unreal/Property/FArrayProperty.hpp>
#include <Unreal/Property/FObjectProperty.hpp>
#include <Unreal/AGameModeBase.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#include <LuaType/LuaUObject.hpp>
#include <Unreal/UFunction.hpp>
#include <Unreal/UEnum.hpp>
#include <Unreal/FProperty.hpp>

#include "webserver.h"
#include "LuaHttpServer.h"
#include "statics.h"
#include "HookManager.h"
#include "LocationSampler.h"
#include "TickProfiler.h"
#include "PropertyCache.h"
#include "AdminHide.h"
#include "TrafficNormalizer.h"

using namespace RC;
using namespace RC::Unreal;

MotorTownMods::MotorTownMods()
	: CppUserModBase()
{
	ModName = ModStatics::GetModName();
	ModVersion = ModStatics::GetVersion();
	ModDescription = STR("Mods for Motor Town and Motor Town dedicated server");
	ModAuthors = STR("drpsyko101");
	// Do not change this unless you want to target a UE4SS version
	// other than the one you're currently building with somehow.
	//ModIntendedSDKVersion = STR("2.6");

	Output::send<LogLevel::Verbose>(STR("[{}] mod loaded\n"), ModName);
}

MotorTownMods::~MotorTownMods()
{
	// Unregister native hooks and the location tick hook before the generic
	// UnregisterAllHooks sweep so trampolines and FCallbacks release cleanly.
	TrafficNormalizer::Uninstall();
	LocationSampler::Get().Stop();
	HookManager::UnregisterAllHooks();
}

static std::string FormatGuid(const FGuid* guid)
{
	if (!guid) return "";
	return std::format(
		"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
		guid->A,
		(guid->B >> 16),
		(guid->B & 0xFFFF),
		(guid->C >> 16),
		(guid->C & 0xFFFF),
		guid->D
	);
}

// Check if a character display name has a wanted (*) or RP-mode (R) tag.
// Tag format from player_tags.py: [(?=[CMGPR*])[CMGPR\d*]+]\s*
// R and * are unique to RP mode and wanted stars respectively.
static bool should_block_teleport(const std::string& name)
{
	if (name.empty() || name[0] != '[') return false;
	auto close = name.find(']');
	if (close == std::string::npos || close < 2) return false;
	for (size_t i = 1; i < close; ++i) {
		if (name[i] == 'R' || name[i] == '*') return true;
	}
	return false;
}

// Get current world location and display name from PlayerController → PlayerState.
// Returns {location, name} — either may be nullopt if resolution fails.
static std::pair<std::optional<FVector>, std::optional<std::string>> get_player_state_info(UObject* PlayerController)
{
	auto* PSProp = PropertyCache::GetObjectProp(PlayerController, STR("PlayerState"));
	if (!PSProp) {
		Output::send<LogLevel::Warning>(STR("get_player_state_info: PlayerState prop not found on PC={}\n"), fmt::ptr(PlayerController));
		return {std::nullopt, std::nullopt};
	}
	auto* PS = *PSProp->ContainerPtrToValuePtr<UObject*>(PlayerController);
	if (!PS) {
		Output::send<LogLevel::Warning>(STR("get_player_state_info: PlayerState is null\n"));
		return {std::nullopt, std::nullopt};
	}
	Output::send<LogLevel::Verbose>(STR("get_player_state_info: PS={}\n"), fmt::ptr(PS));

	std::optional<FVector> loc;
	auto* LocProp = PropertyCache::GetObjectProp(PS, STR("Location"));
	if (LocProp) {
		auto* loc_ptr = LocProp->ContainerPtrToValuePtr<FVector>(PS);
		if (loc_ptr) loc = *loc_ptr;
	}
	Output::send<LogLevel::Verbose>(STR("get_player_state_info: Location prop={} loc={}\n"),
		LocProp ? STR("found") : STR("null"), loc ? STR("ok") : STR("null"));

	std::optional<std::string> name;
	// Try Net_AccountNickname first (on AMTPlayerState), then PlayerNamePrivate (base APlayerState)
	auto Name = PropertyCache::GetObjectValue<FString>(PS, STR("Net_AccountNickname"));
	if (!Name || !Name->GetCharArray().GetData()) {
		Name = PropertyCache::GetObjectValue<FString>(PS, STR("PlayerNamePrivate"));
	}
	if (Name && Name->GetCharArray().GetData()) {
		name = to_string(Name->GetCharArray().GetData());
	}
	Output::send<LogLevel::Verbose>(STR("get_player_state_info: Name prop={} name={}\n"),
		Name ? STR("found") : STR("null"), name ? to_wstring(*name) : STR("<none>"));

	return {loc, name};
}

// Returns the cargo's effective unit weight in kg. The game leaves the
// replicated Net_Weight at 0 for pallet/box-class cargo (no WeightRange in
// the Cargos row); the true mass only exists on the spawned actor's physics
// body (stored MassInKgOverride for most, engine-computed from the physical
// material for beds). Read the runtime root-component mass via GetMass so
// the fraud payment model gets the same weight the game prices from.
// Containers always carry a nonzero Net_Weight, so they never hit the
// fallback and stay weight-blind by design.
//
// Resolution order:
//  1. BodyInstance.MassInKgOverride on the cargo's own root component — the
//     static per-cargo mass the game ships for pallet/box cargo. Exact and
//     unaffected by welding/strapping (which merges the cargo body into the
//     carrier's aggregate, breaking runtime GetMass).
//  2. Runtime GetMass when the cargo body is free-standing (not attached).
//  3. Runtime GetMass minus the carrier's estimated self mass when welded —
//     best-effort (default-parts estimate; see vehicle_mass_data.h). Only
//     used when the subtraction is plausible (positive); otherwise the raw
//     combined mass is returned and a warning is logged.
#include "vehicle_mass_data.h"

static const MTVehicleSelfMass* FindVehicleSelfMass(const UObject* obj)
{
	if (!obj) return nullptr;
	const auto cls = obj->GetClassPrivate();
	if (!cls) return nullptr;
	// GetFullName() (wide-char StringType) -> "/Game/.../Tavan.Tavan_C";
	// take the tail after the object separator and strip the Blueprint _C.
	std::wstring full = cls->GetFullName();
	const size_t dot = full.find_last_of(L'.');
	std::wstring leaf = (dot == std::wstring::npos) ? full : full.substr(dot + 1);
	if (leaf.size() > 2 && leaf.compare(leaf.size() - 2, 2, L"_C") == 0)
		leaf.resize(leaf.size() - 2);
	const std::string base = to_string(leaf.c_str());
	for (const auto& entry : kVehicleSelfMasses)
	{
		if (base == entry.id)
			return &entry;
	}
	return nullptr;
}

static std::optional<float> ResolveCargoUnitWeight(UObject* cargo, const float* NetWeight)
{
	if (!cargo) return std::nullopt;
	if (NetWeight && *NetWeight > 0.0f) return *NetWeight;

	auto RootProp = static_cast<FObjectProperty*>(cargo->GetPropertyByNameInChain(STR("RootComponent")));
	if (!RootProp) return std::nullopt;
	auto rc_slot = RootProp->ContainerPtrToValuePtr<UObject*>(cargo);
	if (!rc_slot || *rc_slot == nullptr) return std::nullopt;

	UObject* root = *rc_slot;

	// 1) Static mass override on the cargo's own body.
	auto BodyProp = static_cast<FStructProperty*>(root->GetPropertyByNameInChain(STR("BodyInstance")));
	if (BodyProp)
	{
		void* body = BodyProp->ContainerPtrToValuePtr<void>(root);
		auto OvrProp = PropertyCache::GetStructField(BodyProp->GetStruct(), STR("MassInKgOverride"));
		if (body && OvrProp)
		{
			auto ovr = OvrProp->ContainerPtrToValuePtr<float>(body);
			if (ovr && *ovr > 0.0f) return *ovr;
		}
	}

	UFunction* GetMassFn = root->GetFunctionByNameInChain(STR("GetMass"));
	if (!GetMassFn) return std::nullopt;

	float mass = 0.0f;
	root->ProcessEvent(GetMassFn, &mass);
	if (mass <= 0.0f) return std::nullopt;

	// 2) Free-standing cargo body: the runtime mass is the cargo alone.
	UObject* attach_parent = nullptr;
	if (UFunction* AttachParentFn = root->GetFunctionByNameInChain(STR("GetAttachParent")))
		root->ProcessEvent(AttachParentFn, &attach_parent);
	if (!attach_parent) return mass;

	// 3) Welded/strapped: GetMass returned the carrier's aggregate body mass.
	// Walk the attachment chain to the owning vehicle and subtract its
	// estimated self mass (chassis + default parts).
	UObject* parent = attach_parent;
	UObject* vehicle = nullptr;
	for (int hops = 0; hops < 8 && parent; ++hops)
	{
		UObject* owner = nullptr;
		if (UFunction* OwnerFn = parent->GetFunctionByNameInChain(STR("GetOwner")))
			parent->ProcessEvent(OwnerFn, &owner);
		if (!owner) break;
		vehicle = owner;
		if (FindVehicleSelfMass(owner))
			break;
		UObject* next_actor = nullptr;
		if (UFunction* Fn = owner->GetFunctionByNameInChain(STR("GetAttachParentActor")))
			owner->ProcessEvent(Fn, &next_actor);
		parent = next_actor;
	}

	if (!vehicle)
	{
		Output::send<LogLevel::Warning>(STR("ResolveCargoUnitWeight: welded cargo has no resolvable carrier, returning combined mass {}\n"), mass);
		return mass;
	}

	const MTVehicleSelfMass* self = FindVehicleSelfMass(vehicle);
	if (!self)
	{
		Output::send<LogLevel::Warning>(STR("ResolveCargoUnitWeight: welded cargo on unknown vehicle {}, returning combined mass {}\n"), vehicle->GetClassPrivate()->GetFullName(), mass);
		return mass;
	}

	const float self_mass = self->chassis_kg + self->default_parts_kg;
	const float cargo_mass = mass - self_mass;
	if (cargo_mass <= 0.0f)
	{
		Output::send<LogLevel::Warning>(STR("ResolveCargoUnitWeight: welded cargo subtraction implausible (body={}, self={} on {}), returning combined mass\n"), mass, self_mass, vehicle->GetClassPrivate()->GetFullName());
		return mass;
	}
	Output::send<LogLevel::Verbose>(STR("ResolveCargoUnitWeight: welded cargo {} body={} self={} -> {}\n"), vehicle->GetClassPrivate()->GetFullName(), mass, self_mass, cargo_mass);
	return cargo_mass;
}

auto MotorTownMods::on_unreal_init() -> void
{
	HookManager::UnregisterAllHooks(); // Prevent duplicate hooks on hot-reload if destructor wasn't fully processed
	PropertyCache::Clear(); // Drop stale FProperty* pointers from previous session

	// Optional: force the replicated bIsAdmin flag to false so no client ever
	// renders the admin star / "(Admin)" suffix. Server-side only, env gated.
	if (const char* hide = getenv("MOD_HIDE_ADMIN_FLAG"); hide && std::string(hide) == "1")
	{
		AdminHide::Install();
	}

	// Normalize AI traffic density across dense urban and sparse rural roads
	// (disable with MOD_TRAFFIC_NORM_ENABLE=0).
	TrafficNormalizer::Install();

	// Init API server
	auto server = Webserver::Get();

	// Start Lua HTTP server (handles MOD_SERVER_PORT)
	int lua_port = 5001;
	if (const char* val = getenv("MOD_SERVER_PORT"))
	{
		lua_port = atoi(val);
	}
	LuaHttpServer::Get()->Start(lua_port);

	// Start the player-location sampler. Default 2 Hz; MOD_LOCATION_SNAPSHOT_HZ
	// overrides. Values outside [0.5, 10] are clamped inside Start().
	// Set MOD_LOCATION_SAMPLER_ENABLE=0 to disable entirely (for FPS comparison).
	bool loc_sampler_enabled = true;
	if (const char* val = getenv("MOD_LOCATION_SAMPLER_ENABLE"))
	{
		if (val[0] == '0' && val[1] == '\0') loc_sampler_enabled = false;
	}
	if (loc_sampler_enabled)
	{
		float loc_hz = 2.0f;
		if (const char* val = getenv("MOD_LOCATION_SNAPSHOT_HZ"))
		{
			float parsed = static_cast<float>(atof(val));
			if (parsed > 0.0f) loc_hz = parsed;
		}
		LocationSampler::Get().Start(loc_hz);
	}

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerCargoArrived"),
		"ServerCargoArrived",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			json::array cargos_payload;
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction() ? Context.TheStack.CurrentNativeFunction() : *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			auto CargosProperty = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Cargos"));
			const auto& cargos = CargosProperty->ContainerPtrToValuePtr<TArray<UObject*>>(Context.TheStack.Locals());
			if (cargos == nullptr) {
				return false;
			}
			for (const auto& cargo : *cargos) {
				if (cargo == nullptr) {
					continue;
				}
				const auto& CargoKey = PropertyCache::GetObjectValue<FName>(cargo, STR("Net_CargoKey"));
				const auto& Damage = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Damage"));
				const auto& Weight = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Weight"));
				const auto& TimeLeftSeconds = PropertyCache::GetObjectValue<float>(cargo, STR("Net_TimeLeftSeconds"));
				const auto& DeliveryId = PropertyCache::GetObjectValue<int32>(cargo, STR("Net_DeliveryId"));
				const auto& DestinationLocation = PropertyCache::GetObjectValue<FVector>(cargo, STR("Net_DestinationLocation"));
				const auto& SenderAbsoluteLocation = PropertyCache::GetObjectValue<FVector>(cargo, STR("Net_SenderAbsoluteLocation"));
				auto PaymentProperty = static_cast<FStructProperty*>(PropertyCache::GetObjectProp(cargo, STR("Net_Payment")));
				if (!PaymentProperty) continue; // Safety check

				auto TopLevelPayment = PaymentProperty->GetStruct();
				auto Payment = PaymentProperty->ContainerPtrToValuePtr<void>(cargo);
				if (Payment == nullptr) continue; // Safety check

				auto BaseValueProperty = PropertyCache::GetStructField(TopLevelPayment, STR("BaseValue"));
				if (!BaseValueProperty) continue; // Safety check

				auto BasePayment = BaseValueProperty->ContainerPtrToValuePtr<int64>(Payment);

				if (!CargoKey || !Damage || !Weight || !TimeLeftSeconds || !DeliveryId || !DestinationLocation || !SenderAbsoluteLocation || !BasePayment) {
					Output::send<LogLevel::Warning>(STR("Skipping cargo in ServerCargoArrived hook due to null property."));
					continue;
				}
				const float effective_weight = ResolveCargoUnitWeight(cargo, Weight).value_or(0.0f);

				json::object destination_location_obj;
				destination_location_obj["X"] = static_cast<int>(std::round(DestinationLocation->X()));
				destination_location_obj["Y"] = static_cast<int>(std::round(DestinationLocation->Y()));
				destination_location_obj["Z"] = static_cast<int>(std::round(DestinationLocation->Z()));
				json::object sender_location_obj;
				sender_location_obj["X"] = static_cast<int>(std::round(SenderAbsoluteLocation->X()));
				sender_location_obj["Y"] = static_cast<int>(std::round(SenderAbsoluteLocation->Y()));
				sender_location_obj["Z"] = static_cast<int>(std::round(SenderAbsoluteLocation->Z()));

				cargos_payload.push_back({
					{"Net_CargoKey", json::string(to_string(CargoKey->ToString()))},
					{"Net_DeliveryId", *DeliveryId},
					{"Net_Payment", *BasePayment},
					{"Net_Damage", *Damage},
					{"Net_Weight", effective_weight},
					{"Net_TimeLeftSeconds", *TimeLeftSeconds},
					{"Net_DestinationLocation", destination_location_obj},
					{"Net_SenderAbsoluteLocation", sender_location_obj}
					});
			}
			event_data["Cargos"] = cargos_payload;
			return true;
		}
	);

	// ServerLoadCargo: DISABLED — replaced by Lua hook in CargoManager.lua.
	// The C++ post-hook had multiple safety checks (ObjectFlags, InternalFlags, null,
	// missing properties) that silently returned false, causing the event to never reach
	// the backend. The Lua hook runs on the game thread with stable object references
	// and does not suffer from FAsyncLoadingThread race conditions.
	//
	// Previously a pre-hook (crash hash 49693C391E78AB2A79B10F68E0C919823E80BAF3),
	// then a post-hook with safety guards that silently dropped events.
	// See CHANGELOG: server/v0.35.0-rc2 (disabled), rc3 (re-enabled as post-hook),
	// and now replaced by Lua hook.

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerPickupCargo"),
		"ServerPickupCargo",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction();
			if (!FunctionBeingExecuted) {
				Output::send<LogLevel::Warning>(STR("ServerPickupCargo: FunctionBeingExecuted is null\n"));
				return false;
			}

			// --- Extract Cargo (AMTCargo) from function params ---
			auto CargoProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Cargo")));
			if (!CargoProp) {
				Output::send<LogLevel::Warning>(STR("ServerPickupCargo: Cargo property not found\n"));
				return false;
			}

			const auto& CargoPtr = CargoProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (CargoPtr == nullptr || *CargoPtr == nullptr) {
				Output::send<LogLevel::Warning>(STR("ServerPickupCargo: Cargo object is null\n"));
				return false;
			}
			auto cargo = *CargoPtr;

			// --- Extract cargo properties ---
			const auto& CargoKey = PropertyCache::GetObjectValue<FName>(cargo, STR("Net_CargoKey"));
			const auto& Damage = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Damage"));
			const auto& Weight = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Weight"));
			const auto& TimeLeftSeconds = PropertyCache::GetObjectValue<float>(cargo, STR("Net_TimeLeftSeconds"));
			const auto& DeliveryId = PropertyCache::GetObjectValue<int32>(cargo, STR("Net_DeliveryId"));

			if (!CargoKey) {
				Output::send<LogLevel::Warning>(STR("ServerPickupCargo: CargoKey is null\n"));
				return false;
			}

			json::object cargo_obj;
			cargo_obj["Net_CargoKey"] = json::string(to_string(CargoKey->ToString()));
			if (DeliveryId) cargo_obj["Net_DeliveryId"] = *DeliveryId;
			if (Damage) cargo_obj["Net_Damage"] = *Damage;
			if (Weight) cargo_obj["Net_Weight"] = ResolveCargoUnitWeight(cargo, Weight).value_or(0.0f);
			if (TimeLeftSeconds) cargo_obj["Net_TimeLeftSeconds"] = *TimeLeftSeconds;

			// --- Extract Payment (optional) ---
			auto PaymentProperty = static_cast<FStructProperty*>(PropertyCache::GetObjectProp(cargo, STR("Net_Payment")));
			if (PaymentProperty) {
				auto TopLevelPayment = PaymentProperty->GetStruct();
				auto Payment = PaymentProperty->ContainerPtrToValuePtr<void>(cargo);
				if (Payment && TopLevelPayment) {
					auto BaseValueProperty = PropertyCache::GetStructField(TopLevelPayment, STR("BaseValue"));
					if (BaseValueProperty) {
						auto BasePayment = BaseValueProperty->ContainerPtrToValuePtr<int64>(Payment);
						if (BasePayment) {
							cargo_obj["Net_Payment"] = *BasePayment;
						}
					}
				}
			}

			// --- Extract previous owner info (optional) ---
			auto OwnerNameProp = PropertyCache::GetObjectProp(cargo, STR("Net_OwnerName"));
			if (OwnerNameProp) {
				const auto& OwnerName = OwnerNameProp->ContainerPtrToValuePtr<FString>(cargo);
				if (OwnerName && OwnerName->GetCharArray().GetData()) {
					cargo_obj["Net_OwnerName"] = json::string(to_string(OwnerName->GetCharArray().GetData()));
				}
			}

			// Server_LastMovementOwnerPC -> PlayerState -> CharacterGuid (optional)
			auto LastOwnerPCProp = static_cast<FObjectProperty*>(
				PropertyCache::GetObjectProp(cargo, STR("Server_LastMovementOwnerPC")));
			if (LastOwnerPCProp) {
				const auto& LastOwnerPC = LastOwnerPCProp->ContainerPtrToValuePtr<UObject*>(cargo);
				if (LastOwnerPC && *LastOwnerPC) {
					const auto& PrevPlayerState = PropertyCache::GetObjectValue<UObject*>(*LastOwnerPC, STR("PlayerState"));
					if (PrevPlayerState && *PrevPlayerState) {
						const auto& PrevCharGuid = PropertyCache::GetObjectValue<FGuid>(*PrevPlayerState, STR("CharacterGuid"));
						if (PrevCharGuid) {
							cargo_obj["PreviousOwnerCharacterGuid"] = json::string(std::format(
								"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
								PrevCharGuid->A,
								(PrevCharGuid->B >> 16),
								(PrevCharGuid->B & 0xFFFF),
								(PrevCharGuid->C >> 16),
								(PrevCharGuid->C & 0xFFFF),
								PrevCharGuid->D
							));
						}
					}
				}
			}

			event_data["Cargo"] = cargo_obj;
			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerDespawnCargo"),
		"ServerDespawnCargo",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			// --- Extract Cargo (AMTCargo) from function params ---
			auto CargoProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Cargo")));
			if (!CargoProp) {
				Output::send<LogLevel::Warning>(STR("ServerDespawnCargo: Cargo property not found\n"));
				return false;
			}

			const auto& CargoPtr = CargoProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (CargoPtr == nullptr || *CargoPtr == nullptr) {
				Output::send<LogLevel::Warning>(STR("ServerDespawnCargo: Cargo object is null\n"));
				return false;
			}
			auto cargo = *CargoPtr;

			// --- Extract cargo properties ---
			const auto& CargoKey = PropertyCache::GetObjectValue<FName>(cargo, STR("Net_CargoKey"));
			const auto& Damage = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Damage"));
			const auto& Weight = PropertyCache::GetObjectValue<float>(cargo, STR("Net_Weight"));
			const auto& TimeLeftSeconds = PropertyCache::GetObjectValue<float>(cargo, STR("Net_TimeLeftSeconds"));
			const auto& DeliveryId = PropertyCache::GetObjectValue<int32>(cargo, STR("Net_DeliveryId"));
			const auto& DestinationLocation = PropertyCache::GetObjectValue<FVector>(cargo, STR("Net_DestinationLocation"));
			const auto& SenderAbsoluteLocation = PropertyCache::GetObjectValue<FVector>(cargo, STR("Net_SenderAbsoluteLocation"));
			auto PaymentProperty = static_cast<FStructProperty*>(PropertyCache::GetObjectProp(cargo, STR("Net_Payment")));
			if (!PaymentProperty) return false;

			auto TopLevelPayment = PaymentProperty->GetStruct();
			auto Payment = PaymentProperty->ContainerPtrToValuePtr<void>(cargo);
			if (Payment == nullptr) return false;

			auto BaseValueProperty = PropertyCache::GetStructField(TopLevelPayment, STR("BaseValue"));
			if (!BaseValueProperty) return false;

			auto BasePayment = BaseValueProperty->ContainerPtrToValuePtr<int64>(Payment);

			if (!CargoKey || !Damage || !Weight || !TimeLeftSeconds || !DeliveryId || !DestinationLocation || !SenderAbsoluteLocation || !BasePayment) {
				Output::send<LogLevel::Warning>(STR("ServerDespawnCargo: missing cargo property\n"));
				return false;
			}
			const float effective_weight = ResolveCargoUnitWeight(cargo, Weight).value_or(0.0f);

			json::object destination_location_obj;
			destination_location_obj["X"] = static_cast<int>(std::round(DestinationLocation->X()));
			destination_location_obj["Y"] = static_cast<int>(std::round(DestinationLocation->Y()));
			destination_location_obj["Z"] = static_cast<int>(std::round(DestinationLocation->Z()));
			json::object sender_location_obj;
			sender_location_obj["X"] = static_cast<int>(std::round(SenderAbsoluteLocation->X()));
			sender_location_obj["Y"] = static_cast<int>(std::round(SenderAbsoluteLocation->Y()));
			sender_location_obj["Z"] = static_cast<int>(std::round(SenderAbsoluteLocation->Z()));

			json::object cargo_obj;
			cargo_obj["Net_CargoKey"] = json::string(to_string(CargoKey->ToString()));
			cargo_obj["Net_DeliveryId"] = *DeliveryId;
			cargo_obj["Net_Payment"] = *BasePayment;
			cargo_obj["Net_Damage"] = *Damage;
			cargo_obj["Net_Weight"] = effective_weight;
			cargo_obj["Net_TimeLeftSeconds"] = *TimeLeftSeconds;
			cargo_obj["Net_DestinationLocation"] = destination_location_obj;
			cargo_obj["Net_SenderAbsoluteLocation"] = sender_location_obj;

			event_data["Cargo"] = cargo_obj;
			return true;
		}
	);

	// ServerResetVehicleAt: custom callback with teleport blocking DISABLED
	// Moved to Lua (RPManager.lua). Reverting to simple event registration.
	// C++ blocking logic preserved below for reference:
	/*
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerResetVehicleAt"),
		"ServerResetVehicleAt",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			// --- Extract Vehicle (AMTVehicle) from function params ---
			auto VehicleProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Vehicle")));
			if (!VehicleProp) {
				Output::send<LogLevel::Warning>(STR("ServerResetVehicleAt: Vehicle property not found\n"));
				return false;
			}
			const auto& VehiclePtr = VehicleProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (!VehiclePtr || !*VehiclePtr) {
				Output::send<LogLevel::Warning>(STR("ServerResetVehicleAt: Vehicle object is null\n"));
				return false;
			}
			auto Vehicle = *VehiclePtr;

			// --- Extract WorldLocation (FVector) and Rotation (FRotator) ---
			auto WorldLocationProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("WorldLocation"));
			if (!WorldLocationProp) {
				Output::send<LogLevel::Warning>(STR("ServerResetVehicleAt: WorldLocation property not found\n"));
				return false;
			}
			auto WorldLocation = WorldLocationProp->ContainerPtrToValuePtr<FVector>(Context.TheStack.Locals());
			if (!WorldLocation) return false;

			auto RotationProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Rotation"));
			if (!RotationProp) {
				Output::send<LogLevel::Warning>(STR("ServerResetVehicleAt: Rotation property not found\n"));
				return false;
			}
			auto Rotation = RotationProp->ContainerPtrToValuePtr<FRotator>(Context.TheStack.Locals());
			if (!Rotation) return false;

			json::object location_obj;
			location_obj["X"] = static_cast<int>(std::round(WorldLocation->X()));
			location_obj["Y"] = static_cast<int>(std::round(WorldLocation->Y()));
			location_obj["Z"] = static_cast<int>(std::round(WorldLocation->Z()));
			event_data["WorldLocation"] = location_obj;

			json::object rotation_obj;
			rotation_obj["Pitch"] = Rotation->GetPitch();
			rotation_obj["Yaw"] = Rotation->GetYaw();
			rotation_obj["Roll"] = Rotation->GetRoll();
			event_data["Rotation"] = rotation_obj;

			// --- Block teleport for wanted/RP players ---
			auto [current_loc, player_name] = get_player_state_info(Context.Context);
			if (player_name && should_block_teleport(*player_name)) {
				// Read vehicle's current location from RootComponent → RelativeLocation
				auto* RootProp = PropertyCache::GetObjectProp(Vehicle, STR("RootComponent"));
				if (RootProp) {
					auto* Root = *RootProp->ContainerPtrToValuePtr<UObject*>(Vehicle);
					if (Root) {
						auto* VehLocProp = PropertyCache::GetObjectProp(Root, STR("RelativeLocation"));
						if (VehLocProp) {
							auto* VehLoc = VehLocProp->ContainerPtrToValuePtr<FVector>(Root);
							if (VehLoc) *WorldLocation = *VehLoc;
						}
						auto* VehRotProp = PropertyCache::GetObjectProp(Root, STR("RelativeRotation"));
						if (VehRotProp) {
							auto* VehRot = VehRotProp->ContainerPtrToValuePtr<FRotator>(Root);
							if (VehRot) *Rotation = *VehRot;
						}
					}
				}
				event_data["teleport_blocked"] = true;
				location_obj["X"] = static_cast<int>(std::round(WorldLocation->X()));
				location_obj["Y"] = static_cast<int>(std::round(WorldLocation->Y()));
				location_obj["Z"] = static_cast<int>(std::round(WorldLocation->Z()));
				event_data["WorldLocation"] = location_obj;
				rotation_obj["Pitch"] = Rotation->GetPitch();
				rotation_obj["Yaw"] = Rotation->GetYaw();
				rotation_obj["Roll"] = Rotation->GetRoll();
				event_data["Rotation"] = rotation_obj;
				Output::send<LogLevel::Warning>(STR("ServerResetVehicleAt: BLOCKED teleport for '{}'\n"), to_wstring(*player_name));
			}

			return true;
		}
	);
	*/
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerResetVehicleAt"),
		"ServerResetVehicleAt"
	);

	// ========== Teleport / Respawn Hooks ==========

	// ServerTeleportCharacter: custom callback with teleport blocking DISABLED
	// Moved to Lua (RPManager.lua). Reverting to simple event registration.
	// C++ blocking logic preserved below for reference:
	/*
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerTeleportCharacter"),
		"ServerTeleportCharacter",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			auto LocationProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("AbsoluteLocation"));
			if (!LocationProp) { Output::send<LogLevel::Warning>(STR("ServerTeleportCharacter: AbsoluteLocation property not found\n")); return false; }
			auto Location = LocationProp->ContainerPtrToValuePtr<FVector>(Context.TheStack.Locals());
			if (!Location) return false;

			json::object location_obj;
			location_obj["X"] = static_cast<int>(std::round(Location->X()));
			location_obj["Y"] = static_cast<int>(std::round(Location->Y()));
			location_obj["Z"] = static_cast<int>(std::round(Location->Z()));
			event_data["AbsoluteLocation"] = location_obj;

			auto [current_loc, player_name] = get_player_state_info(Context.Context);
			if (player_name && should_block_teleport(*player_name) && current_loc) {
				*Location = *current_loc;
				event_data["teleport_blocked"] = true;
				location_obj["X"] = static_cast<int>(std::round(current_loc->X()));
				location_obj["Y"] = static_cast<int>(std::round(current_loc->Y()));
				location_obj["Z"] = static_cast<int>(std::round(current_loc->Z()));
				event_data["AbsoluteLocation"] = location_obj;
			}

			auto bChargeProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("bCharge"));
			if (bChargeProp) { auto bCharge = bChargeProp->ContainerPtrToValuePtr<bool>(Context.TheStack.Locals()); if (bCharge) event_data["bCharge"] = *bCharge; }

			auto bIsRespawnProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("bIsRespawn"));
			if (bIsRespawnProp) { auto bIsRespawn = bIsRespawnProp->ContainerPtrToValuePtr<bool>(Context.TheStack.Locals()); if (bIsRespawn) event_data["bIsRespawn"] = *bIsRespawn; }

			return true;
		}
	);
	*/
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerTeleportCharacter"),
		"ServerTeleportCharacter"
	);

	// ServerTeleportVehicle: custom callback with teleport blocking DISABLED
	// Moved to Lua (RPManager.lua). Reverting to simple event registration.
	/*
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerTeleportVehicle"),
		"ServerTeleportVehicle",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			auto LocationProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("AbsoluteLocation"));
			if (!LocationProp) { Output::send<LogLevel::Warning>(STR("ServerTeleportVehicle: AbsoluteLocation property not found\n")); return false; }
			auto Location = LocationProp->ContainerPtrToValuePtr<FVector>(Context.TheStack.Locals());
			if (!Location) return false;

			json::object location_obj;
			location_obj["X"] = static_cast<int>(std::round(Location->X()));
			location_obj["Y"] = static_cast<int>(std::round(Location->Y()));
			location_obj["Z"] = static_cast<int>(std::round(Location->Z()));
			event_data["AbsoluteLocation"] = location_obj;

			auto [current_loc, player_name] = get_player_state_info(Context.Context);
			if (player_name && should_block_teleport(*player_name) && current_loc) {
				*Location = *current_loc;
				event_data["teleport_blocked"] = true;
				location_obj["X"] = static_cast<int>(std::round(current_loc->X()));
				location_obj["Y"] = static_cast<int>(std::round(current_loc->Y()));
				location_obj["Z"] = static_cast<int>(std::round(current_loc->Z()));
				event_data["AbsoluteLocation"] = location_obj;
			}

			return true;
		}
	);
	*/
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerTeleportVehicle"),
		"ServerTeleportVehicle"
	);

	// ServerRespawnCharacter: custom callback with teleport blocking DISABLED
	// Moved to Lua (RPManager.lua). Reverting to simple event registration.
	/*
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerRespawnCharacter"),
		"ServerRespawnCharacter",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			auto LocationProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("AbsoluteLocation"));
			if (!LocationProp) { Output::send<LogLevel::Warning>(STR("ServerRespawnCharacter: AbsoluteLocation property not found\n")); return false; }
			auto Location = LocationProp->ContainerPtrToValuePtr<FVector>(Context.TheStack.Locals());
			if (!Location) return false;

			json::object location_obj;
			location_obj["X"] = static_cast<int>(std::round(Location->X()));
			location_obj["Y"] = static_cast<int>(std::round(Location->Y()));
			location_obj["Z"] = static_cast<int>(std::round(Location->Z()));
			event_data["AbsoluteLocation"] = location_obj;

			auto [current_loc, player_name] = get_player_state_info(Context.Context);
			if (player_name && should_block_teleport(*player_name) && current_loc) {
				*Location = *current_loc;
				event_data["teleport_blocked"] = true;
				location_obj["X"] = static_cast<int>(std::round(current_loc->X()));
				location_obj["Y"] = static_cast<int>(std::round(current_loc->Y()));
				location_obj["Z"] = static_cast<int>(std::round(current_loc->Z()));
				event_data["AbsoluteLocation"] = location_obj;
			}

			return true;
		}
	);
	*/
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerRespawnCharacter"),
		"ServerRespawnCharacter"
	);

	HookManager::RegisterPlayerEventPostHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerSignContract"),
		"ServerSignContract",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction() ? Context.TheStack.CurrentNativeFunction() : *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			auto ContractProperty = static_cast<FStructProperty*>(PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Contract")));
			if (!ContractProperty) {
				Output::send<LogLevel::Verbose>(STR("ServerSignContract: Contract property not found\n"));
				return false;
			}
			const auto& Contract = ContractProperty->ContainerPtrToValuePtr<void>(Context.TheStack.Locals());
			if (!Contract) {
				Output::send<LogLevel::Verbose>(STR("ServerSignContract: Contract value is null\n"));
				return false;
			}

			const auto& ContractStruct = ContractProperty->GetStruct();
			if (!ContractStruct) return false;

			json::object contract_obj;

			std::string contract_item;
			float contract_amount = 0.0f;
			int64 contract_payment_base = 0;
			bool has_item = false;
			bool has_amount = false;
			bool has_payment = false;

			const auto ItemProp = PropertyCache::GetStructField(ContractStruct, STR("Item"));
			if (ItemProp) {
				const auto& Item = ItemProp->ContainerPtrToValuePtr<FString>(Contract);
				if (Item && Item->GetCharArray().GetData()) {
					contract_item = to_string(Item->GetCharArray().GetData());
					contract_obj["Item"] = contract_item;
					has_item = true;
				}
			}

			const auto AmountProp = PropertyCache::GetStructField(ContractStruct, STR("Amount"));
			if (AmountProp) {
				const auto& Amount = AmountProp->ContainerPtrToValuePtr<float>(Contract);
				if (Amount) {
					contract_amount = *Amount;
					contract_obj["Amount"] = contract_amount;
					has_amount = true;
				}
			}

			const auto CompletionPaymentProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(ContractStruct, STR("CompletionPayment")));
			if (CompletionPaymentProp) {
				const auto& CompletionPayment = CompletionPaymentProp->ContainerPtrToValuePtr<void>(Contract);
				const auto& CompletionPaymentStruct = CompletionPaymentProp->GetStruct();
				if (CompletionPayment && CompletionPaymentStruct) {
					const auto BaseValueProp = PropertyCache::GetStructField(CompletionPaymentStruct, STR("BaseValue"));
					if (BaseValueProp) {
						const auto& BaseValue = BaseValueProp->ContainerPtrToValuePtr<int64>(CompletionPayment);
						if (BaseValue) {
							contract_payment_base = *BaseValue;
							json::object payment_obj;
							payment_obj["BaseValue"] = contract_payment_base;
							contract_obj["CompletionPayment"] = payment_obj;
							has_payment = true;
						}
					}
				}
			}

			const auto CostProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(ContractStruct, STR("Cost")));
			if (CostProp) {
				const auto& Cost = CostProp->ContainerPtrToValuePtr<void>(Contract);
				const auto& CostStruct = CostProp->GetStruct();
				if (Cost && CostStruct) {
					const auto BaseValueProp = PropertyCache::GetStructField(CostStruct, STR("BaseValue"));
					if (BaseValueProp) {
						const auto& BaseValue = BaseValueProp->ContainerPtrToValuePtr<int64>(Cost);
						if (BaseValue) {
							json::object cost_obj;
							cost_obj["BaseValue"] = *BaseValue;
							contract_obj["Cost"] = cost_obj;
						}
					}
				}
			}

			event_data["Contract"] = contract_obj;

			// --- Post-hook: find ContractGuid by matching CIP against signed contract data ---
			const auto& PlayerController = Context.Context;
			if (!PlayerController) return false;

			auto CompaniesProperty = static_cast<FArrayProperty*>(PropertyCache::GetObjectProp(PlayerController, STR("Companies")));
			if (!CompaniesProperty) {
				CompaniesProperty = static_cast<FArrayProperty*>(PropertyCache::GetObjectProp(PlayerController, STR("Net_CompaniesBase")));
			}
			if (!CompaniesProperty) return true;

			const auto& Companies = CompaniesProperty->ContainerPtrToValuePtr<FScriptArray>(PlayerController);
			if (!Companies || !Companies->GetData()) return true;

			const auto& CompaniesInnerProp = static_cast<FStructProperty*>(CompaniesProperty->GetInner());
			if (!CompaniesInnerProp) return true;

			const int32 InnerPropSize = CompaniesInnerProp->GetElementSize();
			const int32 NumCompanies = Companies->Num();

			for (int32_t i = 0; i < NumCompanies; ++i) {
				auto elem_ptr = static_cast<uint8_t*>(Companies->GetData()) + InnerPropSize * i;
				const auto& CompanyStruct = CompaniesInnerProp->GetStruct();
				if (!CompanyStruct) continue;
				const auto& Company = CompaniesInnerProp->ContainerPtrToValuePtr<void>(elem_ptr);
				if (!Company) continue;

				const auto CipArrayProp = static_cast<FArrayProperty*>(PropertyCache::GetStructField(CompanyStruct, STR("ContractsInProgress")));
				if (!CipArrayProp) continue;
				const auto& CipArray = CipArrayProp->ContainerPtrToValuePtr<FScriptArray>(Company);
				if (!CipArray || !CipArray->GetData()) continue;

				const auto& CipInnerProp = static_cast<FStructProperty*>(CipArrayProp->GetInner());
				if (!CipInnerProp) continue;
				const int32 CipSize = CipInnerProp->GetElementSize();
				const int32 NumCips = CipArray->Num();

				for (int32_t j = NumCips - 1; j >= 0; --j) {
					auto cip_ptr = static_cast<uint8_t*>(CipArray->GetData()) + CipSize * j;
					const auto& CipStruct = CipInnerProp->GetStruct();
					if (!CipStruct) continue;
					auto ContractInProgress = CipInnerProp->ContainerPtrToValuePtr<void>(cip_ptr);
					if (!ContractInProgress) continue;

					const auto CipContractProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(CipStruct, STR("Contract")));
					if (!CipContractProp) continue;
					const auto& CipContract = CipContractProp->ContainerPtrToValuePtr<void>(ContractInProgress);
					if (!CipContract) continue;
					const auto& CipContractStruct = CipContractProp->GetStruct();
					if (!CipContractStruct) continue;

					bool item_match = false;
					bool amount_match = false;
					bool payment_match = false;

					const auto CipItemProp = PropertyCache::GetStructField(CipContractStruct, STR("Item"));
					if (CipItemProp && has_item) {
						const auto& CipItem = CipItemProp->ContainerPtrToValuePtr<FString>(CipContract);
						if (CipItem && CipItem->GetCharArray().GetData()) {
							item_match = (to_string(CipItem->GetCharArray().GetData()) == contract_item);
						}
					}

					const auto CipAmountProp = PropertyCache::GetStructField(CipContractStruct, STR("Amount"));
					if (CipAmountProp && has_amount) {
						const auto& CipAmount = CipAmountProp->ContainerPtrToValuePtr<float>(CipContract);
						if (CipAmount) {
							amount_match = (std::abs(*CipAmount - contract_amount) < 0.01f);
						}
					}

					const auto CipCompletionPaymentProp = static_cast<FStructProperty*>(PropertyCache::GetStructField(CipContractStruct, STR("CompletionPayment")));
					if (CipCompletionPaymentProp && has_payment) {
						const auto& CipCompletionPayment = CipCompletionPaymentProp->ContainerPtrToValuePtr<void>(CipContract);
						const auto& CipCompletionPaymentStruct = CipCompletionPaymentProp->GetStruct();
						if (CipCompletionPayment && CipCompletionPaymentStruct) {
							const auto CipBaseValueProp = PropertyCache::GetStructField(CipCompletionPaymentStruct, STR("BaseValue"));
							if (CipBaseValueProp) {
								const auto& CipBaseValue = CipBaseValueProp->ContainerPtrToValuePtr<int64>(CipCompletionPayment);
								if (CipBaseValue) {
									payment_match = (*CipBaseValue == contract_payment_base);
								}
							}
						}
					}

					if (!item_match || !amount_match || !payment_match) continue;

					const auto GuidProp = PropertyCache::GetStructField(CipStruct, STR("Guid"));
					if (!GuidProp) continue;
					const auto& Guid = GuidProp->ContainerPtrToValuePtr<FGuid>(ContractInProgress);
					if (!Guid) continue;

					std::string guid_str = std::format(
						"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
						Guid->A,
						(Guid->B >> 16),
						(Guid->B & 0xFFFF),
						(Guid->C >> 16),
						(Guid->C & 0xFFFF),
						Guid->D
					);
					event_data["ContractGuid"] = guid_str;
					Output::send<LogLevel::Verbose>(STR("ServerSignContract: ContractGuid = {} (matched by contract data)\n"), to_wstring(guid_str));
					return true;
				}
			}

			Output::send<LogLevel::Verbose>(STR("ServerSignContract: no matching CIP found for Item={} Amount={} Payment={}\n"),
				to_wstring(contract_item), contract_amount, contract_payment_base);
			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerContractCargoDelivered"),
		"ServerContractCargoDelivered",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			// Lightweight: extract ContractGuid only, no company traversal
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction() ? Context.TheStack.CurrentNativeFunction() : *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			auto ContractGuidProperty = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("ContractGuid"));
			if (!ContractGuidProperty) return false;

			const auto& ContractGuid = ContractGuidProperty->ContainerPtrToValuePtr<FGuid>(Context.TheStack.Locals());
			if (!ContractGuid) return false;

			event_data["ContractGuid"] = std::format(
				"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
				ContractGuid->A,
				(ContractGuid->B >> 16),
				(ContractGuid->B & 0xFFFF),
				(ContractGuid->C >> 16),
				(ContractGuid->C & 0xFFFF),
				ContractGuid->D
			);
			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerPassengerArrived"),
		"ServerPassengerArrived",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction() ? Context.TheStack.CurrentNativeFunction() : *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);

			auto PassengerProperty = static_cast<FObjectProperty*>(PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("PassengerComponent")));
			if (!PassengerProperty) {
				Output::send<LogLevel::Warning>(STR("ServerPassengerArrived: PassengerComponent property not found\n"));
				return false;
			}

			const auto& Passenger = PassengerProperty->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (Passenger == nullptr) return false;
			Output::send<LogLevel::Verbose>(STR("Passenger found\n"));
			const auto& Payment = PropertyCache::GetObjectValue<int64>(*Passenger, STR("Net_Payment"));
			const auto& PassengerType = PropertyCache::GetObjectValue<uint8>(*Passenger, STR("Net_PassengerType"));
			const auto& StartLocation = PropertyCache::GetObjectValue<FVector>(*Passenger, STR("Net_StartLocation"));
			const auto& DestinationLocation = PropertyCache::GetObjectValue<FVector>(*Passenger, STR("Net_DestinationLocation"));
			const auto& Distance = PropertyCache::GetObjectValue<float>(*Passenger, STR("Net_Distance"));
			const auto& PassengerFlags = PropertyCache::GetObjectValue<int32>(*Passenger, STR("Net_PassengerFlags"));
			const auto& LCComfortSatisfaction = PropertyCache::GetObjectValue<int32>(*Passenger, STR("Net_LCComfortSatisfaction"));
			const auto& TimeLimitPoint = PropertyCache::GetObjectValue<int32>(*Passenger, STR("Net_TimeLimitPoint"));
			const auto& TimeLimitToDestination = PropertyCache::GetObjectValue<float>(*Passenger, STR("Net_TimeLimitToDestination"));
			const auto& TimeLimitToDestinationFromStart = PropertyCache::GetObjectValue<float>(*Passenger, STR("Net_TimeLimitToDestinationFromStart"));
			const auto& SearchAndRescueRadiusRatio = PropertyCache::GetObjectValue<float>(*Passenger, STR("Net_SearchAndRescueRadiusRatio"));

			if (!Payment || !PassengerType || !Distance || !PassengerFlags || !LCComfortSatisfaction || !TimeLimitPoint || !TimeLimitToDestination || !TimeLimitToDestinationFromStart
				|| !StartLocation || !DestinationLocation) {
				Output::send<LogLevel::Verbose>(STR("Missing information\n")); 
				return false;
			}

			json::object passenger_obj;
			passenger_obj["Net_Payment"] = *Payment;
			passenger_obj["Net_PassengerType"] = *PassengerType;
			passenger_obj["Net_Distance"] = *Distance;
			passenger_obj["Net_PassengerFlags"] = *PassengerFlags;
			passenger_obj["Net_LCComfortSatisfaction"] = *LCComfortSatisfaction;
			passenger_obj["Net_TimeLimitPoint"] = *TimeLimitPoint;
			passenger_obj["Net_TimeLimitToDestination"] = *TimeLimitToDestination;
			passenger_obj["Net_TimeLimitToDestinationFromStart"] = *TimeLimitToDestinationFromStart;
			if (SearchAndRescueRadiusRatio) passenger_obj["Net_SearchAndRescueRadiusRatio"] = *SearchAndRescueRadiusRatio;

			json::object destination_location_obj;
			destination_location_obj["X"] = static_cast<int>(std::round(DestinationLocation->X()));
			destination_location_obj["Y"] = static_cast<int>(std::round(DestinationLocation->Y()));
			destination_location_obj["Z"] = static_cast<int>(std::round(DestinationLocation->Z()));
			passenger_obj["Net_DestinationLocation"] = destination_location_obj;
			json::object start_location_obj;
			start_location_obj["X"] = static_cast<int>(std::round(StartLocation->X()));
			start_location_obj["Y"] = static_cast<int>(std::round(StartLocation->Y()));
			start_location_obj["Z"] = static_cast<int>(std::round(StartLocation->Z()));
			passenger_obj["Net_StartLocation"] = start_location_obj;

			event_data["Passenger"] = passenger_obj;
			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerTowRequestArrived"),
		"ServerTowRequestArrived",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);

			// --- Step 1: Get TowRequestComponent from function params ---
			auto TowRequestComponentProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("TowRequestComponent")));
			if (!TowRequestComponentProp) {
				Output::send<LogLevel::Warning>(STR("ServerTowRequestArrived: TowRequestComponent property not found on function\n"));
				return false;
			}
			Output::send<LogLevel::Verbose>(STR("ServerTowRequestArrived: found TowRequestComponentProp\n"));

			const auto& TowRequestComponent = TowRequestComponentProp->ContainerPtrToValuePtr<UObject*>(
				Context.TheStack.Locals());
			if (TowRequestComponent == nullptr) {
				Output::send<LogLevel::Warning>(STR("ServerTowRequestArrived: TowRequestComponent container ptr is null\n"));
				return false;
			}
			if (*TowRequestComponent == nullptr) {
				Output::send<LogLevel::Warning>(STR("ServerTowRequestArrived: TowRequestComponent deref is null\n"));
				return false;
			}
			Output::send<LogLevel::Verbose>(STR("ServerTowRequestArrived: got TowRequestComponent object\n"));

			// --- Step 2-5: Extract direct properties from TowRequestComponent ---
			const auto& Payment = PropertyCache::GetObjectValue<int64>(*TowRequestComponent, STR("Net_Payment"));
			const auto& StartLocation = PropertyCache::GetObjectValue<FVector>(*TowRequestComponent, STR("Net_StartLocation"));
			const auto& DestLocation = PropertyCache::GetObjectValue<FVector>(*TowRequestComponent, STR("Net_DestinationAbsoluteLocation"));
			const auto& TowRequestFlags = PropertyCache::GetObjectValue<int32>(*TowRequestComponent, STR("Net_TowRequestFlags"));

			Output::send<LogLevel::Verbose>(STR("ServerTowRequestArrived: Payment={} StartLoc={} DestLoc={} Flags={}\n"),
				Payment ? 1 : 0, StartLocation ? 1 : 0, DestLocation ? 1 : 0, TowRequestFlags ? 1 : 0);

			if (!Payment || !StartLocation || !DestLocation) {
				Output::send<LogLevel::Warning>(STR("ServerTowRequestArrived: missing core TowRequest properties\n"));
				return false;
			}

			json::object tow_obj;
			tow_obj["Net_Payment"] = *Payment;
			if (TowRequestFlags) tow_obj["Net_TowRequestFlags"] = *TowRequestFlags;

			json::object start_loc;
			start_loc["X"] = static_cast<int>(std::round(StartLocation->X()));
			start_loc["Y"] = static_cast<int>(std::round(StartLocation->Y()));
			start_loc["Z"] = static_cast<int>(std::round(StartLocation->Z()));
			tow_obj["Net_StartLocation"] = start_loc;

			json::object dest_loc;
			dest_loc["X"] = static_cast<int>(std::round(DestLocation->X()));
			dest_loc["Y"] = static_cast<int>(std::round(DestLocation->Y()));
			dest_loc["Z"] = static_cast<int>(std::round(DestLocation->Z()));
			tow_obj["Net_DestinationAbsoluteLocation"] = dest_loc;

			// --- Step 6: Navigate to parent AMTVehicle via Outer ---
			// Usually components are nested under the Actor/Vehicle.
			UObject* Vehicle = (*TowRequestComponent)->GetOuterPrivate();
			if (!Vehicle) {
				Output::send<LogLevel::Warning>(STR("ServerTowRequestArrived: could not resolve outer Vehicle\n"));
				event_data["TowRequest"] = tow_obj;
				return true; // still send partial payload
			}

			// --- Step 7: Extract Body Damage from Vehicle->Net_Parts ---
			auto PartsProp = static_cast<FArrayProperty*>(
				PropertyCache::GetObjectProp(Vehicle, STR("Net_Parts")));
			if (PartsProp) {
				auto Parts = PartsProp->ContainerPtrToValuePtr<FScriptArray>(Vehicle);
				if (Parts && Parts->GetData()) {
					auto PartsInnerProp = static_cast<FStructProperty*>(PartsProp->GetInner());
					if (PartsInnerProp) {
						int32 PartSize = PartsInnerProp->GetElementSize();
						int32 NumParts = Parts->Num();
						auto PartsStruct = PartsInnerProp->GetStruct();
						if (PartsStruct) {
							for (int32 i = 0; i < NumParts; ++i) {
								auto partPtr = static_cast<uint8_t*>(Parts->GetData()) + (PartSize * i);
								auto partContainer = PartsInnerProp->ContainerPtrToValuePtr<void>(partPtr);
								if (!partContainer) continue;

								auto SlotProp = PropertyCache::GetStructField(PartsStruct, STR("Slot"));
								if (!SlotProp) continue;
								auto Slot = SlotProp->ContainerPtrToValuePtr<uint8>(partContainer);
								if (!Slot || *Slot != 1) continue; // 1 = EMTVehiclePartSlot::Body

								auto DamageProp = PropertyCache::GetStructField(PartsStruct, STR("Damage"));
								if (DamageProp) {
									auto Damage = DamageProp->ContainerPtrToValuePtr<float>(partContainer);
									if (Damage) {
										tow_obj["BodyDamage"] = *Damage;
									}
								}
								break;
							}
						}
					}
				}
			}

			event_data["TowRequest"] = tow_obj;
			return true;
		}
	);

	// ========== Police Work Hooks ==========

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerArrivedAtPolicePatrolPoint"),
		"ServerArrivedAtPolicePatrolPoint",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			Output::send<LogLevel::Verbose>(STR("ServerArrivedAtPolicePatrolPoint: starting extraction\n"));

			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) {
				Output::send<LogLevel::Warning>(STR("ServerArrivedAtPolicePatrolPoint: FunctionBeingExecuted is null\n"));
				return false;
			}

			// --- Extract PatrolPointId ---
			auto PatrolPointIdProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("PatrolPointId"));
			if (!PatrolPointIdProp) {
				Output::send<LogLevel::Warning>(STR("ServerArrivedAtPolicePatrolPoint: PatrolPointId property not found\n"));
				return false;
			}
			auto PatrolPointId = PatrolPointIdProp->ContainerPtrToValuePtr<int32>(Context.TheStack.Locals());
			if (!PatrolPointId) {
				Output::send<LogLevel::Warning>(STR("ServerArrivedAtPolicePatrolPoint: PatrolPointId value ptr is null\n"));
				return false;
			}

			Output::send<LogLevel::Verbose>(STR("ServerArrivedAtPolicePatrolPoint: PatrolPointId={}\n"), *PatrolPointId);
			event_data["PatrolPointId"] = *PatrolPointId;
			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerSelectPolicePullOverPenaltyResponse"),
		"ServerSelectPolicePullOverPenaltyResponse",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			Output::send<LogLevel::Verbose>(STR("ServerSelectPolicePullOverPenaltyResponse: starting extraction\n"));

			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) {
				Output::send<LogLevel::Warning>(STR("ServerSelectPolicePullOverPenaltyResponse: FunctionBeingExecuted is null\n"));
				return false;
			}

			// --- Extract bWarningOnly ---
			auto bWarningOnlyProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("bWarningOnly"));
			if (!bWarningOnlyProp) {
				Output::send<LogLevel::Warning>(STR("ServerSelectPolicePullOverPenaltyResponse: bWarningOnly property not found\n"));
				return false;
			}
			auto bWarningOnly = bWarningOnlyProp->ContainerPtrToValuePtr<bool>(Context.TheStack.Locals());
			if (!bWarningOnly) {
				Output::send<LogLevel::Warning>(STR("ServerSelectPolicePullOverPenaltyResponse: bWarningOnly value ptr is null\n"));
				return false;
			}

			Output::send<LogLevel::Verbose>(STR("ServerSelectPolicePullOverPenaltyResponse: bWarningOnly={}\n"), *bWarningOnly ? 1 : 0);
			event_data["bWarningOnly"] = *bWarningOnly;

			// --- Extract SuspectCharacter (AMTCharacter) ---
			auto SuspectCharacterProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("SuspectCharacter")));
			if (SuspectCharacterProp) {
				const auto& SuspectCharPtr = SuspectCharacterProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
				if (SuspectCharPtr && *SuspectCharPtr) {
					auto SuspectChar = *SuspectCharPtr;
					json::object suspect_obj;

					auto ResidentKey = PropertyCache::GetObjectValue<FName>(SuspectChar, STR("Net_ResidentKey"));
					if (ResidentKey) {
						suspect_obj["Net_ResidentKey"] = json::string(to_string(ResidentKey->ToString()));
					}

					auto PlayerStateProp = static_cast<FObjectProperty*>(
						PropertyCache::GetObjectProp(SuspectChar, STR("Net_MTPlayerState")));
					if (PlayerStateProp) {
						const auto& PlayerStatePtr = PlayerStateProp->ContainerPtrToValuePtr<UObject*>(SuspectChar);
						if (PlayerStatePtr && *PlayerStatePtr) {
							auto CharGuid = PropertyCache::GetObjectValue<FGuid>(*PlayerStatePtr, STR("CharacterGuid"));
							if (CharGuid) {
								suspect_obj["CharacterGuid"] = json::string(FormatGuid(CharGuid));
							}
							auto PlayerName = PropertyCache::GetObjectValue<FString>(*PlayerStatePtr, STR("Net_AccountNickname"));
							if (PlayerName && PlayerName->GetCharArray().GetData()) {
								suspect_obj["AccountNickname"] = json::string(to_string(PlayerName->GetCharArray().GetData()));
							}
						}
					}

					auto CharFlags = PropertyCache::GetObjectValue<uint32>(SuspectChar, STR("Net_CharacterFlags"));
					if (CharFlags) {
						suspect_obj["Net_CharacterFlags"] = *CharFlags;
					}

					event_data["SuspectCharacter"] = suspect_obj;
				}
			}

			return true;
		}
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerAddPolicePlayer"),
		"ServerAddPolicePlayer"
	);

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerRemovePolicePlayer"),
		"ServerRemovePolicePlayer"
	);

	// ========== Vehicle Entry Hook ==========

	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerEnterVehicle"),
		"ServerEnterVehicle",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			// --- Extract Vehicle (AMTVehicle) from function params ---
			auto VehicleProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Vehicle")));
			if (!VehicleProp) {
				Output::send<LogLevel::Warning>(STR("ServerEnterVehicle: Vehicle property not found\n"));
				return false;
			}
			const auto& VehiclePtr = VehicleProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (!VehiclePtr || !*VehiclePtr) {
				Output::send<LogLevel::Warning>(STR("ServerEnterVehicle: Vehicle object is null\n"));
				return false;
			}
			auto Vehicle = *VehiclePtr;

			// --- Extract SeatType (uint8 enum) ---
			auto SeatTypeProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("SeatType"));
			if (SeatTypeProp) {
				auto SeatType = SeatTypeProp->ContainerPtrToValuePtr<uint8>(Context.TheStack.Locals());
				if (SeatType) event_data["SeatType"] = *SeatType;
			}

			// --- Extract SeatIndex (int32) ---
			auto SeatIndexProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("SeatIndex"));
			if (SeatIndexProp) {
				auto SeatIndex = SeatIndexProp->ContainerPtrToValuePtr<int32>(Context.TheStack.Locals());
				if (SeatIndex) event_data["SeatIndex"] = *SeatIndex;
			}

			// --- Extract bSteal (bool) ---
			auto bStealProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("bSteal"));
			if (bStealProp) {
				auto bSteal = bStealProp->ContainerPtrToValuePtr<bool>(Context.TheStack.Locals());
				if (bSteal) event_data["bSteal"] = *bSteal;
			}

			// --- Extract current driver's CharacterGuid from Vehicle -> Net_Seats ---
			auto SeatsProp = static_cast<FArrayProperty*>(
				PropertyCache::GetObjectProp(Vehicle, STR("Net_Seats")));
			if (SeatsProp) {
				auto SeatsArray = SeatsProp->ContainerPtrToValuePtr<FScriptArray>(Vehicle);
				if (SeatsArray && SeatsArray->GetData()) {
					auto SeatsInnerProp = static_cast<FStructProperty*>(SeatsProp->GetInner());
					if (SeatsInnerProp) {
						int32 SeatSize = SeatsInnerProp->GetElementSize();
						int32 NumSeats = SeatsArray->Num();
						auto SeatsStruct = SeatsInnerProp->GetStruct();
						if (SeatsStruct) {
							for (int32 i = 0; i < NumSeats; ++i) {
								auto seatPtr = static_cast<uint8_t*>(SeatsArray->GetData()) + (SeatSize * i);
								auto seatContainer = SeatsInnerProp->ContainerPtrToValuePtr<void>(seatPtr);
								if (!seatContainer) continue;

								// Check bHasCharacter
								auto bHasCharProp = PropertyCache::GetStructField(SeatsStruct, STR("bHasCharacter"));
								if (!bHasCharProp) continue;
								auto bHasChar = bHasCharProp->ContainerPtrToValuePtr<bool>(seatContainer);
								if (!bHasChar || !*bHasChar) continue;

								// Get Character object
								auto CharProp = static_cast<FObjectProperty*>(
									PropertyCache::GetStructField(SeatsStruct, STR("Character")));
								if (!CharProp) continue;
								auto CharPtr = CharProp->ContainerPtrToValuePtr<UObject*>(seatContainer);
								if (!CharPtr || !*CharPtr) continue;

								// Character (APawn) -> PlayerState -> CharacterGuid
								const auto& DriverPlayerState = PropertyCache::GetObjectValue<UObject*>(*CharPtr, STR("PlayerState"));
								if (!DriverPlayerState || !*DriverPlayerState) continue;

								const auto& DriverCharGuid = PropertyCache::GetObjectValue<FGuid>(*DriverPlayerState, STR("CharacterGuid"));
								if (!DriverCharGuid) continue;

								event_data["DriverCharacterGuid"] = json::string(std::format(
									"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
									DriverCharGuid->A,
									(DriverCharGuid->B >> 16),
									(DriverCharGuid->B & 0xFFFF),
									(DriverCharGuid->C >> 16),
									(DriverCharGuid->C & 0xFFFF),
									DriverCharGuid->D
								));
								Output::send<LogLevel::Verbose>(STR("ServerEnterVehicle: found driver in seat {}\n"), i);
								break; // Found the first seated character (driver)
							}
						}
					}
				}
			}

			return true;
		}
	);

	// ========== Vehicle Despawn Hook ==========
	// Logs every ServerDespawnVehicle RPC: the calling controller (base payload
	// CharacterGuid), the vehicle, its registered owner, and the cost. Covers
	// player /d, mod despawn endpoints (they call PC:ServerDespawnVehicle), and
	// any direct RPC invocation from a modified client (cheat detection: caller
	// != owner shows up right here).
	HookManager::RegisterPlayerEventHook(
		STR("/Script/MotorTown.MotorTownPlayerController:ServerDespawnVehicle"),
		"ServerDespawnVehicle",
		[](UnrealScriptFunctionCallableContext& Context, json::object& event_data) -> bool {
			const auto FunctionBeingExecuted = Context.TheStack.CurrentNativeFunction()
				? Context.TheStack.CurrentNativeFunction()
				: *std::bit_cast<UFunction**>(&Context.TheStack.Code()[0 - sizeof(uint64)]);
			if (!FunctionBeingExecuted) return false;

			// --- Extract Vehicle (AMTVehicle) from function params ---
			auto VehicleProp = static_cast<FObjectProperty*>(
				PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Vehicle")));
			if (!VehicleProp) {
				Output::send<LogLevel::Warning>(STR("ServerDespawnVehicle: Vehicle property not found\n"));
				return false;
			}
			const auto& VehiclePtr = VehicleProp->ContainerPtrToValuePtr<UObject*>(Context.TheStack.Locals());
			if (!VehiclePtr || !*VehiclePtr) {
				Output::send<LogLevel::Warning>(STR("ServerDespawnVehicle: Vehicle object is null\n"));
				return false;
			}
			auto Vehicle = *VehiclePtr;

			std::string caller_guid(event_data["CharacterGuid"].as_string().c_str());
			std::string veh_name = to_string(Vehicle->GetFName().ToString());
			std::optional<int64_t> veh_id;
			if (auto VehicleId = PropertyCache::GetObjectValue<int64_t>(Vehicle, STR("Net_VehicleId")); VehicleId) {
				veh_id = *VehicleId;
			}

			json::object vehicle_obj;
			vehicle_obj["Name"] = json::string(veh_name);
			if (veh_id) vehicle_obj["Net_VehicleId"] = *veh_id;
			vehicle_obj["Class"] = json::string(to_string(Vehicle->GetClassPrivate()->GetFName().ToString()));
			event_data["Vehicle"] = std::move(vehicle_obj);

			// --- Vehicle owner (may differ from the caller: grief detection) ---
			std::string owner_guid_str;
			std::string owner_name;
			if (const auto& OwnerGuid = PropertyCache::GetObjectValue<FGuid>(Vehicle, STR("Net_OwnerCharacterGuid")); OwnerGuid) {
				owner_guid_str = std::format(
					"{:08X}{:04X}{:04X}{:04X}{:04X}{:08X}",
					OwnerGuid->A,
					(OwnerGuid->B >> 16),
					(OwnerGuid->B & 0xFFFF),
					(OwnerGuid->C >> 16),
					(OwnerGuid->C & 0xFFFF),
					OwnerGuid->D
				);
				event_data["OwnerCharacterGuid"] = json::string(owner_guid_str);
			}
			if (auto OwnerNameProp = PropertyCache::GetObjectProp(Vehicle, STR("Net_OwnerName")); OwnerNameProp) {
				const auto& OwnerName = OwnerNameProp->ContainerPtrToValuePtr<FString>(Vehicle);
				if (OwnerName && OwnerName->GetCharArray().GetData()) {
					owner_name = to_string(OwnerName->GetCharArray().GetData());
					event_data["OwnerName"] = json::string(owner_name);
				}
			}

			// --- Cost (int64, rental returns charge > 0) ---
			std::optional<int64_t> cost;
			if (auto CostProp = PropertyCache::GetFuncParam(FunctionBeingExecuted, STR("Cost")); CostProp) {
				auto Cost = CostProp->ContainerPtrToValuePtr<int64_t>(Context.TheStack.Locals());
				if (Cost) {
					cost = *Cost;
					event_data["Cost"] = *cost;
				}
			}

			// Human-readable audit line (survives even if the backend drops the event)
			Output::send<LogLevel::Normal>(
				STR("ServerDespawnVehicle: caller={} vehicle={}({}) owner={}({}) cost={}"),
				to_wstring(caller_guid),
				to_wstring(veh_name),
				veh_id ? *veh_id : -1,
				to_wstring(owner_name),
				to_wstring(owner_guid_str),
				cost ? *cost : 0
			);
			return true;
		}
	);

}

// Forward declarations for Lua-table-to-JSON conversion
static json::value lua_value_to_json(lua_State* L, int idx);
static json::value lua_table_to_json_value(lua_State* L, int table_idx);

static json::value lua_table_to_json_value(lua_State* L, int table_idx)
{
	int abs_idx = lua_absindex(L, table_idx);

	// First pass: determine if this is an array (consecutive integer keys starting from 1)
	bool is_array = true;
	lua_Integer expected_key = 1;
	lua_Integer array_len = 0;

	lua_pushnil(L);
	while (lua_next(L, abs_idx) != 0) {
		if (lua_type(L, -2) != LUA_TNUMBER || !lua_isinteger(L, -2) || lua_tointeger(L, -2) != expected_key) {
			is_array = false;
			lua_pop(L, 2); // pop value and key
			break;
		}
		expected_key++;
		array_len++;
		lua_pop(L, 1); // pop value, keep key for lua_next
	}

	if (is_array && array_len > 0) {
		json::array arr;

		lua_pushnil(L);
		while (lua_next(L, abs_idx) != 0) {
			arr.push_back(lua_value_to_json(L, -1));
			lua_pop(L, 1); // pop value
		}

		return arr;
	} else {
		json::object obj;

		lua_pushnil(L);
		while (lua_next(L, abs_idx) != 0) {
			std::string key;
			int key_type = lua_type(L, -2);
			if (key_type == LUA_TSTRING) {
				key = lua_tostring(L, -2);
			} else if (key_type == LUA_TNUMBER && lua_isinteger(L, -2)) {
				key = std::to_string(lua_tointeger(L, -2));
			} else {
				lua_pop(L, 1);
				continue;
			}

			obj[key] = lua_value_to_json(L, -1);
			lua_pop(L, 1); // pop value
		}

		return obj;
	}
}

static json::value lua_value_to_json(lua_State* L, int idx)
{
	int abs_idx = lua_absindex(L, idx);
	int type = lua_type(L, abs_idx);

	switch (type) {
	case LUA_TNIL:
		return json::value();
	case LUA_TBOOLEAN:
		return json::value(static_cast<bool>(lua_toboolean(L, abs_idx)));
	case LUA_TNUMBER:
		if (lua_isinteger(L, abs_idx)) {
			return json::value(lua_tointeger(L, abs_idx));
		}
		return json::value(lua_tonumber(L, abs_idx));
	case LUA_TSTRING: {
		const char* str = lua_tostring(L, abs_idx);
		return json::string(str ? str : "");
	}
	case LUA_TTABLE:
		return lua_table_to_json_value(L, abs_idx);
	default:
		return json::value();
	}
}

auto MotorTownMods::on_lua_start(
	LuaMadeSimple::Lua& lua,
	LuaMadeSimple::Lua& main_lua,
	LuaMadeSimple::Lua& async_lua,
	std::vector<LuaMadeSimple::Lua*>& hook_luas) -> void
{
	LuaHttpServer::Get()->SetLuaState(main_lua.get_lua_state());
	LuaHttpServer::Get()->RegisterEngineTickHook();

	// Set MOD_TICK_PROFILER_ENABLE=0 to disable tick profiler (for FPS comparison).
	bool tick_profiler_enabled = true;
	if (const char* val = getenv("MOD_TICK_PROFILER_ENABLE"))
	{
		if (val[0] == '0' && val[1] == '\0') tick_profiler_enabled = false;
	}
	if (tick_profiler_enabled)
	{
		TickProfiler::Get().Start();
	}

	lua.register_function("ExportStructAsText", [](const LuaMadeSimple::Lua& lua_net) -> int {
		int32_t stack_size = lua_net.get_stack_size();

		if (stack_size <= 1)
		{
			lua_net.throw_error("Function 'UScriptStruct:GetStructTextItem' cannot be called with 1 parameters.");
		}

		auto& object = lua_net.get_userdata<RC::LuaType::UObject>();
		auto propName = lua_net.get_string();
		auto ptr = object.get_remote_cpp_object();
		if (ptr)
		{
			auto uniqueIdProp = static_cast<FStructProperty*>(PropertyCache::GetObjectProp(ptr, to_wstring(propName).c_str()));
			if (uniqueIdProp)
			{
				auto uniqueIdStruct = uniqueIdProp->GetStruct();
				auto uniqueId = uniqueIdProp->ContainerPtrToValuePtr<void>(ptr);

				FString uniqueIdString;
				uniqueIdProp->ExportTextItem(uniqueIdString, uniqueId, nullptr, ptr, 0);
				lua_net.set_string(to_string(*uniqueIdString));
				return 1;
			}
		}
		lua_net.set_string("");

		return 1;
		});

	// EnqueueWebhookEvent(event_name, data_table) -> bool
	// Emits a Lua-constructed event directly into the C++ EventManager SSE/webhook pipeline.
	// Accepts a Lua table instead of a JSON string, avoiding the serialize/parse roundtrip.
	lua.register_function("EnqueueWebhookEvent", [](const LuaMadeSimple::Lua& lua_net) -> int {
		if (lua_net.get_stack_size() < 2) {
			lua_net.throw_error("EnqueueWebhookEvent requires 2 arguments: event_name, data_table");
		}

		std::string event_name = std::string(lua_net.get_string());

		lua_State* L = lua_net.get_lua_state();

		if (!lua_istable(L, 1)) {
			Output::send<LogLevel::Warning>(STR("EnqueueWebhookEvent: second argument must be a table\n"));
			lua_pop(L, 1); // pop the non-table argument
			lua_net.set_bool(false);
			return 1;
		}

		json::value data = lua_table_to_json_value(L, 1);
		lua_pop(L, 1); // pop table

		if (!data.is_object()) {
			Output::send<LogLevel::Warning>(STR("EnqueueWebhookEvent: data must be a JSON object\n"));
			lua_net.set_bool(false);
			return 1;
		}

		json::object event_payload;
		event_payload["hook"] = json::string(event_name);
		event_payload["timestamp"] = static_cast<int64_t>(std::time(nullptr));
		event_payload["data"] = std::move(data.as_object());

		EventManager::Get().AddEvent(std::move(event_payload));

		Output::send<LogLevel::Verbose>(STR("EnqueueWebhookEvent: queued event '{}'\n"), to_wstring(event_name));
		lua_net.set_bool(true);
		return 1;
	});

	lua.register_function("AddPoliceSuspect", [](const LuaMadeSimple::Lua& lua_net) -> int {
		Output::send<LogLevel::Verbose>(STR("AddPoliceSuspect: entered\n"));

		if (lua_net.get_stack_size() < 2) {
			lua_net.throw_error("AddPoliceSuspect requires 2 arguments: policeObject, characterObject");
		}

		Output::send<LogLevel::Verbose>(STR("AddPoliceSuspect: getting args\n"));

		auto& police_lua = lua_net.get_userdata<RC::LuaType::UObject>();
		auto* police = police_lua.get_remote_cpp_object();

		auto& char_lua = lua_net.get_userdata<RC::LuaType::UObject>();
		auto* character = char_lua.get_remote_cpp_object();

		if (!police || !character) {
			Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: null police or character\n"));
			lua_net.set_bool(false);
			return 1;
		}

		// Find Net_Suspects TArray property
		auto suspectsProp = static_cast<FArrayProperty*>(PropertyCache::GetObjectProp(police, STR("Net_Suspects")));
		if (!suspectsProp) {
			Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: Net_Suspects property not found\n"));
			lua_net.set_bool(false);
			return 1;
		}

		auto* suspectsArray = suspectsProp->ContainerPtrToValuePtr<FScriptArray>(police);
		if (!suspectsArray) {
			Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: Net_Suspects array ptr is null\n"));
			lua_net.set_bool(false);
			return 1;
		}

		auto innerProp = static_cast<FStructProperty*>(suspectsProp->GetInner());
		if (!innerProp) {
			Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: inner property is null\n"));
			lua_net.set_bool(false);
			return 1;
		}

		int32 elemSize = innerProp->GetElementSize();
		int32 oldNum = suspectsArray->Num();
		int32 newNum = oldNum + 1;

		// Grow the TArray manually using UE's allocator
		// FScriptArray stores: void* Data, int32 ArrayNum, int32 ArrayMax
		void* oldData = suspectsArray->GetData();
		int32 oldMax = suspectsArray->Max();

		if (newNum > oldMax) {
			// Need to reallocate
			int32 newMax = newNum + 4; // Some slack
			void* newData = FMemory::Realloc(oldData, newMax * elemSize, alignof(void*));
			if (!newData) {
				Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: realloc failed\n"));
				lua_net.set_bool(false);
				return 1;
			}
			// Update the FScriptArray internals via raw pointer manipulation
			// FScriptArray layout: { void* Data; int32 ArrayNum; int32 ArrayMax; }
			auto* rawArray = reinterpret_cast<uint8_t*>(suspectsArray);
			*reinterpret_cast<void**>(rawArray) = newData;
			*reinterpret_cast<int32*>(rawArray + sizeof(void*) + sizeof(int32)) = newMax;
		}

		// Update ArrayNum
		auto* rawArray = reinterpret_cast<uint8_t*>(suspectsArray);
		*reinterpret_cast<int32*>(rawArray + sizeof(void*)) = newNum;

		// Get pointer to the new element and zero-initialize it
		auto* newElem = static_cast<uint8_t*>(suspectsArray->GetData()) + (elemSize * oldNum);
		memset(newElem, 0, elemSize);

		auto innerStruct = innerProp->GetStruct();
		if (!innerStruct) {
			Output::send<LogLevel::Warning>(STR("AddPoliceSuspect: inner struct is null\n"));
			lua_net.set_bool(false);
			return 1;
		}

		// Set Character field (UObject pointer)
		auto charProp = PropertyCache::GetStructField(innerStruct, STR("Character"));
		if (charProp) {
			auto* charPtr = charProp->ContainerPtrToValuePtr<UObject*>(newElem);
			if (charPtr) {
				*charPtr = character;
				Output::send<LogLevel::Verbose>(STR("AddPoliceSuspect: Character set\n"));
			}
		}

		// Set LastSeenLocation from character's current location
		auto charLocationProp = PropertyCache::GetObjectProp(character, STR("RelativeLocation"));
		if (charLocationProp) {
			auto* charLoc = charLocationProp->ContainerPtrToValuePtr<FVector>(character);
			auto locProp = PropertyCache::GetStructField(innerStruct, STR("LastSeenLocation"));
			if (charLoc && locProp) {
				auto* locPtr = locProp->ContainerPtrToValuePtr<FVector>(newElem);
				if (locPtr) {
					*locPtr = *charLoc;
					Output::send<LogLevel::Verbose>(STR("AddPoliceSuspect: LastSeenLocation set\n"));
				}
			}
		}

		Output::send<LogLevel::Verbose>(STR("AddPoliceSuspect: suspect added (total: {})\n"), oldNum + 1);
		lua_net.set_bool(true);
		return 1;
	});

	lua.register_function("GetOpenFdCount", [](const LuaMadeSimple::Lua& lua_net) -> int {
		int count = TickProfiler::GetOpenFdCount();
		lua_net.set_integer(count >= 0 ? count : -1);
		return 1;
	});

	// IsUObjectSafe(uobject) -> bool
	// Performs extensive safety checks beyond :IsValid() to detect objects
	// that are mid-destruction or pending kill. Use this before touching
	// UObject properties from async (webserver) threads or when iterating
	// cached references.
	lua.register_function("IsUObjectSafe", [](const LuaMadeSimple::Lua& lua_net) -> int {
		if (lua_net.get_stack_size() < 1) {
			lua_net.throw_error("IsUObjectSafe requires 1 argument: UObject");
		}

		auto& object = lua_net.get_userdata<RC::LuaType::UObject>();
		auto* obj = object.get_remote_cpp_object();

		if (!obj) {
			lua_net.set_bool(false);
			return 1;
		}

		// Check destruction object flags
		if (obj->HasAnyFlags(static_cast<EObjectFlags>(RF_BeginDestroyed | RF_FinishDestroyed))) {
			lua_net.set_bool(false);
			return 1;
		}

		// Check internal GC flags
		if (obj->HasAnyInternalFlags(EInternalObjectFlags::PendingKill | EInternalObjectFlags::Unreachable)) {
			lua_net.set_bool(false);
			return 1;
		}

		lua_net.set_bool(true);
		return 1;
	});
}
