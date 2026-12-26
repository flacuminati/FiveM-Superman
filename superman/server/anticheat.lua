-- Server-side anti-cheat: rate limits, violation counting, explosion approvals,
-- filtering of game events sent by superman-active players, and the hooks for
-- your own anti-cheat's server exports.
SM = SM or {}
SM.Guard = {}
SM.SAC = {}

---------------------------------------------------------------------------
-- Hooks for your anti-cheat. Server exports cannot be forged by a client.
---------------------------------------------------------------------------
---Powers turned on or off for a player
function SM.SAC.setExempt(src, on)
    -- exports['your_anticheat']:SetExempt(src, 'superman', on)
end

---An explosion was approved for this player
function SM.SAC.explosion(src, coords, scale)
    -- exports['your_anticheat']:AllowExplosion(src, coords)
end

---A player was told to take scripted damage from another player
function SM.SAC.playerDamage(attacker, victim, amount)
    -- exports['your_anticheat']:AllowDamage(victim, amount)
end

---------------------------------------------------------------------------
-- Rate limits (fixed window per player and key)
---------------------------------------------------------------------------
local buckets = {}      -- src -> key -> { start, count }
local violations = {}   -- src -> list of GetGameTimer
local tickets = {}      -- src -> list of { coords, scale, expires }
local DEFAULT_RATE = { 8, 2 }

---Returns allowed, flooding. Going slightly over (lag bunching, key mashing) is
---only dropped; flooding (three times the limit) is what counts as a violation.
function SM.Guard.rate(src, key)
    local limit = Config.Limits.rate[key] or DEFAULT_RATE
    local mine = buckets[src]
    if not mine then
        mine = {}
        buckets[src] = mine
    end
    local now = GetGameTimer()
    local b = mine[key]
    if not b or now - b.start >= limit[2] * 1000 then
        mine[key] = { start = now, count = 1 }
        return true
    end
    b.count = b.count + 1
    return b.count <= limit[1], b.count > limit[1] * 3
end

---Something a legitimate client never does
function SM.Guard.violation(src, reason, detail)
    SM.Audit.log(src, 'violation', reason, detail)
    local now = GetGameTimer()
    local list, kept = violations[src] or {}, {}
    for i = 1, #list do
        if now - list[i] < 60000 then kept[#kept + 1] = list[i] end
    end
    kept[#kept + 1] = now
    violations[src] = kept
    if #kept > Config.Limits.maxViolations and Config.Limits.dropOnViolations then
        violations[src] = {}
        SM.Audit.log(src, 'violation', 'dropped for repeated violations')
        DropPlayer(src, 'Superman: too many invalid requests')
    end
end

function SM.Guard.forget(src)
    buckets[src], violations[src], tickets[src] = nil, nil, nil
end

---------------------------------------------------------------------------
-- Explosion approvals
---------------------------------------------------------------------------
function SM.Guard.approveExplosion(src, coords, scale)
    local now, kept = GetGameTimer(), {}
    for _, t in ipairs(tickets[src] or {}) do
        if t.expires > now then kept[#kept + 1] = t end
    end
    if #kept >= 8 then table.remove(kept, 1) end
    kept[#kept + 1] = { coords = coords, scale = scale, expires = now + 3000 }
    tickets[src] = kept
    SM.SAC.explosion(src, coords, scale)
end

local function useTicket(src, pos, scale)
    local list = tickets[src]
    if not list then return false end
    local now = GetGameTimer()
    for i = 1, #list do
        local t = list[i]
        if t.expires > now and #(t.coords - pos) <= 8.0 and scale <= math.max(t.scale, 1.0) + 0.01 then
            table.remove(list, i)
            return true
        end
    end
    return false
end

-- Explosion types the world produces by itself (vehicles, pumps, canisters...).
-- These are left alone even for superman players.
local ENVIRONMENT = {}
for _, t in ipairs({ 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 23, 24, 26, 27, 28, 29, 30, 31 }) do
    ENVIRONMENT[t] = true
end

AddEventHandler('explosionEvent', function(sender, ev)
    local src = tonumber(sender)
    if not src or type(ev) ~= 'table' or not SM.Server.isActive(src) then return end
    local kind = ev.explosionType
    if ENVIRONMENT[kind] and kind ~= Config.Combat.explosionType then return end
    local pos = vector3((ev.posX or 0.0) + 0.0, (ev.posY or 0.0) + 0.0, (ev.posZ or 0.0) + 0.0)
    if Config.AllowExplosions and kind == Config.Combat.explosionType
        and useTicket(src, pos, tonumber(ev.damageScale) or 1.0) then
        return
    end
    CancelEvent()
    SM.Audit.denied(src, 'unapproved explosion cancelled', kind)
end)

---------------------------------------------------------------------------
-- Weapon damage from superman-active players against other players
---------------------------------------------------------------------------
local function hash32(name) return GetHashKey(name) & 0xFFFFFFFF end

local UNARMED = hash32('WEAPON_UNARMED')
local EXPLOSION = hash32('WEAPON_EXPLOSION')

local function hitsPlayer(data, src)
    local ids = data.hitGlobalIds
    if type(ids) ~= 'table' or #ids == 0 then ids = { data.hitGlobalId } end
    local hit = {}
    for i = 1, #ids do
        if ids[i] and ids[i] ~= 0 then
            local ent = NetworkGetEntityFromNetworkId(ids[i])
            if ent ~= 0 then hit[ent] = true end
        end
    end
    for _, id in ipairs(GetPlayers()) do
        local other = tonumber(id)
        if other ~= src and hit[GetPlayerPed(other)] then return true end
    end
    return false
end

AddEventHandler('weaponDamageEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or type(data) ~= 'table' or not SM.Server.isActive(src) then return end
    local weapon = (tonumber(data.weaponType) or 0) & 0xFFFFFFFF
    local blocked = (weapon == UNARMED and not Config.AllowPunchPlayers)
        or (weapon == EXPLOSION and not Config.AllowExplosions)
    if blocked and hitsPlayer(data, src) then
        CancelEvent()
        SM.Audit.denied(src, 'direct damage to player cancelled', weapon)
    end
end)
