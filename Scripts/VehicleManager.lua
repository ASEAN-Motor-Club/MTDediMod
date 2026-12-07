local webhook = require("Webclient")
local UEHelpers = require("UEHelpers")
local json = require("JsonParser")
local cargo = require("CargoManager")
local assetManager = require("AssetManager")
local timer = require("Debugging/Timer")
local vehicleSerialization = require("VehicleSerialization")

local VehicleCustomizationToTable = vehicleSerialization.VehicleCustomizationToTable
local TableToVehicleCustomization = vehicleSerialization.TableToVehicleCustomization
local VehicleDecalLayerToTable = vehicleSerialization.VehicleDecalLayerToTable
local TableToVehicleDecalLayer = vehicleSerialization.TableToVehicleDecalLayer
local VehicleDecalToTable = vehicleSerialization.VehicleDecalToTable
local TableToVehicleDecal = vehicleSerialization.TableToVehicleDecal
local VehiclePartToTable = vehicleSerialization.VehiclePartToTable
local TableToVehiclePart = vehicleSerialization.TableToVehiclePart

local vehicleDealerSoftPath = "/Script/MotorTown.MTDealerVehicleSpawnPoint"
local garageSoftPath = "/Game/Objects/GarageActorBP.GarageActorBP_C"

-- Forward declarations for functions defined later in the file
local ApplyPartsToVehicle

local function GetPlayerVehicle(PC)
  if PC.LastVehicle ~= nil and PC.LastVehicle:IsValid() then
    return PC.LastVehicle
  end
  local pawn = PC:K2_GetPawn()
  if pawn:IsValid() then
    local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")

    if pawn:IsA(vehicleClass) and pawn:IsValid() then
      return pawn
    end
  end
end

---Convert FMTVehicleColorSlot to JSON serializable table
---@param slot FMTVehicleColorSlot
local function ColorSlotToTable(slot)
  return {
    DefaultColor = ColorToTable(slot.DefaultColor),
    DisplayName = slot.DisplayName:ToString(),
    bUseColorAlpha = slot.bUseColorAlpha
  }
end

---Convert FMTVehicleColor to JSON serializable table
---@param color FMTVehicleColor
local function VehicleColorToTable(color)
  local data = {}

  data.Colors = {}
  color.Colors:ForEach(function(key, value)
    data.Colors[key:get():ToString()] = ColorToTable(value:get())
  end)

  return data
end

---Convert FMTVehicleColorSlot to JSON serializable table
---@param slot FMTVehicleColorSlot
local function VehicleColorSlotToTable(slot)
  return {
    DefaultColor = ColorToTable(slot.DefaultColor),
    DisplayName = slot.DisplayName:ToString(),
    bUseColorAlpha = slot.bUseColorAlpha
  }
end

---Convert FMTVehiclePartIntake to JSON serializable table
---@param intake FMTVehiclePartIntake
local function VehicleIntakeToTable(intake)
  return {
    BaseRPMRatio = intake.BaseRPMRatio,
    IntakeSpeedEfficencyMultiplier = intake.IntakeSpeedEfficencyMultiplier,
    Slope = intake.Slope
  }
end

---Converts FMTVehiclePartTurbocharger to JSON serializable table
---@param turbo FMTVehiclePartTurbocharger
local function VehicleTurboToTable(turbo)
  local data = {}

  data.bIsValid = turbo.bIsValid
  data.BaseTorqueMultiplier = turbo.BaseTorqueMultiplier
  data.TorqueMultiplier = turbo.TorqueMultiplier
  data.TurbineAspectRatio = turbo.TurbineAspectRatio
  data.IntakePressureMultiplier = turbo.IntakePressureMultiplier
  data.HeatingMultiplier = turbo.HeatingMultiplier
  data.FuelConsumptionMultiplier = turbo.FuelConsumptionMultiplier
  data.TurbineWeight = turbo.TurbineWeight

  return data
end

---Converts FMTTirePhysicsParams to JSON serializable table
---@param tire FMTTirePhysicsParams
local function TirePhysicsToTable(tire)
  return {
    PatchLengthCoefficient = tire.PatchLengthCoefficient,
    StaticMu = tire.StaticMu,
    SlidingMu = tire.SlidingMu,
    SpringX = tire.SpringX,
    SpringY = tire.SpringY,
    DampingX = tire.DampingX,
    DampingY = tire.DampingY,
    CoolDownSpeed = tire.CoolDownSpeed,
    WarmUpSpeed = tire.WarmUpSpeed,
    WearRate = tire.WearRate,
    SmokeRate = tire.SmokeRate,
    MaxWeightKg = tire.MaxWeightKg,
    BrushCount = tire.BrushCount,
    OffroadFriction = tire.OffroadFriction,
    RollingResistanceCoeff = tire.RollingResistanceCoeff,
    RollingResistanceCoeffV1 = tire.RollingResistanceCoeffV1,
  }
end

---Converts FMTVehiclePartTire to JSON serializable table
---@param tire FMTVehiclePartTire
local function VehicleTireToTable(tire)
  return {
    TirePhysicsDataAsset = tire.TirePhysicsDataAsset:IsValid() and {
      TirePhysicsParams = TirePhysicsToTable(tire.TirePhysicsDataAsset.TirePhysicsParams)
    } or json.null,
    TirePhysicsDataAsset_BikeRear = tire.TirePhysicsDataAsset_BikeRear:IsValid() and {
      TirePhysicsParams = TirePhysicsToTable(tire.TirePhysicsDataAsset_BikeRear.TirePhysicsParams)
    } or json.null,
    bIsDualRearWheel = tire.bIsDualRearWheel
  }
end

---Converts FMTVehiclePartAero to JSON serializable table
---@param aero FMTVehiclePartAero
local function VehicleAeroToTable(aero)
  local data = {}

  -- data.Mesh = aero.Mesh
  -- data.SkelealMesh = aero.SkelealMesh
  data.bUseCustomSocket = aero.bUseCustomSocket
  data.CustomSocketName = aero.CustomSocketName:ToString()
  data.ComponentTags = {}
  aero.ComponentTags:ForEach(function(index, element)
    table.insert(data.ComponentTags, element:get():ToString())
  end)

  return data
end

---Converts FMTVehiclePartCargoBed to JSON serializable table
---@param cargo FMTVehiclePartCargoBed
local function VehicleCargoBedToTable(cargo)
  return {
    CargoSpaceLocation = VectorToTable(cargo.CargoSpaceLocation),
    CargoSpaceSize = VectorToTable(cargo.CargoSpaceSize),
    CargoSpaceType = cargo.CargoSpaceType,
    bFixCargo = cargo.bFixCargo,
    bUnlimitedHeight = cargo.bUnlimitedHeight,
    DumpVolume = cargo.DumpVolume,
  }
end

---Converts FMTVehiclePartBrakePad to JSON serializable table
---@param brake FMTVehiclePartBrakePad
local function VehicleBrakePadToTable(brake)
  return {
    HeatingMultiplier = brake.HeatingMultiplier,
    CoolingMultiplier = brake.CoolingMultiplier,
    FadeTemperature = brake.FadeTemperature,
    WearMultiplier = brake.WearMultiplier,
  }
end

---Convert FVehiclePartRow to JSON serializable table
---@param row FVehiclePartRow
local function VehiclePartRowToTable(row)
  local data = {}

  data.Name = row.Name:ToString()

  data.Name2 = {}
  data.Name2.Texts = {}
  row.Name2.Texts:ForEach(function(index, element)
    table.insert(data.Name2.Texts, element:get():ToString())
  end)

  data.Desciption = row.Desciption:ToString()
  data.Cost = row.Cost
  data.bIsHidden = row.bIsHidden
  data.MassKg = row.MassKg
  data.AirDragMultiplier = row.AirDragMultiplier
  data.TrailerAirDragMultiplier = row.TrailerAirDragMultiplier
  data.AeroLift = row.AeroLift
  data.FrontAeroLift = row.FrontAeroLift
  data.RearAeroLift = row.RearAeroLift
  data.FrontDamageMultiplier = row.FrontDamageMultiplier
  data.PartType = row.PartType
  data.GameplayTags = GameplayTagContainerToString(row.GameplayTags)

  data.VehicleTypes = {} ---@type number[]
  row.VehicleTypes:ForEach(function(index, element)
    table.insert(data.VehicleTypes, element:get())
  end)

  data.TruckClasses = {} ---@type number[]
  row.TruckClasses:ForEach(function(index, element)
    table.insert(data.TruckClasses, element:get())
  end)

  data.VehicleRowGameplayTagQuery = GameplayTagQueryToTable(row.VehicleRowGameplayTagQuery)

  data.LevelRequirementToBuy = {}
  row.LevelRequirementToBuy:ForEach(function(key, value)
    data.LevelRequirementToBuy[key:get()] = value:get()
  end)

  data.VehicleKeys = {} ---@type string[]
  row.VehicleKeys:ForEach(function(index, element)
    table.insert(data.VehicleKeys, element:get():ToString())
  end)

  data.OverrideAllowedVehicleKeys = {} ---@type string[]
  row.OverrideAllowedVehicleKeys:ForEach(function(index, element)
    table.insert(data.OverrideAllowedVehicleKeys, element:get():ToString())
  end)

  data.Slots = {} ---@type number[]
  row.Slots:ForEach(function(index, element)
    table.insert(data.Slots, element:get())
  end)

  data.BodyMaterialNames = {}
  row.BodyMaterialNames:ForEach(function(key, value)
    data.BodyMaterialNames[key:get():ToString()] = value:get():ToString()
  end)

  data.ColorSlots = {}
  row.ColorSlots:ForEach(function(key, value)
    data.ColorSlots[key:get()] = VehicleColorSlotToTable(value:get())
  end)

  data.DecalableMaterialSlotNames = {} ---@type string[]
  row.DecalableMaterialSlotNames:ForEach(function(index, element)
    table.insert(data.DecalableMaterialSlotNames, element:get():ToString())
  end)

  -- data.EngineAsset = row.EngineAsset
  -- data.TransmissionAsset = row.TransmissionAsset
  -- data.LSDAsset = row.LSDAsset
  data.FinalDriveRatio = row.FinalDriveRatio
  data.Intake = VehicleIntakeToTable(row.Intake)
  data.CoolantRadiator = {
    CoolantWaterInLiter = row.CoolantRadiator.CoolantWaterInLiter,
    CoolingPower = row.CoolantRadiator.CoolingPower
  }
  data.Turbocharger = VehicleTurboToTable(row.Turbocharger)
  data.Tire = VehicleTireToTable(row.Tire)
  data.SuspensionSpring = {
    SpringRateMultiplier = row.SuspensionSpring.SpringRateMultiplier
  }
  data.SuspensionDamper = {
    BoundDampingRateMultiplier = row.SuspensionDamper.BoundDampingRateMultiplier,
    ReboundDampingRateMultiplier = row.SuspensionDamper.ReboundDampingRateMultiplier
  }
  data.SuspensionRideHeight = {
    RideHeightChange = row.SuspensionRideHeight.RideHeightChange
  }
  data.AntiRollBar = {
    AntiRollBarRateMultiplier = row.AntiRollBar.AntiRollBarRateMultiplier
  }
  data.Aero = VehicleAeroToTable(row.Aero)
  -- data.Headlight = row.Headlight
  data.TrailerHitch = {
    ConnectionType = row.TrailerHitch.ConnectionType
  }
  data.CargoBed = VehicleCargoBedToTable(row.CargoBed)
  data.RoofRack = {
    CargoSpaceLocation = VectorToTable(row.RoofRack.CargoSpaceLocation),
    CargoSpaceSize = VectorToTable(row.RoofRack.CargoSpaceSize)
  }
  -- data.Wheel = row.Wheel
  data.WheelSpacer = {
    Space = row.WheelSpacer.Space
  }
  data.BrakePad = VehicleBrakePadToTable(row.BrakePad)
  data.AngleKit = {
    AngleIncreaseInDegree = row.AngleKit.AngleIncreaseInDegree
  }
  data.BrakePower = {
    BrakePowerMultiplier = row.BrakePower.BrakePowerMultiplier
  }
  data.Winch = {
    MaxForceKg = row.Winch.MaxForceKg,
    MaxLength = row.Winch.MaxLength
  }
  data.Taxi = {
    TaxiType = row.Taxi.TaxiType
  }
  data.ItemInventory = {
    NumSlots = row.ItemInventory.NumSlots
  }
  data.FuelTank = {
    row.FuelTank.FuelLiter
  }

  return data
end

---Convert AMTWinch to JSON serializable table
---@param winch UMTWinchComponent
local function WinchToTable(winch)
  if not winch:IsValid() then return {} end

  local data = {}

  -- data.InteractableComponent = winch.InteractableComponent
  -- data.CableComponent = winch.CableComponent
  -- data.MotorSoundComponent = winch.MotorSoundComponent
  -- data.AxleMeshComponent = winch.AxleMeshComponent
  -- data.HookMeshComponent = winch.HookMeshComponent
  -- data.RopeCrackingSoundComponent = winch.RopeCrackingSoundComponent
  data.Net_WinchPartKey = winch.Net_WinchPartKey:ToString()
  data.Net_WinchPartSlot = winch.Net_WinchPartSlot
  data.PartRow = VehiclePartRowToTable(winch.PartRow)
  -- data.Net_HookActor = winch.Net_HookActor
  -- data.Net_ControllerActor = winch.Net_ControllerActor
  data.Net_bAttached = winch.Net_bAttached
  -- data.Net_AttachedActor = winch.Net_AttachedActor
  -- data.Net_AttachedComponent = winch.Net_AttachedComponent
  data.Net_AttachedLocation = VectorToTable(winch.Net_AttachedLocation)
  data.Net_AttachTransformSpace = winch.Net_AttachTransformSpace
  data.Net_Length = winch.Net_Length
  data.Net_WinchControl = winch.Net_WinchControl
  data.Net_bNotEnoughForce = winch.Net_bNotEnoughForce

  return data
end

---Converts UMTTowRequestComponent to JSON serializable table
---@param tow UMTTowRequestComponent
local function TowRequestCompToTable(tow)
  local data = {}

  if not tow:IsValid() then return {} end

  -- data.DestinationActor = tow.DestinationActor
  -- data.Marker = tow.Marker
  data.Net_StartLocation = VectorToTable(tow.Net_StartLocation)
  data.Net_DestinationAbsoluteLocation = VectorToTable(tow.Net_DestinationAbsoluteLocation)
  data.Net_Payment = tow.Net_Payment
  data.Net_bArrived = tow.Net_bArrived
  data.Net_TowRequestFlags = tow.Net_TowRequestFlags
  data.Net_LastWreckerPC = GetPlayerUniqueId(tow.Net_LastWreckerPC)
  data.Net_PoliceTowingVehicleDriverCharacterGuid = GuidToString(tow.Net_PoliceTowingVehicleDriverCharacterGuid)
  data.LastWrecker = tow.LastWrecker:IsValid() and tow.LastWrecker.Net_VehicleId or json.null

  return data
end

---Converts FMHTransmissionGear to JSON serializable table
---@param gear FMHTransmissionGear
local function TransGearToTable(gear)
  return {
    GearRatio = gear.GearRatio,
    Inertia = gear.Inertia,
    Name = gear.Name:ToString(),
  }
end

---Converts FMHTransmissionProperty to JSON serializable table
---@param trans FMHTransmissionProperty
local function TransPropertyToTable(trans)
  local data = {}

  data.Type = trans.Type
  data.ClutchType = trans.ClutchType

  data.Gears = {}
  trans.Gears:ForEach(function(index, element)
    table.insert(data.Gears, TransGearToTable(element:get()))
  end)

  data.DefaultGearIndex = trans.DefaultGearIndex
  data.ShiftTimeSeconds = trans.ShiftTimeSeconds
  data.AutoShiftComportRPM = trans.AutoShiftComportRPM
  data.TorqueConvertorStallRPM = trans.TorqueConvertorStallRPM
  data.TorqueConvertorStallRatioPower = trans.TorqueConvertorStallRatioPower
  data.TorqueConvertorTorqueRate = trans.TorqueConvertorTorqueRate
  data.CVT_InputRPMRange = Vector2DToTable(trans.CVT_InputRPMRange)
  data.CVT_ClutchRPMRange = Vector2DToTable(trans.CVT_ClutchRPMRange)
  data.CVT_ClutchCurvePow = trans.CVT_ClutchCurvePow
  data.CVT_GearRatios = Vector2DToTable(trans.CVT_GearRatios)
  -- data.GearGrindingSound = trans.GearGrindingSound

  return data
end

