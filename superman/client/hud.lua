-- HUD: the NUI draws the dial, crosshair, bars and text; the lock marker is a
-- game sprite so it can follow its target every frame.
-- Inputs read from SM.S: flying, mode, velocity, charge or heatCharge (0..1),
-- superHp (number), heatMode (1..5), freelook (bool).
-- SM.hud.setCharge / setHp override the charge and super HP values.
local M = {}
SM.hud = {}

local TXD = 'superman_hud'
local textureReady = false
local nextSend = 0
local lastSent = nil        -- serialised copy of the last state message
local crosshair = 'blue'
local chargeOverride, hpOverride = nil, nil

function SM.hud.flash(r, g, b, a, ms)
    a = a or 120
    if a <= 1.0 then a = a * 255 end
    SendNUIMessage({ type = 'flash', r = r or 255, g = g or 255, b = b or 255,
        a = SM.clamp(a / 255.0, 0.0, 0.9), ms = ms or 200 })
end

function SM.hud.setCharge(value) chargeOverride = value end
function SM.hud.setHp(value) hpOverride = value end

local function loadTexture()
    if textureReady then return true end
    local txd = CreateRuntimeTxd(TXD)
    CreateRuntimeTextureFromImage(txd, 'lock', 'html/img/target_red.png')
    textureReady = true
    return true
end

local function lockedEntity()
    local target = SM.lockTarget and SM.lockTarget() or nil
    if target and DoesEntityExist(target) then return target end
    return nil
end

local function drawLock(entity)
    local pos
    if IsEntityAPed(entity) then
        pos = GetPedBoneCoords(entity, 31086, 0.0, 0.0, 0.0)
    else
        pos = GetEntityCoords(entity)
    end
    local distance = #(pos - GetGameplayCamCoord())
    local size = 0.055 * SM.clamp(1.0 - distance / 250.0, 0.4, 1.0)
    SetDrawOrigin(pos.x, pos.y, pos.z, 0)
    DrawSprite(TXD, 'lock', 0.0, 0.0, size / GetAspectRatio(false), size, 0.0, 255, 255, 255, 255)
    ClearDrawOrigin()
end

local function snapshot()
    local s = SM.settings
    local velocity = SM.S.velocity
    local speed = (SM.S.flying and velocity) and #velocity or GetEntitySpeed(SM.ped)
    local shown = math.floor(speed * (s.mph and 2.236936 or 3.6) + 0.5)
    local charge = chargeOverride or SM.S.charge or SM.S.heatCharge or 0.0
    local hp = -1
    if s.superHp and not s.invincible then
        hp = math.floor(hpOverride or SM.S.superHp or Config.Health.superHp)
    end
    local heatMode = SM.S.heatMode or s.heatMode or 1
    return {
        type = 'state',
        show = s.hud and not IsPauseMenuActive(),
        crosshair = s.crosshair and not IsPauseMenuActive() and crosshair or false,
        speed = shown,
        mph = s.mph and true or false,
        dial = (SM.S.flying or speed > 8.0) and true or false,
        mode = SM.S.mode or 'ground',
        charge = math.floor(SM.clamp(charge, 0.0, 1.0) * 100 + 0.5) / 100,
        hp = hp,
        hpMax = Config.Health.superHp,
        heatMode = type(heatMode) == 'number' and heatMode or 1,
        freelook = SM.S.freelook and true or false,
    }
end

local ORDER = { 'show', 'crosshair', 'speed', 'mph', 'dial', 'mode', 'charge', 'hp', 'heatMode', 'freelook' }

local function send()
    local state = snapshot()
    local parts = {}
    for i = 1, #ORDER do parts[i] = tostring(state[ORDER[i]]) end
    local key = table.concat(parts, '|')
    if key == lastSent then return end
    lastSent = key
    SendNUIMessage(state)
end

function M.start()
    lastSent, nextSend, crosshair = nil, 0, 'blue'
    chargeOverride, hpOverride = nil, nil
    loadTexture()
end

function M.tick()
    local target = lockedEntity()
    if target and SM.settings.hud and not IsPauseMenuActive() then drawLock(target) end
    if SM.time >= nextSend then
        nextSend = SM.time + 100
        send()
    end
end

function M.slow()
    if not SM.settings.crosshair then return end
    if lockedEntity() then
        crosshair = 'red'
        return
    end
    local colour = 'blue'
    if SM.aim then
        local _, entity = SM.aim(Config.Combat.lockRange)
        if entity and entity ~= 0 and DoesEntityExist(entity) and (IsEntityAPed(entity) or IsEntityAVehicle(entity)) then
            colour = 'yellow'
        end
    end
    crosshair = colour
end

function M.stop()
    lastSent = nil
    chargeOverride, hpOverride = nil, nil
    SendNUIMessage({ type = 'hide' })
end

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then SendNUIMessage({ type = 'hide' }) end
end)

SM.register('hud', M)
