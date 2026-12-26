-- Animation debugger (/smdebug). Loads right after client/core.lua.
-- Off (the default): no thread, no wrapped natives. Only commands and event
-- handlers that return immediately. It starts only after the server approves.
SM = SM or {}

local EV_TOGGLE = 'superman:server:dbg:toggle'   -- c>s (on boolean)
local EV_LOG    = 'superman:server:dbg:log'      -- c>s (lines string[])
local EV_STATE  = 'superman:client:dbg:state'    -- s>c (on boolean, reason)

local RING_SIZE   = 30
local QUEUE_MAX   = 200
local BATCH_LINES = 40
local LINE_MAX    = 600
local FLUSH_MS    = 150
local SEND_GAP_MS = 100
local SLICE       = 6       -- curated clips probed per frame
local WATCH_MAX   = 64      -- clips learned from wrapped calls
local FREEZE_MS   = 500
local REPEAT_MS   = 1000
local SETTLE_MS   = 350

local on, pending, verbose = false, false, false
local session = 0
local ring, ringNext = {}, 1
local queue, dropped, flushAt, lastSend = {}, 0, nil, 0
local lastEventAt = 0
local originals, wrappers = {}, {}
local lastCall = {}         -- "dict/clip" -> arguments of the last TaskPlayAnim on self
local lastSelfKey = nil
local watch, watchCount = {}, 0     -- "dict/clip" -> { dict, clip }
local tracked = {}                  -- "dict/clip" -> scanner record while playing
local repeats = {}                  -- signature -> { at, count }

local COLOR = {
    ['ANIM START'] = '^2', ['ANIM ADV'] = '^2', ['ANIM STOP'] = '^3', ['ANIM ON'] = '^2', ['ANIM OFF'] = '^3',
    ['CLEAR'] = '^1', ['CLEAR NOW'] = '^1', ['SCENARIO'] = '^6', ['FROZEN'] = '^1', ['RESUMED'] = '^2',
    ['TASK'] = '^4', ['PED'] = '^6', ['SNAP'] = '^8', ['LASER'] = '^9', ['STATE'] = '^5',
    ['ENFORCER'] = '^6', ['USER'] = '^7', ['DEBUG'] = '^5', ['STATUS'] = '^7',
}

---------------------------------------------------------------------------
-- Formatting and relay
---------------------------------------------------------------------------
local function num(v)
    if type(v) == 'number' then
        if math.type(v) == 'integer' then return tostring(v) end
        return ('%.2f'):format(v)
    end
    if v == nil then return '-' end
    return tostring(v)
end

local function vec(v)
    return ('(%.1f,%.1f,%.1f)'):format(v.x, v.y, v.z)
end

local function animState()
    local anim = SM.anim
    if anim and anim.current then return anim.current() end
    return nil
end

local FLAG_NAMES = { 'active', 'flying', 'heat', 'dragging', 'charge', 'freelook', 'eyes' }