---Converts UMTDriveShaftComponent to JSON serializable table
---@param drive UMTDriveShaftComponent
local function DriveShaftToTable(drive)
  if not drive:IsValid() then return {} end

  return {
    TransmissionComponentName = drive.TransmissionComponentName:ToString(),
    Inertia = drive.Inertia,
    TransmissionComponent = drive.TransmissionComponent:IsValid() and {
      CurrentGear = drive.TransmissionComponent.CurrentGear,
      TransmissionProperty = TransPropertyToTable(drive.TransmissionComponent.TransmissionProperty)
    } or json.null
  }
end

---Converts FMTConstraintCollisionLock to JSON serializable table
---@param constraint FMTConstraintCollisionLock
local function ConstraintCollisionToTable(constraint)
  local data = {}

  data.CollisionComponentNames = {} ---@type string[]
  constraint.CollisionComponentNames:ForEach(function(index, element)
    table.insert(data, element:get():ToString())
  end)

  data.UnlockDirection = constraint.UnlockDirection

  return data
end

---Converts FMTConstraintRangeConfig to JSON serializable table
---@param constraint FMTConstraintRangeConfig
local function ConstraintRangeToTable(constraint)
  return {
    LinearLimitRange = Vector2DToTable(constraint.LinearLimitRange),
    TwistLimitDegrees = Vector2DToTable(constraint.TwistLimitDegrees),
    bAngularRotationOffset = constraint.bAngularRotationOffset,
    AngularRotationOffsetStart = RotatorToTable(constraint.AngularRotationOffsetStart),
    AngularRotationOffsetEnd = RotatorToTable(constraint.AngularRotationOffsetEnd),
  }
end

---Converts UMTConstraintComponent to JSON serializable table
---@param constraint UMTConstraintComponent
local function ConstraintToTable(constraint)
  if not constraint:IsValid() then return {} end

  local data = {}

  data.bDisableSimulationOnTerm1 = constraint.bDisableSimulationOnTerm1
  data.bDisableSimulationOnTerm2 = constraint.bDisableSimulationOnTerm2
  data.bOverridePos1 = constraint.bOverridePos1
  data.OverridePos1 = VectorToTable(constraint.OverridePos1)
  data.bOverridePos2 = constraint.bOverridePos2
  data.OverridePos2 = VectorToTable(constraint.OverridePos2)
  data.bHydraulic = constraint.bHydraulic
  data.bPTOHydraulic = constraint.bPTOHydraulic
  data.bLinearHydraulic = constraint.bLinearHydraulic
  data.bAngularHydraulic = constraint.bAngularHydraulic
  data.LinearSpeed = constraint.LinearSpeed
  data.LinearPositionStrength = constraint.LinearPositionStrength
  data.LinearVelocityStrength = constraint.LinearVelocityStrength
  data.LinearMaxForce = constraint.LinearMaxForce
  data.bLimitLinearRange = constraint.bLimitLinearRange
  data.LimitLinearRange = Vector2DToTable(constraint.LimitLinearRange)
  data.AngularSpeed = constraint.AngularSpeed
  data.AngularPositionStrength = constraint.AngularPositionStrength
  data.AngularVelocityStrength = constraint.AngularVelocityStrength
  data.AngularMaxForce = constraint.AngularMaxForce

  data.CollisionLocks = {}
  constraint.CollisionLocks:ForEach(function(index, element)
    table.insert(data.CollisionLocks, ConstraintCollisionToTable(element:get()))
  end)

  data.RangeConfigs = {}
  constraint.RangeConfigs:ForEach(function(index, element)
    table.insert(data.RangeConfigs, ConstraintRangeToTable(element:get()))
  end)

  -- data.HydraulicSound = constraint.HydraulicSound
  data.DisableCollisionComponentNames = {}
  constraint.DisableCollisionComponentNames:ForEach(function(index, element)
    table.insert(data.DisableCollisionComponentNames, element:get():ToString())
  end)

  -- data.DisableCollisionComponents = constraint.DisableCollisionComponents
  -- data.Net_BodyLocalMovements = constraint.Net_BodyLocalMovements
  -- data.HydraulicAudioComponent = constraint.HydraulicAudioComponent
  data.Net_HydraulicControl = constraint.Net_HydraulicControl
  data.Net_TargetPosition = constraint.Net_TargetPosition

  return data
end

---Converts UMTStrapComponent to JSON serializable table
---@param strap UMTStrapComponent
local function StrapCompToTable(strap)
  if not strap:IsValid() then return {} end

  local data = {}

  data.Net_Cargo = strap.Net_Cargo.Net_CargoKey:ToString()
  -- data.Net_Wheel = strap.Net_Wheel -- cyclic dependency
  -- data.Net_TargetComponent = strap.Net_TargetComponent
  -- data.Net_TowingComponent = strap.Net_TowingComponent
  data.Net_TowedVehicle = strap.Net_TowedVehicle.Net_VehicleId
  data.Net_Transform = TransformToTable(strap.Net_Transform)
  data.Constraint = ConstraintToTable(strap.Constraint)
  -- data.RopeMeshComponents = strap.RopeMeshComponents
  -- data.BuckleComponents = strap.BuckleComponents

  return data
end

---Converts UMTDifferentialComponent to JSON serializable table
---@param diff UMTDifferentialComponent
local function DiffToTable(diff)
  if not diff:IsValid() then return {} end

  return {
    LSDSlotName = diff.LSDSlotName:ToString(),
    LSDSlotIndex = diff.LSDSlotIndex,
    TransmissionComponentName = diff.TransmissionComponentName:ToString(),
    DifferentialComponentName = diff.DifferentialComponentName:ToString(),
    LinkGearRatio = diff.LinkGearRatio,
    Inertia = diff.Inertia,
    bAllowLockableLSD = diff.bAllowLockableLSD,
    -- TransmissionComponent = diff.TransmissionComponent,
    -- DifferentialComponent = diff.DifferentialComponent,
    DataAsset = diff.DataAsset:IsValid() and {
      LSDType = diff.DataAsset.LSDType,
      ClutchPackAccel = diff.DataAsset.ClutchPackAccel,
      ClutchPackBrake = diff.DataAsset.ClutchPackBrake,
    } or json.null
  }
end

---Converts UMHWheelComponent to JSON serializable table
---@param wheel UMHWheelComponent
local function WheelCompToTable(wheel)
  if not wheel:IsValid() then return {} end

  local data = {}

  data.WheelSlotIndex = wheel.WheelSlotIndex

  data.WheelFlags = {} ---@type number[]
  wheel.WheelFlags:ForEach(function(index, element)
    table.insert(data.WheelFlags, element:get())
  end)

  data.DriveShaftComponentName = wheel.DriveShaftComponentName:ToString()
  data.DifferentialComponentName = wheel.DifferentialComponentName:ToString()
  data.LinkGearRatio = wheel.LinkGearRatio
  data.TirePhysicsData = wheel.TirePhysicsData:IsValid() and {
    TirePhysicsParams = TirePhysicsToTable(wheel.TirePhysicsData.TirePhysicsParams)
  } or json.null
  data.BrushTirePhysics = {
    ContactPatchLength = wheel.BrushTirePhysics.ContactPatchLength,
    ContactPatchStaticLength = wheel.BrushTirePhysics.ContactPatchStaticLength
  }
  data.Inertia = wheel.Inertia
  data.SpringStroke = wheel.SpringStroke
  data.SpringLength = wheel.SpringLength
  data.SpringK = wheel.SpringK
  data.SpringBoundDamping = wheel.SpringBoundDamping
  data.SpringReboundDamping = wheel.SpringReboundDamping
  data.bSteer = wheel.bSteer
  data.bReverseSteer = wheel.bReverseSteer
  data.bSteerBy5thWheel = wheel.bSteerBy5thWheel
  data.bTagAxleSteer = wheel.bTagAxleSteer
  data.SteerBy5thWheelPivotX = wheel.SteerBy5thWheelPivotX
  data.TagAxleSteerPivotX = wheel.TagAxleSteerPivotX
  data.MaxSteeringAngleDegree = wheel.MaxSteeringAngleDegree
  data.MaxSteeringAngleDegreePerSeconds = wheel.MaxSteeringAngleDegreePerSeconds
  data.DisableSteeringSpeedKPH = wheel.DisableSteeringSpeedKPH
  data.CasterDegree = wheel.CasterDegree
  data.KingpinOffset = wheel.KingpinOffset
  data.KingpinAngle = wheel.KingpinAngle
  data.HandleBarOffset = wheel.HandleBarOffset
  data.BrakeRatio = wheel.BrakeRatio
  data.bHandBrake = wheel.bHandBrake
  data.TreadWidthOverride = wheel.TreadWidthOverride
  data.UnsprungMassMassFromBodyMultiplier = wheel.UnsprungMassMassFromBodyMultiplier
  data.DriveShaftComponent = DriveShaftToTable(wheel.DriveShaftComponent)
  data.DifferentialComponent = DiffToTable(wheel.DifferentialComponent)
  -- data.SkidSoundComponent = wheel.SkidSoundComponent
  -- data.RoadNoiseSoundComponent = wheel.RoadNoiseSoundComponent
  -- data.SurfaceSoundComponent = wheel.SurfaceSoundComponent
  -- data.SurfaceEnvSoundComponent = wheel.SurfaceEnvSoundComponent
  -- data.BrakeSoundComponent = wheel.BrakeSoundComponent
  -- data.SurfaceLoopNC = wheel.SurfaceLoopNC
  -- data.SurfaceLoopNS = wheel.SurfaceLoopNS
  -- data.BrakeSmokeEffect = wheel.BrakeSmokeEffect
  -- data.InteractableComponent = wheel.InteractableComponent
  data.Strap = StrapCompToTable(wheel.Strap)
  -- data.ContactSurfaceSound = wheel.ContactSurfaceSound
  -- data.SurfaceEnvSound = wheel.SurfaceEnvSound

  return data
end

---Converts UMTTowingComponent to JSON serializable table
---@param tow UMTTowingComponent
local function TowCompToTable(tow)
  if not tow:IsValid() then return {} end

  local data = {}

  data.HookType = tow.HookType
  -- data.HookSound = tow.HookSound
  -- data.UnhookSound = tow.UnhookSound
  -- data.InteractableComponent = tow.InteractableComponent
  data.Strap = StrapCompToTable(tow.Strap)
  -- data.DisableCollisionComponents = tow.DisableCollisionComponents

  return data
end

---Converts UMTVehicleAttachmentPartComponent to JSON serializable table
---@param comp UMTVehicleAttachmentPartComponent
local function VehicleAttachmentPartCompToTable(comp)
  if not comp:IsValid() then return {} end

  return {
    Net_PartKey = comp.Net_PartKey:ToString(),
    Net_PartSlot = comp.Net_PartSlot
  }
end

---Convert UMTVehicleCargoSpaceComponent to JSON serializable table
---@param cargoSpace UMTVehicleCargoSpaceComponent
local function VehicleCargoSpaceCompToTable(cargoSpace)
  if not cargoSpace:IsValid() then return {} end

  local data = {}

  data.CargoSpaceType = cargoSpace.CargoSpaceType
  data.bFixCargo = cargoSpace.bFixCargo
  data.bUnlimitedHeight = cargoSpace.bUnlimitedHeight
  data.DumpVolume = cargoSpace.DumpVolume
  data.DumpCargoSurfaceSlopeYAngleDegree = cargoSpace.DumpCargoSurfaceSlopeYAngleDegree
  data.bAllowPutdownCargoByInteraction = cargoSpace.bAllowPutdownCargoByInteraction
  -- data.InteractableComponent = cargo.InteractableComponent
  -- data.DumpMeshComponent = cargo.DumpMeshComponent
  -- data.DummyCargoInteractable = cargo.DummyCargoInteractable

  data.Net_Cargos = {}
  cargoSpace.Net_Cargos:ForEach(function(index, element)
    table.insert(data.Net_Cargos, cargo.CargoToTable(element:get()))
  end)

  data.Net_DroppedCargos = {}
  cargoSpace.Net_DroppedCargos:ForEach(function(index, element)
    table.insert(data.Net_DroppedCargos, cargo.CargoToTable(element:get()))
  end)

  data.Net_BoxExtent = VectorToTable(cargoSpace.Net_BoxExtent)
  data.Net_LoadedItemType = cargoSpace.Net_LoadedItemType
  data.Net_LoadedItemVolume = cargoSpace.Net_LoadedItemVolume
  data.Net_CargoSpaceRuntimeFlags = cargoSpace.Net_CargoSpaceRuntimeFlags

  data.DroppedCargoCandidates = {}
  cargoSpace.DroppedCargoCandidates:ForEach(function(key, value)
    data.DroppedCargoCandidates[key:get().Net_CargoKey:ToString()] = value:get()
  end)

  data.Net_CarryingVehicles = {}
  cargoSpace.Net_CarryingVehicles:ForEach(function(index, element)
    table.insert(data.Net_CarryingVehicles, element:get().Net_VehicleId)
  end)

  data.OverlappedVehicles = {}
  cargoSpace.OverlappedVehicles:ForEach(function(index, element)
    table.insert(data.OverlappedVehicles, element:get().Net_VehicleId)
  end)

  return data
end

---Converts FMTVehicleCargoPartAndSlot to JSON serializable table
---@param cargo FMTVehicleCargoPartAndSlot
local function VehicleCargoPartToTable(cargo)
  return {
    CargoSpace = VehicleCargoSpaceCompToTable(cargo.CargoSpace),
    Slot = cargo.Slot
  }
end

---Converts UMTPoliceVehicleComponent to JSON serializable table
---@param police UMTPoliceVehicleComponent
local function PoliceVehicleCompToTable(police)
  if not police:IsValid() then return {} end

  local data = {}

  data.Server_PendingTicketSuspects = {}
  police.Server_PendingTicketSuspects:ForEach(function(index, element)
    table.insert(
      data.Server_PendingTicketSuspects,
      GuidToString(element:get().Net_MTPlayerState.CharacterGuid)
    )
  end)

  return data
end

---Converts FMotorTownAIDriverSetting to JSON serializable table
---@param ai FMotorTownAIDriverSetting
local function AIDriverSettingToTable(ai)
  return {
    BrakingG = ai.BrakingG,
    LateralG = ai.LateralG,
    RaceBrakingG = ai.RaceBrakingG,
    RaceLateralG = ai.RaceLateralG
  }
end

---Converts FMTAntiRollBarParams to JSON serializable table
---@param rollbar FMTAntiRollBarParams
local function AntiRollbarToTable(rollbar)
  return {
    Wheel0Name = rollbar.Wheel0Name:ToString(),
    Wheel1Name = rollbar.Wheel1Name:ToString(),
    SpringK = rollbar.SpringK,
    SpringD = rollbar.SpringD,
  }
end

---Converts FMTVehicleSuspensionParams to JSON serializable table
---@param sus FMTVehicleSuspensionParams
local function VehicleSuspensionParamToTable(sus)
  return {
    WheelSlotIndex = sus.WheelSlotIndex,
    ComponentName = sus.ComponentName:ToString(),
    SuspensionType = sus.SuspensionType,
    WheelHubBoneName = sus.WheelHubBoneName:ToString(),
    TrailArmBoneName = sus.TrailArmBoneName:ToString(),
    TrailArmAxleSocketName = sus.TrailArmAxleSocketName:ToString(),
  }
end

---Converts FMTVehiclePistonParams to JSON serializable table
---@param piston FMTVehiclePistonParams
local function VehiclePistonParamToTable(piston)
  return {
    ComponentName = piston.ComponentName:ToString(),
    BaseComponentName = piston.BaseComponentName:ToString(),
    TargetComponentName = piston.TargetComponentName:ToString(),
    BaseSocketName = piston.BaseSocketName:ToString(),
    TargetSocketName = piston.TargetSocketName:ToString(),
  }
end

---Convert FMTVehicleDiffLockingState to JSON serializable table
---@param diff FMTVehicleDiffLockingState
local function VehicleDiffLockingStateToTable(diff)
  local data = {}

  data.Name = diff.Name:ToString()

  data.Differentials = {}
  diff.Differentials:ForEach(function(key, value)
    data.Differentials[key:get():ToString()] = value:get()
  end)

  data.GearRatio = diff.GearRatio
  data.bDisableBrakeTCS = diff.bDisableBrakeTCS

  return data
end

---Convert FMTVehicleLiftAxle to JSON serializable table
---@param axle FMTVehicleLiftAxle
local function VehicleLiftAxleToTable(axle)
  local data = {}

  data.Name = axle.Name:ToString()
  data.WheelIndexToHeight = {}
  axle.WheelIndexToHeight:ForEach(function(key, value)
    data.WheelIndexToHeight[key:get()] = value:get()
  end)

  return data
end

