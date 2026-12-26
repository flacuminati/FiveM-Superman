-- Client side of the server protocol: action approval, entity control, state sync.
local M = {}
local sent = {}     -- state key -> last value sent to the server

local recent = {}   -- action -> times of the requests inside its rate window

-- Stay inside the server's per-action limits, so normal play is never counted
-- against the player. 'release' is never held back.
local function withinLimit(name)
    local limit = name ~= 'release' and Config.Limits.rate[name]
    if not limit then return true end
    local now = GetGameTimer()
    local span = limit[2] * 1000 + 100
    local times = recent[name] or {}
    recent[name] = times
    while times[1] and now - times[1] >= span do table.remove(times, 1) end
    if #times >= limit[1] then return false end
    times[#times + 1] = now
    return true
end

---Ask the server to approve a destructive action. Must run in a thread; yields.
---@return boolean approved
function SM.request(name, data)
    if not coroutine.isyieldable() then
        print(('[superman] SM.request(%s) called outside a thread'):format(tostring(name)))
        return false
    end
    if not withinLimit(name) then return false end
    local ok, result = pcall(lib.callback.await, SM.E.action, false, name, data or {})
    if not ok then
        print(('[superman] request %s failed: %s'):format(tostring(name), tostring(result)))
        return false
    end
    return result == true
end

---Request network control of an entity. Yields while waiting.
---@return boolean controlled (true for non-networked entities)
function SM.control(entity, timeoutMs)
    if not entity or entity == 0 or not DoesEntityExist(entity) then return false end
    if not NetworkGetEntityIsNetworked(entity) then return true end
    if NetworkHasControlOfEntity(entity) then return true end
    NetworkRequestControlOfEntity(entity)
    if not coroutine.isyieldable() then return NetworkHasControlOfEntity(entity) end
    local deadline = GetGameTimer() + (timeoutMs or 500)
    while GetGameTimer() < deadline do
        Wait(0)
        if not DoesEntityExist(entity) then return false end
        if NetworkHasControlOfEntity(entity) then return true end
        NetworkRequestControlOfEntity(entity)
    end
    return NetworkHasControlOfEntity(entity)
end

---@return integer|nil
function SM.netId(entity)
    if not entity or entity == 0 or not DoesEntityExist(entity) then return nil end
    if not NetworkGetEntityIsNetworked(entity) then return nil end
    return NetworkGetNetworkIdFromEntity(entity)
end

---Publish 'flight' | 'eyes' | 'heat' to the server, only when it changes.
function SM.setState(key, value)
    if sent[key] == value then return end
    sent[key] = value
    TriggerServerEvent(SM.E.sync, key, value)
end

---@return integer|nil serverId of the player controlling this ped
function SM.playerOf(ped)
    if not ped or ped == 0 or not DoesEntityExist(ped) or not IsPedAPlayer(ped) then return nil end
    local index = NetworkGetPlayerIndexFromPed(ped)
    if index == -1 then return nil end
    local serverId = GetPlayerServerId(index)
    if serverId == 0 then return nil end
    return serverId
end

function M.start()
    sent = {}
end

SM.register('net', M)
