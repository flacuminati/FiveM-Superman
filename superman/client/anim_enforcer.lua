-- Looping poses for the local ped, one-shot clips for any ped, and the watchdog
-- that keeps the wanted pose alive. Clips come from Config.Animations; a custom
-- "superman_<state>" dictionary wins when Config.CustomAnims is on and streamed.
-- No thread of its own: the watchdog runs from the powered tick.
local M = {}
SM.anim = M
local O = {}
SM.orient = O

local CHECK_MS = 50
local BLEND_MS = 250            -- a fresh task is not judged before this
local FROZEN_MS = 250
local LOAD_MS = 1500            -- a dictionary slower than this is passed over
local MIN_LOOP = 0.2            -- shorter clips are still poses; their phase proves nothing

local ALIAS = { move = 'fly_slow', fast = 'fly_fast', hyper = 'fly_hyper', launch = 'takeoff' }
local CUSTOM_OLD = { fly_slow = 'move', fly_fast = 'fast', fly_hyper = 'hyper', takeoff = 'launch',
    laser_ground = 'laser', laser_hover = 'laser', laser_fly = 'laser' }
-- tried after a state's own list, so a looping state is never left without a pose
local LAST_RESORT = { { dict = 'rcmjosh1', anim = 'idle' } }

local function c(dict, anim) return { dict = dict, anim = anim } end
local VARI = 'melee@unarmed@streamed_variations'
local CORE = 'melee@unarmed@streamed_core'
local STEALTH = 'melee@unarmed@streamed_stealth'

local ONCE = {
    punch1   = { c(CORE, 'heavy_punch_a'), c(VARI, 'plyr_takedown_front_backhand') },
    punch2   = { c(CORE, 'heavy_punch_b'), c(VARI, 'plyr_takedown_front_slap') },
    punch3   = { c(CORE, 'heavy_punch_c'), c(VARI, 'plyr_takedown_front_elbow') },
    uppercut = { c(VARI, 'plyr_takedown_front_uppercut'), c(VARI, 'plyr_takedown_front_elbow') },
    throw    = { c('weapons@projectile@', 'throw_m_fb_stand'), c(VARI, 'plyr_takedown_front_backhand') },
    throwCar = { c('anim@heists@narcotics@trash', 'throw_b'), c(VARI, 'plyr_takedown_front_backhand') },
    snap     = { c(STEALTH, 'plyr_stealth_kill_unarmed_non_lethal_a'), c(VARI, 'plyr_takedown_front_elbow') },
    snapped  = { c(STEALTH, 'victim_stealth_kill_unarmed_non_lethal_a'), c('dead', 'dead_a') },
    jab      = { c(CORE, 'light_punch_a'), c(VARI, 'plyr_takedown_front_slap') },
    jabbed   = { c(VARI, 'victim_takedown_front_slap'), c('combat@damage@writhe', 'writhe_loop') },
    held     = { c('random@arrests@busted', 'idle_a'), c('mp_arresting', 'idle') },
    slap     = { c(VARI, 'plyr_takedown_front_slap'), c(VARI, 'plyr_takedown_front_backhand') },
}

local UPPER_ONCE = { punch1 = true, punch2 = true, punch3 = true, uppercut = true, throw = true, throwCar = true, jab = true, slap = true }

local current               -- wanted looping state
local shown                 -- the looping clip we last issued on the local ped
local chosen = {}           -- state -> resolved entry
local bad = {}              -- "dict/anim" -> true, does not exist
local requested = {}        -- dict -> time first requested
local others = {}           -- ped -> one-shot entry
local oneShot               -- one-shot running on the local ped
local guard                 -- what was changed on the ped while flying / firing
local nextCheck, lastHijack = 0, nil

local function event(kind, detail)
    SM.emit('anim:event', kind, detail)
end

local function idOf(e) return e.dict .. '/' .. e.anim end

local function isUpper(flag) return flag % 32 >= 16 end     -- bit 16

