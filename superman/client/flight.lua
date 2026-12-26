-- Flight of the local ped: take off, charged launch, gears, velocity steering,
-- collision, landing and dashes. No props, no threads while flying.
local M = {}
SM.flight = M

local ZERO = vector3(0.0, 0.0, 0.0)
local UP = vector3(0.0, 0.0, 1.0)
local MAX_GEAR = 5
local LAUNCH_MS = 580           -- wind-up when entering fast flight
local LIFT_HEIGHT, LIFT_MS = 1.3, 1500
local WARP_SPEED = 120.0        -- above this the ped is moved directly (ped physics clamps velocity)
local EASE = 4.5
local HARD_FALL = 14.0
local BRAKE_MS = 700            -- braking pose after leaving fast flight
local LEAN_STICK = 0.7          -- strafe input that counts as a hard turn in fast flight
local MOVING_SPEED = 6.0        -- any faster, in any direction, shows the flying pose
local LEAN_CLIMB = 35.0         -- climb or dive angle (degrees) that counts as hard

local F = {}                    -- per-flight state
local ground = { lastFly = -10000, keyAt = -10000 }

local function carried()
    return SM.carry and SM.carry.holding and SM.carry.holding() or nil
end

local function setting(name, default)
    local value = SM.settings and SM.settings[name]
    if value == nil then return default end
    return value
end

local function speedOf(name)
    local value = tonumber(setting(name, Config.Flight[name])) or Config.Flight[name]
    return SM.clamp(value, 1.0, Config.Flight.topSpeed)
end

local function sound(name, volume, coords)
    if SM.sound then SM.sound(name, volume, coords, true) end
end

local function loopSound(key, on, volume, file)
    if SM.loopSound then SM.loopSound(key, on, volume, file) end
end

local function fxOnce(asset, effect, coords, scale)
    if SM.fx then SM.fx.once(asset, effect, coords, scale) end
end


local function ray(from, to)
    if not SM.raycast then return false end
    local hit, coords, normal, entity = SM.raycast(from, to, SM.ped)
    -- whoever he is carrying is not an obstacle
    if hit and entity and entity == carried() then return false end
    return hit, coords, normal, entity
end

-- Ground (or roof) height under a point, nil when there is none within reach
local function floorBelow(point, reach)
    local hit, coords = ray(point + UP * 0.5, point - UP * reach)
    if hit then return coords.z end
    local found, z = GetGroundZFor_3dCoord(point.x, point.y, point.z + 0.5, false)
    if found and point.z - z <= reach then return z end
    return nil
end

local function setMode(mode)
    if SM.S.mode == mode then return end
    local was = SM.S.mode
    SM.S.mode = mode
    if SM.setState then SM.setState('flight', mode) end

    local quick = mode == 'fast' or mode == 'hyper'
    local wasQuick = was == 'fast' or was == 'hyper'
    if quick ~= wasQuick then SM.AC.velocity(quick) end

    if mode == 'hyper' then
        sound('supersonicStart', 0.8, SM.coords)
    elseif mode == 'fast' and was ~= 'hyper' and not F.boost then
        sound('fastFlight_start', 0.8, SM.coords)
    elseif was == 'fast' and mode ~= 'hyper' then
        sound('fastFlight_fadeoff', 0.7, SM.coords)
    elseif was == 'hyper' and mode ~= 'fast' then
        sound('fasterFlight_fadeoff', 1.0, SM.coords)
        sound('supersonicEnd', 1.0, SM.coords)
    end
end

local function applyCollision()
    local solid = Config.Flight.collide and setting('solid', true) ~= false
    if F.solid == solid then return end
    F.solid = solid
    SetEntityCollision(F.ped, true, true)
    if not solid then SetEntityCollision(F.ped, false, true) end
end

local function restorePed(ped, yaw)
    if not DoesEntityExist(ped) then return end
    SetEntityHasGravity(ped, true)
    SetPedGravity(ped, true)
    SetEntityCollision(ped, true, true)
    SetEntityMaxSpeed(ped, 80.0)
    SetPedCanRagdoll(ped, true)
    if not IsEntityAttached(ped) and not IsPedInAnyVehicle(ped, false) then
        SetEntityRotation(ped, 0.0, 0.0, yaw or GetEntityHeading(ped), 2, true)
    end
