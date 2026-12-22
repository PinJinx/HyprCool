#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - RADIAL POWER WHEEL
-- GTK4 + LuaGObject + GTK4 Layer Shell
-- ==========================================

local LG = require("LuaGObject")

-- IMPORTANT: Load Layer Shell before GTK
local LayerShell = LG.require("Gtk4LayerShell", "1.0")

local Gtk = LG.require("Gtk", "4.0")
local Gdk = LG.require("Gdk", "4.0")
local Gio = LG.Gio
local GLib = LG.GLib
local cairo = LG.require("cairo", "1.0")

-- ==========================================
-- CONFIGURATION
-- ==========================================

local APP_ID = "io.hyprland.hypercool.powerwheel"
local NAMESPACE = "hypercool-power-wheel"
local DEFAULT_THEME = "default"

local function resolve_base_dir()
	local env_dir = os.getenv("HYPCOOL_DIR")
	if env_dir and env_dir ~= "" and GLib.file_test(env_dir .. "/themes", GLib.FileTest.IS_DIR) then
		return env_dir
	end
	local script = GLib.canonicalize_filename(arg[0], GLib.get_current_dir())
	local dir = GLib.path_get_dirname(script)
	for _ = 1, 6 do
		if GLib.file_test(dir .. "/themes", GLib.FileTest.IS_DIR) then
			return dir
		end
		local parent = GLib.path_get_dirname(dir)
		if parent == dir then
			break
		end
		dir = parent
	end
	return GLib.path_get_dirname(GLib.path_get_dirname(script))
end

local BASE_DIR = resolve_base_dir()
local SETTINGS_FILE = BASE_DIR .. "/settings.json"
local STATE_FILE = BASE_DIR .. "/.current-theme"
local THEMES_DIR = BASE_DIR .. "/themes"

local function file_exists(path)
	return GLib.file_test(path, GLib.FileTest.IS_REGULAR)
end

local function use_system_hyprlock()
	local file = io.open(SETTINGS_FILE, "r")
	if not file then
		return false
	end

	local content = file:read("*a")
	file:close()

	local value = content:match('"use_system_hyprlock"%s*:%s*(%a+)')
	return value == "true"
end

local function read_current_theme()
	local file = io.open(STATE_FILE, "r")
	if not file then
		return DEFAULT_THEME
	end

	local line = file:read("*l")
	file:close()

	local name = line and line:match("^%s*(.-)%s*$")
	if name and name:match("^[%w_-]+$") then
		return name
	end

	return DEFAULT_THEME
end

local function resolve_system_css(filename)
	local name = filename:gsub("%.css$", "")
	local theme = read_current_theme()
	local themed_dir = THEMES_DIR .. "/" .. theme .. "/system/" .. name .. "/style.css"
	if GLib.file_test(themed_dir, GLib.FileTest.IS_REGULAR) then
		return themed_dir
	end
	local themed_flat = THEMES_DIR .. "/" .. theme .. "/system/" .. filename
	if GLib.file_test(themed_flat, GLib.FileTest.IS_REGULAR) then
		return themed_flat
	end
	local def_dir = THEMES_DIR .. "/" .. DEFAULT_THEME .. "/system/" .. name .. "/style.css"
	if GLib.file_test(def_dir, GLib.FileTest.IS_REGULAR) then
		return def_dir
	end
	return THEMES_DIR .. "/" .. DEFAULT_THEME .. "/system/" .. filename
end

local function json_value(content, key)
	return content:match('"' .. key .. '"%s*:%s*"([^"]*)"')
end

local function hex_rgb(hex, fallback)
	if hex and hex:match("^#%x%x%x%x%x%x$") then
		return hex:sub(2):lower()
	end
	return fallback
end

