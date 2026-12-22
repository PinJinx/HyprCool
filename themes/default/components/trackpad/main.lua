#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

local HIDE_DELAY = 1500000 -- 1.5 seconds
local FADE_DURATION = 220 -- ms
local ANIM_DURATION = 280 -- ms
local FRAME_INTERVAL = 16 -- ms

-- Returns true when trackpad is disabled
local function is_trackpad_disabled(arg_state)
	if arg_state == "off" or arg_state == "disabled" then
		return true
	elseif arg_state == "on" or arg_state == "enabled" then
		return false
	end

	-- Check sysfs inhibited flag
	local pipe = io.popen("cat /sys/class/input/input*/inhibited 2>/dev/null")
	if pipe then
		local out = pipe:read("*a")
		pipe:close()
		if out and out:match("1") then
			return true
		end
	end

	-- Check Hyprland state file if present
	local runtime = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
	local f = io.open(runtime .. "/hyprcool-trackpad-disabled", "r")
	if f then
		local val = f:read("*l")
		f:close()
		return val == "1" or val == "true"
	end

	return false
end

local wal = dofile(SCRIPT_DIR .. "../wal_palette.lua")
local pr_r, pr_g, pr_b
local bg_r, bg_g, bg_b
local er_r, er_g, er_b

local function apply_palette(p)
	pr_r, pr_g, pr_b = wal.hex_to_rgb(p.primary)
	bg_r, bg_g, bg_b = wal.hex_to_rgb(p.surface_card)
	er_r, er_g, er_b = wal.hex_to_rgb(p.error)
end

apply_palette(wal.parse_global_css())

local provider = Gtk.CssProvider()
local css_path = SCRIPT_DIR .. "trackpad.css"
local css_data = wal.load_css_with_global(css_path)
provider:load_from_data(css_data, #css_data)

local display = Gdk.Display.get_default()
Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

local app = Gtk.Application({
	application_id = "io.hyprcool.trackpad",
})

app.on_activate = function(application)
	local disabled = is_trackpad_disabled(arg[1])
	-- Animate from opposite state so the diagonal cut visibly slides in or out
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
		default_width = 124,
		default_height = 124,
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
		content_width = 104,
		content_height = 104,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})

	wal.watch_global_css(provider, css_path, function(p)
		apply_palette(p)
		area:queue_draw()
	end)

	local container = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	container:add_css_class("trackpad-pill")
	container:append(area)
	window:set_child(container)

	local function trace_rounded_rect(cr, x, y, w, h, r)
		cr:new_path()
		cr:arc(x + r, y + r, r, math.pi, math.pi * 1.5)
		cr:arc(x + w - r, y + r, r, -math.pi * 0.5, 0)
		cr:arc(x + w - r, y + h - r, r, 0, math.pi * 0.5)
		cr:arc(x + r, y + h - r, r, math.pi * 0.5, math.pi)
		cr:close_path()
	end

	area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2
		local pw, ph = 68, 50
		local px, py = cx - pw / 2, cy - ph / 2

		local pad_alpha = 0.95 - 0.42 * cut_progress

		-- Material 3 trackpad body
		trace_rounded_rect(cr, px, py, pw, ph, 12)
		cr:set_source_rgba(pr_r, pr_g, pr_b, 0.12 * pad_alpha)
		cr:fill_preserve()

		cr:set_source_rgba(pr_r, pr_g, pr_b, pad_alpha)
		cr:set_line_width(3.4)
		cr:stroke()

		-- Subtle bottom click-zone divider
		local div_y = py + ph - 14
		cr:new_path()
		cr:move_to(px + 6, div_y)
		cr:line_to(px + pw - 6, div_y)
		cr:set_source_rgba(pr_r, pr_g, pr_b, 0.38 * pad_alpha)
		cr:set_line_width(2.0)
		cr:stroke()

		cr:new_path()
		cr:move_to(cx, div_y + 3)
		cr:line_to(cx, py + ph - 4)
		cr:set_source_rgba(pr_r, pr_g, pr_b, 0.38 * pad_alpha)
		cr:set_line_cap(1)
		cr:set_line_width(2.0)
		cr:stroke()

		-- Animated diagonal cut (sweeps in when disabled, retracts when enabled)
		if cut_progress > 0.01 then
			local sx, sy = cx - 28, cy - 28
			local ex, ey = cx + 28, cy + 28
			local cur_x = sx + (ex - sx) * cut_progress
			local cur_y = sy + (ey - sy) * cut_progress

			-- Dark gap behind slash so it cleanly cuts through the trackpad
			cr:new_path()
			cr:move_to(sx, sy)
			cr:line_to(cur_x, cur_y)
			cr:set_line_cap(1)
			cr:set_line_width(11.0)
			cr:set_source_rgba(bg_r, bg_g, bg_b, 0.96)
			cr:stroke()

			-- Material 3 diagonal slash
			cr:new_path()
			cr:move_to(sx, sy)
			cr:line_to(cur_x, cur_y)
			cr:set_line_cap(1)
			cr:set_line_width(4.8)
			cr:set_source_rgba(er_r, er_g, er_b, 0.96)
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

		-- Animate diagonal cut with cubic ease-out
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
