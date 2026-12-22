#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - COVERFLOW WALLPAPER PICKER
-- GTK 4 + Cairo + LuaGObject (+ Gtk4LayerShell)
-- ==========================================

local LG = require("LuaGObject")

local has_layer_shell, LayerShell = pcall(LG.require, "Gtk4LayerShell", "1.0")
local Gtk = LG.require("Gtk", "4.0")
local Gdk = LG.require("Gdk", "4.0")
local GdkPixbuf = LG.require("GdkPixbuf", "2.0")
local cairo = LG.cairo
local Gio = LG.Gio
local GLib = LG.GLib
local has_glib_unix, GLibUnix = pcall(LG.require, "GLibUnix", "2.0")

local start_hidden = false
local oneshot = false
if arg then
	for _, a in ipairs(arg) do
		if a == "--hidden" then
			start_hidden = true
		elseif a == "--oneshot" then
			oneshot = true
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
local WALLPAPER_SCRIPT = BASE_DIR .. "/scripts/wallpaper.sh"
local log = dofile(BASE_DIR .. "/scripts/logger.lua")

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
-- WALLPAPER DISCOVERY & THUMBNAIL CACHE
-- ==========================================

local IMAGE_EXTS = {
	jpg = true,
	jpeg = true,
	png = true,
	webp = true,
	bmp = true,
}

local function expand_home(path)
	if not path then
		return nil
	end
	if path:sub(1, 2) == "~/" then
		return GLib.get_home_dir() .. path:sub(2)
	end
	return path
end

local function read_waypaper_config()
	local cfg_dir = GLib.get_user_config_dir()
	local ini_path = cfg_dir .. "/waypaper/config.ini"
	local f = io.open(ini_path, "r")
	if not f then
		return nil, nil
	end
	local folder, current
	for line in f:lines() do
		local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
		if k == "folder" and v ~= "" then
			folder = expand_home(v)
		elseif k == "wallpaper" and v ~= "" then
			current = expand_home(v)
		end
	end
	f:close()
	return folder, current
end

local function scan_wallpapers()
	local cfg_folder, current_wp = read_waypaper_config()
	local home = GLib.get_home_dir()
	local candidates = {}
	if cfg_folder then
		table.insert(candidates, cfg_folder)
	end
	table.insert(candidates, home .. "/Wallpaper/wall")
	table.insert(candidates, home .. "/Wallpapers")
	table.insert(candidates, home .. "/Pictures/Wallpapers")
	table.insert(candidates, home .. "/Pictures")

	local target_dir = nil
	for _, dir in ipairs(candidates) do
		if GLib.file_test(dir, GLib.FileTest.IS_DIR) then
			target_dir = dir
			break
		end
	end

	local list = {}
	if not target_dir then
		return list, 1
	end

	local dir = Gio.File.new_for_path(target_dir)
	local enum = dir:enumerate_children("standard::name,standard::type", Gio.FileQueryInfoFlags.NONE, nil)
	if enum then
		while true do
			local info = enum:next_file(nil)
			if not info then
				break
			end
			local name = info:get_name()
			local full_path = target_dir .. "/" .. name
			if GLib.file_test(full_path, GLib.FileTest.IS_REGULAR) then
				local ext = name:match("%.([^%.]+)$")
				if ext and IMAGE_EXTS[ext:lower()] then
					table.insert(list, {
						name = name,
						title = name:gsub("%.[^%.]+$", ""),
						path = full_path,
					})
				end
			end
		end
		enum:close(nil)
	end

	table.sort(list, function(a, b)
		return a.name:lower() < b.name:lower()
	end)

	local start_idx = 1
	if current_wp then
		for i, item in ipairs(list) do
			if item.path == current_wp then
				start_idx = i
				break
			end
		end
	end

	return list, start_idx
end

local function pixbuf_to_surface(pb)
	if not pb then
		return nil
	end
	local w = pb:get_width()
	local h = pb:get_height()
	local surf = cairo.ImageSurface.create(cairo.Format.ARGB32, w, h)
	local cr = cairo.Context.create(surf)
	Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
	cr:paint()
	return surf
end

-- ==========================================
-- CSS & APPLICATION
-- ==========================================

