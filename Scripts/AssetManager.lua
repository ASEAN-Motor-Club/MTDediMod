local UEHelpers = require("UEHelpers")
local json = require("JsonParser")
-- socket require removed: SpawnActor spin-wait replaced by direct game-thread call

---Spawn an actor at the desired place
---@param assetPath string
---@param location FVector?
---@param rotation FRotator?
---@param tag string?
---@return boolean
---@return string? AssetTag
---@return AActor? SpawnedActor
local function SpawnActor(assetPath, location, rotation, tag, scale)
  local world = GetCachedWorld()
  if world and world:IsValid() then
    local staticMeshActorClass = StaticFindObject("/Script/Engine.StaticMeshActor")
    ---@cast staticMeshActorClass UClass
    local staticMeshClass = StaticFindObject("/Script/Engine.StaticMesh")
    ---@cast staticMeshClass UClass
    local actor = CreateInvalidObject() ---@cast actor AActor
    local object = StaticFindObject(assetPath)
    -- SpawnActor is called from HTTP handlers (centrally dispatched to game thread)
    -- or console commands / keybinds (already on game thread), so UObject access is safe.
    local assetTag = tag
    pcall(function()
      if not object or not object:IsValid() then
        LoadAsset(assetPath)
        -- StaticFindObject only resolves objects already in memory, so the find
        -- above misses assets that have never been loaded (first-ever spawn of
        -- a non-preloaded asset, e.g. workshop prop meshes). Re-find AFTER the
        -- load so the freshly loaded object is visible.
        object = StaticFindObject(assetPath)
      end

      if not object or not object:IsValid() then
        error("Invalid asset loaded: " .. assetPath)
      end

      local assetClass = staticMeshActorClass
      if not object:IsA(staticMeshClass) then
        assetClass = object
      end

      LogOutput("DEBUG", "Loaded and found asset %s", assetClass:GetFullName())

      ---@type AActor
      actor = world:SpawnActor(
        assetClass,
        {
          X = location and location.X or 0,
          Y = location and location.Y or 0,
          Z = location and location.Z or 0,
        },
        {
          Pitch = rotation and rotation.Pitch or 0,
          Roll = rotation and rotation.Roll or 0,
          Yaw = rotation and rotation.Yaw or 0
        }
      )
    end)
    if actor:IsValid() then
      LogOutput("DEBUG", "Spawned actor %s", actor:GetFullName())
      actor:SetReplicates(true)
      -- Increase network relevancy distance so remote players can see this actor (~500m)
      actor:SetNetCullDistanceSquared(2500000000) -- 50000^2

      if not assetTag then
        local str = SplitString(actor:GetFullName())

        if str and str[2] then
          assetTag = str[2]
        else
          error("Invalid asset tag")
        end
      end

      -- Apply actor tag for easy retrieval later
      actor.Tags[#actor.Tags + 1] = FName(assetTag)
      LogOutput("DEBUG", "Spawned actor tagged: %s", assetTag)

      if actor:IsA(staticMeshActorClass) then
        ---@cast actor AStaticMeshActor
        ---@cast object UStaticMesh

        -- Set actor to movable
        actor:SetMobility(2)
        local meshComponent = actor.StaticMeshComponent ---@cast meshComponent UStaticMeshComponent
        local meshSet = false
        if meshComponent and meshComponent:IsValid() and object and object:IsValid() then
          meshSet = meshComponent:SetStaticMesh(object)
        end
        if meshSet then
          if scale then
            meshComponent:SetWorldScale3D({
              X = scale and scale.X or 1,
              Y = scale and scale.Y or 1,
              Z = scale and scale.Z or 1,
            })
          end
          -- Render-distance / replication wiring is best-effort, step by
          -- step: the actor already exists and is tagged, so a failure here
          -- must not fail the whole spawn (it used to 500 AFTER the actor was
          -- created, leaving a ghost actor + an error for the caller).
          local function tryStep(name, fn)
            local ok, err = pcall(fn)
            if not ok then
              LogOutput("WARN", "SpawnActor: mesh wiring step %s failed for %s: %s", name, assetPath, tostring(err))
            end
          end
          tryStep("set-is-replicated", function() meshComponent:SetIsReplicated(true) end)
          -- Increase render distance so mesh is visible from afar (~500m)
          tryStep("set-cull-distance", function() meshComponent:SetCullDistance(50000) end)
          -- Prevent level Cull Distance Volumes from overriding our draw distance
          tryStep("bAllowCullDistanceVolume", function() meshComponent.bAllowCullDistanceVolume = false end)
          -- NOTE: no explicit MarkRenderStateDirty here. On UE5.5/UE4SS that
          -- call errors with a nullptr instance on freshly spawned server-side
          -- components (observed on prod + staging), and it is redundant —
          -- SetStaticMesh/SetWorldScale3D already dirty the render state
          -- internally.
        else
          LogOutput(
            "WARN",
            "SpawnActor: spawned static mesh actor but could not attach mesh %s (component valid: %s, mesh valid: %s)",
            assetPath,
            tostring(meshComponent ~= nil and meshComponent:IsValid()),
            tostring(object and object:IsValid())
          )
        end
      end
      return true, assetTag, actor
    end
  end
  return false
end

---Destroy actor given its tag.
---This function does not immediately destroy object(s) on completion.
---We're just marking the object for destruction in the latent GameThread.
---@param assetTag string
local function DestroyActor(assetTag)
  if assetTag == nil or type(assetTag) ~= "string" then
    error("Invalid asset tag provided")
  end

  local world = GetCachedWorld()
  local actors = {}
  UEHelpers.GetGameplayStatics():GetAllActorsWithTag(world, FName(assetTag), actors)

  LogOutput("DEBUG", "Found %i actor(s) for deletion", #actors)
  ExecuteInGameThread(function()
    for i = 1, #actors, 1 do
      local actor = actors[i]:get() ---@type AActor
      local actorName = actor:GetFullName()
      LogOutput("DEBUG", "Found actor with tag: %s for deletion", actorName)

      actor:K2_DestroyActor()
      LogOutput("DEBUG", "Destroyed actor: %s", actorName)
    end
  end)
end

---Offset a selected actor location
---@param offset { Translation: FVector?, Rotation: FRotator? }
local function AddAssetTransformOffset(offset)
  local actor = GetSelectedActor()

  if actor:IsValid() then
    local location = actor:K2_GetActorLocation()
    local rotation = actor:K2_GetActorRotation()
    if actor:K2_TeleportTo(
          {
            X = location.X + (offset.Translation and offset.Translation.X or 0),
            Y = location.Y + (offset.Translation and offset.Translation.Y or 0),
            Z = location.Z + (offset.Translation and offset.Translation.Z or 0)
          },
          {
            Roll = rotation.Roll + (offset.Rotation and offset.Rotation.Roll or 0),
            Pitch = rotation.Pitch + (offset.Rotation and offset.Rotation.Pitch or 0),
            Yaw = rotation.Yaw + (offset.Rotation and offset.Rotation.Yaw or 0)
          }
        ) then
      local newLoc = json.stringify(VectorToTable(actor:K2_GetActorLocation()))
      LogOutput("INFO", "Moved actor %s to %s", actor:GetFullName(), newLoc)
      return true
    end
  end
  return false
end

-- Handle requests

---Handle spawn actor request
---@type RequestPathHandler
local function HandleSpawnActor(session)
  local content = json.parse(session.content)

  if content ~= nil and type(content) == "table" then
    if #content > 0 then
      local assetTags = {}
      for index, value in ipairs(content) do
        if value and value.AssetPath and value.Location then
          local spawned, tag = SpawnActor(value.AssetPath, value.Location, value.Rotation, value.tag, value.scale)
          if spawned then
            table.insert(assetTags, tag)
          else
            error("Failed to spawn asset " .. value.AssetPath)
          end
        end
      end
      return { data = assetTags }
    else
      if content and content.AssetPath and content.Location then
        local spawned, tag = SpawnActor(content.AssetPath, content.Location, content.Rotation, content.tag, content.scale)
        if spawned then
          return { data = { tag } }
        else
          error("Failed to spawn asset " .. content.AssetPath)
        end
      end
    end
  end
  return nil, nil, 400
end

---Handle despawn actor request based on tag
---@type RequestPathHandler
local function HandleDespawnActor(session)
  local content = json.parse(session.content)

  if content ~= nil and type(content) == "table" then
    if #content.Tags > 0 then
      for index, value in ipairs(content.Tags) do
        DestroyActor(value)
      end
    else
      DestroyActor(content.Tag)
    end
    return nil, nil, 204
  end
  return nil, nil, 400
end

---First actor carrying `tag`, or nil.
---@param tag string
---@return AActor?
local function FindActorByTag(tag)
  local world = GetCachedWorld()
  if not world or not world:IsValid() then return nil end
  local actors = {}
  UEHelpers.GetGameplayStatics():GetAllActorsWithTag(world, FName(tag), actors)
  if #actors == 0 then return nil end
  local actor = actors[1]:get()
  if not actor or not actor:IsValid() then return nil end
  return actor
end

---Move / rotate / scale a spawned actor, found by its tag.
---
---Every field given is the WHOLE new value, never a delta: a lost or retried
---request then cannot leave an object half-moved, and the caller's stored row
---is always one request away from the truth.
---
---Only the parts present in the body are touched, so `/transform_object <id>
---pos …` does not reset a rotation or a scale the operator set earlier.
---@type RequestPathHandler
local function HandleTransformActor(session)
  local content = json.parse(session.content)
  if type(content) ~= "table" or type(content.Tag) ~= "string" then
    return nil, nil, 400
  end

  local actor = FindActorByTag(content.Tag)
  if not actor then
    -- Spawned before a restart, or already despawned: the backend keeps the
    -- row either way and says so in its reply.
    LogOutput("WARN", "transform: no actor tagged %s", content.Tag)
    return nil, nil, 404
  end

  local currentRotation = actor:K2_GetActorRotation()
  local location = content.Location or actor:K2_GetActorLocation()
  local rotation = content.Rotation
  local moved = actor:K2_TeleportTo(
    { X = location.X, Y = location.Y, Z = location.Z },
    {
      Roll = rotation and rotation.Roll or currentRotation.Roll,
      Pitch = rotation and rotation.Pitch or currentRotation.Pitch,
      Yaw = rotation and rotation.Yaw or currentRotation.Yaw,
    }
  )
  if not moved then
    LogOutput("WARN", "transform: teleport failed for %s", content.Tag)
    return nil, nil, 500
  end

  if content.Scale then
    local scale = {
      X = content.Scale.X or 1,
      Y = content.Scale.Y or 1,
      Z = content.Scale.Z or 1,
    }
    -- SetActorScale3D moves the root component, which is the mesh on a plain
    -- StaticMeshActor and the actor's own root on a blueprint prop. Fall back
    -- to the mesh component for a prop whose root is not the mesh.
    local scaled = pcall(function() actor:SetActorScale3D(scale) end)
    if not scaled and actor.StaticMeshComponent then
      local ok, err = pcall(function()
        actor.StaticMeshComponent:SetWorldScale3D(scale)
      end)
      if not ok then
        LogOutput("WARN", "transform: scale failed for %s: %s", content.Tag, tostring(err))
        return nil, nil, 500
      end
    end
  end

  LogOutput(
    "INFO",
    "transform: %s to %.0f,%.0f,%.0f",
    content.Tag,
    location.X,
    location.Y,
    location.Z
  )
  return nil, nil, 204
end

-- Register console commands

-- Spawn actor based on given location and/or rotation
-- If no location given, line trace from camera hit location will be used instead.
-- If no rotation given, the camera world rotation will be used instead.
RegisterConsoleCommandHandler("spawnactor", function(Cmd, CommandParts, Ar)
  local assetPath = CommandParts[1]
  local location = nil
  local rotation = nil
  local tag = CommandParts[4]

  if CommandParts[2] then
    local parse = SplitString(CommandParts[2], ",")
    if parse and #parse == 3 then
      location = {
        X = tonumber(parse[1]) or 0,
        Y = tonumber(parse[2]) or 0,
        Z = tonumber(parse[3]) or 0
      }
    end
  end

  if CommandParts[3] then
    local parse = SplitString(CommandParts[3] ",")
    if parse and #parse == 3 then
      rotation = {
        Roll = tonumber(parse[1]) or 0,
        Pitch = tonumber(parse[2]) or 0,
        Yaw = tonumber(parse[3]) or 0
      }
    end
  end

  if not assetPath then
    error("No asset path provided")
  end

  if not location then
    local wasHit, hitResult = GetHitResultFromCenterLineTrace()
    if wasHit then
      location = hitResult.Location
    end
  end

  if not rotation then
    local PC = GetMyPlayerController()
    if PC:IsValid() then
      rotation = PC.PlayerCameraManager:GetCameraRotation()
      -- Don't inherit camera pitch & roll
      rotation.Pitch = 0
      rotation.Roll = 0
    end
  end

  SpawnActor(assetPath, location, rotation, tag)
  return true
end)

RegisterConsoleCommandHandler("destroyactor", function(Cmd, CommandParts, Ar)
  local actorPath = CommandParts[1]

  if not actorPath then
    error("No actor path given")
  end

  DestroyActor(actorPath)
  return true
end)

-- Key bindings

local changeRate = 1.0
RegisterKeyBind(Key.PAGE_UP, { ModifierKey.CONTROL }, function()
  changeRate = changeRate * 10
  LogOutput("INFO", "Transform multiplier: %.1f", changeRate)
end)

RegisterKeyBind(Key.PAGE_DOWN, { ModifierKey.CONTROL }, function()
  changeRate = math.max(changeRate / 10, 0.1)
  LogOutput("INFO", "Transform multiplier: %.1f", changeRate)
end)

RegisterKeyBind(Key.LEFT_ARROW, { ModifierKey.CONTROL }, function()
  AddAssetTransformOffset { Translation = { X = -1 * changeRate, Y = 0, Z = 0 } }
end)

RegisterKeyBind(Key.RIGHT_ARROW, { ModifierKey.CONTROL }, function()
  AddAssetTransformOffset { Translation = { X = 1 * changeRate, Y = 0, Z = 0 } }
end)

RegisterKeyBind(Key.DOWN_ARROW, { ModifierKey.CONTROL }, function()
  AddAssetTransformOffset { Translation = { X = 0, Y = -1 * changeRate, Z = 0 } }
end)

RegisterKeyBind(Key.UP_ARROW, { ModifierKey.CONTROL }, function()
  AddAssetTransformOffset { Translation = { X = 0, Y = 1 * changeRate, Z = 0 } }
end)

RegisterKeyBind(Key.DOWN_ARROW, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
  AddAssetTransformOffset { Translation = { X = 0, Y = 0, Z = -1 * changeRate } }
end)

RegisterKeyBind(Key.UP_ARROW, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
  AddAssetTransformOffset { Translation = { X = 0, Y = 0, Z = 1 * changeRate } }
end)

RegisterKeyBind(Key.LEFT_ARROW, { ModifierKey.CONTROL, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = 0, Pitch = 0, Yaw = -1 * changeRate } }
end)

RegisterKeyBind(Key.RIGHT_ARROW, { ModifierKey.CONTROL, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = 0, Pitch = 0, Yaw = 1 * changeRate } }
end)

RegisterKeyBind(Key.DOWN_ARROW, { ModifierKey.CONTROL, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = 0, Pitch = -1 * changeRate, Yaw = 0 } }
end)

RegisterKeyBind(Key.UP_ARROW, { ModifierKey.CONTROL, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = 0, Pitch = 1 * changeRate, Yaw = 0 } }
end)

RegisterKeyBind(Key.DOWN_ARROW, { ModifierKey.CONTROL, ModifierKey.SHIFT, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = -1 * changeRate, Pitch = 0, Yaw = 0 } }
end)

RegisterKeyBind(Key.UP_ARROW, { ModifierKey.CONTROL, ModifierKey.SHIFT, ModifierKey.ALT }, function()
  AddAssetTransformOffset { Rotation = { Roll = 1 * changeRate, Pitch = 0, Yaw = 0 } }
end)

return {
  SpawnActor = SpawnActor,
  HandleSpawnActor = HandleSpawnActor,
  HandleDespawnActor = HandleDespawnActor,
  HandleTransformActor = HandleTransformActor
}
