-- Shared Material 3 wallpaper palette & Gio.FileMonitor live-reload helper
-- Watches the root global wal-colors.css and updates GTK CSS + Cairo colors on change.

local LG = require("LuaGObject")
local GLib = LG.GLib
local Gio = LG.Gio

local M = {}
local active_monitors = {}

local function valid_hex(value, fallback)
	if type(value) == "string" then
		local trimmed = value:match("^%s*(.-)%s*$")
		if trimmed:match("^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
			return trimmed:lower()
		end
	end
	return fallback
end

function M.hex_to_rgb(hex)
	local clean = hex:gsub("^#", "")
	local r = tonumber(clean:sub(1, 2), 16) or 0
	local g = tonumber(clean:sub(3, 4), 16) or 0
	local b = tonumber(clean:sub(5, 6), 16) or 0
	return r / 255, g / 255, b / 255
end

local function clamp_byte(v)
	return math.max(0, math.min(255, math.floor(v + 0.5)))
end

function M.mix_hex(c1, c2, t)
	local r1, g1, b1 = M.hex_to_rgb(c1)
	local r2, g2, b2 = M.hex_to_rgb(c2)
	return string.format(
		"#%02x%02x%02x",
		clamp_byte((r1 + (r2 - r1) * t) * 255),
		clamp_byte((g1 + (g2 - g1) * t) * 255),
		clamp_byte((b1 + (b2 - b1) * t) * 255)
	)
end

function M.contrast_on(bg_hex, dark_hex)
	local r, g, b = M.hex_to_rgb(bg_hex)
	local luma = 0.299 * r + 0.587 * g + 0.114 * b
	return luma > 0.55 and dark_hex or "#ffffff"
end

function M.root_dir()
	local env_dir = os.getenv("HYPCOOL_DIR")
	if env_dir and env_dir ~= "" and GLib.file_test(env_dir .. "/themes", GLib.FileTest.IS_DIR) then
		return env_dir
	end

	local source = debug.getinfo(1, "S").source
	local file_path = source:sub(1, 1) == "@" and source:sub(2) or source
	local dir = GLib.path_get_dirname(GLib.canonicalize_filename(file_path, GLib.get_current_dir()))
	-- themes/default/components -> HyprCool root
	return GLib.path_get_dirname(GLib.path_get_dirname(GLib.path_get_dirname(dir)))
end

function M.global_css_path()
	local root = M.root_dir()
	local default_css = root .. "/themes/default/colors.css"
	if GLib.file_test(default_css, GLib.FileTest.IS_REGULAR) then
		return default_css
	end
	return root .. "/wal-colors.css"
end

function M.read_palette_mode()
	local file = io.open(M.root_dir() .. "/.themesettings", "r")
	if file then
		local content = file:read("*a")
		file:close()
		local mode = content:match('"palette"%s*:%s*"([^"]+)"')
		if mode == "adaptive-dark" or mode == "adaptive-light" or mode == "wallpaper" then
			return mode
		end
	end
	return "adaptive-dark"
end

local function hex_luma(hex)
	local r, g, b = M.hex_to_rgb(hex)
	return 0.299 * r + 0.587 * g + 0.114 * b
end

function M.load()
	local palette = {
		surface = "#141218",
		surface_container = "#2b2930",
		primary = "#d0bcff",
		on_surface = "#e6e0e9",
		error = "#f2b8b5",
	}

	local file = io.open(GLib.get_home_dir() .. "/.cache/wal/colors.json", "r")
	if file then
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
	end

	local mode = M.read_palette_mode()
	if mode == "adaptive-dark" then
		palette.surface = "#1a1a1a"
		palette.surface_card = "#1a1a1a"
		palette.surface_low = "#242424"
		palette.surface_mid = "#2e2e2e"
		palette.surface_high = "#383838"
		if hex_luma(palette.primary) < 0.45 then
			palette.primary = M.mix_hex(palette.primary, "#ffffff", 0.35)
		end
		palette.on_primary = M.contrast_on(palette.primary, "#1a1a1a")
		palette.primary_bright = M.mix_hex(palette.primary, "#ffffff", 0.28)
		palette.primary_container = M.mix_hex(palette.surface_low, palette.primary, 0.26)
		palette.primary_container_hover = M.mix_hex(palette.surface_low, palette.primary, 0.36)
		palette.on_primary_container = M.mix_hex(palette.primary, "#ffffff", 0.42)
		palette.secondary = M.mix_hex(palette.primary, "#d4d4d4", 0.35)
		palette.secondary_container = M.mix_hex(palette.surface_low, palette.secondary, 0.22)
		palette.on_surface = "#f2f2f2"
		palette.on_surface_variant = "#a8a8a8"
		palette.selected_bg = M.mix_hex(palette.surface_low, palette.primary, 0.20)
		palette.outline_variant = "#404040"
		if hex_luma(palette.error) < 0.51 then
			palette.error = "#f2b8b5"
		end
		palette.on_error = "#1a1a1a"
		palette.error_container = "#4a2c2e"
		palette.success = "#81c995"
		palette.success_container = "#263d2d"
	elseif mode == "adaptive-light" then
		palette.surface = "#f5f5f5"
		palette.surface_card = "#ffffff"
		palette.surface_low = "#efefef"
		palette.surface_mid = "#e4e4e4"
		palette.surface_high = "#d8d8d8"
		if hex_luma(palette.primary) > 0.51 then
			palette.primary = M.mix_hex(palette.primary, "#111111", 0.38)
		end
		palette.on_primary = M.contrast_on(palette.primary, "#1a1a1a")
		palette.primary_bright = M.mix_hex(palette.primary, "#000000", 0.16)
		palette.primary_container = M.mix_hex("#ffffff", palette.primary, 0.18)
		palette.primary_container_hover = M.mix_hex("#ffffff", palette.primary, 0.26)
		palette.on_primary_container = M.mix_hex(palette.primary, "#000000", 0.45)
		palette.secondary = M.mix_hex(palette.primary, "#555555", 0.35)
		palette.secondary_container = M.mix_hex("#ffffff", palette.secondary, 0.16)
		palette.on_surface = "#1a1a1a"
		palette.on_surface_variant = "#5c5c5c"
		palette.selected_bg = M.mix_hex(palette.surface_low, palette.primary, 0.16)
		palette.outline_variant = "#d0d0d0"
		palette.error = "#b3261e"
		palette.on_error = "#ffffff"
		palette.error_container = "#f9dedc"
		palette.success = "#1e8e3e"
		palette.success_container = "#d7f2df"
	else
		palette.surface_card = M.mix_hex(palette.surface, "#000000", 0.18)
		palette.surface_low = M.mix_hex(palette.surface, palette.surface_container, 0.28)
		palette.surface_mid = M.mix_hex(palette.surface, palette.surface_container, 0.48)
		palette.surface_high = M.mix_hex(palette.surface, palette.surface_container, 0.70)
		palette.on_primary = M.contrast_on(palette.primary, palette.surface)
		palette.primary_bright = M.mix_hex(palette.primary, "#ffffff", 0.30)
		palette.primary_container = M.mix_hex(palette.surface, palette.primary, 0.22)
		palette.primary_container_hover = M.mix_hex(palette.surface, palette.primary, 0.32)
		palette.on_primary_container = M.mix_hex(palette.primary, "#ffffff", 0.35)
		palette.secondary = M.mix_hex(palette.primary, palette.on_surface, 0.35)
		palette.secondary_container = M.mix_hex(palette.surface, palette.secondary, 0.20)
		palette.selected_bg = M.mix_hex(palette.surface_low, palette.primary, 0.18)
		palette.on_surface_variant = M.mix_hex(palette.on_surface, palette.surface, 0.32)
		palette.outline_variant = M.mix_hex(palette.surface_high, palette.on_surface, 0.16)
		palette.on_error = M.contrast_on(palette.error, palette.surface)
		palette.error_container = M.mix_hex(palette.surface, palette.error, 0.26)
		palette.success = "#a6e3a1"
		palette.success_container = M.mix_hex(palette.surface, palette.success, 0.22)
	end

	return palette
end

function M.parse_global_css()
	local palette = M.load()
	local file = io.open(M.global_css_path(), "r")
	if not file then
		return palette
	end

	local content = file:read("*a")
	file:close()

	for name, hex in content:gmatch("@define%-color%s+m3_([%w_]+)%s+(#[0-9a-fA-F]+)%s*;") do
		palette[name] = valid_hex(hex, palette[name])
	end

	return palette
end

function M.build_css_overrides(p)
	p = p or M.load()
	return string.format(
		[[
@define-color m3_surface %s;
@define-color m3_surface_card %s;
@define-color m3_surface_low %s;
@define-color m3_surface_mid %s;
@define-color m3_surface_high %s;
@define-color m3_primary %s;
@define-color m3_primary_bright %s;
@define-color m3_primary_container %s;
@define-color m3_primary_container_hover %s;
@define-color m3_on_primary_container %s;
@define-color m3_on_primary %s;
@define-color m3_secondary %s;
@define-color m3_secondary_container %s;
@define-color m3_on_surface %s;
@define-color m3_on_surface_variant %s;
@define-color m3_selected_bg %s;
@define-color m3_outline_variant %s;
@define-color m3_error %s;
@define-color m3_on_error %s;
@define-color m3_error_container %s;
@define-color m3_success %s;
@define-color m3_success_container %s;
]],
		p.surface,
		p.surface_card,
		p.surface_low,
		p.surface_mid,
		p.surface_high,
		p.primary,
		p.primary_bright,
		p.primary_container,
		p.primary_container_hover,
		p.on_primary_container or p.primary_bright,
		p.on_primary,
		p.secondary or p.primary,
		p.secondary_container or p.surface_mid,
		p.on_surface,
		p.on_surface_variant,
		p.selected_bg,
		p.outline_variant or p.surface_high,
		p.error,
		p.on_error or p.surface,
		p.error_container or p.surface_mid,
		p.success,
		p.success_container or p.surface_mid
	)
end

function M.load_css_with_global(css_path)
	local base = ""
	if css_path and css_path ~= "" then
		local file = io.open(css_path, "r")
		if file then
			base = file:read("*a")
			file:close()
		end
	end

	local global_file = io.open(M.global_css_path(), "r")
	if global_file then
		local global_css = global_file:read("*a")
		global_file:close()
		return base .. "\n" .. global_css
	end

	return base .. "\n" .. M.build_css_overrides(M.load())
end

M.load_css_with_wal = M.load_css_with_global

function M.watch_global_css(css_provider, css_path_or_fn, on_palette_changed)
	local global_path = M.global_css_path()
	local gfile = Gio.File.new_for_path(global_path)
	local monitor, err = gfile:monitor_file(Gio.FileMonitorFlags.NONE)
	if not monitor then
		return nil, err
	end

	local pending_id = nil

	local function apply_reload()
		pending_id = nil
		if css_provider then
			local css_path = type(css_path_or_fn) == "function" and css_path_or_fn() or css_path_or_fn
			local css_data = M.load_css_with_global(css_path)
			if css_data ~= "" then
				css_provider:load_from_data(css_data, #css_data)
			end
		end
		if on_palette_changed then
			on_palette_changed(M.parse_global_css())
		end
		return false
	end

	monitor.on_changed:connect(function(_, _, _, event_type)
		if
			event_type == "CHANGED"
			or event_type == "CREATED"
			or event_type == "CHANGES_DONE_HINT"
			or event_type == "MOVED_IN"
			or event_type == Gio.FileMonitorEvent.CHANGED
			or event_type == Gio.FileMonitorEvent.CREATED
			or event_type == Gio.FileMonitorEvent.CHANGES_DONE_HINT
			or event_type == Gio.FileMonitorEvent.MOVED_IN
		then
			if pending_id then
				GLib.source_remove(pending_id)
			end
			pending_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 40, apply_reload)
		end
	end)

	table.insert(active_monitors, monitor)
	return monitor
end

return M