end

-- Leaves flight without any landing effect
local function endFlight(keepVelocity)
    if not SM.S.flying then return end
    local ped = F.ped
    SM.S.flying = false
    SM.S.freelook = false
    loopSound('flightFast', false, 0.0, 'fastFlight_loop')
    loopSound('flightHyper', false, 0.0, 'fasterFlight_loop')
    setMode('ground')
    restorePed(ped, F.yaw)
    if DoesEntityExist(ped) then
        SetEntityVelocity(ped, keepVelocity.x, keepVelocity.y, keepVelocity.z)
    end
    if SM.anim then SM.anim.clear(true) end
    SM.AC.noclip(false)
    SM.S.dragging = false
    F = {}
end

local function hardImpact(point, speed)
    if SM.abilities then SM.abilities.protect(1500) end
    sound('explode_ground1', 1.0, point)
    sound('head_ground_smash', 0.8, point)
    local strength = SM.clamp(speed / 30.0, 0.6, 3.0)
    local base = point - UP * 0.95
    if SM.fx then
        SM.fx.ground(base, strength * 2.0)
        SM.fx.light(point, { 255, 220, 180 }, 12.0, 6.0)
    end
    ShakeGameplayCam('LARGE_EXPLOSION_SHAKE', SM.clamp(strength * 0.15, 0.1, 0.45))
    if SM.combat and SM.combat.shockwave then SM.combat.shockwave(base, strength) end
    if SM.explode and setting('destruction', true) then SM.explode(base, 0.6, 1.0) end

    ground.kneelUntil = SM.time + 800
end

-- After dropping out of flight, give the hard landing its impact when he arrives
local function watchFall()
    CreateThread(function()
        local ped, fastest, limit = SM.ped, 0.0, GetGameTimer() + 30000
        local session = SM.S
        while session.active and SM.S == session and not session.flying and GetGameTimer() < limit do
            Wait(0)
            local vz = -GetEntityVelocity(ped).z
            if vz > fastest then fastest = vz end
            if not IsEntityInAir(ped) or IsEntityInWater(ped) then
                if fastest > HARD_FALL and not IsEntityInWater(ped) then
                    hardImpact(GetEntityCoords(ped), fastest)
                end
                return
            end
        end
    end)
end

---Stop flying. hard = impact landing; otherwise a soft touchdown, or a drop when high up.
function M.land(hard)
    if not SM.S.flying then return end
    local velocity = SM.S.velocity or ZERO
    local pos = GetEntityCoords(SM.ped)
    local z = floorBelow(pos, 3.0)
    local impactSpeed = math.max(-velocity.z, 0.0)
    if z and not IsEntityInWater(SM.ped) then
        endFlight(hard and ZERO or vector3(velocity.x * 0.3, velocity.y * 0.3, 0.0))
        SetEntityCoordsNoOffset(SM.ped, pos.x, pos.y, z + 1.0, false, false, false)
        if hard then
            hardImpact(vector3(pos.x, pos.y, z + 1.0), math.max(impactSpeed, HARD_FALL))
        else
            sound(impactSpeed > 7.0 and 'jump_exp' or 'bPunch_2', impactSpeed > 7.0 and 0.5 or 0.8, pos)
            fxOnce('core', 'ent_dst_dust', vector3(pos.x, pos.y, z), 0.8)
        end
    else
        endFlight(velocity)
        watchFall()
    end
end

