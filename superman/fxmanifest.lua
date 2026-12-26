fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'superman'
author 'flacuminati (FiveM port). Original SuperGTA mod by DannyMZ'
description 'Superman powers for ESX Legacy, server-authoritative'
version '1.0.0'
repository 'https://github.com/flacuminati/FiveM-Superman'

dependencies {
    '/onesync',
    'es_extended',
    'ox_lib',
}

shared_scripts {
    '@ox_lib/init.lua',
    'config.lua',
    'shared/util.lua',
    'shared/anticheat.lua',
}

server_scripts {
    'server/audit.lua',
    'server/anticheat.lua',
    'server/permissions.lua',
    'server/main.lua',
    'server/anim_debug.lua',
    'server/actions.lua',
    'server/sync.lua',
}

client_scripts {
    'client/core.lua',
    'client/anim_debug.lua',
    'client/net.lua',
    'client/sound.lua',
    'client/vfx.lua',
    'client/pools.lua',
    'client/anim_enforcer.lua',
    'client/flight.lua',
    'client/heat.lua',
    'client/trail.lua',
    'client/gore.lua',
    'client/combat.lua',
    'client/carry.lua',
    'client/hijack.lua',
    'client/abilities.lua',
    'client/remote.lua',
    'client/hud.lua',
    'client/menu.lua',
}

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/style.css',
    'html/app.js',
    'html/sounds/*.wav',
    'html/img/*.png',
}
