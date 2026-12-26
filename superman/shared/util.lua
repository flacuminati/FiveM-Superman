SM = SM or {}

function SM.clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

function SM.lerp(a, b, t) return a + (b - a) * t end

function SM.norm(v)
    local l = #v
    if l < 1e-6 then return vector3(0.0, 0.0, 0.0) end
    return v / l
end

function SM.dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

function SM.cross(a, b)
    return vector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
end

-- Direction of a GTA rotation given in degrees (x = pitch, z = yaw)
function SM.rotToDir(rot)
    local p, y = math.rad(rot.x), math.rad(rot.z)
    local cp = math.abs(math.cos(p))
    return vector3(-math.sin(y) * cp, math.cos(y) * cp, math.sin(p))
end

function SM.isFiniteNumber(n)
    return type(n) == 'number' and n == n and n > -math.huge and n < math.huge
end

function SM.isVec3(v)
    return type(v) == 'vector3' and SM.isFiniteNumber(v.x) and SM.isFiniteNumber(v.y) and SM.isFiniteNumber(v.z)
        and math.abs(v.x) < 20000.0 and math.abs(v.y) < 20000.0 and math.abs(v.z) < 5000.0
end

SM.FlightModes = { ground = true, hover = true, fly = true, fast = true, hyper = true }
SM.HeatModes = { 'Burn', 'Slice', 'Blast', 'Auto-aim heads', 'Burn + slice' }

-- Network event names (one place, both sides)
SM.E = {
    toggle      = 'superman:server:toggle',       -- c>s ()
    sync        = 'superman:server:state',        -- c>s (key, value) key: 'flight' | 'eyes' | 'heat'
    beam        = 'superman:server:beam',         -- c>s (target vector3, heatMode int)
    fire        = 'superman:server:fire',         -- c>s (point vector3, normal vector3|nil)
    sound       = 'superman:server:sound',        -- c>s (name string, coords vector3)
    action      = 'superman:action',              -- lib.callback c>s (name, data) -> boolean
    remoteBeam  = 'superman:client:beam',         -- s>c (src, target, heatMode)
    remoteFire  = 'superman:client:fire',         -- s>c (src, point, normal)
    remoteSound = 'superman:client:sound',        -- s>c (src, name, coords)
    affected    = 'superman:client:affected',     -- s>c (src, kind, data) to a targeted player
    notify      = 'superman:client:notify',       -- s>c (message, type)
    revoked     = 'superman:client:revoked',      -- s>c ()
}
