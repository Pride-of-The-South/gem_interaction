-- =============================================================================
-- gem_interaction :: Built-In EWE Inventory Placed Drop-Box Bridge
-- =============================================================================
-- Detects networked ground drops spawned by `ewe-inventory`:
--   Model:    `prop_cs_cardbox_01`
--   StateBag: `Entity(obj).state.eweDrop` = drop storage key
--
-- Pins a 0-latency GPU-locked white 'O' circle directly to each placed box
-- (decorative map cardboard boxes do NOT have `eweDrop` so they are ignored).
-- Smoothly morphs into [E] Open Drop when walking close and opens the drop via
-- `exports['ewe-inventory']:OpenInventory(dropKey)`.
-- =============================================================================

if not Config.EnableEweInventoryDrops then return end

GemInternal.AddStateBag('eweDrop', {
    id           = 'gem_ewe_inventory_drop',
    pools        = { 'CObject' },
    models       = { `prop_cs_cardbox_01` },
    offset       = vector3(0.0, 0.0, 0.16),
    viewDist     = Config.EweDropViewDist or 5.0,
    interactDist = Config.EweDropInteractDist or 2.2,
    priority     = 3,
    label        = 'Open Drop',
    canInteract  = function(ctx)
        return GetResourceState('ewe-inventory') == 'started'
            and not IsNuiFocused()
            and ctx.stateValue ~= nil
    end,
    onSelect     = function(ctx)
        if IsNuiFocused() or GetResourceState('ewe-inventory') ~= 'started' then return end
        local dropKey = ctx.stateValue
        if not dropKey then return end
        pcall(function()
            exports['ewe-inventory']:OpenInventory(dropKey)
        end)
    end,
})
