#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - BUBBLING NOTIFICATION TOAST
-- Background, zero-idle-CPU notification popup under Waybar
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
local NOTIF_FILE = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hyprcool-notifications.json"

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
-- MINIMAL FIRST-OBJECT JSON PARSER (LOW MEMORY)
-- ==========================================

local function parse_first_notification()
	local f = io.open(NOTIF_FILE, "r")
	if not f then
		return nil
	end
	-- Read only first 4KB; newest notification is always first in the JSON array
	local raw = f:read(4096)
	f:close()
	if not raw or raw == "" then
		return nil
	end

	local len = #raw
	local pos = 1
	local function skip_ws()
		while pos <= len and raw:sub(pos, pos):match("%s") do
			pos = pos + 1
		end
	end

	skip_ws()
	if raw:sub(pos, pos) ~= "[" then
		return nil
	end
	pos = pos + 1
	skip_ws()
	if raw:sub(pos, pos) ~= "{" then
		return nil
	end
	pos = pos + 1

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
				if nxt == "n" or nxt == "r" or nxt == "t" then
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

	local obj = {}
	while pos <= len do
		skip_ws()
		local c = raw:sub(pos, pos)
		if c == "}" then
			break
		elseif c ~= '"' then
			pos = pos + 1
		else
			local k = parse_str()
			skip_ws()
			if raw:sub(pos, pos) == ":" then
				pos = pos + 1
			end
			skip_ws()
			local vc = raw:sub(pos, pos)
			if vc == '"' then
				obj[k] = parse_str()
			else
				local num_s = raw:match("^%-?%d+", pos)
				if num_s then
					pos = pos + #num_s
					obj[k] = tonumber(num_s)
				else
					pos = pos + 1
				end
			end
			skip_ws()
			if raw:sub(pos, pos) == "," then
				pos = pos + 1
			end
		end
	end

	if not obj.id then
		return nil
	end
	return {
		id = tonumber(obj.id) or 0,
		app = tostring(obj.app or "Notification"),
		summary = tostring(obj.summary or ""),
		body = tostring(obj.body or ""),
		time = tostring(obj.time or ""),
	}
end

local function check_dnd_async(callback)
	local ok, proc = pcall(
		Gio.Subprocess.new,
		{ "swaync-client", "-sw", "-D" },
		Gio.SubprocessFlags.STDOUT_PIPE + Gio.SubprocessFlags.STDERR_PIPE
	)
	if not ok or not proc then
		callback(false)
		return
	end
	proc:communicate_utf8_async(nil, nil, function(p, res)
		local success, stdout = pcall(function()
			local out = p:communicate_utf8_finish(res)
			return out
		end)
		if success and p:get_successful() and stdout then
			callback(stdout:match("true") ~= nil)
		else
			callback(false)
		end
	end)
end

-- ==========================================
-- APPLICATION
-- ==========================================

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("notify.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("notify.css")
end)

