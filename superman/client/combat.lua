-- Punch combos, lock-on dash, knockback, vehicle damage, tackle, ramming and
-- the landing shockwave. Every effect on an entity is server approved first.
local M = {}
SM.combat = {}

local COMBO = {
    { anim = 'punch1',   delay = 240, busy = 330, strength = 1.0, lift = 0.0 },
    { anim = 'punch2',   delay = 220, busy = 310, strength = 1.1, lift = 0.0 },
    { anim = 'punch3',   delay = 260, busy = 380, strength = 1.4, lift = 0.05 },
    { anim = 'uppercut', delay = 210, busy = 520, strength = 2.0, lift = 1.0 },
}
local COMBO_RESET_MS = 1200
local PED_REACH = 2.4
local VEHICLE_REACH = 2.2
local DASH_RANGE = 60.0                  -- aimed (not locked) targets
local DASH_TIMEOUT_MS = 9000
local CAR_HITS = 3                       -- the third dent sends it flying
local TACKLE_MIN, TACKLE_MAX = 15.0, 100.0
local RAM_MIN = 12.0
local SHOCK_MAX_TARGETS = 6
-- melee / attack controls that would otherwise throw a normal GTA punch
local ATTACK_CONTROLS = { 24, 140, 141, 142, 257, 263, 264 }

local step, lastPunch, busyUntil = 0, 0, 0
local queued = false
local dashing = nil                      -- { target, expires }
local dents = {}                         -- vehicle -> hit count
local recent = {}                        -- entity -> time it may be rammed again
local tackleAt = 0
local lastHeld = nil

local function alive(state)
    return SM.S == state and state.active
end

local function holding()
    return SM.carry and SM.carry.holding() or nil
end

local function destruction()
    return SM.settings == nil or SM.settings.destruction ~= false
end

local function canFight()
    return not IsPedInAnyVehicle(SM.ped, false) and not IsPedArmed(SM.ped, 6)
end

local function velocity()
    return SM.S.flying and SM.S.velocity or GetEntityVelocity(SM.ped)
end

---------------------------------------------------------------------------
-- Geometry
---------------------------------------------------------------------------
-- distance from a point to the vehicle's model box
local function boxDistance(vehicle, point)
    local min, max = GetModelDimensions(GetEntityModel(vehicle))
    local o = GetOffsetFromEntityGivenWorldCoords(vehicle, point.x, point.y, point.z)
    local nearest = vector3(SM.clamp(o.x, min.x, max.x), SM.clamp(o.y, min.y, max.y), SM.clamp(o.z, min.z, max.z))
    return #(o - nearest)
end

local function distanceTo(target)
    if IsEntityAVehicle(target) then return boxDistance(target, SM.coords) end
    return #(GetEntityCoords(target) - SM.coords)
end

local function reachOf(target)
    return IsEntityAVehicle(target) and VEHICLE_REACH or PED_REACH
end

local function stopDistance(target)
    if not IsEntityAVehicle(target) then return 1.2 end
    local _, max = GetModelDimensions(GetEntityModel(target))
    return math.max(max.x, max.y * 0.6) + 0.8
end

local function face(target)
    local d = GetEntityCoords(target) - SM.coords
    if d.x * d.x + d.y * d.y > 0.04 then
        SetEntityHeading(SM.ped, GetHeadingFromVector_2d(d.x, d.y))
    end
end

---------------------------------------------------------------------------
-- Approval
---------------------------------------------------------------------------
-- Returns 'local' when this client may apply the effect itself, 'player' when
-- the server forwarded it to the victim, nil when refused. Yields.
local function approve(entity, action, force)
    if IsEntityAPed(entity) and IsPedAPlayer(entity) then
        local target = SM.playerOf(entity)
        if target and SM.request('punch', { target = target, force = force }) then return 'player' end
        return nil
    end
    local netId = SM.netId(entity)
    if netId then
        if not SM.request(action, { netId = netId, force = force }) then return nil end
        if not DoesEntityExist(entity) or not SM.control(entity, 500) then return nil end
    elseif NetworkGetEntityIsNetworked(entity) then
        return nil
    end
    return 'local'