local function stateText()
    local S = SM.S or {}
    local flags = {}
    for i = 1, #FLAG_NAMES do
        if S[FLAG_NAMES[i]] then flags[#flags + 1] = FLAG_NAMES[i] end
    end
    return ('state=%s mode=%s S=%s'):format(animState() or '-', S.mode or '-',
        #flags > 0 and table.concat(flags, ',') or '-')
end

local function flush()
    flushAt = nil
    if #queue == 0 and dropped == 0 then return end
    local now = GetGameTimer()
    local lines = {}
    if dropped > 0 then
        lines[1] = ('(%d lines dropped on the client, queue full)'):format(dropped)
        dropped = 0
    end
    local take = math.min(#queue, BATCH_LINES - #lines)
    for i = 1, take do lines[#lines + 1] = queue[i] end
    local rest = {}
    for i = take + 1, #queue do rest[#rest + 1] = queue[i] end
    queue = rest
    lastSend = now
    TriggerServerEvent(EV_LOG, lines)
end

local function schedule(delay)
    local at = math.max(GetGameTimer() + delay, lastSend + SEND_GAP_MS)
    if flushAt and flushAt <= at then return end
    flushAt = at
    local mine = session
    SetTimeout(at - GetGameTimer(), function()
        if session ~= mine or flushAt ~= at then return end
        flush()
        if #queue > 0 then schedule(SEND_GAP_MS) end
    end)
end

local function enqueue(line)
    if #queue >= QUEUE_MAX then
        table.remove(queue, 1)
        dropped = dropped + 1
    end
    queue[#queue + 1] = line:sub(1, LINE_MAX)
    schedule(FLUSH_MS)
end

-- F8 plus the server relay, without touching the ring buffer
local function out(line, color)
    print((color or '^7') .. line .. '^7')
    enqueue(line)
end

-- info: dict, clip, blendIn, blendOut, duration, flag, rate, caller, note
local function log(tag, info)
    if not on then return end
    local now = GetGameTimer()
    local delta = lastEventAt > 0 and (now - lastEventAt) or 0
    lastEventAt = now
    local ped = PlayerPedId()
    local rot = GetEntityRotation(ped, 2)
    local head = ('[%dms | +%dms]'):format(now, delta)
    local body = ('dict=%s clip=%s blendIn=%s blendOut=%s dur=%s flag=%s rate=%s | %s | rot=%s | caller=%s%s'):format(
        info.dict or '-', info.clip or '-', num(info.blendIn), num(info.blendOut), num(info.duration),
        num(info.flag), num(info.rate), stateText(), vec(rot), info.caller or 'scanner',
        info.note and (' | ' .. info.note) or '')
    local plain = ('%s [%s] %s'):format(head, tag, body)

    ring[ringNext] = plain:sub(1, LINE_MAX)
    ringNext = ringNext % RING_SIZE + 1

    print(('^5%s %s[%s]^7 %s'):format(head, COLOR[tag] or '^7', tag, body))
    enqueue(plain)
end

---------------------------------------------------------------------------
-- Native wrappers (installed only while debug is on)
---------------------------------------------------------------------------
-- First Lua frame outside this file. Level 3 is whoever called the wrapper.
local function callerOf()
    for level = 3, 10 do
        local info = debug.getinfo(level, 'Sl')
        if not info then break end
        if info.currentline and info.currentline > 0 and not info.short_src:find('anim_debug', 1, true) then
            return (info.short_src:gsub('^@', '')) .. ':' .. info.currentline
        end
    end
    return '?'
end

local function who(ped)
    if ped == PlayerPedId() then return 'ped=self' end
    return 'ped=' .. tostring(ped)
end

local function learn(dict, clip)
    if type(dict) ~= 'string' or type(clip) ~= 'string' then return nil end
    local key = dict .. '/' .. clip
    if not watch[key] and watchCount < WATCH_MAX then
        watch[key] = { dict = dict, clip = clip }
        watchCount = watchCount + 1
    end
    return key
end

-- Identical calls within REPEAT_MS are counted instead of printed (unless verbose)
local function logCall(tag, info)
    if not verbose then
        local sig = table.concat({ tag, tostring(info.dict), tostring(info.clip), tostring(info.flag),
            tostring(info.caller), tostring(info.note) }, '|')
        local now = GetGameTimer()
        local r = repeats[sig]
        if r and now - r.at < REPEAT_MS then
            r.count = r.count + 1
            return
        end
        if r and r.count > 0 then info.note = ('%s repeats_suppressed=%d'):format(info.note or '', r.count) end
        repeats[sig] = { at = now, count = 0 }
    end
    log(tag, info)
end

local function record(ped, dict, clip, blendIn, blendOut, duration, flag, rate)
    local key = learn(dict, clip)
    if key and ped == PlayerPedId() then
        lastCall[key] = { dict = dict, clip = clip, blendIn = blendIn, blendOut = blendOut,
            duration = duration, flag = flag, rate = rate }
        lastSelfKey = key
    end
end

-- Each observer receives the call's caller followed by the native's arguments
local observers = {
    TaskPlayAnim = function(caller, ped, dict, clip, blendIn, blendOut, duration, flag, rate)
        record(ped, dict, clip, blendIn, blendOut, duration, flag, rate)
        logCall('ANIM START', { dict = dict, clip = clip, blendIn = blendIn, blendOut = blendOut,
            duration = duration, flag = flag, rate = rate, caller = caller, note = who(ped) })
    end,
    TaskPlayAnimAdvanced = function(caller, ped, dict, clip, px, py, pz, rx, ry, rz, blendIn, blendOut, duration, flag, start)
        record(ped, dict, clip, blendIn, blendOut, duration, flag, nil)
        logCall('ANIM ADV', { dict = dict, clip = clip, blendIn = blendIn, blendOut = blendOut,
            duration = duration, flag = flag, caller = caller,
            note = ('%s start=%s taskRot=(%s,%s,%s)'):format(who(ped), num(start), num(rx), num(ry), num(rz)) })
    end,
    StopAnimTask = function(caller, ped, dict, clip, blend)
        logCall('ANIM STOP', { dict = dict, clip = clip, blendOut = blend, caller = caller, note = who(ped) })
    end,
    ClearPedTasks = function(caller, ped)
        logCall('CLEAR', { caller = caller, note = who(ped) })
    end,
    ClearPedTasksImmediately = function(caller, ped)
        logCall('CLEAR NOW', { caller = caller, note = who(ped) })
    end,
    TaskStartScenarioInPlace = function(caller, ped, scenario, delay, enterClip)
        logCall('SCENARIO', { caller = caller, duration = delay,
            note = ('%s scenario=%s enter=%s'):format(who(ped), tostring(scenario), tostring(enterClip)) })
    end,
}

local function installWrappers()
    for name, observe in pairs(observers) do
        local original = _G[name]
        if original and original ~= wrappers[name] then
            originals[name] = original
            wrappers[name] = function(...)
                if on then
                    local caller = callerOf()
                    local ok, err = pcall(observe, caller, ...)
                    if not ok then print('[superman] debug ' .. name .. ': ' .. tostring(err)) end
                end
                return original(...)
            end
            _G[name] = wrappers[name]
        end
    end
end

local function restoreWrappers()
    for name, original in pairs(originals) do
        -- if something else wrapped on top of us, ours stays as a pass-through
        if _G[name] == wrappers[name] then
            _G[name] = original
            originals[name], wrappers[name] = nil, nil
        end
    end
end

---------------------------------------------------------------------------
-- Scanner
---------------------------------------------------------------------------
local CURATED = {}
do
    local function add(dict, ...)
        for i = 1, select('#', ...) do CURATED[#CURATED + 1] = { dict = dict, clip = (select(i, ...)) } end
    end
    add('move_m@generic', 'idle', 'walk', 'run', 'sprint')
    add('move_f@generic', 'idle', 'walk', 'run', 'sprint')
    add('move_fall', 'fall_low', 'fall_med', 'fall_high')
    add('skydive@base', 'free_idle', 'free_forward', 'free_back', 'free_left', 'free_right')
    add('skydive@freefall', 'free_forward', 'free_back', 'free_left', 'free_right')
    add('skydive@parachute@', 'chute_idle')
    add('swimming@base', 'idle')
    add('swimming@scuba', 'dive_idle', 'dive_run')
    add('anim@heists@heist_corona@single_team', 'single_team_loop_boss')
    add('amb@world_human_hang_out_street@male_c@base', 'base')
    add('amb@world_human_stand_impatient@male@no_sign@base', 'base')
    add('rcmjosh1', 'idle')
    add('combat@damage@writhe', 'writhe_loop')
    add('dead', 'dead_a')
    add('mini@strip_club@private_dance@part1', 'priv_dance_p1')
    add('special_ped@mountain_dancer@monologue_3@monologue_3a', 'mnt_dnc_buttwag')
    add('anim@amb@nightclub@dancers@crowddance_facedj@hi_intensity', 'hi_dance_facedj_09_v1_female^1')
    add('missfbi3_sniping', 'dance_m_default')
end

local TASKS = {
    { 1, 'ClimbLadder' }, { 2, 'ExitVehicle' }, { 3, 'CombatRoll' }, { 4, 'AimGunOnFoot' },
    { 56, 'SwapWeapon' }, { 128, 'Melee' }, { 134, 'ScriptedAnimation' }, { 135, 'SynchronizedScene' },
    { 160, 'EnterVehicle' }, { 298, 'ReloadGun' },
}

local PED_CHECKS = {
    { 'falling', function(p) return IsPedFalling(p) end },
    { 'parachuteFreeFall', function(p) return IsPedInParachuteFreeFall(p) end },
    { 'parachuteState', function(p) return GetPedParachuteState(p) end },
    { 'ragdoll', function(p) return IsPedRagdoll(p) end },
    { 'swimming', function(p) return IsPedSwimming(p) end },
    { 'scenario', function(p) return IsPedUsingAnyScenario(p) end },
    { 'attached', function(p) return IsEntityAttached(p) end },
}

local function activeTasks(ped)
    local list = {}
    for i = 1, #TASKS do
        if GetIsTaskActive(ped, TASKS[i][1]) then list[#list + 1] = ('%s(%d)'):format(TASKS[i][2], TASKS[i][1]) end
    end
    return #list > 0 and table.concat(list, ',') or 'none'
end

local function angle(a, b)
    return math.deg(math.acos(math.max(-1.0, math.min(1.0, a.x * b.x + a.y * b.y + a.z * b.z))))
end

local function turn(to, from) return (to - from + 180.0) % 360.0 - 180.0 end

local function rotDelta(a, b)
    return ('dRot=(%.0f,%.0f,%.0f)'):format(turn(a.x, b.x), turn(a.y, b.y), turn(a.z, b.z))
end

local function probeKeys()
    local set = {}
    if SM.anim and SM.anim.probeList then
        local list = SM.anim.probeList()
        for i = 1, #(list or {}) do
            local e = list[i]
            if e.dict and e.clip then set[e.dict .. '/' .. e.clip] = e end
        end
    end
    return set
end

local function probe(ped, key, e, now)
    local t = tracked[key]
    if not IsEntityPlayingAnim(ped, e.dict, e.clip, 3) then
        if t then
            tracked[key] = nil
            log('ANIM OFF', { dict = e.dict, clip = e.clip, note = ('lastPhase=%.3f playedMs=%d'):format(t.phase, now - t.since) })
        end
        return
    end
    local phase = GetEntityAnimCurrentTime(ped, e.dict, e.clip)
    local call = lastCall[key]
    if not t then
        tracked[key] = { dict = e.dict, clip = e.clip, phase = phase, since = now, moved = now, frozen = false }
        log('ANIM ON', { dict = e.dict, clip = e.clip, flag = call and call.flag, rate = call and call.rate,
            note = ('phase=%.3f'):format(phase) })
        return
    end
    local atEnd = phase <= 0.001 or phase >= 0.999
    if math.abs(phase - t.phase) > 0.0005 or not atEnd then
        t.moved = now
        if t.frozen then
            t.frozen = false
            log('RESUMED', { dict = e.dict, clip = e.clip, note = ('phase=%.3f'):format(phase) })
        end
    elseif not t.frozen and now - t.moved >= FREEZE_MS then
        t.frozen = true
        log('FROZEN', { dict = e.dict, clip = e.clip, flag = call and call.flag,
            note = ('phase=%.3f unchangedMs=%d'):format(phase, now - t.moved) })
    end
    t.phase = phase
end

local function scan(mine)
    local prev = {}
    local configured, configuredAt = {}, 0
    local cursor, statusAt, errorShown = 0, 0, false

    local function frame()
        local now, ped = GetGameTimer(), PlayerPedId()
        if ped ~= prev.ped then
            tracked = {}
            prev = { ped = ped, checks = {}, tasks = {} }
            log('PED', { note = 'ped=' .. ped })
        end

        -- superman state changes are sent without waiting for the batch timer
        local S = SM.S or {}
        local signature = ('%s|%s|%s|%s|%s'):format(tostring(animState()), tostring(S.mode), tostring(S.flying),
            tostring(S.heat), tostring(S.active))
        local changed = prev.signature ~= nil and signature ~= prev.signature
        if changed then log('STATE', { note = 'was=' .. prev.signature }) end
        prev.signature = signature

        if now - configuredAt >= 1000 then
            configured, configuredAt = probeKeys(), now
        end
        for key, e in pairs(configured) do probe(ped, key, e, now) end
        for key, e in pairs(watch) do
            if not configured[key] then probe(ped, key, e, now) end
        end
        for key, t in pairs(tracked) do
            if not configured[key] and not watch[key] then probe(ped, key, t, now) end
        end
        for _ = 1, SLICE do
            cursor = cursor % #CURATED + 1
            local e = CURATED[cursor]
            local key = e.dict .. '/' .. e.clip
            if not configured[key] and not watch[key] and not tracked[key] then probe(ped, key, e, now) end
        end

        for i = 1, #PED_CHECKS do
            local name = PED_CHECKS[i][1]
            local value = PED_CHECKS[i][2](ped)
            local was = prev.checks[name]
            if was ~= nil and was ~= value then
                log('PED', { note = ('%s %s -> %s'):format(name, tostring(was), tostring(value)) })
            end
            prev.checks[name] = value
        end
        for i = 1, #TASKS do
            local id = TASKS[i][1]
            local value = GetIsTaskActive(ped, id) and true or false
            local was = prev.tasks[id]
            if was ~= nil and was ~= value then
                log('TASK', { note = ('%s(%d) %s'):format(TASKS[i][2], id, value and 'started' or 'ended') })
            end
            prev.tasks[id] = value
        end

        local forward, _, up = GetEntityMatrix(ped)
        forward, up = SM.norm(forward), SM.norm(up)
        local rot, heading, cam = GetEntityRotation(ped, 2), GetEntityHeading(ped), GetGameplayCamRot(2)
        if prev.rot then
            -- compare axes, not Euler angles, which flip harmlessly near +/-90 pitch
            local body = math.max(angle(forward, prev.forward), angle(up, prev.up))
            if body > 90.0 then
                log('SNAP', { note = ('entity turned %.0f deg %s from=%s heading %.1f->%.1f'):format(
                    body, rotDelta(rot, prev.rot), vec(prev.rot), prev.heading, heading) })
            elseif math.abs(turn(heading, prev.heading)) > 90.0 and math.abs(forward.z) < 0.9 then
                log('SNAP', { note = ('heading %.1f->%.1f (%.0f deg)'):format(prev.heading, heading, turn(heading, prev.heading)) })
            end
            local camTurn = angle(SM.rotToDir(cam), SM.rotToDir(prev.cam))
            if camTurn > 90.0 then
                log('SNAP', { note = ('camera turned %.0f deg cam=%s -> %s'):format(camTurn, vec(prev.cam), vec(cam)) })
            end
        end

        local laser = S.heat == true
        if prev.laser ~= nil and laser ~= prev.laser then
            local before = prev.rot or rot
            local aim = angle(forward, SM.rotToDir(cam))
            local note = ('%s frameTurn=%.0f %s bodyVsCamera=%.0f'):format(laser and 'ON' or 'OFF',
                angle(forward, prev.forward or forward), rotDelta(rot, before), aim)
            if laser then
                prev.laserStart = { forward = forward, up = up, rot = rot, at = now }
            elseif prev.laserStart then
                note = note .. (' sinceOn=%.0f %s'):format(angle(forward, prev.laserStart.forward),
                    rotDelta(rot, prev.laserStart.rot))
                prev.laserStart = nil
            end
            log('LASER', { note = note })
        end
        prev.laser = laser
        local start = prev.laserStart
        if start and not start.settled and now - start.at >= SETTLE_MS then
            start.settled = true
            local body = math.max(angle(forward, start.forward), angle(up, start.up))
            log('LASER', { note = ('after %dms turned=%.0f %s bodyVsCamera=%.0f%s'):format(now - start.at, body,
                rotDelta(rot, start.rot), angle(forward, SM.rotToDir(cam)), body > 90.0 and ' >90 SNAP' or '') })
        end

        prev.forward, prev.up, prev.rot, prev.heading, prev.cam = forward, up, rot, heading, cam

        if verbose and now - statusAt >= 500 then
            statusAt = now
            local playing = {}
            for _, t in pairs(tracked) do playing[#playing + 1] = ('%s/%s@%.2f'):format(t.dict, t.clip, t.phase) end
            log('STATUS', { note = ('heading=%.1f cam=%s tasks=%s playing=%s'):format(heading, vec(cam),
                activeTasks(ped), #playing > 0 and table.concat(playing, ' ') or 'none') })
        end

        if changed then schedule(0) end
    end

    CreateThread(function()
        while on and session == mine do
            local ok, err = pcall(frame)
            if not ok and not errorShown then
                errorShown = true
                print('[superman] debug scanner: ' .. tostring(err))
            end
            Wait(0)
        end
    end)
end

---------------------------------------------------------------------------
-- Start / stop
---------------------------------------------------------------------------
local function reset()
    ring, ringNext = {}, 1
    queue, dropped, flushAt, lastSend = {}, 0, nil, 0
    lastEventAt, lastSelfKey = 0, nil
    lastCall, watch, watchCount, tracked, repeats = {}, {}, 0, {}, {}
end

local function start()
    if on then return end
    reset()
    session = session + 1
    on = true
    installWrappers()
    log('DEBUG', { note = 'on. /smgood (F6) bookmark, /smbad (F10) dump, /smverbose' })
    scan(session)
end

local function stop(reason)
    pending = false
    if not on then return end
    log('DEBUG', { note = 'off (' .. tostring(reason) .. ')' })
    local tail = queue
    on = false
    session = session + 1
    restoreWrappers()
    local lines = {}
    for i = math.max(1, #tail - BATCH_LINES + 1), #tail do lines[#lines + 1] = tail[i] end
    if #lines > 0 then TriggerServerEvent(EV_LOG, lines) end
    reset()
end

RegisterNetEvent(EV_STATE, function(state, reason)
    if state then
        if pending then
            pending = false
            start()
        end
        return
    end
    if pending then SM.notify('Animation debug is not allowed for you.', 'error') end
    stop(reason or 'server')
end)

RegisterCommand('smdebug', function()
    if on then
        stop('command')
        TriggerServerEvent(EV_TOGGLE, false)
    elseif pending then
        pending = false
        TriggerServerEvent(EV_TOGGLE, false)
    else
        pending = true
        TriggerServerEvent(EV_TOGGLE, true)
    end
end, false)

RegisterCommand('smverbose', function()
    if not on then return print('^3[superman] turn /smdebug on first^7') end
    verbose = not verbose
    log('DEBUG', { note = 'verbose=' .. tostring(verbose) })
end, false)

---------------------------------------------------------------------------
-- Snapshots
---------------------------------------------------------------------------
-- The clip to bookmark: what the enforcer wants if it plays, else the last one
-- started on us, else anything the scanner sees.
local function currentClip(ped)
    local want = SM.anim and SM.anim.expected and SM.anim.expected() or nil
    local function live(dict, clip) return dict and clip and IsEntityPlayingAnim(ped, dict, clip, 3) end
    if want and live(want.dict, want.clip) then return want.dict, want.clip, want end
    local call = lastSelfKey and lastCall[lastSelfKey]
    if call and live(call.dict, call.clip) then return call.dict, call.clip, want end
    for _, t in pairs(tracked) do
        if live(t.dict, t.clip) then return t.dict, t.clip, want end
    end
    return nil, nil, want
end

local function good()
    if not on then return end
    local ped = PlayerPedId()
    local dict, clip, want = currentClip(ped)
    local state = animState() or (want and want.state) or 'hover'
    out('====== [GOOD ANIM BOOKMARK] ======', '^2')
    out(('[%dms] %s | rot=%s heading=%.1f'):format(GetGameTimer(), stateText(), vec(GetEntityRotation(ped, 2)),
        GetEntityHeading(ped)))
    out('active tasks: ' .. activeTasks(ped))
    if not dict then
        out(('no known clip is playing (expected %s / %s)'):format(want and want.dict or '-', want and want.clip or '-'), '^3')
    else
        local key = dict .. '/' .. clip
        local call = lastCall[key] or {}
        local same = want and want.dict == dict and want.clip == clip
        local flag = math.floor(call.flag or (same and want.flag) or 1)
        local rate = (same and want.rate) or call.rate
        if not rate or rate <= 0.0 then rate = 1.0 end
        out(('dict=%s anim=%s flag=%d phase=%.3f'):format(dict, clip, flag, GetEntityAnimCurrentTime(ped, dict, clip)))
        local pitch, roll, yaw = 0.0, 0.0, 0.0
        if SM.anim and SM.anim.offsets then pitch, roll, yaw = SM.anim.offsets() end
        local prone = SM.anim and SM.anim.prone and SM.anim.prone() or false
        out(("%s = { dict = '%s', anim = '%s', flag = %d, rate = %.2f, blendIn = %.1f, blendOut = %.1f, "
            .. "pitchOffset = %.1f, rollOffset = %.1f, yawOffset = %.1f, upperBodyOnly = %s, prone = %s, loop = %s, fallbacks = {} },")
            :format(state, dict, clip, flag, rate, call.blendIn or 4.0, call.blendOut or -4.0,
                pitch or 0.0, roll or 0.0, yaw or 0.0, tostring(flag & 16 ~= 0), tostring(prone == true),
                tostring(flag & 1 ~= 0)), '^5')
    end
    local others = {}
    for _, t in pairs(tracked) do
        if t.dict ~= dict or t.clip ~= clip then others[#others + 1] = t.dict .. '/' .. t.clip end
    end
    if #others > 0 then out('also playing: ' .. table.concat(others, ' ')) end
    out('====== [END BOOKMARK] ======', '^2')
    schedule(0)
end

local function bad()
    if not on then return end
    local ped = PlayerPedId()
    out('====== [GLITCH / DROP DUMP] ======', '^1')
    out(('[%dms] %s | rot=%s heading=%.1f | tasks=%s'):format(GetGameTimer(), stateText(),
        vec(GetEntityRotation(ped, 2)), GetEntityHeading(ped), activeTasks(ped)))
    for i = 0, RING_SIZE - 1 do
        local line = ring[(ringNext - 1 + i) % RING_SIZE + 1]
        if line then out(line) end
    end
    out('====== [END DUMP] ======', '^1')
    schedule(0)
end

RegisterCommand('smgood', good, false)
RegisterCommand('smbad', bad, false)
RegisterKeyMapping('smgood', 'Superman debug: bookmark good animation', 'keyboard', 'F6')
RegisterKeyMapping('smbad', 'Superman debug: dump glitch / drop', 'keyboard', 'F10')

---------------------------------------------------------------------------
-- Hooks
---------------------------------------------------------------------------
local function external(message, data)
    if not on then return false end
    local note = tostring(message):sub(1, 200)
    if type(data) == 'table' then
        local parts = {}
        for k, v in pairs(data) do
            parts[#parts + 1] = tostring(k) .. '=' .. num(v)
            if #parts >= 12 then break end
        end
        note = note .. ' ' .. table.concat(parts, ' ')
    elseif data ~= nil then
        note = note .. ' ' .. tostring(data):sub(1, 200)
    end
    local resource = GetInvokingResource and GetInvokingResource() or nil
    log('USER', { caller = resource or callerOf(), note = note })
    return true
end
SM.debugLog = external
exports('smdebugLog', external)

SM.on('anim:event', function(kind, detail)
    if not on then return end
    detail = type(detail) == 'table' and detail or {}
    local parts = {}
    for k, v in pairs(detail) do
        if k ~= 'dict' and k ~= 'clip' and k ~= 'flag' and k ~= 'rate' then
            parts[#parts + 1] = tostring(k) .. '=' .. num(v)
        end
    end
    logCall('ENFORCER', { dict = detail.dict, clip = detail.clip or detail.anim, flag = detail.flag, rate = detail.rate,
        caller = 'enforcer', note = ('%s %s'):format(tostring(kind), table.concat(parts, ' ')) })
end)

RegisterNetEvent(SM.E.revoked, function()
    if not on and not pending then return end
    stop('revoked')
    TriggerServerEvent(EV_TOGGLE, false)
end)

AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    on, pending = false, false
    session = session + 1
    restoreWrappers()
end)