local function sync_hyprlock_colors(hyprlock_dir)
	local wal_path = GLib.get_home_dir() .. "/.cache/wal/colors.json"
	local file = io.open(wal_path, "r")
	if not file then
		return
	end

	local content = file:read("*a")
	file:close()

	local wallpaper = json_value(content, "wallpaper")
	if not wallpaper or wallpaper == "" or not file_exists(wallpaper) then
		wallpaper = "screenshot"
	end

	local surface = hex_rgb(json_value(content, "color0"), "191112")
	local surface_container = hex_rgb(json_value(content, "color13"), "413738")
	local primary = hex_rgb(json_value(content, "color10"), "ffb2be")
	local on_surface = hex_rgb(json_value(content, "color15"), "f0dee0")
	local error_color = hex_rgb(json_value(content, "color1"), "f2b8b5")

	local colors_path = hyprlock_dir .. "/colors.conf"
	local out = io.open(colors_path, "w")
	if not out then
		return
	end

	out:write(string.format(
		"# Material 3 palette tokens (synced from ~/.cache/wal/colors.json)\n"
			.. "$m3_wallpaper = %s\n"
			.. "$m3_surface = rgb(%s)\n"
			.. "$m3_surface_container = rgba(%scc)\n"
			.. "$m3_primary = rgb(%s)\n"
			.. "$m3_on_surface = rgb(%s)\n"
			.. "$m3_on_surface_variant = rgba(%sb3)\n"
			.. "$m3_error = rgb(%s)\n",
		wallpaper,
		surface,
		surface_container,
		primary,
		on_surface,
		on_surface,
		error_color
	))
	out:close()
end

local function run_hyprlock_components(hyprlock_dir)
	local components_dir = hyprlock_dir .. "/components"
	if not GLib.file_test(components_dir, GLib.FileTest.IS_DIR) then
		return
	end

	-- One-shot parallel render: starts immediately without blocking hyprlock and exits when done
	local cmd = "sh -c 'for s in \"$1\"/*/main.lua; do [ -f \"$s\" ] && lua \"$s\" >/dev/null 2>&1 & done; wait' _ "
		.. string.format("%q", components_dir)
	GLib.spawn_command_line_async(cmd)
end

local function resolve_hyprlock_command()
	GLib.setenv("HYPCOOL_DIR", BASE_DIR, true)

	if use_system_hyprlock() then
		return "hyprlock"
	end

	local theme = read_current_theme()
	if theme ~= DEFAULT_THEME then
		local themed_dir = THEMES_DIR .. "/" .. theme .. "/hyprlock"
		local themed_conf = themed_dir .. "/hyprlock.conf"
		if file_exists(themed_conf) then
			sync_hyprlock_colors(themed_dir)
			run_hyprlock_components(themed_dir)
			return "hyprlock --config " .. string.format("%q", themed_conf)
		end
	end

	local default_dir = THEMES_DIR .. "/" .. DEFAULT_THEME .. "/hyprlock"
	local default_conf = default_dir .. "/hyprlock.conf"
	if file_exists(default_conf) then
		sync_hyprlock_colors(default_dir)
		run_hyprlock_components(default_dir)
		return "hyprlock --config " .. string.format("%q", default_conf)
	end

	return "hyprlock"
end

local BG = "#11111b"
local RING = "#29283b"
local CENTER = "#181825"
local ACCENT = "#cba6f7"
local TEXT = "#cdd6f4"
local MUTED = "#a6adc8"

local INNER_RADIUS = 105
local OUTER_RADIUS = 205

local POP_DISTANCE = 14
local GAP = 0.035

local TAU = math.pi * 2

-- ==========================================
-- MENU ITEMS
-- ==========================================

local ITEMS = {
	{
		name = "Lock",
		icon = "󰌾",
		command = resolve_hyprlock_command,
		color = "#89b4fa",
	},
	{
		name = "Sleep",
		icon = "󰒲",
		command = "systemctl suspend",
		color = "#94e2d5",
		confirm = true,
	},
	{
		name = "Logout",
		icon = "󰍃",
		command = "hyprctl dispatch exit",
		color = "#f9e2af",
	},
	{
		name = "Restart",
		icon = "󰜉",
		command = "systemctl reboot",
		color = "#fab387",
		confirm = true,
	},
	{
		name = "Power Off",
		icon = "󰐥",
		command = "systemctl poweroff",
		color = "#f38ba8",
		confirm = true,
	},
	{
		name = "Cancel",
		icon = "󰅖",
		command = nil,
		color = "#a6adc8",
	},
}

local COUNT = #ITEMS
local STEP = TAU / COUNT

