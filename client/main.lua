-- =============================================================================
-- gem_interaction :: Core 3D Bone & Prop World Interaction Engine (GTA 6 Style)
-- =============================================================================
-- Renders natively via SetDrawOrigin + Runtime TXD anti-aliased RGBA sprites
-- directly inside GTA V's 3D GPU render pass:
--   • ZERO NUI IPC latency — 100% welded to the 3D bone/prop even on fast pans!
--   • Smooth distance fade-in & fade-out as you approach and walk away.
--   • Single focused 'O' morphs cleanly into a frosted [E] pill (tap or hold).
-- =============================================================================

local TXD_NAME       = 'gem_interact_txd'
local GLINT_TXD_NAME = 'gem_interact_glow_txd'
local texturesReady = false
local glintTextureReady = false

local nextId = 0
local globalEnabled = true

-- Registries
local staticPoints   = {} -- [id] = entry (fixed vector3)
local entityPoints   = {} -- [id] = entry (entity + bone/offset)
local modelRules     = {} -- [id] = rule  (modelHash set -> auto-discovered props/peds)
local stateBagRules  = {} -- [id] = rule  (networked entity state bag key -> auto-discovered entities)
local predicateRules = {} -- [id] = rule  (global object/ped filter predicate -> auto-discovered entities)
local vehicleRules   = {} -- [id] = rule  (vehicle bone rules -> auto-discovered vehicles)

-- Auto-discovered live instances from modelRules, stateBagRules, predicateRules & vehicleRules
local modelInstances     = {} -- [ruleId] = { [entity] = instance }
local stateBagInstances  = {} -- [ruleId] = { [entity] = instance }
local predicateInstances = {} -- [ruleId] = { [entity] = instance }
local vehicleInstances   = {} -- [ruleId] = { [veh] = { [slotKey] = instance } }

-- Per-point smooth visual state (handles fade-in, fade-out, pop-in, and pulse)
local visState = {}

-- Input / Focus state
local focusedId        = nil
local focusedSnapshot  = nil
local holdPointId      = nil
local holdStartTime    = 0
local holdTriggered    = false
local lastTapTime      = 0
local secHoldPointId   = nil
local secHoldStartTime = 0
local secHoldTriggered = false
local lastSecTapTime   = 0

-- Cached vehicle model dimensions
local modelDimCache = {}

