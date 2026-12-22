#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

local HIDE_DELAY = 1500000
local FADE_DURATION = 220
local ANIM_DURATION = 280
local FRAME_INTERVAL = 16

local CYAN_R, CYAN_G, CYAN_B = 5 / 255, 217 / 255, 232 / 255
local CRIMSON_R, CRIMSON_G, CRIMSON_B = 1.0, 23 / 255, 79 / 255

local function is_trackpad_disabled(arg_state)
	if arg_state == "off" or arg_state == "disabled" then
		return true
	elseif arg_state == "on" or arg_state == "enabled" then
		return false
	end

	local pipe = io.popen("cat /sys/class/input/input*/inhibited 2>/dev/null")
	if pipe then
		local out = pipe:read("*a")
		pipe:close()
		if out and out:match("1") then
			return true
		end
	end

	local runtime = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
	local f = io.open(runtime .. "/hyprcool-trackpad-disabled", "r")
	if f then
		local val = f:read("*l")
		f:close()
		return val == "1" or val == "true"
	end

	return false
end

local provider = Gtk.CssProvider()
provider:load_from_path(SCRIPT_DIR .. "trackpad.css")

local display = Gdk.Display.get_default()
Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

local app = Gtk.Application({
	application_id = "io.hyprcool.trackpad",
})

app.on_activate = function(application)
	local disabled = is_trackpad_disabled(arg[1])
	local cut_from = disabled and 0.0 or 1.0
	local cut_to = disabled and 1.0 or 0.0
	local cut_progress = cut_from
	local anim_started = GLib.get_monotonic_time()

	local last_activity = anim_started
	local current_opacity = 0
	local fade = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Trackpad",
		default_width = 168,
		default_height = 144,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("trackpad-window")

	LayerShell.init_for_window(window)
	LayerShell.set_namespace(window, "hyprcool-trackpad")
	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)
	window:set_opacity(0)

	local area = Gtk.DrawingArea({
		content_width = 116,
		content_height = 100,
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
		local corner = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL })
		corner:add_css_class("corner")
		corner:add_css_class(class)
		return corner
	end

	grid:attach(create_corner("corner-tl"), 0, 0, 1, 1)
	grid:attach(area, 1, 0, 1, 2)
	grid:attach(create_corner("corner-tr"), 2, 0, 1, 1)
	grid:attach(create_corner("corner-bl"), 0, 1, 1, 1)
	grid:attach(create_corner("corner-br"), 2, 1, 1, 1)

	local container = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	container:add_css_class("trackpad-pill")
	container:append(grid)
	window:set_child(container)

	local function trace_chamfer_rect(cr, x, y, w, h, c)
		cr:new_path()
		cr:move_to(x + c, y)
		cr:line_to(x + w - c, y)
		cr:line_to(x + w, y + c)
		cr:line_to(x + w, y + h - c)
		cr:line_to(x + w - c, y + h)
		cr:line_to(x + c, y + h)
		cr:line_to(x, y + h - c)
		cr:line_to(x, y + c)
		cr:close_path()
	end

	area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2
		local pw, ph = 72, 52
		local px, py = cx - pw / 2, cy - ph / 2

		-- Blend from cyan (enabled) to crimson (disabled)
		local r = CYAN_R + (CRIMSON_R - CYAN_R) * cut_progress
		local g = CYAN_G + (CRIMSON_G - CYAN_G) * cut_progress
		local b = CYAN_B + (CRIMSON_B - CYAN_B) * cut_progress

		-- Chamfered cyberpunk trackpad
		trace_chamfer_rect(cr, px, py, pw, ph, 9)
		cr:set_source_rgba(r, g, b, 0.09)
		cr:fill_preserve()

		cr:set_source_rgba(r, g, b, 0.92)
		cr:set_line_width(2.2)
		cr:stroke()

		-- Internal tech divider & click split
		local div_y = py + ph - 14
		cr:new_path()
		cr:move_to(px + 6, div_y)
		cr:line_to(px + pw - 6, div_y)
		cr:set_source_rgba(r, g, b, 0.45)
		cr:set_line_width(1.4)
		cr:stroke()

		cr:new_path()
		cr:move_to(cx, div_y + 3)
		cr:line_to(cx, py + ph - 4)
		cr:stroke()

		-- Animated neon crimson laser cut
		if cut_progress > 0.01 then
			local sx, sy = cx - 32, cy - 30
			local ex, ey = cx + 32, cy + 30
			local cur_x = sx + (ex - sx) * cut_progress
			local cur_y = sy + (ey - sy) * cut_progress

			-- Glow aura
			cr:new_path()
			cr:move_to(sx, sy)
			cr:line_to(cur_x, cur_y)
			cr:set_line_cap(0)
			cr:set_line_width(9.0)
			cr:set_source_rgba(CRIMSON_R, CRIMSON_G, CRIMSON_B, 0.28)
			cr:stroke()

			-- Sharp laser core
			cr:new_path()
			cr:move_to(sx, sy)
			cr:line_to(cur_x, cur_y)
			cr:set_line_width(3.4)
			cr:set_source_rgba(CRIMSON_R, CRIMSON_G, CRIMSON_B, 1.0)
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

	window:present()
	start_fade(1)

	GLib.timeout_add(GLib.PRIORITY_DEFAULT, FRAME_INTERVAL, function()
		local now = GLib.get_monotonic_time()

		local anim_elapsed = (now - anim_started) / 1000
		if anim_elapsed <= ANIM_DURATION then
			local t = math.min(1, anim_elapsed / ANIM_DURATION)
			local eased = 1 - (1 - t) * (1 - t) * (1 - t)
			cut_progress = cut_from + (cut_to - cut_from) * eased
			area:queue_draw()
		elseif cut_progress ~= cut_to then
			cut_progress = cut_to
			area:queue_draw()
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