end

---------------------------------------------------------------------------
-- Peds
---------------------------------------------------------------------------
local function knockPed(ped, dir, strength, state)
    local k = 12.0 * strength * Config.Combat.punchForce / 150.0
    local push = vector3(dir.x * k, dir.y * k, math.min(dir.z * k, 9.0) + 1.5)
    if approve(ped, 'punch', push) ~= 'local' or not alive(state) or not DoesEntityExist(ped) then return end

    local damage = math.floor(120 * strength + 60)
    SM.AC.weaponDamage(ped, damage)
    ClearPedTasksImmediately(ped)
    ApplyDamageToPed(ped, damage, false)
    SetPedToRagdoll(ped, 4000, 4000, 0, false, false, false)
    if strength >= 2.4 and Config.AllowGore and SM.gore then SM.gore.sever(ped, 'head', dir) end

    -- the ragdoll needs a few frames before it keeps a velocity
    for _ = 1, 6 do
        if not DoesEntityExist(ped) then return end
        SetEntityVelocity(ped, push.x, push.y, push.z)
        if #GetEntityVelocity(ped) >= 0.5 * #push then return end
        Wait(20)
    end
end

---------------------------------------------------------------------------
-- Vehicles
---------------------------------------------------------------------------
local function dentVehicle(vehicle, at, level)
    local min, max = GetModelDimensions(GetEntityModel(vehicle))
    local o = GetOffsetFromEntityGivenWorldCoords(vehicle, at.x, at.y, at.z)
    local hit = vector3(SM.clamp(o.x, min.x, max.x), SM.clamp(o.y, min.y, max.y), SM.clamp(o.z, min.z * 0.5, max.z * 0.7))

    SetVehicleDamage(vehicle, hit.x, hit.y, hit.z, 350.0 * level, 100.0, true)
    SetVehicleBodyHealth(vehicle, math.max(0.0, GetVehicleBodyHealth(vehicle) - 200.0))
    -- stays above zero so a punch alone never sets the engine alight
    SetVehicleEngineHealth(vehicle, math.max(100.0, GetVehicleEngineHealth(vehicle) - 220.0))

    local window = hit.y > 0.0 and (hit.x < 0.0 and 0 or 1) or (hit.x < 0.0 and 2 or 3)
    SmashVehicleWindow(vehicle, window)
    if level >= 2 then
        if math.abs(hit.x) > max.x * 0.5 then
            SetVehicleDoorBroken(vehicle, window, false)
        elseif hit.y > 0.0 then
            SetVehicleDoorBroken(vehicle, 4, false)
        else
            SetVehicleDoorBroken(vehicle, 5, false)
        end
        local wheel = hit.y > 0.0 and (hit.x < 0.0 and 0 or 1) or (hit.x < 0.0 and 4 or 5)
        SetVehicleTyreBurst(vehicle, wheel, false, 1000.0)
    end
end

-- A flung vehicle explodes where it lands. Ends after 6 s at most.
local function watchImpact(vehicle, state)
    CreateThread(function()
        local started = GetGameTimer()
        local previous = #GetEntityVelocity(vehicle)
        while alive(state) and DoesEntityExist(vehicle) and GetGameTimer() - started < 6000 do
            Wait(50)
            if not DoesEntityExist(vehicle) then return end
            local speed = #GetEntityVelocity(vehicle)
            if GetGameTimer() - started > 250
                and (previous - speed > 12.0 or (HasEntityCollidedWithAnything(vehicle) and previous > 10.0)) then
                SM.explode(GetEntityCoords(vehicle), 1.0, 0.8)
                return
            end
            previous = speed
        end
    end)
end

