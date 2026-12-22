#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

local HIDE_DELAY = 2100000 -- 2.1s
local FADE_DURATION = 220
local ANIM_DURATION = 1600 -- calm flyby / deceleration duration
local FRAME_INTERVAL = 16

local function is_airplane_on(arg_state)
	if arg_state == "on" or arg_state == "1" then
		return true
	elseif arg_state == "off" or arg_state == "0" then
		return false
	end

	local pipe = io.popen("rfkill -n -o TYPE,SOFT 2>/dev/null")
	if not pipe then
		return false
	end

	local has_dev = false
	local all_blocked = true
	for line in pipe:lines() do
		local dev_type, soft = line:match("^(%S+)%s+(%S+)")
		if dev_type == "wlan" or dev_type == "bluetooth" then
			has_dev = true
			if soft ~= "blocked" then
				all_blocked = false
			end
		end
	end
	pipe:close()

	return has_dev and all_blocked
end

local wal = dofile(SCRIPT_DIR .. "../wal_palette.lua")
local pr_r, pr_g, pr_b
local br_r, br_g, br_b
local on_r, on_g, on_b

local function apply_palette(p)
	pr_r, pr_g, pr_b = wal.hex_to_rgb(p.primary)
	br_r, br_g, br_b = wal.hex_to_rgb(p.primary_bright)
	on_r, on_g, on_b = wal.hex_to_rgb(p.on_surface)
end

apply_palette(wal.parse_global_css())

