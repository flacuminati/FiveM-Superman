-- Activation lifecycle, module registry, keys and the only two powered loops.
-- Idle cost is zero: no thread exists until the server sets superman:active.
SM = SM or {}

SM.S = {            -- shared client state, reset on every deactivation
    active = false,
}
SM.ped, SM.coords, SM.dt, SM.time = 0, vector3(0.0, 0.0, 0.0), 0.0, 0
SM.held = {}        -- key id -> true while held
SM.modules = {}     -- ordered list of { name, mod }

local handlers = {}     -- event -> list of functions
local blocked = {}      -- controls to disable this frame
local session = 0

---Register a module. Optional fields: start(), stop(reason), tick(dt), slow()
function SM.register(name, mod)
    SM.modules[#SM.modules + 1] = { name = name, mod = mod }
end

---Local event bus. Key events are 'key:<id>' with (down:boolean)
function SM.on(event, fn)
    handlers[event] = handlers[event] or {}
    handlers[event][#handlers[event] + 1] = fn
end

function SM.emit(event, ...)
    local list = handlers[event]
    if not list then return end
    for i = 1, #list do
        local ok, err = pcall(list[i], ...)
        if not ok then print(('[superman] %s: %s'):format(event, err)) end
    end
end

---Disable a game control for the current frame
function SM.block(...)
    for i = 1, select('#', ...) do blocked[(select(i, ...))] = true end
end

---Run fn after ms, only if powers stayed on since the call
function SM.after(ms, fn)
    local mine = session
    SetTimeout(ms, function()
        if SM.S.active and session == mine then fn() end
    end)
end

function SM.notify(msg, kind)
    lib.notify({ title = 'Superman', description = msg, type = kind or 'inform' })
end

function SM.camera()
    local rot = GetGameplayCamRot(2)
    return GetGameplayCamCoord(), SM.rotToDir(rot), rot
end

local function each(method, ...)
    for i = 1, #SM.modules do
        local entry = SM.modules[i]
        local fn = entry.mod[method]
        if fn then
            local ok, err = pcall(fn, ...)
            if not ok then print(('[superman] %s.%s: %s'):format(entry.name, method, err)) end
        end
    end
end

local function refresh()
    SM.ped = PlayerPedId()
    SM.coords = GetEntityCoords(SM.ped)
    SM.time = GetGameTimer()
end

local function deactivate(reason)
    if not SM.S.active then return end
    SM.S.active = false
    session = session + 1
    refresh()
    each('stop', reason)
    SM.held, blocked = {}, {}
    SM.S = { active = false }
end

local function activate()
    if SM.S.active then return end
    refresh()
    if IsEntityDead(SM.ped) then return end
    session = session + 1
    local mine = session
    SM.S = { active = true }
    each('start')

    CreateThread(function()
        local ped = SM.ped
        while SM.S.active and session == mine do
            refresh()
            SM.dt = SM.clamp(GetFrameTime(), 0.001, 0.1)
            if SM.ped ~= ped then
                -- model change or respawn: rebuild everything on the new ped
                deactivate('ped')
                SetTimeout(500, function()
                    if LocalPlayer.state['superman:active'] then activate() end
                end)
                return
            end
            if IsEntityDead(SM.ped) then
                deactivate('death')
                return
            end
            each('tick', SM.dt)
            for control in pairs(blocked) do
                DisableControlAction(0, control, true)
                blocked[control] = nil
            end
            Wait(0)
        end
    end)

    CreateThread(function()
        while SM.S.active and session == mine do
            each('slow')
            Wait(200)
        end
    end)
end

-- The server is the only writer of this state bag.
AddStateBagChangeHandler('superman:active', ('player:%s'):format(GetPlayerServerId(PlayerId())), function(_, _, value)
    SetTimeout(0, function()
        if value == true then activate() else deactivate('off') end
    end)
end)

-- Resource restart while the bag is already set
CreateThread(function()
    Wait(1000)
    if LocalPlayer.state['superman:active'] then activate() end
end)

-- Respawn after death while the server still has powers on
AddEventHandler('esx:onPlayerSpawn', function()
    SetTimeout(1500, function()
        if LocalPlayer.state['superman:active'] then activate() end
    end)
end)
AddEventHandler('playerSpawned', function()
    SetTimeout(1500, function()
        if LocalPlayer.state['superman:active'] then activate() end
    end)
end)

RegisterNetEvent(SM.E.revoked, function() deactivate('revoked') end)
RegisterNetEvent(SM.E.notify, function(msg, kind) SM.notify(msg, kind) end)

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then deactivate('resource') end
end)

---------------------------------------------------------------------------
-- Keys
---------------------------------------------------------------------------
for id, def in pairs(Config.Keys) do
    local command = 'superman_' .. id
    if id == 'powers' then
        RegisterCommand(command, function() TriggerServerEvent(SM.E.toggle) end, false)
        RegisterKeyMapping(command, def[2], def[3] or 'keyboard', def[1])
    elseif id == 'menu' then
        RegisterCommand(command, function() SM.emit('key:menu', true) end, false)
        RegisterKeyMapping(command, def[2], def[3] or 'keyboard', def[1])
    else
        RegisterCommand('+' .. command, function()
            if not SM.S.active or IsPauseMenuActive() or IsNuiFocused() then return end
            SM.held[id] = true
            SM.emit('key:' .. id, true)
        end, false)
        RegisterCommand('-' .. command, function()
            if not SM.held[id] then return end
            SM.held[id] = nil
            SM.emit('key:' .. id, false)
        end, false)
        RegisterKeyMapping('+' .. command, def[2], def[3] or 'keyboard', def[1])
    end
end