-- ==========================================
-- HELPERS
-- ==========================================

local function set_color(cr, hex, alpha)
	local r = tonumber(hex:sub(2, 3), 16) / 255
	local g = tonumber(hex:sub(4, 5), 16) / 255
	local b = tonumber(hex:sub(6, 7), 16) / 255

	cr:set_source_rgba(r, g, b, alpha or 1)
end

local function draw_text(cr, value, x, y, size, hex)
	set_color(cr, hex)

	cr:select_font_face("JetBrainsMono Nerd Font", cairo.FontSlant.NORMAL, cairo.FontWeight.BOLD)

	cr:set_font_size(size)

	local ext = cr:text_extents(value)

	cr:move_to(x - ext.width / 2 - ext.x_bearing, y - ext.height / 2 - ext.y_bearing)

	cr:show_text(value)
end

local function normalize_angle(angle)
	return (angle + TAU) % TAU
end

local function distance(x1, y1, x2, y2)
	local dx = x1 - x2
	local dy = y1 - y2

	return math.sqrt(dx * dx + dy * dy)
end

-- ==========================================
-- WEDGE DRAWING
-- ==========================================

local function draw_wedge(cr, cx, cy, index, selected)
	cr:new_path()

	local angle = -math.pi / 2 + (index - 1) * STEP
	local offset = selected and POP_DISTANCE or 0

	local wx = cx + math.cos(angle) * offset
	local wy = cy + math.sin(angle) * offset

	local start_angle = angle - STEP / 2 + GAP
	local end_angle = angle + STEP / 2 - GAP

	cr:move_to(wx + math.cos(start_angle) * OUTER_RADIUS, wy + math.sin(start_angle) * OUTER_RADIUS)

	cr:arc(wx, wy, OUTER_RADIUS, start_angle, end_angle)

	-- Inner arc
	cr:line_to(wx + math.cos(end_angle) * INNER_RADIUS, wy + math.sin(end_angle) * INNER_RADIUS)

	cr:arc_negative(wx, wy, INNER_RADIUS, end_angle, start_angle)

	cr:close_path()

	-- No stroke: avoids unwanted connecting lines
	set_color(cr, selected and ITEMS[index].color or RING)
	cr:fill()

	-- Icon position
	local icon_radius = (INNER_RADIUS + OUTER_RADIUS) / 2

	local ix = wx + math.cos(angle) * icon_radius
	local iy = wy + math.sin(angle) * icon_radius

	draw_text(cr, ITEMS[index].icon, ix, iy, selected and 29 or 25, selected and BG or ITEMS[index].color)
