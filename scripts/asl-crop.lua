-- asl-crop.lua 1.0.0 (release/scripts, 2026-12-19): crop black bars before the first frame, remembered per file. For stock mpv.
--
-- Copyright (C) 2026 the asl-scripts authors
-- This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
-- License as published by the Free Software Foundation, either version 2 of the License, or (at your option) any later
-- version. It is distributed WITHOUT ANY WARRANTY; see the GNU General Public License for details.
--
-- What it does: on the first play of a local file it samples 12 keyframes (8-92 % of the file), measures the black bar of
-- each side with ffmpeg's cropdetect (three strips per side, the middle value wins), decides one crop rectangle, and sets
-- mpv's video-crop before the first frame. The result is stored per file (by a hash of 64 KB at the start, middle and end,
-- so it survives a rename or a move) and used at once on the next play. A file whose pass does not finish within pass_s
-- (default 1.0 s) plays uncropped this time; the pass runs on in the background (up to late_s, default 60 s) and stores its
-- result when it is complete, so the next play crops at once. A partial pass (a point that did not answer) is never stored. Mixed-aspect files keep the maximum frame.
--
-- Needs: ffmpeg (on PATH, or the option ffmpeg=). Without it, on a stream, on an unreadable file, on an audio file, on a
-- file with a container crop, when you have set video-crop yourself, or on any error the script does nothing (it never
-- overrides a crop that is already there): mpv plays the file exactly as it would without the script (one log line, no dialog).
-- Writes only its store file (default ~~state/asl-crop.json). No helper program, no other file, no system setting.
-- Options (script-opts/asl-crop.conf or --script-opts=asl-crop-<key>=<value>): enabled=yes, ffmpeg=, store=~~state/asl-crop.json,
-- pass_s=1.0, late_s=60, store_max=2000.
--
-- The measuring and deciding code below (down to "player glue") is the crop-selection rule used by the Asl player, copied
-- here so the script is a single file. It is pure arithmetic and ffmpeg argument building.
local M = {}
M.VERSION = "1.2.0"
M.TOL = 2     -- sides agree within this many px
M.MIN = 3     -- smallest agreeing cluster
M.SYM = 8     -- symmetry and growth tolerance, px