---Convert FMTVehicleWheelAxle to JSON serializable table
---@param axle FMTVehicleWheelAxle
local function VehicleWheelAxleToTable(axle)
  local data = {}

  data.AxleIndex = axle.AxleIndex
  data.WheelIndices = {} ---@type number[]
  axle.WheelIndices:ForEach(function(index, element)
    table.insert(data.WheelIndices, element:get())
  end)
  data.LocationX = axle.LocationX

  return data
end

---Convert FMTNetWheelHotState to JSON serializable table
---@param state FMTNetWheelHotState
local function NetWheelHotStateToTable(state)
  return {
    BrakeTemperature = state.BrakeTemperature,
    BrakeCoreTemperature = state.BrakeCoreTemperature,
    TireCoreTemperature = state.TireCoreTemperature,
    TireBrushTemperature = state.TireBrushTemperature,
  }
end

---Convert FMTVehicleColdState to JSON serializable table
---@param state FMTVehicleColdState
local function VehicleColdStateToTable(state)
  local data = {}

  data.DriveMode = state.DriveMode

  data.ToggleFunctions = {} ---@type boolean[]
  state.ToggleFunctions:ForEach(function(index, element)
    table.insert(data.ToggleFunctions, element:get())
  end)

  data.TurnSignal = state.TurnSignal
  data.HeadLightMode = state.HeadLightMode
  data.SirenIndex = state.SirenIndex
  data.bIsAIDriving = state.bIsAIDriving
  data.bStoppedInParkingSpace = state.bStoppedInParkingSpace
  data.bHorn = state.bHorn
  data.bAcceptTaxiPassenger = state.bAcceptTaxiPassenger

  data.RemovedWheels = {} ---@type number[]
  state.RemovedWheels:ForEach(function(index, element)
    table.insert(data.RemovedWheels, element:get())
  end)

  data.DiffLockIndex = state.DiffLockIndex

  data.LiftedAxleIndices = {} ---@type number[]
  state.LiftedAxleIndices:ForEach(function(index, element)
    table.insert(data.LiftedAxleIndices, element:get())
  end)

  data.LastLocationsInRoad = {}
  state.LastLocationsInRoad:ForEach(function(index, element)
    table.insert(data.LastLocationsInRoad, {
      Location = VectorToTable(element:get().Location),
      Rotation = RotatorToTable(element:get().Rotation),
    })
  end)

  return data
end

---Convert FMTVehicleState to JSON serializable table
---@param state FMTVehicleState
local function VehicleStateToTable(state)
  local data = {}

  data.Fuel = state.Fuel
  data.Condition = state.Condition
  data.OdoMeterKm = state.OdoMeterKm
  data.Wheels = {} ---@type table[]
  state.Wheels:ForEach(function(index, element)
    table.insert(data.Wheels, NetWheelHotStateToTable(element:get()))
  end)
  data.LiftAxleProgresses = {} ---@type number[]
  state.LiftAxleProgresses:ForEach(function(index, element)
    table.insert(data.LiftAxleProgresses, element:get())
  end)

  return data
end

---Convert FMTVehicleOwnerSetting to JSON serializable table
---@param setting FMTVehicleOwnerSetting
local function VehicleOwnerSettingToTable(setting)
  local data = {}

  data.bLocked = setting.bLocked
  data.DriveAllowedPlayers = setting.DriveAllowedPlayers

  if setting.LevelRequirementsToDrive:IsValid() then
    data.LevelRequirementsToDrive = {} ---@type number[]
    setting.LevelRequirementsToDrive:ForEach(function(index, element)
      table.insert(data.LevelRequirementsToDrive, element:get())
    end)
  end

  data.VehicleOwnerProfitShare = setting.VehicleOwnerProfitShare

  return data
end

---Convert FMTNetEngineHotState to JSON serializable table
---@param engine FMTNetEngineHotState
local function NetEngineHotStateToTable(engine)
  return {
    bStarterOn = engine.bStarterOn,
    bIgnitionOn = engine.bIgnitionOn,
    CurrentRPM = engine.CurrentRPM,
    CoolantTemp = engine.CoolantTemp,
    RegenBrake = engine.RegenBrake,
    JakeBrake = engine.JakeBrake,
  }
end

-- Vehicle serialization functions (VehicleCustomizationToTable, VehicleDecalToTable, VehiclePartToTable, etc.)
-- are now provided by shared/VehicleSerialization.lua

---Convert FMTVehicleAINetState to JSON serializable table
---@param state FMTVehicleAINetState
local function VehicleAINetStateToTable(state)
  local data = {}

  data.CrossroadId = state.CrossroadId
  data.LastCrossRoadId = state.LastCrossRoadId
  data.CrossroadEnterTimeSeconds = state.CrossroadEnterTimeSeconds

  data.CrossRoadNodeIndices = {} ---@type number[]
  state.CrossRoadNodeIndices:ForEach(function(index, element)
    table.insert(data.CrossRoadNodeIndices, element:get())
  end)

  return data
end

---Convert AMotorTownRoad to JSON serializable table
---@param road AMotorTownRoad
local function MotorTownRoadToTable(road)
  if not road:IsValid() then return {} end

  local data = {}

  data.RoadType = road.RoadType
  data.CourseKey = road.CourseKey:ToString()
  data.LaneWidth = road.LaneWidth
  data.NumForwardLanes = road.NumForwardLanes
  data.NumBackwardLanes = road.NumBackwardLanes
  data.bCopyFromLandscape = road.bCopyFromLandscape
  data.CopyFromLandscapeWidthMultiplier = road.CopyFromLandscapeWidthMultiplier
  data.RoadFlags = road.RoadFlags
  data.SpeedLimitKPH = road.SpeedLimitKPH

  data.ExcludeConnectionRoads = {} ---@type string[]
  road.ExcludeConnectionRoads:ForEach(function(index, element)
    table.insert(data.ExcludeConnectionRoads, element:get().CourseKey:ToString())
  end)

  data.MaxRoadSideTowDistance = road.MaxRoadSideTowDistance
  -- data.Spline = road.Spline
  -- data.SplineBounds = road.SplineBounds

  return data
end

---Convert FMTLaptimeModule to JSON serializable table
---@param time FMTLaptimeModule
local function LaptimeModuleToTable(time)
  local data = {}

  data.Courses = {}
  time.Courses:ForEach(function(key, value)
    data.Courses[key:get():ToString()] = {
      NumSections = value:get().NumSections
    }
  end)
  data.CourseRoad = MotorTownRoadToTable(time.CourseRoad)
  data.OverlappedRaceSection = time.OverlappedRaceSection:IsValid() and {
    CourseName = time.OverlappedRaceSection.CourseName:ToString(),
    RaceSectionIndex = time.OverlappedRaceSection.RaceSectionIndex,
    bIsStopBox = time.OverlappedRaceSection.bIsStopBox
  } or json.null

  return data
end

---Convert FMTVehicleHookParams to JSON serializable table
---@param param FMTVehicleHookParams
local function VehicleHookParamToTable(param)
  return {
    HookType = param.HookType,
    HookSocketName = param.HookSocketName:ToString(),
    -- HookComponent = param.HookComponent,
    HookLocation = VectorToTable(param.HookLocation),
  }
end

---Convert vehicle mirror position to JSON serializable table
---@param mirror FMTVehicleMirrorPosition
local function VehicleMirrorPositionToTable(mirror)
  return {
    CurvatureMultiplier = mirror.CurvatureMultiplier,
    Name = mirror.Name:ToString(),
    Rotation = RotatorToTable(mirror.Rotation)
  }
end

---Convert vehicle setting to JSON serializable table
---@param setting FMTVehicleSetting
local function VehicleSettingToTable(setting)
  return {
    SettingType = setting.SettingType,
    Value = SettingValueToTable(setting.Value)
  }
end

---Determines the drive type (2WD/4WD/AWD/6WD) of a vehicle
---by analyzing its drivetrain topology.
---
---Static detection: checks which wheels have valid DriveShaftComponent
---connections back to the transmission. Groups driven wheels by axle.
---
---Runtime detection: reads DiffLockings[DiffLockIndex] to determine
---which differentials are currently Disconnected vs Open/Locked.
---
---@param vehicle AMTVehicle
---@return table drive_info with fields:
---  drive_type: string ("2WD"|"4WD"|"6WD"|"RWD"|"FWD"|"AWD")
---  driven_wheel_count: number of wheels with valid drive shaft
---  total_wheel_count: total number of wheels
---  driven_axle_indices: list of axle indices that have driven wheels
---  total_axle_count: total number of axles
---  num_differentials: number of differential components
---  current_diff_lock_index: current DiffLockIndex from cold state
---  current_disconnected_diffs: list of differential names currently disconnected
local function GetDriveInfo(vehicle)
  local info = {}

  -- Count differentials
  local numDiffs = 0
  vehicle.Differentials:ForEach(function(index, element)
    numDiffs = numDiffs + 1
  end)
  info.num_differentials = numDiffs

  -- Find which wheels are driven (have valid drive shaft connection)
  local drivenWheelIndices = {} ---@type number[]
  local totalWheels = 0
  vehicle.Wheels:ForEach(function(index, element)
    totalWheels = totalWheels + 1
    local wheel = element:get()
    if wheel:IsValid() and wheel.DriveShaftComponent:IsValid() then
      table.insert(drivenWheelIndices, wheel.WheelSlotIndex)
    end
  end)
  info.driven_wheel_count = #drivenWheelIndices
  info.total_wheel_count = totalWheels

  -- Map driven wheels to axles
  local drivenAxleSet = {} ---@type table<number, boolean>
  local totalAxles = 0
  vehicle.WheelAxles:ForEach(function(axleIdx, axleElement)
    totalAxles = totalAxles + 1
    local axle = axleElement:get()
    axle.WheelIndices:ForEach(function(_, wheelIdxElement)
      local wheelIdx = wheelIdxElement:get()
      for _, drivenIdx in ipairs(drivenWheelIndices) do
        if wheelIdx == drivenIdx then
          drivenAxleSet[axle.AxleIndex] = true
          break
        end
      end
    end)
  end)

  local drivenAxleIndices = {}
  for axleIdx, _ in pairs(drivenAxleSet) do
    table.insert(drivenAxleIndices, axleIdx)
  end
  table.sort(drivenAxleIndices)
  info.driven_axle_indices = drivenAxleIndices
  info.total_axle_count = totalAxles

  -- Determine drive type string
  local drivenAxleCount = #drivenAxleIndices
  if drivenAxleCount == 0 then
    info.drive_type = "None"
  elseif totalAxles <= 2 then
    -- Standard car: 2 axles
    if drivenAxleCount >= 2 then
      info.drive_type = "AWD"
    elseif drivenAxleCount == 1 then
      -- Check if front or rear axle is driven
      -- Axle with higher LocationX is front, lower is rear
      -- But simpler: axle index 0 is typically front
      -- Use the driven axle index to guess F vs R
      local drivenAxle = drivenAxleIndices[1]
      -- If only 1 axle total, it's just "2WD"
      if totalAxles == 1 then
        info.drive_type = "2WD"
      elseif drivenAxle == 0 then
        info.drive_type = "FWD"
      else
        info.drive_type = "RWD"
      end
    end
  else
    -- Multi-axle (trucks): count driven axles
    if drivenAxleCount == totalAxles then
      info.drive_type = tostring(drivenAxleCount * 2) .. "WD"  -- "6WD", "8WD"
    elseif drivenAxleCount >= 2 then
      info.drive_type = tostring(totalAxles * 2) .. "x" .. tostring(drivenAxleCount * 2) -- "6x4"
    else
      info.drive_type = tostring(totalAxles * 2) .. "x" .. tostring(drivenAxleCount * 2) -- "4x2"
    end
  end

  -- Runtime diff lock state
  info.current_diff_lock_index = vehicle.NetLC_ColdState.DiffLockIndex
  info.current_disconnected_diffs = {}

  local diffLockCount = 0
  vehicle.DiffLockings:ForEach(function() diffLockCount = diffLockCount + 1 end)

  if diffLockCount > 0 and info.current_diff_lock_index >= 0 then
    local currentIdx = 0
    vehicle.DiffLockings:ForEach(function(index, element)
      if currentIdx == info.current_diff_lock_index then
        local diffState = element:get()
        diffState.Differentials:ForEach(function(key, value)
          local diffName = key:get():ToString()
          local lockState = value:get() -- 0=Disconnect, 1=Open, 2=Locked
          if lockState == 0 then
            table.insert(info.current_disconnected_diffs, diffName)
          end
        end)
      end
      currentIdx = currentIdx + 1
    end)
  end

  -- If AWD-capable but currently has disconnected diffs, note the effective mode
  if info.drive_type == "AWD" and #info.current_disconnected_diffs > 0 then
    info.effective_drive_type = "Part-time"
  else
    info.effective_drive_type = info.drive_type
  end

  return info
end