local app = Gtk.Application({
	application_id = "io.hyprcool.notify",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

local active_dir_monitor = nil
local active_dbus_owner = nil
local active_dbus_reg = nil

app.on_activate = function(application)
	-- Hold application alive in background even when toast window is hidden
	application:hold()

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Notification",
		resizable = false,
		decorated = false,
	})
	window:add_css_class("notify-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-notify")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
			LayerShell.set_margin(window, LayerShell.Edge.TOP, 56)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.NONE)
		end
	end

	local outer = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.START,
	})

	local pill = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
		width_request = 110,
	})
	pill:add_css_class("notify-pill")
	pill:add_css_class("compact")

	local icon_lbl = Gtk.Label({
		label = "󰂚",
		halign = Gtk.Align.CENTER,
		valign = Gtk.Align.CENTER,
	})
	icon_lbl:add_css_class("notify-icon-badge")

	local text_revealer = Gtk.Revealer({
		transition_type = Gtk.RevealerTransitionType.SLIDE_RIGHT,
		transition_duration = 240,
		reveal_child = false,
		hexpand = true,
	})

	local text_col = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
		valign = Gtk.Align.CENTER,
	})

	local meta_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	local app_lbl = Gtk.Label({
		label = "Notification",
		xalign = 0,
		hexpand = true,
		ellipsize = Pango.EllipsizeMode.END,
		max_width_chars = 24,
	})
	app_lbl:add_css_class("notify-app")

	local time_lbl = Gtk.Label({
		label = "",
		xalign = 1,
	})
	time_lbl:add_css_class("notify-time")
	meta_row:append(app_lbl)
	meta_row:append(time_lbl)

	local summary_lbl = Gtk.Label({
		label = "",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
		max_width_chars = 34,
	})
	summary_lbl:add_css_class("notify-summary")

	local body_lbl = Gtk.Label({
		label = "",
		xalign = 0,
		ellipsize = Pango.EllipsizeMode.END,
		max_width_chars = 38,
	})
	body_lbl:add_css_class("notify-body")

	text_col:append(meta_row)
	text_col:append(summary_lbl)
	text_col:append(body_lbl)
	text_revealer:set_child(text_col)

	pill:append(icon_lbl)
	pill:append(text_revealer)
	outer:append(pill)
	window:set_child(outer)

	-- Animation & lifecycle state
	local anim_source = nil
	local hold_source = nil
	local last_seen_id = 0
	local last_seen_sig = ""

	do
		local initial = parse_first_notification()
		if initial then
			last_seen_id = initial.id
			last_seen_sig = initial.app .. "\0" .. initial.summary .. "\0" .. initial.body
		end
	end

	local function cancel_timers()
		if anim_source then
			GLib.source_remove(anim_source)
			anim_source = nil
		end
		if hold_source then
			GLib.source_remove(hold_source)
			hold_source = nil
		end
	end

	local function ease_out_back(t)
		local c1 = 1.70158
		local c3 = c1 + 1
		local x = t - 1
		return 1 + c3 * x * x * x + c1 * x * x
	end

	local function ease_in_cubic(t)
		return t * t * t
	end

	local function hide_immediately()
		cancel_timers()
		text_revealer:set_reveal_child(false)
		pill:add_css_class("compact")
		pill:set_size_request(110, -1)
		window:set_opacity(0)
		window:set_visible(false)
	end

	local function start_shrink_and_fade()
		cancel_timers()
		text_revealer:set_reveal_child(false)
		pill:add_css_class("compact")

		local start_us = GLib.get_monotonic_time()
		local duration_us = 320000
		local start_w = 360
		local end_w = 88

		anim_source = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
			local t = math.min(1.0, (GLib.get_monotonic_time() - start_us) / duration_us)
			local e = ease_in_cubic(t)
			local w = math.floor(start_w + (end_w - start_w) * e)
			pill:set_size_request(math.max(end_w, w), -1)
			window:set_opacity(math.max(0, 1.0 - e))
			if t >= 1.0 then
				anim_source = nil
				window:set_visible(false)
				return GLib.SOURCE_REMOVE
			end
			return GLib.SOURCE_CONTINUE
		end)
	end

	local function show_toast(notif)
		cancel_timers()

		app_lbl:set_label(notif.app ~= "" and notif.app or "Notification")
		time_lbl:set_label(notif.time or "")
		summary_lbl:set_label(notif.summary ~= "" and notif.summary or notif.app)
		if notif.body and notif.body ~= "" then
			body_lbl:set_label(notif.body)
			body_lbl:set_visible(true)
		else
			body_lbl:set_visible(false)
		end

		pill:add_css_class("compact")
		pill:set_size_request(100, -1)
		text_revealer:set_reveal_child(false)
		window:set_opacity(0)
		window:set_visible(true)
		window:present()

		local start_us = GLib.get_monotonic_time()
		local duration_us = 280000
		local start_w = 100
		local target_w = 360

		pill:remove_css_class("compact")
		text_revealer:set_reveal_child(true)

		anim_source = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
			local t = math.min(1.0, (GLib.get_monotonic_time() - start_us) / duration_us)
			local e = ease_out_back(t)
			local w = math.floor(start_w + (target_w - start_w) * e)
			pill:set_size_request(math.max(start_w, w), -1)
			window:set_opacity(math.min(1.0, t * 2.2))
			if t >= 1.0 then
				anim_source = nil
				pill:set_size_request(target_w, -1)
				window:set_opacity(1.0)
				hold_source = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 2000, function()
					hold_source = nil
					start_shrink_and_fade()
					return GLib.SOURCE_REMOVE
				end)
				return GLib.SOURCE_REMOVE
			end
			return GLib.SOURCE_CONTINUE
		end)
	end

	-- Click toast to open drawer, right-click to dismiss
	local click = Gtk.GestureClick()
	click:set_button(0)
	click.on_pressed = function(gesture)
		local btn = gesture:get_current_button()
		hide_immediately()
		if btn == 1 then
			GLib.spawn_command_line_async("'" .. BASE_DIR .. "/launch.sh' --drawer")
		end
	end
	pill:add_controller(click)

	-- Zero-CPU inotify directory monitor on hyprcool-notifications.json
	-- Keep monitor in module-level ref so Lua GC never collects it.
	local notif_dir = GLib.path_get_dirname(NOTIF_FILE)
	local notif_base = GLib.path_get_basename(NOTIF_FILE)
	local dir_file = Gio.File.new_for_path(notif_dir)
	local dir_monitor = dir_file:monitor_directory(Gio.FileMonitorFlags.NONE, nil)
	active_dir_monitor = dir_monitor
	local debounce_source = nil

	local function on_file_updated()
		local notif = parse_first_notification()
		if not notif then
			return
		end
		local sig = notif.app .. "\0" .. notif.summary .. "\0" .. notif.body
		if notif.id == last_seen_id and sig == last_seen_sig then
			return
		end
		last_seen_id = notif.id
		last_seen_sig = sig

		check_dnd_async(function(dnd_on)
			if not dnd_on then
				show_toast(notif)
			end
		end)
	end

	dir_monitor.on_changed = function(_, file, _, event_type)
		local fname = file and file:get_basename() or ""
		if fname ~= notif_base then
			return
		end
		if
			event_type == Gio.FileMonitorEvent.CHANGES_DONE_HINT
			or event_type == Gio.FileMonitorEvent.CREATED
			or event_type == Gio.FileMonitorEvent.MOVED_IN
			or event_type == Gio.FileMonitorEvent.CHANGED
		then
			if debounce_source then
				GLib.source_remove(debounce_source)
			end
			debounce_source = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 40, function()
				debounce_source = nil
				on_file_updated()
				return GLib.SOURCE_REMOVE
			end)
		end
	end

	-- Own org.freedesktop.Notifications on session bus if no daemon owns it
	-- so notify-send returns immediately without hanging or triggering fallback daemons.
	local dbus_xml = [[
<node>
  <interface name="org.freedesktop.Notifications">
    <method name="GetCapabilities"><arg type="as" name="capabilities" direction="out"/></method>
    <method name="Notify">
      <arg type="s" name="app_name" direction="in"/>
      <arg type="u" name="replaces_id" direction="in"/>
      <arg type="s" name="app_icon" direction="in"/>
      <arg type="s" name="summary" direction="in"/>
      <arg type="s" name="body" direction="in"/>
      <arg type="as" name="actions" direction="in"/>
      <arg type="a{sv}" name="hints" direction="in"/>
      <arg type="i" name="expire_timeout" direction="in"/>
      <arg type="u" name="id" direction="out"/>
    </method>
    <method name="CloseNotification"><arg type="u" name="id" direction="in"/></method>
    <method name="GetServerInformation">
      <arg type="s" name="name" direction="out"/>
      <arg type="s" name="vendor" direction="out"/>
      <arg type="s" name="version" direction="out"/>
      <arg type="s" name="spec_version" direction="out"/>
    </method>
  </interface>
</node>]]
	local node_info = Gio.DBusNodeInfo.new_for_xml(dbus_xml)
	local iface_info = node_info and node_info:lookup_interface("org.freedesktop.Notifications")
	local next_nid = 1

	if iface_info then
		local ok_bus, conn = pcall(Gio.bus_get_sync, Gio.BusType.SESSION, nil)
		if ok_bus and conn then
			active_dbus_reg = conn:register_object(
				"/org/freedesktop/Notifications",
				iface_info,
				LG.GObject.Closure(function(_, _, _, _, method_name, parameters, invocation)
					if method_name == "GetCapabilities" then
						invocation:return_value(GLib.Variant("(as)", { { "body", "persistence" } }))
					elseif method_name == "GetServerInformation" then
						invocation:return_value(GLib.Variant("(ssss)", { "HyprCool", "HyprCool", "1.0", "1.2" }))
					elseif method_name == "CloseNotification" then
						invocation:return_value(nil)
					elseif method_name == "Notify" then
						local app_name = parameters:get_child_value(0):get_string() or "Notification"
						local replaces_id = parameters:get_child_value(1):get_uint32()
						local summary = parameters:get_child_value(3):get_string() or ""
						local body = parameters:get_child_value(4):get_string() or ""
						local nid = replaces_id > 0 and replaces_id or next_nid
						if replaces_id == 0 then
							next_nid = next_nid + 1
						end
						invocation:return_value(GLib.Variant("(u)", { nid }))
						if summary ~= "" or body ~= "" then
							local notif = {
								id = nid,
								app = app_name ~= "" and app_name or "Notification",
								summary = summary,
								body = body,
								time = os.date("%H:%M"),
							}
							last_seen_id = nid
							last_seen_sig = notif.app .. "\0" .. notif.summary .. "\0" .. notif.body
							check_dnd_async(function(dnd_on)
								if not dnd_on then
									show_toast(notif)
								end
							end)
						end
					end
				end),
				nil,
				nil
			)
			pcall(function()
				conn:call_sync(
					"org.freedesktop.DBus",
					"/org/freedesktop/DBus",
					"org.freedesktop.DBus",
					"RequestName",
					GLib.Variant("(su)", { "org.freedesktop.Notifications", 0 }),
					nil,
					Gio.DBusCallFlags.NONE,
					-1,
					nil
				)
			end)
		end
	end
end

return app:run(arg)