-- ===================== crop rule 3 (2026-12-12): per-side, per-strip measurement =====================
-- A real failing file (1920x1080, true picture 1920x828+0+126): a static logo sits half in the top bar and an intermittent label
-- raises the top of the FULL-width cropdetect, so every rect-level rule (agree within 2 px, union) saw 1920x840+0+114 or 1920x894+0+60.
-- Rule 3 measures each SIDE separately, like offline assessment tools do:
--   * one sample point = the frames of one short window, three vertical strips L/C/R (0-20 %, 40-60 %, 80-100 % of the width) give the TOP and
--     BOTTOM bar, three horizontal bands T/M/B (same fractions of the height) give the LEFT and RIGHT bar; cropdetect limit 0.094 (a fraction of
--     full scale: 10-bit is judged like 8-bit), round 2, reset 0 (the last line = the box of all the window's frames), one ffmpeg per point.
--     A bar is the contiguous black run from the frame edge IN THAT STRIP (cropdetect's box in a cropped strip). An all-black strip is no sample.
--   * per strip: the MODE over the sample points (values within 2 px are one value; a tie goes to the smaller bar = the larger picture);
--   * per side: the MEDIAN of the three strips (a logo strip is outvoted; with two strips left, the smaller bar);
--   * bars are rounded DOWN to even (top/left edge down, bottom/right edge up: never cut picture); a bar < 1 % of the dimension and <= 8 px = none.
--   * symmetry is only a confidence bonus; an off-centre true letterbox is applied as measured when its strips agree.
--   * standard aspect ratios are a cue, never a snap: within 3 % adds confidence; a side whose three strips cannot agree may be repaired from the
--     opposite side and the standard AR, only by ADDING picture back (never cutting beyond the measured rect).
--   * mixed aspect: sample points outside the first and last 6 % whose own per-side medians show a materially larger picture (> 8 px) on BOTH
--     sides of an axis; more than 8 % of those samples => 'mixed' = the maximum frame, no crop.
--   * confidence 0..1 = min(worst side's strip agreement, usable samples / 12) (+0.1 symmetric, +0.1 standard AR, capped at 1);
--     fewer than 8 usable samples or confidence < 0.5 => mode 'unsure', no crop (the caller samples more, in the background, and stores it).
-- Samples are tables { f = position 0..1 in the file, top = {L, C, R}, bot = {L, C, R}, left = {T, M, B}, right = {T, M, B} } of bar sizes in px
-- (false = all black = no sample). M.graph builds the one ffmpeg filter graph, M.parse reads its stderr: both pure.
M.RULE = 3
M.LIMIT = "0.094"
M.POINTS = 12
M.FRAMES = 4         -- frames decoded per point (cropdetect skip=0: all of them are measured; the box of all = the last line, reset=0)
M.FRAMES_UHD = 2     -- wider than 2560: decoding dominates (measured: 12 points x 2 frames 2.18 s, x 4 frames 2.59 s, the old 8 x 4 1.75 s)
function M.frames_for(w) return (w or 0) > 2560 and M.FRAMES_UHD or M.FRAMES end
M.BG_POINTS = 28
M.EDGE = 0.06        -- samples in the first / last 6 % of the file do not decide the crop
M.MIXED = 0.08       -- more than this share of the samples showing a larger picture = a mixed-aspect file
M.GROW = 8           -- px: "materially larger"
M.MIN_USABLE = 8
M.MIN_CONF = 0.5
M.MIN_BAR = 0.01     -- a bar under 1 % of the dimension (and within 8 px of the frame) is no bar
M.AR_TOL = 0.03
M.STD = { 4 / 3, 1.37, 1.43, 1.5, 1.66, 16 / 9, 1.85, 2.00, 2.20, 2.35, 2.39, 2.40, 2.76 }
-- Profiles (2026-12-12; tuned on a bounded offline sweep of 42 downloaded files). Both profiles share the whole
-- measurement (per-strip mode over time, 3-strip median, outward-only standard-AR snap, first/last 6 % ignored, mixed aspect = maximum frame).
--   movie   (the default when unsure): a plain letterbox with a strong standard-AR cue: confidence >= 0.6, or >= 0.5 when the picture is within 3 % of a
--           standard aspect ratio.
--   youtube (an 11-character id in the name, webm, or a vp9 / av1 stream): overlays are the rule (a channel logo in 100 % of the frames, a label in
--           25-50 %, burnt-in subtitles in 50 %), dark scenes are common, and a frame that is already a scope size (1920x816, 1920x1050, 2560x1072)
--           carries no bars in 6 of 6 files: confidence >= 0.5, but a frame already wider than 1.9:1 needs >= 0.8 before anything is cut.
M.PROFILES = {
    movie = { min_conf = 0.6, min_conf_std = 0.5, native_conf = nil },
    youtube = { min_conf = 0.5, min_conf_std = 0.5, native_conf = 0.8 },
}
-- the profile from what the player knows without measuring: name, container extension, video codec
function M.profile_of(name, ext, codec)
    name = tostring(name or ""); ext = tostring(ext or ""):lower(); codec = tostring(codec or ""):lower()
    for id in name:gmatch("%[([%w_%-]+)%]") do
        if #id == 11 and not id:match("^%d+p") then return "youtube" end
    end
    if ext == "webm" or codec == "vp9" or codec == "av1" then return "youtube" end
    return "movie"
end
local VS = { { "L", 0, 0.2 }, { "C", 0.4, 0.6 }, { "R", 0.8, 1 } }

function M.position(i, n)   -- sample point i (0-based) of n: the cropenc layout 8 %..92 % of the file
    if n <= 1 then return 0.5 end
    return 0.08 + 0.84 * i / (n - 1)
end

-- the filter graph (one input, six strips) and the stream order its outputs have: top/bot from L C R, left/right from T M B
function M.graph(w, h)
    local parts, labels = {}, {}
    local function ev2(n) return 2 * math.floor(n / 2 + 1e-6) end
    local crops = {}
    for _, v in ipairs(VS) do crops[#crops + 1] = string.format("crop=%d:%d:%d:0", ev2(w * (v[3] - v[2])), h, ev2(w * v[2])) end
    for _, v in ipairs(VS) do crops[#crops + 1] = string.format("crop=%d:%d:0:%d", w, ev2(h * (v[3] - v[2])), ev2(h * v[2])) end
    local head = "[0:v]split=6"
    for j = 1, 6 do head = head .. "[s" .. j .. "]" end
    parts[1] = head
    for j, c in ipairs(crops) do
        parts[#parts + 1] = string.format("[s%d]%s,cropdetect=limit=%s:round=2:reset=0:skip=0[o%d]", j, c, M.LIMIT, j)
        labels[#labels + 1] = "[o" .. j .. "]"
    end
    return table.concat(parts, ";"), labels
end

-- ffmpeg arguments after the exe (the caller adds the input): -ss is set by the caller
function M.args(src, ts, w, h, frames)
    local g, labels = M.graph(w, h)
    local a = { "-hide_banner", "-nostdin", "-threads", "1", "-noaccurate_seek", "-ss", string.format("%.2f", ts), "-i", src,
        "-an", "-sn", "-dn", "-filter_threads", "1", "-filter_complex_threads", "1", "-filter_complex", g }
    for _, l in ipairs(labels) do a[#a + 1] = "-map"; a[#a + 1] = l end
    a[#a + 1] = "-frames:v"; a[#a + 1] = tostring(frames or M.frames_for(w))
    a[#a + 1] = "-f"; a[#a + 1] = "null"; a[#a + 1] = "-"
    return a
end

-- ffmpeg stderr of one point -> sample {top,bot,left,right} or nil (not six strips read)
function M.parse(stderr, w, h)
    local last, order = {}, {}
    for idx, cw, ch, cx, cy in tostring(stderr or ""):gmatch("Parsed_cropdetect_(%d+)[^\n]-w:(%-?%d+) h:(%-?%d+) x:(%-?%d+) y:(%-?%d+)") do
        idx = tonumber(idx)
        if not last[idx] then order[#order + 1] = idx end
        last[idx] = { w = tonumber(cw), h = tonumber(ch), x = tonumber(cx), y = tonumber(cy) }
    end
    table.sort(order)
    if #order ~= 6 then return nil end
    local s = { top = {}, bot = {}, left = {}, right = {} }
    for k = 1, 6 do
        local r = last[order[k]]
        local ok = r.w > 0 and r.h > 0 and r.x >= 0 and r.y >= 0
        if k <= 3 then
            s.top[k] = ok and r.y or false; s.bot[k] = ok and (h - r.y - r.h) or false
        else
            s.left[k - 3] = ok and r.x or false; s.right[k - 3] = ok and (w - r.x - r.w) or false
        end
    end
    return s
end

-- the clusters of a list of numbers (members within TOL of the cluster's smallest member), most members first, a tie to the smaller bar
local function clusters_of(vals)
    local n = #vals
    local seen, cl = {}, {}
    for _, v in ipairs(vals) do
        local c, lo = 0, v
        for _, u in ipairs(vals) do
            if math.abs(u - v) <= M.TOL then c = c + 1; if u < lo then lo = u end end
        end
        if not seen[lo] then seen[lo] = true; cl[#cl + 1] = { v = lo, c = c, share = c / n } end
    end
    table.sort(cl, function(a, b) if a.c ~= b.c then return a.c > b.c end return a.v < b.v end)
    return cl, n
end

local function median3(t)   -- t = { {v=, share=} ... } -> value, agreeing strips, their agreement share, strips
    local vs = {}
    for _, e in ipairs(t) do vs[#vs + 1] = e end
    table.sort(vs, function(a, b) return a.v < b.v end)
    local n = #vs
    if n == 0 then return nil, 0, 0 end
    local med = (n == 1) and vs[1].v or (n == 2 and vs[1].v or vs[2].v)
    local agree, shares = 0, {}
    for _, e in ipairs(vs) do
        if math.abs(e.v - med) <= 4 then agree = agree + 1; shares[#shares + 1] = e.share end
    end
    table.sort(shares, function(a, b) return a > b end)
    -- the median of three outvotes one polluted strip: the side is as sure as its SECOND best agreeing strip (a subtitle in the centre of the
    -- bottom bar in 57 % of the frames leaves the left and right strips at 100 %)
    local share = (agree >= 2) and shares[2] or (shares[1] or 0)
    return med, agree, share, n
end

local function floor_even(n) return 2 * math.floor(n / 2) end



-- ===================== crop rule 4 (2026-12-12) =====================
-- Rule 3's measurement and per-side vote, then: (1) a side whose strips cannot agree takes the least-cut strip that MIRRORS the opposite side
-- (8 px) when that side agrees (>= 2 strips, share >= 0.6), confidence <= 0.6; (2) every ratio in DISPLAY units (sar); (3) mixed aspect needs
-- >= 2 samples and 15 % larger on EVERY strip of both sides of an axis, and keeps the maximum frame (per side the smallest per-sample median
-- bar), not the full frame; (4) unsure: per side the smallest bar seen in >= 25 % of the samples, an axis cut only when its two bars mirror
-- (8 px); (5) outward-only standard-AR snap (the widest standard not above the picture's DAR, 0.2 % grace, within 3 %), rows/columns given back
-- half to each side; (6) fewer than 8 usable samples = no crop on every path. The caller crops nothing unless all points came back.
-- select4(samples, w, h, profile, sar) -> rect {x,y,w,h}, info { mode = "crop"|"stable"|"mixed"|"none", why, snap, dar, r3, usable, detail }
-- Reference implementation: a Python replay of select4 gave identical results on the sweep.
-- 
M.RULE4 = 4
M.STD4 = { 4 / 3, 1.37, 1.43, 1.5, 1.66, 16 / 9, 1.85, 1.90, 2.00, 2.20, 2.35, 2.39, 2.40, 2.76 }
M.STABLE = 0.25

-- ffmpeg arguments of one rule-4 point: one keyframe (-skip_frame nokey), the selected stream (ff-index; nil = the first video stream)
-- Edge trim (rule 4, 14 Dec): a 7th branch writes, as a second output on stdout, the per-row mean
-- luma (gray, 1 byte a row, h rows) of the centre strip (40-60 % of the width) of the same keyframe: no extra decode.
M.ROWS_STRIP = { 0.4, 0.6 }
function M.rows_graph(w, h)
    local function ev2(n) return 2 * math.floor(n / 2 + 1e-6) end
    local cw = ev2(w * (M.ROWS_STRIP[2] - M.ROWS_STRIP[1]))
    return string.format("[s7]crop=%d:%d:%d:0,format=gray,scale=1:%d:flags=area[o7]", cw, h, ev2(w * M.ROWS_STRIP[1]), h)
end
function M.args4(src, ts, w, h, ffindex)
    local g, labels = M.graph(w, h)
    g = g:gsub("split=6", "split=7", 1):gsub("(%[s6%])", "%1[s7]", 1) .. ";" .. M.rows_graph(w, h)
    if ffindex then g = g:gsub("^%[0:v%]", "[0:" .. tostring(math.floor(ffindex)) .. "]") end
    local a = { "-hide_banner", "-nostdin", "-threads", "1", "-skip_frame", "nokey", "-noaccurate_seek", "-ss", string.format("%.2f", ts), "-i", src,
        "-an", "-sn", "-dn", "-filter_threads", "1", "-filter_complex_threads", "1", "-filter_complex", g }
    for _, l in ipairs(labels) do a[#a + 1] = "-map"; a[#a + 1] = l end
    a[#a + 1] = "-frames:v"; a[#a + 1] = "1"
    a[#a + 1] = "-f"; a[#a + 1] = "null"; a[#a + 1] = "-"
    -- -fps_mode passthrough: with the default (cfr) a real encoder waits for the next frame's time and ffmpeg decoded ~38 frames (+350 ms a
    -- point on 4K, measured 14 Dec); passthrough keeps the point at one keyframe (+10 ms)
    for _, x in ipairs({ "-map", "[o7]", "-frames:v", "1", "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "gray", "pipe:1" }) do a[#a + 1] = x end
    return a
end
-- stdout of one rule-4 point -> the h row means (0..255, 0-based row index) or nil; stderr -> true when the input is HDR (PQ / HLG)
function M.rows(stdout, h)
    stdout = stdout or ""
    if h <= 0 or #stdout < h then return nil end
    local t = {}
    for y = 0, h - 1 do t[y] = stdout:byte(#stdout - h + 1 + y) end
    return t
end
function M.is_hdr(stderr)
    local e = tostring(stderr or ""):match("Stream #%d+:%d+[^\n]-: Video:[^\n]*")
    return e ~= nil and (e:find("smpte2084", 1, true) ~= nil or e:find("arib%-std%-b67") ~= nil)
end

local function std_in(ar, list)
    for _, a in ipairs(list) do
        if math.abs(ar - a) / a <= M.AR_TOL then return a end
    end
    return nil
end
local function med_strips(t)   -- per-sample median of the three strips (two: the smaller; one: itself; none: nil)
    local v = {}
    for k = 1, 3 do if t[k] then v[#v + 1] = t[k] end end
    table.sort(v)
    if #v == 0 then return nil end
    return (#v <= 2) and v[1] or v[2]
end
local function bar4(v, dim)
    v = floor_even(math.max(0, v))
    if v <= 8 and v < M.MIN_BAR * dim then return 0 end
    return v
end
local function grow(b1, b2, add)
    add = 2 * math.ceil(add / 2)
    local g1 = math.min(b1, 2 * math.floor(add / 4))
    local g2 = math.min(b2, add - g1)
    g1 = math.min(b1, add - g2)
    return b1 - g1, b2 - g2
end
function M.snap_out(left, top, right, bot, w, h, sar)
    local W, H = w - left - right, h - top - bot
    local dar = W * sar / H
    if left == 0 and right == 0 and (top > 0 or bot > 0) then
        local a
        for _, s in ipairs(M.STD4) do
            if s <= dar * 1.002 and (dar - s) / s <= M.AR_TOL and (not a or s > a) then a = s end
        end
        if not a then return left, top, right, bot, nil end
        local newH = math.max(H, math.min(h, 2 * math.ceil(w * sar / a / 2)))
        local t, b = grow(top, bot, newH - H)
        return left, t, right, b, a
    end
    if top == 0 and bot == 0 and (left > 0 or right > 0) then
        local a
        for _, s in ipairs(M.STD4) do
            if s >= dar * 0.998 and (s - dar) / s <= M.AR_TOL and (not a or s < a) then a = s end
        end
        if not a then return left, top, right, bot, nil end
        local newW = math.max(W, math.min(w, 2 * math.ceil(h * a / sar / 2)))
        local l, r = grow(left, right, newW - W)
        return l, top, r, bot, a
    end
    return left, top, right, bot, nil
end

-- rule 3's vote with the rule-4 changes (mirror, display units, the stricter mixed test); returns mode "crop"|"mixed"|"none"|"unsure"
local function vote4(use, w, h, profile, sar)
    local P = M.PROFILES[profile or "movie"] or M.PROFILES.movie
    local info = { mode = "unsure", conf = 0, usable = #use }
    local function out(mode, why) info.mode, info.why = mode, why; return info end
    if #use < M.MIN_USABLE then return out("unsure", string.format("%d usable samples (need %d)", #use, M.MIN_USABLE)) end
    local res, detail = {}, {}
    for _, name in ipairs({ "top", "bot", "left", "right" }) do
        local strips, cands = {}, {}
        for k = 1, 3 do
            local vals = {}
            for _, s in ipairs(use) do local v = s[name][k]; if v then vals[#vals + 1] = v end end
            local cl, n = clusters_of(vals)
            if cl[1] and n >= M.MIN_USABLE then
                strips[#strips + 1] = { v = cl[1].v, share = cl[1].share, k = k }
                cands[#cands + 1] = cl
            end
        end
        for i, e in ipairs(strips) do
            local cl = cands[i]
            if cl[2] and cl[1].share - cl[2].share <= 0.17 then
                local others = {}
                for j, o in ipairs(strips) do if j ~= i then others[#others + 1] = o.v end end
                if #others >= 1 then
                    local mean = 0
                    for _, v in ipairs(others) do mean = mean + v end
                    mean = mean / #others
                    local best = cl[1]
                    for _, c in ipairs({ cl[1], cl[2] }) do
                        if math.abs(c.v - mean) < math.abs(best.v - mean) then best = c end
                    end
                    e.v, e.share = best.v, best.share
                end
            end
        end
        local med, agree, share, nstrip = median3(strips)
        if not med or nstrip < 2 then return out("unsure", "side " .. name .. ": " .. tostring(nstrip or 0) .. " strips with enough samples") end
        res[name] = { v = med, agree = agree, share = share, strips = strips }
        local parts = {}
        for _, e in ipairs(strips) do parts[#parts + 1] = string.format("%d(%d%%)", e.v, math.floor(e.share * 100 + 0.5)) end
        detail[#detail + 1] = name .. " " .. table.concat(parts, "/") .. "->" .. med
    end
    info.detail = table.concat(detail, "; ")
    local bars = { top = res.top.v, bot = res.bot.v, left = res.left.v, right = res.right.v }
    local repaired = {}
    for _, pr in ipairs({ { "top", "bot" }, { "bot", "top" }, { "left", "right" }, { "right", "left" } }) do
        local r, o = res[pr[1]], res[pr[2]]
        if r.agree < 2 and o.agree >= 2 and o.share >= 0.6 then
            local best
            for _, e in ipairs(r.strips) do
                if math.abs(e.v - o.v) <= M.SYM and (not best or e.v < best.v) then best = e end
            end
            if best then
                bars[pr[1]] = best.v
                r.agree, r.share = 2, math.min(0.6, best.share, o.share)
                repaired[#repaired + 1] = pr[1] .. " mirrors " .. pr[2]
            end
        end
    end
    local function try_repair(name, opp, dim, otherdim, o1, o2)
        local r = res[name]
        if r.agree >= 2 or res[opp].agree < 2 then return end
        local other = otherdim - bars[o1] - bars[o2]
        local measured = dim - bars[name] - bars[opp]
        local best
        for _, a in ipairs(M.STD) do
            local want = (dim == h) and (other * sar / a) or (other * a / sar)
            if want >= measured and want <= dim - bars[opp] and (want - measured) / measured <= M.AR_TOL then
                if not best or want < best then best = want end
            end
        end
        if best then
            bars[name] = math.max(0, dim - bars[opp] - floor_even(best + 1))
            repaired[#repaired + 1] = name
            r.agree, r.share = 2, 0.6
        end
    end
    try_repair("top", "bot", h, w, "left", "right")
    try_repair("bot", "top", h, w, "left", "right")
    try_repair("left", "right", w, h, "top", "bot")
    try_repair("right", "left", w, h, "top", "bot")
    local top, bot, left, right = bar4(bars.top, h), bar4(bars.bot, h), bar4(bars.left, w), bar4(bars.right, w)
    info.bars = { top = top, bot = bot, left = left, right = right }
    if top + bot >= h - 16 or left + right >= w - 16 then return out("unsure", "bars leave no picture") end
    local function all_less(t, lim)
        for k = 1, 3 do if not t[k] or not (t[k] < lim - M.GROW) then return false end end
        return true
    end
    local larger = 0
    for _, s in ipairs(use) do
        if (all_less(s.top, top) and all_less(s.bot, bot)) or (all_less(s.left, left) and all_less(s.right, right)) then larger = larger + 1 end
    end
    info.larger = larger
    if larger > M.MIXED * #use and larger >= math.max(2, 0.15 * #use) then
        return out("mixed", string.format("%d of %d samples larger on every strip of both sides", larger, #use))
    end
    local conf, any_bar = 1, false
    local sm = { top = top, bot = bot, left = left, right = right }
    for _, name in ipairs({ "top", "bot", "left", "right" }) do
        if sm[name] > 0 then
            any_bar = true
            conf = math.min(conf, res[name].agree >= 2 and res[name].share or 0.3)
        end
    end
    if not any_bar then return out("none", "no bars on any side") end
    conf = math.min(conf, #use / M.POINTS)
    local sym = math.abs(top - bot) <= M.SYM and math.abs(left - right) <= M.SYM
    local ar = (w - left - right) * sar / (h - top - bot)
    local std = std_in(ar, M.STD)
    if #repaired > 0 then conf = math.min(conf, 0.6) end
    info.conf, info.sym, info.std, info.repaired = conf, sym, std, table.concat(repaired, ", ")
    local need = std and P.min_conf_std or P.min_conf
    if conf < need then return out("unsure", string.format("confidence %.2f < %.2f (%s profile)", conf, need, profile or "movie")) end
    conf = math.min(1, conf + (sym and 0.1 or 0) + (std and 0.1 or 0))
    info.conf = conf
    if P.native_conf and (w * sar / h) >= 1.9 and std_in(w * sar / h, M.STD) and conf < P.native_conf then
        return out("none", string.format("native scope frame %dx%d: bars not confirmed (confidence %.2f < %.2f)", w, h, conf, P.native_conf))
    end
    return out("crop", string.format("symmetric=%s ar=%.3f", tostring(sym), ar))
end

-- D2 edge trim (14 Dec; at most 3 % of the height per side): on an SDR letterbox (crop / stable) the
-- soft dark rows the cropdetect limit keeps at a bar edge are cut. Per sample with rows (M.rows): the 8 rows inward from a row are its inside;
-- the sample is lit when the inside mean >= TRIM_FLOOR, and calls the row dark when the row < TRIM_RATIO x the inside. An edge row goes when
-- >= TRIM_VOTE of >= MIN_USABLE lit samples call it dark; the walk goes inward; the trim per side is rounded UP to even; a side whose run
-- passes TRIM_CAP x the frame height keeps the measured edge (no partial trim). HDR (any sample) or too few samples with rows: no trim.
M.TRIM_RATIO = 0.8
M.TRIM_FLOOR = 10
M.TRIM_VOTE = 0.6
M.TRIM_CAP = 0.03    -- a safety bound per side only (gradients, vignettes)
M.TRIM_IN = 8
function M.trim_edges(use, l, t, r, b, w, h)
    local tr = { t = 0, b = 0, why = "" }
    local rows, n = {}, 0
    for _, s in ipairs(use) do
        if s.hdr then tr.why = "off (HDR)"; return l, t, r, b, tr end
        if s.rows then rows[#rows + 1] = s.rows end
    end
    if #rows < M.MIN_USABLE then tr.why = "off (" .. #rows .. " samples with rows)"; return l, t, r, b, tr end
    local cap = 2 * math.floor(M.TRIM_CAP * h / 2)
    local function dark(y, dir)   -- is frame row y dark by the vote; dir = +1 inward from the top, -1 inward from the bottom
        local lit, dk = 0, 0
        for _, R in ipairs(rows) do
            local sum, ok = 0, true
            for k = 1, M.TRIM_IN do
                local v = R[y + dir * k]
                if not v then ok = false; break end
                sum = sum + v
            end
            local v0 = R[y]
            if ok and v0 then
                local inside = sum / M.TRIM_IN
                if inside >= M.TRIM_FLOOR then
                    lit = lit + 1
                    if v0 < M.TRIM_RATIO * inside then dk = dk + 1 end
                end
            end
        end
        return lit >= M.MIN_USABLE and dk >= M.TRIM_VOTE * lit
    end
    local function run(y0, dir)
        local k = 0
        while k <= cap and dark(y0 + dir * k, dir) do k = k + 1 end
        k = 2 * math.ceil(k / 2)
        return k
    end
    local kt = (t > 0) and run(t, 1) or 0
    local kb = (b > 0) and run(h - b - 1, -1) or 0
    local whys = {}
    if kt > cap then whys[#whys + 1] = "top over cap"; kt = 0 end
    if kb > cap then whys[#whys + 1] = "bottom over cap"; kb = 0 end
    if h - t - b - kt - kb < 16 then return l, t, r, b, { t = 0, b = 0, why = "off (no picture left)" } end
    tr.t, tr.b, tr.why = kt, kb, table.concat(whys, ", ")
    return l, t + kt, r, b + kb, tr
end

-- D4 inward ratio snap (14 Dec): on a letterbox, after the trim, the standard ratio nearest the picture's DAR (display units) within SNAP_TOL is "identified"; when its height
-- letterbox, after the trim, the standard ratio nearest the picture's DAR (display units) within SNAP_TOL is "identified"; when its height
-- is below the picture's, rows are cut to land on it (the cut split evenly, even rows); when it is above, nothing grows (D1: no rows back
-- across a bar or a dark edge). No standard within SNAP_TOL: no snap (a picture never jumps to a ratio it is not).
M.SNAP_TOL = 0.015
function M.snap_in(t, b, w, h, sar)
    local H = h - t - b
    local dar = w * sar / H
    local a, best
    for _, s in ipairs(M.STD4) do
        local d = math.abs(dar - s) / s
        if d <= M.SNAP_TOL and (not best or d < best) then a, best = s, d end
    end
    if not a then return t, b, nil, 0 end
    local Hs = 2 * math.floor(w * sar / a / 2 + 0.5)
    if Hs >= H then return t, b, a, 0 end
    local cut = H - Hs
    local ct = 2 * math.floor(cut / 4)
    return t + ct, b + cut - ct, a, cut
end

function M.select4(samples, w, h, profile, sar)
    sar = tonumber(sar) or 1
    if sar <= 0 then sar = 1 end
    local full = { x = 0, y = 0, w = w, h = h }
    local use = {}
    for _, s in ipairs(samples or {}) do
        local f = s.f or 0.5
        if f >= M.EDGE and f <= 1 - M.EDGE then use[#use + 1] = s end
    end
    local info = { usable = #use, profile = profile or "movie", sar = sar }
    local function none(why) info.mode, info.why = "none", why; return full, info end
    if #use < M.MIN_USABLE then return none(string.format("%d usable samples (need %d): no crop", #use, M.MIN_USABLE)) end
    local v = vote4(use, w, h, profile, sar)
    info.r3, info.r3why, info.detail, info.conf, info.larger = v.mode, v.why, v.detail, v.conf, v.larger
    local function finish(mode, l, t, r, b, why)
        l, t, r, b = bar4(l, w), bar4(t, h), bar4(r, w), bar4(b, h)
        if l + r >= w - 16 or t + b >= h - 16 then return none("bars leave no picture") end
        local a
        if (mode == "crop" or mode == "stable") and l == 0 and r == 0 then
            -- D1 (14 Dec): on a letterbox the standard ratio is the cue only; no rows are given back across the voted bar
            local _
            _, _, _, _, a = M.snap_out(l, t, r, b, w, h, sar)
            l, t, r, b, info.trim = M.trim_edges(use, l, t, r, b, w, h)
            local ai
            t, b, ai, info.snap_cut = M.snap_in(t, b, w, h, sar)
            a = ai or a   -- review: no standard within SNAP_TOL keeps snap_out's cue for the log
        else
            l, t, r, b, a = M.snap_out(l, t, r, b, w, h, sar)
        end
        if l == 0 and t == 0 and r == 0 and b == 0 then return none(why) end
        info.mode, info.why, info.snap = mode, why, a
        info.dar = (w - l - r) * sar / (h - t - b)
        return { x = l, y = t, w = w - l - r, h = h - t - b }, info
    end
    if v.mode == "crop" then return finish("crop", v.bars.left, v.bars.top, v.bars.right, v.bars.bot, "rule 3 vote") end
    if v.mode == "none" then return none(v.why) end
    if v.mode == "mixed" then
        local e = {}
        for _, name in ipairs({ "top", "bot", "left", "right" }) do
            local m
            for _, s in ipairs(use) do local x = med_strips(s[name]); if x and (not m or x < m) then m = x end end
            e[name] = m or 0
        end
        return finish("mixed", e.left, e.top, e.right, e.bot, "mixed aspect: the maximum frame (" .. tostring(v.why) .. ")")
    end
    -- unsure: stable bars
    local st = {}
    for _, name in ipairs({ "top", "bot", "left", "right" }) do
        local vals = {}
        for _, s in ipairs(use) do local x = med_strips(s[name]); if x then vals[#vals + 1] = x end end
        local best
        if #vals > 0 then
            local cl = clusters_of(vals)
            for _, c in ipairs(cl) do
                if c.share >= M.STABLE and (not best or c.v < best) then best = c.v end
            end
        end
        st[name] = best or 0
    end
    local l, t, r, b = bar4(st.left, w), bar4(st.top, h), bar4(st.right, w), bar4(st.bot, h)
    if l == 0 and t == 0 and r == 0 and b == 0 then return none("rule 3 unsure, no stable bar") end
    if math.abs(t - b) > M.SYM then t, b = 0, 0 end
    if math.abs(l - r) > M.SYM then l, r = 0, 0 end
    if l == 0 and t == 0 and r == 0 and b == 0 then
        return none(string.format("rule 3 unsure, stable bars not symmetric (%d/%d/%d/%d)", st.left, st.top, st.right, st.bot))
    end
    return finish("stable", l, t, r, b, "rule 3 unsure (" .. tostring(v.why) .. "): stable bars")
end

-- ===================== player glue =====================
local mp = require "mp"
local utils = require "mp.utils"
local options = require "mp.options"

local opts = { enabled = true, ffmpeg = "", store = "~~state/asl-crop.json", pass_s = 1.0, store_max = 2000, late_s = 60 }
options.read_options(opts, "asl-crop")

local TAG = "asl-crop: "
local function log(s) mp.msg.info(TAG .. s) end
local function warn(s) mp.msg.warn(TAG .. s) end

local function rect_s(r) return string.format("%dx%d+%d+%d", r.w, r.h, r.x, r.y) end
local function rect_near(a, b, tol)
    return math.abs(a.x - b.x) <= tol and math.abs(a.y - b.y) <= tol
        and math.abs(a.x + a.w - b.x - b.w) <= tol and math.abs(a.y + a.h - b.y - b.h) <= tol
end

-- the content key: size and a hash of 64 KB at the start, middle and end (nil for a stream or an unreadable file)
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

local ffm   -- nil = not looked for, "" = not found
local function find_ffmpeg()
    if ffm ~= nil then return ffm end
    ffm = ""
    local want = tostring(opts.ffmpeg or "")
    if want ~= "" then
        want = mp.command_native({ "expand-path", want })
        if utils.file_info(want) then ffm = want end
        return ffm
    end
    for dir in (os.getenv("PATH") or ""):gmatch("[^;:]+") do
        dir = dir:gsub('"', ""):gsub("[/\\]+$", "")
        for _, name in ipairs({ "ffmpeg.exe", "ffmpeg" }) do
            local f = dir .. "/" .. name
            local i = utils.file_info(f)
            if i and i.is_file then ffm = f; return ffm end
        end
    end
    return ffm
end

-- ---- the store: one JSON file { [key] = { rule, complete, state, rect, t } }
local store_path
local function store_file()
    if not store_path then store_path = mp.command_native({ "expand-path", opts.store }) end
    return store_path
end
local function store_read()
    local f = io.open(store_file(), "rb")
    if not f then return {} end
    local s = f:read("*a"); f:close()
    local t = utils.parse_json(s or "")
    return type(t) == "table" and t or {}
end
local function mkdir_for(file)
    local dir = file:match("^(.*)[/\\][^/\\]+$")
    if not dir or utils.file_info(dir) then return end
    local win = package.config:sub(1, 1) == "\\"
    mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = win and { "cmd", "/c", "mkdir", (dir:gsub("/", "\\")) } or { "mkdir", "-p", dir } })
end
local function store_put(key, entry)
    local all = store_read()
    entry.t = os.time()
    all[key] = entry
    local n = 0
    for _ in pairs(all) do n = n + 1 end
    local cap = math.max(10, tonumber(opts.store_max) or 2000)
    while n > cap do   -- evict the oldest
        local ok, ot
        for k, v in pairs(all) do if k ~= key and (not ot or (v.t or 0) < ot) then ok, ot = k, v.t or 0 end end
        if not ok then break end
        all[ok] = nil; n = n - 1
    end
    local file = store_file()
    mkdir_for(file)
    local tmp = file .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then warn("cannot write the store " .. file .. " (the crop is applied, not remembered)"); return false end
    f:write(utils.format_json(all)); f:close()
    os.remove(file)
    if not os.rename(tmp, file) then warn("cannot replace the store " .. file); return false end
    return true
end

-- ---- applying and clearing the crop
local applied = false
local function apply_rect(r)
    local s = string.format("%dx%d+%d+%d", r.w, r.h, r.x, r.y)
    if mp.set_property("video-crop", s) then applied = true; return true end
    warn("video-crop refused " .. s .. " (mpv too old?); no crop this play")
    return false
end
local function clear_crop()
    if applied then mp.set_property("video-crop", ""); applied = false end
end
mp.register_event("end-file", clear_crop)

-- ---- the pass
local gen = 0
mp.add_hook("on_preloaded", 40, function(hk)
    gen = gen + 1
    local my = gen
    local path = mp.get_property("path", "")
    local function skip(why)
        log(why .. ": plain mpv")
    end
    if not opts.enabled then return end
    if path == "" or path:find("^%a[%w+.-]*://") then return skip("not a local file") end
    local dur = mp.get_property_number("duration")
    -- the video track mpv will pick
    local v
    local vid = mp.get_property("vid", "auto")
    for _, x in ipairs(mp.get_property_native("track-list") or {}) do
        if x.type == "video" and not x.albumart and not x.image then
            if x.selected or tostring(x.id) == vid then v = x; break end
            if vid == "auto" and (v == nil or (x.default and not v.default)) then v = x end
        end
    end
    if not (dur and dur > 0 and v and v["demux-w"] and v["demux-h"]) then return skip("no measurable video") end
    local w, h = v["demux-w"], v["demux-h"]
    local sar = tonumber(v["demux-par"]) or 1
    if ((tonumber(v["demux-rotation"]) or 0) % 180) == 90 or w * sar / h < 1 then return skip("portrait picture") end
    -- stand back from a crop somebody else already made: the user's own video-crop (mpv.conf, command line) or a container crop
    local vc = mp.get_property("video-crop", "")
    if vc ~= nil and vc ~= "" then return skip("video-crop already set by you") end
    if v["demux-crop-w"] and v["demux-crop-h"] and (tonumber(v["demux-crop-w"]) or w) > 0
        and (tonumber(v["demux-crop-w"]) < w or tonumber(v["demux-crop-h"]) < h) then return skip("container crop present") end
    local okk, key = pcall(content_key, path)
    if not okk or not key then return skip("unreadable file") end
    local entry = store_read()[key]
    if type(entry) == "table" and entry.rule == 4 and entry.complete == true then
        if type(entry.rect) == "table" then
            apply_rect(entry.rect)
            log("from the store: " .. rect_s(entry.rect))
        else
            log("from the store: no bars")
        end
        return
    end
    local ff = find_ffmpeg()
    if ff == "" then return skip("ffmpeg not found") end

    hk:defer()
    local t0 = mp.get_time()
    local pts, samples, handles, back, missed, finished, released = M.POINTS, {}, {}, 0, 0, false, false
    local fname = path:match("([^/\\]+)$") or ""
    local fstem, fext = fname:match("^(.*)%.(%w+)$")
    local profile = M.profile_of(fstem or fname, fext, v.codec)
    local timer, late_timer
    local function release()
        if not released then released = true; hk:cont() end
    end
    -- the pass is decided: a complete pass is stored (and applied if the first frame has not been shown yet); a partial one never is
    local function finish(r, info, why)
        if finished then return end
        finished = true
        if timer then timer:kill() end
        if late_timer then late_timer:kill() end
        local ms = math.floor((mp.get_time() - t0) * 1000)
        local late = released
        local rep = { path = path, key = key, ms = ms, why = why, profile = profile, late = late or nil }
        if r then
            local full = { x = 0, y = 0, w = w, h = h }
            if (info.mode == "crop" or info.mode == "stable" or info.mode == "mixed") and not rect_near(r, full, 8) then
                rep.rect, rep.state, rep.mode = { x = r.x, y = r.y, w = r.w, h = r.h }, "", info.mode
                if not late then apply_rect(rep.rect) end
                log(string.format("%s in %d ms (%s, %s)%s", rect_s(r), ms, info.mode, tostring(info.why), late and ": late pass, stored for the next play" or ""))
            else
                rep.state, rep.mode = "no bars found", info.mode
                log(string.format("no bars in %d ms (%s)%s", ms, tostring(info.why), late and ": late pass, stored for the next play" or ""))
            end
            store_put(key, { rule = 4, complete = true, state = rep.state, rect = rep.rect })
        else
            log(string.format("%s after %d ms: %s, nothing stored", why, ms, late and "this play was uncropped" or "no crop this play"))
        end
        release()
    end
    local function decide()
        if finished then return end
        if missed > 0 then return finish(nil, nil, string.format("%d of %d points did not answer", missed, pts)) end
        local ok, r, info = pcall(M.select4, samples, w, h, profile, sar)
        if not ok then return finish(nil, nil, "selector failed: " .. tostring(r)) end
        finish(r, info, info.why)
    end
    -- a pass that misses pass_s does not hold the first frame: this play is uncropped, the pass runs on in the background (up to
    -- late_s) and stores its result when it is complete, so the next play crops at once
    timer = mp.add_timeout(tonumber(opts.pass_s) or 1.0, function()
        if finished then return end
        log(string.format("pass not finished at %.1f s: this play is uncropped, the pass runs on and stores its result", tonumber(opts.pass_s) or 1.0))
        release()
        late_timer = mp.add_timeout(tonumber(opts.late_s) or 60, function()
            if finished then return end
            for _, hd in ipairs(handles) do mp.abort_async_command(hd) end
            finish(nil, nil, "late pass over its bound")
        end)
    end)
    -- nothing may outlive mpv: every ffmpeg this pass started is stopped when mpv shuts down or the next file loads
    local function stop_all() for _, hd in ipairs(handles) do mp.abort_async_command(hd) end end
    mp.register_event("shutdown", stop_all)
    for i = 0, pts - 1 do
        local f = M.position(i, pts)
        local argv = { ff }
        for _, x in ipairs(M.args4(path, dur * f, w, h, v["ff-index"])) do argv[#argv + 1] = x end
        handles[#handles + 1] = mp.command_native_async({ name = "subprocess", args = argv, playback_only = false,
            capture_stdout = true, capture_stderr = true }, function(_, res)
            if finished then return end
            back = back + 1
            if not res or res.killed_by_us or res.error_string ~= "" or (res.status ~= 0 and (res.stderr or "") == "") then
                missed = missed + 1
            else
                local sm = M.parse(res.stderr, w, h)
                if sm then
                    sm.f = f
                    sm.rows = M.rows(res.stdout, h)
                    sm.hdr = M.is_hdr(res.stderr)
                    samples[#samples + 1] = sm
                end
            end
            if back == pts then decide() end
        end)
    end
end)
