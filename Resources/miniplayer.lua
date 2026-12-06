-- YTDeck mini player: a small borderless window that floats above other windows in a screen corner,
-- on every Space. Toggle with M (Shift+m) in the player, or from YTDeck (View → Mini Player).
-- YTDeck sends: script-message ytdeck-mini toggle | on | off
--               script-message ytdeck-mini config <corner> <size %> <margin px>
--   corner: top-left | top-right | bottom-left | bottom-right

local mp = require "mp"

local cfg = { corner = "bottom-right", size = 25, margin = 40 }   -- margin in pixels
local mini = false
local saved = nil

local function corner_geometry()
    local x = cfg.corner:find("right") and "-" or "+"
    local y = cfg.corner:find("bottom") and "-" or "+"
    return string.format("%d%%%s%d%s%d", cfg.size, x, cfg.margin, y, cfg.margin)
end

-- macOS places the window using its old size while a resize is in flight, so place it again
-- once the new size has landed.
local function place()
    -- Resize first, then position: setting the same geometry twice is a no-op in mpv.
    mp.set_property("geometry", string.format("%d%%", cfg.size))
    mp.add_timeout(0.25, function() if mini then mp.set_property("geometry", corner_geometry()) end end)
end

local function enter()
    if mini then return end
    saved = {
        border = mp.get_property_native("border"),
        ontop = mp.get_property_native("ontop"),
        workspaces = mp.get_property_native("on-all-workspaces"),
        scale = mp.get_property_number("current-window-scale"),
        forcepos = mp.get_property_native("force-window-position"),
    }
    mini = true
    mp.set_property_native("border", false)
    mp.set_property_native("ontop", true)
    mp.set_property_native("on-all-workspaces", true)
    -- macOS only moves an open window when force-window-position is set.
    mp.set_property_native("force-window-position", true)
    place()
    mp.osd_message("Mini player · M to restore", 1.5)
end

local function leave()
    if not mini then return end
    mini = false
    local s = saved or {}
    mp.set_property_native("border", s.border ~= false)
    mp.set_property_native("ontop", s.ontop == true)
    mp.set_property_native("on-all-workspaces", s.workspaces == true)
    -- Back to the previous size, centred.
    mp.set_property("geometry", "+50%+50%")
    if s.scale then mp.set_property_number("window-scale", s.scale) end
    mp.set_property_native("force-window-position", s.forcepos == true)
    mp.osd_message("Normal window", 1)
end

local function toggle() if mini then leave() else enter() end end

mp.register_script_message("ytdeck-mini", function(cmd, a, b, c)
    if cmd == "toggle" then toggle()
    elseif cmd == "on" then enter()
    elseif cmd == "off" then leave()
    elseif cmd == "config" then
        cfg.corner = a or cfg.corner
        cfg.size = tonumber(b) or cfg.size
        cfg.margin = tonumber(c) or cfg.margin
        if mini then place() end
    end
end)

mp.add_key_binding("M", "ytdeck-mini-toggle", toggle)
