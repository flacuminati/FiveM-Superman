-- Stopping vehicles, pulling people out and getting in.
-- SM.hijack.start(vehicle|nil) / busy() / loose(vehicle)
local M = {}
SM.hijack = M

local busy = false
local halted          -- { vehicle, velocity, airborne } while we hold a vehicle still
local gen = 0

-- SM.settings.vehicleAction
local GRAB, RIP, GENTLE, RIP_IN, GET_IN = 1, 2, 3, 4, 5
local NO_DOOR_CLASS = { [8] = true, [13] = true, [14] = true }
local PLANE_CLASS = 16
local CRUISE = 70.0

local function live(mine) return mine == gen and SM.S.active end

local function usable(veh)
    return veh ~= nil and veh ~= 0 and DoesEntityExist(veh) and IsEntityAVehicle(veh) and not IsEntityDead(veh)
end

local function controlled(e)
    return not NetworkGetEntityIsNetworked(e) or NetworkHasControlOfEntity(e)
end

local function seats(veh)
    local list = {}
    for seat = -1, GetVehicleMaxNumberOfPassengers(veh) - 1 do
        local ped = GetPedInVehicleSeat(veh, seat)
        if ped ~= 0 and ped ~= SM.ped then list[#list + 1] = { ped = ped, seat = seat } end
    end
    return list
end

local function playersAboard(veh)
    for _, s in ipairs(seats(veh)) do
        if IsPedAPlayer(s.ped) then return true end
    end
    return false
end

local function reachOf(veh)
    local min, max = GetModelDimensions(GetEntityModel(veh))
    return math.max(max.x - min.x, max.y - min.y) * 0.5 + 3.0
end

---------------------------------------------------------------------------
-- Halting
---------------------------------------------------------------------------
-- Give the vehicle back to physics. boarded = we now sit in it. Never yields.
local function goOn(boarded)
    local h = halted
    halted = nil
    if not h or not DoesEntityExist(h.vehicle) then return end
    local veh = h.vehicle
    if not controlled(veh) then NetworkRequestControlOfEntity(veh) end
    FreezeEntityPosition(veh, false)
    ActivatePhysics(veh)
    local v = h.velocity
    if boarded then
        SetVehicleUndriveable(veh, false)
        SetVehicleEngineOn(veh, true, true, false)
        if h.airborne and GetVehicleClass(veh) == PLANE_CLASS and #v < CRUISE then
            local forward = GetEntityForwardVector(veh)
            v = forward * CRUISE
        end
    end
    if h.airborne then SetEntityVelocity(veh, v.x, v.y, v.z) end
end

local function halt(veh)
    local velocity = GetEntityVelocity(veh)
    local airborne = not IsEntityInWater(veh) and GetEntityHeightAboveGround(veh) > 2.5
    if #velocity < 3.0 and not airborne then return end
    halted = { vehicle = veh, velocity = velocity, airborne = airborne }
    FreezeEntityPosition(veh, true)
    SM.sound('hPunch_1', 1.0,GetEntityCoords(veh), true)
    SM.fx.ground(GetEntityCoords(veh), 1.5)
end

---Someone else (the carry module) is taking this vehicle: stop holding it.
function M.loose(veh)
    if halted and halted.vehicle == veh then
        FreezeEntityPosition(veh, false)
        halted = nil
    end
end

function M.busy() return busy end

---------------------------------------------------------------------------
-- Door work
---------------------------------------------------------------------------
-- A point just outside the driver's door
local function doorPoint(veh)
    local bone = GetEntityBoneIndexByName(veh, 'door_dside_f')
    if bone ~= -1 then
        local at = GetWorldPositionOfEntityBone(veh, bone)
        local off = GetOffsetFromEntityGivenWorldCoords(veh, at.x, at.y, at.z)
        return GetOffsetFromEntityInWorldCoords(veh, off.x - 0.8, off.y - 0.5, off.z)
    end
    local min = GetModelDimensions(GetEntityModel(veh))
    return GetOffsetFromEntityInWorldCoords(veh, min.x - 0.6, 0.0, 0.0)
end

local function stepUp(veh)
    local at = doorPoint(veh)
    if SM.S.flying or #(at - SM.coords) > reachOf(veh) then return end
    local found, ground = GetGroundZFor_3dCoord(at.x, at.y, at.z + 1.0, false)
    local z = at.z
    if found and at.z - ground < 2.0 then z = ground + 1.0 end
    SetEntityCoordsNoOffset(SM.ped, at.x, at.y, z, false, false, false)
    local to = GetEntityCoords(veh)
    SetEntityHeading(SM.ped, GetHeadingFromVector_2d(to.x - at.x, to.y - at.y))
end

local function breakIn(veh, netId, mine)
    if not SM.settings.destruction or NO_DOOR_CLASS[GetVehicleClass(veh)] then return end
    if netId and not SM.request('smash', { netId = netId }) then return end
    if not live(mine) or not usable(veh) or not controlled(veh) then return end
    SM.anim.once('slap', SM.ped)
    SM.AC.weaponDamage(veh, 100.0)
    local at = doorPoint(veh)
    SmashVehicleWindow(veh, 0)
    SM.fx.once('core', 'ent_dst_glass_gen', at + vector3(0.0, 0.0, 0.5), 1.2)
    SM.sound('hPunch_1', 1.0,at, true)
    Wait(220)
    if not live(mine) or not usable(veh) or not controlled(veh) then return end
    SetVehicleDoorBroken(veh, 0, false)
    SM.sound('weaponBreak', 1.0,at, true)
    Wait(150)
end

-- Take an NPC out of its seat and stand it at a point beside the vehicle
local function pullOut(ped, at)
    if not DoesEntityExist(ped) or IsPedAPlayer(ped) then return false end
    if not SM.control(ped, 600) then return false end
    SetBlockingOfNonTemporaryEvents(ped, true)
    for _ = 1, 10 do
        ClearPedTasksImmediately(ped)
        Wait(0)
        if not DoesEntityExist(ped) then return false end
        if not IsPedInAnyVehicle(ped, false) then break end
    end
    SetBlockingOfNonTemporaryEvents(ped, false)
    if IsPedInAnyVehicle(ped, false) then return false end
    SetEntityCoordsNoOffset(ped, at.x, at.y, at.z + 0.3, false, false, false)
    return true
end

local function throwClear(ped, veh, side)
    if not DoesEntityExist(ped) then return end
    local from = GetEntityCoords(veh)
    local to = GetOffsetFromEntityInWorldCoords(veh, 6.0 * side, -2.0, 0.0)
    local v = SM.norm(to - from) * 9.0 + vector3(0.0, 0.0, 3.5)
    SetEntityNoCollisionEntity(ped, veh, true)
    SetPedToRagdoll(ped, 3000, 4000, 0, false, false, false)
    SetEntityVelocity(ped, v.x, v.y, v.z)
    SM.sound('hPunch_2', 1.0,GetEntityCoords(ped), true)
end

-- Rip every NPC out: driver to the left, passengers to their own side
local function empty(veh, mine)
    for _, s in ipairs(seats(veh)) do
        if not live(mine) or not DoesEntityExist(veh) then return end
        local side = (s.seat == -1 or s.seat % 2 == 1) and -1 or 1
        local at = GetOffsetFromEntityInWorldCoords(veh, 1.8 * side, s.seat <= 0 and 0.0 or -1.0, 0.0)
        if pullOut(s.ped, at) then throwClear(s.ped, veh, side) end
    end
end

local function board(veh, mine)
    if SM.S.flying and SM.flight then SM.flight.land(false) end
    for attempt = 1, 8 do
        if not live(mine) or not usable(veh) then return false end
        if IsPedInVehicle(SM.ped, veh, false) then return true end
        local driver = GetPedInVehicleSeat(veh, -1)
        if driver ~= 0 and driver ~= SM.ped then
            if IsPedAPlayer(driver) then return false end
            pullOut(driver, doorPoint(veh))
        end
        if attempt % 2 == 1 then
            SetPedIntoVehicle(SM.ped, veh, -1)
        else
            TaskWarpPedIntoVehicle(SM.ped, veh, -1)
        end
        Wait(120)
    end
    return IsPedInVehicle(SM.ped, veh, false)
end

---------------------------------------------------------------------------
-- Sequence
---------------------------------------------------------------------------
local function run(veh, mode, mine)
    local netId = SM.netId(veh)
    if netId and not SM.request('hijack', { netId = netId }) then
        SM.notify('You cannot take that vehicle', 'error')
        return
    end
    if not live(mine) or not usable(veh) then return end

    -- the server tells players in the seats to get out
    local deadline = GetGameTimer() + 2500
    while playersAboard(veh) and GetGameTimer() < deadline do
        Wait(100)
        if not live(mine) or not usable(veh) then return end
    end
    if playersAboard(veh) then
        SM.notify('Someone is still inside', 'error')
        return
    end

    if not SM.control(veh, 1000) then
        SM.notify('Could not get hold of the vehicle', 'error')
        return
    end
    if not live(mine) or not usable(veh) then return end
    halt(veh)
    stepUp(veh)

    if mode ~= GET_IN then breakIn(veh, netId, mine) end
    if not live(mine) or not usable(veh) then return end

    if mode == GRAB or mode == GENTLE then
        local driver = GetPedInVehicleSeat(veh, -1)
        if driver ~= 0 and pullOut(driver, doorPoint(veh)) and live(mine) then
            SM.carry.grab(driver, mode == GENTLE)
        end
    elseif mode == RIP then
        local wasAirborne = halted and halted.airborne
        empty(veh, mine)
        if wasAirborne and live(mine) and DoesEntityExist(veh) and controlled(veh) then
            SetVehicleEngineOn(veh, false, true, true)
        end
    else
        if mode == RIP_IN then
            empty(veh, mine)
            if not live(mine) or not usable(veh) then return end
            Wait(250)
        end
        if live(mine) and board(veh, mine) then
            goOn(true)
        elseif live(mine) then
            SM.notify('Could not get in', 'error')
        end
    end
end

local function choose(veh)
    local mode = SM.settings.vehicleAction or GRAB
    local driver = GetPedInVehicleSeat(veh, -1)
    if #seats(veh) == 0 then return GET_IN end
    if mode == GET_IN then return RIP_IN end
    if (mode == GRAB or mode == GENTLE) and driver == 0 then return RIP end
    return mode
end

---Run the vehicle action on the given vehicle, or the best one nearby.
function M.start(veh)
    if not SM.S.active or busy or SM.carry.holding() or IsPedInAnyVehicle(SM.ped, false) then return false end
    if not veh then
        local lock = SM.lockTarget()
        if usable(lock) then
            veh = lock
        else
            local _, aimed = SM.aim(40.0)
            if usable(aimed) and #(GetEntityCoords(aimed) - SM.coords) < 35.0 then
                veh = aimed
            else
                veh = SM.pools.closestVehicle(SM.coords, SM.S.flying and 35.0 or 12.0)
            end
        end
    end
    if not usable(veh) then return false end

    if #(GetEntityCoords(veh) - SM.coords) > reachOf(veh) then
        if not SM.flight then return false end
        SM.sound('basic_move_sound_short_2', 1.0,SM.coords, false)
        SM.flight.flyTo(veh, reachOf(veh) - 1.5, function() M.start(veh) end)
        return true
    end

    busy = true
    local mine = gen
    CreateThread(function()
        local ok, err = pcall(run, veh, choose(veh), mine)
        if not ok then print(('[superman] hijack: %s'):format(err)) end
        if mine ~= gen then return end
        goOn(false)
        busy = false
    end)
    return true
end

local function reset()
    gen = gen + 1
    busy, halted = false, nil
end

function M.stop()
    gen = gen + 1
    goOn(false)
    busy = false
end

-- M.start is the public vehicle action, so the module registry gets its own table
SM.register('hijack', { start = reset, stop = M.stop })

SM.on('key:vehicle', function(down)
    if down then CreateThread(function() M.start() end) end
end)
