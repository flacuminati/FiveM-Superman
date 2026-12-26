Config = {}

---------------------------------------------------------------------------
-- PERMISSIONS (checked only on the server). A player is allowed when ANY
-- enabled method matches. With nothing matching, access is denied.
---------------------------------------------------------------------------
Config.Permissions = {
    -- ESX groups (xPlayer.getGroup())
    esxGroups = { admin = true, superadmin = true, owner = true },

    -- FiveM ACE: add_ace group.hero superman.use allow
    ace = 'superman.use',

    -- Identifier whitelist: 'license:xxxx' or 'discord:1234'
    identifiers = {},

    discord = {
        enabled = false,
        -- 'bot' (built-in REST check), 'badger' (Badger_Discord_API), 'discordaceperms' (DiscordAcePerms)
        adapter = 'bot',
        roleIds = {},              -- e.g. { '123456789012345678' }
        -- Do NOT paste a token here; this file is also sent to clients.
        -- In server.cfg:  set superman_discord_token "..."   set superman_discord_guild "..."
        cacheTtl = 300,            -- seconds a role lookup is reused
        errorTtl = 30,             -- seconds a failed lookup is reused
        -- DiscordAcePerms maps roles to ACEs itself; this is the ACE it should grant
        acePermission = 'superman.discord',
    },

    recheckSeconds = 300,          -- re-validate active players this often (0 = never)
}

---------------------------------------------------------------------------
-- MULTIPLAYER SAFETY
---------------------------------------------------------------------------
Config.AllowGrabPlayers  = false
Config.AllowLaserPlayers = false
Config.AllowPunchPlayers = false
Config.AllowExplosions   = false
Config.AllowGore         = false   -- applies to NPCs only; players are never dismembered
Config.ExplosionsAdminOnly = true  -- only used when AllowExplosions is true
Config.AdminGroups = { admin = true, superadmin = true, owner = true }

---------------------------------------------------------------------------
-- SERVER LIMITS
---------------------------------------------------------------------------
Config.Limits = {
    maxDistance = { punch = 15.0, grab = 12.0, launch = 20.0, laser = 500.0, explosion = 500.0, hijack = 40.0, smash = 20.0 },
    -- rate limit per action: { count, windowSeconds }
    rate = {
        toggle = { 4, 5 }, punch = { 8, 1 }, grab = { 4, 2 }, launch = { 6, 2 }, laser = { 14, 1 },
        explosion = { 3, 1 }, hijack = { 3, 2 }, smash = { 8, 1 }, beam = { 14, 1 }, fire = { 8, 1 }, state = { 20, 2 }, sound = { 15, 1 },
    },
    syncRange = 150.0,             -- beams, fire and sounds go only to players this close
    maxViolations = 20,            -- within 60 s, then Config.DropOnViolations applies
    dropOnViolations = false,
}

Config.Webhook = {
    -- In server.cfg:  set superman_webhook "https://discord.com/api/webhooks/..."
    name = 'Superman audit',
    logToggles = true,
    logDenied = true,
}

---------------------------------------------------------------------------
-- GAMEPLAY (metres, m/s)
---------------------------------------------------------------------------
Config.Flight = {
    speed = 25.0, fastSpeed = 85.0, hyperSpeed = 220.0, topSpeed = 400.0, upSpeed = 18.0,
    collide = true,                -- false = fly through buildings
    doubleTapMs = 500,
    chargeSeconds = 3.2,
}
Config.Ground = { superJump = true, superSprint = true, runSpeed = 25.0 }
Config.Combat = { punchForce = 150.0, carForce = 600.0, throwSpeed = 70.0, lockRange = 300.0, explosionType = 0 }
Config.Laser = {
    range = 500.0,
    damagePerTick = 25,            -- NPCs, applied 10 times a second
    playerDamage = 8,              -- per server-approved tick when AllowLaserPlayers
    color = { 255, 40, 20 },
}
Config.Health = { superHp = 10000, regenDelayMs = 30000, regenPerSecond = 200 }

---------------------------------------------------------------------------
-- CLIENT BUDGETS
---------------------------------------------------------------------------
Config.Budget = {
    maxFires = 24,                 -- looped fire effects alive at once
    fireLifeMs = 14000,
    maxLights = 8,                 -- dynamic lights per frame
    scanMs = 150,                  -- ped / vehicle pool scan interval
    scanRange = 150.0,
    raycastMs = 0,                 -- 0 = the aim ray runs every frame while needed
}

---------------------------------------------------------------------------
-- KEYS (players can rebind in Settings > Key Bindings > FiveM)
---------------------------------------------------------------------------
Config.Keys = {
    powers   = { 'h', 'Superman: powers on / off' },
    menu     = { 'F7', 'Superman: menu' },
    fly      = { 'SPACE', 'Superman: take off (2 taps) / charge launch (hold)' },
    up       = { 'SPACE', 'Superman: fly up' },
    down     = { 'LCONTROL', 'Superman: fly down' },
    fast     = { 'LSHIFT', 'Superman: fast (tap again: faster)' },
    punch    = { 'MOUSE_LEFT', 'Superman: punch / throw', 'MOUSE_BUTTON' },
    grab     = { 'MOUSE_RIGHT', 'Superman: grab / let go', 'MOUSE_BUTTON' },
    lock     = { 'MOUSE_MIDDLE', 'Superman: lock on / let go', 'MOUSE_BUTTON' },
    heat     = { '1', 'Superman: heat vision (hold)' },
    heatNext = { '3', 'Superman: next laser type' },
    eyes     = { '2', 'Superman: glowing eyes' },
    vehicle  = { '5', 'Superman: driver out / get in' },
    freelook = { 'Z', 'Superman: look around freely' },
}