---Start flying. charged = straight from a charged launch (no gentle hop).
function M.takeoff(charged)
    if not SM.S.active or SM.S.flying then return end
    local ped = SM.ped
    if IsPedInAnyVehicle(ped, false) or IsEntityAttached(ped) or IsEntityDead(ped) then return end

    ground.chargeStart, ground.kneelUntil = nil, nil
    SM.S.charge = nil
    local wasInAir = IsEntityInAir(ped) or IsPedRagdoll(ped)
    local speed = GetEntityVelocity(ped)
    ClearPedTasksImmediately(ped)

    F = {
        ped = ped, yaw = GetEntityHeading(ped), pitch = 0.0, roll = 0.0,
        vel = ZERO, acc = ZERO, gear = 0, gearUntil = 0, takeoffAt = SM.time,
        lastSet = ZERO, lastYaw = nil, turnRate = 0.0, hover = 0.0,
    }
    SM.S.flying = true
    SM.AC.noclip(true)
    FreezeEntityPosition(ped, false)
    SetEntityHasGravity(ped, false)
    SetPedGravity(ped, false)
    SetPedCanRagdoll(ped, false)
    SetEntityMaxSpeed(ped, 500.0)
    applyCollision()
    setMode('hover')

    local pos = GetEntityCoords(ped)
    if wasInAir then
        -- catch him out of a fall: keep some of the momentum and brake smoothly
        local v = #speed
        F.vel = v > 60.0 and speed * (60.0 / v) or speed
    else
        SetEntityCoordsNoOffset(ped, pos.x, pos.y, pos.z + 0.35, false, false, false)
        if not charged then
            F.liftAt = SM.time
            sound('superSonic_launch_1', 1.0, pos)
            sound('basic_move_sound_short_1', 0.7, pos)
        end
        if not IsEntityInWater(ped) then
            fxOnce('core', 'ent_dst_dust', pos - UP * 0.95, 1.5)
        end
    end
end

---Impulse along dir that fades over the given seconds (steering still applies).
function M.boost(dir, speed, seconds)
    if not SM.S.active then return end
    M.takeoff(true)
    if not SM.S.flying then return end
    F.boost = { dir = SM.norm(dir), speed = math.min(speed, Config.Flight.topSpeed), ms = math.max(seconds, 0.1) * 1000.0, at = SM.time }
end

---Fly to an entity and call onArrive() once within stopDist. Gives up after 6 s.
function M.flyTo(entity, stopDist, onArrive)
    if not SM.S.active or not entity or not DoesEntityExist(entity) then return end
    M.takeoff(true)
    if not SM.S.flying then return end
    F.dash = { entity = entity, stop = stopDist or 2.0, arrive = onArrive, untilAt = SM.time + 6000 }
end

local function launch(k, stillHeld)
    local at = GetEntityCoords(SM.ped)
    M.takeoff(true)
    if not SM.S.flying then return end
    F.boost = { dir = UP, speed = 40.0 + 220.0 * k, ms = (2.0 + 2.0 * k) * 1000.0, at = SM.time, hold = stillHeld,
        launch = true }
    sound('sonic_boom_v2', 0.5 + 0.5 * k, at)
    if k >= 0.95 then sound('sentry_tk_shockwave1', 0.8, at) end
    if SM.fx then
        SM.fx.ground(at - UP * 0.95, 2.0 + 4.0 * k)
        SM.fx.flash(230, 240, 255, math.floor(30 + 50 * k), 160)
    end
    ShakeGameplayCam('SMALL_EXPLOSION_SHAKE', 0.2 + 0.5 * k)
    if k >= 0.6 and SM.combat and SM.combat.shockwave then SM.combat.shockwave(at - UP * 0.95, 1.0 + k) end
end

local function chargeTick()
    local held = (SM.time - ground.chargeStart) / 1000.0
    local k = SM.clamp((held - 0.35) / (Config.Flight.chargeSeconds - 0.35), 0.0, 1.0)
    local down = SM.held.fly == true

    if down and k < 1.0 then
        if k <= 0.0 then return end
        if not ground.crouched then
            ground.crouched = true
            sound('flightCharge_start', 0.5, SM.coords)
        end
        SM.S.charge = k
        if SM.anim then SM.anim.play('charge', true) end
        SM.block(30, 31)
        if SM.time >= (ground.nextDust or 0) then
            ground.nextDust = SM.time + math.floor(450 - 250 * k)
            local a = math.random() * 6.283
            local r = 0.7 + math.random() * (1.0 + 1.3 * k)
            fxOnce('core', 'ent_dst_dust', SM.coords + vector3(math.cos(a) * r, math.sin(a) * r, -0.95), 0.5 + 0.8 * k)
        end
        if SM.fx then SM.fx.light(SM.coords, { 200, 220, 255 }, 3.0 + 6.0 * k, 2.0 + 6.0 * k) end
        return
    end

    ground.chargeStart, ground.crouched, SM.S.charge = nil, nil, nil
    if SM.anim and SM.anim.current() == 'charge' then SM.anim.clear(true) end
    if k > 0.0 then
        launch(k, down)
    elseif SM.abilities then
        SM.abilities.hop()
    end
