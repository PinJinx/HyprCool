#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - GNOME-STYLE SETTINGS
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
local oneshot_mode = false
local initial_tab_arg = nil

if arg then
	local i = 1
	while i <= #arg do
		local a = arg[i]
		if a == "--hidden" then
			start_hidden = true
		elseif a == "--oneshot" then
			oneshot_mode = true
		elseif a == "--tab" and arg[i + 1] then
			initial_tab_arg = arg[i + 1]
			i = i + 1
		end
		i = i + 1
	end
end

-- ==========================================
-- PATHS & THEME LOADER
-- ==========================================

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
local SETTINGS_JSON = BASE_DIR .. "/settings.json"
local COMPONENTS_JSON = BASE_DIR .. "/scripts/components.json"
local THEME_SETTINGS = BASE_DIR .. "/.themesettings"
local CUSTOM_BINDS_FILE = BASE_DIR .. "/configs/custom_keybinds.lua"
local MONITORS_FILE = BASE_DIR .. "/configs/monitors.lua"
local LAUNCHER = BASE_DIR .. "/launch.sh"
local PALETTE_SCRIPT = BASE_DIR .. "/scripts/theme-palette.sh"
local RUNTIME_DIR = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
local TAB_HINT_FILE = RUNTIME_DIR .. "/hyprcool-settings-tab"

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
local css = wal.load_css_with_global(resolve_system_css("settings.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("settings.css")
end)

-- ==========================================
-- ASYNC & SHELL HELPERS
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

local function shell_quote(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function read_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local c = f:read("*a")
	f:close()
	return c
end

local function write_file_atomic(path, content)
	local tmp = path .. ".tmp"
	local f = io.open(tmp, "w")
	if not f then
		return false
	end
	f:write(content)
	f:close()
	return os.rename(tmp, path)
end

local function clear_box(box)
	local child = box:get_first_child()
	while child do
		local next_child = child:get_next_sibling()
		box:remove(child)
		child = next_child
	end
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

local function lua_quote(s)
	return string.format("%q", s or "")
end

-- ==========================================
-- UI WIDGET BUILDERS
-- ==========================================

local function make_switch(initial_on, on_toggle)
	local btn = Gtk.Button({
		halign = Gtk.Align.END,
		valign = Gtk.Align.CENTER,
		hexpand = false,
		vexpand = false,
		css_classes = { "inline-switch-btn" },
	})
	if initial_on then
		btn:add_css_class("switch-on")
	end

	local track = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		halign = Gtk.Align.END,
		valign = Gtk.Align.CENTER,
		hexpand = false,
		vexpand = false,
		width_request = 48,
		height_request = 26,
		css_classes = { "m3-switch-track" },
	})
	local thumb = Gtk.Label({
		label = initial_on and "✓" or "",
		halign = Gtk.Align.START,
		valign = Gtk.Align.CENTER,
		hexpand = false,
		vexpand = false,
		width_request = 20,
		height_request = 20,
		margin_start = initial_on and 22 or 0,
		css_classes = { "m3-switch-thumb" },
	})
	track:append(thumb)
	btn:set_child(track)

	local state = initial_on and true or false
	local function set_on(val)
		state = val and true or false
		if state then
			btn:add_css_class("switch-on")
			thumb:set_margin_start(22)
			thumb:set_label("✓")
		else
			btn:remove_css_class("switch-on")
			thumb:set_margin_start(0)
			thumb:set_label("")
		end
	end

	btn.on_clicked = function()
		if on_toggle then
			on_toggle(not state, set_on)
		end
	end

	return {
		widget = btn,
		set_on = set_on,
		get_on = function()
			return state
		end,
	}
end

local function make_master_pill(icon_str, title_str, sub_str, initial_on, on_toggle)
	local btn = Gtk.Button({
		hexpand = true,
		css_classes = { "master-pill" },
	})
	if initial_on then
		btn:add_css_class("master-on")
	end

	local row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
	})

	local circle = Gtk.Label({
		label = icon_str,
		valign = Gtk.Align.CENTER,
		css_classes = { "master-circle" },
	})

	local col = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})
	local title_lbl = Gtk.Label({
		label = title_str,
		xalign = 0,
		css_classes = { "pref-title" },
	})
	local sub_lbl = Gtk.Label({
		label = sub_str,
		xalign = 0,
		css_classes = { "pref-sub" },
		ellipsize = Pango.EllipsizeMode.END,
	})
	col:append(title_lbl)
	col:append(sub_lbl)

	local track = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		halign = Gtk.Align.END,
		valign = Gtk.Align.CENTER,
		hexpand = false,
		vexpand = false,
		width_request = 48,
		height_request = 26,
		css_classes = { "m3-switch-track" },
	})
	local thumb = Gtk.Label({
		label = initial_on and "✓" or "",
		halign = Gtk.Align.START,
		valign = Gtk.Align.CENTER,
		hexpand = false,
		vexpand = false,
		width_request = 20,
		height_request = 20,
		margin_start = initial_on and 22 or 0,
		css_classes = { "m3-switch-thumb" },
	})
	track:append(thumb)

	row:append(circle)
	row:append(col)
	row:append(track)
	btn:set_child(row)

	local state = initial_on and true or false
	local function update(val, new_sub)
		state = val and true or false
		if state then
			btn:add_css_class("master-on")
			thumb:set_margin_start(22)
			thumb:set_label("✓")
		else
			btn:remove_css_class("master-on")
			thumb:set_margin_start(0)
			thumb:set_label("")
		end
		if new_sub then
			sub_lbl:set_label(new_sub)
		end
	end

	btn.on_clicked = function()
		if on_toggle then
			on_toggle(not state)
		end
	end

	return {
		widget = btn,
		update = update,
		set_sub = function(s)
			sub_lbl:set_label(s)
		end,
	}
end

local function make_pref_row(icon_str, title_str, sub_str, right_widget, is_last)
	local row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
		css_classes = { is_last and "pref-row-last" or "pref-row" },
	})

	if icon_str and icon_str ~= "" then
		local ic = Gtk.Label({
			label = icon_str,
			valign = Gtk.Align.CENTER,
			css_classes = { "pref-icon" },
		})
		row:append(ic)
	end

	local col = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})
	local title_lbl = Gtk.Label({
		label = title_str,
		xalign = 0,
		css_classes = { "pref-title" },
		ellipsize = Pango.EllipsizeMode.END,
	})
	col:append(title_lbl)

	local sub_lbl = nil
	if sub_str and sub_str ~= "" then
		sub_lbl = Gtk.Label({
			label = sub_str,
			xalign = 0,
			css_classes = { "pref-sub" },
			ellipsize = Pango.EllipsizeMode.END,
		})
		col:append(sub_lbl)
	end

	row:append(col)
	if right_widget then
		row:append(right_widget)
	end

	return row, title_lbl, sub_lbl
end

local function make_scrolled_page()
	local scroll = Gtk.ScrolledWindow({
		hscrollbar_policy = Gtk.PolicyType.NEVER,
		vscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
		kinetic_scrolling = true,
		hexpand = true,
		vexpand = true,
	})
	local box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 14,
		margin_end = 6,
	})
	scroll:set_child(box)
	return scroll, box
end

local pending_scroll_ids = {}

local function ensure_widget_visible(scroll, widget)
	if not scroll or not widget then
		return
	end
	local prev_id = pending_scroll_ids[scroll]
	if prev_id then
		GLib.source_remove(prev_id)
		pending_scroll_ids[scroll] = nil
	end
	pending_scroll_ids[scroll] = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
		pending_scroll_ids[scroll] = nil
		local adj = scroll:get_vadjustment()
		local content = scroll:get_child()
		if not adj or not content or not widget:get_mapped() then
			return GLib.SOURCE_REMOVE
		end
		local ok, _, rect = pcall(function()
			return widget:compute_bounds(content)
		end)
		if not ok or not rect then
			return GLib.SOURCE_REMOVE
		end
		local y = rect:get_y()
		local h = rect:get_height()
		local cur = adj:get_value()
		local page = adj:get_page_size()
		local pad = 16
		if y - pad < cur then
			adj:set_value(math.max(0, y - pad))
		elseif y + h + pad > cur + page then
			local max_val = math.max(0, adj:get_upper() - page)
			adj:set_value(math.min(max_val, y + h + pad - page))
		end
		return GLib.SOURCE_REMOVE
	end)
end

-- ==========================================
-- APPLICATION
-- ==========================================

local daemon_mode = rawget(_G, "HYPRCOOL_DAEMON")
local daemon_handle = nil

