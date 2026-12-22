#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

-- ==========================================
-- CONFIGURATION
-- ==========================================

local RAY_COUNT = 12
local SLICE_COUNT = 5

local HIDE_DELAY = 1500000
local FADE_DURATION = 220
local POLL_INTERVAL = 250
local FRAME_INTERVAL = 16

-- Cyberpunk Waybar blue (#05d9e8)
local CYAN_R = 5 / 255
local CYAN_G = 217 / 255
local CYAN_B = 232 / 255

-- ==========================================
-- BRIGHTNESS CONTROL
-- ==========================================

local function get_brightness()
	local pipe = io.popen("brightnessctl -m 2>/dev/null")
	if not pipe then
		return 0
	end

	local output = pipe:read("*l")
	pipe:close()

	local pct = output and output:match("(%d+)%%")
	return tonumber(pct) or 0
end

local function set_brightness(value)
	value = math.max(1, math.min(100, math.floor(value + 0.5)))
	os.execute("brightnessctl set " .. value .. "% >/dev/null 2>&1")
end

-- ==========================================
-- CSS
-- ==========================================

local provider = Gtk.CssProvider()
provider:load_from_path(SCRIPT_DIR .. "brightness.css")

local display = Gdk.Display.get_default()
Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprcool.brightness",
})

app.on_activate = function(application)
	local last_activity = GLib.get_monotonic_time()
	local last_poll = last_activity
	local last_brightness = get_brightness()
	local display_brightness = last_brightness

	local current_opacity = 0
	local fade = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Brightness",
		default_width = 176,
		default_height = 160,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("brightness-window")

	LayerShell.init_for_window(window)
	LayerShell.set_namespace(window, "hyprcool-brightness")
	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)
	window:set_opacity(0)

	local sun_area = Gtk.DrawingArea({
		content_width = 128,
		content_height = 128,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})

	local grid = Gtk.Grid({
		column_spacing = 6,
		row_spacing = 2,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})

	local function create_corner(class)
		local corner = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
		})
		corner:add_css_class("corner")
		corner:add_css_class(class)
		return corner
	end

	grid:attach(create_corner("corner-tl"), 0, 0, 1, 1)
	grid:attach(sun_area, 1, 0, 1, 2)
	grid:attach(create_corner("corner-tr"), 2, 0, 1, 1)
	grid:attach(create_corner("corner-bl"), 0, 1, 1, 1)
	grid:attach(create_corner("corner-br"), 2, 1, 1, 1)

	local container = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	container:add_css_class("brightness-pill")
	container:append(grid)

	window:set_child(container)

	-- ======================================
	-- CAIRO HELPERS
	-- ======================================

	local function trace_pill(cr, x, y, w, h)
		local r = math.min(w, h) / 2
		cr:new_path()
		cr:arc(x + r, y + r, r, math.pi, math.pi * 1.5)
		cr:arc(x + w - r, y + r, r, -math.pi * 0.5, 0)
		cr:arc(x + w - r, y + h - r, r, 0, math.pi * 0.5)
		cr:arc(x + r, y + h - r, r, math.pi * 0.5, math.pi)
		cr:close_path()
	end

	local function draw_bottom_filled_pill(cr, width, height, fill_y, x, y, w, h, tx, ty, rot)
		-- 1. Faint empty interior + crisp neon outline
		cr:save()
		if tx then
			cr:translate(tx, ty)
			cr:rotate(rot)
		end
		trace_pill(cr, x, y, w, h)
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, 0.06)
		cr:fill_preserve()
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, 0.88)
		cr:set_line_width(1.6)
		cr:stroke()
		cr:restore()

		-- 2. Horizontal bottom-to-top clip in device space BEFORE transform
		cr:save()
		cr:rectangle(0, fill_y, width, math.max(0, height - fill_y))
		cr:clip()
		if tx then
			cr:translate(tx, ty)
			cr:rotate(rot)
		end
		trace_pill(cr, x, y, w, h)
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, 0.95)
		cr:fill()
		cr:restore()
	end

	sun_area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2
		local sun_r = 25
		local ray_inner = 33
		local ray_outer = 52
		local ray_len = ray_outer - ray_inner
		local ray_w = 6

		-- Vertical fill line rising from bottom of sun+rays to top
		local total_top = cy - ray_outer
		local total_bottom = cy + ray_outer
		local pct = math.max(0, math.min(100, display_brightness)) / 100
		local fill_y = total_bottom - (total_bottom - total_top) * pct

		-- 1. Sun disc sliced into horizontal pills forming a circle
		local pill_h = 6
		local slice_step = (sun_r * 2 - pill_h) / (SLICE_COUNT - 1)
		for i = 0, SLICE_COUNT - 1 do
			local py = (cy - sun_r) + i * slice_step
			local dy = (py + pill_h / 2) - cy
			local half_w = math.sqrt(math.max(0, sun_r * sun_r - dy * dy))
			local pw = math.max(pill_h, half_w * 2)
			local px = cx - pw / 2

			draw_bottom_filled_pill(cr, width, height, fill_y, px, py, pw, pill_h)
		end

		-- 2. Outer ray pills around the circle, also filled bottom-to-top
		local r_mid = (ray_inner + ray_outer) / 2
		for i = 0, RAY_COUNT - 1 do
			local angle = -math.pi / 2 + (i / RAY_COUNT) * (math.pi * 2)
			local tx = cx + math.cos(angle) * r_mid
			local ty = cy + math.sin(angle) * r_mid
			draw_bottom_filled_pill(
				cr,
				width,
				height,
				fill_y,
				-ray_w / 2,
				-ray_len / 2,
				ray_w,
				ray_len,
				tx,
				ty,
				angle + math.pi / 2
			)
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

	GLib.timeout_add(GLib.PRIORITY_DEFAULT, FRAME_INTERVAL, function()
		local now = GLib.get_monotonic_time()

		if now - last_poll >= POLL_INTERVAL * 1000 then
			last_poll = now
			local current = get_brightness()
			if math.abs(current - last_brightness) > 0.5 then
				last_brightness = current
				activity()
			end
		end

		local diff = last_brightness - display_brightness
		if math.abs(diff) > 0.2 then
			display_brightness = display_brightness + diff * 0.25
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
					application:quit()
					return GLib.SOURCE_REMOVE
				end
			end
		end

		return GLib.SOURCE_CONTINUE
	end)
end

app:run({})
