-- Grabbing, carrying, throwing and finishing moves.
-- SM.carry.holding() / grab(entity, gentle) / release(velocity) / punch() / pose()
local M = {}
SM.carry = M

local held            -- what is in the hands right now
local pending = false -- a grab is waiting for approval or control
local thrown = {}     -- entities in flight, watched for their impact
local gen = 0         -- bumped on start/stop so late threads give up

local GRAB_REACH = 7.0
local CONTROL_MS = 1000
local BLOCKED = { 24, 25, 68, 69, 70, 91, 92, 140, 141, 142, 257, 263, 264 }
-- attach offsets relative to the local ped: { x, y, z, pitch, roll, yaw }
local PED_POSE = {
    gentle = { 0.0, 0.42, 0.18, 90.0, 0.0, 90.0 },
    carry  = { 0.22, 0.55, 0.12, 0.0, 0.0, 180.0 },
    tackle = { 0.0, 0.62, 0.05, -20.0, 0.0, 180.0 },
    drag   = { 0.38, 0.30, -0.55, -55.0, 0.0, 180.0 },
}

local function live(mine) return mine == gen and SM.S.active end

local function entityAlive(e) return e ~= nil and e ~= 0 and DoesEntityExist(e) end

local function controlled(e)
    return not NetworkGetEntityIsNetworked(e) or NetworkHasControlOfEntity(e)
end

local function fast()
    return SM.S.flying == true and (SM.S.mode == 'fast' or SM.S.mode == 'hyper')
end