local wal = dofile(THEMES_DIR .. "/default/components/wal_palette.lua")
local css = wal.load_css_with_global(resolve_system_css("wallpaper.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("wallpaper.css")
end)

local daemon_mode = rawget(_G, "HYPRCOOL_DAEMON")
local daemon_handle = nil

local app = daemon_mode and { on_activate = nil } or Gtk.Application({
	application_id = "io.hyprcool.wallpaper",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local wallpapers = {}
	local scanning = true
	local loading_thumbs = true
	local loaded_thumbs = 0
	local thumb_cache = {} -- path -> cairo.ImageSurface
	local preload_queue = {}
	local preload_q_idx = 1
	local preload_idle_id = nil

	local target_pos = 1
	local anim_pos = 1
	local loader_phase = 0
	local expanding = false
	local expand_t = 0
	local expand_surface = nil
	local expand_item = nil
	local last_tick_us = nil
	local tick_id = nil

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Wallpaper Picker",
		resizable = true,
		decorated = false,
	})

	window:add_css_class("wallpaper-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-wallpaper")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_anchor(window, LayerShell.Edge.TOP, true)
			LayerShell.set_anchor(window, LayerShell.Edge.BOTTOM, true)
			LayerShell.set_anchor(window, LayerShell.Edge.LEFT, true)
			LayerShell.set_anchor(window, LayerShell.Edge.RIGHT, true)
			LayerShell.set_exclusive_zone(window, -1)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.EXCLUSIVE)
		end
	end

	local area = Gtk.DrawingArea({
		hexpand = true,
		vexpand = true,
	})
	area:add_css_class("wallpaper-backdrop")
	window:set_child(area)

	local function wrap_idx(slot)
		local n = #wallpapers
		if n == 0 then
			return 0
		end
		return ((slot - 1) % n) + 1
	end

	local function get_thumb(item)
		if not item then
			return nil
		end
		local cached = thumb_cache[item.path]
		if cached ~= nil then
			return cached or nil
		end
		return nil
	end

	local function decode_thumb(item)
		if not item or thumb_cache[item.path] ~= nil then
			return
		end
		local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file_at_scale, item.path, 520, 520, true)
		if ok and pb then
			thumb_cache[item.path] = pixbuf_to_surface(pb)
		else
			thumb_cache[item.path] = false
		end
	end

	local function build_preload_order(center_idx)
		preload_queue = {}
		local n = #wallpapers
		if n == 0 then
			return
		end
		local seen = {}
		local function add_idx(i)
			local w = wrap_idx(i)
			if w > 0 and not seen[w] then
				seen[w] = true
				table.insert(preload_queue, wallpapers[w])
			end
		end
		add_idx(center_idx)
		for d = 1, math.ceil(n / 2) do
			add_idx(center_idx - d)
			add_idx(center_idx + d)
		end
	end

	local function start_preload_thumbs(center_idx)
		if preload_idle_id then
			GLib.Source.remove(preload_idle_id)
			preload_idle_id = nil
		end
		if #wallpapers == 0 then
			loading_thumbs = false
			return
		end
		loading_thumbs = true
		loaded_thumbs = 0
		build_preload_order(center_idx or wrap_idx(math.floor(target_pos + 0.5)))
		preload_q_idx = 1
		preload_idle_id = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			while preload_q_idx <= #preload_queue do
				local item = preload_queue[preload_q_idx]
				preload_q_idx = preload_q_idx + 1
				if item then
					if thumb_cache[item.path] == nil then
						decode_thumb(item)
					end
					loaded_thumbs = loaded_thumbs + 1
					return GLib.SOURCE_CONTINUE
				end
			end
			preload_idle_id = nil
			loading_thumbs = false
			if window:get_visible() then
				area:queue_draw()
			end
			return GLib.SOURCE_REMOVE
		end)
	end

	local function stop_tick()
		if tick_id then
			area:remove_tick_callback(tick_id)
			tick_id = nil
		end
		last_tick_us = nil
	end

	local hide_cleanup_timer_id = nil

	local function hide_window()
		stop_tick()
		expanding = false
		expand_t = 0
		expand_surface = nil
		expand_item = nil
		window:set_visible(false)
		if oneshot then
			application:quit()
			return
		end
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
		end
		hide_cleanup_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
			hide_cleanup_timer_id = nil
			if not window:get_visible() then
				thumb_cache = {}
				loaded_thumbs = 0
				collectgarbage("collect")
			end
			return GLib.SOURCE_REMOVE
		end)
	end

	local function ensure_tick()
		if tick_id then
			return
		end
		last_tick_us = GLib.get_monotonic_time()
		tick_id = area:add_tick_callback(function(_, frame_clock)
			local now = GLib.get_monotonic_time()
			local dt = math.min(0.05, math.max(0.001, (now - (last_tick_us or now)) / 1000000))
			last_tick_us = now

			local keep_running = false

			if scanning or loading_thumbs then
				loader_phase = loader_phase + dt * 2.1
				keep_running = true
			end

			if math.abs(target_pos - anim_pos) > 0.002 then
				local factor = 1 - math.exp(-15 * dt)
				anim_pos = anim_pos + (target_pos - anim_pos) * factor
				keep_running = true
			else
				anim_pos = target_pos
			end

			if expanding then
				expand_t = math.min(1.0, expand_t + dt / 0.44)
				keep_running = true
				if expand_t >= 1.0 then
					area:queue_draw()
					pcall(GLib.spawn_command_line_async, GLib.shell_quote(WALLPAPER_SCRIPT) .. " --show-ui")
					hide_window()
					return false
				end
			end

			area:queue_draw()
			if not keep_running then
				tick_id = nil
				last_tick_us = nil
				return false
			end
			return true
		end)
	end

	local function move_selection(delta)
		if expanding or #wallpapers == 0 then
			return
		end
		target_pos = target_pos + delta
		ensure_tick()
	end

	local function select_current()
		if expanding or #wallpapers == 0 then
			return
		end
		local idx = wrap_idx(math.floor(target_pos + 0.5))
		local item = wallpapers[idx]
		if not item then
			return
		end

		-- Hide Waybar & active windows, apply wallpaper & palette sync immediately in background
		log.write("wallpaper", "Selected wallpaper: " .. item.name)
		local quoted_script = GLib.shell_quote(WALLPAPER_SCRIPT)
		local quoted_wp = GLib.shell_quote(item.path)
		pcall(GLib.spawn_command_line_async, quoted_script .. " --hide-ui " .. quoted_wp)

		expand_item = item
		local w = math.max(1280, area:get_width())
		local h = math.max(720, area:get_height())
		local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file_at_scale, item.path, w, h, true)
		if ok and pb then
			expand_surface = pixbuf_to_surface(pb)
		else
			expand_surface = get_thumb(item)
		end

		expanding = true
		expand_t = 0
		ensure_tick()
	end

	-- ======================================
	-- CAIRO COVERFLOW RENDERER
	-- ======================================

	local function draw_parallelogram_path(cr, x, y, w, h, skew_x)
		cr:new_path()
		cr:move_to(x + skew_x, y)
		cr:line_to(x + w + skew_x, y)
		cr:line_to(x + w - skew_x, y + h)
		cr:line_to(x - skew_x, y + h)
		cr:close_path()
	end

	local function draw_cover_surface(cr, surf, x, y, w, h)
		if not surf then
			cr:set_source_rgba(0.16, 0.16, 0.22, 1.0)
			cr:paint()
			return
		end
		local sw = surf:get_width()
		local sh = surf:get_height()
		if sw <= 0 or sh <= 0 then
			return
		end
		local scale = math.max(w / sw, h / sh)
		local dw = sw * scale
		local dh = sh * scale
		local dx = x + (w - dw) * 0.5
		local dy = y + (h - dh) * 0.5

		cr:save()
		cr:translate(dx, dy)
		cr:scale(scale, scale)
		cr:set_source_surface(surf, 0, 0)
		cr:paint()
		cr:restore()
	end

	local function draw_m3_loader(cr, width, height)
		local cx = width * 0.5
		local cy = height * 0.5
		local bar_w = 240
		local bar_h = 6
		local bx = cx - bar_w * 0.5
		local by = cy - 10
		local total = math.max(1, #wallpapers)
		local pct = scanning and 0.08 or math.min(1.0, loaded_thumbs / total)
		local fill_w = math.max(12, bar_w * pct)

		local function round_pill(x, y, w, h)
			local rad = h * 0.5
			cr:new_path()
			cr:arc(x + rad, y + rad, rad, math.pi * 0.5, math.pi * 1.5)
			cr:arc(x + w - rad, y + rad, rad, -math.pi * 0.5, math.pi * 0.5)
			cr:close_path()
		end

		cr:save()
		round_pill(bx, by, bar_w, bar_h)
		cr:set_source_rgba(1, 1, 1, 0.14)
		cr:fill()

		round_pill(bx, by, fill_w, bar_h)
		cr:set_source_rgba(0.816, 0.737, 1.0, 0.92)
		cr:fill()

		cr:select_font_face("Sans", cairo.FontSlant.NORMAL, cairo.FontWeight.MEDIUM)
		cr:set_font_size(14)
		local msg = scanning and "Scanning wallpapers..." or string.format("Loading wallpapers  %d / %d", loaded_thumbs, total)
		local ext = cr:text_extents(msg)
		cr:set_source_rgba(0.92, 0.92, 0.96, 0.86)
		cr:move_to((width - ext.width) * 0.5, by + 30)
		cr:show_text(msg)
		cr:restore()
	end

	area:set_draw_func(function(_, cr, width, height)
		if width <= 0 or height <= 0 then
			return
		end

		if scanning or loading_thumbs then
			draw_m3_loader(cr, width, height)
			return
		end

		local n = #wallpapers
		if n == 0 then
			cr:set_source_rgba(0.92, 0.92, 0.96, 0.9)
			cr:select_font_face("Sans", cairo.FontSlant.NORMAL, cairo.FontWeight.BOLD)
			cr:set_font_size(22)
			local msg = "No wallpapers found"
			local ext = cr:text_extents(msg)
			cr:move_to((width - ext.width) * 0.5, height * 0.5)
			cr:show_text(msg)
			return
		end

		local cx = width * 0.5
		local cy = height * 0.52
		local base_w = math.min(230, math.max(130, width * 0.135))
		local base_h = math.min(460, math.max(260, height * 0.45))
		local step_x = base_w * 0.72
		local base_skew = 18

		local ui_alpha = 1.0
		if expanding then
			ui_alpha = math.max(0.0, 1.0 - expand_t * 3.5)
		end

		-- Draw outer slices first -> center slice last (on top)
		local center_slot = math.floor(anim_pos + 0.5)
		local max_side = 5
		local order = {}
		for k = max_side, 1, -1 do
			table.insert(order, center_slot - k)
			table.insert(order, center_slot + k)
		end
		table.insert(order, center_slot)

		if ui_alpha > 0.01 then
			for _, slot in ipairs(order) do
				local d = slot - anim_pos
				local ad = math.abs(d)
				if ad <= max_side + 0.6 then
					local idx = wrap_idx(slot)
					local item = wallpapers[idx]
					local scale = math.max(0.54, 1.0 - ad * 0.088)
					local w = base_w * scale
					local h = base_h * scale
					local skew = base_skew * scale
					local x = cx + d * step_x - w * 0.5
					local y = cy - h * 0.5
					local alpha = math.max(0.14, 1.0 - ad * 0.17) * ui_alpha

					local surf = get_thumb(item)

					-- Drop shadow
					cr:save()
					draw_parallelogram_path(cr, x + 4, y + 10, w, h, skew)
					cr:set_source_rgba(0, 0, 0, 0.42 * alpha)
					cr:fill()
					cr:restore()

					-- Clipped wallpaper slice
					cr:save()
					draw_parallelogram_path(cr, x, y, w, h, skew)
					cr:clip()
					draw_cover_surface(cr, surf, x - skew, y, w + skew * 2, h)

					-- Edge darkening for non-center slices
					if ad > 0.05 then
						local dim = math.min(0.55, ad * 0.11)
						cr:set_source_rgba(0.03, 0.03, 0.06, dim)
						cr:paint()
					end
					cr:restore()

					-- Crisp highlight border on center slice
					cr:save()
					draw_parallelogram_path(cr, x, y, w, h, skew)
					if ad < 0.35 then
						cr:set_source_rgba(1, 1, 1, 0.62 * (1 - ad / 0.35) * ui_alpha)
						cr:set_line_width(2.0)
					else
						cr:set_source_rgba(1, 1, 1, 0.14 * alpha)
						cr:set_line_width(1.0)
					end
					cr:stroke()
					cr:restore()
				end
			end

			-- Top title & bottom hint
			local sel_idx = wrap_idx(center_slot)
			local sel_item = wallpapers[sel_idx]
			if sel_item then
				cr:save()
				cr:select_font_face("Sans", cairo.FontSlant.NORMAL, cairo.FontWeight.BOLD)
				cr:set_font_size(22)
				local title = sel_item.title
				local ext = cr:text_extents(title)
				cr:set_source_rgba(0.95, 0.95, 0.98, 0.92 * ui_alpha)
				cr:move_to((width - ext.width) * 0.5, math.max(58, cy - base_h * 0.5 - 42))
				cr:show_text(title)

				cr:select_font_face("Sans", cairo.FontSlant.NORMAL, cairo.FontWeight.NORMAL)
				cr:set_font_size(13)
				local sub = string.format("%d / %d   •   ← → Navigate   •   Enter Apply   •   Esc Close", sel_idx, n)
				local sext = cr:text_extents(sub)
				cr:set_source_rgba(0.82, 0.82, 0.88, 0.68 * ui_alpha)
				cr:move_to((width - sext.width) * 0.5, math.min(height - 34, cy + base_h * 0.5 + 48))
				cr:show_text(sub)
				cr:restore()
			end
		end

		-- Fluid fullscreen expand + fade-out on Enter
		if expanding and expand_surface then
			local t = expand_t
			local ease = 1 - (1 - t) * (1 - t) * (1 - t)
			local start_x = cx - base_w * 0.5
			local start_y = cy - base_h * 0.5

			local cur_x = start_x * (1 - ease)
			local cur_y = start_y * (1 - ease)
			local cur_w = base_w + (width - base_w) * ease
			local cur_h = base_h + (height - base_h) * ease
			local cur_skew = base_skew * (1 - ease)

			local fade = 1.0
			if t > 0.55 then
				local ft = (t - 0.55) / 0.45
				fade = math.max(0.0, 1.0 - ft * ft)
			end

			cr:save()
			draw_parallelogram_path(cr, cur_x, cur_y, cur_w, cur_h, cur_skew)
			cr:clip()
			cr:push_group()
			draw_cover_surface(cr, expand_surface, cur_x - cur_skew, cur_y, cur_w + cur_skew * 2, cur_h)
			cr:pop_group_to_source()
			cr:paint_with_alpha(fade)
			cr:restore()
		end
	end)

	-- ======================================
	-- INPUT HANDLERS
	-- ======================================

	local keys = Gtk.EventControllerKey()
	keys.on_key_pressed = function(_, keyval)
		if expanding then
			return true
		end
		if keyval == Gdk.KEY_Escape then
			hide_window()
			return true
		elseif keyval == Gdk.KEY_Left or keyval == Gdk.KEY_h or keyval == Gdk.KEY_A or keyval == Gdk.KEY_a then
			move_selection(-1)
			return true
		elseif keyval == Gdk.KEY_Right or keyval == Gdk.KEY_l or keyval == Gdk.KEY_D or keyval == Gdk.KEY_d then
			move_selection(1)
			return true
		elseif keyval == Gdk.KEY_Return or keyval == Gdk.KEY_KP_Enter then
			select_current()
			return true
		end
		return false
	end
	window:add_controller(keys)

	local scroll = Gtk.EventControllerScroll({
		flags = Gtk.EventControllerScrollFlags.BOTH_AXES,
	})
	scroll.on_scroll = function(_, dx, dy)
		if expanding then
			return true
		end
		if dy > 0 or dx > 0 then
			move_selection(1)
		elseif dy < 0 or dx < 0 then
			move_selection(-1)
		end
		return true
	end
	area:add_controller(scroll)

	local click = Gtk.GestureClick()
	click.on_pressed = function(_, _, x, y)
		if expanding or #wallpapers == 0 then
			return
		end
		local width = area:get_width()
		local height = area:get_height()
		local cx = width * 0.5
		local cy = height * 0.52
		local base_w = math.min(230, math.max(130, width * 0.135))
		local base_h = math.min(460, math.max(260, height * 0.45))
		local step_x = base_w * 0.72

		if math.abs(y - cy) > base_h * 0.55 then
			hide_window()
			return
		end

		local rel = math.floor(((x - cx) / step_x) + 0.5)
		if rel == 0 then
			select_current()
		elseif math.abs(rel) <= 5 then
			move_selection(rel)
		else
			hide_window()
		end
	end
	area:add_controller(click)

	local function load_and_draw(present_first)
		if present_first then
			window:set_visible(true)
			window:present()
			ensure_tick()
			area:queue_draw()
		end
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			local new_list, idx = scan_wallpapers()
			wallpapers = new_list
			scanning = false
			target_pos = idx
			anim_pos = idx
			if #wallpapers == 0 then
				loading_thumbs = false
			end
			if window:get_visible() then
				area:queue_draw()
			end
			start_preload_thumbs(idx)
			return GLib.SOURCE_REMOVE
		end)
	end

	local function show_window()
		if hide_cleanup_timer_id then
			GLib.source_remove(hide_cleanup_timer_id)
			hide_cleanup_timer_id = nil
		end
		expanding = false
		expand_t = 0
		expand_surface = nil
		expand_item = nil
		load_and_draw(true)
	end

	window.on_close_request = function()
		hide_window()
		return true
	end

	if not daemon_mode then
		if not oneshot then
			application:hold()
		end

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

	if start_hidden then
		GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
			local new_list, idx = scan_wallpapers()
			wallpapers = new_list
			scanning = false
			target_pos = idx
			anim_pos = idx
			collectgarbage("collect")
			return GLib.SOURCE_REMOVE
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
