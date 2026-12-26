-- Server side of /smdebug: approves debuggers and prints their relayed lines.
-- Loads after server/main.lua. No thread exists while nobody is debugging.
SM = SM or {}

local EV_TOGGLE = 'superman:server:dbg:toggle'
local EV_LOG    = 'superman:server:dbg:log'
local EV_STATE  = 'superman:client:dbg:state'

local ACE = 'superman.debug'
local MAX_BATCH_LINES = 40
local MAX_LINE = 600
local MAX_BATCHES_PER_SEC = 15
local MAX_LINES_PER_SEC = 450
local RECHECK_MS = 30000

local approved = {}     -- src -> { window, batches, lines, dropped }
local requests = {}     -- src -> newest request number
local sequence = 0
local watching = false

local function clean(text, max)
    -- '^' starts a console colour code; control characters could forge log lines
    return (tostring(text):sub(1, max):gsub('[%c%^]', ' '))
end

local function name(src)
    return clean(GetPlayerName(src) or 'unknown', 40)
end

local function eligible(src, cb)
    SM.Perms.check(src, function(allowed)
        if not GetPlayerName(src) then return cb(false) end
        cb(allowed == true and (SM.Perms.isAdmin(src) or IsPlayerAceAllowed(tostring(src), ACE)) and true or false)
    end)
end

local function revoke(src, why)
    if not approved[src] then return end
    approved[src] = nil
    if GetPlayerName(src) then TriggerClientEvent(EV_STATE, src, false, why) end
    print(('[superman] anim debug revoked for %s [%d]: %s'):format(name(src), src, why))
end

local function recheck(src)
    local session = approved[src]
    if not session then return end
    eligible(src, function(ok)
        if not ok and approved[src] == session then revoke(src, 'permission lost') end
    end)
end

-- Exists only while somebody is debugging
local function watch()
    if watching then return end
    watching = true
    CreateThread(function()
        while next(approved) do
            Wait(RECHECK_MS)
            local list = {}
            for src in pairs(approved) do list[#list + 1] = src end
            for i = 1, #list do recheck(list[i]) end
        end
        watching = false
    end)
end

RegisterNetEvent(EV_TOGGLE, function(want)
    local src = tonumber(source)
    if not src or src <= 0 or type(want) ~= 'boolean' then return end
    if not want then
        requests[src] = nil
        if approved[src] then
            approved[src] = nil
            print(('[superman] anim debug off: %s [%d]'):format(name(src), src))
        end
        return
    end
    if not SM.Guard.rate(src, 'dbg_toggle') then return end
    sequence = sequence + 1
    local mine = sequence
    requests[src] = mine
    eligible(src, function(ok)
        if requests[src] ~= mine then return end
        requests[src] = nil
        if not ok then
            SM.Audit.denied(src, 'anim debug without permission')
            TriggerClientEvent(EV_STATE, src, false, 'denied')
            return
        end
        approved[src] = { window = GetGameTimer(), batches = 0, lines = 0, dropped = 0 }
        TriggerClientEvent(EV_STATE, src, true)
        print(('[superman] anim debug on: %s [%d]'):format(name(src), src))
        watch()
    end)
end)

RegisterNetEvent(EV_LOG, function(lines)
    local src = tonumber(source)
    local session = src and approved[src]
    if not session or type(lines) ~= 'table' then return end

    local now = GetGameTimer()
    if now - session.window >= 1000 then
        if session.dropped > 0 then
            print(('[smdbg %s #%d] (%d lines dropped, rate limit)'):format(name(src), src, session.dropped))
        end
        session.window, session.batches, session.lines, session.dropped = now, 0, 0, 0
    end
    session.batches = session.batches + 1
    local count = math.min(#lines, MAX_BATCH_LINES)
    if session.batches > MAX_BATCHES_PER_SEC then
        session.dropped = session.dropped + count
        return
    end

    local prefix = ('[smdbg %s #%d] '):format(name(src), src)
    for i = 1, count do
        local line = lines[i]
        if type(line) == 'string' then
            if session.lines >= MAX_LINES_PER_SEC then
                session.dropped = session.dropped + count - i + 1
                return
            end
            session.lines = session.lines + 1
            print(prefix .. clean(line, MAX_LINE))
        end
    end
end)

AddEventHandler('esx:setGroup', function(playerId)
    if (tonumber(source) or 0) > 0 then return end
    local src = tonumber(playerId)
    if src and approved[src] then
        SetTimeout(0, function() recheck(src) end)
    end
end)

AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    if not src then return end
    approved[src], requests[src] = nil, nil
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    local list = {}
    for src in pairs(approved) do list[#list + 1] = src end
    for i = 1, #list do revoke(list[i], 'resource stop') end
    requests = {}
end)