local function hitVehicle(vehicle, dir, strength, lift, state)
    local level = math.min((dents[vehicle] or 0) + 1, CAR_HITS)
    local flung = level >= CAR_HITS or strength >= 2.4
    local speed, up
    if flung then
        speed = (14.0 + 10.0 * strength) * Config.Combat.carForce / 600.0
        up = speed * 0.3
    elseif lift > 0.5 then
        speed, up = 3.0, 8.0 * Config.Combat.carForce / 600.0
    else
        speed, up = 4.0 * strength, 1.2
    end
    local push = vector3(dir.x * speed, dir.y * speed, math.max(dir.z * speed, 0.0) + up)
    local at = SM.coords + dir * 1.0

    if approve(vehicle, flung and 'launch' or 'punch', push) ~= 'local' then return end
    if not alive(state) or not DoesEntityExist(vehicle) then return end

    dents[vehicle] = (not flung) and level or nil
    SM.AC.weaponDamage(vehicle, 200)
    dentVehicle(vehicle, at, level)
    ActivatePhysics(vehicle)
    SetEntityVelocity(vehicle, push.x, push.y, push.z)
    if flung then
        -- a push high on the body makes it tumble
        ApplyForceToEntity(vehicle, 1, 0.0, 0.0, speed * 0.15, 0.6, 0.4, 0.0, 0, false, true, true, false, true)
        if destruction() then watchImpact(vehicle, state) end
    end
end

---------------------------------------------------------------------------
-- One landed blow
---------------------------------------------------------------------------
local function impactFeedback(target, strength)
    local at = GetEntityCoords(target)
    local name = strength >= 1.3 and ('hPunch_' .. math.random(1, 2)) or ('punch_' .. math.random(1, 3))
    SM.sound(name, 1.0, at, true)
    if strength >= 1.9 then SM.sound('head_ground_smash', 0.9, at, true) end
    if IsEntityAVehicle(target) then
        SM.fx.once('core', 'ent_dst_elec_fire_sp', at, 1.0 + 0.4 * strength)
    else
        SM.fx.once('core', 'ent_dst_dust', at, 0.8 + 0.3 * strength)
    end
    ShakeGameplayCam('SMALL_EXPLOSION_SHAKE', SM.clamp(0.08 * strength, 0.05, 0.3))
end

local function blow(target, dir, strength, lift, state)
    if not alive(state) or not DoesEntityExist(target) then return end
    if IsEntityAPed(target) and IsPedInAnyVehicle(target, false) then
        target = GetVehiclePedIsIn(target, false)
    end
    impactFeedback(target, strength)
    if IsEntityAVehicle(target) then
        hitVehicle(target, dir, strength, lift, state)
    elseif IsEntityAPed(target) then
        knockPed(target, dir, strength, state)
    end
end

---------------------------------------------------------------------------
-- Punch
---------------------------------------------------------------------------
local function pickTarget()
    local locked = SM.lockTarget()
    if locked then return locked, true end

    local _, aimed = SM.aim(DASH_RANGE)
    if aimed and (IsEntityAPed(aimed) or IsEntityAVehicle(aimed)) and aimed ~= SM.ped then
        return aimed, false
    end

    local _, dir = SM.camera()
    if not SM.S.flying then dir = SM.norm(vector3(dir.x, dir.y, 0.0)) end
    for _, d in ipairs({ 1.2, 2.6 }) do
        local point = SM.coords + dir * d
        local found = SM.pools.closestPed(point, 1.4) or SM.pools.closestVehicle(point, 3.5)
        if found then return found, false end
    end
    return nil, false
end

local punch

