-- Client-side anti-cheat hooks. Put your anti-cheat's exemption exports in these
-- functions; core logic calls them and never talks to an anti-cheat directly.
-- A client-side exemption can be forged, so prefer the server hooks in
-- server/anticheat.lua when your anti-cheat offers server exports.
SM = SM or {}
SM.AC = {}

function SM.AC.godmode(on)
    -- exports['your_anticheat']:SetExempt('godmode', on)
end

function SM.AC.noclip(on)
    -- collision off / frozen movement while flying
end

function SM.AC.velocity(on)
    -- speeds far above what a ped can normally reach
end

function SM.AC.explosion(coords, explosionType)
    -- called right before a server-approved explosion
end

function SM.AC.weaponDamage(entity, amount)
    -- called right before script damage to an entity
end
