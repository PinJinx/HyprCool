#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 EXPRESSIVE APP DRAWER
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

local function sanitize_ld_preload(ctx)
	local preload = GLib.getenv("LD_PRELOAD")
	if not preload or preload == "" then
		return
	end
	local kept = {}
	for entry in preload:gmatch("[^:]+") do
		if not entry:find("libgtk4-layer-shell.so", 1, true) then
			table.insert(kept, entry)
		end
	end
	if #kept == 0 then
		GLib.unsetenv("LD_PRELOAD")
		if ctx and ctx.unsetenv then
			ctx:unsetenv("LD_PRELOAD")
		end
	else
		local joined = table.concat(kept, ":")
		GLib.setenv("LD_PRELOAD", joined, true)
		if ctx and ctx.setenv then
			ctx:setenv("LD_PRELOAD", joined)
		end
	end
end

sanitize_ld_preload()

-- ==========================================
-- THEME & WALLPAPER ACCENT LOADER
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

-- ==========================================
-- APP DISCOVERY & PINNED APPS
-- ==========================================

local DATA_DIR = GLib.get_user_data_dir() .. "/hyprcool"
local PINNED_FILE = DATA_DIR .. "/pinned_apps.txt"

local function load_pinned()
	local pinned = {}
	local file = io.open(PINNED_FILE, "r")
	if not file then
		return pinned
	end
	for line in file:lines() do
		local id = line:match("^%s*(.-)%s*$")
		if id ~= "" then
			pinned[id] = true
		end
	end
	file:close()
	return pinned
end

local function save_pinned(pinned)
	GLib.mkdir_with_parents(DATA_DIR, 493)
	local file = io.open(PINNED_FILE, "w")
	if not file then
		return
	end
	for id, v in pairs(pinned) do
		if v then
			file:write(id .. "\n")
		end
	end
	file:close()
end

local function classify_app(info)
	local cats = ""
	if info.get_categories then
		cats = (info:get_categories() or ""):lower()
	end
	local name = (info:get_name() or ""):lower()
	local desc = (info:get_description() or ""):lower()
	local exec = (info:get_executable() or ""):lower()

	local is_dev = cats:find("development", 1, true)
		or cats:find("terminalemulator", 1, true)
		or name:find("term", 1, true)
		or name:find("kitty", 1, true)
		or name:find("code", 1, true)
		or exec:find("nvim", 1, true)

	local is_sys = cats:find("system", 1, true)
		or cats:find("settings", 1, true)
		or cats:find("utility", 1, true)
		or desc:find("settings", 1, true)

	if is_dev then
		return "dev", "Dev"
	elseif is_sys then
		return "system", "System"
	end
	return "apps", "App"
end

local function load_apps()
	local list = {}
	local seen = {}
	local raw = Gio.AppInfo.get_all()
	for _, info in ipairs(raw) do
		if info:should_show() then
			local id = info:get_id() or info:get_name()
			if id and not seen[id] then
				seen[id] = true
				local mode_tag, cat_label = classify_app(info)
				table.insert(list, {
					id = id,
					name = info:get_name() or id,
					desc = info:get_description() or info:get_executable() or "Application",
					exec = info:get_executable() or "",
					icon = info:get_icon(),
					mode = mode_tag,
					cat = cat_label,
					info = info,
				})
			end
		end
	end
	table.sort(list, function(a, b)
		return a.name:lower() < b.name:lower()
	end)
	return list
end

local function clear_box(box)
	local child = box:get_first_child()
	while child do
		local next_child = child:get_next_sibling()
		box:remove(child)
		child = next_child
	end
end

-- ==========================================
-- APPLICATION
-- ==========================================

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("appdrawer.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("appdrawer.css")
end)

local daemon_mode = rawget(_G, "HYPRCOOL_DAEMON")
local daemon_handle = nil

