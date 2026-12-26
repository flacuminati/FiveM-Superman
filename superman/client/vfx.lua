-- Local particles, dynamic lights, impact dust and server-approved explosions.
-- Particles started here are never networked; other players draw their own.
local M = {}
SM.fx = SM.fx or {}

local loops = {}            -- looped handles created through SM.fx
local lightFrame, lightCount = -1, 0
local explosionTimes = {}   -- local rate limit, kept under the server's

local function requestAsset(asset)
    if HasNamedPtfxAssetLoaded(asset) then return true end
    RequestNamedPtfxAsset(asset)
    return false
end

local function rotationOf(dir)
    if not dir then return 0.0, 0.0, 0.0 end
    local flat = math.sqrt(dir.x * dir.x + dir.y * dir.y)
    return math.deg(math.atan(dir.z, flat)), 0.0, math.deg(math.atan(-dir.x, dir.y))
end

local function trigger(asset, effect, coords, scale, dir)
    local rx, ry, rz = rotationOf(dir)
    UseParticleFxAssetNextCall(asset)
    StartParticleFxNonLoopedAtCoord(effect, coords.x, coords.y, coords.z, rx, ry, rz,
        (scale or 1.0) + 0.0, false, false, false)
end

function SM.fx.once(asset, effect, coords, scale, dir)
    if requestAsset(asset) then
        trigger(asset, effect, coords, scale, dir)
        return
    end
    CreateThread(function()
        local limit = GetGameTimer() + 1000
        while not HasNamedPtfxAssetLoaded(asset) do
            if GetGameTimer() > limit then return end
            Wait(0)
        end
        trigger(asset, effect, coords, scale, dir)
    end)
end

local function keep(handle)
    if not handle or handle == 0 then return nil end
    loops[handle] = true
    return handle
end

-- Returns nil while the asset is still streaming in; callers may retry.
function SM.fx.loop(asset, effect, coords, scale)
    if not requestAsset(asset) then return nil end
    UseParticleFxAssetNextCall(asset)
    return keep(StartParticleFxLoopedAtCoord(effect, coords.x, coords.y, coords.z, 0.0, 0.0, 0.0,
        (scale or 1.0) + 0.0, false, false, false, false))
end

function SM.fx.loopOn(asset, effect, entity, offset, scale)
    if not entity or not DoesEntityExist(entity) or not requestAsset(asset) then return nil end
    local o = offset or vector3(0.0, 0.0, 0.0)
    UseParticleFxAssetNextCall(asset)
    return keep(StartParticleFxLoopedOnEntity(effect, entity, o.x, o.y, o.z, 0.0, 0.0, 0.0,
        (scale or 1.0) + 0.0, false, false, false))
end

function SM.fx.stop(handle)
    if not handle or not loops[handle] then return end
    loops[handle] = nil
    if DoesParticleFxLoopedExist(handle) then
        StopParticleFxLooped(handle, false)
        RemoveParticleFx(handle, false)
    end
end

function SM.fx.stopAll()
    local all = {}
    for handle in pairs(loops) do all[#all + 1] = handle end
    for i = 1, #all do SM.fx.stop(all[i]) end
end

---One dynamic light for this frame; extra lights over the budget are dropped.
function SM.fx.light(coords, color, range, intensity)
    local frame = GetFrameCount()
    if frame ~= lightFrame then lightFrame, lightCount = frame, 0 end
    if lightCount >= Config.Budget.maxLights then return end
    lightCount = lightCount + 1
    DrawLightWithRange(coords.x, coords.y, coords.z, color[1], color[2], color[3],
        range + 0.0, intensity + 0.0)
end

---Impact dust and debris on the ground under coords.
function SM.fx.ground(coords, size)
    size = SM.clamp(size or 1.0, 0.3, 5.0)
    local at = coords
    local found, z = GetGroundZFor_3dCoord(coords.x, coords.y, coords.z + 1.0, false)
    if found and math.abs(z - coords.z) < 3.0 then at = vector3(coords.x, coords.y, z + 0.05) end
    SM.fx.once('core', 'ent_dst_rocks', at, size)
    SM.fx.once('core', 'ent_dst_concrete_large', at, size * 0.7)
end

function SM.fx.flash(r, g, b, alpha, ms)
    if SM.hud and SM.hud.flash then SM.hud.flash(r, g, b, alpha, ms) end
end

local function explosionSlot()
    local now = GetGameTimer()
    for i = #explosionTimes, 1, -1 do
        if now - explosionTimes[i] > 1100 then table.remove(explosionTimes, i) end
    end
    if #explosionTimes >= 3 then return false end
    explosionTimes[#explosionTimes + 1] = now
    return true
end

function SM.explode(coords, scale, shake)
    scale = SM.clamp(scale or 1.0, 0.05, 2.0)
    if not Config.AllowExplosions or not explosionSlot() then
        SM.fx.ground(coords, 1.0 + scale)
        return
    end
    CreateThread(function()
        if not SM.request('explosion', { coords = coords, scale = scale }) then
            SM.fx.ground(coords, 1.0 + scale)
            return
        end
        local kind = Config.Combat.explosionType
        SM.AC.explosion(coords, kind)
        AddExplosion(coords.x, coords.y, coords.z, kind, scale + 0.0, true, false, (shake or scale) + 0.0)
    end)
end

function M.start()
    RequestNamedPtfxAsset('core')
end

-- Each module stops its own loops when powers go off (fire left by others must
-- keep burning), so everything is only swept when the resource itself stops.
function M.stop(reason)
    if reason == 'resource' then SM.fx.stopAll() end
end

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then SM.fx.stopAll() end
end)

SM.register('vfx', M)
