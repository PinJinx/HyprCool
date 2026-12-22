#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - SHARED RESIDENT HOST DAEMON
-- Hosts all preloaded panels inside ONE Lua + GTK4 process
-- to avoid duplicating GTK/GDK/Pango/Cairo/GSK/LuaGObject RAM.
-- ==========================================

local LG = require("LuaGObject")
local Gtk = LG.require("Gtk", "4.0")
local Gio = LG.Gio
local GLib = LG.GLib
local has_glib_unix, GLibUnix = pcall(LG.require, "GLibUnix", "2.0")

local function resolve_base_dir()
	local env_dir = os.getenv("HYPCOOL_DIR")
	if env_dir and env_dir ~= "" and GLib.file_test(env_dir .. "/themes", GLib.FileTest.IS_DIR) then
		return env_dir
	end
	local script = GLib.canonicalize_filename(arg[0], GLib.get_current_dir())
	local script_dir = GLib.path_get_dirname(script)
	if GLib.file_test(script_dir .. "/themes", GLib.FileTest.IS_DIR) then
		return script_dir
	end
	return GLib.path_get_dirname(script_dir)
end

local BASE_DIR = resolve_base_dir()
local THEMES_DIR = BASE_DIR .. "/themes"
local STATE_FILE = BASE_DIR .. "/.current-theme"
local SETTINGS_FILE = BASE_DIR .. "/settings.json"
local RUNTIME_DIR = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
local CMD_FILE = RUNTIME_DIR .. "/hyprcool-daemon.cmd"

local function read_current_theme()
	local file = io.open(STATE_FILE, "r")
	if not file then
		return "default"
	end
	local line = file:read("*l")
	file:close()
	local name = line and line:match("^%s*(.-)%s*$")
	if name and name:match("^[%w_-]+$") then
		return name
	end
	return "default"
end

local function resolve_system_script(name)
	local theme = read_current_theme()
	if theme ~= "default" then
		local themed = THEMES_DIR .. "/" .. theme .. "/system/" .. name .. "/main.lua"
		if GLib.file_test(themed, GLib.FileTest.IS_REGULAR) then
			return themed
		end
	end
	return THEMES_DIR .. "/default/system/" .. name .. "/main.lua"
end

local function read_preload_list()
	local enabled = {}
	local file = io.open(SETTINGS_FILE, "r")
	if not file then
		return { "appdrawer", "drawer", "settings" }
	end
	local content = file:read("*a")
	file:close()

	-- Parse preload object cleanly with jq if available
	local pipe = io.popen(string.format(
		"jq -r '.preload // {} | to_entries[] | select(.value == true) | .key' %q 2>/dev/null",
		SETTINGS_FILE
	))
	if pipe then
		for line in pipe:lines() do
			local name = line:match("^%s*(.-)%s*$")
			if name and name:match("^[%w_-]+$") then
				table.insert(enabled, name)
			end
		end
		local ok = pipe:close()
		if ok then
			return enabled
		end
	end

	-- Fallback regex parse if jq is unavailable
	local preload_block = content:match('"preload"%s*:%s*(%b{})')
	if preload_block then
		for key, val in preload_block:gmatch('"([%w_-]+)"%s*:%s*(%a+)') do
			if val == "true" then
				table.insert(enabled, key)
			end
		end
	end
	return enabled
end

local function read_and_clear_cmd()
	local file = io.open(CMD_FILE, "r")
	if not file then
		return nil
	end
	local data = file:read("*a")
	file:close()
	os.remove(CMD_FILE)
	if not data then
		return nil
	end
	local line = data:match("^%s*(.-)%s*$")
	if line == "" then
		return nil
	end
	return line
end

local app = Gtk.Application({
	application_id = "io.hyprcool.daemon",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local panels = {}
	local saved_arg = arg

	_G.HYPRCOOL_DAEMON = {
		app = application,
		base_dir = BASE_DIR,
		runtime_dir = RUNTIME_DIR,
		panels = panels,
	}

	local preload_names = read_preload_list()
	for _, name in ipairs(preload_names) do
		local script_path = resolve_system_script(name)
		if name ~= "notify" and GLib.file_test(script_path, GLib.FileTest.IS_REGULAR) then
			arg = { [0] = script_path, "--hidden" }
			local ok, handle = pcall(dofile, script_path)
			arg = saved_arg
			if ok and type(handle) == "table" then
				panels[name] = handle
			else
				io.stderr:write("HyprCool daemon: failed to load '" .. name .. "': " .. tostring(handle) .. "\n")
			end
		end
	end

	local function handle_cmd(cmd_line)
		local action, name, extra = cmd_line:match("^(%S+)%s*(%S*)%s*(.*)$")
		if not action then
			return
		end
		if extra == "" then
			extra = nil
		end

		if action == "quit" then
			application:quit()
			return
		elseif action == "hide-all" then
			for _, h in pairs(panels) do
				if h.hide then
					h.hide()
				end
			end
			return
		end

		local handle = panels[name]
		if not handle then
			io.stderr:write("HyprCool daemon: panel '" .. tostring(name) .. "' is not loaded\n")
			return
		end

		if action == "toggle" and handle.toggle then
			handle.toggle(extra)
		elseif action == "show" and handle.show then
			handle.show(extra)
		elseif action == "hide" and handle.hide then
			handle.hide()
		end
	end

	application:hold()

	if has_glib_unix and GLibUnix.signal_add then
		GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, 10, function()
			local cmd_line = read_and_clear_cmd()
			if cmd_line then
				handle_cmd(cmd_line)
			end
			return true
		end)
	end

	GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
		collectgarbage("collect")
		return GLib.SOURCE_REMOVE
	end)
end

return app:run({})
