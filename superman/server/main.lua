-- Authoritative player state, lifecycle, player holds and state bag protection.
--
-- Recommended server.cfg hardening:
--   set sv_stateBagStrictMode true     (clients cannot write replicated state bags)
--   set sv_filterRequestControl 4      (limits clients stealing entity control;
--                                       test it, it also affects carry/hijack)
-- The handlers below re-assert our keys when strict mode is off.
SM = SM or {}
SM.Server = {}

local players = {}      -- src -> record (our truth; state bags only mirror it)
local holding = {}      -- carrier src -> { victim, since }
local heldBy = {}       -- victim src -> carrier src
local watching = false
local stopping = false

local KEYS = { 'allowed', 'active', 'flight', 'eyes', 'heat' }
local HOLD_MAX_MS = 60000
local HOLD_MAX_DISTANCE = 100.0

local function record(src)
    local rec = players[src]
    if not rec and type(src) == 'number' and src > 0 and GetPlayerName(src) then
        rec = { allowed = false, active = false, flight = false, eyes = false, heat = false, check = 0, pending = false }
        players[src] = rec
    end
    return rec
end

local function write(src, key, value)
    local rec = players[src]
    if not rec or not GetPlayerName(src) then return end
    rec[key] = value
    Player(src).state:set('superman:' .. key, value, true)
end

function SM.Server.get(src) return players[src] end
function SM.Server.setValue(src, key, value)
    local rec = players[src]
    if rec and rec[key] ~= value then write(src, key, value) end
end
function SM.Server.isActive(src)
    local rec = players[src]
    return rec ~= nil and rec.active == true
end

function SM.Server.notify(src, msg, kind)
    TriggerClientEvent(SM.E.notify, src, msg, kind or 'inform')
end

local function isDead(src)
    local ped = GetPlayerPed(src)
    return ped == 0 or GetEntityHealth(ped) <= 99
end
SM.Server.isDead = isDead

---------------------------------------------------------------------------
-- Holds (a superman carrying another player)
---------------------------------------------------------------------------
function SM.Server.holding(src) return holding[src] and holding[src].victim or nil end
function SM.Server.heldBy(src) return heldBy[src] end

---Release whoever src is carrying
function SM.Server.release(src, velocity)
    local hold = holding[src]
    if not hold then return false end
    holding[src], heldBy[hold.victim] = nil, nil
    if GetPlayerName(hold.victim) then
        TriggerClientEvent(SM.E.affected, hold.victim, src, 'released',
            { velocity = velocity or vector3(0.0, 0.0, 0.0) })
    end
    return true
end

---Release src both as carrier and as victim
local function releaseBoth(src)
    SM.Server.release(src)
    if heldBy[src] then SM.Server.release(heldBy[src]) end
end

local function holdBroken(carrier, hold)
    local a, b = GetPlayerPed(carrier), GetPlayerPed(hold.victim)
    return a == 0 or b == 0
        or GetGameTimer() - hold.since > HOLD_MAX_MS
        or isDead(carrier) or isDead(hold.victim)
        or GetPlayerRoutingBucket(carrier) ~= GetPlayerRoutingBucket(hold.victim)
        or #(GetEntityCoords(a) - GetEntityCoords(b)) > HOLD_MAX_DISTANCE
end