end

local function canCharge(ped)
    return not IsPedInAnyVehicle(ped, false) and not IsEntityInAir(ped) and not IsPedRagdoll(ped)
        and not IsPedSwimming(ped) and not IsEntityAttached(ped) and not carried()
end

local function groundTick()
    local ped = SM.ped
    local velocity = GetEntityVelocity(ped)
    SM.S.velocity = velocity
    local onFoot = not IsPedInAnyVehicle(ped, false)
    if onFoot then
        SM.block(22)    -- jumping is replaced by the hop, so holding can charge
        -- a jump button that is not the take off key (gamepad, or the key was rebound)
        if not ground.chargeStart and not SM.held.fly and SM.time - ground.keyAt > 250
            and IsDisabledControlJustReleased(0, 22) and SM.abilities then
            SM.abilities.hop()
        end
    end

    if ground.chargeStart then
        if canCharge(ped) then
            chargeTick()
        else
            ground.chargeStart, ground.crouched, SM.S.charge = nil, nil, nil
        end
        return
    end

    if not SM.anim then return end
    local want
    if onFoot and not IsEntityInAir(ped) and not IsPedRagdoll(ped) and not carried() then
        local still = #velocity < 0.6
        if still and ground.kneelUntil and SM.time < ground.kneelUntil then
            want = 'land'
        elseif SM.S.heat then
            want = 'laser_ground'    -- upper body, so he can walk while firing
        elseif not still and Config.Ground.superSprint and setting('superSpeed', true) and IsControlPressed(0, 21)
            and (IsPedRunning(ped) or IsPedSprinting(ped)) then
            want = 'super_run'
        end
    end
    if want then
        SM.anim.play(want, true)
        ground.pose = want
    elseif ground.pose then
        if SM.anim.current() == ground.pose then SM.anim.clear(true) end
        ground.pose = nil
    end
end

-- Critically damped approach of the velocity to the wanted velocity
local function damp(vel, acc, want, w, dt)
    local e = math.exp(-w * dt)
    local diff = vel - want
    local t = (acc + diff * w) * dt
    return want + (diff + t) * e, (acc - t * w) * e
end

local function dashVelocity(pos)
    local dash = F.dash
    if SM.time > dash.untilAt or not DoesEntityExist(dash.entity) then
        F.dash = nil
        return nil
    end
    local offset = GetEntityCoords(dash.entity) - pos
    local distance = #offset
    if distance <= dash.stop then
        F.dash = nil
        F.vel, F.acc = GetEntityVelocity(dash.entity), ZERO
        if dash.arrive then CreateThread(dash.arrive) end    -- the callback may yield
        return nil
    end
    local speed = SM.clamp((distance - dash.stop) * 5.0, 10.0, speedOf('hyperSpeed'))
    return SM.norm(offset) * speed + GetEntityVelocity(dash.entity)
end

local function updateAim()
    local _, dir, rot = SM.camera()
    if F.freelook and F.way then
        -- heat vision makes him follow the camera, but never U-turns him in fast flight
        local quick = SM.S.mode == 'fast' or SM.S.mode == 'hyper'
        if not SM.S.heat or (quick and math.abs(SM.orient.delta(rot.z, F.way.yaw)) > 90.0) then
            return F.way.dir, F.way.yaw
        end
    end
    F.way = { dir = dir, yaw = rot.z }
    return dir, rot.z
end

local function climbAngle(spd)
    if spd <= 4.0 then return 0.0 end
    return math.deg(math.atan(F.vel.z, math.sqrt(F.vel.x * F.vel.x + F.vel.y * F.vel.y)))
end

