Config = {}

-- Default distances (meters) if an interaction doesn't specify its own
Config.DefaultViewDist     = 4.6  -- Small white 'O' circle smoothly fades in within this range
Config.DefaultInteractDist = 1.9  -- Smoothly morphs into [E] Key Prompt within this range

-- Maximum simultaneous 3D world circles rendered on screen at once
Config.MaxVisiblePoints    = 12

-- Default interact key (38 = E)
Config.DefaultKeyCode      = 38
Config.DefaultKeyLabel     = 'E'

-- =============================================================================
-- SUBTLE LOOT GLOW SYSTEM (REPLACES IDLE 'O' CIRCLES AT EXTENDED RANGE)
-- =============================================================================
-- Pass `glow = true` (or `glow = { dist, mode, color, alpha, range, intensity }`)
-- to any gem_interaction entity/model/stateBag/global rule. Automatically hides
-- the idle 'O' dot so loot subtly catches the eye from across a cluttered room,
-- then pops the [E] prompt once close!
--   mode = 'sheen'   : clustered soft PBR sheen + subtle warm specular glint (Gen 9 + Legacy)
--   mode = 'glint'   : subtle specular glint only (lowest GPU cost)
--   mode = 'light'   : clustered soft PBR DrawLightWithRange only
--   mode = 'outline' : stateful SetEntityDrawOutline (Legacy GTA V; no-op on Gen 9 b180)
--   mode = 'both'    : outline + sheen combined
Config.GlowDefaultMode      = 'sheen'
Config.GlowDefaultDist      = 12.0              -- Extended notice distance (m)
Config.GlowOutlineColor     = { 255, 224, 150 } -- Soft warm gold rim
Config.GlowOutlineAlpha     = 65                -- Subtle alpha (0-255)
Config.GlowOutlineShader    = 0                 -- 0 = silhouette edge, 1 = soft inner rim
Config.GlowSheenColor       = { 255, 218, 138 } -- Warm amber-gold catch-light (distinct from ceiling lights)
Config.GlowSheenRange       = 0.46              -- Tight localized surface sheen (m)
Config.GlowSheenIntensity   = 0.28              -- Gentle sheen — zero blowout on white surfaces
Config.GlowClusterRadius    = 0.58              -- Merge adjacent sheen lights within 58cm into 1 soft pool
Config.GlowGlintColor       = { 255, 232, 168 } -- Warm soft specular highlight tint
Config.GlowGlintAlpha       = 130               -- Peak glint opacity (gently breathes ~30%-100% of this)
Config.GlowGlintSize        = 0.026             -- Crisp subtle glint size in normalized screen height
Config.GlowPulseSpeed       = 1.65              -- Gentle breathing speed (rad/s)
Config.GlowPulseDepth       = 0.24              -- +/- 24% gentle shimmer on sheen light
Config.MaxGlowLights        = 8                 -- Cap simultaneous clustered PBR sheen lights
Config.MaxGlowGlints        = 16                -- Cap simultaneous specular glints per frame
