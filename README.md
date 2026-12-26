# FiveM Superman (ESX Legacy)

**Superman powers for your FiveM server.** Fly, burn things with heat vision, throw cars and hit like a train, with the server in charge of who can do what.
**PREVIEW** : https://youtu.be/-0Aeicc12ng
FiveM port by **[flacuminati](https://github.com/flacuminati)**. Original single-player mod, **SuperGTA**, by **DannyMZ**.

> Work in progress: flight animations are still being tuned. Try it on a test server first.

## Features

- **Flight:** hover, cruise, boost and hyper speed, charged sky launches, hard landings
- **Heat vision:** five beam types and glowing eyes
- **Strength:** super punches, grabbing and throwing people and vehicles
- **HUD and menu:** speeds, crosshair, units and volume, saved per player
- **Permissions:** ESX groups, ACE, identifiers or Discord roles, checked on the server
- **Safe by default:** effects on other players, explosions and gore are all off until you turn them on
- **Animation debugger:** find and tune poses in game

## Credits

| Who | What |
| --- | --- |
| **flacuminati** | Creator of the FiveM version |
| **DannyMZ** | Original SuperGTA mod. The behaviour is ported from it, and the sounds (`html/sounds`) and images (`html/img`) are DannyMZ's files |

DannyMZ's work remains theirs. This repository has no open-source license; ask before reusing it. If you are DannyMZ and want anything changed or removed, open an issue.

This is an unofficial fan project, not affiliated with or endorsed by DC, Warner Bros., Rockstar Games or Cfx.re.

## Requirements

- FiveM server with OneSync enabled
- [ox_lib](https://github.com/overextended/ox_lib)
- [es_extended](https://github.com/esx-framework/esx_core) (ESX Legacy)

## Install

1. Copy the `superman` folder into your server's `resources` folder. Keep the folder name.
2. Add to `server.cfg`, in this order:

```cfg
ensure ox_lib
ensure es_extended
ensure superman
```

3. Edit `config.lua` to choose who gets powers and which multiplayer features are on. `config.lua` is sent to clients, so never put a token or webhook in it.

## server.cfg convars

Use `set` (not `setr`), so clients never receive the values. All three are optional.

```cfg
set superman_discord_token "your-bot-token"
set superman_discord_guild "your-guild-id"
set superman_webhook "https://discord.com/api/webhooks/..."
```

The token and guild are needed only for the Discord `bot` adapter. The bot must be a member of your server.

## Who can use it

A player is allowed when any one of these matches. Otherwise access is denied.

| Method | Setting in `Config.Permissions` |
| --- | --- |
| ESX group | `esxGroups` (default `admin`, `superadmin`, `owner`) |
| ACE | `ace` (default `superman.use`) |
| Identifier | `identifiers`, for example `'license:abc...'` or `'discord:1234...'` |
| Discord role | `discord.enabled`, `discord.adapter` (`bot`, `badger`, `discordaceperms`), `discord.roleIds` |

ACE examples:

```cfg
add_ace group.admin superman.use allow
add_ace group.hero superman.use allow
add_principal identifier.license:YOUR_LICENSE_HERE group.hero

# only for the discordaceperms adapter: the ACE DiscordAcePerms grants to the role
add_ace group.hero superman.discord allow
```

Permission is re-checked every `Config.Permissions.recheckSeconds` and when the ESX group changes.

## Keys

Players can rebind all of these in Settings > Key Bindings > FiveM. Defaults from `Config.Keys` apply the first time a player sees the binding.

| Key | Action |
| --- | --- |
| H | Powers on / off |
| F7 or `/superman` | Menu |
| Space (twice) | Take off; hold to charge a launch |
| Space / Left Ctrl | Fly up / down |
| Left Shift | Fast; tap again for faster |
| Left mouse | Punch / throw |
| Right mouse | Grab / let go |
| Middle mouse | Lock on / let go |
| 1 (hold) | Heat vision |
| 2 | Glowing eyes |
| 3 | Next laser type |
| 5 | Vehicle action (driver out / get in) |
| Z | Free look |

The menu holds laser type, vehicle action, health and abilities, flight speeds (limited by `config.lua`), crosshair, HUD, units and volume. Settings are saved on each player's PC.

## Safety toggles

All of these are in `config.lua`. The defaults keep other players and the world safe.

| Setting | Default | Meaning |
| --- | --- | --- |
| `AllowGrabPlayers` | `false` | Carry and throw players, and grab, launch or hijack vehicles with players in them |
| `AllowLaserPlayers` | `false` | Heat vision damages players |
| `AllowPunchPlayers` | `false` | Punches affect players |
| `AllowExplosions` | `false` | Explosions from throws, landings and lasers |
| `ExplosionsAdminOnly` | `true` | When explosions are on, only `AdminGroups` may cause them |
| `AllowGore` | `false` | Dismemberment of NPCs. Players are never dismembered |

`Config.Limits` sets maximum distances, rate limits, the sync range and what happens after repeated invalid requests (`dropOnViolations`, default `false`).

### Recommended server hardening

```cfg
set sv_stateBagStrictMode true
set sv_filterRequestControl 4
```

`sv_stateBagStrictMode` stops clients writing replicated state bags. The resource also restores its own keys if strict mode is off. `sv_filterRequestControl` limits clients taking control of entities; test it with your other resources, because it also affects carrying and hijacking.

## Anti-cheat hooks

Flight, god mode, high speeds and explosions will look like cheating to most anti-cheats. Add your anti-cheat's exemption exports to these functions.

**Server (preferred, a client cannot forge them), `server/anticheat.lua`:**

- `SM.SAC.setExempt(src, on)`: powers turned on or off
- `SM.SAC.explosion(src, coords, scale)`: an explosion was approved
- `SM.SAC.playerDamage(attacker, victim, amount)`: approved damage to a player

**Client, `shared/anticheat.lua`:**

- `SM.AC.godmode(on)`
- `SM.AC.noclip(on)`
- `SM.AC.velocity(on)`
- `SM.AC.explosion(coords, explosionType)`
- `SM.AC.weaponDamage(entity, amount)`

Players who are carried or thrown by someone else also move in unusual ways, so `SM.AC.noclip` and `SM.AC.velocity` are called on the victim's client too.

The resource cancels unapproved explosions and blocked direct damage to players sent by players whose powers are on. Events from players without powers are left to your anti-cheat.

## Animation debugger

For players who have powers and are in `Config.AdminGroups` or have the ACE
`superman.debug` (`add_ace group.admin superman.debug allow`).

| Command | Key | What it does |
|---|---|---|
| `/smdebug` | | Turns logging on or off (F8 and server console) |
| `/smverbose` | | Logs more detail |
| `/smgood` | F6 | Bookmarks the current pose and prints a config line |
| `/smbad` | F10 | Dumps the last 30 events after a glitch |

F6 and F10 only work while debug is on. F7 is the Superman menu.

`/smpose` works without debug: it steps through the flying poses in `Config.FlightPoses`.

## Status

Flight has had some in-game testing and is still being tuned. Carrying, hijacking and anything involving another player have not been confirmed; test them with at least two players before using this on a live server.
