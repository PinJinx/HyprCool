#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 EXPRESSIVE WI-FI
-- GTK 4 + LuaGObject (+ optional Gtk4LayerShell)
-- ==========================================

local LG = require("LuaGObject")

local has_layer_shell, LayerShell = pcall(LG.require, "Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local Gdk = LG.require("Gdk", "4.0")
local Pango = LG.require("Pango", "1.0")
local Gio = LG.Gio
local GLib = LG.GLib
local has_glib_unix, GLibUnix = pcall(LG.require, "GLibUnix", "2.0")

local start_hidden = false
if arg then
	for _, a in ipairs(arg) do
		if a == "--hidden" then
			start_hidden = true
			break
		end
	end
end

-- ==========================================
-- HELPERS: ASYNC SUBPROCESS & NMCLI
-- ==========================================

local function run_async(argv, callback)
	local proc, err = Gio.Subprocess.new(
		argv,
		Gio.SubprocessFlags.STDOUT_PIPE + Gio.SubprocessFlags.STDERR_PIPE
	)
	if not proc then
		if callback then
			callback(false, "", tostring(err or "Failed to spawn process"))
		end
		return
	end

	proc:communicate_utf8_async(nil, nil, function(p, res)
		local stdout, stderr = p:communicate_utf8_finish(res)
		local ok = p:get_successful()
		if callback then
			callback(ok, stdout or "", stderr or "")
		end
	end)
end

local function split_nmcli_line(line)
	local fields = {}
	local cur = {}
	local i = 1
	local len = #line

	while i <= len do
		local ch = line:sub(i, i)
		if ch == "\\" and i < len and line:sub(i + 1, i + 1) == ":" then
			table.insert(cur, ":")
			i = i + 2
		elseif ch == ":" then
			table.insert(fields, table.concat(cur))
			cur = {}
			i = i + 1
		else
			table.insert(cur, ch)
			i = i + 1
		end
	end

	table.insert(fields, table.concat(cur))
	return fields
end

local function signal_icon(signal)
	if signal >= 75 then
		return "󰤨"
	elseif signal >= 50 then
		return "󰤥"
	elseif signal >= 25 then
		return "󰤢"
	else
		return "󰤟"
	end
end

local function is_secured(security)
	return security ~= nil and security ~= "" and security ~= "--"
end

local function clear_box(box)
	local child = box:get_first_child()
	while child do
		local next_child = child:get_next_sibling()
		box:remove(child)
		child = next_child
	end
end

local function apply_group_radius(widget, idx, total)
	if total <= 1 then
		widget:add_css_class("group-single")
	elseif idx == 1 then
		widget:add_css_class("group-first")
	elseif idx == total then
		widget:add_css_class("group-last")
	else
		widget:add_css_class("group-mid")
	end
end

-- ==========================================
-- WALLPAPER ACCENT & MATERIAL 3 PALETTE
-- ==========================================

local function valid_hex(hex, fallback)
	if hex and hex:match("^#%x%x%x%x%x%x$") then
		return hex:lower()
	end
	return fallback
end

local function hex_to_rgb(hex)
	local h = hex:gsub("#", "")
	return tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16)
end

local function rgba_str(hex, alpha)
	local r, g, b = hex_to_rgb(hex)
	return string.format("rgba(%d, %d, %d, %.2f)", r, g, b, alpha)
end

local function mix_hex(hex1, hex2, t)
	local r1, g1, b1 = hex_to_rgb(hex1)
	local r2, g2, b2 = hex_to_rgb(hex2)
	local r = math.floor(r1 + (r2 - r1) * t + 0.5)
	local g = math.floor(g1 + (g2 - g1) * t + 0.5)
	local b = math.floor(b1 + (b2 - b1) * t + 0.5)
	return string.format("#%02x%02x%02x", r, g, b)
end

local function contrast_on(hex, dark_fallback)
	local r, g, b = hex_to_rgb(hex)
	local lum = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
	if lum > 0.52 then
		return mix_hex(dark_fallback, "#000000", 0.35)
	end
	return "#f5f2f7"
end

local function load_wal_palette()
	local palette = {
		surface = "#141218",
		surface_container = "#2b2930",
		primary = "#d0bcff",
		on_surface = "#e6e0e9",
		error = "#f2b8b5",
	}

	local wal_path = GLib.get_home_dir() .. "/.cache/wal/colors.json"
	local file = io.open(wal_path, "r")
	if not file then
		return palette
	end

	local content = file:read("*a")
	file:close()

	local function json_val(key)
		return content:match('"' .. key .. '"%s*:%s*"([^"]*)"')
	end

	palette.surface = valid_hex(json_val("color0"), palette.surface)
	palette.surface_container = valid_hex(json_val("color13"), palette.surface_container)
	palette.primary = valid_hex(json_val("color10"), palette.primary)
	palette.on_surface = valid_hex(json_val("color15"), palette.on_surface)
	palette.error = valid_hex(json_val("color1"), palette.error)

	return palette
end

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
local STATE_FILE = BASE_DIR .. "/.current-theme"
local THEMES_DIR = BASE_DIR .. "/themes"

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

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("wifi.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("wifi.css")
end)

-- ==========================================
-- APPLICATION
-- ==========================================

