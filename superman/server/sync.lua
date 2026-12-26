-- Cosmetic sync: validated visual state bags, and beams / fire / sounds relayed
-- only to players close enough to perceive them.
SM = SM or {}

---Common gate. Returns the sender's ped coords when the event may proceed.
local function gate(src, rateKey)
    local ok, flooding = SM.Guard.rate(src, rateKey)
    if not ok then
        if flooding then SM.Guard.violation(src, 'rate limit', rateKey) end
        return nil
    end
    local rec = SM.Server.get(src)
    if not rec or not rec.allowed or not rec.active then
        -- events already in flight when powers switch off are normal
        if not (rec and rec.lastActive and GetGameTimer() - rec.lastActive < 3000) then
            SM.Audit.denied(src, 'sync while powers are off', rateKey)
        end
        return nil
    end
    local ped = GetPlayerPed(src)
    if ped == 0 then return nil end
    return GetEntityCoords(ped)
end

local function relay(event, src, points, ...)
    local bucket = GetPlayerRoutingBucket(src)
    local range = Config.Limits.syncRange
    for _, id in ipairs(GetPlayers()) do
        local other = tonumber(id)
        if other ~= src and GetPlayerRoutingBucket(other) == bucket then
            local ped = GetPlayerPed(other)
            if ped ~= 0 then
                local pos = GetEntityCoords(ped)
                for i = 1, #points do
                    if #(pos - points[i]) <= range then
                        TriggerClientEvent(event, other, src, ...)
                        break
                    end
                end
            end
        end
    end
end

-- Returns the value to publish, or nil when invalid
local validators = {
    flight = function(v)
        if v == nil or v == false then return false end
        if type(v) == 'string' and SM.FlightModes[v] then return v end
    end,
    eyes = function(v)
        if v == nil then return false end
        if type(v) == 'boolean' then return v end
    end,
    heat = function(v)
        if v == nil then return false end
        if type(v) == 'boolean' then return v end
        if math.type(v) == 'integer' and v >= 0 and v <= #SM.HeatModes then
            if v == 0 then return false end
            return v
        end
    end,
}

RegisterNetEvent(SM.E.sync, function(key, value)
    local src = source
    if type(key) ~= 'string' or not validators[key] then
        return SM.Guard.violation(src, 'invalid state key', type(key))
    end
    if not gate(src, 'state') then return end
    local clean = validators[key](value)
    if clean == nil then return SM.Guard.violation(src, 'invalid state value', key) end
    SM.Server.setValue(src, key, clean)
end)

RegisterNetEvent(SM.E.beam, function(target, mode)
    local src = source
    local origin = gate(src, 'beam')
    if not origin then return end
    if not SM.isVec3(target) or math.type(mode) ~= 'integer' or mode < 1 or mode > #SM.HeatModes then
        return SM.Guard.violation(src, 'invalid beam')
    end
    if #(origin - target) > Config.Laser.range + 30.0 then return SM.Audit.denied(src, 'beam too long') end
    relay(SM.E.remoteBeam, src, { origin, target }, target, mode)
end)

RegisterNetEvent(SM.E.fire, function(point, normal)
    local src = source
    local origin = gate(src, 'fire')
    if not origin then return end
    if not SM.isVec3(point) or (normal ~= nil and (not SM.isVec3(normal) or #normal > 1.5)) then
        return SM.Guard.violation(src, 'invalid fire')
    end
    if #(origin - point) > Config.Laser.range + 30.0 then return SM.Audit.denied(src, 'fire too far') end
    relay(SM.E.remoteFire, src, { point }, point, normal)
end)

RegisterNetEvent(SM.E.sound, function(name, coords)
    local src = source
    local origin = gate(src, 'sound')
    if not origin then return end
    if type(name) ~= 'string' or #name > 48 or not name:match('^[%w_%-]+$')
        or (coords ~= nil and not SM.isVec3(coords)) then
        return SM.Guard.violation(src, 'invalid sound')
    end
    coords = coords or origin
    if #(origin - coords) > Config.Laser.range + 30.0 then return SM.Audit.denied(src, 'sound too far') end
    relay(SM.E.remoteSound, src, { coords }, name, coords)
end)
