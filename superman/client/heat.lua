-- Heat vision: five beam types, glowing eyes, burning, slicing and the big blast.
local M = {}
SM.heat = SM.heat or {}

local HEAD = 31086
local BURN, SLICE, BLAST, HEADS, BURNSLICE = 1, 2, 3, 4, 5
local BLAST_CHARGE = 3.0
local BEHIND = -0.2     -- forward component of the aim direction below which it counts as behind him

local mode = BURN
local firing = false
local blastTime = 0.0
local nextDamage, nextBeam, nextImpact, nextBlast, nextLook, nextPrune = 0, 0, 0, 0, 0, 0
local hot = {}          -- entity -> exposure data
local approved = {}     -- entity -> { ok, expires }
local playerNext = {}   -- server id -> next request time
local requests = {}     -- recent request times (server allows 14/s)

local function destructive()
    return not SM.settings or SM.settings.destruction ~= false
end

local function held()
    return SM.carry and SM.carry.holding and SM.carry.holding() or nil
end

local function bodyForward()
    local yaw = math.rad(SM.flight and SM.flight.heading and SM.flight.heading() or GetEntityHeading(SM.ped))
    return vector3(-math.sin(yaw), math.cos(yaw), 0.0)
end

local function isBehind(point, from)
    return SM.dot(SM.norm(point - from), bodyForward()) < BEHIND
end

local function eyePositions(ped)
    return GetPedBoneCoords(ped, HEAD, 0.06, 0.095, 0.032),
        GetPedBoneCoords(ped, HEAD, 0.06, 0.095, -0.032)
end

function SM.heat.getMode() return mode end

function SM.heat.setMode(index)
    index = math.floor(tonumber(index) or 0)
    if not SM.HeatModes[index] then return end
    mode, blastTime = index, 0.0
    if SM.S.active then SM.S.heatMode = index end
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
local function quad(a, b, widthA, widthB, cam, r, g, b_, alpha)
    local side = SM.norm(SM.cross(b - a, cam - (a + b) * 0.5))
    local p1, p2 = a + side * widthA, a - side * widthA
    local p3, p4 = b + side * widthB, b - side * widthB
    -- DrawPoly is one-sided, so both windings are drawn
    DrawPoly(p1.x, p1.y, p1.z, p2.x, p2.y, p2.z, p3.x, p3.y, p3.z, r, g, b_, alpha)
    DrawPoly(p3.x, p3.y, p3.z, p2.x, p2.y, p2.z, p1.x, p1.y, p1.z, r, g, b_, alpha)
    DrawPoly(p2.x, p2.y, p2.z, p4.x, p4.y, p4.z, p3.x, p3.y, p3.z, r, g, b_, alpha)
    DrawPoly(p3.x, p3.y, p3.z, p4.x, p4.y, p4.z, p2.x, p2.y, p2.z, r, g, b_, alpha)
end

local function sphere(p, size, r, g, b, alpha)
    DrawMarker(28, p.x, p.y, p.z, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, size, size, size,
        r, g, b, alpha, false, false, 2, false, nil, nil, false)
end

local function drawBeam(from, to, big, cam)
    local c = Config.Laser.color
    local flicker = 0.9 + 0.1 * math.sin(SM.time * 0.031)
    local k = (big and 5.0 or 1.0) * flicker
    quad(from, to, 0.012 * k, 0.05 * k, cam, c[1], c[2], c[3], 110)
    quad(from, to, 0.004 * k, 0.016 * k, cam, 255, 210, 190, 235)
    DrawLine(from.x, from.y, from.z, to.x, to.y, to.z, 255, 235, 225, 255)
end

local function drawEyes(left, right, strong)
    local c = Config.Laser.color
    local size = strong and 0.022 or 0.014
    sphere(left, size, c[1], c[2], c[3], 220)
    sphere(right, size, c[1], c[2], c[3], 220)
    SM.fx.light((left + right) * 0.5, c, strong and 2.0 or 0.9, strong and 4.0 or 2.0)
