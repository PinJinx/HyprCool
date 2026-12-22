#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 SHAPED WEEKDAY, DATE & GREETING
-- (No outer container: floats cleanly on blurred wallpaper)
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

local WIDTH = 620
local HEIGHT = 156

local function draw_shadow_text_center(cr, text, cx, cy, size, weight, col)
	m3.draw_text_center(cr, text, cx, cy + 1.5, size, weight, { 0, 0, 0, 0.38 })
	m3.draw_text_center(cr, text, cx, cy, size, weight, col)
end

local now = os.date("*t")
local h = now.hour
local greeting
if h >= 5 and h < 12 then
	greeting = "Good morning"
elseif h >= 12 and h < 17 then
	greeting = "Good afternoon"
elseif h >= 17 and h < 21 then
	greeting = "Good evening"
else
	greeting = "Good night"
end

local user = os.getenv("USER") or "user"
local date_str = os.date("%A, %B ") .. tostring(now.day)
local cache_key = date_str .. "|" .. greeting .. "|" .. user .. "|" .. m3.file_signature(COLORS_PATH)
if m3.try_reuse("hyprcool-m3-date", cache_key) then
	return
end

local pal = m3.load_palette(COLORS_PATH)
local surface = cairo.ImageSurface.create(cairo.Format.ARGB32, WIDTH, HEIGHT)
local cr = cairo.Context.create(surface)

-- os.date("*t").wday: 1 = Sunday .. 7 = Saturday -> map to Mon=1 .. Sun=7
local today_idx = ((now.wday - 2) % 7) + 1
local days = { "M", "T", "W", "T", "F", "S", "S" }

-- 1. Day-of-week built from smooth Material 3 shapes (no outer box)
local chip_size = 38
local active_w = 52
local gap = 10
local total_w = 6 * chip_size + active_w + 6 * gap
local start_x = (WIDTH - total_w) / 2
local row_y = 14

local cur_x = start_x
for i, letter in ipairs(days) do
	local is_today = (i == today_idx)
	local w = is_today and active_w or chip_size
	local h = chip_size

	m3.trace_smooth_pill(cr, cur_x, row_y, w, h, h / 2)
	if is_today then
		m3.set_rgba(cr, pal.primary, 1.0)
		cr:fill()
		m3.draw_text_center(cr, letter, cur_x + w / 2, row_y + h / 2, 17, cairo.FontWeight.BOLD, pal.surface)
	else
		m3.set_rgba(cr, pal.surface_container, 0.72)
		cr:fill_preserve()
		m3.set_rgba(cr, pal.primary, 0.22)
		cr:set_line_width(1.5)
		cr:stroke()
		m3.draw_text_center(cr, letter, cur_x + w / 2, row_y + h / 2, 15, cairo.FontWeight.NORMAL, pal.on_surface_variant)
	end

	cur_x = cur_x + w + gap
end

-- 2. Floating Date (no container)
draw_shadow_text_center(cr, date_str, WIDTH / 2, 82, 20, cairo.FontWeight.NORMAL, pal.on_surface_variant)

-- 3. Floating Time-Based Greeting (no container)
draw_shadow_text_center(
	cr,
	m3.truncate(greeting .. ", " .. user, 32),
	WIDTH / 2,
	120,
	26,
	cairo.FontWeight.BOLD,
	pal.on_surface
)

m3.write_png_alternating(surface, "hyprcool-m3-date", cache_key)
