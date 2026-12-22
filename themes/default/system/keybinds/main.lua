#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 KEYBINDS STUDIO
-- GTK 4 + LuaGObject (+ optional Gtk4LayerShell)
-- ==========================================

local LG = require("LuaGObject")

local has_layer_shell, LayerShell = pcall(LG.require, "Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local Gdk = LG.require("Gdk", "4.0")
local Pango = LG.require("Pango", "1.0")
local Gio = LG.Gio
local GLib = LG.GLib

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
local HYPRCOOL_CFG = BASE_DIR .. "/hyprcool.lua"
local CUSTOM_BINDS_FILE = BASE_DIR .. "/configs/custom_keybinds.lua"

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
-- ASYNC & CUSTOM KEYBINDS PERSISTENCE
-- ==========================================

local function run_async(argv, callback)
	local proc, err = Gio.Subprocess.new(
		argv,
		Gio.SubprocessFlags.STDOUT_PIPE + Gio.SubprocessFlags.STDERR_PIPE
	)
	if not proc then
		if callback then
			callback(false, "", tostring(err or "Failed"))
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

local function lua_quote(s)
	return string.format("%q", s or "")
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

local function format_hl_dsp(disp, clean_arg)
	if disp == "exec" then
		return string.format("hl.dsp.exec_cmd(%s)", lua_quote(clean_arg))
	elseif disp == "killactive" then
		return "hl.dsp.window.close()"
	elseif disp == "togglefloating" then
		return 'hl.dsp.window.float({ action = "toggle" })'
	elseif disp == "fullscreen" then
		if clean_arg == "1" then
			return 'hl.dsp.window.fullscreen({ action = "toggle", mode = "maximized" })'
		end
		return 'hl.dsp.window.fullscreen({ action = "toggle" })'
	elseif disp == "movetoworkspace" then
		local ws = tonumber(clean_arg)
		return string.format("hl.dsp.window.move({ workspace = %s })", ws and tostring(ws) or lua_quote(clean_arg))
	elseif disp == "focuscurrentorlast" then
		return "hl.dsp.focus({ last = true })"
	elseif disp == "workspace" then
		local ws = tonumber(clean_arg)
		return string.format("hl.dsp.focus({ workspace = %s })", ws and tostring(ws) or lua_quote(clean_arg))
	end
	local cmd_str = "hyprctl dispatch " .. disp .. (clean_arg ~= "" and (" " .. clean_arg) or "")
	return string.format("hl.dsp.exec_cmd(%s)", lua_quote(cmd_str))
end

local function save_custom_binds(list)
	GLib.mkdir_with_parents(BASE_DIR .. "/configs", 493)
	local file = io.open(CUSTOM_BINDS_FILE, "w")
	if not file then
		return false
	end
	file:write("-- Auto-generated by HyprCool Keybinds UI\n")
	file:write("-- Custom and overridden keybindings\n\n")
	for _, b in ipairs(list) do
		local clean_desc = (b.desc or ""):gsub("[\t\r\n]", " ")
		local clean_arg = (b.arg or ""):gsub("[\t\r\n]", " ")
		file:write(
			string.format(
				"-- HYPRCOOL_META\t%s\t%s\t%s\t%s\t%s\t%s\n",
				b.id,
				b.old_combo or "",
				b.combo,
				b.dispatcher,
				clean_arg,
				clean_desc
			)
		)
		if b.old_combo and b.old_combo ~= "" then
			file:write(string.format("pcall(hl.unbind, %s)\n", lua_quote(b.old_combo)))
		end
		file:write(string.format("hl.bind(%s, %s)\n\n", lua_quote(b.combo), format_hl_dsp(b.dispatcher, clean_arg)))
	end
	file:close()
	return true
end

-- ==========================================
-- SANDBOXED LUA CONFIG PARSER (NO hl.dispatcher)
-- ==========================================

local function combo_to_parts(combo_str)
	local mods = { SUPER = false, SHIFT = false, CTRL = false, ALT = false }
	local trigger = ""
	for part in (combo_str or ""):gmatch("[^+]+") do
		local t = part:match("^%s*(.-)%s*$")
		local u = t:upper()
		if u == "SUPER" or u == "MOD4" then
			mods.SUPER = true
		elseif u == "SHIFT" then
			mods.SHIFT = true
		elseif u == "CTRL" or u == "CONTROL" then
			mods.CTRL = true
		elseif u == "ALT" or u == "MOD1" then
			mods.ALT = true
		elseif t ~= "" then
			trigger = t
		end
	end
	return mods, trigger
end

local function parts_to_keys(mods, trigger)
	local out = {}
	if mods.SUPER then
		table.insert(out, "SUPER")
	end
	if mods.CTRL then
		table.insert(out, "CTRL")
	end
	if mods.ALT then
		table.insert(out, "ALT")
	end
	if mods.SHIFT then
		table.insert(out, "SHIFT")
	end
	if trigger and trigger ~= "" then
		table.insert(out, trigger)
	end
	return out
end

local function keys_to_combo(keys_tbl)
	return table.concat(keys_tbl, " + ")
end

local function read_file_lines(path)
	local lines = {}
	local f = io.open(path, "r")
	if not f then
		return lines
	end
	for l in f:lines() do
		table.insert(lines, l)
	end
	f:close()
	return lines
end

local function comment_above(lines_cache, path, line_num)
	if not path or not line_num then
		return nil
	end
	if not lines_cache[path] then
		lines_cache[path] = read_file_lines(path)
	end
	local lines = lines_cache[path]
	for offset = 1, 3 do
		local l = lines[line_num - offset]
		if l then
			local c = l:match("^%s*%-%-+%s*(.+)$")
			if c and not c:match("^%-%-%-") and not c:match("^HYPRCOOL_META") and not c:match("^Auto%-generated") then
				return c
			end
		end
	end
	return nil
end

local function classify_bind(disp, arg_s, trigger)
	local d = (disp or ""):lower()
	local a = (arg_s or ""):lower()
	local t = (trigger or ""):lower()
	if d:find("workspace", 1, true) or d == "movetoworkspace" then
		return "Workspaces", "󰖯"
	elseif t:find("xf86audio", 1, true) or t:find("xf86monbrightness", 1, true) or a:find("wpctl", 1, true) or a:find("brightnessctl", 1, true) then
		return "Media", "󰕾"
	elseif d == "exec" then
		if a:find("kitty", 1, true) then
			return "Apps", "󰆍"
		elseif a:find("nautilus", 1, true) or a:find("dolphin", 1, true) then
			return "Apps", "󰉋"
		elseif a:find("brave", 1, true) or a:find("firefox", 1, true) then
			return "Apps", "󰈹"
		elseif a:find("appdrawer", 1, true) or a:find("rofi", 1, true) then
			return "Apps", "󰀻"
		elseif a:find("power", 1, true) or a:find("hyprshutdown", 1, true) then
			return "Apps", "󰐥"
		elseif a:find("wifi", 1, true) then
			return "Apps", "󰤨"
		elseif a:find("calendar", 1, true) then
			return "Apps", "󰃭"
		end
		return "Apps", "󰀻"
	elseif d == "killactive" then
		return "Windows", "󰅖"
	elseif d == "togglefloating" or d == "fullscreen" then
		return "Windows", "󰖲"
	end
	return "Windows", "󰌌"
end

local function pretty_title(disp, arg_s, comment)
	if comment and comment ~= "" and comment ~= "HyprCool Panels" then
		return comment
	end
	if disp == "exec" then
		local a = arg_s or ""
		if a:find("--settings", 1, true) then
			return "HyprCool Settings"
		elseif a:find("--keybinds", 1, true) then
			return "HyprCool Keybinds"
		elseif a:find("--calendar", 1, true) then
			return "HyprCool Calendar"
		elseif a:find("--wifi", 1, true) then
			return "HyprCool Wi-Fi"
		elseif a:find("--power", 1, true) then
			return "HyprCool Power Menu"
		elseif a:find("--drawer", 1, true) then
			return "HyprCool Quick Drawer"
		elseif a:find("--wallpaper", 1, true) then
			return "HyprCool Wallpaper Picker"
		elseif a:find("--appdrawer", 1, true) then
			return "HyprCool App Drawer"
		elseif a:find("themeswitcher.lua", 1, true) then
			return "HyprCool Theme Switcher"
		end
		local cmd = a:match("([^/]+)$") or a
		return "Run " .. cmd
	elseif disp == "killactive" then
		return "Close Active Window"
	elseif disp == "togglefloating" then
		return "Toggle Floating Window"
	elseif disp == "fullscreen" then
		return arg_s == "1" and "Maximize Window" or "Toggle Fullscreen"
	elseif disp == "workspace" then
		return "Workspace " .. (arg_s or "")
	elseif disp == "movetoworkspace" then
		return "Move to Workspace " .. (arg_s or "")
	elseif disp == "focuscurrentorlast" then
		return "Previous Window"
	elseif disp == "movewindow" then
		return "Drag Window (Mouse)"
	elseif disp == "resizewindow" then
		return "Resize Window (Mouse)"
	end
	return disp
end

local function load_keybinds()
	local binds = {}
	local custom_list = load_custom_binds()
	local custom_by_combo = {}
	for _, cb in ipairs(custom_list) do
		custom_by_combo[cb.combo] = cb
	end

	local lines_cache = {}
	local env = {}
	setmetatable(env, { __index = _G })

	env.hl = {
		config = function() end,
		layer_rule = function() end,
		monitor = function() end,
		env = function() end,
		curve = function() end,
		animation = function() end,
		on = function() end,
		exec_cmd = function() end,
		dsp = {
			exec_cmd = function(cmd)
				return { disp = "exec", arg = tostring(cmd or "") }
			end,
			window = {
				close = function()
					return { disp = "killactive", arg = "" }
				end,
				float = function()
					return { disp = "togglefloating", arg = "" }
				end,
				fullscreen = function(o)
					return { disp = "fullscreen", arg = (o and o.mode == "maximized") and "1" or "0" }
				end,
				move = function(o)
					return { disp = "movetoworkspace", arg = tostring(o and o.workspace or "") }
				end,
				drag = function()
					return { disp = "movewindow", arg = "mouse" }
				end,
				resize = function()
					return { disp = "resizewindow", arg = "mouse" }
				end,
			},
			focus = function(o)
				if o and o.last then
					return { disp = "focuscurrentorlast", arg = "" }
				end
				return { disp = "workspace", arg = tostring(o and o.workspace or "") }
			end,
		},
		unbind = function(combo)
			local mods, trig = combo_to_parts(combo)
			local norm = keys_to_combo(parts_to_keys(mods, trig))
			for idx = #binds, 1, -1 do
				if binds[idx].combo == norm then
					table.remove(binds, idx)
				end
			end
		end,
		bind = function(combo, dsp_obj, opts)
			if opts and opts.mouse then
				return
			end
			local info = debug.getinfo(2, "Sl")
			local src = info and info.source and info.source:gsub("^@", "") or ""
			local line_num = info and info.currentline or 0

			local mods, trig = combo_to_parts(combo)
			local keys = parts_to_keys(mods, trig)
			local norm_combo = keys_to_combo(keys)
			local disp = type(dsp_obj) == "table" and dsp_obj.disp or "exec"
			local arg_s = type(dsp_obj) == "table" and dsp_obj.arg or ""

			local cb = custom_by_combo[norm_combo]
			local eff_disp = cb and cb.dispatcher or disp
			local eff_arg = cb and cb.arg or arg_s
			local cmt = cb and cb.desc ~= "" and cb.desc or comment_above(lines_cache, src, line_num)
			local title = pretty_title(eff_disp, eff_arg, cmt)
			local cat, icon = classify_bind(eff_disp, eff_arg, trig)

			table.insert(binds, {
				keys = keys,
				mods = mods,
				trigger = trig,
				combo = norm_combo,
				title = title,
				dispatcher = eff_disp,
				arg = eff_arg,
				line = line_num,
				cat = cat,
				icon = icon,
				custom_id = cb and cb.id or nil,
			})
		end,
	}

	env.dofile = function(path)
		local fn = loadfile(path, "t", env)
		if fn then
			pcall(fn)
		end
	end

	env.dofile(HYPRCOOL_CFG)
	return binds
end

-- ==========================================
-- SAFE MODIFIER & KEY RECORDER HELPERS
-- ==========================================

local MODIFIER_KEYVALS = {
	[Gdk.KEY_Shift_L] = true,
	[Gdk.KEY_Shift_R] = true,
	[Gdk.KEY_Control_L] = true,
	[Gdk.KEY_Control_R] = true,
	[Gdk.KEY_Alt_L] = true,
	[Gdk.KEY_Alt_R] = true,
	[Gdk.KEY_Super_L] = true,
	[Gdk.KEY_Super_R] = true,
	[Gdk.KEY_Meta_L] = true,
	[Gdk.KEY_Meta_R] = true,
	[Gdk.KEY_Hyper_L] = true,
	[Gdk.KEY_Hyper_R] = true,
}

local function has_mod(state, name, mask)
	if type(state) == "table" then
		return state[name] == true
	elseif type(state) == "number" then
		return (state & mask) ~= 0
	end
	return false
end

local function normalize_keyval_name(keyval)
	local name = Gdk.keyval_name(keyval) or ""
	if name == "ISO_Left_Tab" then
		return "Tab"
	elseif #name == 1 and name:match("%a") then
		return name:upper()
	end
	return name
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
-- APPLICATION
-- ==========================================

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("keybinds.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("keybinds.css")
end)

local app = Gtk.Application({
	application_id = "io.hyprcool.keybinds",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local all_binds = load_keybinds()
	local filtered_binds = {}
	local row_widgets = {}
	local selected_idx = 1
	local categories = { "All", "Windows", "Workspaces", "Apps", "Media" }
	local active_cat_idx = 1
	local cat_buttons = {}

	-- Inspector state
	local current_bind = nil
	local is_new_mode = false
	local edit_mods = { SUPER = false, SHIFT = false, CTRL = false, ALT = false }
	local edit_trigger = ""
	local recording = false

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Keybinds",
		default_width = 920,
		default_height = 620,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("kb-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-keybinds")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.ON_DEMAND)
		end
	end

	local shell = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 0,
	})
	shell:add_css_class("kb-shell")
	window:set_child(shell)

	local focus_ctrl = Gtk.EventControllerFocus()
	local had_focus = false
	focus_ctrl.on_enter = function()
		had_focus = true
	end
	focus_ctrl.on_leave = function()
		if had_focus and not recording then
			application:quit()
		end
	end
	window:add_controller(focus_ctrl)

	-- ======================================
	-- LEFT PANE (SEARCH + CHIPS + LIST)
	-- ======================================

	local left_pane = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
		hexpand = true,
	})
	left_pane:add_css_class("kb-left-pane")

	local top_search_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })

	local search_pill = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 10, hexpand = true })
	search_pill:add_css_class("kb-search-pill")
	local search_ic = Gtk.Label({ label = "󰍉" })
	search_ic:add_css_class("kb-search-icon")
	local search_entry = Gtk.Entry({
		placeholder_text = "Search keybinds, actions, dispatchers, or keys...",
		hexpand = true,
	})
	search_entry:add_css_class("kb-search-entry")
	search_pill:append(search_ic)
	search_pill:append(search_entry)

	local new_bind_btn = Gtk.Button({
		label = "󰐕  Add",
		css_classes = { "pill-primary" },
		tooltip_text = "Create new keybind",
		focusable = false,
	})

	top_search_row:append(search_pill)
	top_search_row:append(new_bind_btn)
	left_pane:append(top_search_row)

	local cat_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 6 })
	for i, cat in ipairs(categories) do
		local chip = Gtk.Button({
			label = cat,
			css_classes = { "cat-chip" },
			focusable = false,
		})
		if i == active_cat_idx then
			chip:add_css_class("cat-active")
		end
		cat_row:append(chip)
		cat_buttons[i] = chip
	end
	left_pane:append(cat_row)

	local scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	local list_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
	})
	scroll:set_child(list_box)
	left_pane:append(scroll)

	shell:append(left_pane)

	-- ======================================
	-- RIGHT INSPECTOR / EDITOR PANE
	-- ======================================

	local right_pane = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
		width_request = 300,
	})
	right_pane:add_css_class("kb-right-pane")

	local insp_title_entry = Gtk.Entry({
		placeholder_text = "Keybind title...",
	})
	insp_title_entry:add_css_class("insp-title")

	local insp_status = Gtk.Label({
		label = "No keybind conflicts detected.",
		xalign = 0,
		wrap = true,
	})
	insp_status:add_css_class("insp-status")

	local mod_lbl = Gtk.Label({ label = "Modifiers", xalign = 0 })
	mod_lbl:add_css_class("insp-label")

	local mod_grid = Gtk.Grid({
		row_spacing = 6,
		column_spacing = 6,
		column_homogeneous = true,
	})
	local mod_names = { "SUPER", "SHIFT", "CTRL", "ALT" }
	local mod_btns = {}
	for idx, m in ipairs(mod_names) do
		local btn = Gtk.Button({
			label = m,
			css_classes = { "mod-pill" },
			focusable = false,
		})
		mod_btns[m] = btn
		mod_grid:attach(btn, (idx - 1) % 2, math.floor((idx - 1) / 2), 1, 1)
	end

	local trig_lbl = Gtk.Label({ label = "Trigger key", xalign = 0 })
	trig_lbl:add_css_class("insp-label")

	local trigger_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 6 })
	trigger_box:add_css_class("trigger-box")

	local trigger_key_lbl = Gtk.Label({
		label = "RETURN",
		xalign = 0,
		hexpand = true,
		ellipsize = Pango.EllipsizeMode.END,
	})
	trigger_key_lbl:add_css_class("trigger-key-lbl")

	local clear_rec_btn = Gtk.Button({
		label = "󰃢",
		css_classes = { "rec-clear-btn" },
		tooltip_text = "Clear recorded keys",
		focusable = false,
	})

	local rec_btn = Gtk.Button({
		label = "Record",
		css_classes = { "rec-mini-btn" },
		focusable = false,
	})

	trigger_box:append(trigger_key_lbl)
	trigger_box:append(clear_rec_btn)
	trigger_box:append(rec_btn)

	local disp_lbl = Gtk.Label({ label = "Dispatcher & arguments", xalign = 0 })
	disp_lbl:add_css_class("insp-label")

	local disp_card = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 4 })
	disp_card:add_css_class("disp-card")

	local disp_entry = Gtk.Entry({ placeholder_text = "exec" })
	disp_entry:add_css_class("disp-entry")
	local arg_entry = Gtk.Entry({ placeholder_text = "Command or arguments (e.g. kitty)" })
	arg_entry:add_css_class("arg-entry")

	disp_card:append(disp_entry)
	disp_card:append(arg_entry)

	local right_spacer = Gtk.Box({ vexpand = true })

	local save_btn = Gtk.Button({
		label = "󰆓  Save keybind",
		css_classes = { "pill-primary" },
		focusable = false,
	})

	local remove_btn = Gtk.Button({
		label = "󰩺  Remove bind",
		css_classes = { "pill-tonal" },
		focusable = false,
	})

	right_pane:append(insp_title_entry)
	right_pane:append(insp_status)
	right_pane:append(mod_lbl)
	right_pane:append(mod_grid)
	right_pane:append(trig_lbl)
	right_pane:append(trigger_box)
	right_pane:append(disp_lbl)
	right_pane:append(disp_card)
	right_pane:append(right_spacer)
	right_pane:append(save_btn)
	right_pane:append(remove_btn)

	shell:append(right_pane)

	-- ======================================
	-- INSPECTOR & CONFLICT LOGIC
	-- ======================================

	local function update_conflict_status()
		local combo = keys_to_combo(parts_to_keys(edit_mods, edit_trigger))
		if edit_trigger == "" then
			insp_status:set_label("Select or record a trigger key.")
			insp_status:remove_css_class("conflict")
			return
		end
		for _, b in ipairs(all_binds) do
			if b.combo == combo and (is_new_mode or not current_bind or b.combo ~= current_bind.combo) then
				insp_status:set_label("Conflict: bound to " .. b.title)
				insp_status:add_css_class("conflict")
				return
			end
		end
		insp_status:set_label("No keybind conflicts detected.")
		insp_status:remove_css_class("conflict")
	end

	local function refresh_inspector_controls()
		for _, m in ipairs(mod_names) do
			if edit_mods[m] then
				mod_btns[m]:add_css_class("mod-active")
			else
				mod_btns[m]:remove_css_class("mod-active")
			end
		end
		if recording then
			trigger_box:add_css_class("recording")
			rec_btn:add_css_class("rec-active")
			rec_btn:set_label("Done")
			trigger_key_lbl:set_label(edit_trigger ~= "" and edit_trigger or "Press any key...")
		else
			trigger_box:remove_css_class("recording")
			rec_btn:remove_css_class("rec-active")
			rec_btn:set_label("Record")
			trigger_key_lbl:set_label(edit_trigger ~= "" and edit_trigger or "None")
		end
		update_conflict_status()
	end

	local function set_recording(val)
		recording = val
		if has_layer_shell and LayerShell.is_layer_window(window) then
			LayerShell.set_keyboard_mode(
				window,
				recording and LayerShell.KeyboardMode.EXCLUSIVE or LayerShell.KeyboardMode.ON_DEMAND
			)
		end
		refresh_inspector_controls()
	end

	local function load_into_inspector(bind, new_mode)
		is_new_mode = new_mode
		current_bind = bind
		if recording then
			set_recording(false)
		else
			recording = false
		end
		if new_mode or not bind then
			edit_mods = { SUPER = true, SHIFT = false, CTRL = false, ALT = false }
			edit_trigger = ""
			insp_title_entry:set_text("")
			disp_entry:set_text("exec")
			arg_entry:set_text("")
			remove_btn:set_visible(false)
			insp_title_entry:grab_focus()
		else
			edit_mods = {
				SUPER = bind.mods.SUPER,
				SHIFT = bind.mods.SHIFT,
				CTRL = bind.mods.CTRL,
				ALT = bind.mods.ALT,
			}
			edit_trigger = bind.trigger
			insp_title_entry:set_text(bind.title)
			disp_entry:set_text(bind.dispatcher)
			arg_entry:set_text(bind.arg)
			remove_btn:set_visible(bind.custom_id ~= nil)
		end
		refresh_inspector_controls()
	end

	-- ======================================
	-- LIST RENDERING
	-- ======================================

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
		local y, h = alloc.y, alloc.height
		local ps, pz = adj:get_value(), adj:get_page_size()
		if y < ps then
			adj:set_value(y)
		elseif y + h > ps + pz then
			adj:set_value(y + h - pz)
		end
	end

	local function refresh_selection()
		for i, w in ipairs(row_widgets) do
			if i == selected_idx then
				w:add_css_class("kb-selected")
			else
				w:remove_css_class("kb-selected")
			end
		end
		if filtered_binds[selected_idx] then
			load_into_inspector(filtered_binds[selected_idx], false)
		end
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			ensure_selected_visible()
			return GLib.SOURCE_REMOVE
		end)
	end

	local function rebuild_list()
		clear_box(list_box)
		row_widgets = {}
		filtered_binds = {}

		local cat = categories[active_cat_idx]
		local q = search_entry:get_text():lower():match("^%s*(.-)%s*$")

		for _, b in ipairs(all_binds) do
			local cat_ok = (cat == "All") or (b.cat == cat)
			local key_str = table.concat(b.keys, " "):lower()
			local q_ok = (q == "")
				or b.title:lower():find(q, 1, true)
				or b.dispatcher:lower():find(q, 1, true)
				or b.arg:lower():find(q, 1, true)
				or key_str:find(q, 1, true)
			if cat_ok and q_ok then
				table.insert(filtered_binds, b)
			end
		end

		if #filtered_binds == 0 then
			local empty = Gtk.Label({ label = "No matching keybinds", margin_top = 40 })
			empty:add_css_class("kb-action-sub")
			list_box:append(empty)
			return
		end

		if selected_idx > #filtered_binds then
			selected_idx = 1
		end

		for i, b in ipairs(filtered_binds) do
			local row = Gtk.Button({
				css_classes = { "kb-row" },
				hexpand = true,
				focusable = false,
			})
			apply_group_radius(row, i, #filtered_binds)

			local hbox = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 12 })

			local ic = Gtk.Label({ label = b.icon, valign = Gtk.Align.CENTER })
			ic:add_css_class("kb-row-circle")

			local info = Gtk.Box({
				orientation = Gtk.Orientation.VERTICAL,
				spacing = 1,
				hexpand = true,
				valign = Gtk.Align.CENTER,
			})
			local t_lbl = Gtk.Label({
				label = b.title,
				xalign = 0,
				ellipsize = Pango.EllipsizeMode.END,
			})
			t_lbl:add_css_class("kb-action-title")

			local disp_part = b.dispatcher .. (b.arg ~= "" and (", " .. b.arg) or "")
			local sub_str = b.line and b.line > 0 and (disp_part .. " · Line " .. b.line) or disp_part
			local s_lbl = Gtk.Label({
				label = sub_str,
				xalign = 0,
				ellipsize = Pango.EllipsizeMode.END,
			})
			s_lbl:add_css_class("kb-action-sub")
			info:append(t_lbl)
			info:append(s_lbl)

			local keys_box = Gtk.Box({
				orientation = Gtk.Orientation.HORIZONTAL,
				spacing = 4,
				valign = Gtk.Align.CENTER,
			})
			for k_idx, k_name in ipairs(b.keys) do
				if k_idx > 1 then
					local plus = Gtk.Label({ label = "+" })
					plus:add_css_class("keycap-plus")
					keys_box:append(plus)
				end
				local cap = Gtk.Label({ label = k_name })
				cap:add_css_class("keycap")
				keys_box:append(cap)
			end

			hbox:append(ic)
			hbox:append(info)
			hbox:append(keys_box)
			row:set_child(hbox)

			row.on_clicked = function()
				selected_idx = i
				refresh_selection()
			end

			row_widgets[i] = row
			list_box:append(row)
		end

		refresh_selection()
	end

	local function reload_all(target_combo)
		all_binds = load_keybinds()
		rebuild_list()
		if target_combo and target_combo ~= "" then
			for i, b in ipairs(filtered_binds) do
				if b.combo == target_combo then
					selected_idx = i
					refresh_selection()
					break
				end
			end
		end
	end

	local function select_category(idx)
		active_cat_idx = idx
		for i, chip in ipairs(cat_buttons) do
			if i == active_cat_idx then
				chip:add_css_class("cat-active")
			else
				chip:remove_css_class("cat-active")
			end
		end
		selected_idx = 1
		rebuild_list()
	end

	-- ======================================
	-- CALLBACKS
	-- ======================================

	for i, chip in ipairs(cat_buttons) do
		chip.on_clicked = function()
			select_category(i)
		end
	end

	for _, m in ipairs(mod_names) do
		mod_btns[m].on_clicked = function()
			edit_mods[m] = not edit_mods[m]
			refresh_inspector_controls()
		end
	end

	rec_btn.on_clicked = function()
		set_recording(not recording)
	end

	clear_rec_btn.on_clicked = function()
		edit_mods = { SUPER = false, SHIFT = false, CTRL = false, ALT = false }
		edit_trigger = ""
		refresh_inspector_controls()
	end

	new_bind_btn.on_clicked = function()
		load_into_inspector(nil, true)
	end

	save_btn.on_clicked = function()
		if edit_trigger == "" then
			insp_status:set_label("Record a trigger key first.")
			insp_status:add_css_class("conflict")
			return
		end
		local disp = disp_entry:get_text():match("^%s*(.-)%s*$")
		local arg_s = arg_entry:get_text():match("^%s*(.-)%s*$")
		if disp == "" then
			disp = "exec"
		end
		if disp == "exec" and arg_s == "" then
			insp_status:set_label("Enter a command in arguments.")
			insp_status:add_css_class("conflict")
			return
		end

		local desc = insp_title_entry:get_text():match("^%s*(.-)%s*$")
		local new_combo = keys_to_combo(parts_to_keys(edit_mods, edit_trigger))
		local old_combo = (not is_new_mode and current_bind) and current_bind.combo or ""

		local custom_list = load_custom_binds()
		local updated = false
		if current_bind and current_bind.custom_id and not is_new_mode then
			for _, cb in ipairs(custom_list) do
				if cb.id == current_bind.custom_id then
					cb.combo = new_combo
					cb.dispatcher = disp
					cb.arg = arg_s
					cb.desc = desc
					updated = true
					break
				end
			end
		elseif old_combo ~= "" then
			for _, cb in ipairs(custom_list) do
				if cb.old_combo == old_combo then
					cb.combo = new_combo
					cb.dispatcher = disp
					cb.arg = arg_s
					cb.desc = desc
					updated = true
					break
				end
			end
		end
		if not updated then
			table.insert(custom_list, {
				id = tostring(os.time()) .. "_" .. tostring(#custom_list + 1),
				old_combo = old_combo,
				combo = new_combo,
				dispatcher = disp,
				arg = arg_s,
				desc = desc,
			})
		end

		save_custom_binds(custom_list)
		set_recording(false)
		local unbind_target = old_combo
		if current_bind and current_bind.custom_id and not is_new_mode and current_bind.combo ~= new_combo then
			unbind_target = current_bind.combo
		end
		run_async({ "hyprctl", "reload" }, function()
			if unbind_target ~= "" and unbind_target ~= new_combo then
				local hypr_unbind = unbind_target:gsub("%s*%+%s*", ",")
				run_async({ "hyprctl", "keyword", "unbind", hypr_unbind }, function()
					reload_all(new_combo)
				end)
			else
				reload_all(new_combo)
			end
		end)
	end

	remove_btn.on_clicked = function()
		if not current_bind or not current_bind.custom_id then
			return
		end
		local custom_list = load_custom_binds()
		local next_list = {}
		for _, cb in ipairs(custom_list) do
			if cb.id ~= current_bind.custom_id then
				table.insert(next_list, cb)
			end
		end
		save_custom_binds(next_list)
		run_async({ "hyprctl", "reload" }, function()
			reload_all()
		end)
	end

	search_entry.on_changed = function()
		selected_idx = 1
		rebuild_list()
	end

	-- ======================================
	-- KEYBOARD & RECORDER CAPTURE
	-- ======================================

	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)

	keys.on_key_pressed = function(_, keyval, _, state)
		if recording then
			if MODIFIER_KEYVALS[keyval] then
				return true
			end
			local has_any_mod = has_mod(state, "SUPER_MASK", Gdk.ModifierType.SUPER_MASK)
				or has_mod(state, "CONTROL_MASK", Gdk.ModifierType.CONTROL_MASK)
				or has_mod(state, "ALT_MASK", Gdk.ModifierType.ALT_MASK)
				or has_mod(state, "SHIFT_MASK", Gdk.ModifierType.SHIFT_MASK)

			if keyval == Gdk.KEY_Escape and not has_any_mod then
				set_recording(false)
				return true
			end

			if has_any_mod then
				edit_mods.SUPER = has_mod(state, "SUPER_MASK", Gdk.ModifierType.SUPER_MASK)
				edit_mods.CTRL = has_mod(state, "CONTROL_MASK", Gdk.ModifierType.CONTROL_MASK)
				edit_mods.ALT = has_mod(state, "ALT_MASK", Gdk.ModifierType.ALT_MASK)
				edit_mods.SHIFT = has_mod(state, "SHIFT_MASK", Gdk.ModifierType.SHIFT_MASK)
			end

			local kname = normalize_keyval_name(keyval)
			if kname ~= "" then
				edit_trigger = kname
				refresh_inspector_controls()
			end
			return true
		end

		if keyval == Gdk.KEY_Escape then
			if search_entry:get_text() ~= "" then
				search_entry:set_text("")
			else
				application:quit()
			end
			return true
		end

		-- Let typing work naturally in inspector entries
		if insp_title_entry:has_focus() or disp_entry:has_focus() or arg_entry:has_focus() then
			return false
		end

		if keyval == Gdk.KEY_Tab or keyval == Gdk.KEY_ISO_Left_Tab then
			select_category((active_cat_idx % #categories) + 1)
			return true
		end

		if keyval == Gdk.KEY_Down then
			if #filtered_binds > 0 then
				selected_idx = (selected_idx % #filtered_binds) + 1
				refresh_selection()
			end
			return true
		elseif keyval == Gdk.KEY_Up then
			if #filtered_binds > 0 then
				selected_idx = ((selected_idx - 2) % #filtered_binds) + 1
				refresh_selection()
			end
			return true
		end

		return false
	end

	window:add_controller(keys)
	rebuild_list()
	window:set_opacity(0)
	window:present()
	local fade_start = GLib.get_monotonic_time()
	GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
		local t = math.min(1.0, (GLib.get_monotonic_time() - fade_start) / 110000)
		local eased = 1 - (1 - t) * (1 - t) * (1 - t)
		window:set_opacity(eased)
		return t < 1.0
	end)
	search_entry:grab_focus()
end

return app:run(arg)
