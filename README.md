# `gem_interaction` — GTA 6-Style GPU-Locked 3D Interaction System

Standalone FiveM interaction framework that renders minimal white `O` circles directly inside GTA V's 3D GPU pass (`SetDrawOrigin` + Runtime TXD RGBA sprites) — **zero NUI latency**, completely welded to 3D bones, props, entities, and world coordinates. As you walk closer, the single focused `O` circle smoothly fades/morphs into a crisp `[E] Action` pill (tap or hold with a radial progress ring, optional red warning triangle, and optional stacked secondary `[G]` action).

**Built-in Integrations:**
- **Vehicles (`client/vehicles.lua`):** Attaches `O` circles to trunks (`boot`), hoods (`bonnet`), and a single centered seam circle for dual rear cargo doors (`door_dside_r` + `door_pside_r`) on attached, stationary vehicles.
- **EWE Inventory (`client/ewe_inventory.lua`):** Automatically detects placed ground drops (`prop_cs_cardbox_01` with `Entity(obj).state.eweDrop`) and renders a locked `O` → `[E] Open Drop` (ignoring decorative map boxes). Automatically hides while any NUI (`IsNuiFocused()`) is open.

---

## Export Reference (Use From Any Resource)

All interactions registered by your resource are **automatically cleaned up** if your resource restarts or stops.

### Common Options (`opts`)
| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `label` | `string \| function(ctx)` | `'Interact'` | Action text shown when focused |
| `key` / `keyCode` | `string` / `number` | `'E'` / `38` | Primary interact key & GTA control index |
| `viewDist` | `number` | `Config.DefaultViewDist` | Distance at which white `O` fades in |
| `interactDist` | `number` | `Config.DefaultInteractDist` | Distance at which `O` morphs into `[E]` pill |
| `holdTime` | `number` | `0` | Hold duration in ms (draws radial progress ring) |
| `hintOnly` | `boolean` | `false` | Shows non-clickable `!` hint pill |
| `warning` | `boolean \| function(ctx)` | `false` | Shows crisp red warning triangle inside pill |
| `priority` | `number` | `0` | Higher value wins focus when overlapping |
| `canInteract` | `function(ctx) -> boolean` | — | Return `false` to hide circle completely |
| `canFocus` | `boolean \| function(ctx)` | `true` | Return `false` to keep as `O` until triggered (e.g. press `F`) |
| `secondary` | `table` | — | Optional stacked second pill (`key`, `keyCode`, `label`, `warning`, `holdTime`, `canInteract`, `onSelect`, `event`, `serverEvent`) |
| `onSelect` | `function(ctx)` | — | Called when triggered (`ctx = { id, entity, bone, boneIdx, coords, distance, data, stateValue }`) |
| `event` / `serverEvent` | `string` | — | Optional local client or server event fired on trigger |

---

### 1. Fixed World Point or Zone (`AddPoint` / `AddZone`)
```lua
local id = exports.gem_interaction:AddPoint({
    coords       = vector3(71.2, 134.5, 79.1),
    label        = 'Grab Parcel',
    viewDist     = 5.0,
    interactDist = 2.0,
    holdTime     = 0,
    onSelect     = function(ctx)
        print('Interacted at', ctx.coords)
    end,
})

-- ox_target / qb-target style alias (`radius` sets `interactDist`)
local zoneId = exports.gem_interaction:AddZone({
    coords   = vector3(100.0, 200.0, 30.0),
    radius   = 2.2,
    viewDist = 5.5,
    label    = 'Open Stash',
    onSelect = function(ctx) exports['ewe-inventory']:OpenInventory('my_stash') end,
})
```

### 2. Entity or Bone Lock (`AddEntity` / `AddBone`)
```lua
-- Ped skeleton bones (automatically resolved via GetPedBoneIndex!)
local id = exports.gem_interaction:AddBone(npcPed, 'SKEL_Spine3', {
    label        = 'Talk to Nelson Strauser',
    viewDist     = 5.5,
    interactDist = 2.2,
    onSelect     = function(ctx) StartConversation(ctx.entity) end,
})

-- Local offset on any prop or vehicle
local trunkId = exports.gem_interaction:AddEntity(myVan, {
    offset       = vector3(0.0, -3.45, 0.30),
    label        = 'Load Parcel',
    priority     = 6,
    onSelect     = function(ctx) LoadIntoVan(ctx.entity) end,
})
```

### 3. Model Prop Scanner (`AddModel`)
```lua
exports.gem_interaction:AddModel({ `prop_till_01`, `prop_till_02` }, {
    label        = 'Empty Cash Register',
    offset       = vector3(0.0, 0.0, 0.25),
    viewDist     = 5.0,
    interactDist = 1.9,
    holdTime     = 1800,
    canInteract  = function(ctx) return IsPedArmed(PlayerPedId(), 4) end,
    onSelect     = function(ctx) TriggerServerEvent('robbery:crack', GetEntityCoords(ctx.entity)) end,
})
```

### 4. Networked State Bag Hook (`AddStateBag`) — Ideal for `ewe-inventory` & Stashes!
Automatically attaches only to networked entities carrying a specific state-bag key, passing `ctx.stateValue` to callbacks:
```lua
exports.gem_interaction:AddStateBag('eweDrop', {
    pools        = { 'CObject' },
    models       = { `prop_cs_cardbox_01` },
    offset       = vector3(0.0, 0.0, 0.16),
    viewDist     = 5.0,
    interactDist = 2.2,
    label        = 'Open Drop',
    onSelect     = function(ctx)
        exports['ewe-inventory']:OpenInventory(ctx.stateValue)
    end,
})
```

### 5. Global Object / Ped Predicates (`AddGlobalObject` / `AddGlobalPed`)
```lua
exports.gem_interaction:AddGlobalObject({
    filter   = function(obj) return GetEntityModel(obj) == `prop_atm_01` end,
    label    = 'Use ATM',
    onSelect = function(ctx) OpenATM(ctx.entity) end,
})

exports.gem_interaction:AddGlobalPed({
    filter   = function(ped) return not IsPedAPlayer(ped) and not IsEntityDead(ped) end,
    label    = 'Speak',
    onSelect = function(ctx) TalkToPed(ctx.entity) end,
})
```

### 6. Global Vehicle Bone Hooks (`AddVehicleBone`)
```lua
exports.gem_interaction:AddVehicleBone('door_dside_f', {
    label       = 'Break In - Smash Window',
    warning     = function(ctx) return HasAlarm(ctx.entity) end,
    canFocus    = function(ctx) return DidTryHandle(ctx.entity) end,
    onSelect    = function(ctx) SmashWindow(ctx.entity) end,
    secondary   = {
        key      = 'G',
        keyCode  = 47,
        label    = 'Use Slim Jim',
        onSelect = function(ctx) UseSlimJim(ctx.entity) end,
    },
})
```

### 7. Utility Exports & Events
- `exports.gem_interaction:GetFocused()` → `{ id, entity, coords, distance, stateValue } | nil`
- `exports.gem_interaction:AttachVehicle(veh)` / `DetachVehicle(veh)` / `IsVehicleAttached(veh)`
- `exports.gem_interaction:Update(id, patch)`
- `exports.gem_interaction:Remove(id)` / `RemoveByEntity(entity)` / `RemoveResource(resourceName)`
- `exports.gem_interaction:SetEnabled(bool)` / `IsEnabled()`
- Client event: `AddEventHandler('gem_interaction:vehicleDoorToggled', function(veh, doorIdx, isNowOpen) ... end)`
- Suppress default vehicle doors on a specific vehicle: `Entity(veh).state.gemNoDefaultDoors = true`
