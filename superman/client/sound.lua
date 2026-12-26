-- Sounds are played by WebAudio in html/app.js. Lua only decides volume.
local M = {}
local loops = {}    -- key -> { file, volume }
local RANGE = 120.0

local function master()
    local v = SM.settings and SM.settings.volume
    if type(v) ~= 'number' then return 0.8 end
    return SM.clamp(v, 0.0, 1.0)
end

local function validName(name)
    return type(name) == 'string' and #name <= 64 and name:match('^[%w_]+$') ~= nil
end

local function attenuate(coords)
    if not coords then return 1.0 end
    local k = 1.0 - #(coords - GetGameplayCamCoord()) / RANGE
    if k <= 0.0 then return 0.0 end
    return k * k
end

local function play(name, volume, coords)
    local gain = SM.clamp(volume or 1.0, 0.0, 2.0) * master() * attenuate(coords)
    if gain <= 0.005 then return end
    SendNUIMessage({ type = 'sound', name = name, volume = gain })
end

---One-shot sound. broadcast = true lets nearby players hear it too.
function SM.sound(name, volume, coords, broadcast)
    if not validName(name) then return end
    play(name, volume, coords)
    if broadcast then
        TriggerServerEvent(SM.E.sound, name, coords or GetEntityCoords(PlayerPedId()))
    end
end

---Looped sound, idempotent: only talks to the NUI when something changes.
function SM.loopSound(key, on, volume, file)
    if type(key) ~= 'string' then return end
    local current = loops[key]
    if not on then
        if current then
            loops[key] = nil
            SendNUIMessage({ type = 'loopStop', key = key })
        end
        return
    end
    file = file or key
    if not validName(file) then return end
    local gain = SM.clamp(volume or 1.0, 0.0, 2.0) * master()
    if current and current.file == file and math.abs(current.volume - gain) < 0.03 then return end
    loops[key] = { file = file, volume = gain }
    SendNUIMessage({ type = 'loop', key = key, name = file, volume = gain })
end

function SM.stopSounds()
    loops = {}
    SendNUIMessage({ type = 'stopAll' })
end

-- Works whether or not local powers are on.
RegisterNetEvent(SM.E.remoteSound, function(src, name, coords)
    if src == GetPlayerServerId(PlayerId()) then return end
    if not validName(name) or not SM.isVec3(coords) then return end
    play(name, 1.0, coords)
end)

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then SM.stopSounds() end
end)

function M.stop()
    SM.stopSounds()
end

SM.register('sound', M)
