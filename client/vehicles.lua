-- =============================================================================
-- gem_interaction :: Built-In GTA 6 Vehicle Exterior Bone Interactions
-- =============================================================================
-- Automatically attaches a crisp white 'O' circle directly to EVERY:
--   • Rear Cargo Door on vans / box trucks / ambulances (BOTH left & right doors!)
--   • Trunk / Tailgate ('boot') on cars, SUVs, coupes, trucks
--   • Hood ('bonnet') on vehicles (when Config.VehicleIncludeHood = true)
--
-- Circles stay physically locked to each door/trunk bone as it swings open/shut
-- and morph into [E] Open Trunk / [E] Open Rear Door as you walk up to them.
-- =============================================================================

if not Config.EnableVehicleTrunkAndDoors then return end

-- Vehicle classes whose door_dside_r / door_pside_r are commonly rear cargo doors
local CARGO_CLASSES = {
    [10] = true, -- Industrial
    [11] = true, -- Utility
    [12] = true, -- Vans (Boxville, Speedo, Rumpo, Burrito, Pony, Youga...)
    [17] = true, -- Service
    [18] = true, -- Emergency (Ambulance, Riot, Police Transporter)
    [20] = true, -- Commercial (Mule, Pounder, Benson, Stockade)
}

-- Vehicles "attached" to the local player (entered at least once, or claimed via export).
-- Hood, trunk, and rear cargo door circles ONLY appear on attached, stationary vehicles!
local attachedVehicles = {}

local function AttachVehicle(veh)
    if veh and veh ~= 0 and DoesEntityExist(veh) then
        attachedVehicles[veh] = true
    end
end

local function DetachVehicle(veh)
    if veh then
        attachedVehicles[veh] = nil
    end
end

local function IsVehicleAttached(veh)
    return veh ~= nil and attachedVehicles[veh] == true
end

exports('AttachVehicle',     AttachVehicle)
exports('DetachVehicle',     DetachVehicle)
exports('IsVehicleAttached', IsVehicleAttached)

-- Automatically attach any vehicle the player enters, and prune deleted handles
CreateThread(function()
    while true do
        Wait(250)
        local ped = PlayerPedId()
        local veh = GetVehiclePedIsIn(ped, false)
        if veh ~= 0 and DoesEntityExist(veh) then
            attachedVehicles[veh] = true
        end
        for v in pairs(attachedVehicles) do
            if not DoesEntityExist(v) then
                attachedVehicles[v] = nil
            end
        end
    end
end)

local function isVehicleUnlockedAndAlive(veh)
    if not veh or not DoesEntityExist(veh) or IsEntityDead(veh) then return false end
    -- Must be attached to the player (entered at least once or explicitly claimed)
    if not attachedVehicles[veh] then return false end
    if NetworkGetEntityIsNetworked(veh) then
        local st = Entity(veh).state
        if st and st.gemNoDefaultDoors then return false end
    end
    -- Never show on moving vehicles or vehicles currently being driven by someone else
    if GetEntitySpeed(veh) > 1.2 then return false end
    local driver = GetPedInVehicleSeat(veh, -1)
    if driver ~= 0 and driver ~= PlayerPedId() then return false end
    local lock = GetVehicleDoorLockStatus(veh)
    -- 0 = none, 1 = unlocked; 2+ = locked
    return lock <= 1
end

local function isDoorOpen(veh, doorIdx)
    return GetVehicleDoorAngleRatio(veh, doorIdx) > 0.2
end

local function toggleDoor(veh, doorIdx)
    if not DoesEntityExist(veh) then return end
    local opening = not isDoorOpen(veh, doorIdx)
    if opening then
        SetVehicleDoorOpen(veh, doorIdx, false, false)
    else
        SetVehicleDoorShut(veh, doorIdx, false)
    end
    PlaySoundFrontend(-1, 'CLICK_BACK', 'WEB_NAVIGATION_SOUNDS_PHONE', true)

    -- Quick non-blocking reach gesture if preloaded & ped isn't carrying something
    local ped = PlayerPedId()
    if HasAnimDictLoaded('gestures@m@standing@casual') and not IsEntityPlayingAnim(ped, 'anim@heists@box_carry@', 'idle', 3) then
        TaskPlayAnim(ped, 'gestures@m@standing@casual', 'gesture_hand_down', 6.0, -4.0, 450, 48, 0.0, false, false, false)
    end

    -- Notify any listener scripts (e.g. trunk inventory, missions, robberies)
    TriggerEvent('gem_interaction:vehicleDoorToggled', veh, doorIdx, opening)
end