-- Exists only while somebody is being carried
local function watch()
    if watching then return end
    watching = true
    CreateThread(function()
        while next(holding) do
            Wait(500)
            local broken = {}
            for carrier, hold in pairs(holding) do
                if holdBroken(carrier, hold) then broken[#broken + 1] = carrier end
            end
            for i = 1, #broken do SM.Server.release(broken[i]) end
        end
        watching = false
    end)
end

function SM.Server.hold(src, victim, gentle)
    holding[src] = { victim = victim, since = GetGameTimer() }
    heldBy[victim] = src
    TriggerClientEvent(SM.E.affected, victim, src, 'grabbed', { carrier = src, gentle = gentle })
    watch()
end

---------------------------------------------------------------------------
-- Activation and permission
---------------------------------------------------------------------------
local function visualsOff(src)
    SM.Server.setValue(src, 'flight', false)
    SM.Server.setValue(src, 'eyes', false)
    SM.Server.setValue(src, 'heat', false)
end

local function deactivate(src, why)
    local rec = players[src]
    if not rec or not rec.active then return end
    SM.Server.release(src)
    write(src, 'active', false)
    visualsOff(src)
    rec.lastActive = GetGameTimer()
    SM.SAC.setExempt(src, false)
    SM.Audit.toggle(src, false, why)
end

local function revoke(src, why)
    local rec = players[src]
    if not rec then return end
    local had = rec.allowed or rec.active
    deactivate(src, why)
    if rec.allowed then write(src, 'allowed', false) end
    if had then
        TriggerClientEvent(SM.E.revoked, src)
        SM.Server.notify(src, 'Your powers were revoked.', 'error')
    end
end

---Run a permission lookup and apply it. Only the newest lookup per player counts.
local function refresh(src, why, done)
    local rec = record(src)
    if not rec then return end
    rec.check = rec.check + 1
    local mine = rec.check
    SM.Perms.check(src, function(allowed)
        if stopping or players[src] ~= rec or rec.check ~= mine or not GetPlayerName(src) then return end
        rec.pending = false
        if allowed then
            if not rec.allowed then write(src, 'allowed', true) end
        else
            revoke(src, why)
        end
        if done then done(allowed) end
    end)
end

RegisterNetEvent(SM.E.toggle, function()
    local src = source
    local ok, flooding = SM.Guard.rate(src, 'toggle')
    if not ok then
        if flooding then SM.Guard.violation(src, 'rate limit', 'toggle') end
        return
    end
    local rec = record(src)
    if not rec then return end
    if rec.active then return deactivate(src, 'key') end
    if rec.pending then return end
    rec.pending = true
    refresh(src, 'toggle', function(allowed)
        if not allowed then
            SM.Audit.denied(src, 'toggle without permission')
            SM.Server.notify(src, 'You do not have permission to use these powers.', 'error')
            return
        end
        if rec.active or isDead(src) then return end
        write(src, 'active', true)
        SM.SAC.setExempt(src, true)
        SM.Audit.toggle(src, true, 'key')
    end)
end)

---------------------------------------------------------------------------
-- Lifecycle (server-local events only; a net-sourced call is ignored)
---------------------------------------------------------------------------
local function fromClient() return (tonumber(source) or 0) > 0 end

AddEventHandler('esx:playerLoaded', function(playerId)
    if fromClient() then return end
    local src = tonumber(playerId)
    if src then refresh(src, 'loaded') end
end)

AddEventHandler('esx:setGroup', function(playerId)
    if fromClient() then return end
    local src = tonumber(playerId)
    if src then refresh(src, 'group') end
end)

AddEventHandler('playerJoining', function()
    local src = tonumber(source)
    if not src then return end
    SetTimeout(1000, function() refresh(src, 'join') end)
end)

AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    if not src then return end
    if players[src] and players[src].active then
        SM.SAC.setExempt(src, false)
        SM.Audit.toggle(src, false, 'dropped')
    end
    releaseBoth(src)
    players[src] = nil
    SM.Guard.forget(src)
    SM.Audit.forget(src)
end)

-- Sent by the dying player's own client; it can only affect that player.
RegisterNetEvent('esx:onPlayerDeath', function()
    local src = tonumber(source)
    if not src or not players[src] then return end
    releaseBoth(src)
    visualsOff(src)
end)

CreateThread(function()
    Wait(1000)
    for _, id in ipairs(GetPlayers()) do
        local src = tonumber(id)
        if record(src) then
            for i = 1, #KEYS do write(src, KEYS[i], false) end
            refresh(src, 'start')
        end
    end
end)

local recheck = tonumber(Config.Permissions.recheckSeconds) or 0
if recheck > 0 then
    CreateThread(function()
        while true do
            Wait(math.max(recheck, 30) * 1000)
            for src, rec in pairs(players) do
                if rec.allowed or rec.active then refresh(src, 'recheck') end
            end
        end
    end)
end

AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    stopping = true
    local carriers = {}
    for src in pairs(holding) do carriers[#carriers + 1] = src end
    for i = 1, #carriers do SM.Server.release(carriers[i]) end
    for src, rec in pairs(players) do
        if rec.active then
            SM.SAC.setExempt(src, false)
            TriggerClientEvent(SM.E.revoked, src)
        end
        for i = 1, #KEYS do write(src, KEYS[i], false) end
    end
end)

---------------------------------------------------------------------------
-- State bag protection: put our value back if a client writes one of our keys
---------------------------------------------------------------------------
local reasserting = {}

for i = 1, #KEYS do
    local key = KEYS[i]
    AddStateBagChangeHandler('superman:' .. key, nil, function(bagName, _, value)
        local src = tonumber(bagName:match('^player:(%d+)$'))
        if not src or stopping then return end
        local rec = players[src]
        local truth = false
        if rec then truth = rec[key] end
        if value == truth then return end
        local id = src .. key
        if reasserting[id] then return end
        reasserting[id] = true
        SetTimeout(100, function()
            reasserting[id] = nil
            if not GetPlayerName(src) then return end
            local current = players[src]
            local want = false
            if current then want = current[key] end
            if Player(src).state['superman:' .. key] == want then return end
            SM.Guard.violation(src, 'client wrote a protected state bag', key)
            Player(src).state:set('superman:' .. key, want, true)
        end)
    end)
end
