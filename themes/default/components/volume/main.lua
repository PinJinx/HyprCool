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

local HIDE_DELAY = 1500000 -- 1.5 seconds (microseconds)
local FADE_DURATION = 220 -- milliseconds
local POLL_INTERVAL = 120 -- milliseconds

local function parse_volume_output(output)
	local volume = output and output:match("(%d+)%%")
	return tonumber(volume)
end

local function get_volume()
	local pipe = io.popen("pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null")
	if not pipe then
		return 0
	end

	local output = pipe:read("*a")
	pipe:close()
	return parse_volume_output(output) or 0
end

local vol_poll_in_flight = false
local function poll_volume_async(on_done)
	if vol_poll_in_flight then
		return
	end
	vol_poll_in_flight = true
	local ok, proc = pcall(Gio.Subprocess.new, { "pactl", "get-sink-volume", "@DEFAULT_SINK@" }, Gio.SubprocessFlags.STDOUT_PIPE)
	if not ok or not proc then
		vol_poll_in_flight = false
		return
	end
	proc:communicate_utf8_async(nil, nil, function(p, res)
		vol_poll_in_flight = false
		local call_ok, stdout = pcall(function()
			return p:communicate_utf8_finish(res)
		end)
		if call_ok and stdout then
			local v = parse_volume_output(stdout)
			if v then
				on_done(v)
			end
		end
	end)
end

local pending_set_id = nil
local pending_set_val = nil
local function set_volume(value)
	pending_set_val = math.max(0, math.min(150, math.floor(value + 0.5)))
	if pending_set_id then
		return
	end
	pending_set_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 25, function()
		pending_set_id = nil
		if pending_set_val ~= nil then
			GLib.spawn_command_line_async("pactl set-sink-volume @DEFAULT_SINK@ " .. pending_set_val .. "%")
			pending_set_val = nil
		end
		return GLib.SOURCE_REMOVE
	end)
end

local wal = dofile(SCRIPT_DIR .. "../wal_palette.lua")
local tr_r, tr_g, tr_b
local pr_r, pr_g, pr_b
local br_r, br_g, br_b

local function apply_palette(p)
	tr_r, tr_g, tr_b = wal.hex_to_rgb(p.surface_high)
	pr_r, pr_g, pr_b = wal.hex_to_rgb(p.primary)
	br_r, br_g, br_b = wal.hex_to_rgb(p.primary_bright)
end

apply_palette(wal.parse_global_css())

-- ==========================================
-- CSS
-- ==========================================