-- Check geometrically whether door_dside_r / door_pside_r is positioned at the REAR face
-- (like Boxville, Speedo, Rumpo, Burrito, Ambulance, Mule) vs mid-body passenger side!
local function isRearCargoDoor(veh, boneIdx)
    if boneIdx == -1 then return false end
    local worldPos = GetWorldPositionOfEntityBone(veh, boneIdx)
    if not worldPos or (worldPos.x == 0.0 and worldPos.y == 0.0 and worldPos.z == 0.0) then
        return false
    end
    local localPos = GetOffsetFromEntityGivenWorldCoords(veh, worldPos.x, worldPos.y, worldPos.z)
    local minDim, _ = GemInternal.GetVehicleDims(veh)
    -- Rear cargo door hinges sit right near the rear edge of the vehicle bounding box
    if localPos.y <= (minDim.y + 0.95) then
        return true
    end
    -- Fallback for unusual cargo vans that don't have a separate boot bone
    local cls = GetVehicleClass(veh)
    if CARGO_CLASSES[cls] and not GetIsDoorValid(veh, 5) and localPos.y <= (minDim.y + 1.35) then
        return true
    end
    return false
end

-- Compute exact live 3D door panel/handle position for a rear cargo door, tracking swing angle!
local function getRearCargoDoorPos(veh, doorIdx, handleBoneName, doorBoneIdx, sideSign, minDim, maxDim)
    -- 1. If the vehicle model has an explicit handle bone, lock 1:1 to it!
    local handleIdx = GetEntityBoneIndexByName(veh, handleBoneName)
    if handleIdx ~= -1 then
        local hPos = GetWorldPositionOfEntityBone(veh, handleIdx)
        if hPos and (hPos.x ~= 0.0 or hPos.y ~= 0.0 or hPos.z ~= 0.0) then
            return hPos
        end
    end

    -- 2. Otherwise track the hinge bone + swing the lever arm with GetVehicleDoorAngleRatio!
    local hingePos = GetWorldPositionOfEntityBone(veh, doorBoneIdx)
    if not hingePos or (hingePos.x == 0.0 and hingePos.y == 0.0 and hingePos.z == 0.0) then
        return GetOffsetFromEntityInWorldCoords(veh, sideSign * 0.42, minDim.y - 0.05, 0.25)
    end

    local halfWidth = (maxDim.x - minDim.x) * 0.5
    local arm = math.max(0.32, math.min(0.68, halfWidth * 0.52))
    local angleRatio = math.max(0.0, math.min(1.0, GetVehicleDoorAngleRatio(veh, doorIdx)))
    local theta = angleRatio * 1.65 -- ~95 deg full swing

    -- sideSign = -1 for left door (hinge at -X, swings counter-clockwise)
    -- sideSign = +1 for right door (hinge at +X, swings clockwise)
    local localRight = (-sideSign) * arm * math.cos(theta)
    local localFwd   = -arm * math.sin(theta) - 0.01

    local fwd, right, up = GetEntityMatrix(veh)
    -- Keep circle comfortably at chest/handle height if hinge bone sits low/high
    local hingeLocal = GetOffsetFromEntityGivenWorldCoords(veh, hingePos.x, hingePos.y, hingePos.z)
    local zAdjust = 0.0
    if hingeLocal.z < 0.0 then
        zAdjust = 0.25
    elseif hingeLocal.z > 0.75 then
        zAdjust = -0.25
    end

    return vector3(
        hingePos.x + right.x * localRight + fwd.x * localFwd + up.x * zAdjust,
        hingePos.y + right.y * localRight + fwd.y * localFwd + up.y * zAdjust,
        hingePos.z + right.z * localRight + fwd.z * localFwd + up.z * zAdjust
    )
end

local function hasValidRearDoor(veh, doorIdx, boneName)
    if not GetIsDoorValid(veh, doorIdx) or IsVehicleDoorDamaged(veh, doorIdx) then return false end
    local boneIdx = GetEntityBoneIndexByName(veh, boneName)
    return isRearCargoDoor(veh, boneIdx)
end

local function toggleDoorList(veh, doorIndices)
    if not DoesEntityExist(veh) then return end
    local anyOpen = false
    for i = 1, #doorIndices do
        if isDoorOpen(veh, doorIndices[i]) then
            anyOpen = true
            break
        end
    end
    local opening = not anyOpen
    for i = 1, #doorIndices do
        local idx = doorIndices[i]
        if opening then
            SetVehicleDoorOpen(veh, idx, false, false)
        else
            SetVehicleDoorShut(veh, idx, false)
        end
        TriggerEvent('gem_interaction:vehicleDoorToggled', veh, idx, opening)
    end
    PlaySoundFrontend(-1, 'CLICK_BACK', 'WEB_NAVIGATION_SOUNDS_PHONE', true)

    -- Quick non-blocking reach gesture if preloaded & ped isn't carrying something
    local ped = PlayerPedId()
    if HasAnimDictLoaded('gestures@m@standing@casual') and not IsEntityPlayingAnim(ped, 'anim@heists@box_carry@', 'idle', 3) then
        TaskPlayAnim(ped, 'gestures@m@standing@casual', 'gesture_hand_down', 6.0, -4.0, 450, 48, 0.0, false, false, false)
    end