local function occupants(veh)
    local list = {}
    for seat = -1, GetVehicleMaxNumberOfPassengers(veh) - 1 do
        local ped = GetPedInVehicleSeat(veh, seat)
        if ped ~= 0 then list[#list + 1] = ped end
    end
    return list
end

local function playerGone(serverId)
    local player = GetPlayerFromServerId(serverId)
    return player == -1 or not NetworkIsPlayerActive(player)
end

local function releasePlayer(serverId, velocity)
    CreateThread(function()
        SM.request('release', { target = serverId, velocity = velocity or vector3(0.0, 0.0, 0.0) })
    end)
end

---------------------------------------------------------------------------
-- Holding
---------------------------------------------------------------------------
function M.holding()
    return held and held.entity or nil
end

---Pose the local ped should show: 'carry' | 'lift' | 'gentle' | 'tackle' | 'drag' | nil
function M.pose()
    if not held then return nil end
    if held.kind == 'vehicle' then return 'lift' end
    if held.gentle then return 'gentle' end
    if held.dragging then return 'drag' end
    if fast() then return 'tackle' end
    return 'carry'
end

local function vehicleOffset(veh)
    local min = GetModelDimensions(GetEntityModel(veh))
    return vector3(0.0, 0.0, 1.05 - min.z)
end

local function attachPed(h, key)
    local p = PED_POSE[key]
    AttachEntityToEntity(h.entity, SM.ped, 0, p[1], p[2], p[3], p[4], p[5], p[6],
        false, false, false, true, 2, true)
    h.attached = key
end

local function setAlpha(h, alpha)
    if h.alpha == alpha then return end
    h.alpha = alpha
    SetEntityAlpha(h.entity, alpha, false)
    for _, ped in ipairs(occupants(h.entity)) do
        SetEntityAlpha(ped, alpha, false)
        h.faded[ped] = true
    end
end

-- Undo every change made to a carried entity. Never yields, safe from stop().
local function restore(h)
    local e = h.entity
    for ped in pairs(h.faded) do
        if DoesEntityExist(ped) then ResetEntityAlpha(ped) end
    end
    h.faded = {}
    if not entityAlive(e) or h.kind == 'player' then return end
    if not controlled(e) then NetworkRequestControlOfEntity(e) end
    ResetEntityAlpha(e)
    if IsEntityAttachedToEntity(e, SM.ped) then DetachEntity(e, true, true) end
    SetEntityCollision(e, true, true)
    if h.netId and NetworkDoesNetworkIdExist(h.netId) then SetNetworkIdCanMigrate(h.netId, true) end
    if h.kind == 'ped' then
        SM.anim.stopOn(e)
        SetPedCanRagdoll(e, true)
        SetBlockingOfNonTemporaryEvents(e, false)
        if not IsPedDeadOrDying(e, true) then ClearPedTasks(e) end
    else
        ActivatePhysics(e)
    end
    if not h.wasMission then SetEntityAsNoLongerNeeded(e) end
end

local function letGo()
    local h = held
    if not h then return nil end
    held = nil
    restore(h)
    if not SM.S.flying then SM.anim.clear() end
    return h
end

-- Place a ped on its feet in front of us instead of dropping it from the arms
local function setDown(h)
    local e = h.entity
    if h.kind ~= 'ped' or not entityAlive(e) or not controlled(e) then return end
    if GetEntityHeightAboveGround(SM.ped) > 3.0 then
        SetPedToRagdoll(e, 3000, 3000, 0, false, false, false)
        return
    end
    local at = GetOffsetFromEntityInWorldCoords(SM.ped, 0.0, 0.85, 0.0)
    SetEntityCoordsNoOffset(e, at.x, at.y, at.z, false, false, false)
    SetEntityRotation(e, 0.0, 0.0, GetEntityHeading(SM.ped), 2, true)
end

local function drop()
    local h = letGo()
    if not h then return end
    if h.kind == 'player' then
        releasePlayer(h.serverId)
        return
    end
    if not entityAlive(h.entity) then return end
    if h.gentle then
        setDown(h)
    elseif h.kind == 'ped' then
        SetPedToRagdoll(h.entity, 2500, 3500, 0, false, false, false)
        local v = SM.S.velocity or GetEntityVelocity(SM.ped)
        SetEntityVelocity(h.entity, v.x, v.y, v.z - 1.0)
    else
        local v = SM.S.velocity or GetEntityVelocity(SM.ped)
        SetEntityVelocity(h.entity, v.x, v.y, v.z - 1.0)
    end
end

---------------------------------------------------------------------------
-- Grab
---------------------------------------------------------------------------
local function grabbable(e)
    if not entityAlive(e) or e == SM.ped then return false end
    if IsEntityAPed(e) then
        return IsPedHuman(e) and not IsPedInAnyVehicle(e, false) and not IsEntityAttached(e)
    end
    return IsEntityAVehicle(e) and not IsEntityAttached(e) and GetPedInVehicleSeat(e, -1) ~= SM.ped
end

local function wantsGentle(ped)
    if IsPedDeadOrDying(ped, true) then return false end
    if SM.held.down and not SM.S.flying then return true end
    if SM.settings.vehicleAction == 3 and not fast() then return true end
    -- someone hurt and not fighting is being rescued
    return IsPedRagdoll(ped) and not fast() and not IsPedInMeleeCombat(ped) and not IsPedShooting(ped)
end

local function take(entity, gentle, mine)
    local isPed = IsEntityAPed(entity)
    local serverId = isPed and IsPedAPlayer(entity) and SM.playerOf(entity) or nil
    if isPed and IsPedAPlayer(entity) and not serverId then return end
    local netId = SM.netId(entity)

    if serverId then
        if not SM.request('grab', { target = serverId, gentle = gentle }) then
            SM.notify('You cannot grab that player', 'error')
            return
        end
        if not live(mine) or held or not entityAlive(entity) then
            releasePlayer(serverId)
            return
        end
        held = { entity = entity, kind = 'player', serverId = serverId, gentle = gentle,
            faded = {}, since = SM.time, lost = 0.0 }
    else
        if netId and not SM.request('grab', { netId = netId }) then return end
        if not live(mine) or held or not grabbable(entity) then return end
        if SM.hijack then SM.hijack.loose(entity) end
        if not SM.control(entity, CONTROL_MS) then
            SM.notify('Could not get hold of it', 'error')
            return
        end
        if not live(mine) or held or not grabbable(entity) then return end

        local h = { entity = entity, kind = isPed and 'ped' or 'vehicle', netId = netId,
            wasMission = IsEntityAMissionEntity(entity), faded = {}, since = SM.time, lost = 0.0 }
        SetEntityAsMissionEntity(entity, true, true)
        if netId then SetNetworkIdCanMigrate(netId, false) end
        FreezeEntityPosition(entity, false)
        for i = #thrown, 1, -1 do
            if thrown[i].entity == entity then table.remove(thrown, i) end
        end
        held = h

        if isPed then
            h.body = IsPedDeadOrDying(entity, true)
            h.gentle = not h.body and gentle
            if not h.body then
                ClearPedTasksImmediately(entity)
                SetBlockingOfNonTemporaryEvents(entity, true)
                SM.anim.once('held', entity, { loop = true })
            end
            SetPedCanRagdoll(entity, false)
            attachPed(h, h.gentle and 'gentle' or (fast() and 'tackle' or 'carry'))
        else
            local at = GetEntityCoords(entity)
            local from = GetOffsetFromEntityGivenWorldCoords(SM.ped, at.x, at.y, at.z)
            h.from, h.offset = from, vehicleOffset(entity)
            h.lift = 0.0
            SetEntityCollision(entity, false, false)
            AttachEntityToEntity(entity, SM.ped, 0, from.x, from.y, from.z, 0.0, 0.0, 0.0,
                false, false, false, false, 2, true)
        end
    end
    SM.sound('pickup_ped_weapon1', 1.0,SM.coords, true)
end

---Take hold of a ped or vehicle. Returns at once; true means the attempt started.
function M.grab(entity, gentle)
    if not SM.S.active or held or pending or not grabbable(entity) then return false end
    if IsPedInAnyVehicle(SM.ped, false) then return false end
    if #(GetEntityCoords(entity) - SM.coords) > 12.0 then return false end
    if gentle == nil then gentle = IsEntityAPed(entity) and wantsGentle(entity) end
    pending = true
    local mine = gen
    CreateThread(function()
        local ok, err = pcall(take, entity, gentle == true, mine)
        if mine == gen then pending = false end
        if not ok then print(('[superman] carry.grab: %s'):format(err)) end
    end)
    return true
end

local function findTarget()
    local lock = SM.lockTarget()
    if lock and grabbable(lock) then return lock end
    local _, aimed = SM.aim(40.0)
    if aimed and grabbable(aimed) then return aimed end
    local ped = SM.pools.closestPed(SM.coords, 3.5, SM.ped)
    if ped and grabbable(ped) then return ped end
    local veh = SM.pools.closestVehicle(SM.coords, GRAB_REACH)
    if veh and grabbable(veh) then return veh end
    return nil
end

local function grabKey()
    if held then
        if not held.busy then drop() end
        return
    end
    -- with a gun or thrown weapon out the same button means "aim"
    if pending or IsPedInAnyVehicle(SM.ped, false) or IsPedArmed(SM.ped, 6) then return end
    local target = findTarget()
    if not target then return end
    if #(GetEntityCoords(target) - SM.coords) <= GRAB_REACH then
        M.grab(target)
    elseif SM.flight then
        SM.sound('basic_move_sound_short_2', 1.0,SM.coords, false)
        SM.flight.flyTo(target, IsEntityAVehicle(target) and 4.0 or 1.8, function()
            M.grab(target)
        end)
    end
end

---------------------------------------------------------------------------
-- Throwing
---------------------------------------------------------------------------
-- Velocity that lands on the point under the crosshair
local function aimVelocity()
    local to = SM.aim(Config.Combat.lockRange)
    local _, dir = SM.camera()
    local way = to and (to - SM.coords) or dir
    if #way < 3.0 then way = dir end
    local speed = Config.Combat.throwSpeed
    local velocity = SM.norm(way) * speed
    local seconds = math.min(#way / speed, 2.5)
    velocity = velocity + vector3(0.0, 0.0, 4.9 * seconds + 1.0)
    if SM.S.velocity then
        velocity = velocity + dir * math.max(0.0, SM.dot(SM.S.velocity, dir))
    end
    return velocity
end

local function faceCamera()
    if SM.S.flying then return end
    local _, dir = SM.camera()
    SetEntityHeading(SM.ped, GetHeadingFromVector_2d(dir.x, dir.y))
end

-- The launch is already approved; detach, send it flying and watch for the hit
local function fling(velocity)
    local h = letGo()
    if not h or not entityAlive(h.entity) then return end
    local e = h.entity
    if not controlled(e) then return end
    if h.kind == 'ped' then
        SetPedToRagdoll(e, 5000, 6000, 0, false, false, false)
    else
        -- start clear of the ground and of us
        local at = GetOffsetFromEntityInWorldCoords(SM.ped, 0.0, 1.5, h.offset.z)
        SetEntityCoordsNoOffset(e, at.x, at.y, at.z, false, false, false)
    end
    SetEntityVelocity(e, velocity.x, velocity.y, velocity.z)
    if h.kind == 'vehicle' then
        -- off-centre push for a tumble
        ApplyForceToEntity(e, 1, 0.0, 0.0, -3.0, 0.0, 2.0, 0.0, 0, true, true, true, false, true)
    end
    thrown[#thrown + 1] = { entity = e, kind = h.kind, netId = h.netId, velocity = velocity,
        born = SM.time, peak = 0.0 }
    SM.sound('basic_move_sound_short_1', 1.0,SM.coords, true)
end

local function throwHeld(velocity)
    local h = held
    if not h or h.busy then return end
    if h.kind == 'player' then
        letGo()
        releasePlayer(h.serverId, velocity or aimVelocity())
        SM.anim.once('throw', SM.ped)
        return
    end
    h.busy = true
    local mine = gen
    CreateThread(function()
        if h.netId and not SM.request('launch', { netId = h.netId }) then
            h.busy = false
            return
        end
        if not live(mine) or held ~= h then return end
        if not velocity then
            faceCamera()
            SM.anim.once(h.kind == 'vehicle' and 'throwCar' or 'throw', SM.ped)
            Wait(450)
            if not live(mine) or held ~= h then return end
        end
        fling(velocity or aimVelocity())
    end)
end

---Let go. With a velocity the held thing is thrown that way, without it is put down.
function M.release(velocity)
    if not held then return end
    if velocity and #velocity > 1.0 then
        throwHeld(velocity)
    else
        drop()
    end
end

---------------------------------------------------------------------------
-- Finishing moves
---------------------------------------------------------------------------
local function killPed(ped)
    if not SM.control(ped, 300) then return end
    SM.AC.weaponDamage(ped, GetEntityHealth(ped))
    SetEntityHealth(ped, 0)
end

local function strike(h, snap)
    h.busy = true
    local mine = gen
    CreateThread(function()
        local force = GetEntityForwardVector(SM.ped) * Config.Combat.punchForce
        if h.netId and not SM.request('punch', { netId = h.netId, force = force }) then
            h.busy = false
            return
        end
        if not live(mine) or held ~= h then return end
        SM.anim.once(snap and 'snap' or 'jab', SM.ped)
        SM.anim.once(snap and 'snapped' or 'jabbed', h.entity)
        Wait(snap and 800 or 350)
        if not live(mine) or held ~= h or not entityAlive(h.entity) then return end
        if snap then
            SM.sound('necksnap2', 1.0,SM.coords, true)
            local ped = h.entity
            letGo()
            killPed(ped)
            return
        end
        h.jabs = (h.jabs or 0) + 1
        SM.sound(h.jabs % 2 == 1 and 'hPunch_1' or 'hPunch_2', 1.0,SM.coords, true)
        if h.jabs >= 3 then
            h.busy = false
            throwHeld(SM.norm(select(2, SM.camera())) * Config.Combat.throwSpeed)
            return
        end
        Wait(200)
        h.busy = false
    end)
end

---Punch while holding: jab combo at speed, neck snap with 'down' held, otherwise throw.
function M.punch()
    local h = held
    if not h or h.busy then return end
    if h.kind == 'ped' and not h.body and not h.gentle then
        if fast() then return strike(h, false) end
        if SM.held.down then return strike(h, true) end
    end
    throwHeld()
end

---------------------------------------------------------------------------
-- Impacts of thrown things
---------------------------------------------------------------------------
local function impact(t)
    local e = t.entity
    local at = GetEntityCoords(e)
    if t.kind == 'ped' then
        SM.fx.ground(at, 0.8)
        SM.sound('bPunch_1', 1.0,at, true)
        if t.peak > 18.0 then CreateThread(function() killPed(e) end) end
        return
    end
    SM.fx.ground(at, 2.0)
    SM.sound('pickup_smash_explode', 1.0,at, true)
    if not SM.settings.destruction then return end
    if SM.settings.invincible or #(at - SM.coords) > 7.0 then
        SM.explode(at, 1.0, 1.0)
    end
    CreateThread(function()
        if not SM.control(e, 500) then return end
        SM.AC.weaponDamage(e, 1000.0)
        for window = 0, 7 do SmashVehicleWindow(e, window) end
        SetVehicleBodyHealth(e, 100.0)
        SetVehicleEngineHealth(e, -100.0)
        SetVehicleDamage(e, 0.0, 1.0, 0.3, 500.0, 100.0, true)
    end)
end

local function watchThrown()
    for i = #thrown, 1, -1 do
        local t = thrown[i]
        local age = SM.time - t.born
        if not entityAlive(t.entity) or age > (t.kind == 'ped' and 12000 or 20000) then
            table.remove(thrown, i)
        else
            local speed = GetEntitySpeed(t.entity)
            t.peak = math.max(t.peak, speed)
            if age < 100 and controlled(t.entity) then
                SetEntityVelocity(t.entity, t.velocity.x, t.velocity.y, t.velocity.z)
            end
            if age < 400 then SetEntityNoCollisionEntity(t.entity, SM.ped, true) end
            if age > 200 and t.peak > 8.0 and (speed < t.peak * 0.45 or HasEntityCollidedWithAnything(t.entity)) then
                table.remove(thrown, i)
                impact(t)
            end
        end
    end
end

---------------------------------------------------------------------------
-- Per frame
---------------------------------------------------------------------------
local function dragDust(h)
    if SM.time < (h.nextDust or 0) then return end
    h.nextDust = SM.time + 150
    local at = GetEntityCoords(h.entity)
    SM.fx.ground(at, 0.6)
end

local function holdPed(h)
    local speed = SM.S.velocity and #SM.S.velocity or 0.0
    h.dragging = not h.gentle and SM.S.flying == true and speed > 5.0
        and GetEntityHeightAboveGround(SM.ped) < 1.8
    local key = h.gentle and 'gentle' or (h.dragging and 'drag') or (fast() and 'tackle') or 'carry'
    if h.attached ~= key or not IsEntityAttachedToEntity(h.entity, SM.ped) then attachPed(h, key) end
    SetEntityNoCollisionEntity(h.entity, SM.ped, true)
    if h.dragging then dragDust(h) end
end

local function holdVehicle(h, dt)
    if h.lift < 1.0 or not IsEntityAttachedToEntity(h.entity, SM.ped) then
        h.lift = math.min(1.0, h.lift + dt * 2.2)
        local k = h.lift * h.lift * (3.0 - 2.0 * h.lift)
        local at = h.from + (h.offset - h.from) * k
        AttachEntityToEntity(h.entity, SM.ped, 0, at.x, at.y, at.z, 0.0, 0.0, 0.0,
            false, false, false, false, 2, true)
        setAlpha(h, math.floor(SM.lerp(255, 130, k)))
    end
    SetEntityNoCollisionEntity(h.entity, SM.ped, true)
end

function M.tick(dt)
    if #thrown > 0 then watchThrown() end
    local h = held
    if not h then return end
    for i = 1, #BLOCKED do SM.block(BLOCKED[i]) end

    if not entityAlive(h.entity) or IsPedInAnyVehicle(SM.ped, false) then
        drop()
        return
    end

    if h.kind == 'player' then
        -- the victim's own client attaches itself to us
        -- far away after the attach had time to happen: the server let go, or it never took
        local strayed = SM.time - h.since > 3000 and #(GetEntityCoords(h.entity) - SM.coords) > 100.0
        if strayed or playerGone(h.serverId) or IsPedDeadOrDying(h.entity, true) or SM.time - h.since > 60000 then
            drop()
            return
        end
    else
        if not controlled(h.entity) then
            NetworkRequestControlOfEntity(h.entity)
            h.lost = h.lost + dt
            if h.lost > 1.5 then drop() end
            return
        end
        h.lost = 0.0
        if h.kind == 'ped' then
            if not h.body and IsPedDeadOrDying(h.entity, true) then h.body, h.gentle = true, false end
            holdPed(h)
        else
            holdVehicle(h, dt)
        end
    end

    -- while airborne the flight module picks the pose (see M.pose)
    if not SM.S.flying and not h.busy then SM.anim.play(M.pose()) end
end

function M.start()
    gen = gen + 1
    held, pending, thrown = nil, false, {}
end

function M.stop()
    gen = gen + 1
    pending = false
    thrown = {}
    local h = held
    if not h then return end
    held = nil
    restore(h)
    SM.anim.clear()
    if h.kind == 'player' then
        releasePlayer(h.serverId)
    elseif h.gentle then
        setDown(h)
    end
end

SM.on('key:grab', function(down)
    if down then CreateThread(grabKey) end
end)

SM.register('carry', M)