-- =============================================================================
-- RUNTIME TEXTURE DICTIONARY INIT (LOADED ONCE AT RESOURCE START)
-- =============================================================================
CreateThread(function()
    local txd = CreateRuntimeTxd(TXD_NAME)
    CreateRuntimeTextureFromImage(txd, 'circle_o',   'assets/circle_o.png')
    CreateRuntimeTextureFromImage(txd, 'key_circle', 'assets/key_circle.png')
    CreateRuntimeTextureFromImage(txd, 'pill_left',  'assets/pill_left.png')
    CreateRuntimeTextureFromImage(txd, 'pill_mid',   'assets/pill_mid.png')
    CreateRuntimeTextureFromImage(txd, 'pill_right', 'assets/pill_right.png')
    CreateRuntimeTextureFromImage(txd, 'ring_track', 'assets/ring_track.png')
    CreateRuntimeTextureFromImage(txd, 'ring_seg',   'assets/ring_seg.png')
    CreateRuntimeTextureFromImage(txd, 'warn_red',   'assets/warn_red.png')
    -- Dedicated runtime TXD for glow sprites (avoids FiveM's 8-texture pgDictionary cap on TXD_NAME!)
    local glintTxd = CreateRuntimeTxd(GLINT_TXD_NAME)
    local glintTex = CreateRuntimeTextureFromImage(glintTxd, 'loot_glint', 'assets/loot_glint.png')
    glintTextureReady = (glintTex ~= nil and glintTex ~= 0)
    texturesReady = true
end)

-- =============================================================================
-- INTERNAL HELPERS
-- =============================================================================
local function genId(prefix)
    nextId = nextId + 1
    return (prefix or 'gem') .. '_' .. nextId
end

-- Cross-resource FiveM export funcrefs are callable tables, not plain Lua 'function's!
local function isCallable(v)
    local t = type(v)
    if t == 'function' then return true end
    if t == 'table' then
        local mt = getmetatable(v)
        return mt ~= nil and mt.__call ~= nil
    end
    return false
end

local function safeCall(fn, ...)
    if not isCallable(fn) then return nil end
    local ok, res = pcall(fn, ...)
    if not ok then
        print(('^1[gem_interaction]^7 callback error: %s'):format(tostring(res)))
        return nil
    end
    return res
end

local function toModelHash(m)
    if type(m) == 'number' then return m end
    if type(m) == 'string' then return joaat(m) end
    return nil
end

local function getVehicleDims(veh)
    local mdl = GetEntityModel(veh)
    local cached = modelDimCache[mdl]
    if cached then return cached[1], cached[2] end
    local mn, mx = GetModelDimensions(mdl)
    modelDimCache[mdl] = { mn, mx }
    return mn, mx
end

local PED_BONE_IDS = {
    SKEL_Pelvis = 11816,
    SKEL_Spine0 = 23553,
    SKEL_Spine1 = 24816,
    SKEL_Spine2 = 24817,
    SKEL_Spine3 = 24818,
    SKEL_Neck_1 = 39317,
    SKEL_Head   = 31086,
    IK_Head     = 12844,
}

local function resolveBoneIndex(entity, boneSpec)
    if not boneSpec then return -1 end
    local isPed = IsEntityAPed(entity)

    local function lookupOne(b)
        if type(b) == 'number' then
            return isPed and GetPedBoneIndex(entity, b) or b
        elseif type(b) == 'string' then
            if isPed and PED_BONE_IDS[b] then
                return GetPedBoneIndex(entity, PED_BONE_IDS[b])
            end
            return GetEntityBoneIndexByName(entity, b)
        end
        return -1
    end

    if type(boneSpec) == 'table' then
        for i = 1, #boneSpec do
            local idx = lookupOne(boneSpec[i])
            if idx and idx ~= -1 then
                return idx, boneSpec[i]
            end
        end
        return -1
    end
    return lookupOne(boneSpec)
end

local function resolveEntityWorldPos(entity, boneIdx, offset)
    if boneIdx and boneIdx ~= -1 then
        local pos = GetWorldPositionOfEntityBone(entity, boneIdx)
        if pos and (pos.x ~= 0.0 or pos.y ~= 0.0 or pos.z ~= 0.0) then
            if offset and (offset.x ~= 0.0 or offset.y ~= 0.0 or offset.z ~= 0.0) then
                local fwd, right, up = GetEntityMatrix(entity)
                return vector3(
                    pos.x + right.x * offset.x + fwd.x * offset.y + up.x * offset.z,
                    pos.y + right.y * offset.x + fwd.y * offset.y + up.y * offset.z,
                    pos.z + right.z * offset.x + fwd.z * offset.y + up.z * offset.z
                )
            end
            return pos
        end
    end
    if offset then
        return GetOffsetFromEntityInWorldCoords(entity, offset.x, offset.y, offset.z)
    end
    return GetEntityCoords(entity)
end

local function normalizeGlowOptions(glow)
    if not glow then return nil end
    if glow == true then
        return {
            mode       = Config.GlowDefaultMode or 'sheen',
            dist       = Config.GlowDefaultDist or 12.0,
            color      = Config.GlowOutlineColor or { 255, 224, 150 },
            alpha      = Config.GlowOutlineAlpha or 65,
            shader     = Config.GlowOutlineShader or 0,
            sheenCol   = Config.GlowSheenColor or { 255, 218, 138 },
            range      = Config.GlowSheenRange or 0.46,
            intensity  = Config.GlowSheenIntensity or 0.28,
            glintCol   = Config.GlowGlintColor or { 255, 232, 168 },
            glintAlpha = Config.GlowGlintAlpha or 155,
            glintSize  = Config.GlowGlintSize or 0.022,
            pulse      = true,
        }
    end
    if type(glow) == 'table' then
        if glow.enabled == false then return nil end
        return {
            mode       = tostring(glow.mode or Config.GlowDefaultMode or 'sheen'),
            dist       = tonumber(glow.dist) or Config.GlowDefaultDist or 12.0,
            color      = type(glow.color) == 'table' and glow.color or (Config.GlowOutlineColor or { 255, 224, 150 }),
            alpha      = tonumber(glow.alpha) or Config.GlowOutlineAlpha or 65,
            shader     = tonumber(glow.shader) or Config.GlowOutlineShader or 0,
            sheenCol   = type(glow.sheenColor) == 'table' and glow.sheenColor or (type(glow.color) == 'table' and glow.color or (Config.GlowSheenColor or { 255, 218, 138 })),
            range      = tonumber(glow.range) or Config.GlowSheenRange or 0.46,
            intensity  = tonumber(glow.intensity) or Config.GlowSheenIntensity or 0.28,
            glintCol   = type(glow.glintColor) == 'table' and glow.glintColor or (type(glow.color) == 'table' and glow.color or (Config.GlowGlintColor or { 255, 232, 168 })),
            glintAlpha = tonumber(glow.glintAlpha) or Config.GlowGlintAlpha or 155,
            glintSize  = tonumber(glow.glintSize) or Config.GlowGlintSize or 0.022,
            pulse      = (glow.pulse ~= false),
        }
    end
    return nil
end

local function normalizeOptions(opts, ownerResource)
    opts = opts or {}
    local glowCfg = normalizeGlowOptions(opts.glow)
    local hideDot = (opts.hideIdleDot == true) or (glowCfg ~= nil and opts.hideIdleDot ~= false)
    return {
        resource       = ownerResource,
        label          = opts.label or 'Interact',
        key            = opts.key or Config.DefaultKeyLabel,
        keyCode        = opts.keyCode or Config.DefaultKeyCode,
        viewDist       = opts.viewDist or Config.DefaultViewDist,
        interactDist   = opts.interactDist or Config.DefaultInteractDist,
        holdTime       = opts.holdTime or 0,
        hintOnly       = opts.hintOnly or false,
        hideIdleDot    = hideDot,
        glow           = glowCfg,
        warning        = opts.warning or false,
        requireLos     = (opts.requireLos == true),
        secondary      = opts.secondary or nil,
        canFocus       = opts.canFocus,
        priority       = opts.priority or 0,
        allowInVehicle = opts.allowInVehicle or false,
        offset         = opts.offset and vector3(opts.offset.x or 0.0, opts.offset.y or 0.0, opts.offset.z or 0.0) or nil,
        bone           = opts.bone,
        canInteract    = opts.canInteract,
        onSelect       = opts.onSelect,
        event          = opts.event,
        serverEvent    = opts.serverEvent,
        data           = opts.data,
        getPos         = opts.getPos,
    }
end

-- =============================================================================
-- GPU-LOCKED NATIVE 3D SPRITE RENDERER (ZERO FRAME LATENCY!)
-- =============================================================================
local function drawCircleO(wx, wy, wz, scale, alpha01, aspect)
    local a = math.floor(math.max(0, math.min(255, alpha01 * 255)))
    if a <= 2 then return end
    local h = 0.0185 * scale
    local w = h / aspect

    SetDrawOrigin(wx, wy, wz, 0)
    DrawSprite(TXD_NAME, 'circle_o', 0.0, 0.0, w, h, 0.0, 255, 255, 255, a)
    ClearDrawOrigin()
end

local function drawPillAtOrigin(yOff, keyStr, labelStr, a, s, hintOnly, hasWarning, holdProg, isPulsing, aspect)
    local textScale = 0.295 * s

    -- Measure exact label width in screen space
    SetTextFont(4)
    SetTextScale(0.0, textScale)
    BeginTextCommandGetWidth('STRING')
    AddTextComponentSubstringPlayerName(labelStr)
    local textW = EndTextCommandGetWidth(true)

    local pillTexH = 0.043 * s
    local capW     = (pillTexH * 0.5) / aspect -- 64x128 cap texture
    local keyH     = 0.0275 * s
    local keyW     = keyH / aspect

    local warnH    = 0.0225 * s
    local warnW    = warnH / aspect
    local warnGap  = (0.0055 / aspect) * s
    local warnAdd  = hasWarning and (warnGap + warnW) or 0.0

    local padL     = (0.0045 / aspect) * s
    local gap      = (0.0065 / aspect) * s
    local padR     = (hasWarning and (0.0095 / aspect) or (0.0130 / aspect)) * s
    local innerW   = padL + keyW + gap + textW + warnAdd + padR

    -- Each cap sprite contains 50/64 = 0.78125 of dark pill body width
    local midW      = math.max(0.0005, innerW - (capW * 1.5625))
    local leftX     = -(midW * 0.5) - (capW * 0.5)
    local rightX    =  (midW * 0.5) + (capW * 0.5)
    local bodyHalfW =  (midW * 0.5) + (capW * 0.78125)

    local keyX   = -bodyHalfW + padL + (keyW * 0.5)
    local labelX = keyX + (keyW * 0.5) + gap

    -- 1. Seamless 3-slice frosted dark pill
    DrawSprite(TXD_NAME, 'pill_left',  leftX,  yOff, capW, pillTexH, 0.0, 255, 255, 255, a)
    DrawSprite(TXD_NAME, 'pill_mid',   0.0,    yOff, midW, pillTexH, 0.0, 255, 255, 255, a)
    DrawSprite(TXD_NAME, 'pill_right', rightX, yOff, capW, pillTexH, 0.0, 255, 255, 255, a)

    -- 2. Circular keycap badge
    local kr, kg, kb, ka = 255, 255, 255, a
    if isPulsing then
        kr, kg, kb = 242, 101, 34
    elseif hintOnly then
        kr, kg, kb, ka = 255, 255, 255, math.floor(a * 0.24)
    end
    DrawSprite(TXD_NAME, 'key_circle', keyX, yOff, keyW, keyH, 0.0, kr, kg, kb, ka)

    -- 3. Radial hold progress ring around keycap (if holdTime > 0)
    if holdProg and holdProg > 0.01 then
        local ringH = 0.0325 * s
        local ringW = ringH / aspect
        DrawSprite(TXD_NAME, 'ring_track', keyX, yOff, ringW, ringH, 0.0, 255, 255, 255, a)
        local segs = math.min(24, math.max(1, math.ceil(holdProg * 24)))
        for i = 0, segs - 1 do
            DrawSprite(TXD_NAME, 'ring_seg', keyX, yOff, ringW, ringH, i * 15.0, 255, 255, 255, a)
        end
    end

    -- 4. Key letter ('E', 'G', or '!') centered on circular keycap
    SetTextFont(4)
    SetTextScale(0.0, 0.275 * s)
    SetTextCentre(true)
    if isPulsing or hintOnly then
        SetTextColour(255, 255, 255, a)
    else
        SetTextColour(14, 16, 22, a)
    end
    BeginTextCommandDisplayText('STRING')
    AddTextComponentSubstringPlayerName(hintOnly and '!' or (keyStr or 'E'))
    EndTextCommandDisplayText(keyX, yOff - (0.0108 * s))

    -- 5. Crisp action label
    SetTextFont(4)
    SetTextScale(0.0, textScale)
    SetTextCentre(false)
    if hintOnly then
        SetTextColour(208, 214, 224, a)
    else
        SetTextColour(245, 247, 250, a)
    end
    SetTextDropShadow(1, 0, 0, 0, math.floor(a * 0.7))
    BeginTextCommandDisplayText('STRING')
    AddTextComponentSubstringPlayerName(labelStr)
    EndTextCommandDisplayText(labelX, yOff - (0.0116 * s))

    -- 6. Optional crisp red warning symbol (e.g. car alarm warning!)
    if hasWarning then
        local warnX = labelX + textW + warnGap + (warnW * 0.5)
        DrawSprite(TXD_NAME, 'warn_red', warnX, yOff, warnW, warnH, 0.0, 255, 255, 255, a)
    end
end

local function drawFocusedPill(wx, wy, wz, st, now, aspect)
    local a = math.floor(math.max(0, math.min(255, st.alpha * 255)))
    if a <= 2 then return end

    local isPulsing = (now < (st.pulseUntil or 0))
    local s = st.pop * (isPulsing and 0.93 or 1.0)

    SetDrawOrigin(wx, wy, wz, 0)
    drawPillAtOrigin(0.0, st.key, st.label or 'Interact', a, s, st.hintOnly, st.warning, st.hold, isPulsing, aspect)

    if st.secActive and st.secLabel then
        local secPulsing = (now < (st.secPulseUntil or 0))
        local ss = st.pop * (secPulsing and 0.93 or 0.96)
        drawPillAtOrigin(0.039 * st.pop, st.secKey or 'G', st.secLabel, a, ss, false, st.secWarning, st.secHold, secPulsing, aspect)
    end
    ClearDrawOrigin()
end

-- =============================================================================
-- PUBLIC EXPORT API
-- =============================================================================

--- Register a fixed 3D world point.
local function AddPoint(opts)
    if type(opts) ~= 'table' or not opts.coords then
        print('^1[gem_interaction]^7 AddPoint requires opts.coords')
        return nil
    end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    local id = opts.id or genId('pt')
    local entry = normalizeOptions(opts, owner)
    entry.id = id
    entry.kind = 'point'
    entry.coords = vector3(opts.coords.x, opts.coords.y, opts.coords.z)
    staticPoints[id] = entry
    return id
end

--- Register an interaction locked to an entity (prop, ped, or vehicle) with optional offset or bone.
local function AddEntity(entity, opts)
    if not entity or not DoesEntityExist(entity) then
        print('^1[gem_interaction]^7 AddEntity requires a valid existing entity')
        return nil
    end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    opts = opts or {}
    local id = opts.id or genId('ent')
    local entry = normalizeOptions(opts, owner)
    entry.id = id
    entry.kind = 'entity'
    entry.entity = entity
    entry.boneIdx = resolveBoneIndex(entity, opts.bone)
    entityPoints[id] = entry
    return id
end

--- Register an interaction locked directly to a specific bone (or fallback bone list) on an entity.
local function AddBone(entity, boneName, opts)
    opts = opts or {}
    opts.bone = boneName
    return AddEntity(entity, opts)
end

--- Auto-attach an interaction to EVERY nearby prop/ped matching model hash(es).
local function AddModel(models, opts)
    if not models then
        print('^1[gem_interaction]^7 AddModel requires a model hash/name or table of models')
        return nil
    end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    local id = (opts and opts.id) or genId('mdl')
    local hashSet = {}
    local count = 0

    if type(models) == 'table' then
        for _, m in ipairs(models) do
            local h = toModelHash(m)
            if h then hashSet[h] = true; count = count + 1 end
        end
    else
        local h = toModelHash(models)
        if h then hashSet[h] = true; count = count + 1 end
    end

    if count == 0 then return nil end

    local rule = normalizeOptions(opts, owner)
    rule.id = id
    rule.kind = 'model'
    rule.models = hashSet
    rule.scanPeds = opts and opts.scanPeds or false
    rule.scanDist = (opts and opts.scanDist) or math.max(12.0, rule.viewDist + 5.0)
    modelRules[id] = rule
    modelInstances[id] = {}
    return id
end

--- Auto-attach an interaction to specific bone(s) on EVERY nearby vehicle!
local function AddVehicleBone(bones, opts)
    if not bones then
        print('^1[gem_interaction]^7 AddVehicleBone requires bone name(s)')
        return nil
    end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    local id = (opts and opts.id) or genId('vbone')
    local boneList = (type(bones) == 'table') and bones or { bones }

    local rule = normalizeOptions(opts, owner)
    rule.id = id
    rule.kind = 'vbone'
    rule.bones = boneList
    rule.canAttach = opts and opts.canAttach
    rule.scanDist = (opts and opts.scanDist) or math.max(12.0, rule.viewDist + 5.0)
    vehicleRules[id] = rule
    vehicleInstances[id] = {}
    return id
end

local function buildModelHashSet(models)
    if not models then return nil end
    local hashSet = {}
    local count = 0
    if type(models) == 'table' then
        for _, m in ipairs(models) do
            local h = toModelHash(m)
            if h then hashSet[h] = true; count = count + 1 end
        end
    else
        local h = toModelHash(models)
        if h then hashSet[h] = true; count = count + 1 end
    end
    return count > 0 and hashSet or nil
end

--- Auto-attach an interaction to any nearby networked entity with Entity(ent).state[stateKey] ~= nil.
--- Passes `stateValue` inside `ctx` to callbacks (`canInteract`, `label`, `warning`, `onSelect`, `secondary`).
local function AddStateBag(stateKey, opts)
    if type(stateKey) ~= 'string' or stateKey == '' then
        print('^1[gem_interaction]^7 AddStateBag requires a non-empty stateKey string')
        return nil
    end
    opts = opts or {}
    local owner = GetInvokingResource() or GetCurrentResourceName()
    local id = opts.id or genId('sbag')
    local rule = normalizeOptions(opts, owner)
    rule.id = id
    rule.kind = 'statebag'
    rule.stateKey = stateKey
    rule.pools = (type(opts.pools) == 'table' and #opts.pools > 0) and opts.pools or { 'CObject' }
    rule.models = buildModelHashSet(opts.models or opts.model)
    rule.scanDist = opts.scanDist or math.max(12.0, rule.viewDist + 5.0)
    stateBagRules[id] = rule
    stateBagInstances[id] = {}
    return id
end

--- Convenience alias for AddPoint accepting `radius` -> `interactDist` (for ox_target / qb-target familiarity).
local function AddZone(opts)
    if type(opts) ~= 'table' or not opts.coords then
        print('^1[gem_interaction]^7 AddZone requires opts.coords')
        return nil
    end
    local copy = {}
    for k, v in pairs(opts) do copy[k] = v end
    if copy.radius and not copy.interactDist then
        copy.interactDist = copy.radius
    end
    return AddPoint(copy)
end

local function addGlobalPoolRule(poolName, opts)
    opts = opts or {}
    local owner = GetInvokingResource() or GetCurrentResourceName()
    local id = opts.id or genId(poolName == 'CPed' and 'gped' or 'gobj')
    local rule = normalizeOptions(opts, owner)
    rule.id = id
    rule.kind = 'predicate'
    rule.poolName = poolName
    rule.filter = opts.filter
    rule.models = buildModelHashSet(opts.models or opts.model)
    rule.scanDist = opts.scanDist or math.max(12.0, rule.viewDist + 5.0)
    predicateRules[id] = rule
    predicateInstances[id] = {}
    return id
end

--- Auto-attach an interaction to nearby CObject props passing optional `opts.filter(entity)` / `opts.models`.
local function AddGlobalObject(opts)
    return addGlobalPoolRule('CObject', opts)
end

--- Auto-attach an interaction to nearby CPed peds passing optional `opts.filter(entity)` / `opts.models`.
local function AddGlobalPed(opts)
    return addGlobalPoolRule('CPed', opts)
end

local function GetFocused()
    if not focusedSnapshot then return nil end
    return {
        id         = focusedSnapshot.id,
        entity     = focusedSnapshot.entity,
        coords     = focusedSnapshot.coords,
        distance   = focusedSnapshot.distance,
        stateValue = focusedSnapshot.stateValue,
    }
end

local function Update(id, patch)
    if not id or type(patch) ~= 'table' then return false end
    local entry = staticPoints[id] or entityPoints[id] or modelRules[id] or stateBagRules[id] or predicateRules[id] or vehicleRules[id]
    if not entry then return false end
    for k, v in pairs(patch) do
        if k == 'coords' and v then
            entry.coords = vector3(v.x, v.y, v.z)
        elseif k == 'offset' and v then
            entry.offset = vector3(v.x or 0.0, v.y or 0.0, v.z or 0.0)
        elseif k == 'glow' then
            entry.glow = normalizeGlowOptions(v)
        elseif k ~= 'id' and k ~= 'kind' and k ~= 'resource' then
            entry[k] = v
        end
    end
    if entry.kind == 'entity' and patch.bone and DoesEntityExist(entry.entity) then
        entry.boneIdx = resolveBoneIndex(entry.entity, patch.bone)
    end
    return true
end

local function Remove(id)
    if not id then return false end
    local removed = false
    if staticPoints[id] then staticPoints[id] = nil; removed = true end
    if entityPoints[id] then entityPoints[id] = nil; removed = true end
    if modelRules[id] then modelRules[id] = nil; modelInstances[id] = nil; removed = true end
    if stateBagRules[id] then stateBagRules[id] = nil; stateBagInstances[id] = nil; removed = true end
    if predicateRules[id] then predicateRules[id] = nil; predicateInstances[id] = nil; removed = true end
    if vehicleRules[id] then vehicleRules[id] = nil; vehicleInstances[id] = nil; removed = true end
    return removed
end

local function RemoveByEntity(entity)
    if not entity then return end
    for id, entry in pairs(entityPoints) do
        if entry.entity == entity then
            entityPoints[id] = nil
        end
    end
end

local function RemoveResource(resName)
    if not resName then return end
    for id, e in pairs(staticPoints)   do if e.resource == resName then staticPoints[id] = nil end end
    for id, e in pairs(entityPoints)   do if e.resource == resName then entityPoints[id] = nil end end
    for id, r in pairs(modelRules)     do if r.resource == resName then modelRules[id] = nil; modelInstances[id] = nil end end
    for id, r in pairs(stateBagRules)  do if r.resource == resName then stateBagRules[id] = nil; stateBagInstances[id] = nil end end
    for id, r in pairs(predicateRules) do if r.resource == resName then predicateRules[id] = nil; predicateInstances[id] = nil end end
    for id, r in pairs(vehicleRules)   do if r.resource == resName then vehicleRules[id] = nil; vehicleInstances[id] = nil end end
end

local function SetEnabled(state)
    globalEnabled = (state == true)
    if not globalEnabled then
        focusedId = nil
        focusedSnapshot = nil
        holdPointId = nil
        visState = {}
    end
end

local function IsEnabled()
    return globalEnabled
end

local blockedIds      = {} -- [promptOrRuleId] = { [ownerRes] = true }

local function isIdBlocked(id)
    local owners = id and blockedIds[id]
    return owners ~= nil and next(owners) ~= nil
end

local function SetIdBlocked(id, blocked)
    if type(id) ~= 'string' or id == '' then return false end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    if blocked then
        blockedIds[id] = blockedIds[id] or {}
        blockedIds[id][owner] = true
    elseif blockedIds[id] then
        blockedIds[id][owner] = nil
        if next(blockedIds[id]) == nil then
            blockedIds[id] = nil
        end
    end
    return true
end

local hiddenIdleDotIds     = {} -- [id] = { [ownerRes] = true }
local globalHideIdleOwners = {} -- [ownerRes] = true

local function isIdleDotHidden(id, entry)
    if next(globalHideIdleOwners) ~= nil then return true end
    if entry and entry.hideIdleDot == true then return true end
    return hiddenIdleDotIds[id] ~= nil
end

local outlinedEntities = {} -- [entity] = true (for guaranteed SetEntityDrawOutline cleanup)
local activeSheenList  = {} -- clustered PBR sheen lights nearby (empty -> Wait(400) = 0.00 ms!)
local activeGlintList  = {} -- per-item subtle 3D specular glints nearby

local function clearEntityOutline(ent)
    if ent and outlinedEntities[ent] then
        if DoesEntityExist(ent) then
            pcall(SetEntityDrawOutline, ent, false)
        end
        outlinedEntities[ent] = nil
    end
end

local function clearAllEntityOutlines()
    for ent in pairs(outlinedEntities) do
        if DoesEntityExist(ent) then
            pcall(SetEntityDrawOutline, ent, false)
        end
        outlinedEntities[ent] = nil
    end
    activeSheenList = {}
    activeGlintList = {}
end

local function SetGlow(id, glowOpts)
    return Update(id, { glow = glowOpts })
end

local function SetHideIdleDot(id, hidden)
    if type(id) ~= 'string' or id == '' then return false end
    local owner = GetInvokingResource() or GetCurrentResourceName()
    if hidden then
        hiddenIdleDotIds[id] = hiddenIdleDotIds[id] or {}
        hiddenIdleDotIds[id][owner] = true
    elseif hiddenIdleDotIds[id] then
        hiddenIdleDotIds[id][owner] = nil
        if next(hiddenIdleDotIds[id]) == nil then
            hiddenIdleDotIds[id] = nil
        end
    end
    return true
end

local function SetIdleDotsHidden(hidden)
    local owner = GetInvokingResource() or GetCurrentResourceName()
    if hidden then
        globalHideIdleOwners[owner] = true
    else
        globalHideIdleOwners[owner] = nil
    end
    return next(globalHideIdleOwners) ~= nil
end

local function clearBlockedByResource(owner)
    for id, owners in pairs(blockedIds) do
        owners[owner] = nil
        if next(owners) == nil then
            blockedIds[id] = nil
        end
    end
    for id, owners in pairs(hiddenIdleDotIds) do
        owners[owner] = nil
        if next(owners) == nil then
            hiddenIdleDotIds[id] = nil
        end
    end
    globalHideIdleOwners[owner] = nil
end

exports('AddPoint',          AddPoint)
exports('AddZone',           AddZone)
exports('AddEntity',         AddEntity)
exports('AddBone',           AddBone)
exports('AddModel',          AddModel)
exports('AddStateBag',       AddStateBag)
exports('AddGlobalObject',   AddGlobalObject)
exports('AddGlobalPed',      AddGlobalPed)
exports('AddVehicleBone',    AddVehicleBone)
exports('GetFocused',        GetFocused)
exports('Update',            Update)
exports('Remove',            Remove)
exports('RemoveByEntity',    RemoveByEntity)
exports('RemoveResource',    RemoveResource)
exports('SetEnabled',        SetEnabled)
exports('IsEnabled',         IsEnabled)
exports('SetIdBlocked',      SetIdBlocked)
exports('SetHideIdleDot',    SetHideIdleDot)
exports('SetIdleDotsHidden', SetIdleDotsHidden)
exports('AreIdleDotsHidden', function() return next(globalHideIdleOwners) ~= nil end)
exports('SetGlow',           SetGlow)

AddEventHandler('onResourceStop', function(stoppedRes)
    if stoppedRes == GetCurrentResourceName() then
        clearAllEntityOutlines()
        return
    end
    clearBlockedByResource(stoppedRes)
    RemoveResource(stoppedRes)
end)

-- =============================================================================
-- SUBTLE LOOT GLOW CONTROLLER (0.00 MS IDLE AWAY FROM GLOWING LOOT!)
-- =============================================================================
-- Scans registered GI entries with `glow` at ~3.5 Hz (280ms) to toggle stateful
-- `SetEntityDrawOutline` once on enter/exit and populate `activeSheenList` for
-- the nearest props. Render thread sleeps completely when `activeSheenList` is empty.
CreateThread(function()
    local outlineColorSet = false
    while true do
        Wait(280)
        if not globalEnabled then
            clearAllEntityOutlines()
            goto continue_glow_scan
        end

        local ped = PlayerPedId()
        if not ped or ped == 0 or not DoesEntityExist(ped) or IsPauseMenuActive() then
            clearAllEntityOutlines()
            goto continue_glow_scan
        end

        local pPos = GetEntityCoords(ped)
        local wantOutline = {}
        local sheenCandidates = {}
        local glintCandidates = {}

        local function considerGlow(id, entry, ent, pos)
            local g = entry and entry.glow
            if not g or isIdBlocked(id) then return end
            if not pos then return end
            local dist = #(pPos - pos)
            if dist > g.dist then return end

            if isCallable(entry.canInteract) then
                local ctx = { id = id, entity = ent, coords = pos, distance = dist, data = entry.data }
                if safeCall(entry.canInteract, ctx) ~= true then return end
            end

            local mode = g.mode
            if ent and ent ~= 0 and DoesEntityExist(ent) and (mode == 'outline' or mode == 'both') then
                wantOutline[ent] = g
            end
            if mode == 'sheen' or mode == 'light' or mode == 'both' then
                sheenCandidates[#sheenCandidates + 1] = {
                    pos       = pos,
                    r         = g.sheenCol[1] or 255,
                    g         = g.sheenCol[2] or 218,
                    b         = g.sheenCol[3] or 138,
                    range     = g.range,
                    intensity = g.intensity,
                    dist      = dist,
                    maxDist   = g.dist,
                    pulse     = g.pulse,
                }
            end
            if mode == 'sheen' or mode == 'glint' or mode == 'both' then
                -- Stable deterministic phase offset per item so nearby props twinkle organically, not in lockstep
                local phase = ((tonumber(ent) or 0) * 1.37 + pos.x * 2.13 + pos.y * 1.71) % 6.283
                glintCandidates[#glintCandidates + 1] = {
                    id      = id,
                    pos     = pos,
                    r       = g.glintCol[1] or 255,
                    g       = g.glintCol[2] or 232,
                    b       = g.glintCol[3] or 168,
                    alpha   = g.glintAlpha or 155,
                    size    = g.glintSize or 0.022,
                    dist    = dist,
                    maxDist = g.dist,
                    pulse   = g.pulse,
                    phase   = phase,
                }
            end
        end

        for id, entry in pairs(entityPoints) do
            if entry.glow and DoesEntityExist(entry.entity) then
                local pos = resolveEntityWorldPos(entry.entity, entry.boneIdx, entry.offset)
                considerGlow(id, entry, entry.entity, pos)
            end
        end
        for id, entry in pairs(staticPoints) do
            if entry.glow and entry.coords then
                considerGlow(id, entry, 0, entry.coords)
            end
        end
        for _, instMap in pairs(modelInstances) do
            for ent, inst in pairs(instMap) do
                if inst.rule.glow and DoesEntityExist(ent) then
                    considerGlow(inst.id, inst.rule, ent, resolveEntityWorldPos(ent, inst.boneIdx, inst.rule.offset))
                end
            end
        end
        for _, instMap in pairs(stateBagInstances) do
            for ent, inst in pairs(instMap) do
                if inst.rule.glow and DoesEntityExist(ent) then
                    considerGlow(inst.id, inst.rule, ent, resolveEntityWorldPos(ent, inst.boneIdx, inst.rule.offset))
                end
            end
        end
        for _, instMap in pairs(predicateInstances) do
            for ent, inst in pairs(instMap) do
                if inst.rule.glow and DoesEntityExist(ent) then
                    considerGlow(inst.id, inst.rule, ent, resolveEntityWorldPos(ent, inst.boneIdx, inst.rule.offset))
                end
            end
        end

        -- Remove outline from any entity no longer in range / removed / taken
        for ent in pairs(outlinedEntities) do
            if not wantOutline[ent] then
                clearEntityOutline(ent)
            end
        end

        -- Enable outline (stateful one-shot!) on newly in-range entities
        for ent, g in pairs(wantOutline) do
            if not outlinedEntities[ent] then
                if not outlineColorSet then
                    outlineColorSet = true
                    pcall(SetEntityDrawOutlineColor, g.color[1] or 255, g.color[2] or 232, g.color[3] or 175, g.alpha or 55)
                    pcall(SetEntityDrawOutlineShader, g.shader or 1)
                end
                pcall(SetEntityDrawOutline, ent, true)
                outlinedEntities[ent] = true
            end
        end

        -- Cluster nearby PBR sheen lights (prevents stacked blowout on tables & cuts GPU lights!)
        local clusterR = Config.GlowClusterRadius or 0.58
        local clustered = {}
        if #sheenCandidates > 1 then
            table.sort(sheenCandidates, function(a, b) return a.dist < b.dist end)
        end
        for i = 1, #sheenCandidates do
            local c = sheenCandidates[i]
            local merged = false
            for j = 1, #clustered do
                local cl = clustered[j]
                if #(cl.pos - c.pos) <= clusterR then
                    local n = cl.count + 1
                    cl.pos = (cl.pos * cl.count + c.pos) / n
                    cl.count = n
                    cl.range = math.min(0.68, math.max(cl.range, c.range) + 0.04)
                    cl.dist = math.min(cl.dist, c.dist)
                    merged = true
                    break
                end
            end
            if not merged then
                clustered[#clustered + 1] = {
                    pos       = c.pos,
                    r         = c.r,
                    g         = c.g,
                    b         = c.b,
                    range     = c.range,
                    intensity = c.intensity,
                    dist      = c.dist,
                    maxDist   = c.maxDist,
                    pulse     = c.pulse,
                    count     = 1,
                }
            end
        end

        local maxLights = Config.MaxGlowLights or 8
        if #clustered > maxLights then
            for i = #clustered, maxLights + 1, -1 do
                clustered[i] = nil
            end
        end
        activeSheenList = clustered

        -- Cap simultaneous subtle glints to nearest Config.MaxGlowGlints
        local maxGlints = Config.MaxGlowGlints or 16
        if #glintCandidates > maxGlints then
            table.sort(glintCandidates, function(a, b) return a.dist < b.dist end)
            for i = #glintCandidates, maxGlints + 1, -1 do
                glintCandidates[i] = nil
            end
        end
        activeGlintList = glintCandidates

        ::continue_glow_scan::
    end
end)

-- Per-frame subtle loot sheen & glint drawer: sleeps 400ms (0.00 ms) whenever no glowing loot is nearby!
CreateThread(function()
    while true do
        local sheens = activeSheenList
        local glints = activeGlintList
        if #sheens == 0 and #glints == 0 then
            Wait(400)
        else
            local t = GetGameTimer() * 0.001
            local pulseSpeed = Config.GlowPulseSpeed or 1.65
            local pulseDepth = Config.GlowPulseDepth or 0.24

            for i = 1, #sheens do
                local s = sheens[i]
                local fadeStart = s.maxDist * 0.72
                local distFade = 1.0
                if s.dist > fadeStart then
                    distFade = math.max(0.0, 1.0 - (s.dist - fadeStart) / math.max(0.5, s.maxDist - fadeStart))
                end
                local breathe = s.pulse and (1.0 + math.sin(t * pulseSpeed + i * 0.9) * pulseDepth) or 1.0
                local inten = s.intensity * distFade * breathe
                if inten > 0.02 then
                    DrawLightWithRange(s.pos.x, s.pos.y, s.pos.z + 0.09, s.r, s.g, s.b, s.range, inten)
                end
            end

            if texturesReady and glintTextureReady and #glints > 0 then
                local aspect = GetAspectRatio(false)
                for i = 1, #glints do
                    local gl = glints[i]
                    -- Hide glint on the item currently showing the [E] pill so there's zero visual clutter
                    if gl.id ~= focusedId then
                        local fadeStart = gl.maxDist * 0.72
                        local distFade = 1.0
                        if gl.dist > fadeStart then
                            distFade = math.max(0.0, 1.0 - (gl.dist - fadeStart) / math.max(0.5, gl.maxDist - fadeStart))
                        end
                        -- Smooth staggered shimmer wave (0.30 -> 1.00)
                        local wave = gl.pulse and (0.65 + 0.35 * math.sin(t * pulseSpeed + gl.phase)) or 0.85
                        local alpha = math.floor(gl.alpha * distFade * wave)
                        if alpha > 8 then
                            -- Gentle perspective shrink with distance so far loot stays crisp & delicate
                            local dScale = math.max(0.58, math.min(1.05, 1.08 - (gl.dist / math.max(4.0, gl.maxDist)) * 0.45))
                            local h = gl.size * dScale * (0.90 + 0.14 * wave)
                            local w = h / aspect
                            SetDrawOrigin(gl.pos.x, gl.pos.y, gl.pos.z + 0.06, 0)
                            DrawSprite(GLINT_TXD_NAME, 'loot_glint', 0.0, 0.0, w, h, 0.0, gl.r, gl.g, gl.b, alpha)
                            ClearDrawOrigin()
                        end
                    end
                end
            end
            Wait(0)
        end
    end
end)

-- =============================================================================
-- BACKGROUND POOL SCANNERS (MODELS, STATE BAGS, GLOBAL & VEHICLE BONES)
-- =============================================================================
CreateThread(function()
    while true do
        Wait(400)
        if not globalEnabled or (not next(stateBagRules) and not next(predicateRules)) then
            goto continue_dynamic
        end

        local ped = PlayerPedId()
        local pPos = GetEntityCoords(ped)
        local cachedPools = {}

        local function getCachedPool(poolName)
            local p = cachedPools[poolName]
            if not p then
                p = GetGamePool(poolName)
                cachedPools[poolName] = p
            end
            return p
        end

        -- 1. Networked Entity State Bag rules (e.g. Entity(obj).state.eweDrop)
        for ruleId, rule in pairs(stateBagRules) do
            local instMap = stateBagInstances[ruleId]
            if not instMap then instMap = {}; stateBagInstances[ruleId] = instMap end
            local seen = {}

            for pIdx = 1, #rule.pools do
                local pool = getCachedPool(rule.pools[pIdx])
                for i = 1, #pool do
                    local ent = pool[i]
                    if ent ~= ped and DoesEntityExist(ent) and NetworkGetEntityIsNetworked(ent) then
                        local mdlOk = (not rule.models) or (rule.models[GetEntityModel(ent)] == true)
                        if mdlOk then
                            local ePos = GetEntityCoords(ent)
                            if #(pPos - ePos) <= rule.scanDist then
                                local st = Entity(ent).state
                                local val = st and st[rule.stateKey] or nil
                                if val ~= nil then
                                    seen[ent] = true
                                    local existing = instMap[ent]
                                    if not existing then
                                        instMap[ent] = {
                                            id         = ruleId .. '_s_' .. ent,
                                            rule       = rule,
                                            entity     = ent,
                                            boneIdx    = resolveBoneIndex(ent, rule.bone),
                                            stateValue = val,
                                        }
                                    else
                                        existing.stateValue = val
                                    end
                                end
                            end
                        end
                    end
                end
            end

            for ent in pairs(instMap) do
                if not seen[ent] then
                    instMap[ent] = nil
                end
            end
        end

        -- 2. Global object / ped predicate rules
        for ruleId, rule in pairs(predicateRules) do
            local instMap = predicateInstances[ruleId]
            if not instMap then instMap = {}; predicateInstances[ruleId] = instMap end
            local seen = {}
            local pool = getCachedPool(rule.poolName)

            for i = 1, #pool do
                local ent = pool[i]
                if ent ~= ped and DoesEntityExist(ent) then
                    local mdlOk = (not rule.models) or (rule.models[GetEntityModel(ent)] == true)
                    if mdlOk then
                        local ePos = GetEntityCoords(ent)
                        if #(pPos - ePos) <= rule.scanDist then
                            local pass = true
                            if isCallable(rule.filter) then
                                pass = (safeCall(rule.filter, ent) == true)
                            end
                            if pass then
                                seen[ent] = true
                                if not instMap[ent] then
                                    instMap[ent] = {
                                        id      = ruleId .. '_p_' .. ent,
                                        rule    = rule,
                                        entity  = ent,
                                        boneIdx = resolveBoneIndex(ent, rule.bone),
                                    }
                                end
                            end
                        end
                    end
                end
            end

            for ent in pairs(instMap) do
                if not seen[ent] then
                    instMap[ent] = nil
                end
            end
        end

        ::continue_dynamic::
    end
end)

CreateThread(function()
    while true do
        Wait(450)
        if not globalEnabled or not next(modelRules) then
            goto continue_models
        end

        local ped = PlayerPedId()
        local pPos = GetEntityCoords(ped)

        local wantPeds = false
        for _, rule in pairs(modelRules) do
            if rule.scanPeds then wantPeds = true end
        end

        local pools = wantPeds and { GetGamePool('CObject'), GetGamePool('CPed') } or { GetGamePool('CObject') }

        for ruleId, rule in pairs(modelRules) do
            local instMap = modelInstances[ruleId]
            if not instMap then instMap = {}; modelInstances[ruleId] = instMap end
            local seen = {}

            for pIdx = 1, #pools do
                local pool = pools[pIdx]
                for i = 1, #pool do
                    local ent = pool[i]
                    if ent ~= ped and DoesEntityExist(ent) then
                        local mdl = GetEntityModel(ent)
                        if rule.models[mdl] then
                            local ePos = GetEntityCoords(ent)
                            if #(pPos - ePos) <= rule.scanDist then
                                seen[ent] = true
                                if not instMap[ent] then
                                    instMap[ent] = {
                                        id      = ruleId .. '_e_' .. ent,
                                        rule    = rule,
                                        entity  = ent,
                                        boneIdx = resolveBoneIndex(ent, rule.bone),
                                    }
                                end
                            end
                        end
                    end
                end
            end

            for ent in pairs(instMap) do
                if not seen[ent] then
                    instMap[ent] = nil
                end
            end
        end

        ::continue_models::
    end
end)

CreateThread(function()
    while true do
        Wait(350)
        if not globalEnabled or not next(vehicleRules) then
            goto continue_vehicles
        end

        local ped = PlayerPedId()
        local pPos = GetEntityCoords(ped)
        local vehPool = GetGamePool('CVehicle')

        for ruleId, rule in pairs(vehicleRules) do
            local vehMap = vehicleInstances[ruleId]
            if not vehMap then vehMap = {}; vehicleInstances[ruleId] = vehMap end
            local seenVeh = {}

            for i = 1, #vehPool do
                local veh = vehPool[i]
                if DoesEntityExist(veh) and not IsEntityDead(veh) then
                    local vPos = GetEntityCoords(veh)
                    if #(pPos - vPos) <= rule.scanDist then
                        seenVeh[veh] = true
                        if not vehMap[veh] or not next(vehMap[veh]) then
                            local slots = {}
                            for bIdx = 1, #rule.bones do
                                local bName = rule.bones[bIdx]
                                local boneId = (type(bName) == 'number') and bName or GetEntityBoneIndexByName(veh, bName)
                                local okAttach = true
                                if isCallable(rule.canAttach) then
                                    okAttach = (safeCall(rule.canAttach, veh, bName, boneId) == true)
                                else
                                    okAttach = (boneId ~= -1)
                                end
                                if okAttach then
                                    slots[bName] = {
                                        id       = ruleId .. '_v_' .. veh .. '_' .. tostring(bName),
                                        rule     = rule,
                                        entity   = veh,
                                        boneName = bName,
                                        boneIdx  = boneId,
                                    }
                                end
                            end
                            if next(slots) then
                                vehMap[veh] = slots
                            end
                        end
                    end
                end
            end

            for veh in pairs(vehMap) do
                if not seenVeh[veh] or not DoesEntityExist(veh) or IsEntityDead(veh) then
                    vehMap[veh] = nil
                end
            end
        end

        ::continue_vehicles::
    end
end)

-- =============================================================================
-- MAIN 0-LATENCY GPU-LOCKED RENDER & INTERACTION LOOP
-- =============================================================================
local function triggerAction(cand, actionDef, isSecondary)
    local st = visState[cand.id]
    if st then
        if isSecondary then
            st.secPulseUntil = GetGameTimer() + 160
        else
            st.pulseUntil = GetGameTimer() + 160
        end
    end

    local ctx = {
        id         = cand.id,
        entity     = cand.entity,
        bone       = cand.boneName or cand.entry.bone,
        boneIdx    = cand.boneIdx,
        coords     = cand.worldPos,
        distance   = cand.dist,
        data       = cand.entry.data,
        stateValue = cand.stateValue,
    }

    if isCallable(actionDef.onSelect) then
        safeCall(actionDef.onSelect, ctx)
    end
    if actionDef.event then
        TriggerEvent(actionDef.event, ctx)
    end
    if actionDef.serverEvent then
        TriggerServerEvent(actionDef.serverEvent, {
            id         = cand.id,
            coords     = cand.worldPos,
            bone       = ctx.bone,
            data       = cand.entry.data,
            stateValue = cand.stateValue,
        })
    end
end

local function hasAnyRegistered()
    if next(staticPoints) then return true end
    if next(entityPoints) then return true end
    for _, m in pairs(modelInstances)     do if next(m) then return true end end
    for _, s in pairs(stateBagInstances)  do if next(s) then return true end end
    for _, p in pairs(predicateInstances) do if next(p) then return true end end
    for _, v in pairs(vehicleInstances)   do if next(v) then return true end end
    return false
end

local losCache = {} -- [id] = { at = ms, clear = bool }

local function camRotToDir(rot)
    local rx = math.rad(rot.x)
    local rz = math.rad(rot.z)
    local cosX = math.abs(math.cos(rx))
    return vector3(-math.sin(rz) * cosX, math.cos(rz) * cosX, math.sin(rx))
end

CreateThread(function()
    while true do
        local ped = PlayerPedId()
        local shouldHide = (not texturesReady)
            or (not globalEnabled)
            or IsPauseMenuActive()
            or IsNuiFocused()
            or IsPlayerDead(PlayerId())
            or IsScreenFadedOut()
            or (not hasAnyRegistered() and not next(visState))

        if shouldHide then
            focusedId = nil
            focusedSnapshot = nil
            holdPointId = nil
            holdStartTime = 0
            visState = {}
            Wait(250)
            goto continue_frame
        end

        local pPos = GetEntityCoords(ped)
        local camPos = GetGameplayCamCoord()
        local camDir = camRotToDir(GetGameplayCamRot(2))
        local aspect = GetAspectRatio(false)
        local frameNow = GetGameTimer()
        local inVehicle = IsPedInAnyVehicle(ped, false)
        local candidates = {}

        local function evaluateCandidate(id, entry, worldPos, entity, boneName, boneIdx, stateValue)
            if not worldPos then return end
            if isIdBlocked(id) or (entry.id and isIdBlocked(entry.id)) then return end
            if inVehicle and not entry.allowInVehicle then return end

            local dist = #(pPos - worldPos)
            if dist > entry.viewDist then return end

            local onScreen, sx, sy = World3dToScreen2d(worldPos.x, worldPos.y, worldPos.z)
            if not onScreen then return end
            if sx < 0.02 or sx > 0.98 or sy < 0.02 or sy > 0.98 then return end

            local ctx = {
                id         = id,
                entity     = entity,
                bone       = boneName or entry.bone,
                boneIdx    = boneIdx,
                coords     = worldPos,
                distance   = dist,
                data       = entry.data,
                stateValue = stateValue,
            }

            if isCallable(entry.canInteract) then
                if safeCall(entry.canInteract, ctx) ~= true then
                    return
                end
            end

            -- Cached wall-occlusion LOS check (world geometry flag 1 only; hides dots behind walls!)
            if entry.requireLos then
                local cached = losCache[id]
                if not cached or (frameNow - cached.at) >= 150 then
                    local ray = StartShapeTestRay(camPos.x, camPos.y, camPos.z, worldPos.x, worldPos.y, worldPos.z, 1, ped, 0)
                    local _, hit, hitCoords = GetShapeTestResult(ray)
                    local clear = true
                    if hit == 1 and #(hitCoords - worldPos) > 0.30 then
                        clear = false
                    end
                    cached = { at = frameNow, clear = clear }
                    losCache[id] = cached
                end
                if not cached.clear then
                    return
                end
            end

            -- Smooth distance-driven scale growth + smoothstep fade-in / fade-out!
            local span = math.max(0.4, entry.viewDist - entry.interactDist)
            local closeness = math.max(0.0, math.min(1.0, 1.0 - ((dist - entry.interactDist) / span)))
            local scale = 0.72 + (closeness * 0.40)

            local fadeZone = math.min(span, math.max(1.1, span * 0.65))
            local rawAlpha = math.max(0.0, math.min(1.0, (entry.viewDist - dist) / fadeZone))
            local alpha = rawAlpha * rawAlpha * (3.0 - 2.0 * rawAlpha)

            -- Aspect-corrected screen distance from crosshair + true 3D camera ray alignment
            local dx = (sx - 0.5) * aspect
            local dy = sy - 0.5
            local screenDist = math.sqrt(dx * dx + dy * dy)

            local toWorld = worldPos - camPos
            local toLen = #toWorld
            local camDot = (toLen > 0.01)
                and ((camDir.x * toWorld.x + camDir.y * toWorld.y + camDir.z * toWorld.z) / toLen)
                or 1.0
            local angleMiss = math.max(0.0, 1.0 - camDot)

            -- Priority acts as a clean tie-breaker (preserves 0.01 > 0.00 at identical coords)
            -- without overpowering camera aim when multiple interactions are close together.
            local prioBonus = math.max(-0.08, math.min(0.08, (entry.priority or 0) * 0.012))
            if (entry.priority or 0) > 0 and prioBonus < 0.004 then
                prioBonus = 0.004
            end
            local stickiness = (id == focusedId) and 0.045 or 0.0

            local allowFocus = true
            if isCallable(entry.canFocus) then
                allowFocus = (safeCall(entry.canFocus, ctx) == true)
            elseif entry.canFocus == false then
                allowFocus = false
            end

            candidates[#candidates + 1] = {
                id         = id,
                entry      = entry,
                entity     = entity,
                boneName   = boneName,
                boneIdx    = boneIdx,
                stateValue = stateValue,
                worldPos   = worldPos,
                dist       = dist,
                scale      = scale,
                alpha      = alpha,
                inRange    = allowFocus and (dist <= entry.interactDist),
                screenDist = screenDist,
                score      = (screenDist * 3.6) + (angleMiss * 4.5) + (dist * 0.12) - prioBonus - stickiness,
            }
        end

        -- 1. Static world points
        for id, entry in pairs(staticPoints) do
            evaluateCandidate(id, entry, entry.coords, nil, nil, nil, nil)
        end

        -- 2. Entity / bone points
        for id, entry in pairs(entityPoints) do
            if DoesEntityExist(entry.entity) then
                local pos = isCallable(entry.getPos)
                    and safeCall(entry.getPos, entry.entity, entry.bone, entry.boneIdx)
                    or resolveEntityWorldPos(entry.entity, entry.boneIdx, entry.offset)
                evaluateCandidate(id, entry, pos, entry.entity, entry.bone, entry.boneIdx, nil)
            else
                entityPoints[id] = nil
            end
        end

        -- 3. Auto-discovered model props
        for _, instMap in pairs(modelInstances) do
            for ent, inst in pairs(instMap) do
                if DoesEntityExist(ent) then
                    local rule = inst.rule
                    local pos = isCallable(rule.getPos)
                        and safeCall(rule.getPos, ent, rule.bone, inst.boneIdx)
                        or resolveEntityWorldPos(ent, inst.boneIdx, rule.offset)
                    evaluateCandidate(inst.id, rule, pos, ent, rule.bone, inst.boneIdx, nil)
                end
            end
        end

        -- 3b. Auto-discovered networked state-bag entities (e.g. ewe-inventory drop boxes)
        for _, instMap in pairs(stateBagInstances) do
            for ent, inst in pairs(instMap) do
                if DoesEntityExist(ent) then
                    local rule = inst.rule
                    local pos = isCallable(rule.getPos)
                        and safeCall(rule.getPos, ent, rule.bone, inst.boneIdx)
                        or resolveEntityWorldPos(ent, inst.boneIdx, rule.offset)
                    evaluateCandidate(inst.id, rule, pos, ent, rule.bone, inst.boneIdx, inst.stateValue)
                end
            end
        end

        -- 3c. Auto-discovered global object / ped predicate instances
        for _, instMap in pairs(predicateInstances) do
            for ent, inst in pairs(instMap) do
                if DoesEntityExist(ent) then
                    local rule = inst.rule
                    local pos = isCallable(rule.getPos)
                        and safeCall(rule.getPos, ent, rule.bone, inst.boneIdx)
                        or resolveEntityWorldPos(ent, inst.boneIdx, rule.offset)
                    evaluateCandidate(inst.id, rule, pos, ent, rule.bone, inst.boneIdx, nil)
                end
            end
        end

        -- 4. Auto-discovered vehicle bones (rear doors, trunks, hoods)
        for _, vehMap in pairs(vehicleInstances) do
            for veh, slots in pairs(vehMap) do
                if DoesEntityExist(veh) and not IsEntityDead(veh) then
                    local minDim, maxDim = getVehicleDims(veh)
                    for _, inst in pairs(slots) do
                        local rule = inst.rule
                        local pos = isCallable(rule.getPos)
                            and safeCall(rule.getPos, veh, inst.boneName, inst.boneIdx, minDim, maxDim)
                            or resolveEntityWorldPos(veh, inst.boneIdx, rule.offset)
                        evaluateCandidate(inst.id, rule, pos, veh, inst.boneName, inst.boneIdx, nil)
                    end
                end
            end
        end

        if #candidates == 0 and not next(visState) then
            focusedId = nil
            focusedSnapshot = nil
            holdPointId = nil
            holdStartTime = 0
            losCache = {}
            Wait(120)
            goto continue_frame
        end

        -- Cap simultaneous visible points (keeps SetDrawOrigin well below GTA's 32/frame limit)
        table.sort(candidates, function(a, b) return a.dist < b.dist end)
        if #candidates > Config.MaxVisiblePoints then
            for i = #candidates, Config.MaxVisiblePoints + 1, -1 do
                candidates[i] = nil
            end
        end

        -- Pick the SINGLE best focused point among in-range candidates
        local bestFocused = nil
        for i = 1, #candidates do
            local c = candidates[i]
            if c.inRange then
                if not bestFocused then
                    bestFocused = c
                else
                    local cHint = c.entry.hintOnly and 1 or 0
                    local bHint = bestFocused.entry.hintOnly and 1 or 0
                    if cHint < bHint or (cHint == bHint and c.score < bestFocused.score) then
                        bestFocused = c
                    end
                end
            end
        end

        focusedId = bestFocused and bestFocused.id or nil
        local holdProgress = 0.0
        local secHoldProgress = 0.0
        local secActive = false
        local now = GetGameTimer()

        -- Evaluate whether focused point has an active stacked secondary action
        local focusedCtx = nil
        if bestFocused then
            focusedCtx = {
                id         = bestFocused.id,
                entity     = bestFocused.entity,
                bone       = bestFocused.boneName or bestFocused.entry.bone,
                boneIdx    = bestFocused.boneIdx,
                coords     = bestFocused.worldPos,
                distance   = bestFocused.dist,
                data       = bestFocused.entry.data,
                stateValue = bestFocused.stateValue,
            }
            focusedSnapshot = focusedCtx
            local sec = bestFocused.entry.secondary
            if type(sec) == 'table' then
                if isCallable(sec.canInteract) then
                    secActive = (safeCall(sec.canInteract, focusedCtx) == true)
                else
                    secActive = true
                end
            end
        else
            focusedSnapshot = nil
        end

        -- Primary Tap or Hold input on the single focused point
        if bestFocused and not bestFocused.entry.hintOnly then
            local keyCode = bestFocused.entry.keyCode or Config.DefaultKeyCode
            local holdTime = bestFocused.entry.holdTime or 0

            if holdTime > 0 then
                if IsControlPressed(0, keyCode) then
                    if holdPointId ~= bestFocused.id then
                        holdPointId = bestFocused.id
                        holdStartTime = now
                        holdTriggered = false
                    end
                    if not holdTriggered then
                        holdProgress = math.min(1.0, (now - holdStartTime) / holdTime)
                        if holdProgress >= 1.0 then
                            holdTriggered = true
                            triggerAction(bestFocused, bestFocused.entry, false)
                        end
                    end
                else
                    holdPointId = nil
                    holdStartTime = 0
                    holdTriggered = false
                end
            else
                holdPointId = nil
                holdStartTime = 0
                holdTriggered = false
                if IsControlJustReleased(0, keyCode) and (now - lastTapTime) > 200 then
                    lastTapTime = now
                    triggerAction(bestFocused, bestFocused.entry, false)
                end
            end
        else
            holdPointId = nil
            holdStartTime = 0
            holdTriggered = false
        end

        -- Secondary Tap or Hold input (e.g. [G] Use Slim Jim stacked under [E] Smash Window!)
        if bestFocused and secActive then
            local sec = bestFocused.entry.secondary
            local secKeyCode = sec.keyCode or 47 -- G
            local secHoldTime = sec.holdTime or 0

            if secHoldTime > 0 then
                if IsControlPressed(0, secKeyCode) then
                    if secHoldPointId ~= bestFocused.id then
                        secHoldPointId = bestFocused.id
                        secHoldStartTime = now
                        secHoldTriggered = false
                    end
                    if not secHoldTriggered then
                        secHoldProgress = math.min(1.0, (now - secHoldStartTime) / secHoldTime)
                        if secHoldProgress >= 1.0 then
                            secHoldTriggered = true
                            triggerAction(bestFocused, sec, true)
                        end
                    end
                else
                    secHoldPointId = nil
                    secHoldStartTime = 0
                    secHoldTriggered = false
                end
            else
                secHoldPointId = nil
                secHoldStartTime = 0
                secHoldTriggered = false
                if IsControlJustReleased(0, secKeyCode) and (now - lastSecTapTime) > 200 then
                    lastSecTapTime = now
                    triggerAction(bestFocused, sec, true)
                end
            end
        else
            secHoldPointId = nil
            secHoldStartTime = 0
            secHoldTriggered = false
        end

        -- Frame-rate-independent smoothing for fades & pop-in
        local dt = math.min(0.05, GetFrameTime())
        local fadeLerp = math.min(1.0, dt * 11.0)
        local popLerp  = math.min(1.0, dt * 16.0)
        local aspect   = GetAspectRatio(false)
        local seenNow  = {}

        -- 1. Update & draw all active points (draw non-focused 'O's first, focused '[E]' pill last on top!)
        local drawQueue = {}
        for i = 1, #candidates do
            local c = candidates[i]
            local isFocused = (bestFocused == c)
            seenNow[c.id] = true

            local st = visState[c.id]
            if not st then
                st = {
                    alpha      = 0.0,
                    scale      = c.scale,
                    pop        = 0.78,
                    wasFocused = false,
                    pulseUntil = 0,
                }
                visState[c.id] = st
            end

            local hideDot = isIdleDotHidden(c.id, c.entry)
            local targetAlpha = isFocused and 1.0 or (hideDot and 0.0 or c.alpha)
            st.alpha = st.alpha + (targetAlpha - st.alpha) * fadeLerp
            st.scale = st.scale + (c.scale - st.scale) * fadeLerp
            st.worldPos = c.worldPos
            st.key = c.entry.key
            st.hintOnly = c.entry.hintOnly
            st.hideIdleDot = hideDot

            if isFocused then
                if not st.wasFocused then
                    st.pop = 0.78
                    st.wasFocused = true
                end
                st.pop = st.pop + (1.0 - st.pop) * popLerp

                if isCallable(c.entry.label) then
                    st.label = safeCall(c.entry.label, focusedCtx) or 'Interact'
                else
                    st.label = c.entry.label
                end

                if isCallable(c.entry.warning) then
                    st.warning = (safeCall(c.entry.warning, focusedCtx) == true)
                else
                    st.warning = (c.entry.warning == true)
                end
                st.hold = holdProgress

                st.secActive = secActive
                if secActive then
                    local sec = c.entry.secondary
                    st.secKey = sec.key or 'G'
                    if isCallable(sec.label) then
                        st.secLabel = safeCall(sec.label, focusedCtx) or 'Action'
                    else
                        st.secLabel = sec.label
                    end
                    if isCallable(sec.warning) then
                        st.secWarning = (safeCall(sec.warning, focusedCtx) == true)
                    else
                        st.secWarning = (sec.warning == true)
                    end
                    st.secHold = secHoldProgress
                else
                    st.secHold = 0.0
                end
            else
                st.wasFocused = false
                st.hold = 0.0
                st.secActive = false
                st.secHold = 0.0
            end

            drawQueue[#drawQueue + 1] = { st = st, isFocused = isFocused }
        end

        -- 2. Smoothly fade out any recently exited points instead of snapping off
        local fadeOutCount = 0
        for id, st in pairs(visState) do
            if not seenNow[id] then
                st.alpha = st.alpha + (0.0 - st.alpha) * (fadeLerp * 1.15)
                if st.alpha <= 0.015 or fadeOutCount >= 6 then
                    visState[id] = nil
                else
                    fadeOutCount = fadeOutCount + 1
                    if not st.hideIdleDot then
                        local wp = st.worldPos
                        drawCircleO(wp.x, wp.y, wp.z, st.scale, st.alpha, aspect)
                    end
                end
            end
        end

        -- 3. Draw active 'O' circles first
        local focusedDraw = nil
        for i = 1, #drawQueue do
            local item = drawQueue[i]
            if item.isFocused then
                focusedDraw = item.st
            elseif not item.st.hideIdleDot then
                local st = item.st
                local wp = st.worldPos
                drawCircleO(wp.x, wp.y, wp.z, st.scale, st.alpha, aspect)
            end
        end

        -- 4. Draw single focused [E] pill (and optional stacked secondary pill) last on top
        if focusedDraw then
            local wp = focusedDraw.worldPos
            drawFocusedPill(wp.x, wp.y, wp.z, focusedDraw, now, aspect)
        end

        Wait(0)

        ::continue_frame::
    end
end)
