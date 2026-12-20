-- asl-gain.lua 1.0.0 (release/scripts, 2026-12-19): one static gain per file so its true peak lands at -1 dBTP. For stock mpv.
--
-- Copyright (C) 2026 the asl-scripts authors
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 2 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY; see the GNU General Public License for details.
--
-- What it does: measures the true peak of the whole audio track (the ebur128 filter, 4x oversampled, decode only, in a
-- second mpv process running without video or sound, in the background) on the channel layout mpv will actually output
-- (mpv's own decoder and downmix, so it is the peak of what the stock player plays: ffmpeg's command line decodes some
-- AC-3 / E-AC-3 tracks 0.3 to 1.2 dB differently), then sets mpv's volume-gain to
--     gain = target - true peak          (default target -1 dBTP)
-- Down as far as needed; up at most max_raise_db (default 12) and only after the WHOLE track was measured; a track whose
-- peak is below -40 dBTP is never raised. One linked gain for all channels (never per channel). No compression, no limiter,
-- no loudness target, no EQ: the track's dynamics are untouched, only its level moves.
-- First-watch guard: until the measurement is back, a stereo track plays at guard_stereo (default 0 dB, unchanged) and a
-- multichannel track at guard_multi (default -8.5 dB), so an unmeasured loud film never starts hot; the guard only lowers.
-- The result is stored per file (hash of 64 KB at the start, middle and end: survives a rename or a move) and per output
-- layout, so the next play of the file starts at its final gain.
--
-- Needs: nothing but mpv (the same mpv.exe is started a second time for the measurement: next to the config folder for a
-- portable install, else on PATH or in a usual install folder, or the option mpv=). Without it, on a stream, on an unreadable file, on a file without audio
-- or on any error the script changes nothing: mpv plays as it would without the script (one log line, no dialog).
-- Writes only its store file (default ~~state/asl-gain.json) and mpv's volume-gain property. It does not touch volume,
-- the audio device or any system setting. Your own volume-gain setting is replaced for files it handles (reset to 0 after).
-- Options (script-opts/asl-gain.conf or --script-opts=asl-gain-<key>=<value>): enabled=yes, target=-1.0, raise=yes,
-- max_raise_db=12, guard_stereo=0, guard_multi=-8.5, mpv=, store=~~state/asl-gain.json, measure_timeout=1800,
-- store_max=3000.

local mp = require "mp"
local utils = require "mp.utils"
local options = require "mp.options"

local opts = { enabled = true, target = -1.0, raise = true, max_raise_db = 12.0, guard_stereo = 0.0, guard_multi = -8.5,
    mpv = "", store = "~~state/asl-gain.json", measure_timeout = 1800, store_max = 3000, parent_pid = 0 }
options.read_options(opts, "asl-gain")

-- child mode: this same file runs inside the measuring mpv and only watches its parent, so a killed or crashed player never
-- leaves the measurement running: the child quits within about 2 s of its parent's end.
local function alive(pid)
    local win = package.config:sub(1, 1) == "\\"
    local r = mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = win and { "tasklist", "/FI", "PID eq " .. pid, "/NH", "/FO", "CSV" } or { "kill", "-0", tostring(pid) } })
    if not r or r.error_string ~= "" then return true end   -- cannot tell: keep going (the time bound still ends it)
    if win then return (r.stdout or ""):find('"' .. pid .. '"', 1, true) ~= nil end
    return r.status == 0
end
if (tonumber(opts.parent_pid) or 0) > 0 then
    opts.enabled = false
    local ppid = math.floor(tonumber(opts.parent_pid))
    mp.add_periodic_timer(2, function() if not alive(ppid) then mp.command("quit") end end)
end

local TAG = "asl-gain: "
local function log(s) mp.msg.info(TAG .. s) end
local function warn(s) mp.msg.warn(TAG .. s) end

-- ---- the level rule: down as far as needed, up at most max_raise (nothing above it, nothing for a peak below -40)
local function rule_gain(tp)
    local need = opts.target - tp
    if need <= 0 then return need end
    if not opts.raise or tp < -40 then return 0 end
    local cap = math.min(math.max(tonumber(opts.max_raise_db) or 0, 0), 20)
    return math.min(need, cap)
end

-- ---- content key: size and a hash of 64 KB at the start, middle and end
local function hash(s, mul, seed)
    local h = seed
    for i = 1, #s do h = (h * mul + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end