---Convert AMTVehicle to JSON serializable table
---@param vehicle AMTVehicle
local function VehicleToTable(vehicle)
  if not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return {}
  end
  local data = {}

  -- data.DefaultVehicleFeatures = vehicle.DefaultVehicleFeatures
  data.ExControls = {}
  vehicle.ExControls:ForEach(function(index, element)
    table.insert(data.ExControls, element:get())
  end)

  -- data.BodyMaterials = vehicle.BodyMaterials
  -- data.BodyMaterialList = vehicle.BodyMaterialList
  data.BodyMaterialName = vehicle.BodyMaterialName:ToString()

  data.BodyMaterialNames = {} ---@type string[]
  vehicle.BodyMaterialNames:ForEach(function(index, element)
    table.insert(data.BodyMaterialNames, element:get():ToString())
  end)

  data.DecalableMaterialSlotNames = {} ---@type string[]
  vehicle.DecalableMaterialSlotNames:ForEach(function(index, element)
    table.insert(data.DecalableMaterialSlotNames, element:get():ToString())
  end)

  data.BodyColorMaterialSlotNames = {}
  vehicle.BodyColorMaterialSlotNames:ForEach(function(key, value)
    data.BodyColorMaterialSlotNames[key:get():ToString()] = value:get():ToString()
  end)

  data.ColorSlots = {}
  vehicle.ColorSlots:ForEach(function(key, value)
    data.ColorSlots[key:get():ToString()] = ColorSlotToTable(value:get())
  end)

  data.BodyColors = {}
  vehicle.BodyColors:ForEach(function(index, element)
    table.insert(data.BodyColors, VehicleColorToTable(element:get()))
  end)
  -- data.BusComponentClass = vehicle.BusComponentClass
  -- data.RootBody = vehicle.RootBody
  -- data.Mesh = vehicle.Mesh
  -- data.SteeringWheel = vehicle.SteeringWheel
  data.Wheels = {}
  vehicle.Wheels:ForEach(function(index, element)
    table.insert(data.Wheels, WheelCompToTable(element:get()))
  end)
  -- data.EngineComponent = vehicle.EngineComponent
  -- data.CargoSpaceInteractableComponent = vehicle.CargoSpaceInteractableComponent
  -- data.DrivingInput = vehicle.DrivingInput
  -- data.HornAudioComponent = vehicle.HornAudioComponent
  -- data.SirenAudioComponent = vehicle.SirenAudioComponent
  -- data.BackupBeepAudioComponent = vehicle.BackupBeepAudioComponent
  -- data.RefuelAudioComponent = vehicle.RefuelAudioComponent
  -- data.AirHydraulicAudioComponent = vehicle.AirHydraulicAudioComponent
  -- data.WindNoiseAudioComponent = vehicle.WindNoiseAudioComponent
  -- data.AirHydraulicSound = vehicle.AirHydraulicSound
  -- data.DriverSeatInteractionSphereComponent = vehicle.DriverSeatInteractionSphereComponent
  -- data.DriverSeatInteractableComponent = vehicle.DriverSeatInteractableComponent
  -- data.PassengerSeatInteractionSphereComponent = vehicle.PassengerSeatInteractionSphereComponent
  -- data.PassengerSeatInteractableComponent = vehicle.PassengerSeatInteractableComponent
  -- data.NavModifierComponent = vehicle.NavModifierComponent
  -- data.Dashboard = vehicle.Dashboard
  -- data.CameraSpringArm = vehicle.CameraSpringArm
  -- data.TrailCamera = vehicle.TrailCamera
  -- data.CockpitCamera = vehicle.CockpitCamera
  -- data.LOD1DisableTickComponents = vehicle.LOD1DisableTickComponents
  -- data.LOD2DisableTickComponents = vehicle.LOD2DisableTickComponents
  -- data.LOD2UnregisterComponents = vehicle.LOD2UnregisterComponents
  -- data.LOD3UnregisterComponents = vehicle.LOD3UnregisterComponents
  -- data.LOD4UnregisterComponents = vehicle.LOD4UnregisterComponents
  -- data.TransmissionComponent = vehicle.TransmissionComponent
  data.Differentials = {}
  vehicle.Differentials:ForEach(function(index, element)
    table.insert(data.Differentials, DiffToTable(element:get()))
  end)
  -- data.Seats = vehicle.Seats
  -- data.MirrorComponents = vehicle.MirrorComponents
  -- data.Doors = vehicle.Doors
  -- data.CargoSpaces = vehicle.CargoSpaces
  -- data.TaxiComponent = vehicle.TaxiComponent
  -- data.Net_BusComponent = vehicle.Net_BusComponent
  -- data.TruckComponent = vehicle.TruckComponent
  -- data.WreckerComponent = vehicle.WreckerComponent
  -- data.TrailerComponent = vehicle.TrailerComponent
  -- data.Headlights = vehicle.Headlights
  -- data.TailLights = vehicle.TailLights
  -- data.ReverseLights = vehicle.ReverseLights
  -- data.BlinkerLights = vehicle.BlinkerLights
  -- data.EmegencyLights = vehicle.EmegencyLights
  -- data.Constraints = vehicle.Constraints
  -- data.ForkliftTiltConstraint = vehicle.ForkliftTiltConstraint
  -- data.ForkliftLiftConstraints = vehicle.ForkliftLiftConstraints
  -- data.ForkliftForkLeftConstraint = vehicle.ForkliftForkLeftConstraint
  -- data.ForkliftForkRightConstraint = vehicle.ForkliftForkRightConstraint

  data.Winches = {}
  vehicle.Winches:ForEach(function(index, element)
    table.insert(data.Winches, WinchToTable(element:get()))
  end)

  data.TowRequestComponent = TowRequestCompToTable(vehicle.TowRequestComponent)
  data.TowingComponent = TowCompToTable(vehicle.TowingComponent)
  -- data.PartSlots = vehicle.PartSlots
  -- data.InteriorLights = vehicle.InteriorLights
  -- data.TaxiRoofSign = vehicle.TaxiRoofSign
  data.RearSpoiler = vehicle.RearSpoiler:IsValid() and {
    Net_PartKey = vehicle.RearSpoiler.Net_PartKey:ToString(),
    Net_PartSlot = vehicle.RearSpoiler.Net_PartSlot
  } or json.null
  data.RearWing = vehicle.RearWing:IsValid() and {
    Net_PartKey = vehicle.RearWing.Net_PartKey:ToString(),
    Net_PartSlot = vehicle.RearWing.Net_PartSlot
  } or json.null
  -- data.AeroParts = vehicle.AeroParts
  data.AttachmentParts = {}
  vehicle.AttachmentParts:ForEach(function(key, value)
    data.AttachmentParts[key:get()] = VehicleAttachmentPartCompToTable(value:get())
  end)

  data.AttachmentPartsComponents = {}
  vehicle.AttachmentPartsComponents:ForEach(function(index, element)
    data.AttachmentPartsComponents[index] = VehicleAttachmentPartCompToTable(element:get())
  end)

  data.Net_RoofRackParts = {}
  vehicle.Net_RoofRackParts:ForEach(function(index, element)
    data.Net_RoofRackParts[index] = VehicleCargoPartToTable(element:get())
  end)

  data.Net_CargoBedParts = {}
  vehicle.Net_CargoBedParts:ForEach(function(index, element)
    data.Net_CargoBedParts[index] = VehicleCargoPartToTable(element:get())
  end)

  data.Server_Winches = {}
  vehicle.Server_Winches:ForEach(function(key, value)
    data.Server_Winches[key:get()] = WinchToTable(value:get())
  end)

  data.TrailerHitch = vehicle.TrailerHitch:IsValid() and {
    ConnectionType = vehicle.TrailerHitch.ConnectionType
  } or json.null
  data.PoliceComponent = PoliceVehicleCompToTable(vehicle.PoliceComponent)
  data.SellerComponent = vehicle.SellerComponent:IsValid() and vehicle.SellerComponent.Marker:IsValid() and {
    Marker = VectorToTable(vehicle.SellerComponent.Marker:K2_GetActorLocation())
  } or json.null
  -- data.CraneComponent = vehicle.CraneComponent
  -- data.GetawayComponent = vehicle.GetawayComponent
  -- data.DecalComponent = vehicle.DecalComponent
  -- data.TankerFuelPumpComponent = vehicle.TankerFuelPumpComponent
  data.GameplayTagContainer = GameplayTagContainerToString(vehicle.GameplayTagContainer)
  -- data.StaticMeshDefaultTransforms = vehicle.StaticMeshDefaultTransforms
  data.bForSale = vehicle.bForSale
  data.bDrivable = vehicle.bDrivable
  data.bHasSteeringWheel = vehicle.bHasSteeringWheel
  data.bHasDriverSeat = vehicle.bHasDriverSeat
  data.bHasPassengerSeat = vehicle.bHasPassengerSeat
  data.AIDriverSetting = AIDriverSettingToTable(vehicle.AIDriverSetting)
  data.bIsOpenAir = vehicle.bIsOpenAir
  data.DefaultDrivingMode = vehicle.DefaultDrivingMode
  data.MaxSteeringAngleDegree = vehicle.MaxSteeringAngleDegree
  data.ParallelSteering = vehicle.ParallelSteering
  data.OptimalSlipAngleDegree = vehicle.OptimalSlipAngleDegree
  data.SteeringOffsetX = vehicle.SteeringOffsetX
  data.MaxSteeringWheelAngleDegree = vehicle.MaxSteeringWheelAngleDegree
  data.BrakeTorqueMultiplier = vehicle.BrakeTorqueMultiplier
  data.BrakeTemperatureMass = vehicle.BrakeTemperatureMass
  data.KeyboardSteerSpeed = vehicle.KeyboardSteerSpeed
  data.KeyboardSteerReturnSpeed = vehicle.KeyboardSteerReturnSpeed

  data.AntiRollBars = {}
  vehicle.AntiRollBars:ForEach(function(index, element)
    table.insert(data.AntiRollBars, AntiRollbarToTable(element:get()))
  end)

  data.Suspensions = {}
  vehicle.Suspensions:ForEach(function(index, element)
    table.insert(data.Suspensions, VehicleSuspensionParamToTable(element:get()))
  end)

  data.Pistons = {}
  vehicle.Pistons:ForEach(function(index, element)
    table.insert(data.Pistons, VehiclePistonParamToTable(element:get()))
  end)

  data.FuelTankCapacityInLiter = vehicle.FuelTankCapacityInLiter
  data.AirDragCoeff = vehicle.AirDragCoeff
  data.AeroLiftCoeff = Vector2DToTable(vehicle.AeroLiftCoeff)
  data.AeroLiftCoeff_Front = vehicle.AeroLiftCoeff_Front
  data.AeroLiftCoeff_Rear = vehicle.AeroLiftCoeff_Rear
  data.AirDragFrontalAreaMultiplier = vehicle.AirDragFrontalAreaMultiplier

  data.DiffLockings = {}
  vehicle.DiffLockings:ForEach(function(index, element)
    table.insert(data.DiffLockings, VehicleDiffLockingStateToTable(element:get()))
  end)

  data.LiftAxles = {}
  vehicle.LiftAxles:ForEach(function(index, element)
    table.insert(data.LiftAxles, VehicleLiftAxleToTable(element:get()))
  end)

  data.ControlSettings = {
    SteeringAssistMinSpeed = Vector2DToTable(vehicle.ControlSettings.SteeringAssistMinSpeed),
    SteeringSpeedInComfort = vehicle.ControlSettings.SteeringSpeedInComfort,
    bRearSteering = vehicle.ControlSettings.bRearSteering
  }
  data.PhysicsSettings = {
    TCSMinWheelSpeed = Vector2DToTable(vehicle.PhysicsSettings.TCSMinWheelSpeed)
  }
  data.bUseSteeringWheelSocketAsPivot = vehicle.bUseSteeringWheelSocketAsPivot
  data.bSteeringAttachedToSkeletalSocket = vehicle.bSteeringAttachedToSkeletalSocket
  data.LimitSteeringByLateralG = vehicle.LimitSteeringByLateralG
  data.bLeanDriver = vehicle.bLeanDriver
  data.BaseLeanForwardDegree = vehicle.BaseLeanForwardDegree
  -- data.HornSound = vehicle.HornSound
  data.HornFadeInSeconds = vehicle.HornFadeInSeconds
  data.HornFadeOutSeconds = vehicle.HornFadeOutSeconds
  -- data.SirenSounds = vehicle.SirenSounds
  -- data.AirBrakeSound = vehicle.AirBrakeSound
  -- data.ParkingBrakeSound = vehicle.ParkingBrakeSound
  -- data.ParkingBrakeReleaseSound = vehicle.ParkingBrakeReleaseSound
  -- data.BackupBeep = vehicle.BackupBeep
  -- data.RefuelingSound = vehicle.RefuelingSound
  data.RefuelSoundFadeInSeconds = vehicle.RefuelSoundFadeInSeconds
  data.RefuelSoundFadeOutSeconds = vehicle.RefuelSoundFadeOutSeconds
  -- data.RefuelingEndSound = vehicle.RefuelingEndSound
  -- data.RattleSound = vehicle.RattleSound
  data.RattleSoundG = vehicle.RattleSoundG
  -- data.WindNoiseSound = vehicle.WindNoiseSound
  data.WindNoiseVolume = vehicle.WindNoiseVolume
  data.Throttle = vehicle.Throttle
  data.Brake = vehicle.Brake
  data.Steer = vehicle.Steer
  data.HandBrake = vehicle.HandBrake
  data.Clutch = vehicle.Clutch
  data.BikeDriverLeaning = RotatorToTable(vehicle.BikeDriverLeaning)
  data.Net_VehicleFlags = vehicle.Net_VehicleFlags

  data.WheelAxles = {}
  vehicle.WheelAxles:ForEach(function(index, element)
    table.insert(data.WheelAxles, VehicleWheelAxleToTable(element:get()))
  end)

  -- data.LocalBoundsComponents = vehicle.LocalBoundsComponents
  -- data.LocalBoundsComponentDefaultTransforms = vehicle.LocalBoundsComponentDefaultTransforms
  -- data.VehicleReplicatedMovement = vehicle.VehicleReplicatedMovement
  -- data.VehicleReplicatedMovements = vehicle.VehicleReplicatedMovements
  data.NetLC_VehicleState = VehicleStateToTable(vehicle.NetLC_VehicleState)
  data.NetLC_ColdState = VehicleColdStateToTable(vehicle.NetLC_ColdState)
  data.NetLC_EngineHotState = NetEngineHotStateToTable(vehicle.NetLC_EngineHotState)
  data.NetLC_EngineColdState = {
    bDisabled = vehicle.NetLC_EngineColdState.bDisabled,
    bOverHeated = vehicle.NetLC_EngineColdState.bOverHeated
  }
  data.NetLC_TransmissionColdState = {
    CurrentGear = vehicle.NetLC_TransmissionColdState.CurrentGear
  }

  data.Net_Seats = {}
  if vehicle.Net_Seats:IsValid() and IsUObjectSafe(vehicle.Net_Seats) then
    vehicle.Net_Seats:ForEach(function(index, element)
      local seat = element:get()
      if IsUObjectSafe(seat) then
        local charGuid = json.null
        if seat.Character:IsValid() and IsUObjectSafe(seat.Character) and
           seat.Character.Net_MTPlayerState:IsValid() and IsUObjectSafe(seat.Character.Net_MTPlayerState) then
          charGuid = GuidToString(seat.Character.Net_MTPlayerState.CharacterGuid)
        end
        table.insert(data.Net_Seats, {
          SeatName = seat.SeatName:ToString(),
          Character = charGuid,
          bHasCharacter = seat.bHasCharacter
        })
      end
    end)
  end

  data.Net_Cargo = {
    CargoWeightKg = vehicle.Net_Cargo.CargoWeightKg,
    LoadedVolumes = vehicle.Net_Cargo.LoadedVolumes,
    MaxVolumes = vehicle.Net_Cargo.MaxVolumes,
    NumCargo = vehicle.Net_Cargo.NumCargo
  }
  data.Net_VehicleOwnerSetting = VehicleOwnerSettingToTable(vehicle.Net_VehicleOwnerSetting)

  data.Net_VehicleSettings = {}
  vehicle.Net_VehicleSettings:ForEach(function(index, element)
    table.insert(data.Net_VehicleSettings, {
      SettingType = element:get().SettingType,
      Value = SettingValueToTable(element:get().Value)
    })
  end)

  data.Customization = VehicleCustomizationToTable(vehicle.Customization)
  data.Net_Decal = VehicleDecalToTable(vehicle.Net_Decal)
  data.Net_OwnerPlayerState = vehicle.Net_OwnerPlayerState:IsValid() and
      GuidToString(vehicle.Net_OwnerPlayerState.CharacterGuid) or json.null
  data.Net_OwnerCharacterId = {
    CharacterGuid = GuidToString(vehicle.Net_OwnerCharacterId.CharacterGuid),
    UniqueNetId = vehicle.Net_OwnerCharacterId.UniqueNetId:ToString()
  }
  data.Net_OwnerCompanyGuid = GuidToString(vehicle.Net_OwnerCompanyGuid)
  data.Net_AccountNickname = vehicle.Net_AccountNickname:ToString()
  data.Net_VehicleId = vehicle.Net_VehicleId
  -- data.Server_OwnerPlayerController = vehicle.Server_OwnerPlayerController

  -- SAFETY: Net_Parts TArray is mutated by the replication system on the game thread.
  -- Reading it from the async webserver thread causes EXCEPTION_ACCESS_VIOLATION.
  -- Parts are delivered safely via the C++ ServerEnterVehicle hook instead.
  data.Net_Parts = {}

  -- data.UtilitySlots = vehicle.UtilitySlots
  data.Net_AINetData = VehicleAINetStateToTable(vehicle.Net_AINetData)
  -- data.InternalWindowMaterials = vehicle.InternalWindowMaterials
  -- data.LC_InteractionCandidates = vehicle.LC_InteractionCandidates
  data.Laptime = LaptimeModuleToTable(vehicle.Laptime)
  -- data.TrailerHitchSocketComponent = vehicle.TrailerHitchSocketComponent
  data.CurrentRoad = MotorTownRoadToTable(vehicle.CurrentRoad)

  data.Net_Hooks = {}
  if vehicle.Net_Hooks:IsValid() and IsUObjectSafe(vehicle.Net_Hooks) then
    vehicle.Net_Hooks:ForEach(function(index, element)
      local hook = element:get()
      if IsUObjectSafe(hook) then
        local tractor = hook.Tractor
        local trailer = hook.Trailer
        table.insert(data.Net_Hooks, {
          Tractor = tractor:IsValid() and IsUObjectSafe(tractor) and tractor.Net_VehicleId or json.null,
          Trailer = trailer:IsValid() and IsUObjectSafe(trailer) and trailer.Net_VehicleId or json.null,
          TractorParams = VehicleHookParamToTable(hook.TractorParams),
          TrailerParams = VehicleHookParamToTable(hook.TrailerParams),
        })
      end
    end)
  end

  data.Net_Tractor = vehicle.Net_Tractor:IsValid() and vehicle.Net_Tractor.Net_VehicleId or json.null
  data.Net_MovementOwnerPC = GetPlayerUniqueId(vehicle.Net_MovementOwnerPC) or json.null

  data.Server_TempMovementOwnerPCs = {}
  vehicle.Server_TempMovementOwnerPCs:ForEach(function(index, element)
    table.insert(data.Server_TempMovementOwnerPCs, GetPlayerUniqueId(element:get()))
  end)

  data.Server_LastMovementOwnerPC = GetPlayerUniqueId(vehicle.Server_LastMovementOwnerPC)
  data.Net_LastNoMovementOwnerPCServerTimeSeconds = vehicle.Net_LastNoMovementOwnerPCServerTimeSeconds
  data.Net_LastMovementOwnerPCName = vehicle.Net_LastMovementOwnerPCName:ToString()
  data.VehicleOwnerProfitShareMultiplier = vehicle.VehicleOwnerProfitShareMultiplier
  -- data.ExplosionDetector = vehicle.ExplosionDetector
  -- data.Server_GarbageCompress = vehicle.Server_GarbageCompress
  data.Server_LastPlayerController = GetPlayerUniqueId(vehicle.Server_LastPlayerController)
  -- data.IgnoreCollisionComponents = vehicle.IgnoreCollisionComponents
  data.Net_CarCarrierCargoSpace = VehicleCargoSpaceCompToTable(vehicle.Net_CarCarrierCargoSpace)
  data.Net_CompanyGuid = GuidToString(vehicle.Net_CompanyGuid)
  data.Net_CompanyName = vehicle.Net_CompanyName:ToString()
  -- data.OverlappingActors = vehicle.OverlappingActors
  -- data.AreaVolumes = vehicle.AreaVolumes
  -- data.WaterBodies = vehicle.WaterBodies
  data.Net_PTOThrottle = vehicle.Net_PTOThrottle
  data.Net_bPTOOn = vehicle.Net_bPTOOn

  data.DriveInfo = GetDriveInfo(vehicle)

  return data