local app = daemon_mode and { on_activate = nil } or Gtk.Application({
	application_id = "io.hyprcool.appdrawer",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local all_apps = {}
	local pinned = load_pinned()
	local filtered_apps = {}
	local row_widgets = {}
	local row_cache = {}
	local scroll_idle_id = nil
	local selected_idx = 1
	local active_mode = "apps" -- "apps" | "pinned" | "system" | "dev"
	local focus_pane = "list" -- "list" | "rail"
	local rail_idx = 1 -- 1..4 modes, 5 power

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "App Drawer",
		default_width = 880,
		default_height = 560,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("drawer-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-appdrawer")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.ON_DEMAND)
		end
	end

	local shell = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 0,
	})
	shell:add_css_class("drawer-shell")
	window:set_child(shell)

	local focus_ctrl = Gtk.EventControllerFocus()
	local had_focus = false
	local hide_window
	focus_ctrl.on_enter = function()
		had_focus = true
	end
	focus_ctrl.on_leave = function()
		if had_focus and window:get_visible() then
			hide_window()
		end
	end
	window:add_controller(focus_ctrl)

	-- ======================================
	-- LEFT NAVIGATION RAIL
	-- ======================================

	local rail = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
	})
	rail:add_css_class("nav-rail")

	local rail_modes = {
		{ id = "apps", icon = "󰀻", tip = "Applications" },
		{ id = "pinned", icon = "󰐃", tip = "Pinned Apps" },
		{ id = "system", icon = "󰍹", tip = "System & Utilities" },
		{ id = "dev", icon = "󰆍", tip = "Dev & Terminal" },
	}
	local rail_buttons = {}

	for _, m in ipairs(rail_modes) do
		local btn = Gtk.Button({
			label = m.icon,
			css_classes = { "rail-btn" },
			tooltip_text = m.tip,
			focusable = false,
		})
		rail:append(btn)
		table.insert(rail_buttons, { btn = btn, mode = m.id })
	end

	local rail_spacer = Gtk.Box({ vexpand = true })
	rail:append(rail_spacer)

	local power_btn = Gtk.Button({
		label = "󰐥",
		css_classes = { "rail-btn", "rail-power" },
		tooltip_text = "Power Menu",
		focusable = false,
	})
	rail:append(power_btn)
	table.insert(rail_buttons, { btn = power_btn, mode = "power" })

	shell:append(rail)

	-- ======================================
	-- CENTER PANE (SEARCH + APP LIST)
	-- ======================================

	local center = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
		hexpand = true,
	})
	center:add_css_class("center-pane")

	local search_pill = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
	})
	search_pill:add_css_class("search-pill")

	local search_ic = Gtk.Label({ label = "󰍉", valign = Gtk.Align.CENTER })
	search_ic:add_css_class("search-icon")

	local search_entry = Gtk.Entry({
		placeholder_text = "Search applications, commands...",
		hexpand = true,
	})
	search_entry:add_css_class("search-entry")

	search_pill:append(search_ic)
	search_pill:append(search_entry)
	-- search_pill:append(tab_badge)
	center:append(search_pill)

	local scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	local list_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 4,
		hexpand = true,
		halign = Gtk.Align.FILL,
		valign = Gtk.Align.START,
	})
	scroll:set_child(list_box)
	center:append(scroll)

	shell:append(center)

	-- ======================================
	-- RIGHT PREVIEW INSPECTOR
	-- ======================================

	local preview = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
		width_request = 270,
	})
	preview:add_css_class("preview-pane")

	local prev_top = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
	--local prev_hdr = Gtk.Label({ label = "SELECTED APP", xalign = 0, hexpand = true })
	--prev_hdr:add_css_class("preview-header")
	local prev_cat = Gtk.Label({ label = "App", valign = Gtk.Align.CENTER })
	--prev_cat:add_css_class("key-badge")
	--prev_top:append(prev_hdr)
	--prev_top:append(prev_cat)
	--preview:append(prev_top)

	local prev_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
		halign = Gtk.Align.FILL,
	})
	prev_card:add_css_class("preview-card")

	local prev_img = Gtk.Image({
		pixel_size = 76,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
		margin_top = 4,
		margin_bottom = 4,
	})

	local prev_title = Gtk.Label({
		label = "",
		justify = Gtk.Justification.CENTER,
		wrap = true,
		max_width_chars = 24,
	})
	prev_title:add_css_class("preview-title")

	local prev_desc = Gtk.Label({
		label = "",
		justify = Gtk.Justification.CENTER,
		wrap = true,
		max_width_chars = 28,
	})
	prev_desc:add_css_class("preview-desc")

	prev_card:append(prev_img)
	prev_card:append(prev_title)
	prev_card:append(prev_desc)
	preview:append(prev_card)

	local launch_btn = Gtk.Button({
		label = "󰏌  Launch application",
		css_classes = { "pill-primary" },
		focusable = false,
	})
	local pin_btn = Gtk.Button({
		label = "󰐃  Pin to rail",
		css_classes = { "pill-tonal" },
		focusable = false,
	})

	preview:append(launch_btn)
	preview:append(pin_btn)

	local prev_spacer = Gtk.Box({ vexpand = true })
	preview:append(prev_spacer)

	shell:append(preview)

	-- ======================================
	-- LOGIC & ACTIONS
	-- ======================================

	local function launch_power_wheel()
		local cmd = string.format("%q --power >/dev/null 2>&1 &", BASE_DIR .. "/launch.sh")
		os.execute(cmd)
		hide_window()
	end

	local function find_terminal()
		local env_term = os.getenv("TERMINAL")
		if env_term and env_term ~= "" and GLib.find_program_in_path(env_term) then
			return env_term
		end
		local candidates = {
			"kitty",
			"alacritty",
			"foot",
			"wezterm",
			"ghostty",
			"gnome-terminal",
			"konsole",
			"xfce4-terminal",
			"xterm",
		}
		for _, term in ipairs(candidates) do
			if GLib.find_program_in_path(term) then
				return term
			end
		end
		return nil
	end

	local function strip_desktop_field_codes(cmd)
		if not cmd then
			return ""
		end
		local cleaned = cmd:gsub("%%%%", "\0")
			:gsub("%s?%%[fFuUdDnNickvm]", "")
			:gsub("@@[uU]?%s?", "")
			:gsub("%z", "%%")
			:match("^%s*(.-)%s*$")
		return cleaned or ""
	end

	local function spawn_terminal_cmd(term, cmd)
		local quoted = GLib.shell_quote(cmd)
		local full
		if term == "wezterm" then
			full = string.format("%s start -- sh -c %s", term, quoted)
		elseif term == "gnome-terminal" then
			full = string.format("%s -- sh -c %s", term, quoted)
		else
			full = string.format("%s -e sh -c %s", term, quoted)
		end
		return GLib.spawn_command_line_async(full)
	end

	local function launch_app(item)
		if not item or not item.info then
			return
		end
		local is_terminal = item.info.get_boolean and item.info:get_boolean("Terminal")
		if is_terminal then
			local term = find_terminal()
			local clean_cmd = strip_desktop_field_codes(item.info:get_commandline() or item.exec)
			if term and clean_cmd ~= "" then
				local ok, spawned, err = pcall(spawn_terminal_cmd, term, clean_cmd)
				if not ok or spawned == false then
					io.stderr:write("HyprCool appdrawer terminal launch failed: " .. tostring(err or spawned) .. "\n")
				end
				hide_window()
				return
			end
		end

		local display = Gdk.Display.get_default()
		local ctx = display and display:get_app_launch_context() or nil
		sanitize_ld_preload(ctx)
		local ok, launched, err = pcall(function()
			return item.info:launch(nil, ctx)
		end)
		if not ok or launched == false then
			io.stderr:write("HyprCool appdrawer launch failed: " .. tostring(err or launched) .. "\n")
			local fallback_cmd = strip_desktop_field_codes(item.info:get_commandline() or item.exec)
			if fallback_cmd ~= "" then
				pcall(GLib.spawn_command_line_async, fallback_cmd)
			end
		end
		hide_window()
	end

	local function update_rail_ui()
		for i, item in ipairs(rail_buttons) do
			if item.mode == active_mode then
				item.btn:add_css_class("rail-active")
			else
				item.btn:remove_css_class("rail-active")
			end
			if focus_pane == "rail" and i == rail_idx then
				item.btn:add_css_class("rail-focused")
			else
				item.btn:remove_css_class("rail-focused")
			end
		end
	end

	local function update_preview()
		local item = filtered_apps[selected_idx]
		if not item then
			prev_title:set_label("No application")
			prev_desc:set_label("Try another search or mode")
			prev_cat:set_label("—")
			prev_img:clear()
			return
		end
		if item.icon then
			prev_img:set_from_gicon(item.icon)
		else
			prev_img:set_from_icon_name("application-x-executable")
		end
		prev_title:set_label(item.name)
		prev_desc:set_label(item.desc)
		prev_cat:set_label(pinned[item.id] and "Pinned" or item.cat)
		pin_btn:set_label(pinned[item.id] and "󰐄  Unpin from rail" or "󰐃  Pin to rail")
	end

	local function ensure_selected_visible()
		local entry = row_widgets[selected_idx]
		local widget = entry and entry.btn
		if not widget then
			return
		end
		local adj = scroll:get_vadjustment()
		if not adj then
			return
		end
		local ok, bounds = pcall(function()
			return widget:compute_bounds(list_box)
		end)
		if not ok or not bounds then
			return
		end
		local y, h = bounds.origin.y, bounds.size.height
		local ps, pz = adj:get_value(), adj:get_page_size()
		if y < ps then
			adj:set_value(math.max(0, y - 4))
		elseif y + h > ps + pz then
			adj:set_value(y + h - pz + 4)
		end
	end

	local function refresh_selection()
		for i, entry in ipairs(row_widgets) do
			if i == selected_idx then
				entry.btn:add_css_class("app-selected")
				entry.tag:set_label("↵ Launch")
			else
				entry.btn:remove_css_class("app-selected")
				entry.tag:set_label(entry.default_tag)
			end
		end
		update_preview()
		if scroll_idle_id then
			GLib.Source.remove(scroll_idle_id)
			scroll_idle_id = nil
		end
		scroll_idle_id = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			scroll_idle_id = nil
			ensure_selected_visible()
			return GLib.SOURCE_REMOVE
		end)
	end

	local function get_or_create_row(item)
		local cached = row_cache[item.id]
		if cached then
			return cached
		end

		local row = Gtk.Button({
			css_classes = { "app-row" },
			hexpand = true,
			halign = Gtk.Align.FILL,
			valign = Gtk.Align.START,
			focusable = false,
		})

		local hbox = Gtk.Box({
			orientation = Gtk.Orientation.HORIZONTAL,
			spacing = 12,
			hexpand = true,
			halign = Gtk.Align.FILL,
		})

		local img = Gtk.Image({
			pixel_size = 32,
			halign = Gtk.Align.START,
			valign = Gtk.Align.CENTER,
			hexpand = false,
		})
		if item.icon then
			img:set_from_gicon(item.icon)
		else
			img:set_from_icon_name("application-x-executable")
		end

		local info = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 1,
			hexpand = true,
			halign = Gtk.Align.FILL,
			valign = Gtk.Align.CENTER,
		})
		local name_lbl = Gtk.Label({
			label = item.name,
			xalign = 0,
			hexpand = true,
			halign = Gtk.Align.FILL,
			width_chars = 1,
			ellipsize = Pango.EllipsizeMode.END,
		})
		name_lbl:add_css_class("app-name")

		local desc_lbl = Gtk.Label({
			label = item.desc,
			xalign = 0,
			hexpand = true,
			halign = Gtk.Align.FILL,
			width_chars = 1,
			ellipsize = Pango.EllipsizeMode.END,
		})
		desc_lbl:add_css_class("app-desc")

		info:append(name_lbl)
		info:append(desc_lbl)

		local def_tag = pinned[item.id] and "★ Pinned" or item.cat
		local tag_lbl = Gtk.Label({
			label = def_tag,
			valign = Gtk.Align.CENTER,
			halign = Gtk.Align.END,
		})
		tag_lbl:add_css_class("app-tag")

		hbox:append(img)
		hbox:append(info)
		hbox:append(tag_lbl)
		row:set_child(hbox)

		local entry = {
			btn = row,
			tag = tag_lbl,
			default_tag = def_tag,
			filtered_idx = nil,
		}

		row.on_clicked = function()
			local idx = entry.filtered_idx
			if not idx then
				return
			end
			if selected_idx == idx then
				launch_app(item)
			else
				selected_idx = idx
				refresh_selection()
			end
		end

		row_cache[item.id] = entry
		return entry
	end

	local function rebuild_list()
		clear_box(list_box)
		for _, entry in ipairs(row_widgets) do
			entry.filtered_idx = nil
		end
		row_widgets = {}
		filtered_apps = {}

		local q = search_entry:get_text():lower():match("^%s*(.-)%s*$")
		local is_searching = (q ~= "")
		for _, item in ipairs(all_apps) do
			local mode_ok = is_searching
				or (active_mode == "pinned" and pinned[item.id])
				or (active_mode == item.mode)

			local query_ok = (not is_searching)
				or item.name:lower():find(q, 1, true)
				or item.desc:lower():find(q, 1, true)
				or item.exec:lower():find(q, 1, true)

			if mode_ok and query_ok then
				table.insert(filtered_apps, item)
			end
		end

		table.sort(filtered_apps, function(a, b)
			if is_searching then
				local aa = (a.mode == "apps") and 1 or 0
				local ab = (b.mode == "apps") and 1 or 0
				if aa ~= ab then
					return aa > ab
				end
			end
			local pa = pinned[a.id] and 1 or 0
			local pb = pinned[b.id] and 1 or 0
			if pa ~= pb then
				return pa > pb
			end
			return a.name:lower() < b.name:lower()
		end)

		if #filtered_apps == 0 then
			local empty = Gtk.Label({
				label = active_mode == "pinned" and "No pinned apps yet.\nUse 'Pin to rail' on any app." or "No matching applications.",
				justify = Gtk.Justification.CENTER,
				margin_top = 40,
			})
			empty:add_css_class("preview-desc")
			list_box:append(empty)
			update_preview()
			return
		end

		if selected_idx > #filtered_apps then
			selected_idx = 1
		end

		for i, item in ipairs(filtered_apps) do
			local entry = get_or_create_row(item)
			entry.default_tag = pinned[item.id] and "★ Pinned" or item.cat
			entry.filtered_idx = i
			row_widgets[i] = entry
			list_box:append(entry.btn)
		end

		refresh_selection()
	end

	-- ======================================
	-- RAIL & BUTTON CALLBACKS
	-- ======================================

	for i, rb in ipairs(rail_buttons) do
		rb.btn.on_clicked = function()
			if rb.mode == "power" then
				launch_power_wheel()
			else
				active_mode = rb.mode
				rail_idx = i
				focus_pane = "list"
				selected_idx = 1
				update_rail_ui()
				rebuild_list()
				search_entry:grab_focus()
			end
		end
	end

	launch_btn.on_clicked = function()
		launch_app(filtered_apps[selected_idx])
	end

	local function toggle_pin_selected()
		local item = filtered_apps[selected_idx]
		if not item then
			return
		end
		pinned[item.id] = not pinned[item.id] or nil
		save_pinned(pinned)
		rebuild_list()
	end

	pin_btn.on_clicked = toggle_pin_selected

	search_entry.on_changed = function()
		selected_idx = 1
		rebuild_list()
	end

	-- ======================================
	-- KEYBOARD NAVIGATION (TAB <-> RAIL / LIST)
	-- ======================================

	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)

	local function has_ctrl_modifier(state)
		if type(state) == "table" then
			return state.CONTROL_MASK == true
		elseif type(state) == "number" then
			return (state & Gdk.ModifierType.CONTROL_MASK) ~= 0
		end
		return false
	end

	keys.on_key_pressed = function(_, keyval, _, state)
		if has_ctrl_modifier(state) and (keyval == Gdk.KEY_p or keyval == Gdk.KEY_P) then
			toggle_pin_selected()
			return true
		end

		if keyval == Gdk.KEY_Escape then
			if search_entry:get_text() ~= "" then
				search_entry:set_text("")
			elseif focus_pane == "rail" then
				focus_pane = "list"
				update_rail_ui()
				search_entry:grab_focus()
			else
				hide_window()
			end
			return true
		end

		if keyval == Gdk.KEY_Tab or keyval == Gdk.KEY_ISO_Left_Tab then
			if focus_pane == "list" then
				focus_pane = "rail"
				window:set_focus(nil)
			else
				focus_pane = "list"
				search_entry:grab_focus()
			end
			update_rail_ui()
			return true
		end

		if focus_pane == "rail" then
			if keyval == Gdk.KEY_Down or keyval == Gdk.KEY_j then
				rail_idx = (rail_idx % #rail_buttons) + 1
				update_rail_ui()
				return true
			elseif keyval == Gdk.KEY_Up or keyval == Gdk.KEY_k then
				rail_idx = ((rail_idx - 2) % #rail_buttons) + 1
				update_rail_ui()
				return true
			elseif keyval == Gdk.KEY_Right then
				focus_pane = "list"
				update_rail_ui()
				search_entry:grab_focus()
				return true
			elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
				local rb = rail_buttons[rail_idx]
				if rb then
					rb.btn:activate()
				end
				return true
			end
			return true
		end

		-- focus_pane == "list"
		if keyval == Gdk.KEY_Down then
			if #filtered_apps > 0 then
				selected_idx = (selected_idx % #filtered_apps) + 1
				refresh_selection()
			end
			return true
		elseif keyval == Gdk.KEY_Up then
			if #filtered_apps > 0 then
				selected_idx = ((selected_idx - 2) % #filtered_apps) + 1
				refresh_selection()
			end
			return true
		elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
			launch_app(filtered_apps[selected_idx])
			return true
		end

		return false
	end

	window:add_controller(keys)

	local hide_cleanup_timer_id = nil

	hide_window = function()
		had_focus = false
		window:set_visible(false)
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
		end
		hide_cleanup_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
			hide_cleanup_timer_id = nil
			if not window:get_visible() then
				row_cache = {}
				row_widgets = {}
				clear_box(list_box)
				collectgarbage("collect")
			end
			return GLib.SOURCE_REMOVE
		end)
	end

	local function show_window()
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
			hide_cleanup_timer_id = nil
		end
		had_focus = false
		if #all_apps == 0 then
			all_apps = load_apps()
		end
		local need_rebuild = false
		if search_entry:get_text() ~= "" then
			search_entry:set_text("")
			need_rebuild = false -- on_changed already rebuilds
		elseif active_mode ~= "apps" then
			active_mode = "apps"
			need_rebuild = true
		end
		focus_pane = "list"
		selected_idx = 1
		if need_rebuild or #row_widgets == 0 then
			rebuild_list()
		else
			refresh_selection()
		end
		update_rail_ui()
		window:set_visible(true)
		window:present()
		search_entry:grab_focus()
	end

	window.on_close_request = function()
		hide_window()
		return true
	end

	if not daemon_mode then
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
	else
		daemon_handle = {
			show = show_window,
			hide = hide_window,
			is_visible = function()
				return window:get_visible()
			end,
			toggle = function()
				if window:get_visible() then
					hide_window()
				else
					show_window()
				end
			end,
		}
	end

	local app_monitor = Gio.AppInfoMonitor.get()
	if app_monitor then
		app_monitor.on_changed = function()
			all_apps = load_apps()
			row_cache = {}
			rebuild_list()
		end
	end

	update_rail_ui()
	if start_hidden then
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			all_apps = load_apps()
			rebuild_list()
			return false
		end)
	else
		window:set_visible(true)
		window:present()
		search_entry:grab_focus()
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			all_apps = load_apps()
			rebuild_list()
			return false
		end)
	end
end

if daemon_mode then
	app.on_activate(daemon_mode.app)
	return daemon_handle
end
return app:run({})
