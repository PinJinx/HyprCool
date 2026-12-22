-- ==========================================
-- HYPRCOOL - MATERIAL 3 CAIRO HELPERS
-- ==========================================

local LG = require("LuaGObject")
local GLib = LG.GLib
local cairo = LG.require("cairo", "1.0")

local M = {}

local function parse_hypr_color(raw, def_r, def_g, def_b, def_a)
	if not raw then
		return def_r, def_g, def_b, def_a
	end

	local hex6 = raw:match("rgb%((%x%x%x%x%x%x)%)")
	if hex6 then
		return tonumber(hex6:sub(1, 2), 16) / 255,
			tonumber(hex6:sub(3, 4), 16) / 255,
			tonumber(hex6:sub(5, 6), 16) / 255,
			1.0
	end

	local hex8 = raw:match("rgba%((%x%x%x%x%x%x%x%x)%)")
	if hex8 then
		return tonumber(hex8:sub(1, 2), 16) / 255,
			tonumber(hex8:sub(3, 4), 16) / 255,
			tonumber(hex8:sub(5, 6), 16) / 255,
			tonumber(hex8:sub(7, 8), 16) / 255
	end

	return def_r, def_g, def_b, def_a
end

function M.load_palette(colors_file)
	local palette = {
		surface = { 0x19 / 255, 0x11 / 255, 0x12 / 255, 1.0 },
		surface_container = { 0x41 / 255, 0x37 / 255, 0x38 / 255, 0.88 },
		primary = { 0xff / 255, 0xb2 / 255, 0xbe / 255, 1.0 },
		on_surface = { 0xf0 / 255, 0xde / 255, 0xe0 / 255, 1.0 },
		on_surface_variant = { 0xf0 / 255, 0xde / 255, 0xe0 / 255, 0.72 },
		error = { 0xf2 / 255, 0xb8 / 255, 0xb5 / 255, 1.0 },
	}

	local file = io.open(colors_file, "r")
	if not file then
		return palette
	end

	for line in file:lines() do
		local key, val = line:match("^%$([%w_]+)%s*=%s*(.+)$")
		if key == "m3_surface" then
			palette.surface = { parse_hypr_color(val, table.unpack(palette.surface)) }
		elseif key == "m3_surface_container" then
			palette.surface_container = { parse_hypr_color(val, table.unpack(palette.surface_container)) }
		elseif key == "m3_primary" then
			palette.primary = { parse_hypr_color(val, table.unpack(palette.primary)) }
		elseif key == "m3_on_surface" then
			palette.on_surface = { parse_hypr_color(val, table.unpack(palette.on_surface)) }
		elseif key == "m3_on_surface_variant" then
			palette.on_surface_variant = { parse_hypr_color(val, table.unpack(palette.on_surface_variant)) }
		elseif key == "m3_error" then
			palette.error = { parse_hypr_color(val, table.unpack(palette.error)) }
		end
	end

	file:close()
	return palette
end

function M.set_rgba(cr, col, alpha_override)
	cr:set_source_rgba(col[1], col[2], col[3], alpha_override or col[4])
end

function M.trace_smooth_pill(cr, x, y, w, h, r)
	local k = 0.62 * r
	cr:new_path()
	cr:move_to(x + r, y)
	cr:line_to(x + w - r, y)
	cr:curve_to(x + w - r + k, y, x + w, y + r - k, x + w, y + r)
	cr:line_to(x + w, y + h - r)
	cr:curve_to(x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h)
	cr:line_to(x + r, y + h)
	cr:curve_to(x + r - k, y + h, x, y + h - r + k, x, y + h - r)
	cr:line_to(x, y + r)
	cr:curve_to(x, y + r - k, x + r - k, y, x + r, y)
	cr:close_path()
end