local app = daemon_mode and { on_activate = nil } or Gtk.Application({
	application_id = "io.hyprcool.settings",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Settings",
		resizable = true,
		decorated = false,
	})
	window:add_css_class("settings-window")

	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-settings")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
			LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
			LayerShell.set_anchor(window, LayerShell.Edge.LEFT, true)
			LayerShell.set_anchor(window, LayerShell.Edge.RIGHT, true)
			LayerShell.set_exclusive_zone(window, -1)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.EXCLUSIVE)
		end
	end

	-- Outer backdrop for click-outside-to-close
	local backdrop = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		hexpand = true,
		vexpand = true,
	})

	local card = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		width_request = 940,
		height_request = 650,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
		css_classes = { "settings-card" },
	})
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

	-- ======================================
	-- LEFT SIDEBAR (GNOME Navigation)
	-- ======================================

	local sidebar = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
		width_request = 230,
		css_classes = { "settings-sidebar" },
	})

	local sidebar_title = Gtk.Label({
		label = "Settings",
		xalign = 0,
		css_classes = { "sidebar-header-title" },
	})
	sidebar:append(sidebar_title)

	local sidebar_search = Gtk.Entry({
		placeholder_text = "󰍉  Search settings...",
		css_classes = { "sidebar-search" },
	})
	sidebar:append(sidebar_search)

	local nav_scroll = Gtk.ScrolledWindow({
		hscrollbar_policy = Gtk.PolicyType.NEVER,
		vscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
		vexpand = true,
	})
	local nav_list = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 3,
	})
	nav_scroll:set_child(nav_list)
	sidebar:append(nav_scroll)

	-- ======================================
	-- RIGHT CONTENT PANE
	-- ======================================

	local content_pane = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 14,
		hexpand = true,
		vexpand = true,
		css_classes = { "settings-content-pane" },
	})

	local header_bar = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
	})
	local header_titles = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})
	local page_title_lbl = Gtk.Label({
		label = "Wi-Fi",
		xalign = 0,
		css_classes = { "content-header-title" },
	})
	header_titles:append(page_title_lbl)

	local header_actions = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 6,
		valign = Gtk.Align.CENTER,
	})

	local close_btn = Gtk.Button({
		label = "✕",
		tooltip_text = "Close (Esc)",
		valign = Gtk.Align.CENTER,
		css_classes = { "app-icon-btn" },
	})
	close_btn.on_clicked = function()
		hide_window()
	end

	header_bar:append(header_titles)
	header_bar:append(header_actions)
	header_bar:append(close_btn)
	content_pane:append(header_bar)

	local function set_status(msg, is_error)
		if is_error and msg and msg ~= "" then
			io.stderr:write("HyprCool Settings: " .. msg .. "\n")
		end
	end

	local stack = Gtk.Stack({
		transition_type = Gtk.StackTransitionType.SLIDE_UP_DOWN,
		transition_duration = 180,
		hexpand = true,
		vexpand = true,
	})
	content_pane:append(stack)

	card:append(sidebar)
	card:append(content_pane)

	-- ======================================
	-- PAGE DEFINITIONS & NAVIGATION
	-- ======================================

	local pages = {}
	local nav_buttons = {}
	local current_page_id = "wifi"
	local refresh_timer_id = nil
	local last_refresh_ts = {}
	local REFRESH_TTL_SEC = 5

	local function switch_page(id, force_refresh)
		if not pages[id] then
			return
		end
		local changed = (id ~= current_page_id)
		current_page_id = id

		if changed then
			window:set_focus(nil)
		end

		for pid, btn in pairs(nav_buttons) do
			if pid == id then
				btn:add_css_class("active")
			else
				btn:remove_css_class("active")
			end
		end
		local p = pages[id]
		page_title_lbl:set_label(p.title)
		clear_box(header_actions)
		if p.build_header_actions then
			p.build_header_actions(header_actions)
		end
		stack:set_visible_child_name(id)

		if refresh_timer_id then
			GLib.source_remove(refresh_timer_id)
			refresh_timer_id = nil
		end

		if p.refresh then
			local now = GLib.get_monotonic_time() / 1000000
			local last = last_refresh_ts[id] or 0
			if force_refresh or (now - last) >= REFRESH_TTL_SEC then
				local target_id = id
				refresh_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 120, function()
					refresh_timer_id = nil
					if current_page_id == target_id and pages[target_id] and pages[target_id].refresh then
						last_refresh_ts[target_id] = GLib.get_monotonic_time() / 1000000
						pages[target_id].refresh()
					end
					return GLib.SOURCE_REMOVE
				end)
			end
		end
	end

	-- ======================================
	-- 1. WI-FI PAGE
	-- ======================================

	do
		local wifi_stack = Gtk.Stack({
			transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT,
			transition_duration = 180,
			hexpand = true,
			vexpand = true,
		})

		local scroll, box = make_scrolled_page()
		local wifi_enabled = true
		local available_networks = {}
		local active_network = nil
		local saved_profiles = {}
		local selected_idx = 1
		local row_widgets = {}
		local pending_auth_ssid = nil
		local shift_combo_used = false
		local busy = false
		local current_view = "main" -- "main" | "details" | "share" | "saved" | "add"
		local reload_seq = 0
		local details_target = nil
		local connecting_net = nil
		local render_wifi_lists

		-- Inline error/feedback line inside Wi-Fi page (for wrong password, etc.)
		local wifi_msg_lbl = Gtk.Label({
			label = "",
			xalign = 0,
			visible = false,
			wrap = true,
			css_classes = { "status-banner", "error" },
		})

		local function show_wifi_msg(msg, is_err)
			if not msg or msg == "" then
				wifi_msg_lbl:set_visible(false)
				return
			end
			wifi_msg_lbl:set_label(msg)
			if is_err then
				wifi_msg_lbl:add_css_class("error")
			else
				wifi_msg_lbl:remove_css_class("error")
			end
			wifi_msg_lbl:set_visible(true)
			GLib.timeout_add(GLib.PRIORITY_DEFAULT, 4000, function()
				wifi_msg_lbl:set_visible(false)
				return GLib.SOURCE_REMOVE
			end)
		end

		local toggle_wifi_radio
		local reload_all
		local open_details
		local open_share
		local open_saved

		local function switch_wifi_view(name, title_text)
			current_view = name
			wifi_stack:set_visible_child_name(name)
			if current_page_id == "wifi" then
				page_title_lbl:set_label(title_text or "Wi-Fi")
			end
		end

		local master = make_master_pill("󰤨", "Wi-Fi", "Checking radio...", true, function()
			toggle_wifi_radio()
		end)
		box:append(master.widget)
		box:append(wifi_msg_lbl)

		-- Inline Password Prompt
		local auth_card = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 8,
			visible = false,
			css_classes = { "hero-card" },
		})
		local auth_title = Gtk.Label({
			label = "Enter Password",
			xalign = 0,
			css_classes = { "pref-title" },
		})
		local auth_entry = Gtk.PasswordEntry({
			show_peek_icon = true,
			hexpand = true,
			css_classes = { "settings-entry" },
		})
		local auth_btns = Gtk.Box({
			orientation = Gtk.Orientation.HORIZONTAL,
			spacing = 8,
			halign = Gtk.Align.END,
		})
		local auth_cancel = Gtk.Button({ label = "Cancel", css_classes = { "pill-btn" } })
		local auth_connect = Gtk.Button({ label = "Connect", css_classes = { "pill-btn", "primary" } })
		auth_btns:append(auth_cancel)
		auth_btns:append(auth_connect)
		auth_card:append(auth_title)
		auth_card:append(auth_entry)
		auth_card:append(auth_btns)
		box:append(auth_card)

		local hero_container = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 8 })
		box:append(hero_container)

		local list_heading = Gtk.Label({
			label = "Available Networks",
			xalign = 0,
			css_classes = { "section-heading" },
		})
		box:append(list_heading)

		local net_group = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			css_classes = { "pref-group" },
		})
		box:append(net_group)

		local function hide_auth()
			pending_auth_ssid = nil
			auth_entry:set_text("")
			auth_card:set_visible(false)
		end

		local function show_auth(ssid)
			pending_auth_ssid = ssid
			if render_wifi_lists then
				render_wifi_lists()
			end
			auth_title:set_label("Password for " .. ssid)
			auth_entry:set_text("")
			auth_card:set_visible(true)
			auth_entry:grab_focus()
		end

		local function refresh_selection()
			for idx, w in ipairs(row_widgets) do
				if idx == selected_idx then
					w:add_css_class("selected")
					ensure_widget_visible(scroll, w)
				else
					w:remove_css_class("selected")
				end
			end
		end

		local function connect_to_network(net, password)
			if not wifi_enabled or not net or busy then
				return
			end
			busy = true
			connecting_net = net
			hide_auth()
			if render_wifi_lists then
				render_wifi_lists()
			end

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
				connecting_net = nil
				if ok then
					hide_auth()
					switch_wifi_view("main", "Wi-Fi")
					reload_all(false)
					GLib.timeout_add(GLib.PRIORITY_DEFAULT, 900, function()
						reload_all(false)
						return GLib.SOURCE_REMOVE
					end)
				else
					local err_msg = (stderr or ""):match("^%s*(.-)%s*$")
					if err_msg == "" then
						err_msg = "Connection failed"
					end
					show_wifi_msg(err_msg, true)
					if is_secured(net.security) and (not password or password == "") then
						show_auth(net.ssid)
					else
						reload_all(false)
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
				show_wifi_msg("Connect to " .. net.ssid .. " first to set auto-connect", true)
				return
			end
			local next_val = net.autoconnect and "no" or "yes"
			run_async({ "nmcli", "connection", "modify", net.saved_name, "connection.autoconnect", next_val }, function(ok)
				if ok then
					net.autoconnect = (next_val == "yes")
					show_wifi_msg(net.ssid .. ": auto-connect " .. (net.autoconnect and "enabled" or "disabled"), false)
					reload_all(false)
				else
					show_wifi_msg("Could not update auto-connect for " .. net.ssid, true)
				end
			end)
		end

		toggle_wifi_radio = function()
			if busy then
				return
			end
			local target = wifi_enabled and "off" or "on"
			hide_auth()
			connecting_net = nil
			run_async({ "nmcli", "radio", "wifi", target }, function(ok)
				if ok then
					wifi_enabled = (target == "on")
					reload_all(false)
					if target == "on" then
						GLib.timeout_add(GLib.PRIORITY_DEFAULT, 900, function()
							if wifi_enabled then
								reload_all(true)
							end
							return GLib.SOURCE_REMOVE
						end)
					end
				else
					show_wifi_msg("Failed to toggle Wi-Fi", true)
				end
			end)
		end

		auth_cancel.on_clicked = hide_auth
		local function submit_password()
			if not pending_auth_ssid then
				return
			end
			local pw = auth_entry:get_text()
			if pw == "" then
				return
			end
			local target = nil
			for _, n in ipairs(available_networks) do
				if n.ssid == pending_auth_ssid then
					target = n
					break
				end
			end
			if not target then
				target = { ssid = pending_auth_ssid, security = "WPA2", saved = false }
			end
			connect_to_network(target, pw)
		end
		auth_connect.on_clicked = submit_password
		auth_entry.on_activate = submit_password

		-- ======================================
		-- WI-FI SUB-VIEWS: DETAILS / SHARE / SAVED / ADD
		-- ======================================

		local function add_kv(container, key, val)
			local row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8, css_classes = { "kv-row" } })
			row:append(Gtk.Label({ label = key, xalign = 0, hexpand = true, css_classes = { "kv-key" } }))
			row:append(Gtk.Label({ label = val ~= "" and val or "—", xalign = 1, ellipsize = Pango.EllipsizeMode.END, css_classes = { "kv-val" } }))
			container:append(row)
		end

		-- Details View
		local det_scroll, det_box = make_scrolled_page()
		local det_back = Gtk.Button({ label = "← Back to Wi-Fi", halign = Gtk.Align.START, css_classes = { "pill-btn" } })
		det_back.on_clicked = function() switch_wifi_view("main", "Wi-Fi") end
		det_box:append(det_back)
		local details_card = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 6, css_classes = { "hero-card" } })
		det_box:append(details_card)
		local det_actions = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
		local det_disc_btn = Gtk.Button({ label = "Disconnect", css_classes = { "pill-btn" } })
		local det_share_btn = Gtk.Button({ label = "Share QR", css_classes = { "pill-btn", "tonal" } })
		local det_forget_btn = Gtk.Button({ label = "Forget", css_classes = { "pill-btn", "danger" } })
		det_actions:append(det_disc_btn)
		det_actions:append(det_share_btn)
		det_actions:append(det_forget_btn)
		det_box:append(det_actions)

		det_disc_btn.on_clicked = function()
			if not details_target then return end
			if details_target.active then
				run_async({ "nmcli", "connection", "down", details_target.saved_name or details_target.ssid }, function()
					switch_wifi_view("main", "Wi-Fi")
					reload_all(false)
				end)
			else
				activate_network(details_target)
			end
		end
		det_forget_btn.on_clicked = function()
			if not details_target or not details_target.saved then return end
			run_async({ "nmcli", "connection", "delete", details_target.saved_name or details_target.ssid }, function()
				switch_wifi_view("main", "Wi-Fi")
				reload_all(false)
			end)
		end
		det_share_btn.on_clicked = function() open_share() end

		open_details = function(target_net)
			local net = target_net or active_network
			if not net then return end
			details_target = net
			clear_box(details_card)
			add_kv(details_card, "Network", net.ssid)
			add_kv(details_card, "Signal", net.signal .. "%")
			add_kv(details_card, "Security", is_secured(net.security) and net.security or "Open")
			add_kv(details_card, "Status", net.active and "Connected" or (net.saved and "Saved" or "Available"))
			if net.saved then
				add_kv(details_card, "Auto-connect", net.autoconnect and "Enabled" or "Manual")
			end
			det_disc_btn:set_label(net.active and "Disconnect" or "Connect")
			det_share_btn:set_visible(net.active)
			det_forget_btn:set_visible(net.saved)
			switch_wifi_view("details", "Network Details")

			if net.active then
				run_async({ "nmcli", "-t", "-f", "GENERAL.DEVICE,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "dev", "show" }, function(ok, out)
					if not ok then return end
					local ip, gw, dns = "", "", ""
					for line in out:gmatch("[^\r\n]+") do
						local k, v = line:match("^([^:]+):(.*)$")
						if k and k:match("^IP4%.ADDRESS") and ip == "" then ip = v
						elseif k and k:match("^IP4%.GATEWAY") and gw == "" then gw = v
						elseif k and k:match("^IP4%.DNS") and dns == "" then dns = v
						end
					end
					if ip ~= "" then add_kv(details_card, "IPv4 Address", ip) end
					if gw ~= "" then add_kv(details_card, "Gateway", gw) end
					if dns ~= "" then add_kv(details_card, "DNS", dns) end
				end)
			end
		end

		-- Share QR View
		local share_scroll, share_box = make_scrolled_page()
		local share_back = Gtk.Button({ label = "← Back to Wi-Fi", halign = Gtk.Align.START, css_classes = { "pill-btn" } })
		share_back.on_clicked = function() switch_wifi_view("main", "Wi-Fi") end
		share_box:append(share_back)
		local share_card = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 10, css_classes = { "hero-card" } })
		share_box:append(share_card)

		local function escape_qr_field(s)
			return (s or ""):gsub("([\\;,:\"])", "\\%1")
		end

		open_share = function()
			if not active_network then return end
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
				css_classes = { secured and "kv-key" or "kv-val" },
			})
			share_card:append(pw_lbl)
			switch_wifi_view("share", "Share Wi-Fi")

			local function show_qr(qr_str)
				local qr_path = "/tmp/hyprcool-wifi-qr.png"
				run_async({ "qrencode", "-t", "PNG", "-o", qr_path, "-s", "6", "-m", "2", qr_str }, function(q_ok, _, q_err)
					if q_ok and GLib.file_test(qr_path, GLib.FileTest.EXISTS) then
						local qr_wrap = Gtk.Box({ halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER, css_classes = { "qr-box" } })
						local qr_img = Gtk.Image.new_from_file(qr_path)
						qr_img:set_pixel_size(180)
						qr_wrap:append(qr_img)
						share_card:append(qr_wrap)
					else
						share_card:append(Gtk.Label({
							label = "QR unavailable (install qrencode)" .. (q_err ~= "" and (": " .. q_err) or ""),
							xalign = 0,
							wrap = true,
							css_classes = { "kv-key" },
						}))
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
					show_qr(string.format("WIFI:T:WPA;S:%s;P:%s;;", escape_qr_field(target.ssid), escape_qr_field(psk)))
				else
					pw_lbl:set_label("No stored PSK (Enterprise 802.1X or restricted)")
				end
			end

			run_async({ "nmcli", "-s", "-g", "802-11-wireless-security.psk", "connection", "show", target.saved_name }, function(ok, psk_out)
				local psk = ok and psk_out:match("^%s*(.-)%s*$") or ""
				if psk ~= "" then
					apply_psk(psk)
				else
					run_async({ "nmcli", "dev", "wifi", "show-password" }, function(sp_ok, sp_out)
						local sp_psk = sp_ok and (sp_out:match("Password:%s*([^\r\n]+)") or "") or ""
						apply_psk(sp_psk:match("^%s*(.-)%s*$") or "")
					end)
				end
			end)
		end

		-- Saved Networks View
		local saved_scroll, saved_box = make_scrolled_page()
		local saved_back = Gtk.Button({ label = "← Back to Wi-Fi", halign = Gtk.Align.START, css_classes = { "pill-btn" } })
		saved_back.on_clicked = function() switch_wifi_view("main", "Wi-Fi") end
		saved_box:append(saved_back)
		local saved_list_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		saved_box:append(saved_list_group)

		open_saved = function()
			clear_box(saved_list_group)
			local list = {}
			for _, prof in pairs(saved_profiles) do
				table.insert(list, prof)
			end
			table.sort(list, function(a, b) return a.name < b.name end)
			if #list == 0 then
				saved_list_group:append(make_pref_row("󰤯", "No saved Wi-Fi networks", nil, nil, true))
			else
				for i, prof in ipairs(list) do
					local right = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8, valign = Gtk.Align.CENTER })
					local auto_btn = Gtk.Button({
						label = prof.autoconnect and "Auto" or "Manual",
						css_classes = { prof.autoconnect and "badge-auto" or "badge-auto-off" },
					})
					auto_btn.on_clicked = function()
						toggle_autoconnect({ saved = true, saved_name = prof.name, ssid = prof.name, autoconnect = prof.autoconnect })
						GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, function()
							open_saved()
							return GLib.SOURCE_REMOVE
						end)
					end
					local del_btn = Gtk.Button({ label = "󰆴", tooltip_text = "Forget network", css_classes = { "app-icon-btn" } })
					del_btn.on_clicked = function()
						run_async({ "nmcli", "connection", "delete", prof.name }, function(ok)
							if ok then
								saved_profiles[prof.name] = nil
								open_saved()
								reload_all(false)
							end
						end)
					end
					right:append(auto_btn)
					right:append(del_btn)
					saved_list_group:append(make_pref_row("󰤨", prof.name, nil, right, i == #list))
				end
			end
			switch_wifi_view("saved", "Saved Networks")
		end

		-- Hidden Network View
		local add_scroll, add_box = make_scrolled_page()
		local add_back = Gtk.Button({ label = "← Back to Wi-Fi", halign = Gtk.Align.START, css_classes = { "pill-btn" } })
		add_back.on_clicked = function() switch_wifi_view("main", "Wi-Fi") end
		add_box:append(add_back)
		local hidden_card = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 10, css_classes = { "hero-card" } })
		hidden_card:append(Gtk.Label({ label = "Connect to Hidden Network", xalign = 0, css_classes = { "pref-title" } }))
		local hidden_ssid_entry = Gtk.Entry({ placeholder_text = "Network Name (SSID)", css_classes = { "settings-entry" } })
		local hidden_pass_entry = Gtk.PasswordEntry({ show_peek_icon = true, placeholder_text = "Password (optional)", css_classes = { "settings-entry" } })
		local hidden_go = Gtk.Button({ label = "Connect", halign = Gtk.Align.END, css_classes = { "pill-btn", "primary" } })
		hidden_card:append(hidden_ssid_entry)
		hidden_card:append(hidden_pass_entry)
		hidden_card:append(hidden_go)
		add_box:append(hidden_card)

		hidden_go.on_clicked = function()
			local ssid = hidden_ssid_entry:get_text():match("^%s*(.-)%s*$")
			local pass = hidden_pass_entry:get_text()
			if ssid == "" then
				show_wifi_msg("Enter an SSID", true)
				return
			end
			local argv = (pass ~= "")
				and { "nmcli", "dev", "wifi", "connect", ssid, "password", pass, "hidden", "yes" }
				or { "nmcli", "dev", "wifi", "connect", ssid, "hidden", "yes" }
			run_async(argv, function(ok, _, err)
				if ok then
					hidden_ssid_entry:set_text("")
					hidden_pass_entry:set_text("")
					switch_wifi_view("main", "Wi-Fi")
					reload_all(false)
				else
					show_wifi_msg("Failed: " .. (err:match("[^\r\n]+") or "Connection error"), true)
				end
			end)
		end

		wifi_stack:add_named(scroll, "main")
		wifi_stack:add_named(det_scroll, "details")
		wifi_stack:add_named(share_scroll, "share")
		wifi_stack:add_named(saved_scroll, "saved")
		wifi_stack:add_named(add_scroll, "add")

		render_wifi_lists = function()
			if not wifi_enabled then
				master.update(false, "Wi-Fi is turned off")
				clear_box(hero_container)
				clear_box(net_group)
				row_widgets = {}
				net_group:append(make_pref_row("󰤭", "Wi-Fi Disabled", nil, nil, true))
				return
			end

			clear_box(hero_container)
			local hero_net = connecting_net or active_network
			if hero_net then
				local is_conn = (connecting_net ~= nil)
				master.update(true, is_conn and ("Connecting to " .. hero_net.ssid .. "...") or ("Connected to " .. hero_net.ssid))
				local hero = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 10, css_classes = { "hero-card" } })
				local top = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 12 })
				top:append(Gtk.Label({ label = signal_icon(hero_net.signal or 50), css_classes = { "hero-icon-circle" } }))
				local info = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 2, hexpand = true })
				info:append(Gtk.Label({ label = hero_net.ssid, xalign = 0, css_classes = { "pref-title" } }))
				info:append(Gtk.Label({
					label = is_conn and "Connecting..." or string.format("%d%%  •  %s", hero_net.signal, is_secured(hero_net.security) and hero_net.security or "Open"),
					xalign = 0,
					css_classes = { "pref-sub" },
				}))
				top:append(info)
				top:append(Gtk.Label({
					label = is_conn and "Connecting" or "Connected",
					valign = Gtk.Align.CENTER,
					css_classes = { "badge-pill", is_conn and "" or "connected" },
				}))
				hero:append(top)

				if not is_conn then
					local act_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
					local disc_btn = Gtk.Button({ label = "Disconnect", css_classes = { "pill-btn" } })
					disc_btn.on_clicked = function()
						run_async({ "nmcli", "connection", "down", hero_net.saved_name }, function()
							reload_all(false)
						end)
					end
					local det_btn = Gtk.Button({ label = "Details", tooltip_text = "Network Details (D)", css_classes = { "pill-btn", "tonal" } })
					det_btn.on_clicked = function() open_details(hero_net) end
					local share_btn = Gtk.Button({ label = "Share", tooltip_text = "Share Wi-Fi QR", css_classes = { "pill-btn", "tonal" } })
					share_btn.on_clicked = function() open_share() end
					act_row:append(disc_btn)
					act_row:append(det_btn)
					act_row:append(share_btn)
					hero:append(act_row)
				end
				hero_container:append(hero)
			else
				master.update(true, "Not connected")
			end

			clear_box(net_group)
			row_widgets = {}
			local display_nets = {}
			for _, net in ipairs(available_networks) do
				if not (connecting_net and net.ssid == connecting_net.ssid) then
					table.insert(display_nets, net)
				end
			end

			if #display_nets == 0 then
				net_group:append(make_pref_row("󰤯", "Scanning for networks...", nil, nil, true))
			else
				if selected_idx > #display_nets then selected_idx = #display_nets end
				if selected_idx < 1 then selected_idx = 1 end
				for idx, net in ipairs(display_nets) do
					local row_btn = Gtk.Button({
						hexpand = true,
						css_classes = { "wifi-row-btn" },
					})
					if idx == #display_nets then
						row_btn:add_css_class("wifi-row-last")
					end

					local hbox = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 12 })
					hbox:append(Gtk.Label({ label = signal_icon(net.signal), css_classes = { "pref-icon" } }))
					hbox:append(Gtk.Label({
						label = net.ssid,
						xalign = 0,
						hexpand = true,
						ellipsize = Pango.EllipsizeMode.END,
						css_classes = { "pref-title" },
					}))

					local meta = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8, valign = Gtk.Align.CENTER })
					if net.saved then
						meta:append(Gtk.Label({
							label = net.autoconnect and "󰁪" or "󰆓",
							tooltip_text = net.autoconnect and "Saved (Auto-connect)" or "Saved",
							css_classes = { "wifi-meta-icon", "saved" },
						}))
					end
					if is_secured(net.security) then
						meta:append(Gtk.Label({
							label = "󰌾",
							tooltip_text = net.security,
							css_classes = { "wifi-meta-icon" },
						}))
					end
					hbox:append(meta)
					row_btn:set_child(hbox)

					row_btn.on_clicked = function()
						selected_idx = idx
						refresh_selection()
						activate_network(net)
					end

					net_group:append(row_btn)
					table.insert(row_widgets, row_btn)
				end
				refresh_selection()
			end
		end

		reload_all = function(rescan)
			reload_seq = reload_seq + 1
			local seq = reload_seq

			local radio_done, saved_done, scan_done = false, false, false
			local saved_out_v, wifi_out_v = "", ""

			local function on_all_done()
				if seq ~= reload_seq then return end

				if not wifi_enabled then
					active_network = nil
					available_networks = {}
					render_wifi_lists()
					return
				end

				saved_profiles = {}
				for line in (saved_out_v or ""):gmatch("[^\r\n]+") do
					local f = split_nmcli_line(line)
					local name, ctype, auto = f[1], f[2], f[3]
					if name and name ~= "" and (ctype == "802-11-wireless" or ctype == "wifi") then
						saved_profiles[name] = { name = name, autoconnect = (auto == "yes") }
					end
				end

				local seen = {}
				active_network = nil
				available_networks = {}

				for line in (wifi_out_v or ""):gmatch("[^\r\n]+") do
					local f = split_nmcli_line(line)
					local active = (f[1] == "yes")
					local ssid = f[2] or ""
					local signal = tonumber(f[3]) or 0
					local security = f[4] or ""
					if ssid ~= "" and not seen[ssid] then
						seen[ssid] = true
						local prof = saved_profiles[ssid]
						local net = {
							active = active,
							ssid = ssid,
							signal = signal,
							security = security,
							saved = prof ~= nil,
							saved_name = prof and prof.name or ssid,
							autoconnect = prof and prof.autoconnect or false,
						}
						if active then
							active_network = net
						else
							table.insert(available_networks, net)
						end
					end
				end

				table.sort(available_networks, function(a, b)
					if a.saved ~= b.saved then return a.saved end
					return a.signal > b.signal
				end)

				render_wifi_lists()
			end

			local function step_done()
				if radio_done and saved_done and scan_done then
					on_all_done()
				end
			end

			run_async({ "nmcli", "radio", "wifi" }, function(ok, out)
				wifi_enabled = ok and out:match("enabled") ~= nil
				radio_done = true
				step_done()
			end)
			run_async({ "nmcli", "-t", "-f", "NAME,TYPE,AUTOCONNECT", "connection", "show" }, function(_, out)
				saved_out_v = out or ""
				saved_done = true
				step_done()
			end)
			local rescan_arg = rescan and "yes" or "no"
			run_async({ "nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL,SECURITY", "dev", "wifi", "list", "--rescan", rescan_arg }, function(_, out)
				wifi_out_v = out or ""
				scan_done = true
				step_done()
			end)
		end

		stack:add_named(wifi_stack, "wifi")
		pages.wifi = {
			title = "Wi-Fi",
			evict = function()
				available_networks = {}
				saved_profiles = {}
				row_widgets = {}
				connecting_net = nil
				details_target = nil
				clear_box(share_card)
				clear_box(details_card)
				clear_box(saved_list_group)
				clear_box(hero_container)
				clear_box(net_group)
			end,
			refresh = function(rescan)
				switch_wifi_view("main", "Wi-Fi")
				reload_all(false)
				if rescan ~= false then
					GLib.timeout_add(GLib.PRIORITY_DEFAULT, 120, function()
						if current_page_id == "wifi" and wifi_enabled then
							reload_all(true)
						end
						return GLib.SOURCE_REMOVE
					end)
				end
			end,
			on_key_pressed = function(keyval)
				if keyval ~= Gdk.KEY_Shift_L and keyval ~= Gdk.KEY_Shift_R then
					shift_combo_used = true
				else
					shift_combo_used = false
				end

				if keyval == Gdk.KEY_Escape then
					if auth_card:get_visible() then
						hide_auth()
						return true
					elseif current_view ~= "main" then
						switch_wifi_view("main", "Wi-Fi")
						return true
					end
					return false
				end

				if auth_card:get_visible() or current_view ~= "main" then
					return false
				end

				if keyval == Gdk.KEY_j or keyval == Gdk.KEY_Down then
					if #available_networks > 0 then
						selected_idx = (selected_idx % #available_networks) + 1
						refresh_selection()
						return true
					end
				elseif keyval == Gdk.KEY_k or keyval == Gdk.KEY_Up then
					if #available_networks > 0 then
						selected_idx = ((selected_idx - 2) % #available_networks) + 1
						refresh_selection()
						return true
					end
				elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
					if #available_networks > 0 and available_networks[selected_idx] then
						activate_network(available_networks[selected_idx])
						return true
					end
				elseif keyval == Gdk.KEY_d or keyval == Gdk.KEY_D then
					open_details(available_networks[selected_idx] or active_network)
					return true
				elseif keyval == Gdk.KEY_w or keyval == Gdk.KEY_W then
					toggle_wifi_radio()
					return true
				elseif keyval == Gdk.KEY_r or keyval == Gdk.KEY_R then
					if wifi_enabled then
						reload_all(true)
					end
					return true
				end
				return false
			end,
			on_key_released = function(keyval)
				if auth_card:get_visible() or current_view ~= "main" then
					return
				end
				if (keyval == Gdk.KEY_Shift_L or keyval == Gdk.KEY_Shift_R) and not shift_combo_used then
					toggle_autoconnect(available_networks[selected_idx])
				end
			end,
			build_header_actions = function(bar)
				local saved_btn = Gtk.Button({ label = "Saved", css_classes = { "pill-btn" } })
				saved_btn.on_clicked = open_saved
				local hidden_btn = Gtk.Button({ label = "Hidden…", css_classes = { "pill-btn" } })
				hidden_btn.on_clicked = function() switch_wifi_view("add", "Hidden Network") end
				local scan_btn = Gtk.Button({ label = "󰑓", tooltip_text = "Rescan (R)", css_classes = { "app-icon-btn", "tonal" } })
				scan_btn.on_clicked = function() reload_all(true) end
				bar:append(saved_btn)
				bar:append(hidden_btn)
				bar:append(scan_btn)
			end,
		}
	end

	-- ======================================
	-- 2. BLUETOOTH PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local bt_on = false
		local bt_disc = false
		local bt_devices = {}
		local bt_row_widgets = {}
		local bt_selected_idx = 1

		local toggle_bt_power
		local scan_bt_devices
		local activate_bt_device
		local remove_bt_device

		local function refresh_bt_selection()
			for idx, w in ipairs(bt_row_widgets) do
				if idx == bt_selected_idx then
					w:add_css_class("selected")
					ensure_widget_visible(scroll, w)
				else
					w:remove_css_class("selected")
				end
			end
		end

		local master = make_master_pill("󰂯", "Bluetooth", "Checking adapter...", false, function()
			toggle_bt_power()
		end)
		box:append(master.widget)

		toggle_bt_power = function()
			local target = bt_on and "off" or "on"
			run_async({ "bluetoothctl", "power", target }, function(ok)
				if ok then
					bt_on = (target == "on")
					GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, function()
						pages.bluetooth.refresh()
						return GLib.SOURCE_REMOVE
					end)
				else
					set_status("Failed to toggle Bluetooth power", true)
				end
			end)
		end

		scan_bt_devices = function()
			if not bt_on then
				return
			end
			run_async({ "bluetoothctl", "--timeout", "6", "scan", "on" }, function()
				pages.bluetooth.refresh()
			end)
		end

		local opt_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local disc_switch = make_switch(false, function(target_on, set_fn)
			run_async({ "bluetoothctl", "discoverable", target_on and "on" or "off" }, function(ok)
				if ok then
					bt_disc = target_on
					set_fn(target_on)
				else
					set_status("Failed to change discoverable mode", true)
				end
			end)
		end)
		opt_group:append(make_pref_row("󰂰", "Discoverable", nil, disc_switch.widget, true))
		box:append(opt_group)

		box:append(Gtk.Label({ label = "Devices", xalign = 0, css_classes = { "section-heading" } }))
		local dev_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(dev_group)

		local function bt_icon(icon_name)
			if not icon_name then
				return "󰂯"
			end
			if icon_name:find("audio") or icon_name:find("head") then
				return "󰋋"
			elseif icon_name:find("keyboard") then
				return "󰌌"
			elseif icon_name:find("mouse") then
				return "󰍽"
			elseif icon_name:find("phone") then
				return "󰏲"
			end
			return "󰂯"
		end

		local refresh_bt
		local bt_reload_seq = 0

		activate_bt_device = function(info)
			if not info then
				return
			end
			if info.connected then
				run_async({ "bluetoothctl", "disconnect", info.mac }, function()
					refresh_bt()
				end)
			elseif info.paired then
				run_async({ "bluetoothctl", "connect", info.mac }, function(cok)
					if not cok then
						set_status("Failed to connect to " .. info.name, true)
					end
					refresh_bt()
				end)
			else
				run_async({ "bluetoothctl", "pair", info.mac }, function(pok)
					if pok then
						run_async({ "bluetoothctl", "trust", info.mac }, function()
							run_async({ "bluetoothctl", "connect", info.mac }, function()
								refresh_bt()
							end)
						end)
					else
						set_status("Pairing failed for " .. info.name, true)
					end
				end)
			end
		end

		remove_bt_device = function(info)
			if not info then
				return
			end
			run_async({ "bluetoothctl", "remove", info.mac }, function()
				refresh_bt()
			end)
		end

		refresh_bt = function()
			bt_reload_seq = bt_reload_seq + 1
			local seq = bt_reload_seq
			run_async({ "bluetoothctl", "show" }, function(ok, out)
				if seq ~= bt_reload_seq then
					return
				end
				bt_on = ok and out:match("Powered:%s*yes") ~= nil
				bt_disc = ok and out:match("Discoverable:%s*yes") ~= nil
				disc_switch.set_on(bt_disc)
				master.update(bt_on, bt_on and "Bluetooth is on" or "Bluetooth is off")

				clear_box(dev_group)
				bt_devices = {}
				bt_row_widgets = {}
				if not bt_on then
					dev_group:append(make_pref_row("󰂲", "Bluetooth Disabled", "Press B or toggle switch to enable", nil, true))
					return
				end

				run_async({ "bluetoothctl", "devices" }, function(_, dout)
					if seq ~= bt_reload_seq then
						return
					end
					local devs = {}
					for line in (dout or ""):gmatch("[^\r\n]+") do
						local mac, name = line:match("^Device%s+(%S+)%s+(.+)$")
						if mac and name then
							table.insert(devs, { mac = mac, name = name })
						end
					end
					if #devs == 0 then
						dev_group:append(make_pref_row("󰂯", "No devices found", "Press S or R to scan", nil, true))
						return
					end

					local pending = #devs
					local infos = {}
					for idx, d in ipairs(devs) do
						run_async({ "bluetoothctl", "info", d.mac }, function(_, iout)
							if seq ~= bt_reload_seq then
								return
							end
							local connected = (iout or ""):match("Connected:%s*yes") ~= nil
							local paired = (iout or ""):match("Paired:%s*yes") ~= nil
							local icon = (iout or ""):match("Icon:%s*(%S+)")
							local bat = (iout or ""):match("Battery Percentage:.-%((%d+)%)")
							infos[idx] = {
								mac = d.mac,
								name = d.name,
								connected = connected,
								paired = paired,
								icon = bt_icon(icon),
								battery = bat,
							}
							pending = pending - 1
							if pending == 0 then
								if seq ~= bt_reload_seq then
									return
								end
								clear_box(dev_group)
								table.sort(infos, function(a, b)
									if a.connected ~= b.connected then
										return a.connected
									end
									if a.paired ~= b.paired then
										return a.paired
									end
									return a.name < b.name
								end)
								bt_devices = infos
								bt_row_widgets = {}
								if bt_selected_idx > #bt_devices then bt_selected_idx = #bt_devices end
								if bt_selected_idx < 1 then bt_selected_idx = 1 end
								for j, info in ipairs(bt_devices) do
									local right = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 6, valign = Gtk.Align.CENTER })
									if info.connected then
										right:append(Gtk.Label({ label = "Connected", css_classes = { "badge-pill", "connected" } }))
									elseif info.paired then
										right:append(Gtk.Label({ label = "Paired", css_classes = { "badge-pill" } }))
									end

									local act_btn = Gtk.Button({
										label = info.connected and "Disconnect" or (info.paired and "Connect" or "Pair"),
										css_classes = { "pill-btn", info.connected and "" or "tonal" },
									})
									act_btn.on_clicked = function()
										bt_selected_idx = j
										refresh_bt_selection()
										activate_bt_device(info)
									end
									right:append(act_btn)

									local rem_btn = Gtk.Button({ label = "󰆴", tooltip_text = "Remove device (X)", css_classes = { "app-icon-btn" } })
									rem_btn.on_clicked = function()
										remove_bt_device(info)
									end
									right:append(rem_btn)

									local sub = info.mac
									if info.battery then
										sub = sub .. "  •  Battery " .. info.battery .. "%"
									end
									local row_w = make_pref_row(info.icon, info.name, sub, right, j == #bt_devices)
									row_w:add_css_class("wifi-net-row")
									local click = Gtk.GestureClick()
									click.on_pressed = function()
										bt_selected_idx = j
										refresh_bt_selection()
									end
									row_w:add_controller(click)
									dev_group:append(row_w)
									table.insert(bt_row_widgets, row_w)
								end
								refresh_bt_selection()
							end
						end)
					end
				end)
			end)
		end

		stack:add_named(scroll, "bluetooth")
		pages.bluetooth = {
			title = "Bluetooth",
			evict = function()
				bt_reload_seq = bt_reload_seq + 1
				bt_devices = {}
				bt_row_widgets = {}
				clear_box(dev_group)
			end,
			refresh = refresh_bt,
			on_key_pressed = function(keyval)
				if keyval == Gdk.KEY_j or keyval == Gdk.KEY_Down then
					if #bt_devices > 0 then
						bt_selected_idx = (bt_selected_idx % #bt_devices) + 1
						refresh_bt_selection()
						return true
					end
				elseif keyval == Gdk.KEY_k or keyval == Gdk.KEY_Up then
					if #bt_devices > 0 then
						bt_selected_idx = ((bt_selected_idx - 2) % #bt_devices) + 1
						refresh_bt_selection()
						return true
					end
				elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
					if #bt_devices > 0 and bt_devices[bt_selected_idx] then
						activate_bt_device(bt_devices[bt_selected_idx])
						return true
					end
				elseif keyval == Gdk.KEY_b or keyval == Gdk.KEY_B then
					toggle_bt_power()
					return true
				elseif keyval == Gdk.KEY_s or keyval == Gdk.KEY_S or keyval == Gdk.KEY_r or keyval == Gdk.KEY_R then
					scan_bt_devices()
					return true
				elseif keyval == Gdk.KEY_x or keyval == Gdk.KEY_X or keyval == Gdk.KEY_Delete then
					if #bt_devices > 0 and bt_devices[bt_selected_idx] then
						remove_bt_device(bt_devices[bt_selected_idx])
						return true
					end
				end
				return false
			end,
			build_header_actions = function(bar)
				local scan_btn = Gtk.Button({
					label = "Scan",
					tooltip_text = "Scan (S/R)",
					css_classes = { "pill-btn", "tonal" },
				})
				scan_btn.on_clicked = scan_bt_devices
				bar:append(scan_btn)
			end,
		}
	end

	-- ======================================
	-- 3. DISPLAY PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local monitors = {}
		local selected_mon_idx = 1

		box:append(Gtk.Label({ label = "Brightness", xalign = 0, css_classes = { "section-heading" } }))
		local bright_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local bright_val_lbl = Gtk.Label({ label = "--%", width_chars = 4, xalign = 1, css_classes = { "pref-sub" } })
		local bright_scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 5, 100, 1)
		bright_scale:set_hexpand(true)
		bright_scale:set_size_request(200, -1)
		bright_scale:set_draw_value(false)
		local ignore_bright = false
		local bright_debounce_id = nil
		bright_scale.on_value_changed = function()
			if ignore_bright then
				return
			end
			local v = math.floor(bright_scale:get_value() + 0.5)
			bright_val_lbl:set_label(v .. "%")
			if bright_debounce_id then
				GLib.source_remove(bright_debounce_id)
			end
			bright_debounce_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 45, function()
				bright_debounce_id = nil
				run_async({ "brightnessctl", "set", v .. "%" }, nil)
				return GLib.SOURCE_REMOVE
			end)
		end
		local bright_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 12, hexpand = true })
		bright_box:append(bright_scale)
		bright_box:append(bright_val_lbl)
		bright_group:append(make_pref_row("󰃟", "Screen Brightness", nil, bright_box, true))
		box:append(bright_group)

		box:append(Gtk.Label({ label = "Displays (Hyprland)", xalign = 0, css_classes = { "section-heading" } }))
		local mon_tabs = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
		box:append(mon_tabs)

		local mon_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(mon_group)

		local display_error = nil

		local function find_exact_cur_mode(mon)
			local target_prefix = string.format("%dx%d@", mon.width, mon.height)
			local best_clean = nil
			local best_diff = 999
			for _, m in ipairs(mon.modes or {}) do
				local clean = m:gsub("Hz", "")
				if clean:sub(1, #target_prefix) == target_prefix then
					local hz = tonumber(clean:match("@([%d%.]+)"))
					if hz then
						local diff = math.abs(hz - (mon.refreshRate or 60))
						if diff < best_diff then
							best_diff = diff
							best_clean = clean
						end
					end
				end
			end
			return best_clean or string.format("%dx%d@%.2f", mon.width, mon.height, mon.refreshRate)
		end

		local render_monitor

		local function save_monitors_lua(updated_name, updated_mode, updated_pos, updated_scale, updated_tr)
			GLib.mkdir_with_parents(BASE_DIR .. "/configs", 493)
			local lines = {
				"-- Auto-generated by HyprCool Settings (Display)",
				"",
			}
			for _, m in ipairs(monitors) do
				local out_name = m.name
				local mode_v = (m.name == updated_name) and updated_mode or find_exact_cur_mode(m)
				local pos_v = (m.name == updated_name) and updated_pos or string.format("%dx%d", m.x or 0, m.y or 0)
				local scale_v = (m.name == updated_name) and updated_scale or (m.scale or 1)
				local tr_v = (m.name == updated_name) and updated_tr or (tonumber(m.transform) or 0)
				table.insert(lines, "hl.monitor({")
				table.insert(lines, "\toutput = " .. lua_quote(out_name) .. ",")
				table.insert(lines, "\tmode = " .. lua_quote(mode_v) .. ",")
				table.insert(lines, "\tposition = " .. lua_quote(pos_v) .. ",")
				table.insert(lines, "\tscale = " .. tostring(scale_v) .. ",")
				if tr_v ~= 0 then
					table.insert(lines, "\ttransform = " .. tostring(tr_v) .. ",")
				end
				table.insert(lines, "})")
				table.insert(lines, "")
			end
			write_file_atomic(MONITORS_FILE, table.concat(lines, "\n"))
		end

		local function apply_monitor(mon, mode, scale, transform)
			display_error = nil
			local pos = string.format("%dx%d", mon.x or 0, mon.y or 0)
			local prev_tr = tonumber(mon.transform) or 0
			local tr = tonumber(transform) or 0
			local rule = string.format("%s,%s,%s,%s", mon.name, mode, pos, tostring(scale))
			if tr ~= 0 or prev_tr ~= 0 then
				rule = rule .. ",transform," .. tostring(tr)
			end

			local eval_fields = {
				"output = " .. lua_quote(mon.name),
				"mode = " .. lua_quote(mode),
				"position = " .. lua_quote(pos),
				"scale = " .. tostring(scale),
			}
			if tr ~= 0 or prev_tr ~= 0 then
				table.insert(eval_fields, "transform = " .. tostring(tr))
			end
			local eval_lua = "hl.monitor({ " .. table.concat(eval_fields, ", ") .. " })"

			local function on_applied(ok, trimmed, err)
				if ok and (trimmed == "ok" or trimmed == "") then
					save_monitors_lua(mon.name, mode, pos, scale, tr)
					GLib.timeout_add(GLib.PRIORITY_DEFAULT, 350, function()
						pages.display.refresh()
						return GLib.SOURCE_REMOVE
					end)
				else
					display_error = (trimmed ~= "" and trimmed or err):match("[^\r\n]+") or ("Failed: " .. rule)
					render_monitor()
				end
			end

			run_async({ "hyprctl", "eval", eval_lua }, function(ok, out, err)
				local trimmed = (out or ""):match("^%s*(.-)%s*$")
				local low = trimmed:lower()
				if low:find("unknown request", 1, true) then
					run_async({ "hyprctl", "keyword", "monitor", rule }, function(kok, kout, kerr)
						local ktrimmed = (kout or ""):match("^%s*(.-)%s*$")
						on_applied(kok, ktrimmed, kerr)
					end)
				else
					on_applied(ok, trimmed, err)
				end
			end)
		end

		render_monitor = function()
			clear_box(mon_tabs)
			clear_box(mon_group)
			for idx, m in ipairs(monitors) do
				local b = Gtk.Button({
					label = m.name .. " (" .. m.width .. "x" .. m.height .. ")",
					css_classes = { "pill-btn", idx == selected_mon_idx and "primary" or "" },
				})
				b.on_clicked = function()
					selected_mon_idx = idx
					display_error = nil
					render_monitor()
				end
				mon_tabs:append(b)
			end

			local mon = monitors[selected_mon_idx]
			if not mon then
				mon_group:append(make_pref_row("󰍹", "No monitors detected", "hyprctl -j monitors returned empty", nil, true))
				return
			end

			local cur_mode = find_exact_cur_mode(mon)
			local cur_mode_short = string.format("%dx%d@%.0fHz", mon.width, mon.height, mon.refreshRate)
			local mon_sub = display_error and ("Error: " .. display_error) or ("Active: " .. cur_mode_short .. "  •  Scale " .. tostring(mon.scale))
			mon_group:append(make_pref_row("󰍹", mon.description ~= "" and mon.description or mon.name, mon_sub, nil, false))

			-- Scale selector
			local scale_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 6 })
			for _, sc in ipairs({ 1, 1.25, 1.33, 1.5, 1.75, 2 }) do
				local active = math.abs((mon.scale or 1) - sc) < 0.03
				local sb = Gtk.Button({
					label = tostring(sc) .. "x",
					css_classes = { "pill-btn", active and "primary" or "" },
				})
				sb.on_clicked = function()
					apply_monitor(mon, cur_mode, sc, mon.transform or 0)
				end
				scale_box:append(sb)
			end
			mon_group:append(make_pref_row("󰘖", "Display Scale", nil, scale_box, false))

			-- Rotation selector
			local rot_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 6 })
			local rots = { { 0, "0°" }, { 1, "90°" }, { 2, "180°" }, { 3, "270°" } }
			for _, r in ipairs(rots) do
				local active = (mon.transform or 0) == r[1]
				local rb = Gtk.Button({
					label = r[2],
					css_classes = { "pill-btn", active and "primary" or "" },
				})
				rb.on_clicked = function()
					apply_monitor(mon, cur_mode, mon.scale or 1, r[1])
				end
				rot_box:append(rb)
			end
			mon_group:append(make_pref_row("󰑵", "Orientation", nil, rot_box, false))

			-- Available Modes (full-width grid so pills never get squished)
			local modes_section = Gtk.Box({
				orientation = Gtk.Orientation.VERTICAL,
				spacing = 8,
				css_classes = { "pref-row-last" },
			})
			modes_section:append(Gtk.Label({
				label = "Resolution & Refresh Rate",
				xalign = 0,
				css_classes = { "pref-title" },
			}))
			local modes_wrap = Gtk.FlowBox({
				selection_mode = Gtk.SelectionMode.NONE,
				max_children_per_line = 3,
				homogeneous = true,
				row_spacing = 6,
				column_spacing = 6,
			})
			local seen_modes = {}
			local count = 0
			for _, mode_str in ipairs(mon.modes or {}) do
				local clean = mode_str:gsub("Hz", "")
				if not seen_modes[clean] and count < 18 then
					seen_modes[clean] = true
					count = count + 1
					local is_cur = (clean == cur_mode)
					local mb = Gtk.Button({
						label = mode_str,
						css_classes = { "pill-btn", is_cur and "primary" or "" },
					})
					mb.on_clicked = function()
						apply_monitor(mon, clean, mon.scale or 1, mon.transform or 0)
					end
					modes_wrap:append(mb)
					local fb_child = mb:get_parent()
					if fb_child then
						fb_child:set_focusable(false)
					end
				end
			end
			modes_section:append(modes_wrap)
			mon_group:append(modes_section)
		end

		local function refresh_display()
			run_async({ "brightnessctl", "-m" }, function(ok, out)
				if ok then
					local pct = tonumber(out:match(",(%d+)%%,"))
					if pct then
						ignore_bright = true
						bright_scale:set_value(pct)
						bright_val_lbl:set_label(pct .. "%")
						ignore_bright = false
					end
				end
			end)

			run_async({ "sh", "-c", "hyprctl -j monitors | jq -r '.[] | [.name, (.description // \"\"), (.width|tostring), (.height|tostring), (.refreshRate|tostring), (.x|tostring), (.y|tostring), (.scale|tostring), (.transform|tostring), ((.availableModes // []) | join(\",\"))] | @tsv'" }, function(ok, out)
				monitors = {}
				if ok then
					for line in (out or ""):gmatch("[^\r\n]+") do
						local cols = {}
						for part in (line .. "\t"):gmatch("([^\t]*)\t") do
							table.insert(cols, part)
						end
						local modes_list = {}
						for m in (cols[10] or ""):gmatch("[^,]+") do
							table.insert(modes_list, m)
						end
						table.insert(monitors, {
							name = cols[1] or "",
							description = cols[2] or "",
							width = tonumber(cols[3]) or 1920,
							height = tonumber(cols[4]) or 1080,
							refreshRate = tonumber(cols[5]) or 60,
							x = tonumber(cols[6]) or 0,
							y = tonumber(cols[7]) or 0,
							scale = tonumber(cols[8]) or 1,
							transform = tonumber(cols[9]) or 0,
							modes = modes_list,
						})
					end
				end
				if selected_mon_idx > #monitors then
					selected_mon_idx = 1
				end
				render_monitor()
			end)
		end

		stack:add_named(scroll, "display")
		pages.display = {
			title = "Display",
			subtitle = "Resolution, refresh rate, scaling, rotation, and brightness",
			refresh = refresh_display,
		}
	end

	-- ======================================
	-- 4. SOUND PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local ignore_vol = false
		local ignore_mic = false

		box:append(Gtk.Label({ label = "Output", xalign = 0, css_classes = { "section-heading" } }))
		local out_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local vol_lbl = Gtk.Label({ label = "--%", css_classes = { "pref-sub" } })
		local vol_scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
		vol_scale:set_hexpand(true)
		vol_scale:set_draw_value(false)
		vol_scale.on_value_changed = function()
			if ignore_vol then
				return
			end
			local v = math.floor(vol_scale:get_value() + 0.5)
			vol_lbl:set_label(v .. "%")
			run_async({ "wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", string.format("%.2f", v / 100) }, nil)
		end
		local out_mute_btn = Gtk.Button({ label = "󰕾", css_classes = { "app-icon-btn", "tonal" } })
		out_mute_btn.on_clicked = function()
			run_async({ "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle" }, function()
				pages.sound.refresh()
			end)
		end
		local vol_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10, hexpand = true })
		vol_box:append(vol_scale)
		vol_box:append(vol_lbl)
		vol_box:append(out_mute_btn)
		out_group:append(make_pref_row("󰕾", "Output Volume", nil, vol_box, true))
		box:append(out_group)

		box:append(Gtk.Label({ label = "Input (Microphone)", xalign = 0, css_classes = { "section-heading" } }))
		local in_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local mic_lbl = Gtk.Label({ label = "--%", css_classes = { "pref-sub" } })
		local mic_scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
		mic_scale:set_hexpand(true)
		mic_scale:set_draw_value(false)
		mic_scale.on_value_changed = function()
			if ignore_mic then
				return
			end
			local v = math.floor(mic_scale:get_value() + 0.5)
			mic_lbl:set_label(v .. "%")
			run_async({ "wpctl", "set-volume", "@DEFAULT_AUDIO_SOURCE@", string.format("%.2f", v / 100) }, nil)
		end
		local in_mute_btn = Gtk.Button({ label = "󰍬", css_classes = { "app-icon-btn", "tonal" } })
		in_mute_btn.on_clicked = function()
			run_async({ "wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle" }, function()
				pages.sound.refresh()
			end)
		end
		local mic_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10, hexpand = true })
		mic_box:append(mic_scale)
		mic_box:append(mic_lbl)
		mic_box:append(in_mute_btn)
		in_group:append(make_pref_row("󰍬", "Input Volume", nil, mic_box, true))
		box:append(in_group)

		box:append(Gtk.Label({ label = "Output Devices", xalign = 0, css_classes = { "section-heading" } }))
		local sinks_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(sinks_group)

		local function refresh_sound()
			run_async({ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" }, function(ok, out)
				if ok then
					local v = tonumber(out:match("Volume:%s*([%d%.]+)"))
					local muted = out:find("MUTED", 1, true) ~= nil
					if v then
						local pct = math.floor(v * 100 + 0.5)
						ignore_vol = true
						vol_scale:set_value(pct)
						vol_lbl:set_label(muted and "Muted" or (pct .. "%"))
						out_mute_btn:set_label(muted and "󰝟" or "󰕾")
						ignore_vol = false
					end
				end
			end)

			run_async({ "wpctl", "get-volume", "@DEFAULT_AUDIO_SOURCE@" }, function(ok, out)
				if ok then
					local v = tonumber(out:match("Volume:%s*([%d%.]+)"))
					local muted = out:find("MUTED", 1, true) ~= nil
					if v then
						local pct = math.floor(v * 100 + 0.5)
						ignore_mic = true
						mic_scale:set_value(pct)
						mic_lbl:set_label(muted and "Muted" or (pct .. "%"))
						in_mute_btn:set_label(muted and "󰍭" or "󰍬")
						ignore_mic = false
					end
				end
			end)

			run_async({ "wpctl", "status" }, function(ok, out)
				clear_box(sinks_group)
				if not ok then
					return
				end
				local in_sinks = false
				local items = {}
				for line in out:gmatch("[^\r\n]+") do
					if line:find("Sinks:", 1, true) then
						in_sinks = true
					elseif in_sinks and (line:find("Sources:", 1, true) or line:find("Filters:", 1, true) or line:find("Streams:", 1, true) or line:match("^%s*$")) then
						in_sinks = false
					elseif in_sinks then
						local is_def = line:find("%*") ~= nil
						local id, name = line:match("(%d+)%.%s+(.+)$")
						if id and name then
							name = name:gsub("%s*%[vol:.-%]$", "")
							table.insert(items, { id = id, name = name, active = is_def })
						end
					end
				end
				if #items == 0 then
					sinks_group:append(make_pref_row("󰕾", "No audio sinks detected", nil, nil, true))
				else
					for i, s in ipairs(items) do
						local btn = Gtk.Button({
							label = s.active and "Active" or "Use",
							css_classes = { "pill-btn", s.active and "primary" or "tonal" },
						})
						btn.on_clicked = function()
							run_async({ "wpctl", "set-default", s.id }, function()
								refresh_sound()
							end)
						end
						sinks_group:append(make_pref_row("󰓃", s.name, "Node ID " .. s.id, btn, i == #items))
					end
				end
			end)
		end

		stack:add_named(scroll, "sound")
		pages.sound = {
			title = "Sound",
			subtitle = "Output volume, microphone levels, and audio devices",
			refresh = refresh_sound,
		}
	end

	-- ======================================
	-- 5. POWER PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local bat_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(bat_group)

		box:append(Gtk.Label({ label = "Power Mode", xalign = 0, css_classes = { "section-heading" } }))
		local prof_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10, homogeneous = true })
		box:append(prof_box)

		box:append(Gtk.Label({ label = "Session Actions", xalign = 0, css_classes = { "section-heading" } }))
		local act_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local lock_btn = Gtk.Button({ label = "Lock", css_classes = { "pill-btn", "tonal" } })
		lock_btn.on_clicked = function()
			hide_window()
			run_async({ "hyprlock" }, nil)
		end
		local susp_btn = Gtk.Button({ label = "Suspend", css_classes = { "pill-btn" } })
		susp_btn.on_clicked = function()
			hide_window()
			run_async({ "systemctl", "suspend" }, nil)
		end
		local wheel_btn = Gtk.Button({ label = "Open Power Wheel", css_classes = { "pill-btn", "tonal" } })
		wheel_btn.on_clicked = function()
			hide_window()
			GLib.spawn_command_line_async(shell_quote(LAUNCHER) .. " --power")
		end
		act_group:append(make_pref_row("󰌾", "Lock Screen", nil, lock_btn, false))
		act_group:append(make_pref_row("󰤄", "Suspend", nil, susp_btn, false))
		act_group:append(make_pref_row("󰐥", "Power Menu", nil, wheel_btn, true))
		box:append(act_group)

		local function refresh_power()
			clear_box(bat_group)
			local bat_cap = read_file("/sys/class/power_supply/BAT0/capacity") or read_file("/sys/class/power_supply/BAT1/capacity")
			local bat_stat = read_file("/sys/class/power_supply/BAT0/status") or read_file("/sys/class/power_supply/BAT1/status")
			if bat_cap then
				bat_cap = bat_cap:match("^%s*(.-)%s*$")
				bat_stat = (bat_stat or "Unknown"):match("^%s*(.-)%s*$")
				local badge = Gtk.Label({ label = bat_cap .. "%", css_classes = { "badge-pill", "connected" } })
				bat_group:append(make_pref_row("󰂄", "Battery", "Status: " .. bat_stat, badge, true))
			else
				bat_group:append(make_pref_row("󰚥", "AC Power", "Desktop / No battery detected", nil, true))
			end

			run_async({ "powerprofilesctl", "get" }, function(ok, out)
				local cur = ok and (out:match("^%s*(.-)%s*$") or "balanced") or "balanced"
				clear_box(prof_box)
				local profiles = {
					{ id = "power-saver", icon = "󰌪", label = "Power Saver", desc = "Lower power use" },
					{ id = "balanced", icon = "󰾅", label = "Balanced", desc = "Standard performance" },
					{ id = "performance", icon = "󰓅", label = "Performance", desc = "Maximum speed" },
				}
				for _, p in ipairs(profiles) do
					local card_btn = Gtk.Button({
						css_classes = { "choice-card", cur == p.id and "selected" or "" },
					})
					local c = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 4 })
					c:append(Gtk.Label({ label = p.icon, xalign = 0, css_classes = { "pref-icon" } }))
					c:append(Gtk.Label({ label = p.label, xalign = 0, css_classes = { "pref-title" } }))
					c:append(Gtk.Label({ label = p.desc, xalign = 0, css_classes = { "pref-sub" } }))
					card_btn:set_child(c)
					card_btn.on_clicked = function()
						run_async({ "powerprofilesctl", "set", p.id }, function(sok)
							if sok then
								set_status("Power profile: " .. p.label, false)
								refresh_power()
							else
								set_status("Failed to set power profile", true)
							end
						end)
					end
					prof_box:append(card_btn)
				end
			end)
		end

		stack:add_named(scroll, "power")
		pages.power = {
			title = "Power",
			subtitle = "Battery status, power profiles, and session actions",
			refresh = refresh_power,
		}
	end

	-- ======================================
	-- 6. APPEARANCE PAGE (Palette, Theme, Wallpaper)
	-- ======================================

	do
		local scroll, box = make_scrolled_page()

		box:append(Gtk.Label({ label = "Color Palette (.themesettings)", xalign = 0, css_classes = { "section-heading" } }))
		local pal_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10, homogeneous = true })
		box:append(pal_box)

		box:append(Gtk.Label({ label = "HyprCool Theme (.current-theme)", xalign = 0, css_classes = { "section-heading" } }))
		local theme_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(theme_group)

		box:append(Gtk.Label({ label = "Wallpaper", xalign = 0, css_classes = { "section-heading" } }))
		local wall_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local wall_btn = Gtk.Button({ label = "Open Wallpaper Picker", css_classes = { "pill-btn", "tonal" } })
		wall_btn.on_clicked = function()
			hide_window()
			GLib.spawn_command_line_async(shell_quote(LAUNCHER) .. " --wallpaper")
		end
		wall_group:append(make_pref_row("󰸉", "Coverflow Wallpaper Picker", nil, wall_btn, true))
		box:append(wall_group)

		local function discover_themes()
			local list = {}
			local p = io.popen("find " .. shell_quote(THEMES_DIR) .. " -mindepth 1 -maxdepth 1 -type d -printf '%f\\n' 2>/dev/null")
			if p then
				for name in p:lines() do
					if name:match("^[%w_-]+$") then
						local m = io.open(THEMES_DIR .. "/" .. name .. "/waybar/modules.json", "r")
						local c = io.open(THEMES_DIR .. "/" .. name .. "/waybar/colors.css", "r")
						if m and c then
							table.insert(list, name)
						end
						if m then m:close() end
						if c then c:close() end
					end
				end
				p:close()
			end
			table.sort(list)
			return list
		end

		local function refresh_appearance()
			local cur_pal = wal.read_palette_mode()
			clear_box(pal_box)
			local palettes = {
				{ id = "adaptive-dark", icon = "󰖔", label = "Adaptive Dark", desc = "Dark Material 3 + accent" },
				{ id = "adaptive-light", icon = "󰖨", label = "Adaptive Light", desc = "Light Material 3 + accent" },
				{ id = "wallpaper", icon = "󰏘", label = "Wallpaper", desc = "Full pywal surface colors" },
			}
			for _, p in ipairs(palettes) do
				local card_btn = Gtk.Button({
					css_classes = { "choice-card", cur_pal == p.id and "selected" or "" },
				})
				local c = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 4 })
				c:append(Gtk.Label({ label = p.icon, xalign = 0, css_classes = { "pref-icon" } }))
				c:append(Gtk.Label({ label = p.label, xalign = 0, css_classes = { "pref-title" } }))
				c:append(Gtk.Label({ label = p.desc, xalign = 0, css_classes = { "pref-sub" } }))
				card_btn:set_child(c)
				card_btn.on_clicked = function()
					set_status("Applying " .. p.label .. " palette...", false)
					run_async({ PALETTE_SCRIPT, "--set", p.id }, function(ok)
						if ok then
							set_status("Palette set to " .. p.label, false)
							refresh_appearance()
						else
							set_status("Failed to apply palette", true)
						end
					end)
				end
				pal_box:append(card_btn)
			end

			local cur_theme = read_current_theme()
			local themes = discover_themes()
			clear_box(theme_group)
			for i, t in ipairs(themes) do
				local is_cur = (t == cur_theme)
				local btn = Gtk.Button({
					label = is_cur and "Active" or "Apply",
					css_classes = { "pill-btn", is_cur and "primary" or "tonal" },
				})
				btn.on_clicked = function()
					if write_file_atomic(STATE_FILE, t .. "\n") then
						set_status("Switching theme to " .. t .. "...", false)
						run_async({ LAUNCHER, "--waybar" }, function()
							set_status("Theme applied: " .. t, false)
							refresh_appearance()
						end)
					else
						set_status("Failed to write .current-theme", true)
					end
				end
				theme_group:append(make_pref_row("󰔎", t, nil, btn, i == #themes))
			end
		end

		stack:add_named(scroll, "appearance")
		pages.appearance = {
			title = "Appearance",
			subtitle = "Color palette, HyprCool theme, and wallpaper colors",
			refresh = refresh_appearance,
		}
	end

	-- ======================================
	-- 7. KEYBINDS PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local all_binds = {}
		local custom_binds = {}

		local search_entry = Gtk.Entry({
			placeholder_text = "󰍉  Filter keybinds (e.g. SUPER, terminal, wifi)...",
			css_classes = { "settings-entry" },
		})
		box:append(search_entry)

		-- Inline Add Custom Bind form
		local add_card = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 8,
			visible = false,
			css_classes = { "hero-card" },
		})
		add_card:append(Gtk.Label({ label = "Add Custom Keybind Override", xalign = 0, css_classes = { "pref-title" } }))
		local f_old = Gtk.Entry({ placeholder_text = "Unbind old combo (optional, e.g. SUPER + Q)", css_classes = { "settings-entry" } })
		local f_new = Gtk.Entry({ placeholder_text = "New key combo (e.g. SUPER + SHIFT + Q)", css_classes = { "settings-entry" } })
		local f_disp = Gtk.Entry({ placeholder_text = "Dispatcher (e.g. exec, killactive, togglefloating)", css_classes = { "settings-entry" } })
		local f_arg = Gtk.Entry({ placeholder_text = "Argument (e.g. kitty, or leave blank)", css_classes = { "settings-entry" } })
		local f_desc = Gtk.Entry({ placeholder_text = "Description (e.g. Open terminal)", css_classes = { "settings-entry" } })
		local f_btns = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8, halign = Gtk.Align.END })
		local f_cancel = Gtk.Button({ label = "Cancel", css_classes = { "pill-btn" } })
		local f_save = Gtk.Button({ label = "Save & Apply", css_classes = { "pill-btn", "primary" } })
		f_btns:append(f_cancel)
		f_btns:append(f_save)
		add_card:append(f_old)
		add_card:append(f_new)
		add_card:append(f_disp)
		add_card:append(f_arg)
		add_card:append(f_desc)
		add_card:append(f_btns)
		box:append(add_card)

		f_cancel.on_clicked = function()
			add_card:set_visible(false)
		end

		local function load_custom_binds()
			local list = {}
			local file = io.open(CUSTOM_BINDS_FILE, "r")
			if not file then
				return list
			end
			for line in file:lines() do
				local id, old_k, new_k, disp, arg_s, desc =
					line:match("^%-%- HYPRCOOL_META\t([^\t]*)\t([^\t]*)\t([^\t]+)\t([^\t]+)\t([^\t]*)\t?(.*)$")
				if id and new_k and disp then
					table.insert(list, {
						id = id,
						old_combo = old_k,
						combo = new_k,
						dispatcher = disp,
						arg = arg_s or "",
						desc = desc or "",
					})
				end
			end
			file:close()
			return list
		end

		local function save_custom_binds(list)
			GLib.mkdir_with_parents(BASE_DIR .. "/configs", 493)
			local lines = {
				"-- Auto-generated by HyprCool Settings",
				"-- Custom and overridden keybindings",
				"",
			}
			for _, b in ipairs(list) do
				table.insert(lines, string.format(
					"-- HYPRCOOL_META\t%s\t%s\t%s\t%s\t%s\t%s",
					b.id or "", b.old_combo or "", b.combo, b.dispatcher, b.arg or "", b.desc or ""
				))
				if b.old_combo and b.old_combo ~= "" then
					table.insert(lines, "pcall(hl.unbind, " .. lua_quote(b.old_combo) .. ")")
				end
				if b.dispatcher == "exec" then
					table.insert(lines, "hl.bind(" .. lua_quote(b.combo) .. ", hl.dsp.exec_cmd(" .. lua_quote(b.arg or "") .. "))")
				elseif b.dispatcher == "killactive" then
					table.insert(lines, "hl.bind(" .. lua_quote(b.combo) .. ", hl.dsp.window.close())")
				elseif b.dispatcher == "togglefloating" then
					table.insert(lines, 'hl.bind(' .. lua_quote(b.combo) .. ', hl.dsp.window.float({ action = "toggle" }))')
				else
					local cmd = "hyprctl dispatch " .. b.dispatcher .. ((b.arg and b.arg ~= "") and (" " .. b.arg) or "")
					table.insert(lines, "hl.bind(" .. lua_quote(b.combo) .. ", hl.dsp.exec_cmd(" .. lua_quote(cmd) .. "))")
				end
				table.insert(lines, "")
			end
			return write_file_atomic(CUSTOM_BINDS_FILE, table.concat(lines, "\n"))
		end

		local custom_heading = Gtk.Label({ label = "Custom Overrides (configs/custom_keybinds.lua)", xalign = 0, css_classes = { "section-heading" } })
		box:append(custom_heading)
		local custom_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(custom_group)

		box:append(Gtk.Label({ label = "Active Hyprland Keybinds", xalign = 0, css_classes = { "section-heading" } }))
		local binds_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(binds_group)

		local function render_keybinds()
			local q = (search_entry:get_text() or ""):lower()

			clear_box(custom_group)
			if #custom_binds == 0 then
				custom_group:append(make_pref_row("󰌌", "No custom overrides", "Click '+ Add Bind' to create a custom keybinding", nil, true))
			else
				for i, b in ipairs(custom_binds) do
					local right = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8, valign = Gtk.Align.CENTER })
					right:append(Gtk.Label({ label = b.combo, css_classes = { "keycap-pill" } }))
					local del_btn = Gtk.Button({ label = "󰆴", css_classes = { "app-icon-btn" } })
					del_btn.on_clicked = function()
						table.remove(custom_binds, i)
						save_custom_binds(custom_binds)
						run_async({ "hyprctl", "reload" }, nil)
						set_status("Removed custom bind " .. b.combo, false)
						render_keybinds()
					end
					right:append(del_btn)
					local title = (b.desc ~= "" and b.desc) or (b.dispatcher .. " " .. b.arg)
					local sub = b.dispatcher .. (b.arg ~= "" and ("  •  " .. b.arg) or "")
					custom_group:append(make_pref_row("󰌌", title, sub, right, i == #custom_binds))
				end
			end

			clear_box(binds_group)
			local filtered = {}
			for _, b in ipairs(all_binds) do
				local hay = (b.combo .. " " .. b.dispatcher .. " " .. b.arg):lower()
				if q == "" or hay:find(q, 1, true) then
					table.insert(filtered, b)
				end
			end
			if #filtered == 0 then
				binds_group:append(make_pref_row("󰌌", "No matching keybinds", nil, nil, true))
			else
				local max_show = math.min(#filtered, 40)
				for i = 1, max_show do
					local b = filtered[i]
					local cap = Gtk.Label({ label = b.combo, css_classes = { "keycap-pill" } })
					binds_group:append(make_pref_row("󰌌", b.dispatcher, b.arg ~= "" and b.arg or "No argument", cap, i == max_show))
				end
			end
		end

		search_entry.on_changed = render_keybinds

		f_save.on_clicked = function()
			local new_c = f_new:get_text():match("^%s*(.-)%s*$")
			local disp = f_disp:get_text():match("^%s*(.-)%s*$")
			local old_c = f_old:get_text():match("^%s*(.-)%s*$")
			local arg_s = f_arg:get_text():match("^%s*(.-)%s*$")
			local desc = f_desc:get_text():match("^%s*(.-)%s*$")
			if new_c == "" or disp == "" then
				set_status("New key combo and dispatcher are required", true)
				return
			end
			table.insert(custom_binds, {
				id = tostring(os.time()) .. "_" .. tostring(#custom_binds + 1),
				old_combo = old_c,
				combo = new_c,
				dispatcher = disp,
				arg = arg_s,
				desc = desc,
			})
			if save_custom_binds(custom_binds) then
				add_card:set_visible(false)
				run_async({ "hyprctl", "reload" }, function()
					if old_c ~= "" and old_c ~= new_c then
						local hypr_unbind = old_c:gsub("%s*%+%s*", ",")
						run_async({ "hyprctl", "keyword", "unbind", hypr_unbind }, nil)
					end
				end)
				set_status("Saved & applied " .. new_c, false)
				render_keybinds()
			else
				set_status("Failed to save custom_keybinds.lua", true)
			end
		end

		local function modmask_to_str(mask)
			local m = {}
			if mask % 128 >= 64 then table.insert(m, "SUPER") end
			if mask % 16 >= 8 then table.insert(m, "ALT") end
			if mask % 8 >= 4 then table.insert(m, "CTRL") end
			if mask % 2 >= 1 then table.insert(m, "SHIFT") end
			return m
		end

		local function refresh_keybinds()
			custom_binds = load_custom_binds()
			run_async({ "sh", "-c", "hyprctl -j binds | jq -r '.[] | [(.modmask|tostring), (.key // \"\"), (.dispatcher // \"\"), (.arg // \"\")] | @tsv'" }, function(ok, out)
				all_binds = {}
				if ok then
					for line in (out or ""):gmatch("[^\r\n]+") do
						local cols = {}
						for p in (line .. "\t"):gmatch("([^\t]*)\t") do
							table.insert(cols, p)
						end
						local mask = tonumber(cols[1]) or 0
						local key = cols[2] or ""
						local parts = modmask_to_str(mask)
						if key ~= "" then
							table.insert(parts, key:upper())
						end
						table.insert(all_binds, {
							combo = table.concat(parts, " + "),
							dispatcher = cols[3] or "",
							arg = cols[4] or "",
						})
					end
				end
				render_keybinds()
			end)
		end

		stack:add_named(scroll, "keybinds")
		pages.keybinds = {
			title = "Keybinds",
			evict = function()
				all_binds = {}
				clear_box(binds_group)
			end,
			subtitle = "View active Hyprland shortcuts and manage custom overrides",
			refresh = refresh_keybinds,
			build_header_actions = function(bar)
				local add_btn = Gtk.Button({ label = "+ Add Bind", css_classes = { "pill-btn", "tonal" } })
				add_btn.on_clicked = function()
					add_card:set_visible(not add_card:get_visible())
				end
				local studio_btn = Gtk.Button({ label = "Keybinds Studio", css_classes = { "pill-btn" } })
				studio_btn.on_clicked = function()
					hide_window()
					GLib.spawn_command_line_async(shell_quote(LAUNCHER) .. " --keybinds")
				end
				bar:append(add_btn)
				bar:append(studio_btn)
			end,
		}
	end

	-- ======================================
	-- 8. HYPRCOOL SPECIFICS PAGE (JSON Settings)
	-- ======================================

	do
		local scroll, box = make_scrolled_page()

		box:append(Gtk.Label({ label = "RAM Preload (settings.json)", xalign = 0, css_classes = { "section-heading" } }))
		local preload_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(preload_group)

		box:append(Gtk.Label({ label = "Lockscreen & System (settings.json)", xalign = 0, css_classes = { "section-heading" } }))
		local sys_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(sys_group)

		box:append(Gtk.Label({ label = "OSD Components (scripts/components.json)", xalign = 0, css_classes = { "section-heading" } }))
		local osd_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(osd_group)

		box:append(Gtk.Label({ label = "Daemon & Bar Controls", xalign = 0, css_classes = { "section-heading" } }))
		local ctl_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		local wb_btn = Gtk.Button({ label = "Reload Waybar", css_classes = { "pill-btn", "tonal" } })
		wb_btn.on_clicked = function()
			run_async({ LAUNCHER, "--waybar" }, function()
				set_status("Waybar reloaded", false)
			end)
		end
		local restart_btn = Gtk.Button({ label = "Restart HyprCool", css_classes = { "pill-btn" } })
		restart_btn.on_clicked = function()
			set_status("Restarting HyprCool services...", false)
			GLib.spawn_command_line_async(shell_quote(LAUNCHER))
		end
		ctl_group:append(make_pref_row("󰑓", "Reload Waybar", nil, wb_btn, false))
		ctl_group:append(make_pref_row("󰜉", "Restart HyprCool", nil, restart_btn, true))
		box:append(ctl_group)

		local preload_labels = {
			appdrawer = "App Drawer",
			drawer = "Quick Settings Drawer",
			settings = "Settings",
			wallpaper = "Wallpaper Picker",
		}

		local function refresh_hyprcool()
			-- Load settings.json via jq
			run_async({ "jq", "-r", "[(.use_system_hyprlock // false | tostring)] + [(.preload // {} | to_entries[] | \"\\(.key)=\\(.value)\")] | .[]", SETTINGS_JSON }, function(ok, out)
				clear_box(preload_group)
				clear_box(sys_group)

				local hyprlock_sys = false
				local preload_items = {}
				if ok then
					local first = true
					for line in (out or ""):gmatch("[^\r\n]+") do
						if first then
							hyprlock_sys = (line == "true")
							first = false
						else
							local k, v = line:match("^([^=]+)=(.+)$")
							if k then
								table.insert(preload_items, { key = k, val = (v == "true") })
							end
						end
					end
				end

				for i, item in ipairs(preload_items) do
					local label = preload_labels[item.key] or item.key
					local sw = make_switch(item.val, function(new_val, set_fn)
						local cmd = string.format(
							"jq --arg k %s --argjson v %s '.preload[$k] = $v' %s > %s.tmp && mv %s.tmp %s",
							shell_quote(item.key), new_val and "true" or "false",
							shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON)
						)
						run_async({ "sh", "-c", cmd }, function(uok)
							if uok then
								set_fn(new_val)
							else
								set_status("Failed to update settings.json", true)
							end
						end)
					end)
					preload_group:append(make_pref_row("󰍛", label, nil, sw.widget, i == #preload_items))
				end

				local lock_sw = make_switch(hyprlock_sys, function(new_val, set_fn)
					local cmd = string.format(
						"jq --argjson v %s '.use_system_hyprlock = $v' %s > %s.tmp && mv %s.tmp %s",
						new_val and "true" or "false",
						shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON), shell_quote(SETTINGS_JSON)
					)
					run_async({ "sh", "-c", cmd }, function(uok)
						if uok then
							set_fn(new_val)
						else
							set_status("Failed to update settings.json", true)
						end
					end)
				end)
				sys_group:append(make_pref_row("󰌾", "Use System Hyprlock", nil, lock_sw.widget, true))
			end)

			-- Load scripts/components.json via jq
			run_async({ "jq", "-r", "to_entries[] | \"\\(.key)=\\(.value.enabled)\"", COMPONENTS_JSON }, function(ok, out)
				clear_box(osd_group)
				local items = {}
				if ok then
					for line in (out or ""):gmatch("[^\r\n]+") do
						local k, v = line:match("^([^=]+)=(.+)$")
						if k then
							table.insert(items, { key = k, enabled = (v == "true") })
						end
					end
				end
				if #items == 0 then
					osd_group:append(make_pref_row("󰒓", "No OSD components found", COMPONENTS_JSON, nil, true))
					return
				end
				for i, item in ipairs(items) do
					local sw = make_switch(item.enabled, function(new_val, set_fn)
						local cmd = string.format(
							"jq --arg k %s --argjson v %s '.[$k].enabled = $v' %s > %s.tmp && mv %s.tmp %s",
							shell_quote(item.key), new_val and "true" or "false",
							shell_quote(COMPONENTS_JSON), shell_quote(COMPONENTS_JSON), shell_quote(COMPONENTS_JSON), shell_quote(COMPONENTS_JSON)
						)
						run_async({ "sh", "-c", cmd }, function(uok)
							if uok then
								set_fn(new_val)
							else
								set_status("Failed to update components.json", true)
							end
						end)
					end)
					local title = item.key:sub(1, 1):upper() .. item.key:sub(2) .. " OSD"
					osd_group:append(make_pref_row("󰂚", title, nil, sw.widget, i == #items))
				end
			end)
		end

		stack:add_named(scroll, "hyprcool")
		pages.hyprcool = {
			title = "HyprCool",
			subtitle = "RAM preloading, lockscreen mode, and OSD modules (JSON configs)",
			refresh = refresh_hyprcool,
		}
	end

	-- ======================================
	-- 9. ABOUT / SYSTEM PAGE
	-- ======================================

	do
		local scroll, box = make_scrolled_page()
		local sys_group = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, css_classes = { "pref-group" } })
		box:append(sys_group)

		local function refresh_about()
			run_async({ "sh", "-c", "echo \"HOST=$(hostname)\"; echo \"KERNEL=$(uname -r)\"; echo \"UPTIME=$(uptime -p)\"; grep '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '\"' | sed 's/^/OS=/'; grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ */CPU=/'; free -h | awk '/^Mem:/ {print \"MEM=\" $3 \" / \" $2}'; hyprctl version -j 2>/dev/null | jq -r '\"HYPR=\" + (.tag // \"Hyprland\")' || true" }, function(_, out)
				clear_box(sys_group)
				local info = {}
				for line in (out or ""):gmatch("[^\r\n]+") do
					local k, v = line:match("^([^=]+)=(.+)$")
					if k then
						info[k] = v
					end
				end
				local rows = {
					{ "󰟀", "Device Name", info.HOST or "Linux" },
					{ "󰣇", "Operating System", info.OS or "Arch Linux" },
					{ "󰒋", "Window Manager", info.HYPR or "Hyprland" },
					{ "󰌢", "Kernel", info.KERNEL or "Unknown" },
					{ "󰍛", "Processor", info.CPU or "Unknown" },
					{ "󰘚", "Memory", info.MEM or "Unknown" },
					{ "󰅐", "Uptime", info.UPTIME or "Unknown" },
				}
				for i, r in ipairs(rows) do
					local val = Gtk.Label({ label = r[3], css_classes = { "pref-sub" }, ellipsize = Pango.EllipsizeMode.END })
					sys_group:append(make_pref_row(r[1], r[2], nil, val, i == #rows))
				end
			end)
		end

		stack:add_named(scroll, "about")
		pages.about = {
			title = "About",
			subtitle = "System hardware, OS, and Hyprland environment details",
			refresh = refresh_about,
		}
	end

	-- ======================================
	-- SIDEBAR ITEMS & SEARCH FILTER
	-- ======================================

	local nav_items = {
		{ id = "wifi", icon = "󰤨", label = "Wi-Fi", keywords = "wifi network internet ssid" },
		{ id = "bluetooth", icon = "󰂯", label = "Bluetooth", keywords = "bluetooth pair audio devices" },
		{ id = "display", icon = "󰍹", label = "Display", keywords = "display monitor resolution brightness scale" },
		{ id = "sound", icon = "󰕾", label = "Sound", keywords = "sound volume audio mic output input" },
		{ id = "power", icon = "󰂄", label = "Power", keywords = "power battery profile suspend lock" },
		{ sep = true },
		{ id = "appearance", icon = "󰏘", label = "Appearance", keywords = "appearance theme palette dark light wallpaper" },
		{ id = "keybinds", icon = "󰌌", label = "Keybinds", keywords = "keybinds shortcuts hotkeys" },
		{ id = "hyprcool", icon = "󰒓", label = "HyprCool", keywords = "hyprcool preload ram json osd hyprlock" },
		{ sep = true },
		{ id = "about", icon = "󰋽", label = "About", keywords = "about system hardware kernel cpu ram" },
	}

	local nav_entries = {}
	for _, item in ipairs(nav_items) do
		if item.sep then
			local sep = Gtk.Box({ css_classes = { "sidebar-sep" } })
			nav_list:append(sep)
			table.insert(nav_entries, { sep = sep })
		else
			local btn = Gtk.Button({ css_classes = { "sidebar-row" } })
			local row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10 })
			row:append(Gtk.Label({ label = item.icon, css_classes = { "sidebar-icon" } }))
			row:append(Gtk.Label({ label = item.label, xalign = 0, hexpand = true, css_classes = { "sidebar-label" } }))
			btn:set_child(row)
			btn.on_clicked = function()
				switch_page(item.id)
			end
			nav_list:append(btn)
			nav_buttons[item.id] = btn
			table.insert(nav_entries, { btn = btn, keywords = item.keywords })
		end
	end

	sidebar_search.on_changed = function()
		local q = (sidebar_search:get_text() or ""):lower()
		for _, entry in ipairs(nav_entries) do
			if entry.sep then
				entry.sep:set_visible(q == "")
			else
				entry.btn:set_visible(q == "" or entry.keywords:find(q, 1, true) ~= nil)
			end
		end
	end

	-- ======================================
	-- WINDOW VISIBILITY & SIGNALS
	-- ======================================

	local hide_cleanup_timer_id = nil

	hide_window = function()
		if oneshot_mode then
			os.remove("/tmp/hyprcool-wifi-qr.png")
			application:quit()
			return
		end
		if refresh_timer_id then
			GLib.source_remove(refresh_timer_id)
			refresh_timer_id = nil
		end
		window:set_visible(false)
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
		end
		hide_cleanup_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
			hide_cleanup_timer_id = nil
			if not window:get_visible() then
				os.remove("/tmp/hyprcool-wifi-qr.png")
				last_refresh_ts = {}
				for _, p in pairs(pages) do
					if p.evict then
						p.evict()
					end
				end
				collectgarbage("collect")
			end
			return GLib.SOURCE_REMOVE
		end)
	end

	local function consume_tab_hint()
		local hint = read_file(TAB_HINT_FILE)
		if hint then
			os.remove(TAB_HINT_FILE)
			local t = hint:match("^%s*(.-)%s*$")
			if t ~= "" and pages[t] then
				return t
			end
		end
		return nil
	end

	local function visible_nav_ids()
		local ids = {}
		for _, item in ipairs(nav_items) do
			if not item.sep and nav_buttons[item.id] and nav_buttons[item.id]:get_visible() then
				table.insert(ids, item.id)
			end
		end
		return ids
	end

	local function is_focus_in_sidebar()
		local f = window:get_focus()
		return f ~= nil and (f == sidebar or f:is_ancestor(sidebar))
	end

	local function is_text_widget(w)
		if not w then
			return false
		end
		return Gtk.Entry:is_type_of(w) or Gtk.PasswordEntry:is_type_of(w) or Gtk.Text:is_type_of(w)
	end

	local function is_scale_widget(w)
		return w ~= nil and Gtk.Scale:is_type_of(w)
	end

	local function focus_content_pane()
		local page_widget = stack:get_visible_child()
		if page_widget then
			if page_widget:child_focus(Gtk.DirectionType.TAB_FORWARD) then
				return true
			end
		end
		return content_pane:child_focus(Gtk.DirectionType.TAB_FORWARD)
	end

	local function focus_sidebar_current()
		local btn = nav_buttons[current_page_id]
		if btn and btn:get_visible() then
			btn:grab_focus()
			return true
		end
		return false
	end

	local function show_window()
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
			hide_cleanup_timer_id = nil
		end
		local hint = consume_tab_hint()
		local target_tab = hint or initial_tab_arg or current_page_id
		initial_tab_arg = nil
		window:set_visible(true)
		window:present()
		switch_page(target_tab, true)
		focus_content_pane()
	end

	local function step_nav_category(delta)
		local ids = visible_nav_ids()
		if #ids == 0 then
			return
		end
		local cur_i = 1
		for idx, id in ipairs(ids) do
			if id == current_page_id then
				cur_i = idx
				break
			end
		end
		local next_i = ((cur_i - 1 + delta) % #ids) + 1
		local next_id = ids[next_i]
		switch_page(next_id)
		if nav_buttons[next_id] then
			ensure_widget_visible(nav_scroll, nav_buttons[next_id])
		end
	end

	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
	keys.on_key_pressed = function(_, keyval, _, state)
		local focused = window:get_focus()
		local in_entry = is_text_widget(focused)
		local in_scale = is_scale_widget(focused)

		-- Escape closes sub-views/prompts on active page, unfocuses entries, otherwise closes Settings
		if keyval == Gdk.KEY_Escape then
			if pages[current_page_id] and pages[current_page_id].on_key_pressed then
				if pages[current_page_id].on_key_pressed(keyval) then
					return true
				end
			end
			if in_entry then
				window:set_focus(nil)
				return true
			end
			hide_window()
			return true
		end

		-- Left / Right arrows always switch left nav menu categories (unless inside an entry or slider)
		if not in_entry and not in_scale then
			if keyval == Gdk.KEY_Left then
				step_nav_category(-1)
				return true
			elseif keyval == Gdk.KEY_Right then
				step_nav_category(1)
				return true
			end
		end

		-- Let active page handle its own shortcuts (j/k/Up/Down/Enter/D/W/R/B/S/X etc.)
		if not in_entry and pages[current_page_id] and pages[current_page_id].on_key_pressed then
			if pages[current_page_id].on_key_pressed(keyval) then
				return true
			end
		end

		-- Up / Down always scroll/navigate through the right details section (wrapping cleanly)
		if not in_entry then
			if keyval == Gdk.KEY_Down or keyval == Gdk.KEY_j then
				local page_widget = stack:get_visible_child()
				if page_widget then
					if not page_widget:child_focus(Gtk.DirectionType.TAB_FORWARD) then
						window:set_focus(nil)
						page_widget:child_focus(Gtk.DirectionType.TAB_FORWARD)
					end
					local f = window:get_focus()
					if f and Gtk.ScrolledWindow:is_type_of(page_widget) then
						ensure_widget_visible(page_widget, f)
					end
				end
				return true
			elseif keyval == Gdk.KEY_Up or keyval == Gdk.KEY_k then
				local page_widget = stack:get_visible_child()
				if page_widget then
					if not page_widget:child_focus(Gtk.DirectionType.TAB_BACKWARD) then
						window:set_focus(nil)
						page_widget:child_focus(Gtk.DirectionType.TAB_BACKWARD)
					end
					local f = window:get_focus()
					if f and Gtk.ScrolledWindow:is_type_of(page_widget) then
						ensure_widget_visible(page_widget, f)
					end
				end
				return true
			end
		elseif keyval == Gdk.KEY_Down then
			-- Allow Down arrow to escape a search/text entry instead of getting stuck
			local page_widget = stack:get_visible_child()
			if page_widget and not is_focus_in_sidebar() then
				window:set_focus(nil)
				page_widget:child_focus(Gtk.DirectionType.TAB_FORWARD)
				return true
			end
		end

		return false
	end
	keys.on_key_released = function(_, keyval)
		if not is_text_widget(window:get_focus()) then
			if pages[current_page_id] and pages[current_page_id].on_key_released then
				pages[current_page_id].on_key_released(keyval)
			end
		end
	end
	window:add_controller(keys)

	window.on_close_request = function()
		hide_window()
		return true
	end

	if not daemon_mode then
		application:hold()

		if has_glib_unix and GLibUnix.signal_add then
			GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, 10, function()
				local hint = consume_tab_hint()
				if window:get_visible() then
					if hint and hint ~= current_page_id then
						switch_page(hint)
					else
						hide_window()
					end
				else
					if hint then
						current_page_id = hint
					end
					show_window()
				end
				return true
			end)
		end
	else
		daemon_handle = {
			show = function(tab)
				if tab and pages[tab] then
					initial_tab_arg = tab
				end
				show_window()
			end,
			hide = hide_window,
			is_visible = function()
				return window:get_visible()
			end,
			toggle = function(tab)
				local target = (tab and pages[tab]) and tab or consume_tab_hint()
				if window:get_visible() then
					if target and target ~= current_page_id then
						switch_page(target, true)
					else
						hide_window()
					end
				else
					if target then
						initial_tab_arg = target
					end
					show_window()
				end
			end,
		}
	end

	if start_hidden then
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			switch_page("wifi")
			return false
		end)
	else
		show_window()
	end
end

if daemon_mode then
	app.on_activate(daemon_mode.app)
	return daemon_handle
end
return app:run({})