end

---Convert AMTGarageActor to JSON serializable table
---@param garage AMTGarageActor
local function GarageToTable(garage)
  local data = {}

  data.GarageFlags = garage.GarageFlags
  data.GameplayTags = GameplayTagContainerToString(garage.GameplayTags)
  data.AvailableVehiclePartTagQuery = GameplayTagQueryToTable(garage.AvailableVehiclePartTagQuery)
  data.Location = VectorToTable(garage:K2_GetActorLocation())
  data.Rotation = RotatorToTable(garage:K2_GetActorRotation())

  return data
end

---Get all or selected vehicle state(s)
---@param id number? Get specific vehicle with ID
---@param fields string[]? Filter the result based on the table key(s)
---@param limit number?
---@param isControlled boolean?
local function GetVehicles(id, fields, limit, isControlled)
  local gameState = GetMotorTownGameState()
  local arr = {} ---@type table[]

  if not gameState:IsValid() then return arr end

  for i = 1, #gameState.Vehicles, 1 do
    local v = gameState.Vehicles[i]
    if not v:IsValid() or not IsUObjectSafe(v) or v:IsActorBeingDestroyed() then goto continue end

    -- Filter by id
    if id and id ~= v.Net_VehicleId then
      goto continue
    end

    if isControlled and not v.Net_MovementOwnerPC:IsValid() then
      goto continue
    end

    local vehicle = VehicleToTable(v)
    local filtered = {}

    if fields then
      for index, value in ipairs(fields) do
        if vehicle[value] == nil then
          error("Field " .. value .. " does not exist")
        end

        filtered[value] = vehicle[value]
      end
      -- Always returns the delivery point guid
      filtered.Net_VehicleId = vehicle.Net_VehicleId

      table.insert(arr, filtered)
    else
      table.insert(arr, vehicle)
    end

    -- Limit result if set
    if limit and #arr >= limit then
      return arr
    end

    ::continue::
  end
  return arr
end

local function GetVehiclesByTag(tags)
  local arr = {}

  for tagIndex, tag in ipairs(tags) do
    local actors = {}
    UEHelpers.GetGameplayStatics():GetAllActorsWithTag(
      GetCachedWorld(),
      FName(tag),
      actors
    )
    for i, actorContainer in ipairs(actors) do
      local vehicle = actorContainer:get()
      if vehicle:IsValid() and IsUObjectSafe(vehicle) and not vehicle:IsActorBeingDestroyed() then
        -- SAFETY: Net_Parts TArray concurrent access crash — skip on async thread.
        local parts = {}
        table.insert(arr, {
          fullName = vehicle:GetFullName(),
          classFullName = vehicle:GetClass():GetFullName(),
          position = vehicle:K2_GetActorLocation(),
          rotation = vehicle:K2_GetActorRotation(),
          decal = VehicleDecalToTable(vehicle.Net_Decal),
          customization = VehicleCustomizationToTable(vehicle.Customization),
          parts = parts,
        })
      end
    end
  end
  return arr
end

---Despawn selected vehicle
---@param id number Vehicle ID
---@param uniqueId string? Player unique net ID
local function DespawnVehicleById(id, uniqueId)
  local gameState = GetMotorTownGameState()

  if not gameState:IsValid() then return false end

  local vehicle = CreateInvalidObject()
  ---@cast vehicle AMTVehicle
  for i = 1, #gameState.Vehicles, 1 do
    local v = gameState.Vehicles[i]
    if v:IsValid() and IsUObjectSafe(v) and v.Net_VehicleId == id then
      vehicle = v
      break
    end
  end

  if not vehicle:IsValid() or not IsUObjectSafe(vehicle) then return false end

  for i = 1, #gameState.PlayerArray, 1 do
    local playerState = gameState.PlayerArray[i]
    ---@cast playerState AMotorTownPlayerState

    if uniqueId and uniqueId == GetUniqueNetIdAsString(playerState) then
      local PC = playerState:GetPlayerController()
      ---@cast PC AMotorTownPlayerController

      if PC:IsValid() and playerState.bIsAdmin then
        if playerState.bIsHost then
          PC:ServerDespawnVehicle(vehicle, 0)
          return true
        else
          return webhook.CreateServerRequest(
            "/vehicle/" .. id .. "/despawn",
            json.stringify {
              PlayerGuid = uniqueId
            }
          )
        end
      end
    end
  end
  return false
end

---Spawn vehicle dealer plot at given location
---@param location FVector Location to spawn
---@param rotation FRotator? Plot world rotation
---@param vehicleClass string? Vehicle blueprint class path
---@param vehicleParam table? Optional vehicle parameter
---@return boolean Success
---@return string? AssetTag Generated asset tag
local function SpawnVehicleDealer(location, rotation, vehicleClass, vehicleParam)
  local status, assetTag, actor = assetManager.SpawnActor(vehicleDealerSoftPath, location, rotation)

  if status and actor and actor:IsValid() then
    ---@cast actor AMTDealerVehicleSpawnPoint

    if vehicleParam then
      local Customizations = {}
      if vehicleParam.Customization then
        local Customization = vehicleParam.Customization
        for i, bc in ipairs(Customization.BodyColors) do
            ---@diagnostic disable-next-line: param-type-mismatch
            bc.MaterialSlotName = FName(bc.MaterialSlotName)
            Customization.BodyColors[i] = bc
        end
        Customizations = { Customization }
      end

      actor.VehicleParams[1] = {
        Customizations = Customizations,
        Parts = vehicleParam.Parts or {},
        VehicleKey = FName(vehicleParam.VehicleKey or "")
      }
    end
    return true, assetTag
  end
  return false
end

---Get all garages
---@return table[]
local function GetGarages()
  local data = {}
  local gameState = GetMotorTownGameState()

  if gameState:IsValid() then
    gameState.Garages:ForEach(function(index, element)
      table.insert(data, GarageToTable(element:get()))
    end)
  end

  return data
end

---Spawn garage at the given location and rotation
---@param location FVector
---@param rotation FRotator
local function SpawnGarage(location, rotation)
  local status, assetTag, actor = assetManager.SpawnActor(garageSoftPath, location, rotation)

  if status and actor and actor:IsValid() then
    return true, assetTag
  end
  return false
end

-- Console commands

RegisterConsoleCommandHandler("despawnvehicle", function()
  local actor = GetSelectedActor()

  if not actor:IsValid() then
    LogOutput("ERROR", "No actor selected")
    return false
  end

  local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")
  ---@cast vehicleClass UClass

  if not vehicleClass:IsValid() then
    LogOutput("ERROR", "Vehicle class not found")
    return false
  end

  if not actor:IsA(vehicleClass) then
    LogOutput("ERROR", "Selected actor is not a vehicle")
    return false
  end

  if not actor:IsActorBeingDestroyed() then
    ---@cast actor AMTVehicle

    local vehicleName = actor:GetFullName()
    if DespawnVehicleById(actor.Net_VehicleId, GetPlayerUniqueId(GetMyPlayerController())) then
      LogOutput("INFO", "Despawned vehicle: %s", vehicleName)
    end
  end
  return true
end)

RegisterKeyBind(Key.X, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
  local wasHit, hitResult = GetHitResultFromCenterLineTrace()
  if not wasHit then
    LogOutput("WARN", "Raycast hit nothing")
    return
  end

  local actor = GetActorFromHitResult(hitResult)
  if not actor:IsValid() then
    LogOutput("WARN", "Hit actor is not valid")
    return
  end

  local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")
  ---@cast vehicleClass UClass

  if not vehicleClass:IsValid() then
    LogOutput("ERROR", "Vehicle class not found")
    return
  end

  if not actor:IsA(vehicleClass) then
    LogOutput("INFO", "Raycast hit non-vehicle: %s", actor:GetFullName())
    return
  end

  if not actor:IsActorBeingDestroyed() then
    ---@cast actor AMTVehicle
    local vehicleName = actor:GetFullName()
    if DespawnVehicleById(actor.Net_VehicleId, GetPlayerUniqueId(GetMyPlayerController())) then
      LogOutput("INFO", "Despawned vehicle via raycast: %s", vehicleName)
    end
  end
end)

RegisterConsoleCommandHandler("setvehicleparam", function(Cmd, CommandParts, Ar)
  if not pcall(function()
        local fields = SplitString(table.remove(CommandParts, 1), ".")
        local value = CommandParts[1]

        if not fields then
          LogOutput("ERROR", "No fields value given.")
          return true
        end

        if value == nil then
          LogOutput("ERROR", "No valid value given.")
          return true
        end

        local PC = GetMyPlayerController()
        if PC:IsValid() then
          local pawn = PC:K2_GetPawn()
          local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")
          ---@cast vehicleClass UClass

          if pawn:IsValid() and pawn:IsA(vehicleClass) then
            RecursiveSetValue(pawn, fields, value)
          end
        end
      end) then
    LogOutput("WARN", "Failed to change %s field for pawn", CommandParts[2])
  end

  return true
end)

-- HTTP request handler

---Handle the get vehicles commands
---@type RequestPathHandler
local function HandleGetVehicles(session)
  local id = tonumber(session.pathComponents[2]) or nil
  local fields = SplitString(session.queryComponents.filters, ",")
  local limit = nil ---@type number?
  local isPlayerControlled = nil ---@type boolean?

  if session.queryComponents.limit then
    limit = tonumber(session.queryComponents.limit)
  end

  if session.queryComponents.isPlayerControlled then
    isPlayerControlled = true
  end

  local getTime, data = timer.benchmark(GetVehicles, id, fields, limit, isPlayerControlled)
  LogOutput("DEBUG", "GetVehicles time: %fs", getTime)

  if id and #data == 0 then
    return { message = string.format("Vehicle with ID %s not found", id) }, nil, 404
  end

  return { data = data }, nil, 200
end

local function HandleGetVehiclesByTag(session)
  local tags = SplitString(session.queryComponents.tags, ",")
  return { data = GetVehiclesByTag(tags) }, nil, 200
end

---Handle vehicle despawn request
---@type RequestPathHandler
local function HandleDespawnVehicle(session)
  local id = tonumber(session.pathComponents[2])
  local content = json.parse(session.content)
  local playerGuid = nil

  if content then
    playerGuid = content.PlayerGuid
  end

  if not id then
    return { message = "Invalid vehicle ID" }, nil, 400
  end

  if DespawnVehicleById(id, playerGuid) then
    return nil, nil, 204
  else
    return { message = "Failed to despawn vehicle" }, nil, 400
  end
end

---Handle vehicle dealer spawn point
---@type RequestPathHandler
local function HandleCreateVehicleDealerSpawnPoint(session)
  local data = json.parse(session.content)
  if data then
    local status, tag = SpawnVehicleDealer(
      {
        X = data.Location.X,
        Y = data.Location.Y,
        Z = data.Location.Z
      },
      {
        Pitch = data.Rotation and data.Rotation.Pitch or 0,
        Roll = data.Rotation and data.Rotation.Roll or 0,
        Yaw = data.Rotation and data.Rotation.Yaw or 0
      },
      data.VehicleClass,
      data.VehicleParam
    )
    if status then
      return { data = { tag = tag } }, nil, 201
    end
  end
  return nil, nil, 400
end

---Handle the get garages request
---@type RequestPathHandler
local function HandleGetGarages(session)
  return { data = GetGarages() }, nil, 200
end

---Handle garage spawn request
---@type RequestPathHandler
local function HandleSpawnGarage(session)
  local data = json.parse(session.content)
  if data and data.Location then
    local status, tag = SpawnGarage(
      {
        X = data.Location.X,
        Y = data.Location.Y,
        Z = data.Location.Z
      },
      {
        Pitch = data.Rotation and data.Rotation.Pitch or 0,
        Roll = data.Rotation and data.Rotation.Roll or 0,
        Yaw = data.Rotation and data.Rotation.Yaw or 0
      }
    )
    if status then
      return { data = { tag = tag } }, nil, 201
    end
  end
  return nil, nil, 400
end

---Handle request to change a vehicle parameter
---@type RequestPathHandler
local function HandleSetVehicleParameter(session)
  local id = tonumber(session.pathComponents[2])
  local data = json.parse(session.content)

  if data and data.Field and data.Value then
    local vehicle = CreateInvalidObject() ---@cast vehicle AMTVehicle
    if id and id > 0 then -- Prevent modifying the AI/loaner vehicles
      local gameState = GetMotorTownGameState()
      if gameState:IsValid() then
        for i = 1, #gameState.Vehicles do
          local _vehicle = gameState.Vehicles[i]
          if _vehicle:IsValid() and _vehicle.Net_VehicleId == id then
            vehicle = _vehicle
            break;
          end
        end
      end
    elseif data.PlayerId then
      local PC = GetPlayerControllerFromUniqueId(data.PlayerId)
      if PC:IsValid() then
        local pawn = PC:K2_GetPawn()
        local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")
        ---@cast vehicleClass UClass

        if pawn:IsValid() and pawn:IsA(vehicleClass) then
          vehicle = pawn
        end
      end
    end

    if vehicle:IsValid() and IsUObjectSafe(vehicle) then
      local fields = SplitString(data.Field, ".") or {}
      RecursiveSetValue(vehicle, fields, data.Value)
      return { Status = "ok" }, nil, 200
    end
    return { error = "Unable to find specified vehicle" }, nil, 404
  end
  return { error = "Invalid payload provided" }, nil, 400
end

local function HandleDetachPlayerVehicle(session)
  local playerId = session.pathComponents[2]
  local content = json.parse(session.content)
  if not content then
    return { error = "Invalid JSON body" }, nil, 400
  end

  local PC = GetPlayerControllerFromGuid(playerId)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  -- SAFETY: Net_SpawnedVehicles and Net_Hooks are replicated TArrays.
  -- All traversal + ServerDetachTrailer must run on the game thread.
  local ok = true
  if not PC:IsValid() then return end
  PC.Net_SpawnedVehicles:ForEach(function(index, element)
    local vehicle = element:get()
    if vehicle:IsValid() and IsUObjectSafe(vehicle) then
      if vehicle.Net_Hooks:IsValid() and IsUObjectSafe(vehicle.Net_Hooks) then
        vehicle.Net_Hooks:ForEach(function(i, val)
          local hook = val:get()
          if hook:IsValid() and IsUObjectSafe(hook) and hook.Trailer:IsValid() and IsUObjectSafe(hook.Trailer) and hook.Trailer.Net_VehicleId == content.vehicleId then
            if hook.Tractor:IsValid() and IsUObjectSafe(hook.Tractor) then
              PC:ServerDetachTrailer(hook.Tractor, hook.Trailer)
              if content.message ~= nil then
                PC:ClientShowSystemMessage(FText(content.message))
              end
            end
          end
        end)
      end
    end
  end)
  if not ok then return { error = "Game thread timeout" }, nil, 503 end
end

local function HandleGetPlayerVehicleDecal(session)
  local playerId = session.pathComponents[2]

  local result = nil
  local errMsg = nil
  local errCode = 400
  local ok = true
  local PC = GetPlayerControllerFromUniqueId(playerId)
  if not PC:IsValid() then
    errMsg = "Invalid player controller"
  else
    local vehicle = GetPlayerVehicle(PC)
    if vehicle == nil then
      errMsg = "Player is not in a vehicle"
    elseif not vehicle:IsValid() then
      errMsg = "Invalid vehicle"
    else
      result = {
        decal = VehicleDecalToTable(vehicle.Net_Decal),
        garageMode = vehicle:IsGarageMode(),
        customization = VehicleCustomizationToTable(vehicle.Customization),
      }
    end
  end

  if not ok then return { error = "Game thread timeout" }, nil, 503 end
  if errMsg then return { error = errMsg }, nil, errCode end
  return (result), nil, 200
end


---True when a UObject is safe to read: valid, not mid-destruction, not pending
---kill. `IsActorBeingDestroyed` only exists on AActor, so it is probed in its
---own pcall — calling it on a non-actor (a `FindAllOf` on a wrong class name
---can return anything) must not raise and must not mark a good object bad.
---@param obj UObject
---@return boolean
local function IsUsableUObject(obj)
  if not obj:IsValid() or not IsUObjectSafe(obj) then
    return false
  end
  local probed, destroying = pcall(function() return obj:IsActorBeingDestroyed() end)
  if probed and destroying then
    return false
  end
  return true
end

