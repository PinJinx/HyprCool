#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - WAYBAR THEME SWITCHER
-- GTK 4 + LuaGObject
-- ==========================================

local LG = require("LuaGObject")
local Gtk = LG.require("Gtk", "4.0")
local Gdk = LG.require("Gdk", "4.0")
local Gio = LG.Gio
local GLib = LG.GLib

-- ==========================================
-- PATHS
-- ==========================================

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

local THEMES_DIR = BASE_DIR .. "/themes"
local STATE_FILE = BASE_DIR .. "/.current-theme"
local LAUNCHER = BASE_DIR .. "/launch.sh"
local COMPONENTS_FILE = BASE_DIR .. "/scripts/components.json"

local DEFAULT_THEME = "cyberpunk"
local MASTER_THEME = "default"

-- ==========================================
-- THEME MANAGEMENT
-- ==========================================

local function valid_name(name)
	return name and name:match("^[%w_-]+$") ~= nil
end

local function theme_exists(name)
	if not valid_name(name) then
		return false
	end

	local dir = THEMES_DIR .. "/" .. name .. "/waybar"

	local config = io.open(dir .. "/modules.json", "r")
	local style = io.open(dir .. "/colors.css", "r")

	local valid = config ~= nil and style ~= nil

	if config then
		config:close()
	end
	if style then
		style:close()
	end

	return valid
end

-- ==========================================
-- CURRENT THEME
-- ==========================================

local function read_current()
	local file = io.open(STATE_FILE, "r")

	if file then
		local name = file:read("*l")
		file:close()

		if theme_exists(name) then
			return name
		end
	end

	return DEFAULT_THEME
end

local function save_current(name)
	if not theme_exists(name) then
		return false
	end

	local file = io.open(STATE_FILE .. ".tmp", "w")

	if not file then
		return false
	end

	file:write(name .. "\n")
	file:close()

	return os.rename(STATE_FILE .. ".tmp", STATE_FILE)
end

-- ==========================================
-- COMPONENTS.JSON GENERATION
-- ==========================================

local function json_string(value)
	value = value:gsub("\\", "\\\\")
	value = value:gsub('"', '\\"')
	value = value:gsub("\n", "\\n")
	value = value:gsub("\r", "\\r")
	value = value:gsub("\t", "\\t")

	return '"' .. value .. '"'
end

local function discover_master_components()
	local components = {}
	local directory = THEMES_DIR .. "/" .. MASTER_THEME .. "/components"

	if not GLib.file_test(directory, GLib.FileTest.IS_DIR) then
		return components
	end

	local command = "find "
		.. string.format("%q", directory)
		.. " -mindepth 1 -maxdepth 1 -type d -printf '%f\\n' 2>/dev/null"

	local pipe = io.popen(command)
	if not pipe then
		return components
	end

	for name in pipe:lines() do
		if valid_name(name) then
			table.insert(components, name)
		end
	end

	pipe:close()
	table.sort(components)

	return components
end

local function resolve_component_script(name, theme)
	if theme ~= MASTER_THEME then
		local selected = THEMES_DIR .. "/" .. theme .. "/components/" .. name .. "/main.lua"
		if GLib.file_test(selected, GLib.FileTest.IS_REGULAR) then
			return selected
		end
	end

	local fallback = THEMES_DIR .. "/" .. MASTER_THEME .. "/components/" .. name .. "/main.lua"
	if GLib.file_test(fallback, GLib.FileTest.IS_REGULAR) then
		return fallback
	end

	return nil
end

