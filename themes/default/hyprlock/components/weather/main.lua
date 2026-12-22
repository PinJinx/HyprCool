#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 CLIMATE / WEATHER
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

local CACHE_FILE = "/tmp/hyprcool-m3-weather.cache"
local LOCK_FILE = "/tmp/hyprcool-m3-weather.lock"
local CACHE_TTL = 900 -- 15 minutes
local WIDTH = 370
local HEIGHT = 104

local function read_cached_weather()
	local file = io.open(CACHE_FILE, "r")
	if not file then
		return nil, false
	end
	local ts = tonumber(file:read("*l"))
	local data = file:read("*l")
	file:close()
	if data and data:match(".+|.+|.+") then
		local fresh = ts ~= nil and (os.time() - ts) < CACHE_TTL
		return data, fresh
	end
	return nil, false
end

local function is_fetch_running()
	local f = io.open(LOCK_FILE, "r")
	if not f then
		return false
	end
	local ts = tonumber(f:read("*l"))
	f:close()
	return ts ~= nil and (os.time() - ts) < 15
end

local function spawn_weather_refresh()
	if is_fetch_running() then
		return
	end

	local lf = io.open(LOCK_FILE, "w")
	if lf then
		lf:write(tostring(os.time()) .. "\n")
		lf:close()
	end

	-- One-shot detached fetch: updates cache and exits immediately (no daemon)
	local cmd = "sh -c '"
		.. "out=$(curl -fsS --max-time 3 \"https://wttr.in/?format=%C|%t|%h\" 2>/dev/null); "
		.. "if echo \"$out\" | grep -q \".*|.*|.*\"; then "
		.. "printf \"%s\\n%s\\n\" \"$(date +%s)\" \"$out\" > " .. CACHE_FILE .. ".tmp && "
		.. "mv " .. CACHE_FILE .. ".tmp " .. CACHE_FILE .. "; "
		.. "fi; "
		.. "rm -f " .. LOCK_FILE
		.. "' >/dev/null 2>&1 &"
	GLib.spawn_command_line_async(cmd)
end

local function get_weather()
	local cached, fresh = read_cached_weather()
	if not fresh then
		spawn_weather_refresh()
	end
	if cached then
		return cached
	end
	return "Syncing...|--°C|--%"
end

local function weather_icon(cond)
	local c = cond:lower()
	local h = os.date("*t").hour
	local night = (h < 6 or h >= 19)

	if c:match("thunder") or c:match("storm") then
		return "󰖓"
	elseif c:match("rain") or c:match("drizzle") or c:match("shower") then
		return "󰖗"
	elseif c:match("snow") or c:match("sleet") then
		return "󰖘"
	elseif c:match("fog") or c:match("mist") or c:match("haze") then
		return "󰖑"
	elseif c:match("cloud") or c:match("overcast") then
		return night and "󰼱" or "󰖕"
	elseif c:match("offline") then
		return "󰖪"
	end
	return night and "󰖔" or "󰖙"
end

local raw = get_weather()
local cond, temp, hum = raw:match("([^|]+)|([^|]+)|([^|]+)")
cond = (cond or "Weather"):match("^%s*(.-)%s*$")
temp = (temp or "--"):gsub("^%+", ""):match("^%s*(.-)%s*$")
hum = (hum or "--"):match("^%s*(.-)%s*$")

local icon = weather_icon(cond)
local cache_key = raw .. "|" .. icon .. "|" .. m3.file_signature(COLORS_PATH)
if m3.try_reuse("hyprcool-m3-weather", cache_key) then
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

-- Left tonal weather badge
local badge_cx, badge_cy = 56, HEIGHT / 2
m3.trace_scalloped(cr, badge_cx, badge_cy, 30, 3, 6)
m3.set_rgba(cr, pal.primary, 1.0)
cr:fill()

m3.draw_text_center(cr, icon, badge_cx, badge_cy, 25, cairo.FontWeight.NORMAL, pal.surface)

-- Temperature + condition + humidity
m3.draw_text_left(cr, temp, 102, HEIGHT / 2 - 14, 24, cairo.FontWeight.BOLD, pal.on_surface)
m3.draw_text_left(cr, m3.truncate(cond .. " · " .. hum, 22), 102, HEIGHT / 2 + 16, 15, cairo.FontWeight.NORMAL, pal.on_surface_variant)

m3.write_png_alternating(surface, "hyprcool-m3-weather", cache_key)
