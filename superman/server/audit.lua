-- Audit log: console plus an optional Discord webhook (convar superman_webhook).
-- The webhook queue is bounded, sends one request at a time and honours 429.
SM = SM or {}
SM.Audit = {}

local queue, sending, dropped = {}, false, 0
local recent = {}       -- "src|kind|reason" -> GetGameTimer of the last log
local MAX_QUEUE = 100
local BATCH = 8
local SEND_GAP = 2000
local DEDUPE_MS = 5000

local function clean(value, max)
    -- also defuses @everyone / <@id> mentions in player-controlled text
    local s = tostring(value):gsub('[%c`]', ' '):gsub('@', '(at)')
    return s:sub(1, max or 120)
end

local function describe(src)
    if type(src) ~= 'number' or src <= 0 then return 'server' end
    local ids = {}
    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)
        if id and id:sub(1, 3) ~= 'ip:' then ids[#ids + 1] = id end
    end
    return ('%s [%d] %s'):format(clean(GetPlayerName(src) or 'unknown', 40), src, table.concat(ids, ' '))
end

local function pump()
    if sending or #queue == 0 then return end
    local url = GetConvar('superman_webhook', '')
    if url == '' then
        queue = {}
        return
    end
    sending = true

    local lines, size = {}, 0
    while queue[1] and #lines < BATCH and size + #queue[1] < 1800 do
        size = size + #queue[1] + 1
        lines[#lines + 1] = table.remove(queue, 1)
    end
    if #lines == 0 then lines[1] = table.remove(queue, 1):sub(1, 1800) end
    local count = #lines
    if dropped > 0 then
        lines[#lines + 1] = ('(%d entries dropped, queue full)'):format(dropped)
        dropped = 0
    end

    local body = json.encode({
        username = Config.Webhook.name,
        content = table.concat(lines, '\n'),
    })

    PerformHttpRequest(url, function(status, text, headers)
        local wait = SEND_GAP
        if status == 429 then
            local retry
            local ok, decoded = pcall(json.decode, text or '')
            if ok and type(decoded) == 'table' then retry = tonumber(decoded.retry_after) end
            retry = retry or tonumber(headers and (headers['Retry-After'] or headers['retry-after'])) or 5
            wait = math.ceil(retry * 1000) + 500
            for i = count, 1, -1 do table.insert(queue, 1, lines[i]) end
        end
        SetTimeout(wait, function()
            sending = false
            pump()
        end)
    end, 'POST', body, { ['Content-Type'] = 'application/json' })
end

local function push(line)
    print('[superman] ' .. line)
    if GetConvar('superman_webhook', '') == '' then return end
    if #queue >= MAX_QUEUE then
        dropped = dropped + 1
        return
    end
    queue[#queue + 1] = os.date('!%H:%M:%SZ ') .. line
    pump()
end

---Always logged (deduplicated per player and reason)
function SM.Audit.log(src, kind, reason, detail)
    local key = ('%s|%s|%s'):format(tostring(src), kind, reason)
    local now = GetGameTimer()
    if recent[key] and now - recent[key] < DEDUPE_MS then return end
    recent[key] = now
    push(('%s: %s%s | %s'):format(kind, clean(reason), detail ~= nil and (' (' .. clean(detail) .. ')') or '', describe(src)))
end

function SM.Audit.toggle(src, on, why)
    if not Config.Webhook.logToggles then return end
    push(('toggle: %s (%s) | %s'):format(on and 'on' or 'off', clean(why or 'key', 40), describe(src)))
end

function SM.Audit.denied(src, reason, detail)
    if Config.Webhook.logDenied then SM.Audit.log(src, 'denied', reason, detail) end
end

function SM.Audit.forget(src)
    local prefix = tostring(src) .. '|'
    for key in pairs(recent) do
        if key:sub(1, #prefix) == prefix then recent[key] = nil end
    end
end