---Collect world vehicles of a class WITHOUT a GUObjectArray scan.
---`AMotorTownGameState.Vehicles` is the runtime registry the game maintains
---(it is what `GetVehicles` serializes), so filtering it costs ~15 µs per
---vehicle instead of the ~100–325 ms of `FindAllOf(className)`.
---@param className string
---@return AMTVehicle[] vehicles
---@return number matched
local function CollectWorldVehiclesByClass(className)
  local found = {} ---@type AMTVehicle[]

  local gameState = GetMotorTownGameState()
  if not gameState:IsValid() then
    return found, 0
  end

  local vehicles = gameState.Vehicles
  if not vehicles:IsValid() then
    return found, 0
  end

  for i = 1, #vehicles, 1 do
    local vehicle = vehicles[i]
    if IsUsableUObject(vehicle) then
      local vehicleClass = vehicle:GetClass()
      if vehicleClass:IsValid() and vehicleClass:GetFName():ToString() == className then
        found[#found + 1] = vehicle
      end
    end
  end

  return found, #found
end

local function HandleSetWorldVehicleDecal(session)
  local className = session.pathComponents[2]
  if className == nil or className == "" then
    return { error = "Vehicle class name is required" }, nil, 400
  end

  local content = json.parse(session.content)
  if not content then
    return { error = "Invalid JSON body" }, nil, 400
  end
  if content.decal == nil and content.customization == nil and content.parts == nil then
    return { error = "Nothing to apply: send decal, customization or parts" }, nil, 400
  end

  local startedAt = os.clock()

  local vehicles, matched = CollectWorldVehiclesByClass(className)
  if matched == 0 then
    -- Class not in the runtime registry yet (pre-spawn, or not a vehicle
    -- class): one scan keeps the old behaviour reachable, but the normal
    -- path never pays for it.
    vehicles = FindAllOf(className) or {}
    matched = #vehicles
  end

  -- Payload is converted ONCE. It used to be re-converted per vehicle.
  local decal = content.decal and TableToVehicleDecal(content.decal) or nil
  local customization = content.customization
  local bodyColors = customization and customization.BodyColors or nil

  local applied = 0
  local partsFailures = 0
  for _, vehicle in ipairs(vehicles) do
    ---@cast vehicle AMTVehicle
    if IsUsableUObject(vehicle) and not vehicle.bForSale then
      if decal and vehicle.Net_Decal:IsValid() then
        vehicle.Net_Decal.DecalLayers:Empty()
        for index, value in ipairs(decal.DecalLayers) do
          vehicle.Net_Decal.DecalLayers[index] = value
        end
        vehicle:ServerSetDecal({ DecalLayers = vehicle.Net_Decal.DecalLayers })
      end

      if customization and vehicle.Customization:IsValid() then
        vehicle.Customization.BodyMaterialIndex = customization.BodyMaterialIndex
        if bodyColors and vehicle.Customization.BodyColors:IsValid() then
          vehicle.Customization.BodyColors:Empty()
          for index, bodyColor in ipairs(bodyColors) do
            vehicle.Customization.BodyColors[index].MaterialSlotName = FName(bodyColor.MaterialSlotName)
            vehicle.Customization.BodyColors[index].Color = bodyColor.Color
          end
        end
      end

      if content.parts ~= nil then
        local partsOk, partsError = pcall(ApplyPartsToVehicle, vehicle, content.parts)
        if not partsOk then
          partsFailures = partsFailures + 1
          LogOutput("WARN", "World decal: parts failed for %s: %s",
            tostring(vehicle:GetFullName()), tostring(partsError))
        end
      end

      applied = applied + 1
    end
  end

  LogOutput("INFO", "World decal %s: matched=%d applied=%d failed=%d (%.1f ms)",
    tostring(className), matched, applied, partsFailures, (os.clock() - startedAt) * 1000)

  if partsFailures > 0 then
    -- Keep the failure visible to the caller: the backend retries a non-2xx.
    return {
      error = string.format("Parts failed on %d of %d vehicles", partsFailures, applied),
      matched = matched,
      applied = applied,
    }, nil, 500
  end

  return { Status = "ok", matched = matched, applied = applied }, nil, 200
end

local function HandleSetPlayerVehicleDecal(session)
  local playerId = session.pathComponents[2]
  local content = json.parse(session.content)
  if not content then
    return { error = "Invalid JSON body" }, nil, 400
  end

  local PC = GetPlayerControllerFromUniqueId(playerId)
  if PC:IsValid() then
    local vehicle = GetPlayerVehicle(PC)
    if vehicle == nil then
      return { error = "Player is not in a vehicle" }, nil, 400
    end
    if vehicle:IsValid() then
      ---@diagnostic disable-next-line: need-check-nil
      local decal = TableToVehicleDecal(content.decal)
      vehicle.Net_Decal.DecalLayers:Empty()
      for index, value in ipairs(decal.DecalLayers) do
        vehicle.Net_Decal.DecalLayers[index] = value
      end
      vehicle:ServerSetDecal({ DecalLayers = vehicle.Net_Decal.DecalLayers })
      PC:ServerSetVehicleCustomization(vehicle, TableToVehicleCustomization(content.customization, vehicle.Customization))

      return { Status = "ok" }, nil, 200
    end
    return { error = "Invalid vehicle" }, nil, 400
  end

  return { error = "Invalid player controller" }, nil, 400
end

local function PlayerVehicleToTable(vehicle, complete)
  if not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return {}
  end
  local vehicleInfo = {}
  vehicleInfo["vehicleId"] = vehicle.Net_VehicleId
  if vehicle.NetLC_ColdState:IsValid() then
    vehicleInfo["bIsAIDriving"] = vehicle.NetLC_ColdState.bIsAIDriving
  end
  LogOutput("INFO", "Getting company guid and name")
  if vehicle.Net_CompanyGuid:IsValid() then
    vehicleInfo["companyGuid"] = GuidToString(vehicle.Net_CompanyGuid)
  end
  vehicleInfo["companyName"] = vehicle.Net_CompanyName:ToString()
  vehicleInfo["position"] = vehicle:K2_GetActorLocation()
  vehicleInfo["rotation"] = vehicle:K2_GetActorRotation()
  vehicleInfo["fullName"] = vehicle:GetFullName()
  LogOutput("INFO", "Getting class name")
  local vehicleClass = vehicle:GetClass()
  if vehicleClass:IsValid() then
    vehicleInfo["classFullName"] = vehicleClass:GetFullName()
  end
  if complete then
    if vehicle.Net_VehicleOwnerSetting:IsValid() then
      vehicleInfo["Net_VehicleOwnerSetting"] = VehicleOwnerSettingToTable(vehicle.Net_VehicleOwnerSetting)
    end
    LogOutput("INFO", "Getting decal")
    if vehicle.Net_Decal:IsValid() then
      vehicleInfo["decal"] = VehicleDecalToTable(vehicle.Net_Decal)
    end
    LogOutput("INFO", "Getting customization")
    if vehicle.Customization:IsValid() then
      vehicleInfo["customization"] = VehicleCustomizationToTable(vehicle.Customization)
    end
    LogOutput("INFO", "Getting customization")
    if vehicle.Net_Parts:IsValid() then
      vehicleInfo["parts"] = {}
      vehicle.Net_Parts:ForEach(function(index, element)
        local part = element:get()
        if IsUObjectSafe(part) then
          table.insert(vehicleInfo["parts"], VehiclePartToTable(part))
        end
      end)
    end
    LogOutput("INFO", "Finished")
  end
  return vehicleInfo
end

local function HandleGetPlayerVehicles(session)
  local playerId = session.pathComponents[2]
  local complete = session.queryComponents.complete ~= nil

  local PC = GetPlayerControllerFromUniqueId(playerId)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  if not PC.Net_SpawnedVehicles:IsValid() then
    return { error = "Invalid player vehicles" }, nil, 400
  end

  local lastPlayerVehicleId = nil
  local activeVehicles = {}

  LogOutput("INFO", "Recursively getting trailers")
  if PC.LastVehicle ~= nil and PC.LastVehicle:IsValid() and IsUObjectSafe(PC.LastVehicle) and not PC.LastVehicle:IsActorBeingDestroyed() then
    lastPlayerVehicleId = PC.LastVehicle.Net_VehicleId

    local curr = PC.LastVehicle ---@type AMTVehicle?

    while curr ~= nil and curr:IsValid() and IsUObjectSafe(curr) and not curr:IsActorBeingDestroyed() and curr.Net_Hooks:IsValid() and IsUObjectSafe(curr.Net_Hooks) do
      local v = curr
      table.insert(activeVehicles, v)
      curr = nil
      v.Net_Hooks:ForEach(function(i, val)
        local hook = val:get()
        if hook:IsValid() and IsUObjectSafe(hook) and hook.Trailer:IsValid() and IsUObjectSafe(hook.Trailer) and not hook.Trailer:IsActorBeingDestroyed() and hook.Trailer.Net_VehicleId ~= v.Net_VehicleId then
          curr = hook.Trailer
        end
      end)
    end
  end

  LogOutput("INFO", "Adding active vehicles")
  local vehicles = {}
  for index, vehicle in ipairs(activeVehicles) do
    if vehicle:IsValid() and IsUObjectSafe(vehicle) and not vehicle:IsActorBeingDestroyed() then
      local vehicleInfo = PlayerVehicleToTable(vehicle, complete)
      if vehicleInfo.vehicleId then
        vehicleInfo["isLastVehicle"] = true
        vehicleInfo["index"] = index - 1
        vehicles[tostring(vehicle.Net_VehicleId)] = vehicleInfo
      end
    end
  end

  if session.queryComponents.active == nil then
    LogOutput("INFO", "Adding spawned vehicles")
    PC.Net_SpawnedVehicles:ForEach(function(index, element)
      local vehicle = element:get()
      if vehicle:IsValid() and IsUObjectSafe(vehicle) and not vehicle:IsActorBeingDestroyed() and vehicles[tostring(vehicle.Net_VehicleId)] == nil then
        local vehicleInfo = PlayerVehicleToTable(vehicle, complete)
        if vehicleInfo.vehicleId then
          vehicleInfo["isLastVehicle"] = false
          vehicleInfo["index"] = 0
          vehicles[tostring(vehicle.Net_VehicleId)] = vehicleInfo
        end
      end
    end)
  end
  return { vehicles = vehicles }, nil, 200
end

---@type RequestPathHandler
local function HandleGetPlayerVehicleCounts(session)
  local playerId = session.pathComponents[2]
  local PC = GetPlayerControllerFromUniqueId(playerId)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local spawnedCount = 0
  if PC.Net_SpawnedVehicles:IsValid() then
    spawnedCount = #PC.Net_SpawnedVehicles
  end

  local trailerCount = 0
  if PC.LastVehicle ~= nil and PC.LastVehicle:IsValid() and IsUObjectSafe(PC.LastVehicle) and not PC.LastVehicle:IsActorBeingDestroyed() then
    local curr = PC.LastVehicle
    while curr ~= nil and curr:IsValid() and IsUObjectSafe(curr) and not curr:IsActorBeingDestroyed() and curr.Net_Hooks:IsValid() and IsUObjectSafe(curr.Net_Hooks) do
      local nextTrailer = nil
      curr.Net_Hooks:ForEach(function(i, val)
        local hook = val:get()
        if hook:IsValid() and IsUObjectSafe(hook) and hook.Trailer:IsValid() and IsUObjectSafe(hook.Trailer)
           and not hook.Trailer:IsActorBeingDestroyed() and hook.Trailer.Net_VehicleId ~= curr.Net_VehicleId then
          nextTrailer = hook.Trailer
        end
      end)
      if nextTrailer then
        trailerCount = trailerCount + 1
      end
      curr = nextTrailer
    end
  end

  return {
    spawnedVehicleCount = spawnedCount,
    trailerCount = trailerCount,
  }, nil, 200
end

---Convert AMTVehicle to a minimal JSON table (lightweight, no nested parts/decals)
---@param vehicle AMTVehicle
---@return table
local function LastVehicleMinimalToTable(vehicle)
  return {
    vehicleId = vehicle.Net_VehicleId,
    fullName = vehicle:GetFullName(),
    classFullName = vehicle:GetClass():GetFullName(),
    position = VectorToTable(vehicle:K2_GetActorLocation()),
    rotation = RotatorToTable(vehicle:K2_GetActorRotation()),
    companyGuid = vehicle.Net_CompanyGuid:IsValid() and GuidToString(vehicle.Net_CompanyGuid) or json.null,
    companyName = vehicle.Net_CompanyName:ToString(),
    bIsAIDriving = vehicle.NetLC_ColdState:IsValid() and vehicle.NetLC_ColdState.bIsAIDriving or false,
    Net_VehicleOwnerSetting = vehicle.Net_VehicleOwnerSetting:IsValid() and VehicleOwnerSettingToTable(vehicle.Net_VehicleOwnerSetting) or json.null,
  }
end

---Get the player's last vehicle with minimal fields (lightweight)
---@type RequestPathHandler
local function HandleGetPlayerLastVehicle(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local vehicle = GetPlayerVehicle(PC)
  if vehicle == nil or not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return { error = "Player has no last vehicle" }, nil, 404
  end

  local data = LastVehicleMinimalToTable(vehicle)

  -- Trailer chain with the same minimal schema
  data.trailers = {}
  local curr = vehicle
  while curr do
    local nextTrailer = nil
    if curr.Net_Hooks:IsValid() and IsUObjectSafe(curr.Net_Hooks) then
      curr.Net_Hooks:ForEach(function(i, val)
        local hook = val:get()
        if hook:IsValid() and IsUObjectSafe(hook) and hook.Trailer:IsValid() and IsUObjectSafe(hook.Trailer)
           and not hook.Trailer:IsActorBeingDestroyed() and hook.Trailer.Net_VehicleId ~= curr.Net_VehicleId then
          table.insert(data.trailers, LastVehicleMinimalToTable(hook.Trailer))
          nextTrailer = hook.Trailer
        end
      end)
    end
    curr = nextTrailer
  end

  return { vehicle = data }, nil, 200
end

---Get decals and customization for the player's last vehicle
---@type RequestPathHandler
local function HandleGetPlayerLastVehicleDecals(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local vehicle = GetPlayerVehicle(PC)
  if vehicle == nil or not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return { error = "Player has no last vehicle" }, nil, 404
  end

  return {
    vehicleId = vehicle.Net_VehicleId,
    decal = vehicle.Net_Decal:IsValid() and VehicleDecalToTable(vehicle.Net_Decal) or json.null,
    customization = vehicle.Customization:IsValid() and VehicleCustomizationToTable(vehicle.Customization) or json.null,
  }, nil, 200
end

---Convert FMTVehiclePart to a minimal table (slot + name only, no array values)
---@param part FMTVehiclePart
---@return table
local function VehiclePartMinimalToTable(part)
  if not part:IsValid() or (IsUObjectSafe and not IsUObjectSafe(part)) then
    return {}
  end
  return {
    ID = part.ID,
    Key = part.Key:ToString(),
    Slot = part.Slot,
    Damage = part.Damage,
  }
end

---Get parts for the player's last vehicle (isolated because it's heavy)
---Default: minimal (ID, Key, Slot, Damage). Use ?complete=1 for full values.
---@type RequestPathHandler
local function HandleGetPlayerLastVehicleParts(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local vehicle = GetPlayerVehicle(PC)
  if vehicle == nil or not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return { error = "Player has no last vehicle" }, nil, 404
  end

  local complete = session.queryComponents.complete ~= nil
  local parts = {}
  local count = 0
  if vehicle.Net_Parts:IsValid() then
    vehicle.Net_Parts:ForEach(function(index, element)
      local part = element:get()
      if IsUObjectSafe(part) then
        count = count + 1
        if complete then
          parts[count] = VehiclePartToTable(part)
        else
          parts[count] = VehiclePartMinimalToTable(part)
        end
      end
    end)
  end

  return { vehicleId = vehicle.Net_VehicleId, parts = parts, complete = complete }, nil, 200
end

local function HandlePlayerExitVehicle(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end
  PC:ServerExitVehicle()
  return nil, nil, 200
end

---Handle request to teleport player into their last used vehicle
---@type RequestPathHandler
local function HandlePlayerEnterLastVehicle(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if PC == nil or not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  if PC.LastVehicle == nil or not PC.LastVehicle:IsValid() then
    return { error = "no_last_vehicle" }, nil, 400
  end

  local vehicle = PC.LastVehicle
  local loc = vehicle:K2_GetActorLocation()

  local pawn = PC:K2_GetPawn()
  if pawn:IsValid() then
    local charClass = StaticFindObject("/Script/MotorTown.MTCharacter")
    ---@cast charClass UClass
    if pawn:IsA(charClass) then
      PC:ServerTeleportCharacter(loc, false, false)
    end
  end
  -- 1 is Driver seat, -1 means default index
  PC:ServerEnterVehicle(vehicle, 1, -1, false)

  return { status = "success" }, nil, 200
end

---Convert table to FMTVehicleOwnerSetting
---@param t table
---@return table
local function TableToVehicleOwnerSetting(t)
  if not t then return nil end
  local data = {
    bLocked = t.bLocked or false,
    DriveAllowedPlayers = t.DriveAllowedPlayers or 0,
    VehicleOwnerProfitShare = t.VehicleOwnerProfitShare or 0.0,
  }
  if t.LevelRequirementsToDrive then
    data.LevelRequirementsToDrive = t.LevelRequirementsToDrive
  end
  return data
end

---Convert table to FMTNetWheelHotState
---@param t table
---@return table
local function TableToNetWheelHotState(t)
  if not t then return nil end
  return {
    BrakeTemperature = t.BrakeTemperature or 0,
    BrakeCoreTemperature = t.BrakeCoreTemperature or 0,
    TireCoreTemperature = t.TireCoreTemperature or 0,
    TireBrushTemperature = t.TireBrushTemperature or 0,
  }
end

---Convert table to FMTVehicleState
---@param t table
---@return table
local function TableToVehicleState(t)
  if not t then return nil end
  local data = {
    Fuel = t.Fuel or 1.0,
    Condition = t.Condition or 1.0,
    OdoMeterKm = t.OdoMeterKm or 0.0,
  }
  if t.Wheels then
    data.Wheels = {}
    for i, wheel in ipairs(t.Wheels) do
      data.Wheels[i] = TableToNetWheelHotState(wheel)
    end
  end
  if t.LiftAxleProgresses then
    data.LiftAxleProgresses = t.LiftAxleProgresses
  end
  return data
end

---Convert table to FMTVehicleColdState
---@param t table
---@return table
local function TableToVehicleColdState(t)
  if not t then return nil end
  local data = {
    DriveMode = t.DriveMode or 0,
    TurnSignal = t.TurnSignal or 0,
    HeadLightMode = t.HeadLightMode or 0,
    SirenIndex = t.SirenIndex or 0,
    bIsAIDriving = t.bIsAIDriving or false,
    bStoppedInParkingSpace = t.bStoppedInParkingSpace or false,
    bHorn = t.bHorn or false,
    bAcceptTaxiPassenger = t.bAcceptTaxiPassenger or false,
    DiffLockIndex = t.DiffLockIndex or 0,
  }
  if t.ToggleFunctions then
    data.ToggleFunctions = t.ToggleFunctions
  end
  if t.RemovedWheels then
    data.RemovedWheels = t.RemovedWheels
  end
  if t.LiftedAxleIndices then
    data.LiftedAxleIndices = t.LiftedAxleIndices
  end
  if t.LastLocationsInRoad then
    data.LastLocationsInRoad = {}
    for i, loc in ipairs(t.LastLocationsInRoad) do
      data.LastLocationsInRoad[i] = {
        Location = loc.Location,
        Rotation = loc.Rotation,
      }
    end
  end
  return data
end

---Convert table to FMTVehicleSetting
---@param t table
---@return table
local function TableToVehicleSetting(t)
  if not t then return nil end
  return {
    SettingType = t.SettingType or 0,
    Value = t.Value or { ValueType = 0, FloatValue = 0, Int64Value = 0, BoolValue = false, StringValue = "", EnumValue = 0 },
  }
end

---Apply parts to an existing vehicle's Net_Parts TArray and call ServerSetParts.
---Uses a two-pass approach: scalar fields via proxy assignment, then nested TArray
---fields (FloatValues, StringValues, etc.) via ForEach with element:get() proxies.
---Plain Lua table assignment for nested arrays inside structs crashes the engine.
---@param vehicle AMTVehicle
---@param parts table[] Part tables (from VehiclePartToTable or JSON)
---@return boolean
function ApplyPartsToVehicle(vehicle, parts)
  if not vehicle:IsValid() or not vehicle.Net_Parts:IsValid() then
    LogOutput("ERROR", "ApplyPartsToVehicle: vehicle or Net_Parts invalid")
    return false
  end

  local t0 = os.clock()

  -- Pass 1: set scalar fields (Key/FName, Slot, Damage, ItemInventory) via proxy assignment
  vehicle.Net_Parts:Empty()
  for i, part in ipairs(parts) do
    vehicle.Net_Parts[i] = TableToVehiclePart(part)
  end
  local t1 = os.clock()

  -- Pass 2: populate nested TArray fields through ForEach (gives mutable struct refs).
  -- Proxy assignment only copies scalar fields — nested TArrays need their own proxies.
  local partIndex = 0
  vehicle.Net_Parts:ForEach(function(index, element)
    partIndex = partIndex + 1
    local part = parts[partIndex]
    if not part then return end

    local partStruct = element:get()
    if part.FloatValues and #part.FloatValues > 0 and partStruct.FloatValues:IsValid() then
      partStruct.FloatValues:Empty()
      for j, val in ipairs(part.FloatValues) do
        partStruct.FloatValues[j] = val
      end
    end
    if part.Int64Values and #part.Int64Values > 0 and partStruct.Int64Values:IsValid() then
      partStruct.Int64Values:Empty()
      for j, val in ipairs(part.Int64Values) do
        partStruct.Int64Values[j] = val
      end
    end
    if part.StringValues and #part.StringValues > 0 and partStruct.StringValues:IsValid() then
      partStruct.StringValues:Empty()
      for j, str in ipairs(part.StringValues) do
        partStruct.StringValues[j] = str
      end
    end
    if part.VectorValues and #part.VectorValues > 0 and partStruct.VectorValues:IsValid() then
      partStruct.VectorValues:Empty()
      for j, vec in ipairs(part.VectorValues) do
        partStruct.VectorValues[j] = vec
      end
    end
  end)
  local t2 = os.clock()

  vehicle:ServerSetParts(vehicle.Net_Parts)
  local t3 = os.clock()

  local pass1_ms = (t1 - t0) * 1000
  local pass2_ms = (t2 - t1) * 1000
  local setparts_ms = (t3 - t2) * 1000
  local total_ms = (t3 - t0) * 1000
  LogOutput("INFO", "ApplyPartsToVehicle: %d parts to %s | pass1=%.1fms pass2=%.1fms setparts=%.1fms total=%.1fms",
    #parts, vehicle:GetFullName(), pass1_ms, pass2_ms, setparts_ms, total_ms)
  return true
end

-- In-memory store for captured vehicle config (module-level, persists across requests until mod reload)
local CapturedVehicleConfig = nil

---Capture a vehicle's full config (parts, customization, decal) into a serializable table.
---@param vehicle AMTVehicle
---@return table?
local function CaptureVehicleConfig(vehicle)
  if not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return nil
  end

  local config = {}

  config.vehicleId = vehicle.Net_VehicleId
  config.fullName = vehicle:GetFullName()

  local class = vehicle:GetClass()
  if class:IsValid() then
    local fullName = class:GetFullName()
    config.assetPath = fullName:gsub("^BlueprintGeneratedClass ", ""):gsub("^Class ", "")
  end

  config.parts = {}
  if vehicle.Net_Parts:IsValid() then
    vehicle.Net_Parts:ForEach(function(index, element)
      local part = element:get()
      if IsUObjectSafe(part) then
        table.insert(config.parts, VehiclePartToTable(part))
      end
    end)
  end

  if vehicle.Customization:IsValid() then
    config.customization = VehicleCustomizationToTable(vehicle.Customization)
  end

  if vehicle.Net_Decal:IsValid() then
    config.decal = VehicleDecalToTable(vehicle.Net_Decal)
  end

  return config
end

---Handle POST /player_vehicles/{playerId}/capture_vehicle
---@type RequestPathHandler
local function HandleCaptureVehicle(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local vehicle = GetPlayerVehicle(PC)
  if vehicle == nil or not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return { error = "Player has no vehicle" }, nil, 404
  end

  local config = CaptureVehicleConfig(vehicle)
  if not config then
    return { error = "Failed to capture vehicle config" }, nil, 500
  end

  CapturedVehicleConfig = config
  LogOutput("INFO", "Captured vehicle config: id=%d, parts=%d, assetPath=%s",
    config.vehicleId, #config.parts, tostring(config.assetPath))

  return { captured = config }, nil, 200
end

---Handle POST /player_vehicles/{playerId}/apply_captured_vehicle
---Applies parts (minimal: Key/Slot/Damage), customization, and decal from the captured config.
---@type RequestPathHandler
local function HandleApplyCapturedVehicle(session)
  if not CapturedVehicleConfig then
    return { error = "No vehicle config captured yet. POST /player_vehicles/{id}/capture_vehicle first." }, nil, 400
  end

  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local vehicle = GetPlayerVehicle(PC)
  if vehicle == nil or not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
    return { error = "Player has no vehicle" }, nil, 404
  end

  -- Deep-copy to avoid TableToVehiclePart mutating the in-memory config
  local config = json.parse(json.stringify(CapturedVehicleConfig))
  local applied = {}

  if config.parts and #config.parts > 0 then
    local ok = ApplyPartsToVehicle(vehicle, config.parts)
    if ok then
      applied.parts = #config.parts
    end
  end

  if config.customization and vehicle.Customization:IsValid() then
    vehicle.Customization.BodyMaterialIndex = config.customization.BodyMaterialIndex
    if vehicle.Customization.BodyColors:IsValid() and config.customization.BodyColors then
      vehicle.Customization.BodyColors:Empty()
      for i, bc in ipairs(config.customization.BodyColors) do
        vehicle.Customization.BodyColors[i] = {
          MaterialSlotName = FName(bc.MaterialSlotName),
          Color = bc.Color,
        }
      end
    end
    PC:ServerSetVehicleCustomization(vehicle, {
      BodyMaterialIndex = config.customization.BodyMaterialIndex,
      BodyColors = vehicle.Customization.BodyColors,
    })
    applied.customization = true
  end

  if config.decal and vehicle.Net_Decal:IsValid() and vehicle.Net_Decal.DecalLayers:IsValid() then
    local decal = TableToVehicleDecal(config.decal)
    vehicle.Net_Decal.DecalLayers:Empty()
    for i, layer in ipairs(decal.DecalLayers) do
      vehicle.Net_Decal.DecalLayers[i] = layer
    end
    vehicle:ServerSetDecal({ DecalLayers = vehicle.Net_Decal.DecalLayers })
    applied.decal = true
  end

  -- Schedule verification
  local expectedParts = config.parts or {}
  ExecuteInGameThreadWithDelay(2000, function()
    pcall(function()
      if not vehicle:IsValid() or not IsUObjectSafe(vehicle) then return end
      local netPartsCount = vehicle.Net_Parts:IsValid() and vehicle.Net_Parts:Num() or 0
      LogOutput("INFO", "VerifyParts: vehicle=%d netParts=%d expected=%d",
        vehicle.Net_VehicleId, netPartsCount, #expectedParts)
      if netPartsCount < #expectedParts then
        LogOutput("WARN", "VerifyParts: mismatch, re-applying %d parts", #expectedParts)
        ApplyPartsToVehicle(vehicle, expectedParts)
      end
    end)
  end)

  return {
    status = "applied",
    vehicleId = vehicle.Net_VehicleId,
    capturedFrom = config.vehicleId,
    applied = applied,
  }, nil, 200
end

---Find the first valid AMTVehicle with the given tag.
---@param tag string
---@return AMTVehicle|nil
local function FindVehicleByTag(tag)
  local actors = {}
  UEHelpers.GetGameplayStatics():GetAllActorsWithTag(
    GetCachedWorld(),
    FName(tag),
    actors
  )
  local vehicleClass = StaticFindObject("/Script/MotorTown.MTVehicle")
  for i, actorContainer in ipairs(actors) do
    local actor = actorContainer:get()
    if actor:IsValid() and IsUObjectSafe(actor) and not actor:IsActorBeingDestroyed() then
      if actor:IsA(vehicleClass) then
        return actor
      end
    end
  end
  return nil
end

---Verify that a spawned vehicle has the expected parts applied.
---If counts mismatch, re-apply parts and schedule another check.
---@param tag string
---@param expectedParts table[]
---@param attempt number
local function VerifyAndRetryVehicleParts(tag, expectedParts, attempt)
  local maxRetries = 3
  local vehicle = FindVehicleByTag(tag)
  if not vehicle or not vehicle:IsValid() or not IsUObjectSafe(vehicle) then
    LogOutput("WARN", "VerifyAndRetryVehicleParts: vehicle with tag '%s' not found or invalid (attempt %d)", tag, attempt)
    if attempt < maxRetries then
      ExecuteInGameThreadWithDelay(1000 * attempt, function()
        VerifyAndRetryVehicleParts(tag, expectedParts, attempt + 1)
      end)
    end
    return
  end

  if not vehicle.Net_Parts:IsValid() then
    LogOutput("WARN", "VerifyAndRetryVehicleParts: Net_Parts invalid for tag '%s' (attempt %d)", tag, attempt)
    if attempt < maxRetries then
      ExecuteInGameThreadWithDelay(1000 * attempt, function()
        VerifyAndRetryVehicleParts(tag, expectedParts, attempt + 1)
      end)
    end
    return
  end

  local netPartsCount = vehicle.Net_Parts:Num()

  LogOutput("INFO",
    "VerifyAndRetryVehicleParts: tag='%s' attempt=%d netParts=%d expected=%d",
    tag, attempt, netPartsCount, #expectedParts
  )

  local netPartsOk = netPartsCount >= #expectedParts

  if netPartsOk then
    LogOutput("INFO", "VerifyAndRetryVehicleParts: verified OK for tag='%s'", tag)
    return
  end

  if attempt < maxRetries then
    LogOutput("WARN",
      "VerifyAndRetryVehicleParts: mismatch for tag='%s', re-applying parts (retry %d/%d)",
      tag, attempt, maxRetries
    )
    ApplyPartsToVehicle(vehicle, expectedParts)
    ExecuteInGameThreadWithDelay(1000 * attempt, function()
      VerifyAndRetryVehicleParts(tag, expectedParts, attempt + 1)
    end)
  else
    LogOutput("ERROR",
      "VerifyAndRetryVehicleParts: permanent failure for tag='%s' netParts=%d expected=%d",
      tag, netPartsCount, #expectedParts
    )
  end
end

---Build FMTVehicleSpawnParams from JSON content for native spawn pipeline.
---Returns nil if required fields are missing.
---@param content table
---@return table|nil
local function BuildSpawnParams(content)
  if not content then return nil end

  -- VehicleKey is required for native spawn (e.g. "Pickup", "Sedan")
  if not content.VehicleKey then
    return nil
  end

  local params = {
    VehicleKey = FName(content.VehicleKey),
    AbsoluteLocation = content.Location or { X = 0, Y = 0, Z = 0 },
    Rotation = content.Rotation or { Pitch = 0, Yaw = 0, Roll = 0 },
    VehicleId = content.VehicleId or 0,
    bUseRandomCustomization = content.bUseRandomCustomization or false,
    bForSale = content.bForSale or false,
    bResetOnSpawn = content.bResetOnSpawn ~= false, -- default true
    bResetIfCollide = content.bResetIfCollide or false,
    bForceSimulate = content.bForceSimulate or false,
    bSpawnedFromSpawner = content.bSpawnedFromSpawner or false,
    WorldVehicleFlags = content.WorldVehicleFlags or 0,
  }

  -- OwnerCompanyGuid
  if content.companyGuid then
    params.OwnerCompanyGuid = StringToGuid(content.companyGuid)
  else
    params.OwnerCompanyGuid = { A = 0, B = 0, C = 0, D = 0 }
  end

  -- Parts
  if content.parts then
    params.Parts = {}
    for i, part in ipairs(content.parts) do
      params.Parts[i] = TableToVehiclePart(part)
    end
  end

  -- Customization
  if content.customization then
    params.Customization = {
      BodyMaterialIndex = content.customization.BodyMaterialIndex or 0,
      BodyColors = {},
    }
    if content.customization.BodyColors then
      for i, bc in ipairs(content.customization.BodyColors) do
        params.Customization.BodyColors[i] = {
          MaterialSlotName = FName(bc.MaterialSlotName),
          Color = bc.Color,
          Metallic = bc.Metallic or 0.5,
          Roughness = bc.Roughness or 0.5,
        }
      end
    end
  end

  -- Decal
  if content.decal then
    params.Decal = TableToVehicleDecal(content.decal)
  end

  -- OwnerSetting
  if content.ownerSetting then
    params.OwnerSetting = TableToVehicleOwnerSetting(content.ownerSetting)
  else
    params.OwnerSetting = {
      bLocked = false,
      DriveAllowedPlayers = 0,
      VehicleOwnerProfitShare = content.profitShare or 0.0,
    }
  end

  -- VehicleSettings
  if content.vehicleSettings then
    params.VehicleSettings = {}
    for i, setting in ipairs(content.vehicleSettings) do
      params.VehicleSettings[i] = TableToVehicleSetting(setting)
    end
  end

  -- VehicleState
  if content.vehicleState then
    params.VehicleState = TableToVehicleState(content.vehicleState)
  end

  -- VehicleColdState
  if content.vehicleColdState then
    params.VehicleColdState = TableToVehicleColdState(content.vehicleColdState)
  end

  -- ActorTags
  if content.tags then
    params.ActorTags = {}
    for i, tag in ipairs(content.tags) do
      params.ActorTags[i] = FName(tag)
    end
  end

  return params
end

local function HandleSpawnVehicle(session)
  local content = json.parse(session.content)

  if content ~= nil and type(content) == "table" then
    -- Native spawn path: uses PC:ServerSpawnVehicle with FMTVehicleSpawnParams
    if content.nativeSpawn and content.VehicleKey and content.driverGuid then
      local PC = GetPlayerControllerFromGuid(content.driverGuid)
      if not PC:IsValid() then
        return { error = "Invalid player controller" }, nil, 400
      end

      local pawn = PC:K2_GetPawn()
      if pawn:IsValid() then
        content.Rotation = RotatorToTable(pawn:K2_GetActorRotation())
        content.Location = VectorToTable(pawn:K2_GetActorLocation())
        content.Location.Z = content.Location.Z - 95
      end

      local spawnParams = BuildSpawnParams(content)
      if not spawnParams then
        return { error = "Failed to build spawn params" }, nil, 400
      end

      LogOutput("INFO", "Native spawning vehicle via ServerSpawnVehicle: %s", content.VehicleKey)
      PC:ServerSpawnVehicle(spawnParams)
      return { status = "spawn_requested" }, nil, 200
    end

    -- Legacy direct-spawn path (fallback)
    if content.AssetPath and content.Location then
      if content.driverGuid ~= nil then
        local PC = GetPlayerControllerFromGuid(content.driverGuid)
        if PC:IsValid() then
          local pawn = PC:K2_GetPawn()
          if pawn:IsValid() then
            content.Rotation = RotatorToTable(pawn:K2_GetActorRotation())
            content.Location = VectorToTable(pawn:K2_GetActorLocation())
            content.Location.Z = content.Location.Z - 95
          end
        end
      end
      local spawned, tag, vehicle = assetManager.SpawnActor(content.AssetPath, content.Location, content.Rotation, content.tag)
      ---@cast vehicle AMTVehicle
      LogOutput("INFO", "Spawned vehicle (legacy path)")

      if spawned then
        local function setOwnerSetting(PC)
          LogOutput("INFO", "Setting profit share")
          if not vehicle:IsValid() then
            return
          end
          ---@diagnostic disable-next-line: undefined-field
          if not vehicle.Net_VehicleOwnerSetting:IsValid() then
            return
          end
          local ownerSettings = {
            bLocked = false,
            DriveAllowedPlayers = 0,
            VehicleOwnerProfitShare = content.profitShare or 0.0,
            LevelRequirementsToDrive = vehicle.Net_VehicleOwnerSetting.LevelRequirementsToDrive,
          }
          vehicle.Net_VehicleOwnerSetting = ownerSettings
          -- Temporarily set the driver as the owner to set the owner setting
          -- There's a problem with setting profitShare with other methods
          vehicle.Net_OwnerPlayerState = PC.PlayerState
          PC:ServerSetOwnerVehicleSetting(vehicle, ownerSettings)
          ---@diagnostic disable-next-line: assign-type-mismatch
          vehicle.Net_OwnerPlayerState = CreateInvalidObject()

          if vehicle.Net_VehicleOwnerSetting.LevelRequirementsToDrive:IsValid() then
            vehicle.Net_VehicleOwnerSetting.LevelRequirementsToDrive:ForEach(function(index, el)
              el:set(1)
            end)
          end
          LogOutput("INFO", "Profit share set 2")
        end

        if content.tags ~= nil  and vehicle.Tags:IsValid() then
          LogOutput("INFO", "Setting tags")
          for i, tag in ipairs(content.tags) do
            vehicle.Tags[#vehicle.Tags+1] = FName(tag)
          end
        end

        if content.drivable ~= nil then
          vehicle.bDrivable = content.drivable
        end

        if content.customization then
          LogOutput("INFO", "Setting customization")
          vehicle.Customization.BodyMaterialIndex = content.customization.BodyMaterialIndex
          if vehicle.Customization.BodyColors:IsValid() then
            vehicle.Customization.BodyColors:Empty()
            for i, bc in ipairs(content.customization.BodyColors) do
              vehicle.Customization.BodyColors[i].MaterialSlotName = FName(bc.MaterialSlotName)
              vehicle.Customization.BodyColors[i].Color = bc.Color
            end
          end
        end

        if content.companyGuid and content.companyName then
          LogOutput("INFO", "Setting company")
          vehicle.Net_CompanyGuid = StringToGuid(content.companyGuid)
          vehicle.Net_OwnerCompanyGuid = StringToGuid(content.companyGuid)
          vehicle.Net_CompanyName = content.companyName
        elseif content.accountNickname then
          vehicle.Net_AccountNickname = content.accountNickname
        end

        if content.forSale ~= nil then
          vehicle.bForSale = content.forSale
        end

        if vehicle:IsValid() then
          if content.decal ~= nil then
            LogOutput("INFO", "Setting decals")
            ---@diagnostic disable-next-line: undefined-field
            if vehicle.Net_Decal:IsValid() and vehicle.Net_Decal.DecalLayers:IsValid() then
              local decal = TableToVehicleDecal(content.decal)
              vehicle.Net_Decal.DecalLayers:Empty()
              for index, value in ipairs(decal.DecalLayers) do
                vehicle.Net_Decal.DecalLayers[index] = value
              end
              vehicle:ServerSetDecal({ DecalLayers = vehicle.Net_Decal.DecalLayers })
            end
          end

          if content.parts ~= nil then
            LogOutput("INFO", "Legacy spawn: applying %d parts", #content.parts)
            ApplyPartsToVehicle(vehicle, content.parts)
          end

          if content.driverGuid ~= nil then
            LogOutput("INFO", "Setting driver")
            local PC = GetPlayerControllerFromGuid(content.driverGuid)
            if PC:IsValid() then
              if PC.PlayerState:IsValid() then
                setOwnerSetting(PC)
              end
              PC:ServerEnterVehicle(vehicle, 1, -1, false)
            end
          end
        end

        return { data = { tag }, actor = vehicle:GetFullName() }
      else
        error("Failed to spawn asset " .. content.AssetPath)
      end
    end
  end
  return nil, nil, 400
end

---Despawn player's last vehicle and attached trailers
---@param PC AMotorTownPlayerController
---@return number count The number of vehicles despawned
local function DespawnPlayerVehicle(PC)
  local count = 0
  if not PC:IsValid() or not IsUObjectSafe(PC) then
    return count
  end
  if PC.LastVehicle ~= nil and PC.LastVehicle:IsValid() and IsUObjectSafe(PC.LastVehicle) then
    local vehiclesToDespawn = {}
    local curr = PC.LastVehicle ---@type AMTVehicle?
    while curr ~= nil and curr:IsValid() and IsUObjectSafe(curr) and curr.Net_Hooks:IsValid() and IsUObjectSafe(curr.Net_Hooks) do
      local v = curr
      table.insert(vehiclesToDespawn, v)
      curr = nil
      v.Net_Hooks:ForEach(function(i, val)
        local hook = val:get()
        if hook:IsValid() and IsUObjectSafe(hook) and hook.Trailer:IsValid() and IsUObjectSafe(hook.Trailer) and hook.Trailer.Net_VehicleId ~= v.Net_VehicleId then
          curr = hook.Trailer
        end
      end)
    end

    for _, vehicle in ipairs(vehiclesToDespawn) do
      if vehicle:IsValid() and IsUObjectSafe(vehicle) then
        PC:ServerDespawnVehicle(vehicle, 0)
        count = count + 1
      end
    end
  end
  return count
end

---Despawn all vehicles from a player's Net_SpawnedVehicles with optional filtering.
---Filters are AND'd: a vehicle must pass all active filters to be despawned.
---@param PC AMotorTownPlayerController
---@param options? { companyFilter: "company"|"personal"|nil, aiFilter: boolean|nil }
---@return number count Vehicles despawned
local function DespawnSpawnedVehicles(PC, options)
  local count = 0
  if not PC:IsValid() or not IsUObjectSafe(PC) then return count end
  if not PC.Net_SpawnedVehicles:IsValid() then return count end

  local opts = options or {}
  local vehiclesToDespawn = {}

  PC.Net_SpawnedVehicles:ForEach(function(index, element)
    local vehicle = element:get()
    if not vehicle:IsValid() or not IsUObjectSafe(vehicle) or vehicle:IsActorBeingDestroyed() then
      return
    end

    if opts.companyFilter ~= nil then
      local isCompany = vehicle.Net_CompanyGuid:IsValid()
      if opts.companyFilter == "company" and not isCompany then return end
      if opts.companyFilter == "personal" and isCompany then return end
    end

    if opts.aiFilter ~= nil and vehicle.NetLC_ColdState:IsValid() then
      if vehicle.NetLC_ColdState.bIsAIDriving ~= opts.aiFilter then return end
    end

    table.insert(vehiclesToDespawn, vehicle)
  end)

  for _, vehicle in ipairs(vehiclesToDespawn) do
    if vehicle:IsValid() and IsUObjectSafe(vehicle) then
      PC:ServerDespawnVehicle(vehicle, 0)
      count = count + 1
    end
  end

  return count
end

---Handle POST /player_vehicles/{playerId}/despawn_spawned
---Body: { companyFilter?: "company"|"personal", aiFilter?: boolean }
---@type RequestPathHandler
local function HandleDespawnSpawnedVehicles(session)
  local playerId = session.pathComponents[2]
  local PC = GetPlayerControllerFromUniqueId(playerId)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local content = json.parse(session.content) or {}
  local options = {}
  if content.companyFilter then options.companyFilter = content.companyFilter end
  if content.aiFilter ~= nil then options.aiFilter = content.aiFilter end

  local count = DespawnSpawnedVehicles(PC, options)
  if count > 0 then
    return { despawned = count }, nil, 200
  else
    return { error = "No matching vehicles to despawn" }, nil, 404
  end
end

---Handle despawning a player's current vehicle (and trailers)
---@type RequestPathHandler
local function HandleDespawnPlayerVehicle(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end
  local count = 0
  count = DespawnPlayerVehicle(PC)
  if count > 0 then
    return { despawned = count }, nil, 200
  else
    return { error = "No vehicle to despawn" }, nil, 404
  end
end

---Handle POST /player_vehicles/{playerId}/despawn_spawned_vehicle
---Body: { vehicleId: number }
---Despawns a specific vehicle from a player's Net_SpawnedVehicles by VehicleId.
---@type RequestPathHandler
local function HandleDespawnSpawnedVehicleById(session)
  local playerId = session.pathComponents[2]
  local PC = GetPlayerControllerFromUniqueId(playerId)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local content = json.parse(session.content) or {}
  local vehicleId = content.vehicleId
  if not vehicleId then
    return { error = "Missing vehicleId" }, nil, 400
  end

  if not PC.Net_SpawnedVehicles:IsValid() then
    return { error = "No spawned vehicles" }, nil, 404
  end

  local target = nil
  PC.Net_SpawnedVehicles:ForEach(function(index, element)
    local vehicle = element:get()
    if vehicle:IsValid() and IsUObjectSafe(vehicle) and not vehicle:IsActorBeingDestroyed()
        and vehicle.Net_VehicleId == vehicleId then
      target = vehicle
    end
  end)

  if not target then
    return { error = "Vehicle not found in spawned vehicles" }, nil, 404
  end

  PC:ServerDespawnVehicle(target, 0)
  return { despawned = 1, vehicleId = vehicleId }, nil, 200
end

---Handle GET /vehicle_parts_by_tag/*
---@type RequestPathHandler
local function HandleGetVehiclePartsByTag(session)
  local tag = session.pathComponents[2]
  if not tag then
    return { error = "Missing tag" }, nil, 400
  end

  local vehicle = FindVehicleByTag(tag)
  if not vehicle or not vehicle:IsValid() or not IsUObjectSafe(vehicle) then
    return { error = "Vehicle not found" }, nil, 404
  end

  local netPartsCount = vehicle.Net_Parts:IsValid() and vehicle.Net_Parts:Num() or -1

  return {
    tag = tag,
    netPartsCount = netPartsCount,
  }, nil, 200
end

---Handle POST /vehicle_parts_by_tag/*
---Applies parts to an existing tagged vehicle.
---@type RequestPathHandler
local function HandleSetVehiclePartsByTag(session)
  local tag = session.pathComponents[2]
  local content = json.parse(session.content)
  if not tag then
    return { error = "Missing tag" }, nil, 400
  end
  if not content or not content.parts then
    return { error = "Missing parts" }, nil, 400
  end

  local vehicle = FindVehicleByTag(tag)
  if not vehicle or not vehicle:IsValid() or not IsUObjectSafe(vehicle) then
    return { error = "Vehicle not found" }, nil, 404
  end

  local ok = ApplyPartsToVehicle(vehicle, content.parts)
  if ok then
    return { status = "parts_applied", tag = tag, count = #content.parts }, nil, 200
  else
    return { error = "Failed to apply parts" }, nil, 500
  end
end

RegisterHook("/Script/MotorTown.MotorTownPlayerController:ServerSpawnVehicle",
  function(PC, SpawnParams)
    local params = SpawnParams:get()
    local vehicleId = params.VehicleId
    local vehicleKey = params.VehicleKey:ToString()
    local location = params.AbsoluteLocation
    LogOutput("INFO", "ServerSpawnVehicle: VehicleId=%d, VehicleKey=%s, Location=(%f, %f, %f)",
      vehicleId, vehicleKey, location.X, location.Y, location.Z)
  end
)

return {
  DespawnPlayerVehicle = DespawnPlayerVehicle,
  DespawnSpawnedVehicles = DespawnSpawnedVehicles,
  HandleGetVehicles = HandleGetVehicles,
  HandleGetVehiclesByTag = HandleGetVehiclesByTag,
  HandleGetPlayerVehicles = HandleGetPlayerVehicles,
  HandleGetPlayerLastVehicle = HandleGetPlayerLastVehicle,
  HandleGetPlayerLastVehicleDecals = HandleGetPlayerLastVehicleDecals,
  HandleGetPlayerLastVehicleParts = HandleGetPlayerLastVehicleParts,
  HandleGetPlayerVehicleCounts = HandleGetPlayerVehicleCounts,
  HandleGetPlayerVehicleDecal = HandleGetPlayerVehicleDecal,
  HandleSetPlayerVehicleDecal = HandleSetPlayerVehicleDecal,
  HandleSetWorldVehicleDecal = HandleSetWorldVehicleDecal,
  HandleDespawnVehicle = HandleDespawnVehicle,
  HandleDespawnPlayerVehicle = HandleDespawnPlayerVehicle,
  HandleDespawnSpawnedVehicles = HandleDespawnSpawnedVehicles,
  HandleDespawnSpawnedVehicleById = HandleDespawnSpawnedVehicleById,
  HandleDetachPlayerVehicle = HandleDetachPlayerVehicle,
  HandleCreateVehicleDealerSpawnPoint = HandleCreateVehicleDealerSpawnPoint,
  HandleGetGarages = HandleGetGarages,
  HandleSpawnGarage = HandleSpawnGarage,
  HandleSpawnVehicle = HandleSpawnVehicle,
  HandleGetVehiclePartsByTag = HandleGetVehiclePartsByTag,
  HandleSetVehiclePartsByTag = HandleSetVehiclePartsByTag,
  HandleCaptureVehicle = HandleCaptureVehicle,
  HandleApplyCapturedVehicle = HandleApplyCapturedVehicle,
  VehicleToTable = VehicleToTable,
  VehicleCustomizationToTable = VehicleCustomizationToTable,
  VehicleDecalToTable = VehicleDecalToTable,
  VehicleMirrorPositionToTable = VehicleMirrorPositionToTable,
  VehicleSettingToTable = VehicleSettingToTable,
  HandleSetVehicleParameter = HandleSetVehicleParameter,
  HandlePlayerExitVehicle = HandlePlayerExitVehicle,
  HandlePlayerEnterLastVehicle = HandlePlayerEnterLastVehicle,
}
