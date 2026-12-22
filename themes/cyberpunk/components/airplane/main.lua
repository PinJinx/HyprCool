#!/usr/bin/env lua

local LG = require("LuaGObject")

local LayerShell = LG.require("Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local GLib = LG.GLib
local Gdk = LG.require("Gdk", "4.0")

local source = debug.getinfo(1, "S").source:sub(2)
local SCRIPT_DIR = source:match("(.*/)") or "./"

local HIDE_DELAY = 2100000
local FADE_DURATION = 220
local ANIM_DURATION = 1600
local FRAME_INTERVAL = 16

local CYAN_R, CYAN_G, CYAN_B = 5 / 255, 217 / 255, 232 / 255
local CRIMSON_R, CRIMSON_G, CRIMSON_B = 1.0, 23 / 255, 79 / 255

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

local provider = Gtk.CssProvider()
provider:load_from_path(SCRIPT_DIR .. "airplane.css")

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
		default_width = 186,
		default_height = 152,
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
		content_width = 132,
		content_height = 112,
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
	container:add_css_class("airplane-pill")
	container:append(grid)
	window:set_child(container)

	local function draw_cyber_plane(cr, cx, cy, scale)
		cr:save()
		cr:translate(cx, cy)
		cr:rotate(math.pi / 4)
		cr:scale(scale, scale)

		-- Filled top-down angled stealth jet
		cr:new_path()
		cr:move_to(0, -27)
		cr:line_to(4.5, -11)
		cr:line_to(26, 5)
		cr:line_to(24, 10)
		cr:line_to(4.5, 4)
		cr:line_to(4.0, 16)
		cr:line_to(12, 23)
		cr:line_to(10, 26)
		cr:line_to(2.5, 22)
		cr:line_to(0, 25)
		cr:line_to(-2.5, 22)
		cr:line_to(-10, 26)
		cr:line_to(-12, 23)
		cr:line_to(-4.0, 16)
		cr:line_to(-4.5, 4)
		cr:line_to(-24, 10)
		cr:line_to(-26, 5)
		cr:line_to(-4.5, -11)
		cr:close_path()

		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, 0.92)
		cr:fill()
		cr:restore()
	end

	local function draw_cyber_cloud(cr, x, y, s, alpha)
		cr:save()
		cr:translate(x, y)
		cr:scale(s, s)
		cr:new_path()
		cr:arc(-8, 2, 7, 0, math.pi * 2)
		cr:arc(0, -2, 9, 0, math.pi * 2)
		cr:arc(9, 2, 6.5, 0, math.pi * 2)
		cr:rectangle(-8, 0, 17, 9)
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, alpha * 0.35)
		cr:fill_preserve()
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, alpha * 0.75)
		cr:set_line_width(1.3)
		cr:stroke()
		cr:restore()
	end

	local function draw_cyber_tree(cr, x, y, s, alpha)
		cr:save()
		cr:translate(x, y)
		cr:scale(s, s)
		cr:new_path()
		cr:move_to(0, 2)
		cr:line_to(0, 12)
		cr:set_line_width(2.5)
		cr:set_source_rgba(CRIMSON_R, CRIMSON_G, CRIMSON_B, alpha * 0.8)
		cr:stroke()

		-- Geometric cyber tree triangle
		cr:new_path()
		cr:move_to(0, -13)
		cr:line_to(9, 4)
		cr:line_to(-9, 4)
		cr:close_path()
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, alpha * 0.28)
		cr:fill_preserve()
		cr:set_source_rgba(CYAN_R, CYAN_G, CYAN_B, alpha * 0.9)
		cr:set_line_width(1.5)
		cr:stroke()
		cr:restore()
	end

	area:set_draw_func(function(_, cr, width, height)
		local cx = width / 2
		local cy = height / 2

		if airplane_on then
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
					local a = 0.85 * math.sin(lt * math.pi)
					draw_cyber_cloud(cr, x, y, c.s, a)
				end
			end

			-- Crimson afterburner contrails
			local trail_len = 28 * math.min(1, anim_t * 1.8)
			local trail_alpha = 0.85 * (1 - math.max(0, (anim_t - 0.70) / 0.30))
			if trail_len > 1 and trail_alpha > 0.01 then
				for _, offset in ipairs({ { -13, 3 }, { -3, 13 } }) do
					local sx = cx + offset[1]
					local sy = cy + offset[2]
					cr:new_path()
					cr:move_to(sx, sy)
					cr:line_to(sx - trail_len, sy + trail_len)
					cr:set_line_width(2.6)
					cr:set_source_rgba(CRIMSON_R, CRIMSON_G, CRIMSON_B, trail_alpha)
					cr:stroke()
				end
			end
		else
			-- Decelerating cyber trees (pair next to each other + 1 single)
			local p = 1 - (1 - anim_t) * (1 - anim_t) * (1 - anim_t)
			local trees = {
				{ sx = width + 16, sy = 34, ex = 22, ey = height - 22, s = 0.92 },
				{ sx = width + 34, sy = 38, ex = 40, ey = height - 18, s = 0.74 },
				{ sx = width + 22, sy = 54, ex = width - 24, ey = height - 22, s = 0.86 },
			}
			for _, tr in ipairs(trees) do
				local x = tr.sx + (tr.ex - tr.sx) * p
				local y = tr.sy + (tr.ey - tr.sy) * p
				draw_cyber_tree(cr, x, y, tr.s, 0.90)
			end
		end

		draw_cyber_plane(cr, cx, cy, 1.15)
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
