#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local Gio = LG.Gio
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")
local has_glib_unix, GLibUnix = pcall(LG.require, "GLibUnix", "2.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

local RAY_COUNT = 12
local HIDE_DELAY = 1500000 -- 1.5 seconds (microseconds)
local FADE_DURATION = 220 -- milliseconds
local POLL_INTERVAL = 50 -- milliseconds
local FRAME_INTERVAL = 16 -- milliseconds

local function read_number_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local val = tonumber(f:read("*l"))
	f:close()
	return val
end

local sysfs_brightness_path = nil
local sysfs_max_brightness = nil

do
	local dir = Gio.File.new_for_path("/sys/class/backlight")
	local ok, enum = pcall(function()
		return dir:enumerate_children("standard::name", Gio.FileQueryInfoFlags.NONE, nil)
	end)
	if ok and enum then
		local info = enum:next_file(nil)
		while info do
			local name = info:get_name()
			local base = "/sys/class/backlight/" .. name
			local max_val = read_number_file(base .. "/max_brightness")
			local cur_path = GLib.file_test(base .. "/brightness", GLib.FileTest.IS_REGULAR) and (base .. "/brightness") or nil
			if max_val and max_val > 0 and cur_path then
				sysfs_brightness_path = cur_path
				sysfs_max_brightness = max_val
				break
			end
			info = enum:next_file(nil)
		end
		enum:close(nil)
	end
end

local function get_brightness()
	if sysfs_brightness_path and sysfs_max_brightness then
		local cur = read_number_file(sysfs_brightness_path)
		if cur then
			return math.max(0, math.min(100, math.floor((cur / sysfs_max_brightness) * 100 + 0.5)))
		end
	end

	local pipe = io.popen("brightnessctl -m 2>/dev/null")
	if not pipe then
		return 0
	end

	local output = pipe:read("*l")
	pipe:close()

	local pct = output and output:match("(%d+)%%")
	return tonumber(pct) or 0
end

local pending_set_id = nil
local pending_set_val = nil
local function set_brightness(value)
	pending_set_val = math.max(1, math.min(100, math.floor(value + 0.5)))
	if pending_set_id then
		return
	end
	pending_set_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 25, function()
		pending_set_id = nil
		if pending_set_val ~= nil then
			GLib.spawn_command_line_async("brightnessctl set " .. pending_set_val .. "%")
			pending_set_val = nil
		end
		return GLib.SOURCE_REMOVE
	end)
end

local wal = dofile(SCRIPT_DIR .. "../wal_palette.lua")
local pr_r, pr_g, pr_b
local br_r, br_g, br_b
local dim_r, dim_g, dim_b

local function apply_palette(p)
	pr_r, pr_g, pr_b = wal.hex_to_rgb(p.primary)
	br_r, br_g, br_b = wal.hex_to_rgb(p.primary_bright)
	dim_r, dim_g, dim_b = wal.hex_to_rgb(p.on_surface_variant)
end

apply_palette(wal.parse_global_css())

-- ==========================================
-- CSS
-- ==========================================

local provider = Gtk.CssProvider()
local css_path = SCRIPT_DIR .. "brightness.css"
local css_data = wal.load_css_with_global(css_path)
provider:load_from_data(css_data, #css_data)

local display = Gdk.Display.get_default()
Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_USER)

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprcool.brightness",
})

local active_window = nil
local on_usr1_signal = nil

if has_glib_unix and GLibUnix.signal_add then
	GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, 10, function()
		if on_usr1_signal then
			on_usr1_signal()
		end
		return true
	end)
end