local function swing(target, state)
    local now = GetGameTimer()
    if now - lastPunch > COMBO_RESET_MS then step = 0 end
    step = step % #COMBO + 1
    local move = COMBO[step]
    lastPunch, busyUntil = now, now + move.busy
    queued = false

    if target then face(target) end
    SM.anim.once(move.anim, SM.ped)
    SM.sound('basic_move_sound_short_' .. math.random(1, 2), 0.5)

    local speed = #velocity()
    Wait(move.delay)
    if not alive(state) or holding() then return end

    if target and DoesEntityExist(target) and distanceTo(target) <= reachOf(target) + 1.5
        and HasEntityClearLosToEntity(SM.ped, target, 17) then
        local dir = SM.norm(GetEntityCoords(target) - SM.coords)
        dir = SM.norm(vector3(dir.x, dir.y, math.max(dir.z + 0.15, -0.3) + move.lift))
        local strength = move.strength + SM.clamp((speed - 20.0) / 60.0, 0.0, 1.5)
        blow(target, dir, strength, move.lift, state)
    end

    if queued and alive(state) then
        queued = false
        local rest = busyUntil - GetGameTimer()
        if rest > 0 then Wait(rest) end
        if alive(state) and not holding() then punch() end
    end
end

-- must run inside a thread
function punch()
    if not SM.S.active or not canFight() then return end
    local now = GetGameTimer()
    if now < busyUntil then
        queued = true
        return
    end
    -- a later press gives up on a dash that never arrived
    if dashing and now < dashing.expires - DASH_TIMEOUT_MS + 1500 then return end
    dashing = nil

    local state = SM.S
    local target, locked = pickTarget()
    if target then
        local distance = distanceTo(target)
        local range = locked and Config.Combat.lockRange or DASH_RANGE
        if distance > reachOf(target) then
            if distance <= range then
                local dash = { target = target, expires = now + DASH_TIMEOUT_MS }
                dashing = dash
                SM.flight.flyTo(target, stopDistance(target), function()
                    if dashing ~= dash then return end
                    dashing = nil
                    CreateThread(function()
                        if alive(state) and not holding() then swing(target, state) end
                    end)
                end)
                return
            end
            target = nil
        end
    end
    swing(target, state)
end

SM.on('key:punch', function(down)
    if not down or not SM.S.active then return end
    if holding() then
        SM.carry.punch()
        return
    end
    CreateThread(punch)
end)

---------------------------------------------------------------------------
-- Flying into things
---------------------------------------------------------------------------
local function ready(entity, ms)
    local now = GetGameTimer()
    if recent[entity] and now < recent[entity] then return false end
    recent[entity] = now + ms
    return true
end

function M.tick(dt)
    if canFight() then
        for i = 1, #ATTACK_CONTROLS do SM.block(ATTACK_CONTROLS[i]) end
    end

    -- something just let go or thrown must not be caught or rammed at once
    local held = holding()
    if held then
        lastHeld = held
    elseif lastHeld then
        recent[lastHeld] = GetGameTimer() + 2000
        lastHeld = nil
    end

    if not SM.S.flying then return end
    local v = velocity()
    local speed = #v
    if speed < RAM_MIN then return end

    local dir = v / speed
    local ahead = SM.coords + dir * (1.2 + speed * dt)
    local state = SM.S

    -- the dash target gets the punch on arrival, not a tackle or a ram
    local skip = {}
    if held then skip[held] = true end
    if dashing and GetGameTimer() < dashing.expires then skip[dashing.target] = true end

    local ped = SM.pools.closestPed(ahead, 1.8 + speed * dt * 0.5, skip)
    if ped and not IsPedInAnyVehicle(ped, false) then
        if speed >= TACKLE_MIN and speed <= TACKLE_MAX and not held and SM.carry then
            local now = GetGameTimer()
            if now >= tackleAt and not IsEntityDead(ped) and ready(ped, 2500) then
                tackleAt = now + 1500
                SM.sound('bPunch_1', 0.8, GetEntityCoords(ped), true)
                CreateThread(function()
                    if alive(state) and DoesEntityExist(ped) and not holding() then SM.carry.grab(ped) end
                end)
            end
        elseif speed > 25.0 and ready(ped, 1500) then
            local strength = SM.clamp(speed / 40.0, 1.0, 4.0)
            CreateThread(function() blow(ped, dir, strength, 0.0, state) end)
        end
    end

    local vehicle = SM.pools.closestVehicle(ahead, 3.0 + speed * dt * 0.5, skip)
    if vehicle and boxDistance(vehicle, ahead) <= 1.5 and ready(vehicle, 1500) then
        local strength = SM.clamp(speed / 14.0, 1.0, 7.0)
        CreateThread(function() blow(vehicle, dir, strength, 0.0, state) end)
    end
