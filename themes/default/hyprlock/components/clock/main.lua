#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MINIMAL MATERIAL 3 ANALOG CLOCK
-- ==========================================

local LG = require("LuaGObject")
local GLib = LG.GLib
local cairo = LG.require("cairo", "1.0")

local SCRIPT = GLib.canonicalize_filename(arg[0], GLib.get_current_dir())
local COMP_ROOT = GLib.path_get_dirname(GLib.path_get_dirname(SCRIPT))
package.path = COMP_ROOT .. "/?.lua;" .. package.path

local m3 = require("m3")
local HYPRLOCK_DIR = m3.resolve_hyprlock_dir(arg[0])
local pal = m3.load_palette(HYPRLOCK_DIR .. "/colors.conf")

local SIZE = 320

local function draw_capsule_hand(cr, cx, cy, angle, length, tail, width, col)
	cr:save()
	cr:translate(cx, cy)
	cr:rotate(angle)

	local half_w = width / 2
	local r = half_w
	local k = 0.5522847498 * r

	cr:new_path()
	cr:move_to(-tail, -half_w)
	cr:line_to(length - r, -half_w)
	cr:curve_to(length - r + k, -half_w, length, -half_w + r - k, length, 0)
	cr:curve_to(length, half_w - r + k, length - r + k, half_w, length - r, half_w)
	cr:line_to(-tail, half_w)
	cr:curve_to(-tail - k, half_w, -tail - r, half_w - r + k, -tail - r, 0)
	cr:curve_to(-tail - r, -half_w + r + k, -tail - k, -half_w, -tail, -half_w)
	cr:close_path()

	m3.set_rgba(cr, col)
	cr:fill()
	cr:restore()
end

local surface = cairo.ImageSurface.create(cairo.Format.ARGB32, SIZE, SIZE)
local cr = cairo.Context.create(surface)

local cx, cy = SIZE / 2, SIZE / 2

-- Clean soft Material 3 circular dial
cr:new_path()
cr:arc(cx, cy, 138, 0, math.pi * 2)
m3.set_rgba(cr, pal.surface_container, 0.72)
cr:fill_preserve()

m3.set_rgba(cr, pal.primary, 0.28)
cr:set_line_width(2)
cr:stroke()

-- Minimal cardinal hour markers (12, 3, 6, 9)
for i = 0, 3 do
	local angle = (i / 4) * (math.pi * 2) - math.pi / 2
	local mx = cx + math.cos(angle) * 116
	local my = cy + math.sin(angle) * 116

	cr:new_path()
	cr:arc(mx, my, 3.5, 0, math.pi * 2)
	m3.set_rgba(cr, pal.primary, 0.85)
	cr:fill()
end

local now = os.date("*t")
local sec_angle = (now.sec / 60) * (math.pi * 2) - math.pi / 2
local min_angle = ((now.min + now.sec / 60) / 60) * (math.pi * 2) - math.pi / 2
local hour_angle = (((now.hour % 12) + now.min / 60) / 12) * (math.pi * 2) - math.pi / 2

-- Hour & minute hands
draw_capsule_hand(cr, cx, cy, hour_angle, 66, 12, 12, pal.on_surface)
draw_capsule_hand(cr, cx, cy, min_angle, 98, 16, 8, pal.primary)

-- Minimal second hand
draw_capsule_hand(cr, cx, cy, sec_angle, 104, 18, 2.5, pal.on_surface_variant)

-- Clean center dot
cr:new_path()
cr:arc(cx, cy, 7, 0, math.pi * 2)
m3.set_rgba(cr, pal.primary, 1.0)
cr:fill()

m3.write_png_alternating(surface, "hyprcool-m3-clock")
