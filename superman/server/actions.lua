-- The single approval gate for destructive actions. Every argument is hostile
-- until proven otherwise. Returns true only when the action is approved.
SM = SM or {}

local PUNCH_DAMAGE = 15
local PED, VEHICLE, OBJECT = 1, 2, 3
local lastHit = {}      -- "kind:src:target" -> GetGameTimer

---A request a legitimate client never makes
local function bad(src, reason, detail)
    SM.Guard.violation(src, reason, detail)
    return false
end

---A refusal that can happen in normal play (lag, PvP switched off)
local function deny(src, reason, detail)
    SM.Audit.denied(src, reason, detail)
    return false
end

local function coordsOf(src)
    local ped = GetPlayerPed(src)
    if ped == 0 then return nil end
    return GetEntityCoords(ped), ped
end

local function inRange(src, pos, action)
    local mine = coordsOf(src)
    return mine ~= nil and #(mine - pos) <= Config.Limits.maxDistance[action]
end

local function cooldown(key, ms)
    local now = GetGameTimer()
    if lastHit[key] and now - lastHit[key] < ms then return false end
    lastHit[key] = now
    return true
end

---Exactly one of data.target / data.netId, both integers
local function subject(src, data, action)
    local target, netId = data.target, data.netId
    if (target == nil) == (netId == nil) then return bad(src, 'need target or netId', action) end

    if target ~= nil then
        if math.type(target) ~= 'integer' or target <= 0 or target == src or not GetPlayerName(target) then
            return bad(src, 'invalid target', action)
        end
        local pos, ped = coordsOf(target)
        if not pos then return false end
        if GetPlayerRoutingBucket(target) ~= GetPlayerRoutingBucket(src) then
            return bad(src, 'target in another routing bucket', action)
        end
        if not inRange(src, pos, action) then return deny(src, 'target too far', action) end
        return { player = target, ped = ped, pos = pos }
    end

    if math.type(netId) ~= 'integer' or netId <= 0 or netId > 65535 then
        return bad(src, 'invalid netId', action)
    end
    local ent = NetworkGetEntityFromNetworkId(netId)
    if not ent or ent == 0 or not DoesEntityExist(ent) then return false end
    local kind = GetEntityType(ent)
    if kind ~= PED and kind ~= VEHICLE and kind ~= OBJECT then return false end
    if GetEntityRoutingBucket(ent) ~= GetPlayerRoutingBucket(src) then
        return bad(src, 'entity in another routing bucket', action)
    end

    local occupants = {}
    for _, id in ipairs(GetPlayers()) do
        local other = tonumber(id)
        local ped = GetPlayerPed(other)
        if ped ~= 0 then
            -- a player ped must go through data.target, so PvP rules cannot be skipped
            if ped == ent then return bad(src, 'player ped sent as netId', action) end
            if kind == VEHICLE and other ~= src and GetVehiclePedIsIn(ped, false) == ent then
                occupants[#occupants + 1] = other
            end
        end
    end

    local pos = GetEntityCoords(ent)
    if not inRange(src, pos, action) then return deny(src, 'entity too far', action) end
    return { entity = ent, kind = kind, pos = pos, occupants = occupants }
end

local function occupied(s) return s.occupants ~= nil and #s.occupants > 0 end

---------------------------------------------------------------------------
local actions = {}

function actions.punch(src, data)
    local force = data.force
    if force ~= nil and not SM.isVec3(force) then return bad(src, 'invalid force', 'punch') end
    local s = subject(src, data, 'punch')
    if not s then return false end
    if s.player then
        if not Config.AllowPunchPlayers then return deny(src, 'punching players is disabled') end
        if not cooldown(('punch:%d:%d'):format(src, s.player), 300) then return false end
        force = force or vector3(0.0, 0.0, 0.0)
        if #force > Config.Combat.punchForce then force = SM.norm(force) * Config.Combat.punchForce end
        SM.SAC.playerDamage(src, s.player, PUNCH_DAMAGE)
        TriggerClientEvent(SM.E.affected, s.player, src, 'punched', { force = force, damage = PUNCH_DAMAGE })
        return true
    end
    if occupied(s) and not Config.AllowPunchPlayers then return deny(src, 'vehicle has players', 'punch') end
    return true
end

function actions.grab(src, data)
    if data.gentle ~= nil and type(data.gentle) ~= 'boolean' then return bad(src, 'invalid gentle', 'grab') end
    local s = subject(src, data, 'grab')
    if not s then return false end
    if s.player then
        if not Config.AllowGrabPlayers then return deny(src, 'grabbing players is disabled') end
        if SM.Server.holding(src) or SM.Server.heldBy(s.player) or SM.Server.holding(s.player) then
            return false
        end
        if SM.Server.isDead(s.player) then return false end
        SM.Server.hold(src, s.player, data.gentle == true)
        return true
    end
    if s.kind == VEHICLE and occupied(s) and not Config.AllowGrabPlayers then
        return deny(src, 'vehicle has players', 'grab')
    end
    return true
end

function actions.release(src, data)
    local target = data.target
    if math.type(target) ~= 'integer' then return bad(src, 'invalid target', 'release') end
    local current = SM.Server.holding(src)
    -- the server often lets go first (toggle off, death, timeout); the client's
    -- own release then arrives late and is not worth logging
    if current == nil then return false end
    if current ~= target then return deny(src, 'release of a player not held') end
    local velocity = data.velocity
    if velocity ~= nil and not SM.isVec3(velocity) then
        -- still let the victim go, but without the junk value
        SM.Guard.violation(src, 'invalid velocity', 'release')
        velocity = nil
    end
    local max = Config.Combat.throwSpeed * 1.5
    if velocity and #velocity > max then velocity = SM.norm(velocity) * max end
    return SM.Server.release(src, velocity)
end

function actions.launch(src, data)
    if data.netId == nil then return bad(src, 'launch needs netId') end
    local s = subject(src, data, 'launch')
    if not s then return false end
    if occupied(s) and not Config.AllowGrabPlayers then return deny(src, 'vehicle has players', 'launch') end
    return true
end

function actions.laser(src, data)
    local s = subject(src, data, 'laser')
    if not s then return false end
    if s.player then
        if not Config.AllowLaserPlayers then return deny(src, 'burning players is disabled') end
        if not cooldown(('laser:%d:%d'):format(src, s.player), 90) then return false end
        local damage = Config.Laser.playerDamage
        SM.SAC.playerDamage(src, s.player, damage)
        TriggerClientEvent(SM.E.affected, s.player, src, 'burned', { damage = damage })
        return true
    end
    if occupied(s) and not Config.AllowLaserPlayers then return deny(src, 'vehicle has players', 'laser') end
    return true
end

function actions.explosion(src, data)
    local coords, scale = data.coords, data.scale
    if not SM.isVec3(coords) then return bad(src, 'invalid coords', 'explosion') end
    if not SM.isFiniteNumber(scale) or scale <= 0.0 or scale > 10.0 then
        return bad(src, 'invalid scale', 'explosion')
    end
    if not Config.AllowExplosions then return deny(src, 'explosions are disabled') end
    if Config.ExplosionsAdminOnly and not SM.Perms.isAdmin(src) then return deny(src, 'explosions are admin only') end
    if not inRange(src, coords, 'explosion') then return deny(src, 'explosion too far') end
    SM.Guard.approveExplosion(src, coords, scale + 0.0)
    return true
end

function actions.hijack(src, data)
    if data.netId == nil then return bad(src, 'hijack needs netId') end
    local s = subject(src, data, 'hijack')
    if not s then return false end
    if s.kind ~= VEHICLE then return bad(src, 'hijack of a non-vehicle') end
    if occupied(s) then
        if not Config.AllowGrabPlayers then return deny(src, 'vehicle has players', 'hijack') end
        for i = 1, #s.occupants do
            TriggerClientEvent(SM.E.affected, s.occupants[i], src, 'eject', {})
        end
    end
    return true
end

function actions.smash(src, data)
    if data.netId == nil then return bad(src, 'smash needs netId') end
    local s = subject(src, data, 'smash')
    if not s then return false end
    if s.kind ~= VEHICLE then return bad(src, 'smash of a non-vehicle') end
    if occupied(s) and not (Config.AllowPunchPlayers or Config.AllowGrabPlayers) then
        return deny(src, 'vehicle has players', 'smash')
    end
    return true
end

---------------------------------------------------------------------------
lib.callback.register(SM.E.action, function(src, name, data)
    if type(name) ~= 'string' or not actions[name] then
        return bad(src, 'unknown action', type(name) == 'string' and name or type(name))
    end
    local ok, flooding = SM.Guard.rate(src, name)
    if not ok then
        if flooding then return bad(src, 'rate limit', name) end
        return false
    end
    if type(data) ~= 'table' then return bad(src, 'invalid data', name) end

    local rec = SM.Server.get(src)
    -- letting somebody go is always possible (also just after a revoke);
    -- everything else needs permission and powers on
    if name ~= 'release' then
        if not rec or not rec.allowed then return bad(src, 'action without permission', name) end
        if not rec.active then
            if rec.lastActive and GetGameTimer() - rec.lastActive < 3000 then return false end
            return bad(src, 'action while powers are off', name)
        end
        if SM.Server.isDead(src) or SM.Server.heldBy(src) then return deny(src, 'dead or held', name) end
    end

    local ok, result = pcall(actions[name], src, data)
    if not ok then
        print(('[superman] action %s: %s'):format(name, result))
        return false
    end
    return result == true
end)

AddEventHandler('playerDropped', function()
    local src = tostring(source)
    for key in pairs(lastHit) do
        local _, from, to = key:match('^(%a+):(%d+):(%d+)$')
        if from == src or to == src then lastHit[key] = nil end
    end
end)
