-- Passive powers of the local ped: invincibility or a super HP reserve,
-- proofs, breathing, super jump and super sprint.
local M = {}
SM.abilities = M

local BUFFER = 1000         -- super HP held in the ped itself, so one hit cannot kill
local DEAD_AT = 100         -- a player ped dies at this health
local BASE_RUN = 7.0        -- vanilla sprint speed in m/s
local UNDERWATER_DEFAULT = 15.0

local applied = {}          -- what is currently changed on the ped
local pool = nil            -- super HP reserve
local rate = 1.0

local function setting(name, default)
    local value = SM.settings and SM.settings[name]
    if value == nil then return default end
    return value
end

local function applyProofs(ped)
    local invincible = applied.invincible == true
    local blast = invincible or (SM.S.blastProofUntil ~= nil and SM.time < SM.S.blastProofUntil)
    -- bullet, fire, explosion, collision (falls), melee, steam, p7, drown
    SetEntityProofs(ped, invincible, invincible, blast, true, invincible, invincible, invincible, true)
end

local function removeSuperHp(ped, keepDamage)
    if not pool then return end
    if DoesEntityExist(ped) then
        SetPedMaxHealth(ped, pool.maxHealth)
        SetEntityMaxHealth(ped, pool.maxHealth)
        if keepDamage and not IsEntityDead(ped) then
            local health = math.min(pool.health, DEAD_AT + math.floor(pool.left))
            SetEntityHealth(ped, math.max(health, DEAD_AT + 1))
        end
        SetPedSuffersCriticalHits(ped, true)
    end
    pool = nil
    SM.S.superHp = nil
end

local function addSuperHp(ped)
    local maxHealth, health = GetEntityMaxHealth(ped), GetEntityHealth(ped)
    if health <= DEAD_AT then return end
    local total = Config.Health.superHp
    pool = { ped = ped, maxHealth = maxHealth, health = health, left = total, shown = 0, hitAt = -1000000, carry = 0.0 }
    local top = DEAD_AT + math.min(BUFFER, total)
    SetPedMaxHealth(ped, top)
    SetEntityMaxHealth(ped, top)
    SetEntityHealth(ped, top)
    SetPedSuffersCriticalHits(ped, false)
    pool.shown = GetEntityHealth(ped)
    SM.S.superHp = total
end

local function superHpTick(ped, dt)
    local health = GetEntityHealth(ped)
    if health < pool.shown then
        pool.left = math.max(0, pool.left - (pool.shown - health))
        pool.hitAt = SM.time
    elseif SM.time - pool.hitAt > Config.Health.regenDelayMs and pool.left < Config.Health.superHp then
        pool.carry = pool.carry + Config.Health.regenPerSecond * dt
        local whole = math.floor(pool.carry)
        if whole > 0 then
            pool.carry = pool.carry - whole
            pool.left = math.min(Config.Health.superHp, pool.left + whole)
        end
    end
    local want = DEAD_AT + math.floor(math.min(pool.left, BUFFER))
    if pool.left > 0 and health > 0 and health ~= want then
        SetEntityHealth(ped, want)
        health = GetEntityHealth(ped)
    end
    pool.shown = health
    SM.S.superHp = pool.left
end

-- Follow the menu toggles
local function refresh()
    local ped = SM.ped
    local invincible = setting('invincible', true) and true or false
    local superHp = not invincible and setting('superHp', false) and true or false

    if invincible ~= applied.invincible then
        applied.invincible = invincible
        SM.AC.godmode(invincible or superHp)
        SetEntityInvincible(ped, invincible)
    end
    if superHp and not pool then
        SM.AC.godmode(true)
        addSuperHp(ped)
    elseif not superHp and pool then
        removeSuperHp(ped, true)
    end
    applyProofs(ped)
end

---Blast proof for a moment, applied at once (the slow loop could be too late).
function M.protect(ms)
    SM.S.blastProofUntil = SM.time + ms
    applyProofs(SM.ped)
end

local function superJump()
    return Config.Ground.superJump and setting('superJump', true)
end

---Super jump used by the flight module when the take off key is only tapped.
function M.hop()
    if not SM.S.active or SM.S.flying then return end
    local ped = SM.ped
    if IsPedInAnyVehicle(ped, false) or IsEntityInAir(ped) or IsPedRagdoll(ped) or IsPedSwimming(ped) or IsEntityAttached(ped) then
        return
    end
    local run = GetEntityVelocity(ped)
    TaskJump(ped, true, false, false)
    if not superJump() then return end
    SM.after(180, function()
        if SM.S.flying then return end
        local boost = IsPedSprinting(SM.ped) and 1.6 or 1.25
        SetEntityVelocity(SM.ped, run.x * boost, run.y * boost, 9.5)
    end)
end

---Super HP left and its maximum; nil while the reserve is not in use.
function M.health()
    if not pool then return nil end
    return pool.left, Config.Health.superHp
end

function M.start()
    applied, pool, rate = {}, nil, 1.0
    local ped = SM.ped
    SetPedCanRagdoll(ped, false)
    SetPedCanRagdollFromPlayerImpact(ped, false)
    SetPedDiesInWater(ped, false)
    SetPedMaxTimeUnderwater(ped, 10000.0)
    refresh()
end

function M.tick(dt)
    local ped = SM.ped
    local player = PlayerId()
    if pool then superHpTick(ped, dt) end
    ResetPlayerStamina(player)

    if SM.S.flying then
        rate = 1.0
        return
    end
    if superJump() then SetSuperJumpThisFrame(player) end

    local sprinting = Config.Ground.superSprint and setting('superSpeed', true)
        and not IsPedInAnyVehicle(ped, false) and IsControlPressed(0, 21)
        and (IsPedRunning(ped) or IsPedSprinting(ped)) and not SM.S.charge
    local target = sprinting and SM.clamp(setting('runSpeed', Config.Ground.runSpeed) / BASE_RUN, 1.0, 3.5) or 1.0
    rate = rate + (target - rate) * math.min(1.0, dt * (sprinting and 2.5 or 8.0))
    if rate > 1.01 then SetPedMoveRateOverride(ped, rate) end
end

function M.slow()
    refresh()
    SetPedCanRagdoll(SM.ped, false)
end

function M.stop()
    local ped = SM.ped
    local had = applied.invincible ~= nil or pool ~= nil
    removeSuperHp(pool and pool.ped or ped, true)
    if had and DoesEntityExist(ped) then
        SetEntityInvincible(ped, false)
        SetEntityProofs(ped, false, false, false, false, false, false, false, false)
        SetPedCanRagdoll(ped, true)
        SetPedCanRagdollFromPlayerImpact(ped, true)
        SetPedDiesInWater(ped, true)
        SetPedMaxTimeUnderwater(ped, UNDERWATER_DEFAULT)
        SetPedMoveRateOverride(ped, 1.0)
        SM.AC.godmode(false)
    end
    applied, rate = {}, 1.0
    SM.S.blastProofUntil = nil
end

SM.register('abilities', M)
