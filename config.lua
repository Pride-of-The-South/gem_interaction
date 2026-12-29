Config = {}

-- Default distances (meters) if an interaction doesn't specify its own
Config.DefaultViewDist     = 4.6  -- Small white 'O' circle smoothly fades in within this range
Config.DefaultInteractDist = 1.9  -- Smoothly morphs into [E] Key Prompt within this range

-- Maximum simultaneous 3D world circles rendered on screen at once
Config.MaxVisiblePoints    = 12

-- Default interact key (38 = E)
Config.DefaultKeyCode      = 38
Config.DefaultKeyLabel     = 'E'

-- Built-in GTA 6 Vehicle Exterior Bone Interactions (trunks, rear van doors, hood)
-- Shows a small white 'O' circle pinned directly to trunks, hoods, and rear cargo doors
Config.EnableVehicleTrunkAndDoors = true
Config.VehicleViewDist            = 4.2
Config.VehicleInteractDist        = 1.85
Config.VehicleIncludeHood         = true  -- Attach 'O' circle to hood (bonnet) when standing at front
Config.VehicleIncludeSideDoors    = false -- Enable later when full GTA 6 vehicle door/seat system is built