local function content_key(path)
    local i = utils.file_info(path)
    if not (i and i.is_file) then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local parts, size = {}, i.size
    for _, off in ipairs({ 0, math.max(0, math.floor(size / 2) - 32768), math.max(0, size - 65536) }) do
        f:seek("set", off); parts[#parts + 1] = f:read(65536) or ""
    end
    f:close()
    local b = table.concat(parts)
    return string.format("c%x_", size) .. hash(b, 33, 5381) .. hash(b, 131, 7)
end

local mpvexe
local function find_mpv()
    if mpvexe ~= nil then return mpvexe end
    mpvexe = ""
    local function ok(f) local i = utils.file_info(f); return i and i.is_file end
    local want = tostring(opts.mpv or "")
    if want ~= "" then
        want = mp.command_native({ "expand-path", want })
        if ok(want) then mpvexe = want end
        return mpvexe
    end
    local cfg = mp.command_native({ "expand-path", "~~/" }):gsub("[/\\]+$", "")
    for _, f in ipairs({ cfg .. "/../mpv.exe", cfg .. "/../mpv" }) do   -- a portable install: mpv next to portable_config
        if ok(f) then mpvexe = f; return mpvexe end
    end
    local dirs = {}
    for dir in (os.getenv("PATH") or ""):gmatch("[^;:]+") do dirs[#dirs + 1] = dir:gsub('"', ""):gsub("[/\\]+$", "") end
    for _, v in ipairs({ { "ProgramFiles", "/mpv" }, { "LOCALAPPDATA", "/Programs/mpv" }, { "USERPROFILE", "/scoop/apps/mpv/current" } }) do
        local base = os.getenv(v[1])
        if base and base ~= "" then dirs[#dirs + 1] = base .. v[2] end
    end
    for _, dir in ipairs(dirs) do
        for _, name in ipairs({ "mpv.exe", "mpv" }) do
            if ok(dir .. "/" .. name) then mpvexe = dir .. "/" .. name; return mpvexe end
        end
    end
    return mpvexe
end

-- ---- the store: { last_out = "stereo", files = { [key] = { [layout] = { tp, t } } } }
local store_path
local function store_file()
    if not store_path then store_path = mp.command_native({ "expand-path", opts.store }) end
    return store_path
end
local function store_read()
    local f = io.open(store_file(), "rb")
    if not f then return { files = {} } end
    local s = f:read("*a"); f:close()
    local t = utils.parse_json(s or "")
    if type(t) ~= "table" or type(t.files) ~= "table" then return { files = {} } end
    return t
end
local function mkdir_for(file)
    local dir = file:match("^(.*)[/\\][^/\\]+$")
    if not dir or utils.file_info(dir) then return end
    local win = package.config:sub(1, 1) == "\\"
    mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = win and { "cmd", "/c", "mkdir", (dir:gsub("/", "\\")) } or { "mkdir", "-p", dir } })
end
local function store_put(key, layout, tp)
    local all = store_read()
    all.last_out = layout
    all.files[key] = all.files[key] or {}
    all.files[key][layout] = { tp = tp, t = os.time() }
    local n = 0
    for _ in pairs(all.files) do n = n + 1 end
    local cap = math.max(10, tonumber(opts.store_max) or 3000)
    while n > cap do   -- evict the file whose newest result is oldest
        local ok, ot
        for k, v in pairs(all.files) do
            if k ~= key then
                local nt = 0
                for _, e in pairs(v) do if type(e) == "table" and (e.t or 0) > nt then nt = e.t end end
                if not ot or nt < ot then ok, ot = k, nt end
            end
        end
        if not ok then break end
        all.files[ok] = nil; n = n - 1
    end
    local file = store_file()
    mkdir_for(file)
    local tmp = file .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then warn("cannot write the store " .. file .. " (the gain is applied, not remembered)"); return end
    f:write(utils.format_json(all)); f:close()
    os.remove(file)
    if not os.rename(tmp, file) then warn("cannot replace the store " .. file) end
end

-- ---- applying a gain (a short ramp once the audio plays, else at once)
local cur_gain = 0           -- what we last set
local touched = false        -- we have set volume-gain since the last reset
local ramp
local function set_gain(db, ramped)
    if ramp then ramp:kill(); ramp = nil end
    db = math.max(-60, math.min(60, db))
    local from = cur_gain
    local playing = (mp.get_property_number("time-pos", 0) or 0) > 0.3 and not mp.get_property_bool("pause", false)
    if ramped and playing and math.abs(db - from) > 0.05 then
        local steps, i = 20, 0
        ramp = mp.add_periodic_timer(0.05, function()
            i = i + 1
            local g = from + (db - from) * i / steps
            mp.set_property_number("volume-gain", g); cur_gain = g
            if i >= steps then ramp:kill(); ramp = nil end
        end)
    else
        mp.set_property_number("volume-gain", db); cur_gain = db
    end
    touched = true
end
local function reset_gain()
    if ramp then ramp:kill(); ramp = nil end
    if touched then mp.set_property_number("volume-gain", 0); cur_gain = 0; touched = false end
end

-- ---- the measurement of the file now playing
local S   -- per-file state

local function abort_measure()
    if S and S.handle then mp.abort_async_command(S.handle); S.handle = nil end
end

local function start_measure()
    local mx = find_mpv()
    if mx == "" then
        log("mpv executable not found for the measurement: plain mpv")
        reset_gain()
        return
    end
    local out = S.out
    local af = "ebur128=peak=true:framelog=quiet"
    if S.src_n and S.out_n and S.out_n < S.src_n then   -- mpv will downmix: measure the downmix (one rematrix, not normalised)
        af = "aformat=sample_fmts=flt|fltp,aresample=out_chlayout=" .. out .. ":rematrix_maxval=1000," .. af
    end
    local args = { mx, "--no-config", "--vo=null", "--ao=null", "--ao-null-untimed=yes", "--no-video", "--no-sub", "--untimed", "--mute=yes",
        "--load-scripts=no", "--ytdl=no", "--script=" .. debug.getinfo(1, "S").source:gsub("^@", ""),
        "--script-opts=asl-gain-parent_pid=" .. string.format("%d", utils.getpid()), "--msg-level=all=no,ffmpeg=v", "--audio-channels=" .. out, "--aid=" .. tostring(S.aid),
        "--af=lavfi=[" .. af .. "]", "--", S.path }
    local sess, t0 = S, mp.get_time()
    S.handle = mp.command_native_async({ name = "subprocess", args = args, playback_only = false, capture_stdout = true,
        capture_stderr = true }, function(_, res)
        if S ~= sess then return end
        S.handle = nil
        if S.timer then S.timer:kill() end
        local txt = tostring(res and res.stdout or "") .. "\n" .. tostring(res and res.stderr or "")
        local tp
        -- the whole-file summary: "True peak:" then "Peak:  -1.2 dBFS" (mpv prints it at the end of the file)
        local sec = txt:match("True peak:[^\n]*\n[^\n]-Peak:%s*(%-?[%d%.]+)%s*dBFS")
        if sec then tp = tonumber(sec) elseif txt:find("Peak:%s*%-inf") then tp = -200 end
        if not res or res.killed_by_us or res.status ~= 0 or not tp then
            log(string.format("measurement not complete (%s): staying on the guard %.1f dB, nothing stored",
                res and res.killed_by_us and "stopped" or ("status " .. tostring(res and res.status)), S.guard))
            return
        end
        local g = rule_gain(tp)
        log(string.format("true peak %.1f dBTP (%s), gain %+.2f dB, measured in %.1f s", tp, out, g, mp.get_time() - t0))
        store_put(S.key, out, tp)
        set_gain(g, true)
    end)
    S.timer = mp.add_timeout(tonumber(opts.measure_timeout) or 1800, function()
        if S == sess and S.handle then log("measurement over its time bound: guard kept"); abort_measure() end
    end)
end

-- the output layout is known once mpv's audio output is open
local function on_out_params()
    if not S or S.decided then return end
    local p = mp.get_property_native("audio-out-params")
    if type(p) ~= "table" or not p.channels then return end
    S.decided = true
    S.out = tostring(p.channels)
    S.out_n = tonumber(p["channel-count"])
    local e = S.entry and S.entry[S.out]
    if e and tonumber(e.tp) then
        local g = rule_gain(tonumber(e.tp))
        log(string.format("from the store: true peak %.2f dBTP (%s), gain %+.2f dB", e.tp, S.out, g))
        set_gain(g, false)
        return
    end
    start_measure()
end
mp.observe_property("audio-out-params", "native", on_out_params)

mp.add_hook("on_preloaded", 50, function()
    abort_measure()
    reset_gain()
    S = nil
    if not opts.enabled then return end
    local path = mp.get_property("path", "")
    local function skip(why)
        log(why .. ": plain mpv")
    end
    if path == "" or path:find("^%a[%w+.-]*://") then return skip("not a local file") end
    local a
    local aid = mp.get_property("aid", "auto")
    for _, x in ipairs(mp.get_property_native("track-list") or {}) do
        if x.type == "audio" then
            if x.selected or tostring(x.id) == aid then a = x; break end
            if aid == "auto" and (a == nil or (x.default and not a.default)) then a = x end
        end
    end
    if not a then return skip("no audio track") end
    local okk, key = pcall(content_key, path)
    if not okk or not key then return skip("unreadable file") end
    local n = tonumber(a["demux-channel-count"]) or 2
    local rec = store_read()
    S = { path = path, key = key, src_n = n, aid = a.id, entry = rec.files[key],
        guard = (n > 2) and (tonumber(opts.guard_multi) or -8.5) or (tonumber(opts.guard_stereo) or 0) }
    S.guard = math.min(S.guard, 0)
    -- before the output opens: the final gain of the last output layout if the file is known, else the guard
    local known = S.entry and rec.last_out and S.entry[rec.last_out]
    local g = (known and tonumber(known.tp)) and rule_gain(tonumber(known.tp)) or S.guard
    set_gain(g, false)
    if find_mpv() == "" and not known then   -- nothing to measure with and nothing known: plain mpv, no guard either
        reset_gain(); S.decided = true
        log("mpv executable not found for the measurement: plain mpv")
        return
    end
    mp.add_timeout(0, on_out_params)   -- the output may be open already
end)

mp.register_event("end-file", function()
    abort_measure()
    reset_gain()
    S = nil
end)

-- nothing may outlive mpv: the measuring mpv is stopped when mpv shuts down
mp.register_event("shutdown", abort_measure)
