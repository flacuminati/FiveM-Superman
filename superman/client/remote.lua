-- What this client sees of other players' powers, and what other players' powers
-- do to this client. Runs whether or not local powers are on. No thread exists
-- unless another player has something visible or this player is being carried.
local BAGS = { 'superman:flight', 'superman:eyes', 'superman:heat' }
local BEAM_MS = 300
local HEAD_BONE = 31086

local states = {}       -- serverId -> { flight, eyes, heat }
local beams = {}        -- serverId -> { target, mode, expires }
local trails = {}       -- serverId -> list of { pos, time }
local drawing = false

local function myId() return GetPlayerServerId(PlayerId()) end

local function remotePed(serverId)
    local player = GetPlayerFromServerId(serverId)
    if player == -1 then return nil end
    local ped = GetPlayerPed(player)
    if ped == 0 or not DoesEntityExist(ped) then return nil end
    return ped
end

local function visible(s)
    return s.flight == 'fast' or s.flight == 'hyper' or (s.eyes and s.eyes ~= 0) or (s.heat and s.heat ~= 0)
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
local function eyePositions(ped)
    return GetPedBoneCoords(ped, HEAD_BONE, 0.06, 0.095, 0.032),
        GetPedBoneCoords(ped, HEAD_BONE, 0.06, 0.095, -0.032)
end

local function drawEye(pos)
    DrawMarker(28, pos.x, pos.y, pos.z, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.012, 0.012, 0.012,
        255, 50, 25, 230, false, false, 2, false, nil, nil, false)
end

local function ribbon(a, b, width, r, g, b_, alpha)
    local side = SM.norm(SM.cross(b - a, GetGameplayCamCoord() - a)) * width
    local p1, p2, p3, p4 = a + side, a - side, b - side, b + side
    -- both windings, because DrawPoly is one-sided
    DrawPoly(p1.x, p1.y, p1.z, p2.x, p2.y, p2.z, p3.x, p3.y, p3.z, r, g, b_, alpha)
    DrawPoly(p1.x, p1.y, p1.z, p3.x, p3.y, p3.z, p4.x, p4.y, p4.z, r, g, b_, alpha)
    DrawPoly(p3.x, p3.y, p3.z, p2.x, p2.y, p2.z, p1.x, p1.y, p1.z, r, g, b_, alpha)
    DrawPoly(p4.x, p4.y, p4.z, p3.x, p3.y, p3.z, p1.x, p1.y, p1.z, r, g, b_, alpha)
end

local function light(coords, range, intensity)
    local c = Config.Laser.color
    if SM.fx and SM.fx.light then
        SM.fx.light(coords, c, range, intensity)
    else
        DrawLightWithRange(coords.x, coords.y, coords.z, c[1], c[2], c[3], range, intensity)
    end
end

local function drawBeam(left, right, beam)
    local c = Config.Laser.color
    local width = beam.mode == 3 and 0.09 or 0.025
    local t = beam.target
    for _, eye in ipairs({ left, right }) do
        ribbon(eye, t, width, c[1], c[2], c[3], 150)
        DrawLine(eye.x, eye.y, eye.z, t.x, t.y, t.z, 255, 235, 215, 255)
    end
    light(t, 3.0, 4.0)
end