end

---------------------------------------------------------------------------
-- Targeting
---------------------------------------------------------------------------
local function isPed(e) return e and DoesEntityExist(e) and IsEntityAPed(e) end

local function autoHead(target, from)
    local radius = SM.clamp(#(target - from) * 0.25, 4.0, 25.0)
    local ped = SM.pools.closestPed(target, radius, SM.ped)
    if not isPed(ped) or ped == SM.ped or ped == held() or IsEntityDead(ped) then return nil end
    if IsPedAPlayer(ped) and not Config.AllowLaserPlayers then return nil end
    if not HasEntityClearLosToEntity(SM.ped, ped, 17) then return nil end
    local _, look = SM.camera()
    if SM.dot(SM.norm(GetEntityCoords(ped) - from), look) <= 0.0 then return nil end
    return GetPedBoneCoords(ped, HEAD, 0.0, 0.0, 0.0), ped
end

local function resolveTarget(center)
    local target, entity, hit, normal = SM.aim(Config.Laser.range)
    if not target then return nil end
    if entity == SM.ped or entity == 0 then entity = nil end
    -- the camera ray and the eye ray differ: whatever blocks the eyes wins
    local way = SM.norm(target - center)
    local blocked, point, n, other = SM.raycast(center + way * 0.3, target + way * 0.4, SM.ped)
    if blocked and #(point - center) < #(target - center) - 0.5 then
        target, normal, hit = point, n, true
        entity = (other and other ~= 0 and other ~= SM.ped and DoesEntityExist(other)) and other or nil
    end
    if mode == HEADS and not (SM.lockTarget and SM.lockTarget()) then
        local head, ped = autoHead(target, center)
        if head then return head, ped, true, nil end
    end
    if entity and not (IsEntityAPed(entity) or IsEntityAVehicle(entity)) then entity = nil end
    return target, entity, hit, normal
end

-- Flying with the aim behind him (a lock or a fast camera swing): beam ahead instead
local function aimAhead(center)
    local forward = bodyForward()
    local _, look = SM.camera()
    if SM.dot(look, forward) <= 0.0 then look = forward end
    local hit, point, normal, entity = SM.raycast(center + look * 0.3, center + look * Config.Laser.range, SM.ped)
    if entity and not (IsEntityAPed(entity) or IsEntityAVehicle(entity)) then entity = nil end
    return point, entity, hit, normal
end

---------------------------------------------------------------------------
-- Damage
---------------------------------------------------------------------------
local function requestSlot(now)
    for i = #requests, 1, -1 do
        if now - requests[i] > 1000 then table.remove(requests, i) end
    end
    if #requests >= 10 then return false end
    requests[#requests + 1] = now
    return true
end

-- One server approval covers an entity for two seconds.
local function isApproved(entity, netId, now)
    local a = approved[entity]
    if a and now < a.expires then return a.ok end
    if not requestSlot(now) then return false end
    local pending = { ok = false, expires = now + 3000 }
    approved[entity] = pending
    CreateThread(function()
        local ok = SM.request('laser', { netId = netId })
        pending.ok = ok == true
        pending.expires = GetGameTimer() + 2000
    end)
    return false
end

local function hurtPlayer(ped, now)
    if not Config.AllowLaserPlayers then return end
    local id = SM.playerOf(ped)
    if not id or now < (playerNext[id] or 0) or not requestSlot(now) then return end
    playerNext[id] = now + 250
    CreateThread(function() SM.request('laser', { target = id }) end)
end

local function hurtPed(ped, data, point, dir, big)
    if IsEntityDead(ped) then return end
    local amount = Config.Laser.damagePerTick * (big and 3 or 1)
    SM.AC.weaponDamage(ped, amount)

    local head = GetPedBoneCoords(ped, HEAD, 0.0, 0.0, 0.0)
    local onHead = mode == HEADS or #(point - head) < 0.35
    local slicing = mode == SLICE or mode == BURNSLICE
    local popping = (mode == HEADS and data.time > 0.15) or (mode == BLAST and big)

    if (slicing and data.time > 0.2) or popping then
        local part = (onHead or popping) and 'head' or 'limb'
        if not data.cut[part] then
            data.cut[part] = true
            if SM.gore.sever(ped, part, dir) then return end
        end
    end
    if popping then
        SetEntityHealth(ped, 0)
        return
    end

    ApplyDamageToPed(ped, math.floor(slicing and amount * 1.6 or amount), false)
    if (mode == BURN or mode == BURNSLICE or mode == BLAST) and data.time > 0.8
        and not IsEntityOnFire(ped) and not IsEntityInWater(ped) then
        StartEntityFire(ped)
    end
end

local WHEELS = { { 'wheel_lf', 0 }, { 'wheel_rf', 1 }, { 'wheel_lr', 4 }, { 'wheel_rr', 5 } }

local function burstTyre(vehicle, point)
    for i = 1, #WHEELS do
        local bone = GetEntityBoneIndexByName(vehicle, WHEELS[i][1])
        if bone ~= -1 and #(GetWorldPositionOfEntityBone(vehicle, bone) - point) < 0.7
            and not IsVehicleTyreBurst(vehicle, WHEELS[i][2], false) then
            SetVehicleTyreBurst(vehicle, WHEELS[i][2], true, 1000.0)
        end
    end
end

local function cutDoor(vehicle, point)
    local best, bestDist = nil, 2.2
    for door = 0, 5 do
        if GetIsDoorValid(vehicle, door) and not IsVehicleDoorDamaged(vehicle, door) then
            local d = #(GetEntryPositionOfDoor(vehicle, door) - point)
            if d < bestDist then best, bestDist = door, d end
        end
    end
    if not best then return end
    SetVehicleDoorBroken(vehicle, best, false)
    SM.sound('laser_cut_metal', 0.9, point, true)
end

local function hurtVehicle(vehicle, data, point, big)
    local amount = Config.Laser.damagePerTick * (big and 3 or 1)
    SM.AC.weaponDamage(vehicle, amount)
    local offset = GetOffsetFromEntityGivenWorldCoords(vehicle, point.x, point.y, point.z)
    SetVehicleDamage(vehicle, offset.x, offset.y, offset.z, big and 400.0 or 60.0, big and 1.0 or 0.25, true)
    SetVehicleBodyHealth(vehicle, math.max(0.0, GetVehicleBodyHealth(vehicle) - amount * 0.6))
    local engine = math.max(-400.0, GetVehicleEngineHealth(vehicle) - amount * 1.5)
    SetVehicleEngineHealth(vehicle, engine)
    burstTyre(vehicle, point)

    local slicing = mode == SLICE or mode == BURNSLICE
    if slicing then
        local now = GetGameTimer()
        if now >= (data.nextCut or 0) and data.time > 0.3 then
            data.nextCut = now + 500
            cutDoor(vehicle, point)
        end
        if data.time > 1.2 and IsThisModelAHeli(GetEntityModel(vehicle)) then
            SetHeliMainRotorHealth(vehicle, 0.0)
            SetHeliTailRotorHealth(vehicle, 0.0)
        end
    end

    local wrecked = (mode ~= SLICE and data.time > 2.5) or (mode == BLAST and big) or engine <= -300.0
    if wrecked and not data.blown then
        data.blown = true
        SetVehiclePetrolTankHealth(vehicle, -1.0)
        SM.explode(GetEntityCoords(vehicle), 1.0, 1.0)
    end
end

local function damage(entity, point, dir, big, now)
    if IsEntityAPed(entity) and IsPedAPlayer(entity) then
        hurtPlayer(entity, now)
        return
    end
    if IsEntityAVehicle(entity) and not destructive() then return end

    local data = hot[entity]
    if not data or now - data.seen > 600 then
        data = { time = 0.0, cut = {}, seen = now }
        hot[entity] = data
    end
    data.time = data.time + math.min(0.2, (now - data.seen) / 1000.0)
    data.seen = now
    if data.busy then return end

    local netId = SM.netId(entity)
    if netId and not isApproved(entity, netId, now) then return end

    data.busy = true
    CreateThread(function()
        if SM.control(entity, 250) and SM.S.active and DoesEntityExist(entity) then
            if IsEntityAPed(entity) then
                hurtPed(entity, data, point, dir, big)
            else
                hurtVehicle(entity, data, point, big)
            end
        end
        data.busy = false
    end)
end

local function prune(now)
    for entity, data in pairs(hot) do
        if now - data.seen > 5000 or not DoesEntityExist(entity) then hot[entity] = nil end
    end
    for entity, a in pairs(approved) do
        if now > a.expires then approved[entity] = nil end
    end
end

---------------------------------------------------------------------------
-- World impact
---------------------------------------------------------------------------
local function impact(target, entity, normal, now)
    if now < nextImpact then return end
    nextImpact = now + 140
    local wet, height = GetWaterHeight(target.x, target.y, target.z)
    if wet and height >= target.z - 0.4 then
        SM.fx.once('core', 'exp_sht_steam', vector3(target.x, target.y, height), 1.2)
        return
    end
    SM.fx.once('core', 'bul_carmetal', target, 1.4)
    SM.fx.once('core', 'ent_brk_sparking_wires', target, 0.6)
    if not entity and mode ~= SLICE and destructive() then
        SM.trail.add(target, normal)
    end
end

---------------------------------------------------------------------------
-- Firing
---------------------------------------------------------------------------
local function face(target, center, now, dt)
    local ped = SM.ped
    if now >= nextLook then
        nextLook = now + 150
        -- looking at something behind him wrenches the head and torso round
        if isBehind(target, center) then
            TaskClearLookAt(ped)
        else
            TaskLookAtCoord(ped, target.x, target.y, target.z, 600, 2048, 3)
        end
    end
    -- the body pose belongs to the flight module (it reads SM.S.heat), so that
    -- it cannot fight the landing, charge or carry poses
    if SM.S.flying then return end
    if GetEntitySpeed(ped) < 0.5 and not IsPedRagdoll(ped) then
        -- turn with the camera; a point near his feet or behind it must not spin him round
        local d = target - SM.coords
        local flat = math.sqrt(d.x * d.x + d.y * d.y)
        local _, _, rot = SM.camera()
        local yaw = rot.z
        if flat > 1.0 then
            local toTarget = GetHeadingFromVector_2d(d.x, d.y)
            if (SM.lockTarget and SM.lockTarget())
                or (flat > 2.5 and math.abs(SM.orient.delta(toTarget, yaw)) < 90.0) then
                yaw = toTarget
            end
        end
        SM.orient.faceYaw(ped, yaw, dt)
    end
end

local function cease()
    if not firing then return end
    firing, blastTime = false, 0.0
    SM.S.heat, SM.S.heatCharge = false, nil
    SM.setState('heat', false)
    SM.loopSound('laser', false, 0.0, 'laserLoop1')
    SM.sound('sentry_light_blast_loop_end', 0.8, SM.coords, true)
    TaskClearLookAt(SM.ped)
end

local function fire(dt, left, right)
    local now = SM.time
    if not firing then
        firing = true
        SM.S.heat = true
        SM.setState('heat', true)
        SM.sound('laser_start_1', 0.9, SM.coords, true)
    end

    local big = false
    if mode == BLAST then
        local was = blastTime
        blastTime = blastTime + dt
        big = blastTime >= BLAST_CHARGE
        SM.S.heatCharge = math.min(1.0, blastTime / BLAST_CHARGE)
        if big and was < BLAST_CHARGE then
            SM.sound('sentry_light_blast_shoot', 1.0, SM.coords, true)
            SM.fx.flash(255, 80, 40, 90, 250)
        end
    else
        SM.S.heatCharge = nil
    end

    local center = (left + right) * 0.5
    local target, entity, hit, normal = resolveTarget(center)
    if not target then return end
    if SM.S.flying and isBehind(target, center) then
        target, entity, hit, normal = aimAhead(center)
    end
    local dir = SM.norm(target - center)
    local length = #(target - center)

    face(target, center, now, dt)
    SM.loopSound('laser', true, big and 1.0 or 0.8, 'laserLoop1')

    local cam = GetFinalRenderedCamCoord()
    drawBeam(left, target, big, cam)
    drawBeam(right, target, big, cam)

    local color = Config.Laser.color
    local flicker = 1.0 + 0.2 * math.sin(now * 0.031)
    SM.fx.light(target, color, big and 14.0 or 6.0, (big and 14.0 or 7.0) * flicker)
    for i = 1, 3 do
        local d = math.min(length, 40.0) * i / 4.0
        if d > 1.6 then SM.fx.light(center + dir * d, color, 3.0, big and 4.0 or 2.0) end
    end

    if hit or entity then
        sphere(target, big and 0.45 or 0.07, color[1], color[2], color[3], big and 130 or 200)
        impact(target, entity, normal, now)
    end

    if entity and DoesEntityExist(entity) and now >= nextDamage then
        nextDamage = now + 100
        damage(entity, target, dir, big, now)
    end

    if big and hit and destructive() and now >= nextBlast and length > 6.0 then
        nextBlast = now + 450
        SM.explode(target, 1.0, 0.8)
    end

    if now >= nextBeam then
        nextBeam = now + 100
        TriggerServerEvent(SM.E.beam, target, mode)
    end
end

function M.tick(dt)
    -- number keys 1, 2, 3 and 5 belong to the powers, not the weapon wheel
    SM.block(157, 158, 159, 160, 161, 162, 163, 164, 165)

    if SM.S.heatMode and SM.S.heatMode ~= mode then SM.heat.setMode(SM.S.heatMode) end

    local wants = SM.held.heat == true and not IsPedInAnyVehicle(SM.ped, false)
        and not IsPedRagdoll(SM.ped) and not IsNuiFocused() and not IsPauseMenuActive()
    if not wants then cease() end

    if wants or SM.S.eyes then
        local left, right = eyePositions(SM.ped)
        drawEyes(left, right, wants)
        if wants then fire(dt, left, right) end
    end

    if SM.time >= nextPrune then
        nextPrune = SM.time + 2000
        prune(SM.time)
    end
end

function M.start()
    firing, blastTime = false, 0.0
    nextDamage, nextBeam, nextImpact, nextBlast, nextLook, nextPrune = 0, 0, 0, 0, 0, 0
    SM.S.heat, SM.S.eyes, SM.S.heatMode = false, false, mode
end

function M.stop()
    cease()
    firing = false
    SM.S.heat, SM.S.eyes = false, false
    SM.setState('heat', false)
    SM.setState('eyes', false)
    SM.loopSound('laser', false, 0.0, 'laserLoop1')
    hot, approved, playerNext, requests = {}, {}, {}, {}
end

SM.on('key:eyes', function(down)
    if not down then return end
    SM.S.eyes = not SM.S.eyes
    SM.setState('eyes', SM.S.eyes)
    SM.sound(SM.S.eyes and 'glowingEyes_on' or 'glowingEyes_off', 0.9, SM.coords, true)
end)

SM.on('key:heatNext', function(down)
    if not down then return end
    SM.heat.setMode(mode % #SM.HeatModes + 1)
    SM.notify('Heat vision: ' .. SM.HeatModes[mode])
end)

SM.register('heat', M)
