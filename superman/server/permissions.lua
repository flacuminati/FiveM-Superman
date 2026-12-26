-- Permission adapters. Any enabled method that matches grants access; anything
-- that errors or times out counts as "no match".
SM = SM or {}
SM.Perms = {}

local ESX = exports['es_extended']:getSharedObject()

function SM.Perms.group(src)
    local xPlayer = ESX.GetPlayerFromId(src)
    return xPlayer and xPlayer.getGroup() or nil
end

function SM.Perms.isAdmin(src)
    local group = SM.Perms.group(src)
    return group ~= nil and Config.AdminGroups[group] == true
end

local function identifierMatch(src)
    local wanted = {}
    for k, v in pairs(Config.Permissions.identifiers or {}) do
        -- accepts both { 'license:x' } and { ['license:x'] = true }
        if type(k) == 'number' then wanted[v] = true elseif v then wanted[k] = true end
    end
    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        if wanted[GetPlayerIdentifier(src, i)] then return true end
    end
    return false
end

local function roleMatch(roles)
    if type(roles) ~= 'table' then return false end
    local wanted = {}
    for _, id in pairs(Config.Permissions.discord.roleIds or {}) do wanted[tostring(id)] = true end
    for _, id in pairs(roles) do
        if wanted[tostring(id)] then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Discord bot adapter: TTL cache, one request in flight per user, 429 aware
---------------------------------------------------------------------------
local cache = {}        -- discord user id -> { roles, expires }
local waiting = {}      -- discord user id -> list of callbacks
local blockedUntil = 0  -- GetGameTimer until which Discord asked us to wait

local function discordId(src)
    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)
        local digits = id and id:match('^discord:(%d+)$')
        if digits then return digits end
    end
end

local function finish(user, roles, ttl)
    cache[user] = { roles = roles, expires = GetGameTimer() + ttl * 1000 }
    local list = waiting[user]
    waiting[user] = nil
    for i = 1, #(list or {}) do list[i](roles) end
end

local function request(user, attempt)
    local token = GetConvar('superman_discord_token', '')
    local guild = GetConvar('superman_discord_guild', '')
    local cfg = Config.Permissions.discord
    if token == '' or not guild:match('^%d+$') then
        SM.Audit.log(0, 'config', 'superman_discord_token / superman_discord_guild not set')
        return finish(user, false, cfg.errorTtl)
    end

    local delay = blockedUntil - GetGameTimer()
    if delay > 0 then
        if delay > 30000 then return finish(user, false, cfg.errorTtl) end
        return SetTimeout(delay + 100, function() request(user, attempt) end)
    end

    local done = false
    SetTimeout(15000, function()
        if done then return end
        done = true
        finish(user, false, cfg.errorTtl)
    end)

    PerformHttpRequest(('https://discord.com/api/v10/guilds/%s/members/%s'):format(guild, user),
        function(status, text, headers)
            if done then return end
            done = true
            local ok, body = pcall(json.decode, text or '')
            if not ok or type(body) ~= 'table' then body = {} end
            if status == 200 and type(body.roles) == 'table' then
                finish(user, body.roles, cfg.cacheTtl)
            elseif status == 404 then
                finish(user, false, cfg.cacheTtl)
            elseif status == 429 then
                local retry = tonumber(body.retry_after)
                    or tonumber(headers and (headers['Retry-After'] or headers['retry-after'])) or 5
                blockedUntil = GetGameTimer() + math.ceil(retry * 1000)
                if attempt < 3 then
                    request(user, attempt + 1)
                else
                    finish(user, false, cfg.errorTtl)
                end
            else
                SM.Audit.log(0, 'discord', 'role lookup failed', status)
                finish(user, false, cfg.errorTtl)
            end
        end, 'GET', '', { ['Authorization'] = 'Bot ' .. token })
end

local function botRoles(src, cb)
    local user = discordId(src)
    if not user then return cb(false) end
    local hit = cache[user]
    if hit and hit.expires > GetGameTimer() then return cb(hit.roles) end
    if waiting[user] then
        waiting[user][#waiting[user] + 1] = cb
        return
    end
    waiting[user] = { cb }
    request(user, 1)
end

local function discordCheck(src, cb)
    local cfg = Config.Permissions.discord
    if not cfg.enabled then return cb(false) end
    if cfg.adapter == 'discordaceperms' then
        cb(IsPlayerAceAllowed(tostring(src), cfg.acePermission) and true or false)
    elseif cfg.adapter == 'badger' then
        CreateThread(function()
            local ok, roles = pcall(function() return exports.Badger_Discord_API:GetDiscordRoles(src) end)
            cb(ok and roleMatch(roles))
        end)
    elseif cfg.adapter == 'bot' then
        botRoles(src, function(roles) cb(roleMatch(roles)) end)
    else
        cb(false)
    end
end

---cb(allowed, method). May run synchronously or later.
function SM.Perms.check(src, cb)
    local cfg = Config.Permissions
    if not GetPlayerName(src) then return cb(false) end
    local group = SM.Perms.group(src)
    if group and cfg.esxGroups[group] then return cb(true, 'group') end
    if cfg.ace and cfg.ace ~= '' and IsPlayerAceAllowed(tostring(src), cfg.ace) then return cb(true, 'ace') end
    if identifierMatch(src) then return cb(true, 'identifier') end
    discordCheck(src, function(ok) cb(ok == true, ok and 'discord' or nil) end)
end