app.on_activate = function(application)
	if active_window then
		if on_usr1_signal then
			on_usr1_signal()
		end
		active_window:present()
		return
	end

	local last_activity = GLib.get_monotonic_time()
	local last_poll = last_activity
	local last_frame = last_activity
	local last_brightness = get_brightness()
	local display_brightness = last_brightness

	local current_opacity = 0
	local fade = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Brightness",
		default_width = 124,
		default_height = 124,
		resizable = false,
		decorated = false,
	})
	active_window = window

	window:add_css_class("brightness-window")

	LayerShell.init_for_window(window)
	LayerShell.set_namespace(window, "hyprcool-brightness")
	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)
	window:set_opacity(0)

	local sun_area = Gtk.DrawingArea({
		content_width = 104,
		content_height = 104,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})

	wal.watch_global_css(provider, css_path, function(p)
		apply_palette(p)
		sun_area:queue_draw()
	end)

	local container = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	container:add_css_class("brightness-pill")
	container:append(sun_area)

	window:set_child(container)

	-- ======================================
	-- DRAW LARGE WHITE MATERIAL 3 SUN
	-- ======================================

	sun_area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2
		local sun_r = 16
		local ray_inner = 24
		local ray_outer = 42

		-- Center sun disc
		cr:new_path()
		cr:arc(cx, cy, sun_r, 0, math.pi * 2)
		local glow = 0.55 + 0.45 * (display_brightness / 100)
		cr:set_source_rgba(br_r, br_g, br_b, glow)
		cr:fill()

		-- Smooth Material 3 rounded rays appearing clockwise from 12 o'clock
		local active_rays = (display_brightness / 100) * RAY_COUNT
		for i = 0, RAY_COUNT - 1 do
			local angle = -math.pi / 2 + (i / RAY_COUNT) * (math.pi * 2)
			local strength = math.max(0, math.min(1, active_rays - i))

			local r_end = ray_inner + (ray_outer - ray_inner) * (0.30 + 0.70 * strength)
			local x1 = cx + math.cos(angle) * ray_inner
			local y1 = cy + math.sin(angle) * ray_inner
			local x2 = cx + math.cos(angle) * r_end
			local y2 = cy + math.sin(angle) * r_end

			cr:new_path()
			cr:move_to(x1, y1)
			cr:line_to(x2, y2)
			cr:set_line_cap(1) -- CAIRO_LINE_CAP_ROUND
			cr:set_line_width(5.5)

			if strength > 0 then
				cr:set_source_rgba(pr_r, pr_g, pr_b, 0.25 + 0.75 * strength)
			else
				cr:set_source_rgba(dim_r, dim_g, dim_b, 0.24)
			end
			cr:stroke()
		end
	end)

	local function start_fade(target)
		fade = {
			from = current_opacity,
			to = target,
			started = GLib.get_monotonic_time(),
		}
	end

	local function activity()
		last_activity = GLib.get_monotonic_time()
		if fade and fade.to == 0 then
			start_fade(1)
		end
	end

	-- Scroll wheel adjusts brightness
	local scroll = Gtk.EventControllerScroll({
		flags = Gtk.EventControllerScrollFlags.VERTICAL,
	})
	scroll.on_scroll = function(_, _, dy)
		activity()
		local next_val = math.max(1, math.min(100, last_brightness + (dy < 0 and 5 or -5)))
		last_brightness = next_val
		set_brightness(next_val)
		return true
	end
	container:add_controller(scroll)

	window:present()
	start_fade(1)

	on_usr1_signal = function()
		activity()
		local current = get_brightness()
		if math.abs(current - last_brightness) > 0.5 then
			last_brightness = current
		end
	end

	sun_area:add_tick_callback(function()
		local now = GLib.get_monotonic_time()
		local dt = math.max(0.001, math.min(0.05, (now - last_frame) / 1000000))
		last_frame = now

		if now - last_poll >= POLL_INTERVAL * 1000 then
			last_poll = now
			local current = get_brightness()
			if math.abs(current - last_brightness) > 0.5 then
				last_brightness = current
				activity()
			end
		end

		local diff = last_brightness - display_brightness
		if math.abs(diff) > 0.08 then
			local alpha = 1 - math.exp(-18 * dt)
			display_brightness = display_brightness + diff * alpha
			sun_area:queue_draw()
		elseif display_brightness ~= last_brightness then
			display_brightness = last_brightness
			sun_area:queue_draw()
		end

		if not fade and now - last_activity >= HIDE_DELAY then
			start_fade(0)
		end

		if fade then
			local elapsed = (now - fade.started) / 1000
			local progress = math.min(elapsed / FADE_DURATION, 1)
			local eased = 1 - (1 - progress) * (1 - progress)
			current_opacity = fade.from + (fade.to - fade.from) * eased
			window:set_opacity(current_opacity)

			if progress >= 1 then
				current_opacity = fade.to
				fade = nil
				if current_opacity == 0 then
					active_window = nil
					on_usr1_signal = nil
					application:quit()
					return false
				end
			end
		end

		return true
	end)
end

app:run({})
