# `gem_interaction` — GTA 6-Style 3D Bone & Prop Interaction System

Standalone FiveM interaction framework that pins minimal white `O` circles directly to **3D bones, props, entities, and world coordinates** (zero camera drift). As you walk closer, the single focused `O` circle smoothly morphs into a crisp `[E] Action` prompt (tap or hold with radial SVG progress ring).

Built-in vehicle module (`client/vehicles.lua`) automatically pins `O` circles to **every rear cargo door** on vans/trucks (`door_dside_r` & `door_pside_r`), **trunks** (`boot`), and **hoods** (`bonnet`) — tracking each door physically as it swings open and shut.

---

## Export Reference (Use From Any Resource)

All interactions registered by your resource are **automatically cleaned up** if your resource restarts or stops.

### 1. Fixed World Coordinate (`AddPoint`)
```lua
local id = exports.gem_interaction:AddPoint({
    coords       = vector3(71.2, 134.5, 79.1),
    label        = 'Grab Parcel', -- string OR function(ctx) -> string
    key          = 'E',           -- default 'E'
    keyCode      = 38,            -- default 38 (E)
    viewDist     = 9.0,           -- white 'O' visible distance
    interactDist = 2.4,           -- morphs to [E] prompt distance
    holdTime     = 0,             -- ms (e.g. 1500 for GTA 6 hold ring!)
    priority     = 0,             -- higher wins focus when close to another point
    canInteract  = function(ctx) return true end,
    onSelect     = function(ctx)
        print('Interacted at', ctx.coords)
    end,
})

exports.gem_interaction:Remove(id)
```

### 2. Entity or Bone Lock (`AddEntity` / `AddBone`)
```lua
-- Lock directly to an NPC's chest bone (never drifts with camera)
local id = exports.gem_interaction:AddBone(npcPed, 'SKEL_Spine3', {
    label        = 'Talk to Nelson Strauser',
    viewDist     = 10.0,
    interactDist = 2.5,
    onSelect     = function(ctx)
        StartConversation(ctx.entity)
    end,
})

-- Lock to an entity with a local offset
local trunkId = exports.gem_interaction:AddEntity(myVan, {
    offset       = vector3(0.0, -3.15, 0.35),
    label        = 'Load Parcel',
    priority     = 5,
    onSelect     = function(ctx) LoadIntoVan(ctx.entity) end,
})
```

### 3. Auto-Attach to World Props / Models (`AddModel`) — Built for Robberies!
Automatically attaches a white `O` circle to every nearby matching prop in the world:
```lua
-- Example: Every cash register in the city gets a GTA 6 hold-to-rob prompt
exports.gem_interaction:AddModel({ `prop_till_01`, `prop_till_02` }, {
    label        = 'Empty Cash Register',
    offset       = vector3(0.0, 0.0, 0.25),
    viewDist     = 7.0,
    interactDist = 1.9,
    holdTime     = 1800, -- 1.8s hold with circular progress ring
    canInteract  = function(ctx)
        return IsPedArmed(PlayerPedId(), 4)
    end,
    onSelect     = function(ctx)
        TriggerServerEvent('gem_robbery:crackRegister', GetEntityCoords(ctx.entity))
    end,
})
```

### 4. Global Vehicle Bone Hooks (`AddVehicleBone`) — Built for GTA 6 Vehicle Mechanics!
```lua
-- Example: Attach a fuel cap or trunk stash interaction across ALL nearby vehicles
exports.gem_interaction:AddVehicleBone('boot', {
    label        = 'Search Trunk Stash',
    key          = 'G',
    keyCode      = 47,
    priority     = 2,
    canInteract  = function(ctx)
        return GetVehicleDoorAngleRatio(ctx.entity, 5) > 0.25
    end,
    onSelect     = function(ctx)
        OpenTrunkInventory(ctx.entity)
    end,
})
```

### 5. Utility Exports & Events
- `exports.gem_interaction:Update(id, { label = 'New Label', hintOnly = false })`
- `exports.gem_interaction:Remove(id)`
- `exports.gem_interaction:RemoveByEntity(entity)`
- `exports.gem_interaction:RemoveResource(resourceName)`
- `exports.gem_interaction:SetEnabled(bool)` / `exports.gem_interaction:IsEnabled()`
- Client event fired on built-in door/trunk toggle: `AddEventHandler('gem_interaction:vehicleDoorToggled', function(veh, doorIdx, isNowOpen) ... end)`
- To suppress built-in doors on a specific vehicle: `Entity(veh).state.gemNoDefaultDoors = true`
