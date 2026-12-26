-- Entity queries, the shape test ray, camera aim and lock-on.
-- Everything is lazy: nothing is scanned unless somebody asks.
local M = {}
SM.pools = {}

local RAY_FLAGS = 1 | 2 | 4 | 8 | 16      -- world, vehicles, peds, ragdolls, objects
local LOCK_CONE = math.cos(math.rad(12.0))
local LOCK_MAX_DIST = 500.0
local LOCK_LOST_MS = 1500

local cache = {}                          -- pool name -> { at, list }
local aimCache = {}                       -- last aim result
local lock = nil                          -- locked entity
local lockSeen = 0                        -- last time the lock was visible

---------------------------------------------------------------------------
-- Pools
---------------------------------------------------------------------------
local function scan(pool)
    local now = GetGameTimer()
    local c = cache[pool]
    if c and now - c.at < Config.Budget.scanMs then return c.list end
    local me = PlayerPedId()
    local origin = GetEntityCoords(me)
    local list = {}
    local all = GetGamePool(pool)
    for i = 1, #all do
        local e = all[i]
        if e ~= me and #(GetEntityCoords(e) - origin) <= Config.Budget.scanRange then
            list[#list + 1] = e
        end
    end
    cache[pool] = { at = now, list = list }
    return list
end

---Peds within scanRange, never the local ped
function SM.pools.peds() return scan('CPed') end

---Vehicles within scanRange
function SM.pools.vehicles() return scan('CVehicle') end

-- excl is an entity handle or a set { [entity] = true }
local function excluded(e, excl)
    if type(excl) == 'table' then return excl[e] == true end
    return e == excl
end

local function closest(list, coords, radius, excl)
    local best, bestDist = nil, radius
    for i = 1, #list do
        local e = list[i]
        if not excluded(e, excl) and DoesEntityExist(e) then
            local d = #(GetEntityCoords(e) - coords)
            if d <= bestDist then best, bestDist = e, d end
        end
    end
    return best
end

function SM.pools.closestPed(coords, radius, excl)
    return closest(SM.pools.peds(), coords, radius, excl)
end

function SM.pools.closestVehicle(coords, radius, excl)
    return closest(SM.pools.vehicles(), coords, radius, excl)
end

---------------------------------------------------------------------------
-- Ray
---------------------------------------------------------------------------
---@return boolean hit, vector3 coords, vector3 normal, integer|nil entity
function SM.raycast(from, to, ignoreEntity)
    local handle = StartExpensiveSynchronousShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z,
        RAY_FLAGS, ignoreEntity or PlayerPedId(), 7)
    local _, hit, coords, normal, entity = GetShapeTestResult(handle)
    if hit ~= true and hit ~= 1 then
        return false, to, vector3(0.0, 0.0, 1.0), nil
    end
    if not entity or entity == 0 or not DoesEntityExist(entity) or GetEntityType(entity) == 0 then
        entity = nil
    end
    return true, coords, normal, entity
end

---------------------------------------------------------------------------
-- Lock-on
---------------------------------------------------------------------------
local function centre(e)
    if IsEntityAPed(e) then return GetPedBoneCoords(e, 24818, 0.0, 0.0, 0.0) end
    return GetEntityCoords(e)
end

local function visible(e)
    return HasEntityClearLosToEntity(SM.ped, e, 17)
end

local function setLock(e)
    lock = e
    lockSeen = GetGameTimer()
    aimCache = {}
    SM.S.lock = e
end

function SM.lockTarget()
    if lock and SM.S.active and DoesEntityExist(lock) then return lock end
    return nil
end

local function lockable(e)
    return e ~= SM.ped and DoesEntityExist(e) and IsEntityVisible(e)
        and (IsEntityAPed(e) or IsEntityAVehicle(e))
        and not (IsEntityAPed(e) and IsPedInAnyVehicle(e, false))
        and e ~= (SM.carry and SM.carry.holding())
        and e ~= GetVehiclePedIsIn(SM.ped, false)
end

-- What the player is looking at: the entity under the crosshair, otherwise the
-- one closest to the screen centre. Runs once per key press, so it may read the
-- full pools (lock range is longer than the scan range).
local function findTarget()
    local cam, dir = SM.camera()
    local range = Config.Combat.lockRange
    local start = cam + dir * #(cam - SM.coords)
    local _, _, _, under = SM.raycast(start, start + dir * range, SM.ped)
    if under and lockable(under) then return under end

    local candidates = {}
    for _, pool in ipairs({ 'CPed', 'CVehicle' }) do
        local all = GetGamePool(pool)
        for i = 1, #all do
            local e = all[i]
            local to = GetEntityCoords(e) - cam
            local d = #to
            if d > 0.5 and d <= range then
                local facing = SM.dot(to / d, dir)
                if facing >= LOCK_CONE and lockable(e) then
                    local score = (1.0 - facing) * 100.0 + d / range
                    if IsEntityDead(e) then score = score + 1.0 end
                    candidates[#candidates + 1] = { e = e, score = score }
                end
            end
        end
    end
    table.sort(candidates, function(a, b) return a.score < b.score end)
    for i = 1, math.min(#candidates, 6) do
        if visible(candidates[i].e) then return candidates[i].e end
    end
    return nil
end

local function toggleLock()
    if not SM.S.active then return end
    local current = SM.lockTarget()
    local found = findTarget()
    if current and (not found or found == current) then
        setLock(nil)
        SM.sound('glowingEyes_off', 0.6)
    elseif found then
        setLock(found)
        SM.sound('glowingEyes_on', 1.0)
    end
end

SM.on('key:lock', function(down)
    if down then toggleLock() end
end)

---------------------------------------------------------------------------
-- Aim
---------------------------------------------------------------------------
---Where the player is aiming; the lock target wins while it is in range.
---@return vector3 coords, integer|nil entity, boolean hit, vector3 normal
function SM.aim(range)
    local frame, now = GetFrameCount(), GetGameTimer()
    local c = aimCache
    if c.range == range and (c.frame == frame or now - c.at < Config.Budget.raycastMs) then
        return c.coords, c.entity, c.hit, c.normal
    end

    local cam, dir = SM.camera()
    local coords, entity, hit, normal

    local target = SM.lockTarget()
    if target then
        local point = centre(target)
        if #(point - cam) <= range then
            coords, entity, hit, normal = point, target, true, SM.norm(cam - point)
        end
    end
    if not coords then
        -- start level with the ped so nothing behind it can be picked
        local start = cam + dir * #(cam - SM.coords)
        hit, coords, normal, entity = SM.raycast(start, cam + dir * range, SM.ped)
    end

    aimCache = { range = range, frame = frame, at = now, coords = coords, entity = entity, hit = hit, normal = normal }
    return coords, entity, hit, normal
end

---------------------------------------------------------------------------
-- Module
---------------------------------------------------------------------------
function M.slow()
    if not lock then return end
    if not DoesEntityExist(lock) or #(GetEntityCoords(lock) - SM.coords) > LOCK_MAX_DIST then
        setLock(nil)
        return
    end
    local now = GetGameTimer()
    if visible(lock) then
        lockSeen = now
    elseif now - lockSeen > LOCK_LOST_MS then
        setLock(nil)
    end
end

function M.stop()
    lock = nil
    aimCache = {}
    cache = {}
    SM.S.lock = nil
end

SM.register('pools', M)
