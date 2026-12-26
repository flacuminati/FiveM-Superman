-- NPC gore with what GTA V offers: heads can burst, limbs cannot be detached,
-- so a limb cut is shown as heavy wounds. Players are never touched.
local M = {}
SM.gore = SM.gore or {}

local HEAD_WEAPON = joaat('WEAPON_HEAVYSNIPER')
local REMEMBER_MS = 30000

local done = {}     -- ped -> { head = time, limb = time }

local function allowed(ped)
    return Config.AllowGore == true
        and ped and ped ~= 0 and ped ~= SM.ped and DoesEntityExist(ped)
        and IsEntityAPed(ped) and not IsPedAPlayer(ped) and IsPedHuman(ped)
end

local function owns(ped)
    if not NetworkGetEntityIsNetworked(ped) or NetworkHasControlOfEntity(ped) then return true end
    if not coroutine.isyieldable() then return false end
    return SM.control(ped, 500) and DoesEntityExist(ped)
end

local function wound(ped, dir)
    ApplyPedDamagePack(ped, 'BigHitByVehicle', 0.0, 1.0)
    ApplyPedDamagePack(ped, 'SCR_Dumpster', 0.0, 1.0)
    ApplyPedBlood(ped, 0, 0.0, 0.0, 0.0, 'ShotgunLarge')
    local push = dir and SM.norm(dir) * 2.0 or vector3(0.0, 0.0, 0.0)
    SetPedToRagdoll(ped, 2000, 3000, 0, false, false, false)
    ApplyForceToEntity(ped, 1, push.x, push.y, push.z + 0.5, 0.0, 0.0, 0.0, 0,
        false, true, true, false, true)
end

---part is 'head' or 'limb'. Returns true when the ped shows (or already had) the cut.
function SM.gore.sever(ped, part, dir)
    if (part ~= 'head' and part ~= 'limb') or not allowed(ped) then return false end

    local now = GetGameTimer()
    local record = done[ped]
    if record and record[part] and now - record[part] < REMEMBER_MS then return true end
    if not owns(ped) then return false end
    record = record or {}
    done[ped] = record
    record[part] = now

    SM.AC.weaponDamage(ped, GetEntityHealth(ped))
    if part == 'head' then
        ApplyPedDamagePack(ped, 'BigHitByVehicle', 0.0, 1.0)
        ExplodePedHead(ped, HEAD_WEAPON)
    else
        wound(ped, dir)
    end
    SetEntityHealth(ped, 0)
    return true
end

function M.stop()
    done = {}
end

SM.register('gore', M)
