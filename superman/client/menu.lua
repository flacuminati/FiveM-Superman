-- Settings (SM.settings, saved per player in KVP) and the ox_lib context menu.
local M = {}
local KVP = 'superman:settings'

local VEHICLE_ACTIONS = { 'Grab the driver', 'Rip the driver out', 'Carry the driver gently', 'Rip out and get in', 'Get in' }

-- key -> { label, min, max, step, default }
local NUMBERS = {
    speed      = { 'Levitating speed (m/s)', 10.0, Config.Flight.fastSpeed, 1, Config.Flight.speed },
    fastSpeed  = { 'Fast speed (m/s)', 25.0, Config.Flight.hyperSpeed, 5, Config.Flight.fastSpeed },
    hyperSpeed = { 'Hyper speed (m/s)', 50.0, Config.Flight.topSpeed, 10, Config.Flight.hyperSpeed },
    upSpeed    = { 'Climb speed (m/s)', 5.0, Config.Flight.upSpeed * 2, 1, Config.Flight.upSpeed },
    runSpeed   = { 'Running speed (m/s)', 7.0, Config.Ground.runSpeed, 1, Config.Ground.runSpeed },
}

local function load()
    local s = {
        invincible = true, superHp = false, destruction = true, superSpeed = true,
        superJump = Config.Ground.superJump, crosshair = true, hud = true, mph = false,
        volume = 0.8, solid = Config.Flight.collide, heatMode = 1, vehicleAction = 1,
    }
    for key, def in pairs(NUMBERS) do s[key] = def[5] end

    local raw = GetResourceKvpString(KVP)
    if raw then
        local ok, saved = pcall(json.decode, raw)
        if ok and type(saved) == 'table' then
            for key, value in pairs(saved) do
                if type(s[key]) == type(value) then s[key] = value end
            end
        end
    end

    for key, def in pairs(NUMBERS) do s[key] = SM.clamp(s[key], def[2], def[3]) end
    s.volume = SM.clamp(s.volume, 0.0, 1.0)
    s.heatMode = math.floor(SM.clamp(s.heatMode, 1, #SM.HeatModes))
    s.vehicleAction = math.floor(SM.clamp(s.vehicleAction, 1, #VEHICLE_ACTIONS))
    return s
end

SM.settings = load()

local function set(key, value)
    SM.settings[key] = value
    SetResourceKvp(KVP, json.encode(SM.settings))
    SM.emit('settings', key, value)
end

local function allowed()
    return LocalPlayer.state['superman:allowed'] == true
end

local openMain, openAbilities, openFlight, openScreen, openKeys

local function show(context)
    lib.registerContext(context)
    lib.showContext(context.id)
end

local function toggle(label, key, about, reopen, onChange)
    local on = SM.settings[key]
    return {
        title = ('%s: %s'):format(label, on and 'ON' or 'OFF'),
        description = about,
        icon = on and 'toggle-on' or 'toggle-off',
        onSelect = function()
            set(key, not on)
            if onChange then onChange(not on) end
            reopen()
        end,
    }
end

local function number(key, reopen)
    local def = NUMBERS[key]
    return {
        title = ('%s: %d'):format(def[1], math.floor(SM.settings[key] + 0.5)),
        description = ('Server range %d to %d'):format(math.floor(def[2]), math.floor(def[3])),
        icon = 'gauge-high',
        onSelect = function()
            local input = lib.inputDialog(def[1], {
                { type = 'slider', label = def[1], min = math.floor(def[2]), max = math.floor(def[3]),
                    step = def[4], default = math.floor(SM.settings[key] + 0.5) },
            })
            if input and tonumber(input[1]) then
                set(key, SM.clamp(tonumber(input[1]) + 0.0, def[2], def[3]))
            end
            reopen()
        end,
    }
end

openAbilities = function()
    show({
        id = 'superman_abilities', title = 'Health and abilities', menu = 'superman_main',
        options = {
            toggle('Invincible', 'invincible', 'Nothing hurts you. Turns Super HP off.', openAbilities,
                function(on) if on then set('superHp', false) end end),
            toggle('Super HP', 'superHp', ('%d health, regenerates after a while without damage.'):format(Config.Health.superHp),
                openAbilities, function(on) if on then set('invincible', false) end end),
            toggle('Destruction', 'destruction', 'Hits and landings cause explosions (if the server allows them).', openAbilities),
            toggle('Super speed', 'superSpeed', 'Sprint far faster on foot.', openAbilities),
            toggle('Super jump', 'superJump', 'Jump far higher.', openAbilities),
            number('runSpeed', openAbilities),
        },
    })
end

openFlight = function()
    show({
        id = 'superman_flight', title = 'Flight', menu = 'superman_main',
        options = {
            number('speed', openFlight),
            number('fastSpeed', openFlight),
            number('hyperSpeed', openFlight),
            number('upSpeed', openFlight),
            toggle('Walls stop you', 'solid', 'Off: fly through buildings.', openFlight),
        },
    })
end

openScreen = function()
    show({
        id = 'superman_screen', title = 'Screen and sound', menu = 'superman_main',
        options = {
            toggle('Crosshair', 'crosshair', nil, openScreen),
            toggle('Speed display and bars', 'hud', nil, openScreen),
            toggle('Miles per hour', 'mph', 'Off: km/h.', openScreen),
            {
                title = ('Volume: %d%%'):format(math.floor(SM.settings.volume * 100 + 0.5)),
                icon = 'volume-high',
                onSelect = function()
                    local input = lib.inputDialog('Volume', {
                        { type = 'slider', label = 'Volume (%)', min = 0, max = 100, step = 5,
                            default = math.floor(SM.settings.volume * 100 + 0.5) },
                    })
                    if input and tonumber(input[1]) then
                        set('volume', SM.clamp(tonumber(input[1]) / 100.0, 0.0, 1.0))
                    end
                    openScreen()
                end,
            },
        },
    })
end

openKeys = function()
    local ids = { 'powers', 'menu', 'fly', 'up', 'down', 'fast', 'punch', 'grab', 'lock', 'heat', 'heatNext', 'eyes', 'vehicle', 'freelook' }
    local options = {}
    for _, id in ipairs(ids) do
        local def = Config.Keys[id]
        if def then
            options[#options + 1] = {
                title = (def[2]:gsub('^Superman: ', '')),
                description = ('Default: %s'):format(def[1]),
                readOnly = true,
            }
        end
    end
    options[#options + 1] = { title = 'Rebind', description = 'Pause menu > Settings > Key Bindings > FiveM', readOnly = true }
    show({ id = 'superman_keys', title = 'Keys', menu = 'superman_main', options = options })
end

local function choose(title, key, list, onPick)
    local values = {}
    for i, label in ipairs(list) do values[i] = { value = tostring(i), label = label } end
    local input = lib.inputDialog(title, {
        { type = 'select', label = title, options = values, default = tostring(SM.settings[key]), required = true },
    })
    local picked = input and tonumber(input[1])
    if picked and list[picked] then
        set(key, picked)
        if onPick then onPick(picked) end
    end
end

openMain = function()
    if not allowed() then
        SM.notify('You do not have superpowers.', 'error')
        return
    end
    local active = LocalPlayer.state['superman:active'] == true
    local heatMode = SM.S.heatMode or SM.settings.heatMode
    show({
        id = 'superman_main', title = 'Superman',
        options = {
            {
                title = ('Powers: %s'):format(active and 'ON' or 'OFF'),
                icon = 'bolt',
                onSelect = function() TriggerServerEvent(SM.E.toggle) end,
            },
            {
                title = ('Laser type: %s'):format(SM.HeatModes[heatMode] or SM.HeatModes[1]),
                icon = 'eye',
                onSelect = function()
                    choose('Laser type', 'heatMode', SM.HeatModes, function(picked)
                        if SM.heat and SM.heat.setMode then SM.heat.setMode(picked) end
                    end)
                    openMain()
                end,
            },
            {
                title = ('Vehicle key: %s'):format(VEHICLE_ACTIONS[SM.settings.vehicleAction]),
                icon = 'car',
                onSelect = function()
                    choose('Vehicle key action', 'vehicleAction', VEHICLE_ACTIONS)
                    openMain()
                end,
            },
            { title = 'Health and abilities', icon = 'heart', arrow = true, onSelect = openAbilities },
            { title = 'Flight', icon = 'jet-fighter-up', arrow = true, onSelect = openFlight },
            { title = 'Screen and sound', icon = 'display', arrow = true, onSelect = openScreen },
            { title = 'Keys', icon = 'keyboard', arrow = true, onSelect = openKeys },
        },
    })
end

local function open()
    if IsPauseMenuActive() or IsNuiFocused() then return end
    openMain()
end

SM.on('key:menu', open)
RegisterCommand('superman', open, false)

RegisterNetEvent(SM.E.revoked, function()
    local id = lib.getOpenContextMenu()
    if id and id:sub(1, 9) == 'superman_' then lib.hideContext() end
end)

-- remember the laser type the player cycled to with the key
function M.stop()
    local mode = SM.S.heatMode
    if type(mode) == 'number' and SM.HeatModes[mode] and mode ~= SM.settings.heatMode then
        set('heatMode', mode)
    end
end

function M.start()
    SM.S.heatMode = SM.settings.heatMode
end

SM.register('menu', M)