local function choosePose(mode, strafe, spd)
    local held = carried()
    -- F.rushing: Shift counts from the first frame, not after the speed builds up
    local quick = F.rushing or mode == 'fast' or mode == 'hyper'
    SM.S.dragging = false
    if held then
        -- the carry module knows what kind of hold this is
        local pose = SM.carry.pose and SM.carry.pose() or (IsEntityAVehicle(held) and 'lift' or 'carry')
        SM.S.dragging = pose == 'drag'
        return pose
    end
    if SM.S.heat then return mode == 'hover' and 'laser_hover' or 'laser_fly' end
    if quick then
        if strafe <= -LEAN_STICK then return 'lean_left' end
        if strafe >= LEAN_STICK then return 'lean_right' end
        local climb = climbAngle(spd)
        if climb >= LEAN_CLIMB then return 'lean_up' end
        if climb <= -LEAN_CLIMB then return 'lean_down' end
        return mode == 'hyper' and 'fly_hyper' or 'fly_fast'
    end
    -- mode only measures level speed: climbing or diving straight is flying too
    if mode == 'fly' or spd > MOVING_SPEED then return 'fly_slow' end
    if F.brakeUntil and SM.time < F.brakeUntil then return 'brake' end
    if F.liftAt then return 'takeoff' end
    return 'hover'
end

local function rotate(dir, yaw, strafe, mode, spd, dt)
    local quick = F.rushing or mode == 'fast' or mode == 'hyper'
    local targetYaw = yaw
    if F.dash and spd > 4.0 then targetYaw = math.deg(math.atan(-F.vel.x, F.vel.y)) end
    local rate = SM.S.heat and 22.0 or quick and 7.0 or 10.0
    F.yaw = SM.orient.wrap(F.yaw + SM.orient.delta(targetYaw, F.yaw) * math.min(1.0, dt * rate))

    local turn = SM.orient.delta(F.yaw, F.lastYaw or F.yaw) / dt
    F.lastYaw = F.yaw
    F.turnRate = F.turnRate + (turn - F.turnRate) * (1.0 - math.exp(-8.0 * dt))

    local pitch, roll = 0.0, 0.0
    local climb = climbAngle(spd)
    local prone = SM.anim and SM.anim.prone()
    -- while firing he stays upright in the laser pose instead of lying flat
    if SM.S.dragging or (quick and not SM.S.heat) then
        roll = SM.clamp(strafe * 23.0 - F.turnRate * 0.7, -77.0, 77.0)
        pitch = prone and climb or (climb - 90.0) * SM.clamp(spd / speedOf('speed'), 0.0, 1.0)
        if SM.S.dragging then pitch, roll = prone and 0.0 or -90.0, 0.0 end
    elseif prone then
        -- a horizontal clip used for slow flight is stood up
        local upright = 1.0 - SM.clamp(spd / speedOf('speed'), 0.0, 1.0)
        pitch = 70.0 * upright + climb * (1.0 - upright)
        roll = SM.clamp(strafe * 15.0 - F.turnRate * 0.3, -35.0, 35.0)
    else
        local forward = dir.x * F.vel.x + dir.y * F.vel.y
        pitch = -SM.clamp(forward / speedOf('speed'), -1.0, 1.0) * 18.0
        roll = SM.clamp(strafe * 12.0, -20.0, 20.0)
    end
    local k = math.min(1.0, dt * 7.0)
    -- an upright clip in a dive asks for up to -180, which puts him on his back
    F.pitch = F.pitch + (SM.clamp(pitch, -90.0, 90.0) - F.pitch) * k
    F.roll = F.roll + (roll - F.roll) * k

    -- clamp the attitude first, then add the clip's own correction
    local p, r, y = SM.orient.flight(F.pitch, F.roll, F.yaw, SM.S.heat == true)
    local po, ro, yo = 0.0, 0.0, 0.0
    if SM.anim then po, ro, yo = SM.anim.offsets() end
    SetEntityRotation(F.ped, p + po, r + ro, y + yo, 2, true)
end

local function wallImpact(speed, at)
    if SM.time < (F.nextWall or 0) then return end
    F.nextWall = SM.time + 600
    sound('head_ground_smash', 0.7, at)
    ShakeGameplayCam('SMALL_EXPLOSION_SHAKE', SM.clamp(speed / 120.0, 0.2, 0.8))
    if SM.fx then SM.fx.ground(at, SM.clamp(speed / 30.0, 1.0, 4.0)) end
end

