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

local SEGMENT_COUNT = 20

local HIDE_DELAY = 1500000
local FADE_DURATION = 220
local POLL_INTERVAL = 250
local FRAME_INTERVAL = 16

-- ==========================================
-- VOLUME CONTROL
-- ==========================================

local function get_volume()
	local pipe = io.popen("pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null")

	if not pipe then
		return 0
	end

	local output = pipe:read("*a")
	pipe:close()

	local volume = output:match("(%d+)%%")

	return tonumber(volume) or 0
end

local function set_volume(value)
	value = math.max(0, math.min(100, math.floor(value + 0.5)))

	os.execute("pactl set-sink-volume @DEFAULT_SINK@ " .. value .. "% >/dev/null 2>&1")
end

-- ==========================================
-- CSS
-- ==========================================

local provider = Gtk.CssProvider()

provider:load_from_path(SCRIPT_DIR .. "volume.css")

local display = Gdk.Display.get_default()

Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprcool.volume",
})

app.on_activate = function(app)
	local updating = false

	local last_activity = GLib.get_monotonic_time()
	local last_poll = last_activity

	local last_volume = get_volume()

	local current_opacity = 0
	local fade = nil

	-- ======================================
	-- WINDOW
	-- ======================================

	local window = Gtk.ApplicationWindow({
		application = app,
		title = "Volume",
		default_width = 430,
		default_height = 105,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("volume-window")

	LayerShell.init_for_window(window)

	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)

	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)

	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)

	window:set_opacity(0)

	-- ======================================
	-- SEGMENT WIDGETS
	-- ======================================

	local segment_box = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 5,
		hexpand = true,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})

	segment_box:add_css_class("segment-container")

	local segments = {}

	for i = 1, SEGMENT_COUNT do
		local segment = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			hexpand = true,
			vexpand = false,
		})

		segment:add_css_class("segment")

		segment_box:append(segment)

		segments[i] = segment
	end

	-- ======================================
	-- VOLUME NUMBER
	-- ======================================

	local volume_label = Gtk.Label({
		label = "00",
		halign = Gtk.Align.CENTER,
	})

	volume_label:add_css_class("volume-number")

	-- ======================================
	-- HUD CONTENT
	-- ======================================

	local content = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 0,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})

	content:add_css_class("volume-pill")

	-- ======================================
	-- INTERACTIVE SCALE
	-- ======================================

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

	slider:add_css_class("volume-input")

	-- Overlay lets the invisible slider
	-- capture input over the visible bars.

	local overlay = Gtk.Overlay()

	overlay:set_child(segment_box)
	overlay:add_overlay(slider)

	slider:set_halign(Gtk.Align.FILL)
	slider:set_valign(Gtk.Align.FILL)

	slider:set_hexpand(true)
	slider:set_vexpand(true)

	overlay:set_measure_overlay(slider, false)

	-- ======================================
	-- CORNER BRACKETS
	-- ======================================

	local grid = Gtk.Grid({
		column_spacing = 8,
		row_spacing = 2,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
		hexpand = true,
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

	grid:attach(overlay, 1, 0, 1, 2)

	grid:attach(create_corner("corner-tr"), 2, 0, 1, 1)

	grid:attach(create_corner("corner-bl"), 0, 1, 1, 1)

	grid:attach(create_corner("corner-br"), 2, 1, 1, 1)

	-- ======================================
	-- CONTENT ASSEMBLY
	-- ======================================

	content:append(grid)
	content:append(volume_label)

	window:set_child(content)

	-- ======================================
	-- UPDATE HUD
	-- ======================================

	local function update_hud(value)
		value = math.max(0, math.min(100, value))

		local active_count = math.floor((value / 100) * SEGMENT_COUNT + 0.5)

		for i = 1, SEGMENT_COUNT do
			local segment = segments[i]

			if i <= active_count then
				if not segment:has_css_class("segment-active") then
					segment:add_css_class("segment-active")
				end
			else
				if segment:has_css_class("segment-active") then
					segment:remove_css_class("segment-active")
				end
			end
		end

		volume_label:set_text(string.format("%02d", math.floor(value + 0.5)))
	end

	-- ======================================
	-- INITIAL STATE
	-- ======================================

	update_hud(last_volume)

	slider:set_value(last_volume)

	-- ======================================
	-- FADE ANIMATION
	-- ======================================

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

	-- ======================================
	-- SLIDER INTERACTION
	-- ======================================

	slider.on_value_changed = function(self)
		if updating then
			return
		end

		local value = self:get_value()

		activity()

		last_volume = value

		update_hud(value)

		set_volume(value)
	end

	-- ======================================
	-- SHOW WINDOW
	-- ======================================

	window:present()

	start_fade(1)

	-- ======================================
	-- MONITORING + ANIMATION
	-- ======================================

	GLib.timeout_add(GLib.PRIORITY_DEFAULT, FRAME_INTERVAL, function()
		local now = GLib.get_monotonic_time()

		-- External volume changes

		if now - last_poll >= POLL_INTERVAL * 1000 then
			last_poll = now

			local volume = get_volume()

			if math.abs(volume - last_volume) > 0.5 then
				last_volume = volume

				activity()

				updating = true

				slider:set_value(volume)

				update_hud(volume)

				updating = false
			end
		end

		-- Automatic hide

		if not fade and now - last_activity >= HIDE_DELAY then
			start_fade(0)
		end

		-- Smooth fade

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
					app:quit()

					return GLib.SOURCE_REMOVE
				end
			end
		end

		return GLib.SOURCE_CONTINUE
	end)
end

app:run({})