local function drawTrail(serverId, ped, mode, now)
    local list = trails[serverId]
    if mode == 'fast' or mode == 'hyper' then
        if not list then
            list = {}
            trails[serverId] = list
        end
        local last = list[#list]
        if not last or now - last.time >= 30 then
            list[#list + 1] = { pos = GetEntityCoords(ped), time = now }
        end
    end
    if not list then return end
    local life = mode == 'hyper' and 600 or 300
    while list[1] and now - list[1].time > life do table.remove(list, 1) end
    for i = 2, #list do
        local a, b = list[i - 1].pos, list[i].pos
        local alpha = math.floor(160 * (1.0 - (now - list[i].time) / life))
        if alpha > 0 and #(a - b) < 40.0 then
            DrawLine(a.x, a.y, a.z, b.x, b.y, b.z, 220, 235, 255, alpha)
        end
    end
    if #list == 0 then trails[serverId] = nil end
end

-- returns true when something close enough was drawn this frame
local function drawFrame()
    local now = GetGameTimer()
    local cam = GetGameplayCamCoord()
    local range = Config.Limits.syncRange
    local drew = false

    for serverId, beam in pairs(beams) do
        if now > beam.expires then beams[serverId] = nil end
    end

    for serverId, s in pairs(states) do
        local ped = remotePed(serverId)
        if ped then
            local beam = beams[serverId]
            local pos = GetEntityCoords(ped)
            if #(pos - cam) < range or (beam and #(beam.target - cam) < range) then
                drew = true
                if beam or (s.eyes and s.eyes ~= 0) or (s.heat and s.heat ~= 0) then
                    local left, right = eyePositions(ped)
                    drawEye(left)
                    drawEye(right)
                    if #(pos - cam) < 30.0 then light((left + right) / 2.0, 0.6, 2.0) end
                    if beam then drawBeam(left, right, beam) end
                end
                drawTrail(serverId, ped, s.flight, now)
            end
        end
    end

    -- a beam can arrive just before the state bag does
    for serverId, beam in pairs(beams) do
        if not states[serverId] then
            local ped = remotePed(serverId)
            if ped then
                drew = true
                local left, right = eyePositions(ped)
                drawEye(left)
                drawEye(right)
                drawBeam(left, right, beam)
            end
        end
    end
    return drew
end

local function ensureThread()
    if drawing then return end
    drawing = true
    CreateThread(function()
        while next(states) or next(beams) do
            local ok, drew = pcall(drawFrame)
            if not ok then
                print(('[superman] remote draw: %s'):format(drew))
                break
            end
            Wait(drew and 0 or 750)
        end
        trails = {}
        drawing = false
    end)
end

---------------------------------------------------------------------------
-- State bags and remote effects
---------------------------------------------------------------------------
local function update(serverId, field, value)
    if serverId == myId() then return end
    local s = states[serverId] or {}
    s[field] = value
    if visible(s) then
        states[serverId] = s
        ensureThread()
    else
        -- keep nothing for players with nothing to draw
        states[serverId] = nil
        trails[serverId] = nil
    end
end

for _, key in ipairs(BAGS) do
    local field = key:sub(#'superman:' + 1)
    AddStateBagChangeHandler(key, nil, function(bagName, _, value)
        local serverId = tonumber(bagName:match('^player:(%d+)$'))
        if serverId then update(serverId, field, value) end
    end)
end

-- resource restart: bags that are already set do not fire the handlers again
CreateThread(function()
    Wait(1500)
    for _, player in ipairs(GetActivePlayers()) do
        local serverId = GetPlayerServerId(player)
        local bag = Player(serverId).state
        for _, key in ipairs(BAGS) do
            if bag[key] then update(serverId, key:sub(#'superman:' + 1), bag[key]) end
        end
    end
end)

-- sent by the server to every client under OneSync; without it the draw thread
-- would outlive a player who left while something was visible
RegisterNetEvent('onPlayerDropped', function(serverId)
    serverId = tonumber(serverId)
    if serverId then
        states[serverId], beams[serverId], trails[serverId] = nil, nil, nil
    end
end)

RegisterNetEvent(SM.E.remoteBeam, function(src, target, mode)
    if type(src) ~= 'number' or src == myId() or not SM.isVec3(target) then return end
    beams[src] = { target = target, mode = mode, expires = GetGameTimer() + BEAM_MS }
    ensureThread()
end)

RegisterNetEvent(SM.E.remoteFire, function(src, point, normal)
    if src == myId() or not SM.isVec3(point) then return end
    if SM.trail and SM.trail.add then
        SM.trail.add(point, SM.isVec3(normal) and normal or nil, true)
    end
end)

---------------------------------------------------------------------------
-- This player as the target of someone's powers
---------------------------------------------------------------------------
local held = nil        -- { carrier, gentle, dict, clip, ped }
local holdToken = 0

local POSES = {
    gentle = {
        dict = 'amb@code_human_in_car_idles@generic@ps@base', clip = 'base', flag = 33,
        bone = 24818, offset = vector3(-0.05, 0.42, 0.0), rot = vector3(0.0, 90.0, 180.0),
    },
    grabbed = {
        dict = 'nm', clip = 'firemans_carry', flag = 33,
        bone = 57005, offset = vector3(0.12, 0.05, -0.05), rot = vector3(0.0, 0.0, 180.0),
    },
}

local function loadDict(dict)
    if not DoesAnimDictExist(dict) then return false end
    RequestAnimDict(dict)
    local deadline = GetGameTimer() + 1000
    while not HasAnimDictLoaded(dict) do
        if GetGameTimer() > deadline then return false end
        Wait(0)
    end
    return true
end

local function limit(v, max)
    local length = #v
    if length > max then return v / length * max end
    return v
end

local function fling(velocity, ragdollMs)
    local ped = PlayerPedId()
    SM.AC.velocity(true)
    SetPedToRagdoll(ped, ragdollMs, ragdollMs + 1000, 0, false, false, false)
    SetEntityVelocity(ped, velocity.x, velocity.y, velocity.z)
    SetTimeout(4000, function()
        if not SM.S.active then SM.AC.velocity(false) end
    end)
end

local function free()
    holdToken = holdToken + 1
    local h = held
    if not h then return end
    held = nil
    local ped = PlayerPedId()
    if IsEntityAttached(ped) then DetachEntity(ped, true, true) end
    if h.ped ~= ped and DoesEntityExist(h.ped) and IsEntityAttached(h.ped) then DetachEntity(h.ped, true, true) end
    StopAnimTask(ped, h.pose.dict, h.pose.clip, 2.0)
    RemoveAnimDict(h.pose.dict)
    SetEntityCollision(ped, true, true)
    if not SM.S.active then SM.AC.noclip(false) end
end

local function attach(h, carrierPed)
    local p = h.pose
    AttachEntityToEntity(h.ped, carrierPed, GetPedBoneIndex(carrierPed, p.bone),
        p.offset.x, p.offset.y, p.offset.z, p.rot.x, p.rot.y, p.rot.z,
        false, false, false, false, 2, true)
end

local function grabbed(carrier, gentle)
    free()
    local token = holdToken
    CreateThread(function()
        local carrierPed = remotePed(carrier)
        local deadline = GetGameTimer() + 2000
        while not carrierPed and GetGameTimer() < deadline do
            Wait(100)
            carrierPed = remotePed(carrier)
        end
        if not carrierPed or token ~= holdToken then return end

        local pose = gentle and POSES.gentle or POSES.grabbed
        local hasAnim = loadDict(pose.dict)
        if token ~= holdToken then return end

        local ped = PlayerPedId()
        if IsEntityDead(ped) then return end
        if SM.S.active and SM.S.flying and SM.flight and SM.flight.land then pcall(SM.flight.land, false) end
        if IsPedInAnyVehicle(ped, false) then
            TaskLeaveVehicle(ped, GetVehiclePedIsIn(ped, false), 16)
            Wait(100)
            if token ~= holdToken then return end
        end

        ClearPedTasksImmediately(ped)
        SM.AC.noclip(true)
        held = { carrier = carrier, gentle = gentle, pose = pose, ped = ped }
        attach(held, carrierPed)

        local started = GetGameTimer()
        local nextCheck = 0
        while token == holdToken and held do
            local now = GetGameTimer()
            if now >= nextCheck then
                nextCheck = now + 250
                local cped = remotePed(carrier)
                if now - started > 60000 or not cped or IsEntityDead(cped) or PlayerPedId() ~= held.ped
                    or IsEntityDead(held.ped) or Player(carrier).state['superman:active'] ~= true then
                    free()
                    break
                end
                if not IsEntityAttachedToEntity(held.ped, cped) then attach(held, cped) end
                if hasAnim and not IsEntityPlayingAnim(held.ped, pose.dict, pose.clip, 3) then
                    TaskPlayAnim(held.ped, pose.dict, pose.clip, 4.0, -4.0, -1, pose.flag, 0.0, false, false, false)
                end
            end
            for _, control in ipairs({ 21, 22, 23, 24, 25, 30, 31, 44, 75, 140, 141, 142, 257 }) do
                DisableControlAction(0, control, true)
            end
            Wait(0)
        end
    end)
end

RegisterNetEvent(SM.E.affected, function(src, kind, data)
    data = type(data) == 'table' and data or {}
    local ped = PlayerPedId()

    if kind == 'grabbed' then
        local carrier = tonumber(data.carrier) or tonumber(src)
        if carrier and carrier ~= myId() then grabbed(carrier, data.gentle == true) end

    elseif kind == 'released' then
        -- only meaningful while this client is holding on to someone (or still attaching)
        local wasHeld = held ~= nil
        free()
        if wasHeld and SM.isVec3(data.velocity) then
            local v = limit(data.velocity, Config.Combat.throwSpeed)
            if #v > 2.0 then fling(v, 3000) end
        end

    elseif kind == 'punched' then
        if SM.isFiniteNumber(data.damage) and data.damage > 0 then
            ApplyDamageToPed(ped, math.floor(math.min(data.damage, 200)), false)
        end
        if SM.isVec3(data.force) and not IsEntityDead(ped) then
            if IsPedInAnyVehicle(ped, false) then
                TaskLeaveVehicle(ped, GetVehiclePedIsIn(ped, false), 16)
            end
            fling(limit(data.force, 50.0), 2500)
        end

    elseif kind == 'burned' then
        if SM.isFiniteNumber(data.damage) and data.damage > 0 then
            ApplyDamageToPed(ped, math.floor(math.min(data.damage, 100)), true)
            if SM.hud and SM.hud.flash then SM.hud.flash(255, 60, 20, 70, 180) end
        end

    elseif kind == 'eject' then
        if IsPedInAnyVehicle(ped, false) then
            TaskLeaveVehicle(ped, GetVehiclePedIsIn(ped, false), 16)
        end
    end
end)

AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    free()
    states, beams, trails = {}, {}, {}
end)