-- Custom clips converted to .ycd (none ship with this resource). See stream/README.md.
Config.CustomAnims = false

-- Flying poses that /smpose steps through in game (missing clips are skipped).
-- prone: the clip already lies flat on an upright ped.
Config.FlightPoses = {
    { dict = 'skydive@freefall', anim = 'free_forward', prone = true },
    { dict = 'skydive@base', anim = 'free_forward', prone = true },
    { dict = 'skydive@base', anim = 'free_idle', prone = true },
    { dict = 'swimming@first_person', anim = 'dive', prone = false },
    { dict = 'swimming@scuba', anim = 'swim', prone = true },
    { dict = 'swimming@swim', anim = 'recover_back_to_front', prone = true },
    { dict = 'anim@heists@heist_corona@single_team', anim = 'single_team_loop_boss', prone = false },
}

---------------------------------------------------------------------------
-- ANIMATIONS: looping pose per state (client/anim_enforcer.lua)
-- flag: 1 = loop, 49 = loop + upper body + keep control (aim and walk)
-- rate: playback speed. blendIn > 0, blendOut < 0.
-- pitchOffset / rollOffset / yawOffset: degrees added to the body in flight.
-- upperBodyOnly poses take the whole ped while airborne.
-- prone: the clip already lies flat on an upright ped.
-- fallbacks are tried in order when a clip is missing or will not play.
---------------------------------------------------------------------------
do
    local function clip(dict, anim, prone) return { dict = dict, anim = anim, prone = prone == true } end

    local HERO = clip('anim@heists@heist_corona@single_team', 'single_team_loop_boss')
    local STAND = clip('rcmjosh1', 'idle')
    local GLIDE = clip('skydive@base', 'free_forward', true)
    local DIVE = clip('skydive@freefall', 'free_forward', true)
    local FLOAT = clip('skydive@base', 'free_idle', true)
    local KNEEL = clip('amb@medic@standing@kneel@base', 'base')
    local TEND = clip('amb@medic@standing@tendtodead@base', 'base')
    local BOX = clip('anim@heists@box_carry@', 'idle')

    local function state(first, fallbacks, extra)
        local s = {
            dict = first.dict, anim = first.anim, prone = first.prone,
            flag = 1, rate = 1.0, blendIn = 4.0, blendOut = -4.0,
            pitchOffset = 0.0, rollOffset = 0.0, yawOffset = 0.0,
            upperBodyOnly = false, loop = true, fallbacks = fallbacks,
        }
        for k, v in pairs(extra or {}) do s[k] = v end
        return s
    end

    local upper = { upperBodyOnly = true, flag = 49 }

    Config.Animations = {
        takeoff      = state(HERO, { STAND }, { blendIn = 8.0 }),
        hover        = state(HERO, { STAND }),
        -- every moving state uses the same clip, so changing speed or leaning
        -- never restarts it (the body still banks and tilts)
        fly_slow     = state(DIVE, { GLIDE, FLOAT }, { rate = 0.8 }),
        fly_fast     = state(DIVE, { GLIDE, FLOAT }),
        fly_hyper    = state(DIVE, { GLIDE, FLOAT }, { rate = 1.3, blendIn = 6.0 }),
        brake        = state(HERO, { STAND }, { blendIn = 6.0 }),
        lean_left    = state(DIVE, { GLIDE, FLOAT }),
        lean_right   = state(DIVE, { GLIDE, FLOAT }),
        lean_up      = state(DIVE, { GLIDE, FLOAT }),
        lean_down    = state(DIVE, { GLIDE, FLOAT }),
        laser_ground = state(HERO, { STAND }, upper),
        laser_hover  = state(HERO, { STAND }),
        laser_fly    = state(HERO, { STAND }),
        -- upper body only so the legs keep running
        super_run    = state(clip(DIVE.dict, DIVE.anim), { HERO }, upper),
        land         = state(KNEEL, { TEND }, { blendIn = 8.0 }),
        stance       = state(HERO, { STAND }),
        charge       = state(KNEEL, { TEND }),
        carry        = state(clip('missfinale_c2mcs_1', 'fin_c2_mcs_1_camman'), { BOX }, upper),
        lift         = state(clip('anim@mp_rollarcoaster', 'hands_up_idle_a_player_one'),
                           { clip('random@mugging3', 'handsup_standing_base') }, upper),
        gentle       = state(BOX, { STAND }, upper),
        tackle       = state(DIVE, { GLIDE }),
        drag         = state(GLIDE, { clip('combat@drag_ped@', 'injured_drag_plyr') }),
    }
end