-- Remove the part of the velocity that drives into a surface
local function deflect(normal)
    local into = -SM.dot(F.vel, normal)
    if into <= 0.0 then return 0.0 end
    F.vel = F.vel + normal * into
    F.acc = ZERO
    if normal.z < -0.3 then F.boost = nil end
    return into
end

local function flyTick(dt)
    local ped = F.ped
    local pos = GetEntityCoords(ped)

    if IsPedInAnyVehicle(ped, false) or IsEntityAttached(ped) then
        endFlight(ZERO)
        return
    end
    applyCollision()
    SM.block(21, 22, 23, 24, 25, 30, 31, 36, 44, 45, 75, 140, 141, 142, 257, 263, 264)

    local dir, yaw = updateAim()
    local rad = math.rad(yaw)
    local right = vector3(math.cos(rad), math.sin(rad), 0.0)
    local forward = -GetDisabledControlNormal(0, 31)
    local strafe = GetDisabledControlNormal(0, 30)
    local vertical = 0.0
    if SM.held.up and SM.time - F.takeoffAt > 350 then vertical = 1.0 end
    if SM.held.down then vertical = vertical - 1.0 end

    -- gears: tap fast to shift up; letting go of forward drops back after a second
    local ahead = forward > 0.2 and not F.boost
    if ahead then
        F.gearUntil = 0
    elseif SM.time >= F.gearUntil then
        F.gear = 0
    end
    local fast = F.gear > 0 and ahead and not F.dash
    if not fast then
        F.rushAt, F.rushed = nil, false
    elseif not F.rushAt then
        F.rushAt = carried() and (SM.time - LAUNCH_MS) or SM.time
    end
    local launching = fast and SM.time - F.rushAt < LAUNCH_MS
    if fast and not launching then F.rushed = true end
    local hyper = fast and not launching and F.gear >= 2

    local cruise, quickSpeed = speedOf('speed'), speedOf('fastSpeed')
    local speed = cruise
    if launching then
        speed = F.rushed and (F.reached or quickSpeed) or cruise + math.max(0.0, quickSpeed - cruise) * 0.3
    elseif hyper then
        local base = speedOf('hyperSpeed')
        speed = base + math.max(0.0, Config.Flight.topSpeed - base) * (F.gear - 2) / (MAX_GEAR - 2)
    elseif fast then
        speed = quickSpeed
    end
    if not launching then F.reached = speed end

    local want = F.dash and dashVelocity(pos)
    if not SM.S.flying then return end
    local direct = want ~= nil
    if not want then
        local f, s = forward, strafe
        local length = math.sqrt(f * f + s * s)
        if length > 1.0 then f, s = f / length, s / length end
        want = dir * (f * speed) + right * (s * speed * 0.6) + UP * (vertical * speedOf('upSpeed'))
    end

    if F.boost then
        local boost = F.boost
        if boost.hold then
            boost.at = SM.time
            if not SM.held.fly then boost.hold = false end    -- the full fade starts at release
        end
        local x = (SM.time - boost.at) / boost.ms
        if x >= 1.0 or direct or vertical < 0.0 then
            F.coast = boost.launch and x >= 1.0 or nil
            F.boost = nil
        else
            -- a launch keeps a quarter of its speed to glide on
            local fade = boost.launch and 0.75 or 1.0
            want = boost.dir * (boost.speed * (1.0 - fade * x * x)) + right * (strafe * cruise * 0.6)
                + vector3(-math.sin(rad), math.cos(rad), 0.0) * (forward * cruise)
            direct = true
        end
    end

    if F.liftAt then
        local t = (SM.time - F.liftAt) / LIFT_MS
        if t < 1.0 then
            want = want + UP * (LIFT_HEIGHT * 12.0 * t * (1.0 - t) ^ 2 / (LIFT_MS / 1000.0))
        else
            F.liftAt = nil
        end
    end

    -- what physics did to last frame's velocity tells us about impacts
    local lastSpeed = #F.lastSet
    if F.solid and lastSpeed > 25.0 and HasEntityCollidedWithAnything(ped) then
        local actual = GetEntityVelocity(ped)
        if SM.dot(actual, F.lastSet) / lastSpeed < lastSpeed * 0.35 then
            wallImpact(lastSpeed, pos)
            F.vel, F.acc, F.boost, F.dash, F.coast = actual, ZERO, nil, nil, nil
            F.gear = 0
        end
    end

    if direct then
        F.vel, F.acc = want, ZERO
    else
        local now, goal = #F.vel, #want
        local w = EASE
        if fast and goal > now then w = 3.0 + 3.0 * now / goal
        elseif fast or now > cruise * 1.2 then w = 5.0 + now / 200.0 end
        -- after a launch he slows gently until the player steers
        if F.coast and (math.abs(forward) > 0.2 or math.abs(strafe) > 0.2 or vertical ~= 0.0 or now < 10.0) then
            F.coast = nil
        end
        if F.coast then w = 0.9 end
        F.vel, F.acc = damp(F.vel, F.acc, want, w, dt)
    end

    local spd = #F.vel
    local height
    local under = floorBelow(pos, math.max(4.0, -F.vel.z * dt * 3.0 + 2.0))
    if under then height = pos.z - under end

    -- touchdown: descending onto the ground
    local flatSpeed = math.sqrt(F.vel.x * F.vel.x + F.vel.y * F.vel.y)
    local diving = F.vel.z < -HARD_FALL and -F.vel.z > spd * 0.7
    local settling = vertical < 0.0 and flatSpeed < 8.0
    if height and not F.dash and not SM.S.dragging and F.vel.z < -0.05 and (settling or diving)
        and height + F.vel.z * dt < 1.15 and not IsEntityInWater(ped) then
        SM.S.velocity = F.vel
        M.land(-F.vel.z > HARD_FALL)
        return
    end

    local move = F.vel
    if height then
        local minimum = SM.S.dragging and 0.7 or 1.0
        if height + move.z * dt < minimum then
            F.vel = vector3(F.vel.x, F.vel.y, math.max(F.vel.z, 0.0))
            move = vector3(F.vel.x, F.vel.y, math.max(F.vel.z, (minimum - height) * 4.0))
        end
    end

    -- skim over water unless deliberately diving
    local hasWater, waterZ = GetWaterHeight(pos.x, pos.y, pos.z + 2.0)
    if hasWater and vertical >= 0.0 and want.z > -0.25 * #want and pos.z > waterZ + 0.3 and pos.z + move.z * dt < waterZ + 1.0 then
        F.vel = vector3(F.vel.x, F.vel.y, math.max(F.vel.z, 0.0))
        move = vector3(move.x, move.y, math.max(move.z, 0.0))
    end
    if hasWater and spd > 15.0 and pos.z - waterZ < 4.0 and pos.z > waterZ and SM.time >= (F.nextSpray or 0) then
        F.nextSpray = SM.time + 90
        fxOnce('core', 'ent_sht_water', vector3(pos.x, pos.y, waterZ), 1.5)
    end

    if F.hover == nil then F.hover = 0.0 end
    F.hover = F.hover + ((spd < 2.0 and 1.0 or 0.0) - F.hover) * math.min(1.0, dt * 1.2)
    local t = SM.time / 1000.0
    local bob = F.hover * (math.cos(t * 1.05) * 0.084 + math.cos(t * 1.9 + 1.0) * 0.038)

    spd = #F.vel
    if spd > WARP_SPEED then
        local target = pos + move * dt
        if F.solid then
            local ahead3 = SM.norm(move)
            local hit, coords, normal = ray(pos, target + ahead3 * 1.5)
            if hit then
                local into = deflect(normal)
                if into > 25.0 then wallImpact(into, coords) end
                target = coords + normal * 1.0
                F.gear = 0
            end
        end
        -- the 5th argument keeps the ped's tasks: false would drop the flight clip every frame
        SetEntityCoordsNoOffset(ped, target.x, target.y, target.z, true, true, false)
        SetEntityVelocity(ped, 0.0, 0.0, 0.0)
        F.lastSet = ZERO
    else
        SetEntityVelocity(ped, move.x, move.y, move.z + bob)
        F.lastSet = move
    end
    SM.S.velocity = F.vel

    local mode = 'hover'
    if hyper then mode = 'hyper'
    elseif F.dash or F.coast or (F.boost and F.boost.speed > 60.0) or (fast and (F.rushed or not launching)) then mode = 'fast'
    elseif flatSpeed > 5.0 or (SM.S.mode == 'fly' and flatSpeed > 2.0) then mode = 'fly' end
    local wasQuick = SM.S.mode == 'fast' or SM.S.mode == 'hyper'
    if mode == 'fast' or mode == 'hyper' then
        F.brakeUntil = nil
    elseif wasQuick then
        F.brakeUntil = SM.time + BRAKE_MS
    end
    setMode(mode)

    F.rushing = fast
    local pose = choosePose(mode, strafe, spd)
    if SM.anim then SM.anim.play(pose, true) end
    rotate(dir, yaw, strafe, mode, spd, dt)


    loopSound('flightHyper', mode == 'hyper', 1.0, 'fasterFlight_loop')
    loopSound('flightFast', mode == 'fast', 0.8, 'fastFlight_loop')