---------------------------------------------------------------------------
-- Resolving
---------------------------------------------------------------------------
local function chainOf(state)
    local cfg = Config.Animations[state]
    local list = {}
    if Config.CustomAnims then
        local names = { state, CUSTOM_OLD[state] }
        for i = 1, #names do
            local name = 'superman_' .. names[i]
            list[#list + 1] = { dict = name, anim = name, prone = cfg.prone, custom = true }
        end
    end
    list[#list + 1] = cfg
    for i = 1, #(cfg.fallbacks or {}) do list[#list + 1] = cfg.fallbacks[i] end
    for i = 1, #LAST_RESORT do list[#list + 1] = LAST_RESORT[i] end
    return list
end

local function request(dict)
    if not requested[dict] then requested[dict] = GetGameTimer() end
    RequestAnimDict(dict)
end

local function markMissing(e)
    local id = idOf(e)
    if bad[id] then return end
    bad[id] = true
    if not e.custom then event('missing', { dict = e.dict, clip = e.anim }) end
end

-- true: playable now. false: never playable. nil: still loading.
local function check(e)
    if bad[idOf(e)] then return false end
    if not DoesAnimDictExist(e.dict) then
        markMissing(e)
        return false
    end
    if not HasAnimDictLoaded(e.dict) then
        request(e.dict)
        return nil
    end
    if GetAnimDuration(e.dict, e.anim) > 0.0 then return true end
    markMissing(e)
    return false
end

-- Non-blocking. Returns the entry, nil while the wanted one loads, false when none exists.
local function resolve(list)
    for i = 1, #list do
        local e = list[i]
        local ok = check(e)
        if ok then return e end
        if ok == nil and GetGameTimer() - requested[e.dict] < LOAD_MS then return nil end
    end
    return false
end

-- First entry that can be shown right now, used while the wanted one loads
local function interim(list)
    for i = 1, #list do
        if check(list[i]) then return list[i] end
    end
    return nil
end

local function resolveState(state)
    local list = chainOf(state)
    local e = resolve(list)
    if e and chosen[state] ~= e then
        chosen[state] = e
        local cfg = Config.Animations[state]
        if e ~= cfg and not e.custom then
            event('fallback', { state = state, dict = e.dict, clip = e.anim, wanted = cfg.dict .. '/' .. cfg.anim })
        end
    end
    return e, list
end

---------------------------------------------------------------------------
-- Local looping pose
---------------------------------------------------------------------------
local function stopShown(blend)
    if shown and DoesEntityExist(shown.ped) then
        StopAnimTask(shown.ped, shown.dict, shown.anim, blend or 3.0)
    end
    shown = nil
end

local function flagFor(cfg)
    -- in the air there are no legs to keep free: upper body poses take the whole ped
    if cfg.upperBodyOnly and SM.S.flying then return 1 end
    return cfg.flag
end

local function oneShotRunning()
    local o = oneShot
    if not o then return false end
    if SM.time < o.untilAt and (SM.time - o.at < BLEND_MS or IsEntityPlayingAnim(o.ped, o.dict, o.anim, 3)) then
        return true
    end
    oneShot = nil
    return false
end

-- A full body one-shot, or one in the slot the pose uses, must not be cut off
local function yields(flag)
    return oneShotRunning() and (not oneShot.upper or isUpper(flag))
end

local function issue(state, e, force)
    local cfg = Config.Animations[state]
    local ped, flag = SM.ped, flagFor(cfg)
    if yields(flag) then return end
    local same = shown and shown.ped == ped and shown.dict == e.dict and shown.anim == e.anim and shown.flag == flag
    if same and not force then
        shown.state, shown.rate = state, cfg.rate
        SetEntityAnimSpeed(ped, e.dict, e.anim, cfg.rate)
        return
    end
    if shown and isUpper(shown.flag) ~= isUpper(flag) then stopShown(4.0) end
    -- the 8th argument is the start phase; the playback rate is set separately
    TaskPlayAnim(ped, e.dict, e.anim, cfg.blendIn, cfg.blendOut, -1, flag, 0.0, false, false, false)
    shown = { state = state, ped = ped, dict = e.dict, anim = e.anim, flag = flag, rate = cfg.rate,
        at = SM.time, phase = -1.0, movedAt = SM.time }
end

local function apply()
    local e, list = resolveState(current)
    if e == nil then
        -- keep whatever is on screen until the new clip has loaded
        if shown and IsEntityPlayingAnim(shown.ped, shown.dict, shown.anim, 3) then return end
        e = interim(list)
    end
    if e then issue(current, e) end
end

---------------------------------------------------------------------------
-- Protection against fall, parachute, ragdoll, scenario and swim tasks
---------------------------------------------------------------------------
local NO_WRITHE, SWIMMING = 281, 65

local function engage(ped)
    guard = { ped = ped, ragdoll = CanPedRagdoll(ped), writhe = GetPedConfigFlag(ped, NO_WRITHE, true) }
    SetPedConfigFlag(ped, NO_WRITHE, true)
    SetRagdollBlockingFlags(ped, 7)             -- bullet, vehicle and fire impacts
    SetPedCanPlayAmbientAnims(ped, false)
    SetPedCanPlayAmbientBaseAnims(ped, false)
    SetPlayerCanUseCover(PlayerId(), false)
end

local function release(off)
    local g = guard
    if not g then return end
    guard, lastHijack = nil, nil
    SetPlayerCanUseCover(PlayerId(), true)
    if not DoesEntityExist(g.ped) then return end
    SetPedConfigFlag(g.ped, NO_WRITHE, g.writhe == true)
    ClearRagdollBlockingFlags(g.ped, 7)
    SetPedCanPlayAmbientAnims(g.ped, true)
    SetPedCanPlayAmbientBaseAnims(g.ped, true)
    -- while powers stay on, the value from before (set by abilities) comes back
    SetPedCanRagdoll(g.ped, off or g.ragdoll == true)
    SetPedCanRagdollFromPlayerImpact(g.ped, off == true)
end

local function protect()
    local ped = SM.ped
    if not (SM.S.flying or SM.S.heat) or IsPedInAnyVehicle(ped, false) or IsEntityAttached(ped) then
        release(false)
        return
    end
    if guard and guard.ped ~= ped then release(false) end
    if not guard then engage(ped) end
    SetPedCanRagdoll(ped, false)
    SetPedCanRagdollFromPlayerImpact(ped, false)
    -- jump, duck, cover, parachute deploy and detach
    SM.block(22, 36, 44, 144, 145)
end

local function hijacked(ped)
    if IsPedRagdoll(ped) then return 'ragdoll' end
    if IsPedInParachuteFreeFall(ped) or GetPedParachuteState(ped) > 0 then return 'parachute' end
    if IsPedUsingAnyScenario(ped) then return 'scenario' end
    if IsPedSwimming(ped) or IsPedSwimmingUnderWater(ped) then return 'swim' end
    if IsPedFalling(ped) then return 'fall' end
    return nil
end

---------------------------------------------------------------------------
-- Watchdog
---------------------------------------------------------------------------
local function watch()
    local ped = SM.ped
    local e = resolveState(current)
    if not shown or shown.state ~= current or shown.ped ~= ped or shown.flag ~= flagFor(Config.Animations[current])
        or (e and (e.dict ~= shown.dict or e.anim ~= shown.anim)) then
        apply()
        return
    end
    local entry = { dict = shown.dict, anim = shown.anim }
    local detail = { state = current, dict = shown.dict, clip = shown.anim }

    if guard then
        local reason = hijacked(ped)
        local fresh = reason ~= nil and reason ~= lastHijack
        lastHijack = reason
        if fresh then
            detail.reason = reason
            event('blocked_task', detail)
            if reason == 'swim' then SetPedConfigFlag(ped, SWIMMING, false) end
            if reason == 'parachute' or reason == 'scenario' or reason == 'ragdoll' then ClearPedTasks(ped) end
            issue(current, entry, true)
            return
        end
    end

    if yields(shown.flag) then
        shown.movedAt = SM.time
        return
    end
    if SM.time - shown.at < BLEND_MS then return end

    if not IsEntityPlayingAnim(ped, shown.dict, shown.anim, 3) then
        event('replay', detail)
        issue(current, entry, true)
        return
    end
    SetEntityAnimSpeed(ped, shown.dict, shown.anim, shown.rate)

    if not Config.Animations[current].loop or shown.rate <= 0.0
        or GetAnimDuration(shown.dict, shown.anim) <= MIN_LOOP then
        return
    end
    local phase = GetEntityAnimCurrentTime(ped, shown.dict, shown.anim)
    -- -1 means the game has no sample yet, not that the clip has stopped
    if phase < 0.0 or math.abs(phase - shown.phase) > 0.0002 then
        shown.phase, shown.movedAt = phase, SM.time
    elseif SM.time - shown.movedAt > FROZEN_MS then
        detail.phase = phase
        event('frozen', detail)
        -- restarted in place: stopping it first would show the falling pose
        issue(current, entry, true)
    end
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------
-- Idempotent looping pose. While airborne the flight module owns the pose:
-- calls from other modules are ignored until he is back on the ground.
function M.play(state, fromFlight)
    if not SM.S.active then return end
    if SM.S.flying and not fromFlight then return end
    if state == 'laser' then
        local mode = SM.S.mode
        state = not SM.S.flying and 'laser_ground'
            or ((mode == 'fly' or mode == 'fast' or mode == 'hyper') and 'laser_fly' or 'laser_hover')
    end
    state = ALIAS[state] or state
    if not Config.Animations[state] or state == current then return end
    current = state
    apply()
end

function M.clear(fromFlight)
    if SM.S.flying and not fromFlight and SM.S.active then return end
    stopShown()
    current = nil
end

function M.current() return current end

-- True when the pose is already horizontal on an upright ped. Does not flicker while loading.
function M.prone()
    if not current then return false end
    local e = chosen[current] or Config.Animations[current]
    return e.prone == true
end

---Rotation offsets of the wanted pose: pitch, roll, yaw.
function M.offsets()
    local cfg = current and Config.Animations[current]
    if not cfg then return 0.0, 0.0, 0.0 end
    return cfg.pitchOffset, cfg.rollOffset, cfg.yawOffset
end

function M.expected()
    if not current then return nil end
    local cfg = Config.Animations[current]
    local e = (shown and shown.state == current and shown) or chosen[current] or cfg
    local playing = DoesEntityExist(SM.ped) and IsEntityPlayingAnim(SM.ped, e.dict, e.anim, 3) and true or false
    return {
        state = current, dict = e.dict, clip = e.anim, flag = shown and shown.flag or flagFor(cfg), rate = cfg.rate,
        phase = playing and GetEntityAnimCurrentTime(SM.ped, e.dict, e.anim) or 0.0, playing = playing,
    }
end

function M.probeList()
    local out, seen = {}, {}
    local function add(list)
        for i = 1, #list do
            local id = idOf(list[i])
            if not seen[id] then
                seen[id] = true
                out[#out + 1] = { dict = list[i].dict, clip = list[i].anim }
            end
        end
    end
    for state in pairs(Config.Animations) do add(chainOf(state)) end
    for _, list in pairs(ONCE) do add(list) end
    return out
end

local function startOnce(name, ped, opts, e)
    local mine = ped == SM.ped
    local flag = opts.flag
    if not flag then
        if mine and (UPPER_ONCE[name] or SM.S.flying or SM.S.heat) then
            flag = 48                   -- upper body, secondary: the flight loop keeps running
        else
            flag = (name == 'held' and 1) or (name == 'snapped' and 2) or 0
        end
    end
    local duration = opts.duration or -1
    TaskPlayAnim(ped, e.dict, e.anim, opts.blendIn or 8.0, opts.blendOut or -8.0, duration, flag, opts.start or 0.0, false, false, false)
    others[ped] = e
    if mine then
        local ms = duration > 0 and duration or math.floor(GetAnimDuration(e.dict, e.anim) * 1000.0)
        oneShot = { ped = ped, dict = e.dict, anim = e.anim, upper = isUpper(flag), at = SM.time,
            untilAt = SM.time + math.min(ms, 3000) }
    end
end

-- One-shot (or 'held', which loops until stopOn) on any ped the caller controls.
function M.once(name, ped, opts)
    local list = ONCE[name]
    if not list then return end
    ped = ped or SM.ped
    opts = opts or {}
    if not SM.S.active or not DoesEntityExist(ped) then return end
    local e = resolve(list)
    if e then return startOnce(name, ped, opts, e) end
    if e == false then return end
    local session = SM.S
    CreateThread(function()
        local limit = GetGameTimer() + 1000
        while session.active and SM.S == session and GetGameTimer() < limit do
            Wait(0)
            local loaded = resolve(list)
            if loaded then
                if DoesEntityExist(ped) then startOnce(name, ped, opts, loaded) end
                return
            elseif loaded == false then
                return
            end
        end
    end)
end

function M.stopOn(ped)
    local e = others[ped]
    if e and DoesEntityExist(ped) then StopAnimTask(ped, e.dict, e.anim, 3.0) end
    others[ped] = nil
    if oneShot and oneShot.ped == ped then oneShot = nil end
    if shown and shown.ped == ped then
        stopShown()
        current = nil
    end
end

---------------------------------------------------------------------------
-- Orientation
---------------------------------------------------------------------------
local function finite(n) return SM.isFiniteNumber(n) and n or 0.0 end

---Angle in [-180, 180)
function O.wrap(deg) return (finite(deg) + 180.0) % 360.0 - 180.0 end

---Shortest signed turn from 'from' to 'to'
function O.delta(to, from) return O.wrap(to - from) end

function O.lerp(current_, target, t)
    return O.wrap(current_ + O.delta(target, current_) * SM.clamp(t, 0.0, 1.0))
end

---Safe body rotation in flight: never on his back.
function O.flight(pitch, roll, yaw, airborneLaser)
    local limit = airborneLaser and 75.0 or 90.0
    pitch = SM.clamp(O.wrap(pitch), -limit, limit)
    roll = airborneLaser and 0.0 or SM.clamp(O.wrap(roll), -77.0, 77.0)
    return pitch, roll, O.wrap(yaw)
end

---Turn a standing ped smoothly toward yaw (at most 540 degrees a second).
function O.faceYaw(ped, yaw, dt)
    if not DoesEntityExist(ped) then return end
    dt = dt or SM.dt
    local heading = GetEntityHeading(ped)
    local diff = O.delta(yaw, heading)
    local step = SM.clamp(diff * math.min(1.0, dt * 10.0), -540.0 * dt, 540.0 * dt)
    SetEntityHeading(ped, (heading + step) % 360.0)
end

---------------------------------------------------------------------------
-- Module
---------------------------------------------------------------------------
function M.start()
    current, shown, oneShot = nil, nil, nil
    chosen = {}
    nextCheck, lastHijack = 0, nil
    -- load ahead so changes of pose are immediate
    for _, cfg in pairs(Config.Animations) do
        if DoesAnimDictExist(cfg.dict) then
            requested[cfg.dict] = nil
            request(cfg.dict)
        end
    end
end

function M.tick()
    protect()
    if current and SM.time >= nextCheck then
        nextCheck = SM.time + CHECK_MS
        watch()
    end
end

function M.slow()
    for ped in pairs(others) do
        if not DoesEntityExist(ped) then others[ped] = nil end
    end
end

function M.stop()
    for ped, e in pairs(others) do
        if DoesEntityExist(ped) then StopAnimTask(ped, e.dict, e.anim, 3.0) end
    end
    others = {}
    stopShown()
    release(true)
    current, oneShot, chosen = nil, nil, {}
    for dict in pairs(requested) do RemoveAnimDict(dict) end
    requested = {}
end

---------------------------------------------------------------------------
-- /smpose: try flying poses in game. The pick is saved on this computer.
---------------------------------------------------------------------------
local MOVING = { 'fly_slow', 'fly_fast', 'fly_hyper', 'lean_left', 'lean_right', 'lean_up', 'lean_down', 'tackle' }
local KVP = 'superman_flight_pose'
local picking = false

local function usePose(pose)
    for i = 1, #MOVING do
        local cfg = Config.Animations[MOVING[i]]
        cfg.dict, cfg.anim, cfg.prone = pose.dict, pose.anim, pose.prone == true
    end
end

local saved = Config.FlightPoses[GetResourceKvpInt(KVP)]
if saved then usePose(saved) end

local function say(text)
    print('^3[superman]^7 ' .. text)
    if SM.notify then SM.notify(text) end
end

local function playable(pose)
    if not DoesAnimDictExist(pose.dict) then return false end
    RequestAnimDict(pose.dict)
    local limit = GetGameTimer() + LOAD_MS
    while not HasAnimDictLoaded(pose.dict) do
        if GetGameTimer() > limit then return false end
        Wait(0)
    end
    return GetAnimDuration(pose.dict, pose.anim) > 0.0
end

-- /smpose = next pose, /smpose 3 = pose number 3
RegisterCommand('smpose', function(_, args)
    if picking then return end
    picking = true
    CreateThread(function()
        local count = #Config.FlightPoses
        local index = tonumber(args[1]) or (GetResourceKvpInt(KVP) % count + 1)
        for _ = 1, count do
            local pose = Config.FlightPoses[index]
            if pose and playable(pose) then
                usePose(pose)
                SetResourceKvpInt(KVP, index)
                say(('flying pose %d/%d: %s / %s'):format(index, count, pose.dict, pose.anim))
                picking = false
                return
            end
            index = index % count + 1
        end
        say('no flying pose in Config.FlightPoses could be loaded')
        picking = false
    end)
end, false)

SM.register('anims', M)
