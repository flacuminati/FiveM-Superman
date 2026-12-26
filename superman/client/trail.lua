-- Pooled lines of fire left by the beams. Particles only: they damage nothing.
-- Fires outlive the powers; a short-lived thread expires them and then exits.
local M = {}
SM.trail = SM.trail or {}

local MERGE = 0.8           -- metres: closer points refresh the fire that is there
local SEND_MS = 200         -- server allows 8 fire events a second
local REMOTE_RANGE = 200.0
local EFFECTS = { 'fire_wrecked_plane_cockpit', 'ent_sht_flame' }

local fires = {}            -- oldest first: { point, dies, handle, scale, remote }
local running = false
local nextSend = 0

local function light(fire)
    if fire.handle then return end
    for i = 1, #EFFECTS do
        fire.handle = SM.fx.loop('core', EFFECTS[i], fire.point, fire.scale)
        if fire.handle then return end
    end
end

local function remove(index)
    SM.fx.stop(fires[index].handle)
    table.remove(fires, index)
end

local function watch()
    if running then return end
    running = true
    CreateThread(function()
        while #fires > 0 do
            local now = GetGameTimer()
            for i = #fires, 1, -1 do
                if now >= fires[i].dies then
                    remove(i)
                else
                    light(fires[i])     -- retry while the asset was streaming
                end
            end
            Wait(250)
        end
        running = false
    end)
end

function SM.trail.add(point, normal, remote)
    if not SM.isVec3(point) then return end
    if remote and #(GetFinalRenderedCamCoord() - point) > REMOTE_RANGE then return end

    local at = point
    if SM.isVec3(normal) then at = point + SM.norm(normal) * 0.08 end
    local now = GetGameTimer()
    local life = Config.Budget.fireLifeMs

    for i = #fires, 1, -1 do
        local fire = fires[i]
        if #(fire.point - at) < MERGE then
            fire.dies = now + life
            return
        end
    end

    while #fires > 0 and #fires >= Config.Budget.maxFires do remove(1) end
    if Config.Budget.maxFires < 1 then return end

    local fire = {
        point = at,
        dies = now + math.floor(life * (0.75 + 0.25 * math.random())),
        scale = 0.35 + 0.25 * math.random(),
        remote = remote == true,
    }
    fires[#fires + 1] = fire
    light(fire)
    watch()

    if not remote and SM.S.active and now >= nextSend then
        nextSend = now + SEND_MS
        TriggerServerEvent(SM.E.fire, point, SM.isVec3(normal) and normal or nil)
    end
end

function SM.trail.clear()
    for i = #fires, 1, -1 do remove(i) end
end

-- Powers off removes this player's own fires; other players' fires stay.
function M.stop(reason)
    for i = #fires, 1, -1 do
        if reason == 'resource' or not fires[i].remote then remove(i) end
    end
end

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then SM.trail.clear() end
end)

SM.register('trail', M)