local function generate_components_json(theme)
	local components = discover_master_components()
	local entries = {}

	if #components == 0 then
		return false
	end

	for _, name in ipairs(components) do
		local script = resolve_component_script(name, theme)
		if script then
			local relative_path = script:sub(#BASE_DIR + 2)
			local entry = "  "
				.. json_string(name)
				.. ": {\n"
				.. '    "enabled": true,\n'
				.. '    "script": '
				.. json_string(relative_path)
				.. "\n"
				.. "  }"
			table.insert(entries, entry)
		end
	end

	local json = "{\n" .. table.concat(entries, ",\n") .. "\n}\n"

	GLib.mkdir_with_parents(BASE_DIR .. "/scripts", 493)

	local temp = COMPONENTS_FILE .. ".tmp"
	local file = io.open(temp, "w")
	if not file then
		return false
	end

	file:write(json)
	file:close()

	if not os.rename(temp, COMPONENTS_FILE) then
		os.remove(temp)
		return false
	end

	return true
end

-- ==========================================
-- DISCOVER THEMES
-- ==========================================

local function discover_themes()
	local themes = {}

	local command = "find " .. string.format("%q", THEMES_DIR) .. " -mindepth 1 -maxdepth 1 -type d -printf '%f\\n'"

	local pipe = io.popen(command)

	if not pipe then
		return themes
	end

	for name in pipe:lines() do
		if theme_exists(name) then
			table.insert(themes, name)
		end
	end

	pipe:close()
	table.sort(themes)

	return themes
end

-- ==========================================
-- GTK CSS
-- ==========================================

local function resolve_system_css(filename)
	local name = filename:gsub("%.css$", "")
	local theme = read_current()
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

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")

local css_provider = Gtk.CssProvider()
local css_path = resolve_system_css("themeswitcher.css")
if GLib.file_test(css_path, GLib.FileTest.IS_REGULAR) then
	local css_data = wal.load_css_with_global(css_path)
	css_provider:load_from_data(css_data, #css_data)
	wal.watch_global_css(css_provider, function()
		return resolve_system_css("themeswitcher.css")
	end)
end

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprland.manager.waybar",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local current_theme = read_current()
	local selected_theme = current_theme

	-- Window
	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Waybar Theme Manager",
		default_width = 440,
		default_height = 520,
		resizable = false,
		decorated = false,
	})
	window:add_css_class("ts-window")

	-- CSS provider
	local display = Gdk.Display.get_default()

	Gtk.StyleContext.add_provider_for_display(display, css_provider, Gtk.STYLE_PROVIDER_PRIORITY_USER)

	-- Main card
	local main = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 14,
	})
	main:add_css_class("ts-card")

	window:set_child(main)

	-- Header
	local header = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
	})
	header:add_css_class("ts-header")

	local emblem = Gtk.Label({
		label = "󰏘",
		valign = Gtk.Align.CENTER,
	})
	emblem:add_css_class("ts-emblem")

	local header_text = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})

	local title = Gtk.Label({
		label = "Waybar Themes",
		xalign = 0,
	})
	title:add_css_class("ts-title")

	local subtitle = Gtk.Label({
		label = "Choose the look of your status bar",
		xalign = 0,
	})
	subtitle:add_css_class("ts-subtitle")

	header_text:append(title)
	header_text:append(subtitle)

	local close_btn = Gtk.Button({
		label = "󰅖",
		tooltip_text = "Close (Esc)",
		focusable = false,
		valign = Gtk.Align.CENTER,
		css_classes = { "ts-close-btn" },
	})
	close_btn.on_clicked = function()
		window:close()
	end

	header:append(emblem)
	header:append(header_text)
	header:append(close_btn)
	main:append(header)

	-- Theme list
	local scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	scroll:add_css_class("ts-scroll")

	main:append(scroll)

	local list = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 8,
	})

	scroll:set_child(list)

	-- Status
	local status = Gtk.Label({
		label = "Select a theme and press Apply",
		xalign = 0,
	})

	status:add_css_class("ts-status")

	local cards = {}

	-- ======================================
	-- REFRESH SELECTION
	-- ======================================

	local function refresh_selection()
		for name, item in pairs(cards) do
			local is_selected = name == selected_theme
			local is_current = name == current_theme

			if is_selected then
				item.button:add_css_class("ts-theme-selected")
				item.badge:set_label("󰄬")
				item.indicator:set_label(is_current and "ACTIVE" or "SELECTED")
				item.indicator:set_visible(true)
			else
				item.button:remove_css_class("ts-theme-selected")
				item.badge:set_label("󰏘")
				if is_current then
					item.indicator:set_label("ACTIVE")
					item.indicator:set_visible(true)
				else
					item.indicator:set_label("")
					item.indicator:set_visible(false)
				end
			end
		end
	end

	-- ======================================
	-- DISCOVER THEMES
	-- ======================================

	local themes = discover_themes()

	if #themes == 0 then
		local empty = Gtk.Label({
			label = "No themes found.\nAdd a folder containing waybar/modules.json and waybar/colors.css.",
			wrap = true,
		})
		empty:add_css_class("ts-subtitle")

		list:append(empty)
	end

	for _, name in ipairs(themes) do
		local card = Gtk.Button({
			css_classes = { "ts-theme-card" },
			focusable = false,
			hexpand = true,
		})

		local content = Gtk.Box({
			orientation = Gtk.Orientation.HORIZONTAL,
			spacing = 12,
		})

		local badge = Gtk.Label({
			label = "󰏘",
			valign = Gtk.Align.CENTER,
			halign = Gtk.Align.CENTER,
		})
		badge:add_css_class("ts-badge")

		local details = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 2,
			hexpand = true,
			valign = Gtk.Align.CENTER,
		})

		local theme_name = Gtk.Label({
			label = name,
			xalign = 0,
		})

		theme_name:add_css_class("ts-theme-name")

		local description = Gtk.Label({
			label = name == current_theme and "Currently active" or "Waybar configuration",
			xalign = 0,
		})

		description:add_css_class("ts-theme-desc")

		local indicator = Gtk.Label({
			label = "",
			xalign = 1,
			valign = Gtk.Align.CENTER,
		})

		indicator:add_css_class("ts-pill")

		details:append(theme_name)
		details:append(description)

		content:append(badge)
		content:append(details)
		content:append(indicator)

		card:set_child(content)

		cards[name] = {
			button = card,
			badge = badge,
			indicator = indicator,
		}

		card.on_clicked = function()
			selected_theme = name
			refresh_selection()
			status.label = "Selected: " .. name
		end

		list:append(card)
	end

	refresh_selection()

	-- ======================================
	-- APPLY BUTTON
	-- ======================================

	local footer = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
	})
	footer:add_css_class("ts-footer")
	status:set_hexpand(true)
	status:set_valign(Gtk.Align.CENTER)

	local apply = Gtk.Button({
		label = "Apply Theme",
		focusable = false,
		css_classes = { "ts-apply-btn" },
	})

	footer:append(status)
	footer:append(apply)
	main:append(footer)

	local function apply_selected()
		if not theme_exists(selected_theme) then
			status.label = "Theme files are missing."
			return
		end

		if not generate_components_json(selected_theme) then
			status.label = "Could not update components.json."
			return
		end

		if not save_current(selected_theme) then
			status.label = "Could not save selected theme."
			return
		end

		local file = io.open(LAUNCHER, "r")

		if not file then
			status.label = "HyprCool launcher not found."
			return
		end

		file:close()

		current_theme = selected_theme
		refresh_selection()

		local runtime_dir = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
		local log_file = runtime_dir .. "/hyprcool-waybar.log"
		local command = "setsid -f bash "
			.. string.format("%q", LAUNCHER)
			.. " >"
			.. string.format("%q", log_file)
			.. " 2>&1 </dev/null"

		local ok = os.execute(command)
		if ok == true or ok == 0 then
			window:close()
		else
			status.label = "Failed to launch: " .. selected_theme
		end
	end

	apply.on_clicked = apply_selected

	local function ensure_selected_visible()
		local item = cards[selected_theme]
		if not item then
			return
		end
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			local adj = scroll:get_vadjustment()
			if not adj then
				return GLib.SOURCE_REMOVE
			end
			local ok, _, rect = pcall(function()
				return item.button:compute_bounds(list)
			end)
			if not ok or not rect then
				return GLib.SOURCE_REMOVE
			end
			local y = rect:get_y()
			local h = rect:get_height()
			local cur = adj:get_value()
			local page = adj:get_page_size()
			local pad = 10
			if y - pad < cur then
				adj:set_value(math.max(0, y - pad))
			elseif y + h + pad > cur + page then
				adj:set_value(math.min(math.max(0, adj:get_upper() - page), y + h + pad - page))
			end
			return GLib.SOURCE_REMOVE
		end)
	end

	local function step_selection(delta)
		if #themes == 0 then
			return
		end
		local idx = 1
		for i, name in ipairs(themes) do
			if name == selected_theme then
				idx = i
				break
			end
		end
		local next_idx = ((idx - 1 + delta) % #themes) + 1
		selected_theme = themes[next_idx]
		refresh_selection()
		status.label = "Selected: " .. selected_theme
		ensure_selected_visible()
	end

	-- Keyboard navigation (Up/Down/j/k, Enter to apply, Esc to close)
	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
	keys.on_key_pressed = function(_, keyval)
		if keyval == Gdk.KEY_Escape then
			window:close()
			return true
		elseif keyval == Gdk.KEY_Down or keyval == Gdk.KEY_j then
			step_selection(1)
			return true
		elseif keyval == Gdk.KEY_Up or keyval == Gdk.KEY_k then
			step_selection(-1)
			return true
		elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
			apply_selected()
			return true
		end
		return false
	end
	window:add_controller(keys)

	window:present()
end

return app:run({})
