#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 SYSTEM STATUS (BATTERY / VOL / NET)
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

local WIDTH = 410
local HEIGHT = 104

local function read_file_line(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local line = f:read("*l")
	f:close()
	return line
end

local function get_battery()
	for _, bat in ipairs({ "BAT0", "BAT1", "BAT2" }) do
		local cap = tonumber(read_file_line("/sys/class/power_supply/" .. bat .. "/capacity"))
		local status = read_file_line("/sys/class/power_supply/" .. bat .. "/status")
		if cap then
			return cap, status or "Unknown"
		end
	end
	return nil, "AC"
end

local function get_volume()
	local pipe = io.popen("pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null; pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null")
	if not pipe then
		return 0, false
	end
	local out = pipe:read("*a")
	pipe:close()
	local vol = tonumber(out:match("(%d+)%%")) or 0
	local muted = out:match("Mute:%s*yes") ~= nil
	return vol, muted
end

local function get_network()
	local pipe = io.popen("nmcli -t -f ACTIVE,SSID dev wifi 2>/dev/null | grep '^yes:' | head -n1")
	if pipe then
		local line = pipe:read("*l")
		pipe:close()
		if line then
			local ssid = line:match("^yes:(.*)$")
			if ssid and ssid ~= "" then
				return true, ssid
			end
		end
	end
	return false, "Offline"
end

local cap, bat_status = get_battery()
local vol, muted = get_volume()
local net_up, ssid = get_network()

local cache_key = table.concat({
	tostring(cap),
	tostring(bat_status),
	tostring(vol),
	tostring(muted),
	tostring(net_up),
	tostring(ssid),
	m3.file_signature(COLORS_PATH),
}, "|")
if m3.try_reuse("hyprcool-m3-system", cache_key) then
	return
end

local pal = m3.load_palette(COLORS_PATH)
local surface = cairo.ImageSurface.create(cairo.Format.ARGB32, WIDTH, HEIGHT)
local cr = cairo.Context.create(surface)

local pad = 8
m3.trace_smooth_pill(cr, pad, pad, WIDTH - pad * 2, HEIGHT - pad * 2, (HEIGHT - pad * 2) / 2)
m3.set_rgba(cr, pal.surface_container, 0.88)
cr:fill_preserve()

m3.set_rgba(cr, pal.primary, 0.30)
cr:set_line_width(2)
cr:stroke()

-- Battery circular progress ring on the left
local ring_cx, ring_cy = 56, HEIGHT / 2
local ring_r = 28

cr:new_path()
cr:arc(ring_cx, ring_cy, ring_r, 0, math.pi * 2)
m3.set_rgba(cr, pal.surface, 0.75)
cr:set_line_width(6.5)
cr:stroke()

local pct = cap or 100
local ring_col = (pct <= 20 and bat_status ~= "Charging") and pal.error or pal.primary
local start_a = -math.pi / 2
local end_a = start_a + (math.pi * 2) * (math.max(0, math.min(100, pct)) / 100)

cr:new_path()
cr:arc(ring_cx, ring_cy, ring_r, start_a, end_a)
m3.set_rgba(cr, ring_col, 1.0)
cr:set_line_cap(cairo.LineCap.ROUND)
cr:set_line_width(6.5)
cr:stroke()

local bat_icon = (bat_status == "Charging" or bat_status == "Full") and "󱐋" or ""
local bat_label = cap and (bat_icon .. tostring(pct) .. "%") or "AC"
m3.draw_text_center(cr, bat_label, ring_cx, ring_cy, 13, cairo.FontWeight.BOLD, pal.on_surface)

-- Volume & Network rows on the right
local info_x = 102
local vol_text = muted and "󰝟  Muted" or string.format("󰕾  Vol %d%%", vol)
local net_text = net_up and ("󰤨  " .. m3.truncate(ssid, 18)) or "󰤭  Offline"

m3.draw_text_left(cr, vol_text, info_x, HEIGHT / 2 - 15, 16, cairo.FontWeight.BOLD, pal.on_surface)
m3.draw_text_left(cr, net_text, info_x, HEIGHT / 2 + 15, 15, cairo.FontWeight.NORMAL, pal.on_surface_variant)

m3.write_png_alternating(surface, "hyprcool-m3-system", cache_key)