end

---Body yaw while flying (the ped's forward vector is useless once he is pitched); nil on the ground.
function M.heading()
    return SM.S.flying and F.yaw or nil
end

SM.on('key:fly', function(down)
    if not SM.S.active then return end
    ground.keyAt = SM.time
    if not down then return end
    local double = SM.time - ground.lastFly <= Config.Flight.doubleTapMs
    ground.lastFly = double and -10000 or SM.time
    if double then
        if SM.S.flying then
            M.land(false)
        else
            M.takeoff(false)
        end
    elseif not SM.S.flying then
        if canCharge(SM.ped) then
            ground.chargeStart, ground.crouched = SM.time, nil
        elseif SM.abilities then
            SM.abilities.hop()      -- cannot charge (carrying): jump at once
        end
    end
end)

SM.on('key:fast', function(down)
    if not down or not SM.S.flying then return end
    F.gear = math.min(F.gear + 1, MAX_GEAR)
    F.gearUntil = SM.time + 1000
end)

SM.on('key:freelook', function(down)
    if not down or not SM.S.flying then return end
    F.freelook = not F.freelook
    SM.S.freelook = F.freelook
    SM.notify(F.freelook and 'Looking around freely' or 'Steering follows the camera')
end)

function M.start()
    F = {}
    ground = { lastFly = -10000, keyAt = -10000 }
    SM.S.flying = false
    SM.S.mode = 'ground'
    SM.S.velocity = ZERO
end

function M.tick(dt)
    if SM.S.flying then
        flyTick(dt)
    else
        groundTick()
    end
end

-- Powers switched off in mid-air: keep him alive until he reaches the ground
local function cushion(ped)
    CreateThread(function()
        Wait(0)
        local limit = GetGameTimer() + 30000
        SetEntityInvincible(ped, true)
        while GetGameTimer() < limit and DoesEntityExist(ped) and not SM.S.active
            and IsEntityInAir(ped) and not IsEntityInWater(ped) do
            Wait(100)
        end
        Wait(1500)
        if not SM.S.active and DoesEntityExist(ped) then SetEntityInvincible(ped, false) end
    end)
end

function M.stop(reason)
    loopSound('flightFast', false, 0.0, 'fastFlight_loop')
    loopSound('flightHyper', false, 0.0, 'fasterFlight_loop')
    if SM.S.flying then
        local ped, velocity = F.ped, F.vel or ZERO
        local high = DoesEntityExist(ped) and GetEntityHeightAboveGround(ped) > 3.0
        local keep = vector3(velocity.x * 0.2, velocity.y * 0.2, 0.0)
        endFlight(keep)
        if high and reason ~= 'death' and DoesEntityExist(ped) then
            if reason == 'resource' then
                local pos = GetEntityCoords(ped)
                local found, z = GetGroundZFor_3dCoord(pos.x, pos.y, pos.z, false)
                if found then
                    SetEntityVelocity(ped, 0.0, 0.0, 0.0)
                    SetEntityCoordsNoOffset(ped, pos.x, pos.y, z + 1.0, false, false, false)
                end
            else
                cushion(ped)
            end
        end
    end
    SM.S.charge, SM.S.dragging, SM.S.flying, SM.S.mode, SM.S.velocity = nil, false, false, 'ground', ZERO
    F = {}
    ground = { lastFly = -10000, keyAt = -10000 }
end

SM.register('flight', M)