end

-- =============================================================================
-- 1. UNIFIED REAR CARGO DOORS (door 2 & 3 — opens/closes BOTH from one prompt!)
-- =============================================================================
GemInternal.AddVehicleBone({ 'door_dside_r', 'door_pside_r' }, {
    id           = 'gem_veh_rear_doors',
    viewDist     = math.max(Config.VehicleViewDist, 5.0),
    interactDist = math.max(Config.VehicleInteractDist, 2.35),
    priority     = 0,
    canAttach    = function(veh, boneName, boneIdx)
        if boneName == 'door_dside_r' then
            return GetIsDoorValid(veh, 2) and not IsVehicleDoorDamaged(veh, 2) and isRearCargoDoor(veh, boneIdx)
        end
        -- Only attach on door_pside_r if door_dside_r is missing/damaged (prevents duplicate prompts!)
        if hasValidRearDoor(veh, 2, 'door_dside_r') then
            return false
        end
        return GetIsDoorValid(veh, 3) and not IsVehicleDoorDamaged(veh, 3) and isRearCargoDoor(veh, boneIdx)
    end,
    getPos       = function(veh, boneName, boneIdx, minDim, maxDim)
        local hasLeft  = hasValidRearDoor(veh, 2, 'door_dside_r')
        local hasRight = hasValidRearDoor(veh, 3, 'door_pside_r')

        if hasLeft and hasRight then
            local leftIdx  = GetEntityBoneIndexByName(veh, 'door_dside_r')
            local rightIdx = GetEntityBoneIndexByName(veh, 'door_pside_r')
            local leftPos  = getRearCargoDoorPos(veh, 2, 'handle_dside_r', leftIdx, -1, minDim, maxDim)
            local rightPos = getRearCargoDoorPos(veh, 3, 'handle_pside_r', rightIdx, 1, minDim, maxDim)
            return vector3(
                (leftPos.x + rightPos.x) * 0.5,
                (leftPos.y + rightPos.y) * 0.5,
                (leftPos.z + rightPos.z) * 0.5
            )
        elseif hasLeft then
            return getRearCargoDoorPos(veh, 2, 'handle_dside_r', boneIdx, -1, minDim, maxDim)
        else
            return getRearCargoDoorPos(veh, 3, 'handle_pside_r', boneIdx, 1, minDim, maxDim)
        end
    end,
    canInteract  = function(ctx)
        if not isVehicleUnlockedAndAlive(ctx.entity) then return false end
        return hasValidRearDoor(ctx.entity, 2, 'door_dside_r') or hasValidRearDoor(ctx.entity, 3, 'door_pside_r')
    end,
    label        = function(ctx)
        local veh = ctx.entity
        local hasLeft  = hasValidRearDoor(veh, 2, 'door_dside_r')
        local hasRight = hasValidRearDoor(veh, 3, 'door_pside_r')
        local plural   = (hasLeft and hasRight) and 'Doors' or 'Door'
        local anyOpen  = (hasLeft and isDoorOpen(veh, 2)) or (hasRight and isDoorOpen(veh, 3))
        return (anyOpen and 'Close Rear ' or 'Open Rear ') .. plural
    end,
    onSelect     = function(ctx)
        local veh = ctx.entity
        local doors = {}
        if hasValidRearDoor(veh, 2, 'door_dside_r') then doors[#doors + 1] = 2 end
        if hasValidRearDoor(veh, 3, 'door_pside_r') then doors[#doors + 1] = 3 end
        if #doors > 0 then
            toggleDoorList(veh, doors)
        end
    end,
})

-- =============================================================================
-- 3. TRUNK / TAILGATE (door 5 — boot)
-- =============================================================================
GemInternal.AddVehicleBone('boot', {
    id           = 'gem_veh_trunk',
    viewDist     = Config.VehicleViewDist,
    interactDist = Config.VehicleInteractDist,
    priority     = 0,
    canAttach    = function(veh, _, boneIdx)
        if boneIdx == -1 then return false end
        return GetIsDoorValid(veh, 5) and not IsVehicleDoorDamaged(veh, 5)
    end,
    getPos       = function(veh, _, boneIdx, minDim, _)
        local handleIdx = GetEntityBoneIndexByName(veh, 'handle_boot')
        if handleIdx ~= -1 then
            local hPos = GetWorldPositionOfEntityBone(veh, handleIdx)
            if hPos and (hPos.x ~= 0.0 or hPos.y ~= 0.0 or hPos.z ~= 0.0) then
                return hPos
            end
        end

        local hingePos = GetWorldPositionOfEntityBone(veh, boneIdx)
        if not hingePos or (hingePos.x == 0.0 and hingePos.y == 0.0 and hingePos.z == 0.0) then
            return GetOffsetFromEntityInWorldCoords(veh, 0.0, minDim.y - 0.05, 0.25)
        end

        -- Project from boot hinge bone to rear lip, flush on bodywork surface (zero parallax)
        local hingeLocal = GetOffsetFromEntityGivenWorldCoords(veh, hingePos.x, hingePos.y, hingePos.z)
        local lipDist = math.max(0.0, math.min(0.95, (hingeLocal.y - minDim.y) - 0.06)) * 0.85
        local angleRatio = math.max(0.0, math.min(1.0, GetVehicleDoorAngleRatio(veh, 5)))
        local pitch = angleRatio * 1.15 -- ~66 deg open

        local fwd, _, up = GetEntityMatrix(veh)
        local backAmt = lipDist * math.cos(pitch) + 0.01
        local upAmt   = lipDist * math.sin(pitch) - (0.04 * (1.0 - angleRatio))

        return vector3(
            hingePos.x - fwd.x * backAmt + up.x * upAmt,
            hingePos.y - fwd.y * backAmt + up.y * upAmt,
            hingePos.z - fwd.z * backAmt + up.z * upAmt
        )
    end,
    canInteract  = function(ctx)
        if not isVehicleUnlockedAndAlive(ctx.entity) then return false end
        return not IsVehicleDoorDamaged(ctx.entity, 5)
    end,
    label        = function(ctx)
        return isDoorOpen(ctx.entity, 5) and 'Close Trunk' or 'Open Trunk'
    end,
    onSelect     = function(ctx)
        toggleDoor(ctx.entity, 5)
    end,
})

-- =============================================================================
-- 4. HOOD / BONNET (door 4 — bonnet, optional via Config.VehicleIncludeHood)
-- =============================================================================
if Config.VehicleIncludeHood then
    GemInternal.AddVehicleBone('bonnet', {
        id           = 'gem_veh_hood',
        viewDist     = Config.VehicleViewDist - 1.0,
        interactDist = Config.VehicleInteractDist,
        priority     = -1, -- slightly lower priority than nearby custom prompts
        canAttach    = function(veh, _, boneIdx)
            if boneIdx == -1 then return false end
            return GetIsDoorValid(veh, 4) and not IsVehicleDoorDamaged(veh, 4)
        end,
        getPos       = function(veh, _, boneIdx, _, maxDim)
            local hingePos = GetWorldPositionOfEntityBone(veh, boneIdx)
            if not hingePos or (hingePos.x == 0.0 and hingePos.y == 0.0 and hingePos.z == 0.0) then
                return GetOffsetFromEntityInWorldCoords(veh, 0.0, maxDim.y + 0.04, 0.2)
            end

            local hingeLocal = GetOffsetFromEntityGivenWorldCoords(veh, hingePos.x, hingePos.y, hingePos.z)
            local lipDist = math.max(0.0, math.min(1.15, (maxDim.y - hingeLocal.y) - 0.12)) * 0.72
            local angleRatio = math.max(0.0, math.min(1.0, GetVehicleDoorAngleRatio(veh, 4)))
            local pitch = angleRatio * 0.95

            local fwd, _, up = GetEntityMatrix(veh)
            local fwdAmt = lipDist * math.cos(pitch) + 0.01
            local upAmt  = lipDist * math.sin(pitch) - (0.10 * (1.0 - angleRatio))

            return vector3(
                hingePos.x + fwd.x * fwdAmt + up.x * upAmt,
                hingePos.y + fwd.y * fwdAmt + up.y * upAmt,
                hingePos.z + fwd.z * fwdAmt + up.z * upAmt
            )
        end,
        canInteract  = function(ctx)
            if not isVehicleUnlockedAndAlive(ctx.entity) then return false end
            return not IsVehicleDoorDamaged(ctx.entity, 4)
        end,
        label        = function(ctx)
            return isDoorOpen(ctx.entity, 4) and 'Close Hood' or 'Open Hood'
        end,
        onSelect     = function(ctx)
            toggleDoor(ctx.entity, 4)
        end,
    })
end

-- Preload light reach gesture once on startup (never blocks door toggles)
CreateThread(function()
    RequestAnimDict('gestures@m@standing@casual')
end)
