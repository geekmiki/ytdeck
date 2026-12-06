-- YTDeck SponsorBlock: skips, mutes or flags community-submitted segments (https://sponsor.ajay.app).
-- YTDeck passes one per-file option (mpv keeps only one script-opts-append per file):
--   script-opts-append=ytdeck_sb=<id>|<hash prefix>|<cats>|<report>|<server>
--   id      YouTube video id
--   hash    first 4 hex chars of sha256(id); the API only sees this prefix
--   cats    sponsor/skip+selfpromo/notify+...  (category/action, action: skip | notify)
--   report  yes to count skips on the server, like the browser extension does
--   server  e.g. https://sponsor.ajay.app
-- Keys: Enter skips the segment being announced; b goes back to the start of the last skipped one.

local mp = require "mp"
local utils = require "mp.utils"
local msg = require "mp.msg"

local NAMES = {
    sponsor = "Sponsor", selfpromo = "Self-promotion", interaction = "Interaction reminder",
    intro = "Intro", outro = "Endcards/credits", preview = "Preview/recap",
    music_offtopic = "Non-music section", filler = "Filler",
}

local segments = {}     -- { start, stop, category, action ("skip"|"notify"), mute, uuid, done }
local pending = nil     -- segment currently offered with "Enter to skip"
local last_skipped = nil
local muted_by_us = false
local token = 0         -- guards against replies for a file that is no longer playing

local function opts()
    local v = (mp.get_property_native("script-opts") or {})["ytdeck_sb"]
    if not v then return nil end
    local f = {}
    for part in (v .. "|"):gmatch("([^|]*)|") do table.insert(f, part) end
    local server = (f[5] and f[5] ~= "") and f[5] or "https://sponsor.ajay.app"
    return f[1], f[2], f[3], server, f[4] == "yes"
end

local function clear()
    segments, pending, last_skipped = {}, nil, nil
    if muted_by_us then mp.set_property_bool("mute", false); muted_by_us = false end
    mp.remove_key_binding("ytdeck-sb-skip")
end

local function fmt(s) return string.format("%d s", math.floor(s + 0.5)) end

local function report_view(seg, server)
    if not select(5, opts()) then return end
    -- Lets segment authors see their submission helped (same as the browser extension does).
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
        args = { "curl", "-s", "-m", "5", "-X", "POST", server .. "/api/viewedVideoSponsorTime?UUID=" .. seg.uuid } }, function() end)
end

local function skip(seg)
    local _, _, _, server = opts()
    seg.done = true
    last_skipped = seg
    mp.set_property_number("time-pos", seg.stop)
    mp.osd_message("Skipped " .. NAMES[seg.category]:lower() .. " (" .. fmt(seg.stop - seg.start) .. ")  ·  b to go back", 3)
    msg.info("skipped " .. seg.category .. " " .. seg.start .. " → " .. seg.stop)
    report_view(seg, server)
end

local function on_time(_, t)
    if not t or #segments == 0 then return end
    local inside_mute = false
    for _, seg in ipairs(segments) do
        if t >= seg.start and t < seg.stop - 0.25 then
            if seg.mute then
                inside_mute = true
            elseif not seg.done then
                if seg.action == "skip" then
                    skip(seg)
                elseif pending ~= seg then
                    pending = seg
                    mp.osd_message(NAMES[seg.category] .. " (" .. fmt(seg.stop - seg.start) .. ")  ·  Enter to skip", 5)
                    mp.add_forced_key_binding("ENTER", "ytdeck-sb-skip", function()
                        if pending then skip(pending); pending = nil end
                        mp.remove_key_binding("ytdeck-sb-skip")
                    end)
                end
            end
        elseif pending == seg and (t >= seg.stop or t < seg.start) then
            pending = nil
            mp.remove_key_binding("ytdeck-sb-skip")
        end
    end
    if inside_mute and not muted_by_us and not mp.get_property_bool("mute") then
        mp.set_property_bool("mute", true); muted_by_us = true
        mp.osd_message("Muted: SponsorBlock segment", 2)
    elseif not inside_mute and muted_by_us then
        mp.set_property_bool("mute", false); muted_by_us = false
    end
end

local function add_chapters()
    -- Show segments as chapters so they are visible on the seek bar.
    local chapters = mp.get_property_native("chapter-list") or {}
    for _, seg in ipairs(segments) do
        table.insert(chapters, { time = seg.start, title = NAMES[seg.category] })
        table.insert(chapters, { time = seg.stop, title = "Video" })
    end
    table.sort(chapters, function(a, b) return a.time < b.time end)
    mp.set_property_native("chapter-list", chapters)
end

local function load()
    clear()
    token = token + 1
    local my = token
    local id, hash, cats, server = opts()
    if not id or not hash or not cats or cats == "" then return end
    local actions, list = {}, {}
    for pair in cats:gmatch("[^+]+") do
        local c, a = pair:match("^([%w_]+)/(%w+)$")
        if c and NAMES[c] then actions[c] = a; table.insert(list, '"' .. c .. '"') end
    end
    if #list == 0 then return end
    local url = server .. "/api/skipSegments/" .. hash .. "?categories=[" .. table.concat(list, ",") .. "]"
        .. '&actionTypes=["skip","mute"]'
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
        args = { "curl", "-s", "-g", "-m", "6", url } }, function(ok, res)
        if my ~= token then return end
        if not ok or not res or res.status ~= 0 then msg.warn("SponsorBlock request failed"); return end
        local data = utils.parse_json(res.stdout or "")
        if type(data) ~= "table" then msg.info("no SponsorBlock segments"); return end
        for _, v in ipairs(data) do
            if v.videoID == id then
                for _, s in ipairs(v.segments or {}) do
                    local a = actions[s.category]
                    if a and s.segment and s.segment[2] > s.segment[1] then
                        table.insert(segments, { start = s.segment[1], stop = s.segment[2], category = s.category,
                            action = a, mute = s.actionType == "mute", uuid = s.UUID })
                    end
                end
            end
        end
        msg.info(#segments .. " SponsorBlock segments for " .. id)
        if #segments > 0 then
            add_chapters()
            -- If playback already passed into a segment (e.g. one at 0:00), handle it now.
            on_time(nil, mp.get_property_number("time-pos"))
        end
    end)
end

mp.add_key_binding("b", "ytdeck-sb-back", function()
    if last_skipped then
        last_skipped.done = true  -- don't skip it again straight away
        mp.set_property_number("time-pos", last_skipped.start)
        mp.osd_message("Back to " .. NAMES[last_skipped.category]:lower(), 2)
        last_skipped = nil
    end
end)

mp.register_event("file-loaded", load)
mp.register_event("end-file", function() token = token + 1; clear() end)
mp.observe_property("time-pos", "number", on_time)