function M.trace_scalloped(cr, cx, cy, base_r, amplitude, lobes)
	local steps = lobes * 12
	local points = {}

	for i = 0, steps - 1 do
		local theta = (i / steps) * (math.pi * 2) - math.pi / 2
		local r = base_r + amplitude * math.cos(lobes * theta)
		points[i + 1] = {
			x = cx + math.cos(theta) * r,
			y = cy + math.sin(theta) * r,
		}
	end

	local n = #points
	cr:new_path()
	cr:move_to(points[1].x, points[1].y)

	for i = 1, n do
		local p0 = points[((i - 2) % n) + 1]
		local p1 = points[i]
		local p2 = points[(i % n) + 1]
		local p3 = points[((i + 1) % n) + 1]

		local cp1x = p1.x + (p2.x - p0.x) / 6
		local cp1y = p1.y + (p2.y - p0.y) / 6
		local cp2x = p2.x - (p3.x - p1.x) / 6
		local cp2y = p2.y - (p3.y - p1.y) / 6

		cr:curve_to(cp1x, cp1y, cp2x, cp2y, p2.x, p2.y)
	end

	cr:close_path()
end

function M.draw_text_left(cr, text, x, y, size, weight, col)
	M.set_rgba(cr, col)
	cr:select_font_face("JetBrainsMono Nerd Font", cairo.FontSlant.NORMAL, weight)
	cr:set_font_size(size)
	local ext = cr:text_extents(text)
	cr:move_to(x - ext.x_bearing, y - ext.height / 2 - ext.y_bearing)
	cr:show_text(text)
end

function M.draw_text_center(cr, text, cx, cy, size, weight, col)
	M.set_rgba(cr, col)
	cr:select_font_face("JetBrainsMono Nerd Font", cairo.FontSlant.NORMAL, weight)
	cr:set_font_size(size)
	local ext = cr:text_extents(text)
	cr:move_to(cx - ext.width / 2 - ext.x_bearing, cy - ext.height / 2 - ext.y_bearing)
	cr:show_text(text)
end

function M.truncate(text, max_len)
	if not text then
		return ""
	end
	if #text <= max_len then
		return text
	end
	return text:sub(1, max_len - 1) .. "…"
end

function M.file_signature(path)
	local f = io.open(path, "r")
	if not f then
		return ""
	end
	local content = f:read("*a") or ""
	f:close()
	return content
end

function M.try_reuse(base_name, cache_key)
	if not cache_key or cache_key == "" then
		return false
	end

	local meta_path = string.format("/tmp/%s.meta", base_name)
	local meta = io.open(meta_path, "r")
	if not meta then
		return false
	end

	local saved_path = meta:read("*l")
	local saved_key = meta:read("*a")
	meta:close()

	if saved_key ~= cache_key or not saved_path or saved_path == "" then
		return false
	end

	local default_path = string.format("/tmp/%s.png", base_name)
	if not GLib.file_test(saved_path, GLib.FileTest.EXISTS)
		or not GLib.file_test(default_path, GLib.FileTest.EXISTS) then
		return false
	end

	io.write(saved_path .. "\n")
	io.flush()
	return true
end

-- Alternate output paths (-0 / -1) so hyprlock always detects a path change and reloads
function M.write_png_alternating(surface, base_name, cache_key)
	local prev_path
	local meta_path = string.format("/tmp/%s.meta", base_name)
	local prev_meta = io.open(meta_path, "r")
	if prev_meta then
		prev_path = prev_meta:read("*l")
		prev_meta:close()
	end

	local slot = os.time() % 2
	local out_path = string.format("/tmp/%s-%d.png", base_name, slot)
	if out_path == prev_path then
		slot = 1 - slot
		out_path = string.format("/tmp/%s-%d.png", base_name, slot)
	end
	local default_path = string.format("/tmp/%s.png", base_name)

	local tmp = out_path .. ".tmp"
	surface:write_to_png(tmp)
	os.rename(tmp, out_path)

	-- Also keep the base path updated for initial hyprlock load
	local tmp_def = default_path .. ".tmp"
	surface:write_to_png(tmp_def)
	os.rename(tmp_def, default_path)

	if cache_key and cache_key ~= "" then
		local meta_tmp = meta_path .. ".tmp"
		local mf = io.open(meta_tmp, "w")
		if mf then
			mf:write(out_path .. "\n" .. cache_key)
			mf:close()
			os.rename(meta_tmp, meta_path)
		end
	end

	-- Print path to stdout for hyprlock reload_cmd
	io.write(out_path .. "\n")
	io.flush()
end

function M.resolve_hyprlock_dir(script_arg)
	local script = GLib.canonicalize_filename(script_arg, GLib.get_current_dir())
	local comp_dir = GLib.path_get_dirname(script)
	return GLib.path_get_dirname(GLib.path_get_dirname(comp_dir))
end

return M