local app = Gtk.Application({
	application_id = "io.hyprcool.wifi",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local wifi_enabled = true
	local networks = {}
	local available_networks = {}
	local active_network = nil
	local saved_profiles = {}
	local selected_idx = 1
	local prev_selected_idx = 0
	local row_widgets = {}
	local pending_auth_ssid = nil
	local shift_combo_used = false
	local busy = false
	local current_view = "main" -- "main" | "details" | "share" | "saved" | "add"
	local reload_seq = 0
	local last_list_sig = nil
	local optimistic_mode = nil -- "connected" | "disconnected" | nil
	local optimistic_ssid = nil
	local optimistic_until = 0

	-- ======================================
	-- WINDOW & LAYER SHELL
	-- ======================================

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Wi-Fi",
		resizable = true,
		decorated = false,
	})

	window:add_css_class("wifi-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-wifi")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
			LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
			LayerShell.set_anchor(window, LayerShell.Edge.LEFT, true)
			LayerShell.set_anchor(window, LayerShell.Edge.RIGHT, true)
			LayerShell.set_exclusive_zone(window, -1)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.EXCLUSIVE)
		end
	end

	-- ======================================
	-- OUTER CARD & TOP APP BAR
	-- ======================================

	local backdrop = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		hexpand = true,
		vexpand = true,
	})

	local card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
		width_request = 430,
		height_request = 680,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	card:add_css_class("wifi-card")
	backdrop:append(card)
	window:set_child(backdrop)

	local hide_window
	local outside_click = Gtk.GestureClick()
	outside_click.on_pressed = function(_, _, x, y)
		local picked = backdrop:pick(x, y, Gtk.PickFlags.DEFAULT)
		if not picked or (picked ~= card and not picked:is_ancestor(card)) then
			hide_window()
		end
	end
	backdrop:add_controller(outside_click)

	local top_bar = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
	})

	local back_btn = Gtk.Button({
		label = "󰁍",
		css_classes = { "app-icon-btn" },
		tooltip_text = "Close (Esc)",
		valign = Gtk.Align.CENTER,
		focusable = false,
	})

	-- local app_title = Gtk.Label({
	-- 	label = "Wi-Fi",
	-- 	xalign = 0,
	-- 	hexpand = true,
	-- 	valign = Gtk.Align.CENTER,
	-- })
	-- app_title:add_css_class("app-title")

	local rescan_btn = Gtk.Button({
		label = "󰑐",
		css_classes = { "app-icon-btn", "tonal" },
		tooltip_text = "Rescan (R)",
		valign = Gtk.Align.CENTER,
		focusable = false,
	})

	-- top_bar:append(back_btn)
	-- top_bar:append(app_title)
	-- top_bar:append(rescan_btn)
	-- card:append(top_bar)

	-- ======================================
	-- VIEW STACK
	-- ======================================

	local stack = Gtk.Stack({
		vexpand = true,
		transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT,
		transition_duration = 180,
	})
	card:append(stack)

	-- --------------------------------------
	-- MAIN VIEW
	-- --------------------------------------
	local main_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(main_view, "main")

	-- Master "Use Wi-Fi" Pill
	local master_btn = Gtk.Button({
		css_classes = { "master-pill", "master-on" },
		hexpand = true,
		focusable = false,
		tooltip_text = "Toggle Wi-Fi (W)",
	})

	local master_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
	})

	local master_icon = Gtk.Label({ label = "󰤨", valign = Gtk.Align.CENTER })
	master_icon:add_css_class("master-circle")

	local master_text = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})

	local master_title = Gtk.Label({ label = "Use Wi-Fi", xalign = 0 })
	master_title:add_css_class("master-title")

	local master_sub = Gtk.Label({
		label = "Loading networks...",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
	})
	master_sub:add_css_class("master-sub")

	master_text:append(master_title)
	master_text:append(master_sub)

	local switch_track = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		hexpand = false,
		halign = Gtk.Align.END,
		valign = Gtk.Align.CENTER,
		width_request = 52,
		height_request = 30,
	})
	switch_track:add_css_class("m3-switch-track")

	local switch_thumb = Gtk.Label({
		label = "󰄬",
		halign = Gtk.Align.START,
		valign = Gtk.Align.CENTER,
		margin_start = 22,
	})
	switch_thumb:add_css_class("m3-switch-thumb")
	switch_track:append(switch_thumb)

	master_row:append(master_icon)
	master_row:append(master_text)
	master_row:append(switch_track)
	master_btn:set_child(master_row)
	main_view:append(master_btn)

	-- Connected Network Hero Card
	local hero_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
		visible = false,
	})
	hero_card:add_css_class("hero-card")

	local hero_top = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
	})

	local hero_icon = Gtk.Label({ label = "󰤨", valign = Gtk.Align.CENTER })
	hero_icon:add_css_class("hero-icon-circle")

	local hero_info = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})

	local hero_ssid = Gtk.Label({
		label = "",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
	})
	hero_ssid:add_css_class("hero-ssid")

	local hero_meta = Gtk.Label({ label = "", xalign = 0 })
	hero_meta:add_css_class("hero-meta")

	hero_info:append(hero_ssid)
	hero_info:append(hero_meta)

	local hero_auto_btn = Gtk.Button({
		label = "Auto",
		css_classes = { "badge-auto" },
		valign = Gtk.Align.CENTER,
		focusable = false,
		tooltip_text = "Toggle auto-connect",
	})

	local hero_conn_badge = Gtk.Label({
		label = "Connected",
		valign = Gtk.Align.CENTER,
	})
	hero_conn_badge:add_css_class("badge-connected")

	hero_top:append(hero_icon)
	hero_top:append(hero_info)
	hero_top:append(hero_auto_btn)
	hero_top:append(hero_conn_badge)

	local hero_divider = Gtk.Box()
	hero_divider:add_css_class("hero-divider")

	local hero_actions = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
		homogeneous = true,
	})

	local share_btn = Gtk.Button({
		css_classes = { "hero-action-btn" },
		focusable = false,
	})
	local share_box = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 6,
		halign = Gtk.Align.CENTER,
	})
	local share_ic = Gtk.Label({ label = "󰐲" })
	share_ic:add_css_class("hero-action-icon")
	share_box:append(share_ic)
	share_box:append(Gtk.Label({ label = "Share" }))
	share_btn:set_child(share_box)

	local details_btn = Gtk.Button({
		css_classes = { "hero-action-btn" },
		focusable = false,
	})
	local details_box = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 6,
		halign = Gtk.Align.CENTER,
	})
	local details_ic = Gtk.Label({ label = "󰒓" })
	details_ic:add_css_class("hero-action-icon")
	details_box:append(details_ic)
	details_box:append(Gtk.Label({ label = "Details" }))
	details_btn:set_child(details_box)

	hero_actions:append(share_btn)
	hero_actions:append(details_btn)

	hero_card:append(hero_top)
	hero_card:append(hero_divider)
	hero_card:append(hero_actions)
	main_view:append(hero_card)

	-- Section Header: Available networks
	local avail_header = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	local avail_title = Gtk.Label({ label = "Available networks", xalign = 0, hexpand = true })
	avail_title:add_css_class("section-title")
	local avail_count = Gtk.Label({ label = "", xalign = 1 })
	avail_count:add_css_class("section-count")
	avail_header:append(avail_title)
	avail_header:append(avail_count)
	main_view:append(avail_header)

	-- Scrollable Grouped Network List
	local scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	local list_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
	})
	scroll:set_child(list_box)
	main_view:append(scroll)

	-- Inline Password Prompt
	local auth_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 8,
		visible = false,
	})
	auth_box:add_css_class("auth-box")

	local auth_title = Gtk.Label({ label = "Enter password", xalign = 0 })
	auth_title:add_css_class("auth-title")

	local auth_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})

	local pass_entry = Gtk.PasswordEntry({
		hexpand = true,
		show_peek_icon = true,
		placeholder_text = "Network password...",
	})
	pass_entry:add_css_class("auth-entry")

	local auth_connect_btn = Gtk.Button({
		label = "Connect",
		css_classes = { "pill-primary" },
	})

	local auth_cancel_btn = Gtk.Button({
		label = "Cancel",
		css_classes = { "pill-tonal" },
	})

	auth_row:append(pass_entry)
	auth_row:append(auth_connect_btn)
	auth_row:append(auth_cancel_btn)
	auth_box:append(auth_title)
	auth_box:append(auth_row)
	main_view:append(auth_box)

	-- Bottom Utility Row (Add network / Saved networks side-by-side)
	local util_group = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
		homogeneous = true,
	})

	local add_net_btn = Gtk.Button({
		css_classes = { "group-row", "util-pill" },
		hexpand = true,
		focusable = false,
	})
	local add_net_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
		halign = Gtk.Align.CENTER,
	})
	local add_ic = Gtk.Label({ label = "󰐕" })
	add_ic:add_css_class("util-icon")
	local add_lbl = Gtk.Label({ label = "Add network" })
	add_lbl:add_css_class("net-ssid")
	add_net_row:append(add_ic)
	add_net_row:append(add_lbl)
	add_net_btn:set_child(add_net_row)

	local saved_net_btn = Gtk.Button({
		css_classes = { "group-row", "util-pill" },
		hexpand = true,
		focusable = false,
	})
	local saved_net_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
		halign = Gtk.Align.CENTER,
	})
	local saved_ic = Gtk.Label({ label = "󰌘" })
	saved_ic:add_css_class("util-icon")
	local saved_lbl = Gtk.Label({ label = "Saved (0)" })
	saved_lbl:add_css_class("net-ssid")
	saved_net_row:append(saved_ic)
	saved_net_row:append(saved_lbl)
	saved_net_btn:set_child(saved_net_row)

	util_group:append(add_net_btn)
	util_group:append(saved_net_btn)
	main_view:append(util_group)

	-- --------------------------------------
	-- DETAILS SUB-VIEW
	-- --------------------------------------
	local details_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(details_view, "details")

	local details_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 6,
	})
	details_card:add_css_class("sub-card")
	details_view:append(details_card)

	local details_actions = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
		homogeneous = true,
	})
	local disconnect_btn = Gtk.Button({ label = "Disconnect", css_classes = { "pill-tonal" }, focusable = false })
	local forget_btn = Gtk.Button({ label = "Forget", css_classes = { "pill-danger" }, focusable = false })
	details_actions:append(disconnect_btn)
	details_actions:append(forget_btn)
	details_view:append(details_actions)

	-- --------------------------------------
	-- SHARE SUB-VIEW
	-- --------------------------------------
	local share_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(share_view, "share")

	local share_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
	})
	share_card:add_css_class("sub-card")
	share_view:append(share_card)

	-- --------------------------------------
	-- SAVED NETWORKS SUB-VIEW
	-- --------------------------------------
	local saved_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
	})
	stack:add_named(saved_view, "saved")

	local saved_scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	local saved_list_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
	})
	saved_scroll:set_child(saved_list_box)
	saved_view:append(saved_scroll)

	-- --------------------------------------
	-- ADD NETWORK SUB-VIEW
	-- --------------------------------------
	local add_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(add_view, "add")

	local add_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
	})
	add_card:add_css_class("sub-card")

	local add_ssid_entry = Gtk.Entry({ placeholder_text = "Network name (SSID)" })
	add_ssid_entry:add_css_class("auth-entry")
	local add_pass_entry = Gtk.PasswordEntry({
		show_peek_icon = true,
		placeholder_text = "Password (leave empty if Open)",
	})
	add_pass_entry:add_css_class("auth-entry")

	local add_btn_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
	local add_connect_btn = Gtk.Button({ label = "Connect", css_classes = { "pill-primary" }, hexpand = true })
	local add_cancel_btn = Gtk.Button({ label = "Cancel", css_classes = { "pill-tonal" } })
	add_btn_row:append(add_connect_btn)
	add_btn_row:append(add_cancel_btn)

	add_card:append(Gtk.Label({ label = "Hidden or new network", xalign = 0, css_classes = { "auth-title" } }))
	add_card:append(add_ssid_entry)
	add_card:append(add_pass_entry)
	add_card:append(add_btn_row)
	add_view:append(add_card)

	-- ======================================
	-- VIEW & UI HELPERS
	-- ======================================

	local function set_status()
	end

	local function switch_view(name, title_text)
		current_view = name
		stack:set_visible_child_name(name)
		if app_title then
			app_title:set_label(title_text or "Wi-Fi")
		end
		if rescan_btn then
			rescan_btn:set_visible(name == "main")
		end
		if back_btn then
			back_btn:set_tooltip_text(name == "main" and "Close (Esc)" or "Back (Esc)")
		end
		if name == "main" then
			window:set_focus(nil)
		end
	end

	local function update_master_ui()
		if wifi_enabled then
			master_btn:add_css_class("master-on")
			master_icon:set_label("󰤨")
			switch_thumb:set_label("󰄬")
			switch_thumb:set_margin_start(22)
			if active_network then
				master_sub:set_label("Connected to " .. active_network.ssid)
			else
				master_sub:set_label("Wi-Fi is on")
			end
		else
			master_btn:remove_css_class("master-on")
			master_icon:set_label("󰤭")
			switch_thumb:set_label("")
			switch_thumb:set_margin_start(0)
			master_sub:set_label("Wi-Fi is off")
		end
	end

	local function ensure_selected_visible()
		local widget = row_widgets[selected_idx]
		if not widget then
			return
		end
		local adj = scroll:get_vadjustment()
		if not adj then
			return
		end
		local ok, alloc = pcall(function()
			return widget:get_allocation()
		end)
		if not ok or not alloc then
			return
		end
		local y = alloc.y
		local h = alloc.height
		local page_start = adj:get_value()
		local page_size = adj:get_page_size()
		if y < page_start then
			adj:set_value(y)
		elseif y + h > page_start + page_size then
			adj:set_value(y + h - page_size)
		end
	end

	local function refresh_selection()
		if prev_selected_idx > 0 and row_widgets[prev_selected_idx] then
			row_widgets[prev_selected_idx]:remove_css_class("net-selected")
		end
		if row_widgets[selected_idx] then
			row_widgets[selected_idx]:add_css_class("net-selected")
		end
		prev_selected_idx = selected_idx
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			ensure_selected_visible()
			return GLib.SOURCE_REMOVE
		end)
	end

	local function hide_auth()
		pending_auth_ssid = nil
		pass_entry:set_text("")
		auth_box:set_visible(false)
		window:set_focus(nil)
	end

	local function show_auth(ssid)
		pending_auth_ssid = ssid
		auth_title:set_label("Password for " .. ssid)
		pass_entry:set_text("")
		auth_box:set_visible(true)
		pass_entry:grab_focus()
	end

	-- ======================================
	-- ACTIONS
	-- ======================================

	local reload_all -- forward declaration
	local rebuild_list -- forward declaration

	local function apply_optimistic_connect(net)
		optimistic_mode = "connected"
		optimistic_ssid = net.ssid
		optimistic_until = os.time() + 2
		last_list_sig = nil

		if active_network and active_network.ssid ~= net.ssid then
			active_network.active = false
			table.insert(available_networks, 1, active_network)
		end

		local updated = {}
		for _, item in ipairs(available_networks) do
			if item.ssid ~= net.ssid then
				table.insert(updated, item)
			end
		end
		available_networks = updated

		net.active = true
		net.saved = true
		net.saved_name = net.saved_name or net.ssid
		net.signal = net.signal or 100
		net.security = net.security or ""
		active_network = net
		rebuild_list()
	end

	local function apply_optimistic_disconnect(target_net)
		optimistic_mode = "disconnected"
		optimistic_ssid = target_net and target_net.ssid or nil
		optimistic_until = os.time() + 2
		last_list_sig = nil

		if active_network then
			active_network.active = false
			table.insert(available_networks, 1, active_network)
			active_network = nil
		end
		rebuild_list()
	end

	local function connect_to_network(net, password)
		if not wifi_enabled or not net or busy then
			return
		end
		busy = true
		set_status("Connecting to " .. net.ssid .. "...", false)

		local argv
		if password and password ~= "" then
			argv = { "nmcli", "dev", "wifi", "connect", net.ssid, "password", password }
		elseif net.saved then
			argv = { "nmcli", "connection", "up", net.saved_name }
		else
			argv = { "nmcli", "dev", "wifi", "connect", net.ssid }
		end

		run_async(argv, function(ok, _, stderr)
			busy = false
			if ok then
				hide_auth()
				set_status("Connected to " .. net.ssid, false)
				switch_view("main", "Wi-Fi")
				apply_optimistic_connect(net)
				reload_all(false)
				GLib.timeout_add(GLib.PRIORITY_DEFAULT, 900, function()
					reload_all(false)
					return GLib.SOURCE_REMOVE
				end)
			else
				local err_msg = stderr:match("^%s*(.-)%s*$")
				if err_msg == "" then
					err_msg = "Connection failed"
				end
				set_status(err_msg, true)
				if is_secured(net.security) and (not password or password == "") then
					show_auth(net.ssid)
				end
			end
		end)
	end

	local function activate_network(net)
		if not wifi_enabled or not net or busy then
			return
		end
		if net.saved or not is_secured(net.security) then
			connect_to_network(net, nil)
		else
			show_auth(net.ssid)
		end
	end

	local function toggle_autoconnect(net)
		if not net then
			return
		end
		if not net.saved then
			set_status("Connect to " .. net.ssid .. " first to set auto-connect", true)
			return
		end

		local next_val = net.autoconnect and "no" or "yes"
		run_async({ "nmcli", "connection", "modify", net.saved_name, "connection.autoconnect", next_val }, function(ok)
			if ok then
				net.autoconnect = (next_val == "yes")
				set_status(
					net.ssid .. ": auto-connect " .. (net.autoconnect and "enabled" or "disabled"),
					false
				)
				reload_all(false)
			else
				set_status("Could not update auto-connect for " .. net.ssid, true)
			end
		end)
	end

	local function toggle_wifi_radio()
		if busy then
			return
		end
		local target = wifi_enabled and "off" or "on"
		hide_auth()
		set_status("Turning Wi-Fi " .. target .. "...", false)

		run_async({ "nmcli", "radio", "wifi", target }, function(ok)
			if ok then
				wifi_enabled = (target == "on")
				update_master_ui()
				reload_all(target == "on")
			else
				set_status("Failed to toggle Wi-Fi", true)
			end
		end)
	end

	-- ======================================
	-- SUB-VIEW BUILDERS (DETAILS / SHARE / SAVED)
	-- ======================================

	local function add_kv(container, key, val)
		local row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
		row:add_css_class("kv-row")
		local k_lbl = Gtk.Label({ label = key, xalign = 0, hexpand = true })
		k_lbl:add_css_class("kv-key")
		local v_lbl = Gtk.Label({ label = val ~= "" and val or "—", xalign = 1, ellipsize = Pango.EllipsizeMode.END })
		v_lbl:add_css_class("kv-val")
		row:append(k_lbl)
		row:append(v_lbl)
		container:append(row)
	end

	local details_target = nil

	local function open_details(target_net)
		local net = target_net or active_network
		if not net then
			return
		end
		details_target = net
		clear_box(details_card)
		add_kv(details_card, "Network", net.ssid)
		add_kv(details_card, "Signal", net.signal .. "%")
		add_kv(details_card, "Security", is_secured(net.security) and net.security or "Open")
		add_kv(details_card, "Status", net.active and "Connected" or (net.saved and "Saved" or "Available"))
		if net.saved then
			add_kv(details_card, "Auto-connect", net.autoconnect and "Enabled" or "Manual")
		end

		disconnect_btn:set_label(net.active and "Disconnect" or "Connect")
		forget_btn:set_visible(net.saved)
		switch_view("details", "Network details")

		if net.active then
			run_async(
				{ "nmcli", "-t", "-f", "GENERAL.DEVICE,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "dev", "show" },
				function(ok, out)
					if not ok then
						return
					end
					local ip, gw, dns, dev = "", "", "", ""
					for line in out:gmatch("[^\r\n]+") do
						local k, v = line:match("^([^:]+):(.*)$")
						if k == "GENERAL.DEVICE" and v ~= "" and v ~= "lo" then
							if dev == "" then
								dev = v
							end
						elseif k and k:match("^IP4%.ADDRESS") and ip == "" then
							ip = v
						elseif k and k:match("^IP4%.GATEWAY") and gw == "" then
							gw = v
						elseif k and k:match("^IP4%.DNS") and dns == "" then
							dns = v
						end
					end
					if ip ~= "" then
						add_kv(details_card, "IPv4 Address", ip)
					end
					if gw ~= "" then
						add_kv(details_card, "Gateway", gw)
					end
					if dns ~= "" then
						add_kv(details_card, "DNS", dns)
					end
				end
			)
		end
	end

	local function escape_qr_field(s)
		return (s or ""):gsub("([\\;,:\"])", "\\%1")
	end

	local function open_share()
		if not active_network then
			return
		end
		local target = active_network
		clear_box(share_card)
		add_kv(share_card, "SSID", target.ssid)
		local secured = is_secured(target.security)
		add_kv(share_card, "Security", secured and target.security or "Open")
		local pw_lbl = Gtk.Label({
			label = secured and "Fetching credentials..." or "Password: None (Open network)",
			xalign = 0,
			selectable = true,
			wrap = true,
		})
		pw_lbl:add_css_class(secured and "kv-key" or "kv-val")
		share_card:append(pw_lbl)
		switch_view("share", "Share Wi-Fi")

		local function show_qr(qr_str)
			local qr_path = "/tmp/hyprcool-wifi-qr.png"
			run_async({ "qrencode", "-t", "PNG", "-o", qr_path, "-s", "6", "-m", "2", qr_str }, function(q_ok, _, q_err)
				if q_ok and GLib.file_test(qr_path, GLib.FileTest.EXISTS) then
					local qr_wrap = Gtk.Box({
						halign = Gtk.Align.CENTER,
						valign = Gtk.Align.CENTER,
					})
					qr_wrap:add_css_class("qr-box")
					local qr_img = Gtk.Image.new_from_file(qr_path)
					qr_img:set_pixel_size(180)
					qr_wrap:append(qr_img)
					share_card:append(qr_wrap)
				else
					local err_lbl = Gtk.Label({
						label = "QR unavailable (install qrencode)" .. (q_err ~= "" and (": " .. q_err) or ""),
						xalign = 0,
						wrap = true,
					})
					err_lbl:add_css_class("kv-key")
					share_card:append(err_lbl)
				end
			end)
		end

		if not secured then
			show_qr(string.format("WIFI:T:nopass;S:%s;;", escape_qr_field(target.ssid)))
			return
		end

		local function apply_psk(psk)
			if psk ~= "" then
				pw_lbl:set_label("Password: " .. psk)
				pw_lbl:remove_css_class("kv-key")
				pw_lbl:add_css_class("kv-val")
				local qr_str = string.format(
					"WIFI:T:WPA;S:%s;P:%s;;",
					escape_qr_field(target.ssid),
					escape_qr_field(psk)
				)
				show_qr(qr_str)
			else
				pw_lbl:set_label("No stored PSK (Enterprise 802.1X or restricted)")
			end
		end

		run_async(
			{ "nmcli", "-s", "-g", "802-11-wireless-security.psk", "connection", "show", target.saved_name },
			function(ok, psk_out)
				local psk = ok and psk_out:match("^%s*(.-)%s*$") or ""
				if psk ~= "" then
					apply_psk(psk)
				else
					run_async({ "nmcli", "dev", "wifi", "show-password" }, function(sp_ok, sp_out)
						local sp_psk = sp_ok and (sp_out:match("Password:%s*([^\r\n]+)") or "") or ""
						sp_psk = sp_psk:match("^%s*(.-)%s*$") or ""
						apply_psk(sp_psk)
					end)
				end
			end
		)
	end

	local function open_saved()
		clear_box(saved_list_box)
		local list = {}
		for _, prof in pairs(saved_profiles) do
			table.insert(list, prof)
		end
		table.sort(list, function(a, b)
			return a.name < b.name
		end)

		if #list == 0 then
			local empty = Gtk.Label({ label = "No saved Wi-Fi networks", margin_top = 30 })
			empty:add_css_class("master-sub")
			saved_list_box:append(empty)
		else
			for i, prof in ipairs(list) do
				local row = Gtk.Button({ css_classes = { "group-row" }, hexpand = true, focusable = false })
				apply_group_radius(row, i, #list)

				local hbox = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10 })
				local ic = Gtk.Label({ label = "󰤨" })
				ic:add_css_class("net-icon")
				local name_lbl = Gtk.Label({
					label = prof.name,
					xalign = 0,
					hexpand = true,
					ellipsize = Pango.EllipsizeMode.END,
				})
				name_lbl:add_css_class("net-ssid")

				local auto_btn = Gtk.Button({
					label = prof.autoconnect and "Auto" or "Manual",
					css_classes = { prof.autoconnect and "badge-auto" or "badge-auto-off" },
					valign = Gtk.Align.CENTER,
					focusable = false,
				})
				auto_btn.on_clicked = function()
					toggle_autoconnect({ saved = true, saved_name = prof.name, ssid = prof.name, autoconnect = prof.autoconnect })
					open_saved()
				end

				local del_btn = Gtk.Button({
					label = "󰩺",
					css_classes = { "pill-danger" },
					valign = Gtk.Align.CENTER,
					focusable = false,
					tooltip_text = "Forget network",
				})
				del_btn.on_clicked = function()
					run_async({ "nmcli", "connection", "delete", prof.name }, function(ok)
						if ok then
							saved_profiles[prof.name] = nil
							set_status("Forgot " .. prof.name, false)
							open_saved()
							reload_all(false)
						else
							set_status("Failed to forget " .. prof.name, true)
						end
					end)
				end

				hbox:append(ic)
				hbox:append(name_lbl)
				hbox:append(auto_btn)
				hbox:append(del_btn)
				row:set_child(hbox)
				saved_list_box:append(row)
			end
		end
		switch_view("saved", "Saved networks")
	end

	-- ======================================
	-- POPULATE MAIN NETWORK LIST
	-- ======================================

	local function compute_list_sig()
		local parts = {
			tostring(wifi_enabled),
			active_network and (active_network.ssid .. ":" .. active_network.signal .. ":" .. tostring(active_network.autoconnect)) or "none",
			tostring(#available_networks),
		}
		for _, n in ipairs(available_networks) do
			table.insert(parts, n.ssid .. ":" .. n.signal .. ":" .. tostring(n.saved) .. ":" .. tostring(n.autoconnect))
		end
		return table.concat(parts, "|")
	end

	rebuild_list = function()
		local sig = compute_list_sig()
		if sig == last_list_sig then
			update_master_ui()
			return
		end
		last_list_sig = sig

		clear_box(list_box)
		row_widgets = {}
		prev_selected_idx = 0

		local saved_total = 0
		for _ in pairs(saved_profiles) do
			saved_total = saved_total + 1
		end
		saved_lbl:set_label("Saved (" .. saved_total .. ")")

		-- Update Connected Hero Card
		if wifi_enabled and active_network then
			hero_card:set_visible(true)
			hero_icon:set_label(signal_icon(active_network.signal))
			hero_ssid:set_label(active_network.ssid)
			local sec = is_secured(active_network.security) and ("󰌾 " .. active_network.security) or "Open"
			hero_meta:set_label(string.format("%d%% · %s", active_network.signal, sec))
			hero_auto_btn:set_label(active_network.autoconnect and "Auto" or "Manual")
			hero_auto_btn:set_css_classes({ active_network.autoconnect and "badge-auto" or "badge-auto-off" })
		else
			hero_card:set_visible(false)
		end

		update_master_ui()

		if not wifi_enabled then
			avail_header:set_visible(false)
			local empty = Gtk.Label({
				label = "Wi-Fi is turned off.\nToggle Use Wi-Fi or press W to enable.",
				justify = Gtk.Justification.CENTER,
				margin_top = 36,
			})
			empty:add_css_class("master-sub")
			list_box:append(empty)
			return
		end

		avail_header:set_visible(true)
		avail_count:set_label(#available_networks .. " nearby")

		if #available_networks == 0 then
			local empty = Gtk.Label({
				label = "No other networks nearby.\nPress R to rescan.",
				justify = Gtk.Justification.CENTER,
				margin_top = 32,
			})
			empty:add_css_class("master-sub")
			list_box:append(empty)
			return
		end

		if selected_idx > #available_networks then
			selected_idx = #available_networks
		elseif selected_idx < 1 then
			selected_idx = 1
		end

		for i, net in ipairs(available_networks) do
			local row = Gtk.Button({
				css_classes = { "group-row" },
				hexpand = true,
				focusable = false,
			})
			apply_group_radius(row, i, #available_networks)

			local hbox = Gtk.Box({
				orientation = Gtk.Orientation.HORIZONTAL,
				spacing = 12,
			})

			local icon = Gtk.Label({ label = signal_icon(net.signal), valign = Gtk.Align.CENTER })
			icon:add_css_class("net-icon")

			local info = Gtk.Box({
				orientation = Gtk.Orientation.VERTICAL,
				spacing = 2,
				hexpand = true,
				valign = Gtk.Align.CENTER,
			})

			local ssid_lbl = Gtk.Label({
				label = net.ssid,
				xalign = 0,
				ellipsize = Pango.EllipsizeMode.END,
			})
			ssid_lbl:add_css_class("net-ssid")

			local sec_text = is_secured(net.security) and ("󰌾 " .. net.security) or "Open"
			local meta_lbl = Gtk.Label({
				label = string.format("%d%% · %s", net.signal, sec_text),
				xalign = 0,
			})
			meta_lbl:add_css_class("net-meta")

			info:append(ssid_lbl)
			info:append(meta_lbl)

			hbox:append(icon)
			hbox:append(info)

			if net.saved then
				local auto_btn = Gtk.Button({
					label = net.autoconnect and "Auto" or "Manual",
					css_classes = { net.autoconnect and "badge-auto" or "badge-auto-off" },
					valign = Gtk.Align.CENTER,
					focusable = false,
					tooltip_text = "Toggle auto-connect (Shift)",
				})
				auto_btn.on_clicked = function()
					selected_idx = i
					refresh_selection()
					toggle_autoconnect(net)
				end
				hbox:append(auto_btn)
			else
				local chev = Gtk.Label({ label = "󰅂", valign = Gtk.Align.CENTER })
				chev:add_css_class("row-chevron")
				hbox:append(chev)
			end

			row:set_child(hbox)
			row.on_clicked = function()
				selected_idx = i
				refresh_selection()
				activate_network(net)
			end

			row_widgets[i] = row
			list_box:append(row)
		end

		refresh_selection()
	end

	-- ======================================
	-- DATA LOADING
	-- ======================================

	reload_all = function(rescan)
		reload_seq = reload_seq + 1
		local seq = reload_seq

		local rescan_arg = rescan and "yes" or "no"
		if rescan then
			set_status("Scanning for networks...", false)
		end

		local pending = 3
		local radio_ok, radio_out_v = false, ""
		local conn_out_v = ""
		local scan_ok, wifi_out_v = false, ""

		local function on_all_done()
			if seq ~= reload_seq then
				return
			end

			if radio_ok then
				wifi_enabled = radio_out_v:match("enabled") ~= nil
			end

			if not wifi_enabled then
				networks = {}
				available_networks = {}
				active_network = nil
				rebuild_list()
				return
			end

			saved_profiles = {}
			local active_conn_name = nil
			for line in conn_out_v:gmatch("[^\r\n]+") do
				local f = split_nmcli_line(line)
				if f[2] == "802-11-wireless" and f[1] and f[1] ~= "" then
					saved_profiles[f[1]] = {
						name = f[1],
						autoconnect = (f[3] == "yes"),
					}
					if f[4] == "yes" then
						active_conn_name = f[1]
					end
				end
			end

			if not scan_ok then
				set_status("Failed to list Wi-Fi networks", true)
				return
			end

			local by_ssid = {}
			for line in wifi_out_v:gmatch("[^\r\n]+") do
				local f = split_nmcli_line(line)
				local active = (f[1] == "yes")
				local ssid = f[2] or ""
				local signal = tonumber(f[3]) or 0
				local security = f[4] or ""

				if ssid ~= "" then
					local existing = by_ssid[ssid]
					if not existing or active or (not existing.active and signal > existing.signal) then
						local prof = saved_profiles[ssid]
						by_ssid[ssid] = {
							active = active,
							ssid = ssid,
							signal = signal,
							security = security,
							saved = (prof ~= nil),
							saved_name = prof and prof.name or ssid,
							autoconnect = prof and prof.autoconnect or false,
						}
					end
				end
			end

			-- Protect against stale nmcli cache right after optimistic connect/disconnect
			if os.time() <= optimistic_until then
				if optimistic_mode == "disconnected" then
					if optimistic_ssid and by_ssid[optimistic_ssid] then
						by_ssid[optimistic_ssid].active = false
					else
						for _, net in pairs(by_ssid) do
							net.active = false
						end
					end
				elseif optimistic_mode == "connected" and optimistic_ssid and by_ssid[optimistic_ssid] then
					for _, net in pairs(by_ssid) do
						net.active = (net.ssid == optimistic_ssid)
					end
				end
			else
				optimistic_mode = nil
				optimistic_ssid = nil
			end

			networks = {}
			available_networks = {}
			active_network = nil

			for _, net in pairs(by_ssid) do
				table.insert(networks, net)
				if net.active then
					if active_conn_name and not saved_profiles[net.ssid] then
						net.saved = true
						net.saved_name = active_conn_name
						local prof = saved_profiles[active_conn_name]
						net.autoconnect = prof and prof.autoconnect or net.autoconnect
					end
					active_network = net
				else
					table.insert(available_networks, net)
				end
			end

			table.sort(available_networks, function(a, b)
				if a.saved ~= b.saved then
					return a.saved
				end
				if a.signal ~= b.signal then
					return a.signal > b.signal
				end
				return a.ssid < b.ssid
			end)

			rebuild_list()
			if rescan then
				set_status("Scan complete", false)
			end
		end

		local function step_done()
			pending = pending - 1
			if pending == 0 then
				on_all_done()
			end
		end

		run_async({ "nmcli", "radio", "wifi" }, function(ok, out)
			radio_ok = ok
			radio_out_v = out
			step_done()
		end)

		run_async({ "nmcli", "-t", "-f", "NAME,TYPE,AUTOCONNECT,ACTIVE", "connection", "show" }, function(_, out)
			conn_out_v = out
			step_done()
		end)

		run_async(
			{ "nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL,SECURITY", "dev", "wifi", "list", "--rescan", rescan_arg },
			function(ok, out)
				scan_ok = ok
				wifi_out_v = out
				step_done()
			end
		)
	end

	-- ======================================
	-- BUTTON & FORM CALLBACKS
	-- ======================================

	back_btn.on_clicked = function()
		if current_view ~= "main" then
			switch_view("main", "Wi-Fi")
		else
			hide_window()
		end
	end

	master_btn.on_clicked = toggle_wifi_radio
	rescan_btn.on_clicked = function()
		if wifi_enabled then
			reload_all(true)
		end
	end

	hero_auto_btn.on_clicked = function()
		if active_network then
			toggle_autoconnect(active_network)
		end
	end

	share_btn.on_clicked = open_share
	details_btn.on_clicked = function()
		open_details(active_network)
	end

	disconnect_btn.on_clicked = function()
		if not details_target then
			return
		end
		if details_target.active then
			local target = details_target
			run_async({ "nmcli", "connection", "down", target.saved_name }, function(ok)
				if ok then
					set_status("Disconnected", false)
					switch_view("main", "Wi-Fi")
					apply_optimistic_disconnect(target)
					reload_all(false)
					GLib.timeout_add(GLib.PRIORITY_DEFAULT, 800, function()
						reload_all(false)
						return GLib.SOURCE_REMOVE
					end)
				else
					set_status("Failed to disconnect", true)
				end
			end)
		else
			switch_view("main", "Wi-Fi")
			activate_network(details_target)
		end
	end

	forget_btn.on_clicked = function()
		if not details_target or not details_target.saved then
			return
		end
		local target = details_target
		local name = target.saved_name
		run_async({ "nmcli", "connection", "delete", name }, function(ok)
			if ok then
				set_status("Forgot " .. name, false)
				switch_view("main", "Wi-Fi")
				if target.active then
					apply_optimistic_disconnect(target)
				end
				reload_all(false)
				GLib.timeout_add(GLib.PRIORITY_DEFAULT, 800, function()
					reload_all(false)
					return GLib.SOURCE_REMOVE
				end)
			else
				set_status("Failed to forget " .. name, true)
			end
		end)
	end

	add_net_btn.on_clicked = function()
		add_ssid_entry:set_text("")
		add_pass_entry:set_text("")
		switch_view("add", "Add network")
		add_ssid_entry:grab_focus()
	end

	add_cancel_btn.on_clicked = function()
		switch_view("main", "Wi-Fi")
	end

	add_connect_btn.on_clicked = function()
		local ssid = add_ssid_entry:get_text():match("^%s*(.-)%s*$")
		local pw = add_pass_entry:get_text()
		if ssid == "" then
			set_status("Enter an SSID", true)
			return
		end
		connect_to_network({ ssid = ssid, security = pw ~= "" and "WPA2" or "" }, pw)
	end

	saved_net_btn.on_clicked = open_saved

	local function submit_password()
		if not pending_auth_ssid then
			return
		end
		local pw = pass_entry:get_text()
		if not pw or pw == "" then
			set_status("Password cannot be empty", true)
			return
		end
		for _, n in ipairs(available_networks) do
			if n.ssid == pending_auth_ssid then
				connect_to_network(n, pw)
				return
			end
		end
		connect_to_network({ ssid = pending_auth_ssid, security = "WPA2" }, pw)
	end

	auth_connect_btn.on_clicked = submit_password
	pass_entry.on_activate = submit_password
	auth_cancel_btn.on_clicked = function()
		hide_auth()
		set_status("Cancelled", false)
	end

	-- ======================================
	-- KEYBOARD NAVIGATION
	-- ======================================

	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)

	keys.on_key_pressed = function(_, keyval)
		if keyval ~= Gdk.KEY_Shift_L and keyval ~= Gdk.KEY_Shift_R then
			shift_combo_used = true
		else
			shift_combo_used = false
		end

		if keyval == Gdk.KEY_Escape then
			if auth_box:get_visible() then
				hide_auth()
				set_status("Cancelled", false)
			elseif current_view ~= "main" then
				switch_view("main", "Wi-Fi")
			else
				hide_window()
			end
			return true
		end

		if auth_box:get_visible() or current_view ~= "main" then
			return false
		end

		if keyval == Gdk.KEY_Down or keyval == Gdk.KEY_j then
			if #available_networks > 0 then
				selected_idx = (selected_idx % #available_networks) + 1
				refresh_selection()
			end
			return true
		end

		if keyval == Gdk.KEY_Up or keyval == Gdk.KEY_k then
			if #available_networks > 0 then
				selected_idx = ((selected_idx - 2) % #available_networks) + 1
				refresh_selection()
			end
			return true
		end

		if keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
			activate_network(available_networks[selected_idx])
			return true
		end

		if keyval == Gdk.KEY_d or keyval == Gdk.KEY_D then
			open_details(available_networks[selected_idx] or active_network)
			return true
		end

		if keyval == Gdk.KEY_w or keyval == Gdk.KEY_W then
			toggle_wifi_radio()
			return true
		end

		if keyval == Gdk.KEY_r or keyval == Gdk.KEY_R then
			if wifi_enabled then
				reload_all(true)
			end
			return true
		end

		return false
	end

	keys.on_key_released = function(_, keyval)
		if auth_box:get_visible() or current_view ~= "main" then
			return
		end
		if (keyval == Gdk.KEY_Shift_L or keyval == Gdk.KEY_Shift_R) and not shift_combo_used then
			toggle_autoconnect(available_networks[selected_idx])
		end
	end

	window:add_controller(keys)

	hide_window = function()
		hide_auth()
		if current_view ~= "main" then
			switch_view("main", "Wi-Fi")
		end
		window:set_visible(false)
	end

	local function show_window()
		window:set_visible(true)
		window:present()
		reload_all(false)
	end

	window.on_close_request = function()
		hide_window()
		return true
	end

	application:hold()

	if has_glib_unix and GLibUnix.signal_add then
		GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, 10, function()
			if window:get_visible() then
				hide_window()
			else
				show_window()
			end
			return true
		end)
	end

	if start_hidden then
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			reload_all(false)
			return false
		end)
	else
		show_window()
	end
end

return app:run({})
