-- ==========================================
-- HYPRCOOL - LUA RING-BUFFER LOGGER HELPER
-- Delegates to scripts/log.sh so all bash & Lua logs
-- share a single flock-safe rolling hyprcool.log.
-- ==========================================

local LG = require("LuaGObject")
local GLib = LG.GLib

local M = {}

local function resolve_log_script()
	local env_dir = os.getenv("HYPCOOL_DIR")
	if env_dir and env_dir ~= "" and GLib.file_test(env_dir .. "/scripts/log.sh", GLib.FileTest.IS_REGULAR) then
		return env_dir .. "/scripts/log.sh"
	end
	local src = debug.getinfo(1, "S").source
	local path = src:sub(1, 1) == "@" and src:sub(2) or src
	local comp_dir = GLib.path_get_dirname(path)
	local root_dir = GLib.path_get_dirname(comp_dir)
	return root_dir .. "/scripts/log.sh"
end

local LOG_SCRIPT = resolve_log_script()

function M.write(source, message)
	if not message or message == "" then
		return
	end
	local cmd = GLib.shell_quote(LOG_SCRIPT)
		.. " "
		.. GLib.shell_quote(tostring(source or "lua"))
		.. " "
		.. GLib.shell_quote(tostring(message))
	pcall(GLib.spawn_command_line_async, cmd)
end

return M
