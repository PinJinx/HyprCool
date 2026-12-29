#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - ANDROID-STYLE QUICK SETTINGS & NOTIFICATIONS DRAWER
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
-- ASYNC HELPERS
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

local function shell_quote(path)
	return "'" .. path:gsub("'", "'\\''") .. "'"
end

local function read_uptime()
	local f = io.open("/proc/uptime", "r")
	if not f then
		return "Up --"
	end
	local line = f:read("*l")
	f:close()
	local secs = tonumber(line and line:match("^([%d%.]+)")) or 0
	local total_mins = math.floor(secs / 60)
	local hours = math.floor(total_mins / 60)
	local mins = total_mins % 60
	if hours > 0 then
		return string.format("Up %dh, %dm", hours, mins)
	end
	return string.format("Up %dm", mins)
end

-- ==========================================
-- CSS & APPLICATION
-- ==========================================

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("drawer.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("drawer.css")
end)

local daemon_mode = rawget(_G, "HYPRCOOL_DAEMON")
local daemon_handle = nil

local app = daemon_mode and { on_activate = nil } or Gtk.Application({
	application_id = "io.hyprcool.drawer",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local closing = false
	local syncing_sliders = false
	local state = {
		wifi_on = false,
		wifi_ssid = "Disconnected",
		bt_on = false,
		bt_label = "Off",
		vol_pct = 50,
		vol_muted = false,
		bright_pct = 70,
		dnd = false,
		notif_count = 0,
		swaync_running = false,
		notifications = {},
		airplane = false,
		media_status = "",
		media_title = "",
		media_artist = "",
	}
	local notif_expanded = false

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Quick Settings",
		resizable = true,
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
			LayerShell.set_namespace(window, "hyprcool-drawer")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
			LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
			LayerShell.set_anchor(window, LayerShell.Edge.LEFT, true)
			LayerShell.set_anchor(window, LayerShell.Edge.RIGHT, true)
			LayerShell.set_exclusive_zone(window, -1)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.EXCLUSIVE)
		end
	end

	-- Full-screen transparent backdrop so clicking outside closes the drawer
	local backdrop = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		hexpand = true,
		vexpand = true,
	})
	backdrop:add_css_class("drawer-backdrop")

	-- Revealer for snappy drop-down animation from Dynamic Island
	local revealer = Gtk.Revealer({
		transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN,
		transition_duration = 60,
		reveal_child = false,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.START,
		margin_top = 6,
	})

	local card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
		width_request = 430,
	})
	card:add_css_class("drawer-card")
	revealer:set_child(card)
	backdrop:append(revealer)
	window:set_child(backdrop)

	local hide_cleanup_timer_id = nil

	local function close_drawer(after_fn)
		if closing then
			return
		end
		closing = true
		revealer:set_reveal_child(false)
		GLib.timeout_add(GLib.PRIORITY_DEFAULT, 60, function()
			window:set_visible(false)
			closing = false
			if after_fn then
				after_fn()
			end
			if hide_cleanup_timer_id then
				GLib.source_remove(hide_cleanup_timer_id)
			end
			hide_cleanup_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
				hide_cleanup_timer_id = nil
				if not window:get_visible() then
					collectgarbage("collect")
				end
				return GLib.SOURCE_REMOVE
			end)
			return GLib.SOURCE_REMOVE
		end)
	end

	-- Click outside card to close
	local outside_click = Gtk.GestureClick()
	outside_click.on_pressed = function(_, _, x, y)
		local picked = backdrop:pick(x, y, Gtk.PickFlags.DEFAULT)
		if not picked or (picked ~= card and not picked:is_ancestor(card)) then
			close_drawer()
		end
	end
	backdrop:add_controller(outside_click)

	-- ======================================
	-- HEADER BAR (Uptime + Quick Actions)
	-- ======================================

	local header = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	header:add_css_class("drawer-header")

	local emblem = Gtk.Label({ label = "󰣇" })
	emblem:add_css_class("header-emblem")

	local uptime_lbl = Gtk.Label({
		label = read_uptime(),
		xalign = 0,
		hexpand = true,
	})
	uptime_lbl:add_css_class("header-uptime")

	local function make_header_btn(icon, tooltip, extra_class)
		local btn = Gtk.Button({
			label = icon,
			tooltip_text = tooltip,
			focusable = false,
			css_classes = { "header-icon-btn" },
		})
		if extra_class then
			btn:add_css_class(extra_class)
		end
		return btn
	end

	local PALETTES = {
		{ id = "adaptive-dark", icon = "󰖔", name = "Adaptive Dark", desc = "Neutral #1A1A1A + wallpaper accent" },
		{ id = "adaptive-light", icon = "󰖨", name = "Adaptive Light", desc = "Light surface + wallpaper accent" },
		{ id = "wallpaper", icon = "󰏘", name = "Wallpaper", desc = "Full wallpaper-tinted palette" },
	}
	local current_palette = wal.read_palette_mode()

	local palette_btn = Gtk.Button({
		label = "󰖔 ▾",
		tooltip_text = "Color Palette",
		focusable = false,
		css_classes = { "header-icon-btn", "palette-dropdown-btn" },
	})
	local theme_btn = make_header_btn("󰏘", "Theme Switcher")
	local keybinds_btn = make_header_btn("󰒓", "Keybinds")
	local power_btn = make_header_btn("󰐥", "Power Menu", "header-power-btn")

	header:append(emblem)
	header:append(uptime_lbl)
	header:append(palette_btn)
	header:append(theme_btn)
	header:append(keybinds_btn)
	header:append(power_btn)
	card:append(header)

	-- Palette Dropdown (Revealer + ScrolledWindow)
	local palette_revealer = Gtk.Revealer({
		transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN,
		transition_duration = 160,
		reveal_child = false,
	})

	local palette_panel = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 6,
	})
	palette_panel:add_css_class("palette-dropdown-panel")

	local palette_header_lbl = Gtk.Label({
		label = "Color Palette",
		xalign = 0,
	})
	palette_header_lbl:add_css_class("palette-dropdown-title")
	palette_panel:append(palette_header_lbl)

	local palette_scroll = Gtk.ScrolledWindow({
		hscrollbar_policy = Gtk.PolicyType.NEVER,
		vscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
		propagate_natural_height = true,
		max_content_height = 190,
	})
	palette_scroll:add_css_class("palette-scroll")

	local palette_list = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 4,
	})

	local palette_rows = {}
	local function sync_palette_ui()
		local active_meta = PALETTES[1]
		for _, meta in ipairs(PALETTES) do
			if meta.id == current_palette then
				active_meta = meta
			end
			local row = palette_rows[meta.id]
			if row then
				local is_active = (meta.id == current_palette)
				if is_active then
					row.btn:add_css_class("palette-item-active")
				else
					row.btn:remove_css_class("palette-item-active")
				end
				row.check:set_label(is_active and "󰄬" or "")
			end
		end
		palette_btn:set_label(active_meta.icon .. " ▾")
		palette_btn:set_tooltip_text("Color Palette: " .. active_meta.name)
	end

	for _, meta in ipairs(PALETTES) do
		local item_btn = Gtk.Button({
			focusable = false,
			css_classes = { "palette-item" },
		})
		local item_row = Gtk.Box({
			orientation = Gtk.Orientation.HORIZONTAL,
			spacing = 10,
		})
		local icon_lbl = Gtk.Label({
			label = meta.icon,
			valign = Gtk.Align.CENTER,
		})
		icon_lbl:add_css_class("palette-item-icon")

		local text_col = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 1,
			hexpand = true,
			valign = Gtk.Align.CENTER,
		})
		local name_lbl = Gtk.Label({
			label = meta.name,
			xalign = 0,
		})
		name_lbl:add_css_class("palette-item-name")
		local desc_lbl = Gtk.Label({
			label = meta.desc,
			xalign = 0,
		})
		desc_lbl:add_css_class("palette-item-desc")
		text_col:append(name_lbl)
		text_col:append(desc_lbl)

		local check_lbl = Gtk.Label({
			label = "",
			valign = Gtk.Align.CENTER,
		})
		check_lbl:add_css_class("palette-item-check")

		item_row:append(icon_lbl)
		item_row:append(text_col)
		item_row:append(check_lbl)
		item_btn:set_child(item_row)

		item_btn.on_clicked = function()
			current_palette = meta.id
			sync_palette_ui()
			palette_revealer:set_reveal_child(false)
			palette_btn:remove_css_class("palette-open")
			run_async({ BASE_DIR .. "/scripts/theme-palette.sh", "--set", meta.id }, function() end)
		end

		palette_rows[meta.id] = { btn = item_btn, check = check_lbl }
		palette_list:append(item_btn)
	end

	sync_palette_ui()
	palette_scroll:set_child(palette_list)
	palette_panel:append(palette_scroll)
	palette_revealer:set_child(palette_panel)
	card:append(palette_revealer)

	-- ======================================
	-- QUICK SETTINGS TILES (2x2 M3 PILLS)
	-- ======================================

	local tiles_grid = Gtk.Grid({
		row_spacing = 8,
		column_spacing = 8,
		column_homogeneous = true,
	})

	local function make_tile(icon, title, subtitle)
		local btn = Gtk.Button({
			focusable = false,
			css_classes = { "qs-tile" },
		})

		local row = Gtk.Box({
			orientation = Gtk.Orientation.HORIZONTAL,
			spacing = 10,
		})

		local badge = Gtk.Label({
			label = icon,
			valign = Gtk.Align.CENTER,
			halign = Gtk.Align.CENTER,
		})
		badge:add_css_class("qs-badge")

		local text_col = Gtk.Box({
			orientation = Gtk.Orientation.VERTICAL,
			spacing = 1,
			valign = Gtk.Align.CENTER,
			hexpand = true,
		})

		local title_lbl = Gtk.Label({
			label = title,
			xalign = 0,
			ellipsize = Pango.EllipsizeMode.END,
		})
		title_lbl:add_css_class("qs-title")

		local sub_lbl = Gtk.Label({
			label = subtitle,
			xalign = 0,
			ellipsize = Pango.EllipsizeMode.END,
		})
		sub_lbl:add_css_class("qs-sub")

		text_col:append(title_lbl)
		text_col:append(sub_lbl)
		row:append(badge)
		row:append(text_col)
		btn:set_child(row)

		return {
			btn = btn,
			badge = badge,
			title = title_lbl,
			sub = sub_lbl,
		}
	end

	local tile_wifi = make_tile("󰤨", "Internet", "Checking...")
	local tile_bt = make_tile("󰂯", "Bluetooth", "Checking...")
	local tile_sound = make_tile("󰕾", "Sound", "50%")
	local tile_dnd = make_tile("󰂚", "Do Not Disturb", "Off")

	tiles_grid:attach(tile_wifi.btn, 0, 0, 1, 1)
	tiles_grid:attach(tile_bt.btn, 1, 0, 1, 1)
	tiles_grid:attach(tile_sound.btn, 0, 1, 1, 1)
	tiles_grid:attach(tile_dnd.btn, 1, 1, 1, 1)
	card:append(tiles_grid)

	-- ======================================
	-- BIG MEDIA PLAYER PILL
	-- ======================================

	local media_pill = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 12,
	})
	media_pill:add_css_class("media-pill")

	local media_play_btn = Gtk.Button({
		label = "󰎈",
		focusable = false,
		valign = Gtk.Align.CENTER,
		tooltip_text = "Play / Pause",
		css_classes = { "media-pill-badge" },
	})

	local media_info = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})
	local media_title_lbl = Gtk.Label({
		label = "No media currently playing",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
	})
	media_title_lbl:add_css_class("media-pill-title")
	local media_artist_lbl = Gtk.Label({
		label = "Player idle",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
	})
	media_artist_lbl:add_css_class("media-pill-sub")
	media_info:append(media_title_lbl)
	media_info:append(media_artist_lbl)

	local media_controls = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 4,
		valign = Gtk.Align.CENTER,
	})
	local media_prev = Gtk.Button({ label = "󰒮", focusable = false, css_classes = { "media-ctrl-btn" } })
	local media_next = Gtk.Button({ label = "󰒭", focusable = false, css_classes = { "media-ctrl-btn" } })
	media_controls:append(media_prev)
	media_controls:append(media_next)

	media_pill:append(media_play_btn)
	media_pill:append(media_info)
	media_pill:append(media_controls)
	card:append(media_pill)

	-- ======================================
	-- NOTIFICATIONS SECTION
	-- ======================================

	local notif_header = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	notif_header:add_css_class("notif-section-header")
	local notif_hdr_ic = Gtk.Label({ label = "󰂚" })
	notif_hdr_ic:add_css_class("notif-hdr-icon")
	local notif_hdr_lbl = Gtk.Label({ label = "Notifications", xalign = 0, hexpand = true })
	notif_hdr_lbl:add_css_class("notif-hdr-title")
	local notif_open_btn = Gtk.Button({
		label = "Open",
		focusable = false,
		valign = Gtk.Align.CENTER,
		css_classes = { "pill-tonal" },
	})
	notif_header:append(notif_hdr_ic)
	notif_header:append(notif_hdr_lbl)
	notif_header:append(notif_open_btn)
	card:append(notif_header)

	local notif_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 8,
	})
	notif_card:add_css_class("section-card")

	local notif_scroll = Gtk.ScrolledWindow({
		hscrollbar_policy = Gtk.PolicyType.NEVER,
		vscrollbar_policy = Gtk.PolicyType.NEVER,
		propagate_natural_height = true,
	})
	notif_scroll:add_css_class("notif-scroll")

	local notif_list_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 6,
	})
	notif_scroll:set_child(notif_list_box)
	notif_card:append(notif_scroll)

	local notif_expand_btn = Gtk.Button({
		label = "Click to expand",
		focusable = false,
		visible = false,
		css_classes = { "notif-expand-btn" },
	})
	notif_card:append(notif_expand_btn)
	card:append(notif_card)

	local notif_footer = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	notif_footer:add_css_class("notif-footer")

	local notif_count_lbl = Gtk.Label({
		label = "0 notifications",
		xalign = 0,
		hexpand = true,
	})
	notif_count_lbl:add_css_class("footer-count")

	local silent_btn = Gtk.Button({
		label = "󰂛  Silent",
		focusable = false,
		css_classes = { "pill-tonal" },
	})
	local clear_btn = Gtk.Button({
		label = "󰎟  Clear",
		focusable = false,
		css_classes = { "pill-tonal" },
	})

	notif_footer:append(notif_count_lbl)
	notif_footer:append(silent_btn)
	notif_footer:append(clear_btn)
	card:append(notif_footer)

	local NOTIF_FILE = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hyprcool-notifications.json"

	local function get_expanded_notif_height()
		local display = Gdk.Display.get_default()
		local monitors = display and display:get_monitors()
		local mon = monitors and monitors:get_item(0)
		local geom = mon and mon:get_geometry()
		local screen_h = (geom and geom.height > 0) and geom.height or 900
		local target = math.floor(screen_h * 0.50) - 270
		return math.max(220, math.min(440, target))
	end

	local function parse_json_array(raw)
		local len = #raw
		local pos = 1
		local function skip_ws()
			while pos <= len and raw:sub(pos, pos):match("%s") do
				pos = pos + 1
			end
		end
		local parse_val
		local function parse_str()
			pos = pos + 1
			local out = {}
			while pos <= len do
				local c = raw:sub(pos, pos)
				if c == '"' then
					pos = pos + 1
					return table.concat(out)
				elseif c == "\\" then
					local nxt = raw:sub(pos + 1, pos + 1)
					if nxt == "n" or nxt == "r" then
						table.insert(out, " ")
					elseif nxt == "t" then
						table.insert(out, " ")
					elseif nxt == '"' or nxt == "\\" or nxt == "/" then
						table.insert(out, nxt)
					elseif nxt == "u" then
						pos = pos + 4
					else
						table.insert(out, nxt)
					end
					pos = pos + 2
				else
					table.insert(out, c)
					pos = pos + 1
				end
			end
			return table.concat(out)
		end
		local function parse_obj()
			pos = pos + 1
			local obj = {}
			skip_ws()
			if raw:sub(pos, pos) == "}" then
				pos = pos + 1
				return obj
			end
			while pos <= len do
				skip_ws()
				if raw:sub(pos, pos) ~= '"' then
					break
				end
				local k = parse_str()
				skip_ws()
				if raw:sub(pos, pos) == ":" then
					pos = pos + 1
				end
				obj[k] = parse_val()
				skip_ws()
				local c = raw:sub(pos, pos)
				if c == "," then
					pos = pos + 1
				elseif c == "}" then
					pos = pos + 1
					break
				else
					break
				end
			end
			return obj
		end
		parse_val = function()
			skip_ws()
			local c = raw:sub(pos, pos)
			if c == '"' then
				return parse_str()
			elseif c == "{" then
				return parse_obj()
			elseif c == "[" then
				pos = pos + 1
				local arr = {}
				skip_ws()
				if raw:sub(pos, pos) == "]" then
					pos = pos + 1
					return arr
				end
				while pos <= len do
					table.insert(arr, parse_val())
					skip_ws()
					local ch = raw:sub(pos, pos)
					if ch == "," then
						pos = pos + 1
					elseif ch == "]" then
						pos = pos + 1
						break
					else
						break
					end
				end
				return arr
			elseif c == "t" then
				pos = pos + 4
				return true
			elseif c == "f" then
				pos = pos + 5
				return false
			elseif c == "n" then
				pos = pos + 4
				return nil
			else
				local num_s = raw:match("^%-?%d+%.?%d*[eE]?[+-]?%d*", pos)
				if num_s then
					pos = pos + #num_s
					return tonumber(num_s)
				end
				pos = pos + 1
				return nil
			end
		end
		skip_ws()
		if raw:sub(pos, pos) ~= "[" then
			return {}
		end
		local ok, res = pcall(parse_val)
		return (ok and type(res) == "table") and res or {}
	end

	local function load_saved_notifications()
		local f = io.open(NOTIF_FILE, "r")
		if not f then
			return {}
		end
		local raw = f:read("*a")
		f:close()
		local parsed = parse_json_array(raw)
		local list = {}
		for _, obj in ipairs(parsed) do
			if type(obj) == "table" then
				table.insert(list, {
					id = tonumber(obj.id) or 0,
					app = tostring(obj.app or "Notification"),
					summary = tostring(obj.summary or ""),
					body = tostring(obj.body or ""),
					time = tostring(obj.time or ""),
				})
			end
		end
		return list
	end

	local function clear_box_children(box)
		local child = box:get_first_child()
		while child do
			local next_child = child:get_next_sibling()
			box:remove(child)
			child = next_child
		end
	end

	local function remove_saved_notification(nid)
		if not nid or nid == 0 then
			return
		end
		local filtered = {}
		for _, item in ipairs(state.notifications) do
			if item.id ~= nid then
				table.insert(filtered, item)
			end
		end
		state.notifications = filtered
		local cmd = string.format(
			"python3 -c 'import json,os,sys; p=sys.argv[1]; nid=int(sys.argv[2]); d=json.load(open(p)) if os.path.isfile(p) else []; d=[x for x in d if x.get(\"id\")!=nid]; json.dump(d, open(p, \"w\"))' %q %d",
			NOTIF_FILE,
			nid
		)
		GLib.spawn_command_line_async(cmd)
	end

	-- ======================================
	-- UI SYNC
	-- ======================================

	local function set_tile_active(tile, active)
		if active then
			tile.btn:add_css_class("qs-active")
		else
			tile.btn:remove_css_class("qs-active")
		end
	end

	local function render_ui()
		uptime_lbl:set_label(read_uptime())

		-- Wi-Fi
		set_tile_active(tile_wifi, state.wifi_on)
		tile_wifi.badge:set_label(state.wifi_on and "󰤨" or "󰤭")
		tile_wifi.sub:set_label(state.wifi_on and state.wifi_ssid or "Off")

		-- Bluetooth
		set_tile_active(tile_bt, state.bt_on)
		tile_bt.badge:set_label(state.bt_on and "󰂯" or "󰂲")
		tile_bt.sub:set_label(state.bt_label)

		-- Sound
		local sound_on = not state.vol_muted
		set_tile_active(tile_sound, sound_on)
		tile_sound.badge:set_label(sound_on and "󰕾" or "󰝟")
		tile_sound.sub:set_label(sound_on and (state.vol_pct .. "%") or "Muted")

		-- DND
		set_tile_active(tile_dnd, state.dnd)
		tile_dnd.badge:set_label(state.dnd and "󰂛" or "󰂚")
		tile_dnd.sub:set_label(state.dnd and "Silent" or "Normal")

		-- Media Pill
		if state.media_title ~= "" then
			media_pill:add_css_class("media-active")
			media_title_lbl:set_label(state.media_title)
			local sub = state.media_artist ~= "" and state.media_artist or state.media_status
			media_artist_lbl:set_label(sub ~= "" and sub or "Playing")
			media_play_btn:set_label(state.media_status == "Playing" and "󰏤" or "󰐊")
			media_controls:set_visible(true)
		else
			media_pill:remove_css_class("media-active")
			media_title_lbl:set_label("No media currently playing")
			media_artist_lbl:set_label("Player idle")
			media_play_btn:set_label("󰎈")
			media_controls:set_visible(false)
		end

		-- Notifications
		clear_box_children(notif_list_box)

		local items = state.notifications or {}
		local total = math.max(#items, state.notif_count)

		if not state.swaync_running and #items == 0 then
			notif_open_btn:set_label("Start")
			notif_count_lbl:set_label("Notification center offline")
			notif_expand_btn:set_visible(false)
			notif_card:set_visible(false)
			notif_scroll:set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.NEVER)
			notif_scroll:set_max_content_height(-1)
		else
			notif_open_btn:set_label("Open")
			if #items == 0 then
				notif_expand_btn:set_visible(false)
				notif_card:set_visible(false)
				notif_scroll:set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.NEVER)
				notif_scroll:set_max_content_height(-1)
				local msg = state.notif_count > 0
						and (state.notif_count .. " unread notification" .. (state.notif_count == 1 and "" or "s"))
					or (state.dnd and "Do Not Disturb is on" or "0 notifications")
				notif_count_lbl:set_label(msg)
			else
				notif_card:set_visible(true)
				notif_count_lbl:set_label(total .. " notification" .. (total == 1 and "" or "s"))

				local has_more = #items > 3
				local limit = (notif_expanded or not has_more) and #items or 3

				notif_scroll:set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
				if notif_expanded and has_more then
					notif_scroll:set_max_content_height(get_expanded_notif_height())
					notif_expand_btn:set_label("Show less  ▴")
					notif_expand_btn:set_visible(true)
				elseif has_more then
					notif_scroll:set_max_content_height(210)
					notif_expand_btn:set_label(string.format("Click to expand (+%d more)  ▾", #items - 3))
					notif_expand_btn:set_visible(true)
				else
					notif_scroll:set_max_content_height(210)
					notif_expand_btn:set_visible(false)
				end

				for i = 1, limit do
					local item = items[i]
					local row = Gtk.Box({
						orientation = Gtk.Orientation.HORIZONTAL,
						spacing = 10,
					})
					row:add_css_class("notif-item")

					local col = Gtk.Box({
						orientation = Gtk.Orientation.VERTICAL,
						spacing = 2,
						hexpand = true,
					})

					local top = Gtk.Box({
						orientation = Gtk.Orientation.HORIZONTAL,
						spacing = 6,
					})
					local app_lbl = Gtk.Label({
						label = item.app ~= "" and item.app or "Notification",
						xalign = 0,
						hexpand = true,
						ellipsize = Pango.EllipsizeMode.END,
					})
					app_lbl:add_css_class("notif-item-app")
					local time_lbl = Gtk.Label({ label = item.time or "" })
					time_lbl:add_css_class("notif-item-time")
					top:append(app_lbl)
					top:append(time_lbl)

					local sum_lbl = Gtk.Label({
						label = item.summary ~= "" and item.summary or item.app,
						xalign = 0,
						ellipsize = Pango.EllipsizeMode.END,
					})
					sum_lbl:add_css_class("notif-title")

					col:append(top)
					col:append(sum_lbl)

					if item.body and item.body ~= "" then
						local body_lbl = Gtk.Label({
							label = item.body,
							xalign = 0,
							ellipsize = Pango.EllipsizeMode.END,
						})
						body_lbl:add_css_class("notif-sub")
						col:append(body_lbl)
					end

					local dismiss_btn = Gtk.Button({
						label = "󰅖",
						focusable = false,
						valign = Gtk.Align.CENTER,
						tooltip_text = "Dismiss",
						css_classes = { "notif-dismiss-btn" },
					})
					dismiss_btn.on_clicked = function()
						if item.id and item.id > 0 then
							GLib.spawn_command_line_async("swaync-client --close " .. tostring(item.id))
						end
						remove_saved_notification(item.id)
						state.notif_count = math.max(0, state.notif_count - 1)
						render_ui()
					end

					row:append(col)
					row:append(dismiss_btn)
					notif_list_box:append(row)
				end
			end
		end

		if state.dnd then
			silent_btn:add_css_class("pill-active")
		else
			silent_btn:remove_css_class("pill-active")
		end
	end

	-- ======================================
	-- DATA REFRESHERS (ALL ASYNC)
	-- ======================================

	local function refresh_all()
		-- 1. Wi-Fi
		run_async({ "nmcli", "radio", "wifi" }, function(ok, out)
			state.wifi_on = ok and out:match("enabled") ~= nil
			if state.wifi_on then
				run_async({ "nmcli", "-t", "-f", "ACTIVE,SSID", "dev", "wifi", "list", "--rescan", "no" }, function(wok, wout)
					local ssid = "Disconnected"
					if wok then
						for line in wout:gmatch("[^\r\n]+") do
							local s = line:match("^yes:(.+)$")
							if s and s ~= "" then
								ssid = s
								break
							end
						end
					end
					state.wifi_ssid = ssid
					render_ui()
				end)
			else
				state.wifi_ssid = "Off"
				render_ui()
			end
		end)

		-- 2. Bluetooth
		run_async({ "bluetoothctl", "show" }, function(ok, out)
			state.bt_on = ok and out:match("Powered:%s*yes") ~= nil
			if state.bt_on then
				run_async({ "bluetoothctl", "devices", "Connected" }, function(dok, dout)
					local dev = dok and dout:match("Device%s+%S+%s+([^\r\n]+)") or nil
					state.bt_label = (dev and dev ~= "") and dev or "On"
					render_ui()
				end)
			else
				state.bt_label = "Off"
				render_ui()
			end
		end)

		-- 3. Volume
		run_async({ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" }, function(ok, out)
			if ok then
				local v = tonumber(out:match("Volume:%s*([%d%.]+)"))
				if v then
					state.vol_pct = math.max(0, math.min(100, math.floor(v * 100 + 0.5)))
				end
				state.vol_muted = out:match("%[MUTED%]") ~= nil
				render_ui()
			end
		end)

		-- 4. Brightness
		run_async({ "brightnessctl", "-m" }, function(ok, out)
			if ok then
				local pct = tonumber(out:match("(%d+)%%"))
				if pct then
					state.bright_pct = math.max(1, math.min(100, pct))
					render_ui()
				end
			end
		end)

		-- 5. SwayNC notifications & DND
		state.notifications = load_saved_notifications()
		run_async({ "swaync-client", "-sw", "-c" }, function(ok, out)
			if ok then
				state.swaync_running = true
				state.notif_count = tonumber(out:match("(%d+)")) or 0
				if state.notif_count == 0 and #state.notifications > 0 then
					state.notifications = {}
					os.remove(NOTIF_FILE)
				end
				run_async({ "swaync-client", "-sw", "-D" }, function(dok, dout)
					if dok then
						state.dnd = dout:match("true") ~= nil
					end
					render_ui()
				end)
			else
				state.swaync_running = false
				state.notif_count = 0
				render_ui()
			end
		end)

		-- 6. Airplane mode
		run_async({ "rfkill", "-J" }, function(ok, out)
			if ok then
				local has_dev = out:match('"soft"%s*:') ~= nil
				local all_blocked = has_dev and (out:match('"soft"%s*:%s*"unblocked"') == nil)
				state.airplane = all_blocked
				render_ui()
			end
		end)

		-- 7. Media
		run_async({ "playerctl", "status" }, function(ok, sout)
			state.media_status = ok and (sout:match("^%s*(.-)%s*$") or "") or ""
			if state.media_status ~= "" then
				run_async({ "playerctl", "metadata", "--format", "{{title}}|{{artist}}" }, function(mok, mout)
					if mok then
						local t, a = mout:match("^(.-)|(.-)[\r\n]*$")
						state.media_title = t or ""
						state.media_artist = a or ""
					end
					render_ui()
				end)
			else
				state.media_title = ""
				state.media_artist = ""
				render_ui()
			end
		end)
	end

	-- ======================================
	-- INTERACTIONS
	-- ======================================

	palette_btn.on_clicked = function()
		local next_open = not palette_revealer:get_reveal_child()
		if next_open then
			current_palette = wal.read_palette_mode()
			sync_palette_ui()
			palette_btn:add_css_class("palette-open")
		else
			palette_btn:remove_css_class("palette-open")
		end
		palette_revealer:set_reveal_child(next_open)
	end

	theme_btn.on_clicked = function()
		close_drawer(function()
			GLib.spawn_command_line_async(shell_quote(BASE_DIR .. "/launch.sh") .. " --themeswitcher")
		end)
	end

	keybinds_btn.on_clicked = function()
		close_drawer(function()
			GLib.spawn_command_line_async(shell_quote(BASE_DIR .. "/launch.sh") .. " --keybinds")
		end)
	end

	power_btn.on_clicked = function()
		close_drawer(function()
			GLib.spawn_command_line_async(shell_quote(BASE_DIR .. "/launch.sh") .. " --power")
		end)
	end

	-- Tiles
	tile_wifi.btn.on_clicked = function()
		close_drawer(function()
			GLib.spawn_command_line_async(shell_quote(BASE_DIR .. "/launch.sh") .. " --wifi")
		end)
	end
	local wifi_rclick = Gtk.GestureClick({ button = 3 })
	wifi_rclick.on_released = function()
		local next_state = state.wifi_on and "off" or "on"
		run_async({ "nmcli", "radio", "wifi", next_state }, function()
			refresh_all()
		end)
	end
	tile_wifi.btn:add_controller(wifi_rclick)

	tile_bt.btn.on_clicked = function()
		local next_state = state.bt_on and "off" or "on"
		run_async({ "bluetoothctl", "power", next_state }, function()
			GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, function()
				refresh_all()
				return GLib.SOURCE_REMOVE
			end)
		end)
	end

	tile_sound.btn.on_clicked = function()
		run_async({ "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle" }, function()
			refresh_all()
		end)
	end

	tile_dnd.btn.on_clicked = function()
		run_async({ "swaync-client", "-sw", "-d" }, function()
			refresh_all()
		end)
	end

	-- Media pill actions
	media_play_btn.on_clicked = function()
		if state.media_title ~= "" then
			run_async({ "playerctl", "play-pause" }, function()
				GLib.timeout_add(GLib.PRIORITY_DEFAULT, 180, function()
					refresh_all()
					return GLib.SOURCE_REMOVE
				end)
			end)
		end
	end
	media_prev.on_clicked = function()
		run_async({ "playerctl", "previous" }, function()
			GLib.timeout_add(GLib.PRIORITY_DEFAULT, 180, function()
				refresh_all()
				return GLib.SOURCE_REMOVE
			end)
		end)
	end
	media_next.on_clicked = function()
		run_async({ "playerctl", "next" }, function()
			GLib.timeout_add(GLib.PRIORITY_DEFAULT, 180, function()
				refresh_all()
				return GLib.SOURCE_REMOVE
			end)
		end)
	end

	-- Notifications actions
	notif_open_btn.on_clicked = function()
		if state.swaync_running then
			close_drawer(function()
				GLib.spawn_command_line_async("swaync-client -sw -t")
			end)
		else
			GLib.spawn_command_line_async("swaync >/dev/null 2>&1 &")
			GLib.timeout_add(GLib.PRIORITY_DEFAULT, 400, function()
				refresh_all()
				return GLib.SOURCE_REMOVE
			end)
		end
	end

	silent_btn.on_clicked = function()
		run_async({ "swaync-client", "-sw", "-d" }, function()
			refresh_all()
		end)
	end

	notif_expand_btn.on_clicked = function()
		notif_expanded = not notif_expanded
		render_ui()
	end

	clear_btn.on_clicked = function()
		state.notifications = {}
		state.notif_count = 0
		notif_expanded = false
		os.remove(NOTIF_FILE)
		render_ui()
		run_async({ "swaync-client", "-sw", "-C" }, function()
			refresh_all()
		end)
	end

	-- Keyboard Escape to close
	local keys = Gtk.EventControllerKey()
	keys.on_key_pressed = function(_, keyval)
		if keyval == Gdk.KEY_Escape then
			close_drawer()
			return true
		end
		return false
	end
	window:add_controller(keys)

	local function show_drawer()
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
			hide_cleanup_timer_id = nil
		end
		closing = false
		notif_expanded = false
		current_palette = wal.read_palette_mode()
		sync_palette_ui()
		palette_revealer:set_reveal_child(false)
		palette_btn:remove_css_class("palette-open")
		uptime_lbl:set_label(read_uptime())
		revealer:set_reveal_child(false)
		window:set_visible(true)
		window:present()
		refresh_all()
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			revealer:set_reveal_child(true)
			return GLib.SOURCE_REMOVE
		end)
	end

	window.on_close_request = function()
		close_drawer()
		return true
	end

	if not daemon_mode then
		application:hold()

		if has_glib_unix and GLibUnix.signal_add then
			GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, 10, function()
				if window:get_visible() then
					close_drawer()
				else
					show_drawer()
				end
				return true
			end)
		end
	else
		daemon_handle = {
			show = show_drawer,
			hide = close_drawer,
			is_visible = function()
				return window:get_visible()
			end,
			toggle = function()
				if window:get_visible() then
					close_drawer()
				else
					show_drawer()
				end
			end,
		}
	end

	if start_hidden then
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			refresh_all()
			return false
		end)
	else
		show_drawer()
	end
end

if daemon_mode then
	app.on_activate(daemon_mode.app)
	return daemon_handle
end
return app:run({})