end

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = APP_ID,
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local selected = 1
	local confirming = false
	local closing = false

	local cx, cy = 0, 0

	-- ======================================
	-- WINDOW
	-- ======================================

	-- Regular Gtk.Window, as in official example
	local window = Gtk.Window({
		application = application,
		title = "HyprCool Power Wheel",
		decorated = false,
		resizable = true,
	})

	-- ======================================
	-- TRANSPARENT GTK WINDOW
	-- ======================================
	local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
	local css = Gtk.CssProvider()
	local css_path = resolve_system_css("power-wheel.css")
	if file_exists(css_path) then
		local css_data = wal.load_css_with_global(css_path)
		css:load_from_data(css_data, #css_data)
		wal.watch_global_css(css, function()
			return resolve_system_css("power-wheel.css")
		end)
	end

	Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

	LayerShell.init_for_window(window)
	if not LayerShell.is_layer_window(window) then
		error("Layer Shell initialization failed. " .. "Check LD_PRELOAD and GTK initialization order.")
	end

	LayerShell.set_namespace(window, NAMESPACE)

	LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
	LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
	LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
	LayerShell.set_anchor(window, LayerShell.Edge.LEFT, true)
	LayerShell.set_anchor(window, LayerShell.Edge.RIGHT, true)
	LayerShell.set_exclusive_zone(window, -1)

	LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.EXCLUSIVE)

	local area = Gtk.DrawingArea({
		hexpand = true,
		vexpand = true,
	})

	area:set_halign(Gtk.Align.FILL)
	area:set_valign(Gtk.Align.FILL)

	window:set_child(area)

	-- ======================================
	-- DRAW MENU
	-- ======================================

	local function draw(widget, cr, width, height)
		cx = width / 2
		cy = height / 2
		set_color(cr, BG, 0.20)
		cr:paint()
		for i = 1, COUNT do
			draw_wedge(cr, cx, cy, i, selected == i)
		end

		cr:new_path()
		cr:arc(cx, cy, INNER_RADIUS - 5, 0, TAU)

		set_color(cr, CENTER)
		cr:fill()

		-- CENTER BORDER
		cr:new_path()
		cr:arc(cx, cy, INNER_RADIUS - 5, 0, TAU)

		cr:set_line_width(2)
		set_color(cr, ACCENT, 0.85)
		cr:stroke()

		-- CENTER CONTENT
		local item = ITEMS[selected]

		draw_text(cr, confirming and "󰅙" or "󰐥", cx, cy - 29, 36, ACCENT)
		draw_text(cr, confirming and "CONFIRM?" or item.name, cx, cy + 18, 16, TEXT)
	end

	area:set_draw_func(draw)

	local function redraw()
		area:queue_draw()
	end

	-- ======================================
	-- MOUSE SELECTION
	-- ======================================

	local function update_mouse(x, y)
		local dx = x - cx
		local dy = y - cy

		local radius = math.sqrt(dx * dx + dy * dy)

		-- Only select when mouse is on the ring
		if radius < INNER_RADIUS - 10 or radius > OUTER_RADIUS + POP_DISTANCE + 15 then
			return
		end

		local angle = math.atan(dy, dx)

		local normalized = normalize_angle(angle + math.pi / 2 + STEP / 2)

		local index = math.floor(normalized / STEP) + 1

		index = ((index - 1) % COUNT) + 1

		if index ~= selected then
			selected = index
			confirming = false

			redraw()
		end
	end

	local motion = Gtk.EventControllerMotion()

	motion.on_motion = function(_, x, y)
		update_mouse(x, y)
	end

	area:add_controller(motion)

	-- ======================================
	-- CLOSE MENU
	-- ======================================

	local function close_menu()
		if closing then
			return
		end

		closing = true

		application:quit()
	end

	-- ======================================
	-- EXECUTE ACTION
	-- ======================================

	local function activate_selected()
		local item = ITEMS[selected]

		if not item.command then
			close_menu()
			return
		end

		if item.confirm and not confirming then
			confirming = true
			redraw()

			return
		end

		close_menu()

		local command = type(item.command) == "function" and item.command() or item.command

		GLib.spawn_command_line_async(command)
	end

	-- ======================================
	-- KEYBOARD CONTROLS
	-- ======================================

	local keys = Gtk.EventControllerKey()

	keys.on_key_pressed = function(controller, keyval, keycode, state)
		-- Escape
		if keyval == Gdk.KEY_Escape then
			close_menu()
			return true
		end

		-- Next
		if keyval == Gdk.KEY_Tab or keyval == Gdk.KEY_Right or keyval == Gdk.KEY_Down then
			selected = (selected % COUNT) + 1

			confirming = false

			redraw()

			return true
		end

		-- Previous
		if keyval == Gdk.KEY_Left or keyval == Gdk.KEY_Up then
			selected = (selected - 2 + COUNT) % COUNT + 1

			confirming = false

			redraw()

			return true
		end

		-- Enter
		if keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter or keyval == Gdk.KEY_space then
			activate_selected()

			return true
		end

		return false
	end

	window:add_controller(keys)

	-- ======================================
	-- MOUSE CLICK
	-- ======================================

	local click = Gtk.GestureClick()

	click.on_released = function(_, n_press, x, y)
		local radius = distance(x, y, cx, cy)

		if radius < INNER_RADIUS - 10 then
			activate_selected()
			return
		end

		if radius > OUTER_RADIUS + POP_DISTANCE + 15 then
			close_menu()
			return
		end

		update_mouse(x, y)
		activate_selected()
	end

	area:add_controller(click)

	-- ======================================
	-- SHOW
	-- ======================================

	window:present()

	redraw()
end

return app:run(arg)