end

function M.slow()
    local now = GetGameTimer()
    for entity, at in pairs(recent) do
        if now > at then recent[entity] = nil end
    end
    for vehicle in pairs(dents) do
        if not DoesEntityExist(vehicle) then dents[vehicle] = nil end
    end
    if dashing and now >= dashing.expires then dashing = nil end
end

---------------------------------------------------------------------------
-- Shockwave (flight calls it on a hard landing)
---------------------------------------------------------------------------
function SM.combat.shockwave(coords, strength)
    if not SM.S.active then return end
    strength = SM.clamp(strength or 1.0, 0.5, 3.0)
    local state = SM.S
    -- stays inside the server's punch distance (Config.Limits.maxDistance.punch)
    local radius = math.min(4.0 + 4.0 * strength, Config.Limits.maxDistance.punch - 1.0)

    SM.fx.ground(coords, strength)
    SM.sound('explode_ground1', SM.clamp(0.4 + 0.2 * strength, 0.4, 1.0), coords, true)
    ShakeGameplayCam('LARGE_EXPLOSION_SHAKE', SM.clamp(0.15 * strength, 0.1, 0.45))

    local held = holding()
    local targets = {}
    local function gather(list)
        for i = 1, #list do
            local e = list[i]
            if e ~= held and DoesEntityExist(e) and not (IsEntityAPed(e) and IsPedInAnyVehicle(e, false)) then
                local d = #(GetEntityCoords(e) - coords)
                if d <= radius then targets[#targets + 1] = { e = e, d = d } end
            end
        end
    end
    gather(SM.pools.peds())
    gather(SM.pools.vehicles())
    table.sort(targets, function(a, b) return a.d < b.d end)

    -- one thread per target: approvals yield and must not delay each other
    for i = 1, math.min(#targets, SHOCK_MAX_TARGETS) do
        local e, d = targets[i].e, targets[i].d
        CreateThread(function()
            if not alive(state) or not DoesEntityExist(e) then return end
            local away = GetEntityCoords(e) - coords
            local flat = SM.norm(vector3(away.x, away.y, 0.0))
            local falloff = 1.0 - 0.6 * (d / radius)
            if IsEntityAPed(e) then
                local dir = SM.norm(vector3(flat.x, flat.y, 0.5))
                knockPed(e, dir, SM.clamp(strength * falloff, 0.6, 2.0), state)
            else
                local speed = 5.0 * strength * falloff
                local push = vector3(flat.x * speed, flat.y * speed, 2.0 + 2.0 * strength * falloff)
                if approve(e, 'punch', push) ~= 'local' or not alive(state) or not DoesEntityExist(e) then return end
                SM.AC.weaponDamage(e, 100)
                dentVehicle(e, coords, 1)
                ActivatePhysics(e)
                SetEntityVelocity(e, push.x, push.y, push.z)
            end
        end)
    end

    if destruction() and strength >= 2.0 then
        SM.explode(coords, 0.5, 0.6)
    end
end

---------------------------------------------------------------------------
function M.stop()
    step, lastPunch, busyUntil, tackleAt = 0, 0, 0, 0
    queued, dashing, lastHeld = false, nil, nil
    dents, recent = {}, {}
    StopGameplayCamShaking(false)
end

SM.register('combat', M)