local provider = Gtk.CssProvider()
local css_path = SCRIPT_DIR .. "volume.css"
local css_data = wal.load_css_with_global(css_path)
provider:load_from_data(css_data, #css_data)

local display = Gdk.Display.get_default()

Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_USER)

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprcool.volume",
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

	local updating = false

	local last_activity = GLib.get_monotonic_time()
	local last_poll = last_activity
	local last_frame = last_activity
	local last_volume = get_volume()
	local display_volume = last_volume
	local wave_phase = 0

	local current_opacity = 0
	local fade = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Volume",
		default_width = 380,
		default_height = 70,
		resizable = false,
		decorated = false,
	})
	active_window = window

	window:add_css_class("volume-window")

	LayerShell.init_for_window(window)
	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)
	window:set_opacity(0)

	local wave_area = Gtk.DrawingArea({
		hexpand = true,
		content_height = 28,
		valign = Gtk.Align.CENTER,
	})

	wal.watch_global_css(provider, css_path, function(p)
		apply_palette(p)
		wave_area:queue_draw()
	end)

	local slider = Gtk.Scale({
		orientation = Gtk.Orientation.HORIZONTAL,

		adjustment = Gtk.Adjustment({
			lower = 0,
			upper = 100,
			step_increment = 1,
			page_increment = 5,
			value = last_volume,
		}),

		draw_value = false,
		hexpand = true,
		digits = 0,
	})

	slider:add_css_class("material-slider")
	slider:set_halign(Gtk.Align.FILL)
	slider:set_valign(Gtk.Align.FILL)
	slider:set_hexpand(true)
	slider:set_vexpand(true)

	local overlay = Gtk.Overlay()
	overlay:set_child(wave_area)
	overlay:add_overlay(slider)
	overlay:set_measure_overlay(slider, false)

	local container = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})

	container:add_css_class("volume-pill")
	container:append(overlay)

	window:set_child(container)

	-- ======================================
	-- DRAW MATERIAL 3 WAVY FILL + FLAT TRACK
	-- ======================================

	wave_area:set_draw_func(function(_, cr, width, height)
		local pad = 8
		local cy = height / 2
		local track_w = math.max(1, width - pad * 2)
		local pct = math.max(0, math.min(100, display_volume)) / 100
		local thumb_x = pad + track_w * pct
		local handle_gap = 6

		-- Unfilled area: straight, non-wavy rounded track
		local unfilled_start = thumb_x + handle_gap
		local track_end = pad + track_w
		if unfilled_start < track_end then
			cr:new_path()
			cr:move_to(unfilled_start, cy)
			cr:line_to(track_end, cy)
			cr:set_line_cap(1) -- CAIRO_LINE_CAP_ROUND
			cr:set_line_width(5.5)
			cr:set_source_rgba(tr_r, tr_g, tr_b, 1.0)
			cr:stroke()
		end

		-- Filled area: smooth Material 3 sine wave
		local filled_end = thumb_x - handle_gap
		if filled_end > pad then
			local amp = 3.6
			local freq = 0.22
			cr:new_path()
			local step = 2
			for x = pad, filled_end, step do
				local y = cy + amp * math.sin((x - pad) * freq - wave_phase)
				if x == pad then
					cr:move_to(x, y)
				else
					cr:line_to(x, y)
				end
			end
			local y_end = cy + amp * math.sin((filled_end - pad) * freq - wave_phase)
			cr:line_to(filled_end, y_end)

			cr:set_line_cap(1)
			cr:set_line_join(1)
			cr:set_line_width(5.5)
			cr:set_source_rgba(pr_r, pr_g, pr_b, 1.0)
			cr:stroke()
		end

		-- Material 3 vertical pill handle
		local hw = 5
		local hh = 18
		local rx = thumb_x - hw / 2
		local ry = cy - hh / 2
		local r = hw / 2
		cr:new_path()
		cr:arc(rx + r, ry + r, r, math.pi, math.pi * 1.5)
		cr:arc(rx + hw - r, ry + r, r, -math.pi * 0.5, 0)
		cr:arc(rx + hw - r, ry + hh - r, r, 0, math.pi * 0.5)
		cr:arc(rx + r, ry + hh - r, r, math.pi * 0.5, math.pi)
		cr:close_path()
		cr:set_source_rgba(br_r, br_g, br_b, 1.0)
		cr:fill()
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

	slider.on_value_changed = function(self)
		if updating then
			return
		end

		activity()
		local val = self:get_value()
		last_volume = val
		set_volume(val)
	end

	window:present()
	start_fade(1)

	local function handle_polled_volume(volume)
		if math.abs(volume - last_volume) > 0.5 then
			last_volume = volume
			activity()

			updating = true
			slider:set_value(volume)
			updating = false
		end
	end

	on_usr1_signal = function()
		activity()
		poll_volume_async(handle_polled_volume)
	end

	wave_area:add_tick_callback(function(_, frame_clock)
		local now = GLib.get_monotonic_time()
		local dt = math.max(0.001, math.min(0.05, (now - last_frame) / 1000000))
		last_frame = now

		if now - last_poll >= POLL_INTERVAL * 1000 then
			last_poll = now
			poll_volume_async(handle_polled_volume)
		end

		-- Frame-rate-independent smooth volume interpolation & wave motion
		local diff = last_volume - display_volume
		if math.abs(diff) > 0.08 then
			local alpha = 1 - math.exp(-18 * dt)
			display_volume = display_volume + diff * alpha
		else
			display_volume = last_volume
		end

		if display_volume > 0 then
			wave_phase = (wave_phase + 4.8 * dt) % (math.pi * 2)
		end
		wave_area:queue_draw()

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
