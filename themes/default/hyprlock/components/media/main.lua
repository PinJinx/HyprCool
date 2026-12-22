#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 MEDIA / NOW PLAYING
-- ==========================================

local LG = require("LuaGObject")
local GLib = LG.GLib
local cairo = LG.require("cairo", "1.0")

local SCRIPT = GLib.canonicalize_filename(arg[0], GLib.get_current_dir())
local COMP_ROOT = GLib.path_get_dirname(GLib.path_get_dirname(SCRIPT))
package.path = COMP_ROOT .. "/?.lua;" .. package.path

local m3 = require("m3")
local HYPRLOCK_DIR = m3.resolve_hyprlock_dir(arg[0])
local COLORS_PATH = HYPRLOCK_DIR .. "/colors.conf"

local WIDTH = 460
local HEIGHT = 90

local function get_media()
	local pipe = io.popen("playerctl status 2>/dev/null; playerctl metadata --format '{{title}}|{{artist}}' 2>/dev/null")
	if not pipe then
		return nil, nil, nil
	end
	local status = pipe:read("*l")
	local meta = pipe:read("*l")
	pipe:close()
	if not status or status == "" or not meta or meta == "" then
		return nil, nil, nil
	end
	local title, artist = meta:match("^(.-)|(.-)$")
	return status, title, artist
end

local status, title, artist = get_media()

local cache_key = table.concat({
	tostring(status),
	tostring(title),
	tostring(artist),
	m3.file_signature(COLORS_PATH),
}, "|")
if m3.try_reuse("hyprcool-m3-media", cache_key) then
	return
end

local pal = m3.load_palette(COLORS_PATH)
local surface = cairo.ImageSurface.create(cairo.Format.ARGB32, WIDTH, HEIGHT)
local cr = cairo.Context.create(surface)

local pad = 8
m3.trace_smooth_pill(cr, pad, pad, WIDTH - pad * 2, HEIGHT - pad * 2, (HEIGHT - pad * 2) / 2)
m3.set_rgba(cr, pal.surface_container, 0.85)
cr:fill_preserve()

m3.set_rgba(cr, pal.primary, 0.28)
cr:set_line_width(1.8)
cr:stroke()

-- Left tonal music badge
local badge_cx, badge_cy = 48, HEIGHT / 2
cr:new_path()
cr:arc(badge_cx, badge_cy, 24, 0, math.pi * 2)
m3.set_rgba(cr, pal.primary, status and 1.0 or 0.75)
cr:fill()

local icon = "󰎈"
if status == "Playing" then
	icon = "󰐊"
elseif status == "Paused" then
	icon = "󰏤"
end
m3.draw_text_center(cr, icon, badge_cx, badge_cy, 20, cairo.FontWeight.BOLD, pal.surface)

local line1 = title and m3.truncate(title, 28) or "No media playing"
local line2 = (artist and artist ~= "") and m3.truncate(artist, 32) or "Media idle · Ready"

m3.draw_text_left(cr, line1, 88, HEIGHT / 2 - 12, 16, cairo.FontWeight.BOLD, pal.on_surface)
m3.draw_text_left(cr, line2, 88, HEIGHT / 2 + 13, 14, cairo.FontWeight.NORMAL, pal.on_surface_variant)

m3.write_png_alternating(surface, "hyprcool-m3-media", cache_key)