local provider = Gtk.CssProvider()
local css_path = SCRIPT_DIR .. "airplane.css"
local css_data = wal.load_css_with_global(css_path)
provider:load_from_data(css_data, #css_data)

local display = Gdk.Display.get_default()
Gtk.StyleContext.add_provider_for_display(display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

local app = Gtk.Application({
	application_id = "io.hyprcool.airplane",
})

app.on_activate = function(application)
	local airplane_on = is_airplane_on(arg[1])
	local anim_t = 0.0
	local anim_started = GLib.get_monotonic_time()
	local last_activity = anim_started
	local current_opacity = 0
	local fade = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Airplane Mode",
		default_width = 148,
		default_height = 132,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("airplane-window")

	LayerShell.init_for_window(window)
	LayerShell.set_namespace(window, "hyprcool-airplane")
	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_margin(window, LayerShell.Edge.BOTTOM, 24)
	window:set_opacity(0)

	local area = Gtk.DrawingArea({
		content_width = 120,
		content_height = 112,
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
	container:add_css_class("airplane-pill")
	container:append(area)
	window:set_child(container)

	-- Smooth top-down Material 3 airplane pointing UP (rotated -45 deg in draw)
	local function draw_topdown_plane(cr, cx, cy, scale, alpha)
		cr:save()
		cr:translate(cx, cy)
		cr:rotate(math.pi / 4) -- angled 45 deg top-right (NE)
		cr:scale(scale, scale)

		-- Main fuselage + swept wings + tail with smooth cubic curves
		cr:new_path()
		-- Nose tip (top)
		cr:move_to(0, -26)
		cr:curve_to(4.2, -26, 4.5, -18, 4.5, -10)
		-- Right wing leading edge
		cr:line_to(25, 4)
		cr:curve_to(27, 5.5, 27, 9.5, 24, 9.5)
		cr:line_to(4.5, 4)
		-- Rear fuselage to right tailplane
		cr:line_to(4.0, 16)
		cr:line_to(12, 22)
		cr:curve_to(13, 23, 12.5, 25.5, 10.5, 25.5)
		cr:line_to(2.5, 22)
		-- Tail tip
		cr:curve_to(1.2, 25, -1.2, 25, -2.5, 22)
		-- Left tailplane
		cr:line_to(-10.5, 25.5)
		cr:curve_to(-12.5, 25.5, -13, 23, -12, 22)
		cr:line_to(-4.0, 16)
		-- Left wing
		cr:line_to(-4.5, 4)
		cr:line_to(-24, 9.5)
		cr:curve_to(-27, 9.5, -27, 5.5, -25, 4)
		cr:line_to(-4.5, -10)
		cr:curve_to(-4.5, -18, -4.2, -26, 0, -26)
		cr:close_path()

		cr:set_source_rgba(pr_r, pr_g, pr_b, alpha)
		cr:fill()
		cr:restore()
	end

	local function draw_cloud(cr, x, y, s, alpha)
		cr:save()
		cr:translate(x, y)
		cr:scale(s, s)
		cr:new_path()
		cr:arc(-8, 2, 7, 0, math.pi * 2)
		cr:arc(0, -2, 9, 0, math.pi * 2)
		cr:arc(9, 2, 6.5, 0, math.pi * 2)
		cr:rectangle(-8, 0, 17, 9)
		cr:set_source_rgba(pr_r, pr_g, pr_b, alpha)
		cr:fill()
		cr:restore()
	end

	local function draw_tree(cr, x, y, s, alpha)
		cr:save()
		cr:translate(x, y)
		cr:scale(s, s)
		-- Solid white rounded trunk
		cr:new_path()
		cr:move_to(0, 2)
		cr:line_to(0, 12)
		cr:set_line_cap(1)
		cr:set_line_width(3.2)
		cr:set_source_rgba(1.0, 1.0, 1.0, alpha)
		cr:stroke()

		-- Solid white canopy
		cr:new_path()
		cr:arc(0, -3, 9.5, 0, math.pi * 2)
		cr:set_source_rgba(pr_r, pr_g, pr_b, alpha)
		cr:fill()
		cr:restore()
	end

	area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2

		if airplane_on then
			-- Bigger clouds passing in two staggered pairs (not all together, calmer speed)
			local clouds = {
				{ sx = width + 24, sy = 16, ex = -26, ey = 54, s = 1.10, delay = 0.00, span = 0.58 },
				{ sx = width + 26, sy = 56, ex = -24, ey = height - 8, s = 1.22, delay = 0.06, span = 0.58 },
				{ sx = width + 24, sy = 24, ex = -26, ey = 66, s = 1.15, delay = 0.40, span = 0.60 },
				{ sx = width + 26, sy = 64, ex = -24, ey = height + 2, s = 1.05, delay = 0.46, span = 0.54 },
			}
			for _, c in ipairs(clouds) do
				local lt = math.max(0, math.min(1, (anim_t - c.delay) / c.span))
				if lt > 0 and lt < 1 then
					local x = c.sx + (c.ex - c.sx) * lt
					local y = c.sy + (c.ey - c.sy) * lt
					local a = math.sin(lt * math.pi)
					draw_cloud(cr, x, y, c.s, a)
				end
			end

			-- Solid white contrails behind the static top-down angled airplane
			local trail_len = 26 * math.min(1, anim_t * 1.8)
			local trail_alpha = 1.0 - math.max(0, (anim_t - 0.70) / 0.30)
			if trail_len > 1 and trail_alpha > 0.01 then
				for _, offset in ipairs({ { -13, 3 }, { -3, 13 } }) do
					local sx = cx + offset[1]
					local sy = cy + offset[2]
					cr:new_path()
					cr:move_to(sx, sy)
					cr:line_to(sx - trail_len, sy + trail_len)
					cr:set_line_cap(1)
					cr:set_line_width(3.0)
					cr:set_source_rgba(br_r, br_g, br_b, trail_alpha)
					cr:stroke()
				end
			end
		else
			-- Airplane Mode OFF: no trails, 3 trees (a pair next to each other + 1 single) easing to a still
			local p = 1 - (1 - anim_t) * (1 - anim_t) * (1 - anim_t)
			local trees = {
				{ sx = width + 16, sy = 34, ex = 20, ey = height - 22, s = 0.92 },
				{ sx = width + 34, sy = 38, ex = 38, ey = height - 18, s = 0.74 },
				{ sx = width + 22, sy = 54, ex = width - 24, ey = height - 22, s = 0.86 },
			}
			for _, tr in ipairs(trees) do
				local x = tr.sx + (tr.ex - tr.sx) * p
				local y = tr.sy + (tr.ey - tr.sy) * p
				draw_tree(cr, x, y, tr.s, 1.0)
			end
		end

		-- Static centered, filled, smooth top-down angled airplane (solid white)
		draw_topdown_plane(cr, cx, cy, 1.15, 1.0)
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
			anim_t = math.min(1, anim_elapsed / ANIM_DURATION)
			area:queue_draw()
		elseif anim_t ~= 1.0 then
			anim_t = 1.0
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
