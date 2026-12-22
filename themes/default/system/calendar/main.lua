#!/usr/bin/env lua

-- ==========================================
-- HYPRCOOL - MATERIAL 3 EXPRESSIVE CALENDAR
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
-- DATE & EVENT HELPERS
-- ==========================================

local MONTHS = {
	"January", "February", "March", "April", "May", "June",
	"July", "August", "September", "October", "November", "December",
}

local SHORT_MONTHS = {
	"Jan", "Feb", "Mar", "Apr", "May", "Jun",
	"Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
}

local WEEKDAYS_SHORT = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

local function days_in_month(year, month)
	local t = os.time({ year = year, month = month + 1, day = 0 })
	return tonumber(os.date("%d", t))
end

local function first_weekday(year, month)
	local t = os.time({ year = year, month = month, day = 1 })
	return tonumber(os.date("%w", t)) -- 0 = Sunday .. 6 = Saturday
end

local function date_key(year, month, day)
	return string.format("%04d-%02d-%02d", year, month, day)
end

local EVENTS_DIR = GLib.get_user_data_dir() .. "/hyprcool"
local EVENTS_FILE = EVENTS_DIR .. "/calendar_events.tsv"

local function load_events()
	local events = {}
	local file = io.open(EVENTS_FILE, "r")
	if not file then
		return events
	end
	for line in file:lines() do
		local d, tm, title, note = line:match("^([^\t]+)\t([^\t]*)\t([^\t]+)\t?(.*)$")
		if d and title then
			events[d] = events[d] or {}
			table.insert(events[d], {
				time = tm ~= "" and tm or "All day",
				title = title,
				note = note or "",
			})
		end
	end
	file:close()
	return events
end

local function save_events(events)
	GLib.mkdir_with_parents(EVENTS_DIR, 493) -- 0755
	local file = io.open(EVENTS_FILE, "w")
	if not file then
		return
	end
	local keys = {}
	for k in pairs(events) do
		table.insert(keys, k)
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		for _, ev in ipairs(events[k]) do
			local tm = (ev.time or ""):gsub("[\t\r\n]", " ")
			local title = (ev.title or ""):gsub("[\t\r\n]", " ")
			local note = (ev.note or ""):gsub("[\t\r\n]", " ")
			file:write(string.format("%s\t%s\t%s\t%s\n", k, tm, title, note))
		end
	end
	file:close()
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
local css = wal.load_css_with_global(resolve_system_css("calendar.css"))
local css_provider = Gtk.CssProvider()
css_provider:load_from_data(css, #css)
wal.watch_global_css(css_provider, function()
	return resolve_system_css("calendar.css")
end)

local app = Gtk.Application({
	application_id = "io.hyprcool.calendar",
	flags = Gio.ApplicationFlags.NON_UNIQUE,
})

app.on_activate = function(application)
	local now = os.date("*t")
	local today_y, today_m, today_d = now.year, now.month, now.day
	local view_y, view_m = today_y, today_m
	local sel_y, sel_m, sel_d = today_y, today_m, today_d
	local events = load_events()
	local search_query = ""
	local current_view = "main" -- "main" | "add"

	local window = Gtk.ApplicationWindow({
		application = application,
		title = "Calendar",
		default_width = 400,
		default_height = 660,
		resizable = false,
		decorated = false,
	})

	window:add_css_class("cal-window")
	Gtk.StyleContext.add_provider_for_display(
		Gdk.Display.get_default(),
		css_provider,
		Gtk.STYLE_PROVIDER_PRIORITY_USER
	)

	if has_layer_shell then
		LayerShell.init_for_window(window)
		if LayerShell.is_layer_window(window) then
			LayerShell.set_namespace(window, "hyprcool-calendar")
			LayerShell.set_layer(window, LayerShell.Layer.OVERLAY)
			LayerShell.set_keyboard_mode(window, LayerShell.KeyboardMode.ON_DEMAND)
		end
	end

	local card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	card:add_css_class("cal-card")
	window:set_child(card)

	local focus_ctrl = Gtk.EventControllerFocus()
	local had_focus = false
	focus_ctrl.on_enter = function()
		had_focus = true
	end
	focus_ctrl.on_leave = function()
		if had_focus then
			application:quit()
		end
	end
	window:add_controller(focus_ctrl)

	-- Top App Bar
	local top_bar = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 10,
	})

	local back_btn = Gtk.Button({
		label = "󰁍",
		css_classes = { "cal-icon-btn" },
		tooltip_text = "Close (Esc)",
		valign = Gtk.Align.CENTER,
		focusable = false,
	})

	local title_box = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 0,
		hexpand = true,
		valign = Gtk.Align.CENTER,
	})
	local month_title = Gtk.Label({ label = MONTHS[view_m], xalign = 0 })
	month_title:add_css_class("cal-month-title")
	local year_sub = Gtk.Label({ label = tostring(view_y), xalign = 0 })
	year_sub:add_css_class("cal-year-sub")
	title_box:append(month_title)
	title_box:append(year_sub)

	local today_btn = Gtk.Button({
		label = "󰃭",
		css_classes = { "cal-icon-btn", "tonal" },
		tooltip_text = "Jump to Today (Home)",
		valign = Gtk.Align.CENTER,
		focusable = false,
	})

	local search_toggle_btn = Gtk.Button({
		label = "󰍉",
		css_classes = { "cal-icon-btn", "tonal" },
		tooltip_text = "Search events (/)",
		valign = Gtk.Align.CENTER,
		focusable = false,
	})

	top_bar:append(back_btn)
	top_bar:append(title_box)
	top_bar:append(today_btn)
	top_bar:append(search_toggle_btn)
	card:append(top_bar)

	-- Optional Search Entry
	local search_entry = Gtk.Entry({
		placeholder_text = "Search events...",
		visible = false,
	})
	search_entry:add_css_class("cal-search")
	card:append(search_entry)

	-- View Stack
	local stack = Gtk.Stack({
		vexpand = true,
		transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT,
		transition_duration = 160,
	})
	card:append(stack)

	-- Main View
	local main_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(main_view, "main")

	-- Calendar Grid Card
	local grid_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 8,
	})
	grid_card:add_css_class("cal-grid-card")

	local grid_nav = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 6,
	})
	local grid_label = Gtk.Label({ label = "", xalign = 0, hexpand = true })
	grid_label:add_css_class("cal-grid-header")
	local prev_m_btn = Gtk.Button({
		label = "󰅁",
		css_classes = { "cal-icon-btn" },
		tooltip_text = "Previous month ([)",
		focusable = false,
	})
	local next_m_btn = Gtk.Button({
		label = "󰅂",
		css_classes = { "cal-icon-btn" },
		tooltip_text = "Next month (])",
		focusable = false,
	})
	grid_nav:append(grid_label)
	grid_nav:append(prev_m_btn)
	grid_nav:append(next_m_btn)
	grid_card:append(grid_nav)

	local weekday_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		homogeneous = true,
	})
	for _, wd in ipairs({ "S", "M", "T", "W", "T", "F", "S" }) do
		local lbl = Gtk.Label({ label = wd })
		lbl:add_css_class("cal-weekday")
		weekday_row:append(lbl)
	end
	grid_card:append(weekday_row)

	local days_grid = Gtk.Grid({
		row_spacing = 4,
		column_spacing = 4,
		column_homogeneous = true,
		row_homogeneous = true,
	})
	grid_card:append(days_grid)
	main_view:append(grid_card)

	-- Events Section Header
	local ev_header = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		spacing = 8,
	})
	local ev_date_lbl = Gtk.Label({ label = "", xalign = 0, hexpand = true })
	ev_date_lbl:add_css_class("section-title")
	local ev_count_lbl = Gtk.Label({ label = "", xalign = 1 })
	ev_count_lbl:add_css_class("section-count")
	ev_header:append(ev_date_lbl)
	ev_header:append(ev_count_lbl)
	main_view:append(ev_header)

	-- Scrollable Events List
	local ev_scroll = Gtk.ScrolledWindow({
		vexpand = true,
		hscrollbar_policy = Gtk.PolicyType.NEVER,
	})
	local ev_list = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 2,
	})
	ev_scroll:set_child(ev_list)
	main_view:append(ev_scroll)

	-- Bottom FAB Row
	local fab_row = Gtk.Box({
		orientation = Gtk.Orientation.HORIZONTAL,
		halign = Gtk.Align.END,
	})
	local new_event_btn = Gtk.Button({
		label = "󰐕  New task",
		css_classes = { "fab-btn" },
		tooltip_text = "Create task (T)",
		focusable = false,
	})
	fab_row:append(new_event_btn)
	main_view:append(fab_row)

	-- Add Event Sub-view
	local add_view = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 12,
	})
	stack:add_named(add_view, "add")

	local add_card = Gtk.Box({
		orientation = Gtk.Orientation.VERTICAL,
		spacing = 10,
	})
	add_card:add_css_class("sub-card")

	local add_header_lbl = Gtk.Label({ label = "New event", xalign = 0 })
	add_header_lbl:add_css_class("form-title")
	local add_title_entry = Gtk.Entry({ placeholder_text = "Event title" })
	add_title_entry:add_css_class("form-entry")
	local add_time_entry = Gtk.Entry({ placeholder_text = "Time (e.g. 09:30 - 10:15)" })
	add_time_entry:add_css_class("form-entry")
	local add_note_entry = Gtk.Entry({ placeholder_text = "Location or note (optional)" })
	add_note_entry:add_css_class("form-entry")

	local add_btns = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 8 })
	local save_ev_btn = Gtk.Button({ label = "Save", css_classes = { "pill-primary" }, hexpand = true })
	local cancel_ev_btn = Gtk.Button({ label = "Cancel", css_classes = { "pill-tonal" } })
	add_btns:append(save_ev_btn)
	add_btns:append(cancel_ev_btn)

	add_card:append(add_header_lbl)
	add_card:append(add_title_entry)
	add_card:append(add_time_entry)
	add_card:append(add_note_entry)
	add_card:append(add_btns)
	add_view:append(add_card)

	-- ======================================
	-- RENDERING
	-- ======================================

	local rebuild_all

	local function switch_view(name)
		current_view = name
		stack:set_visible_child_name(name)
		today_btn:set_visible(name == "main")
		if name == "main" then
			window:set_focus(nil)
		end
		search_toggle_btn:set_visible(name == "main")
		if name == "main" then
			month_title:set_label(MONTHS[view_m])
			year_sub:set_label(tostring(view_y))
			window:set_focus(nil)
		else
			month_title:set_label("New event")
			year_sub:set_label(date_key(sel_y, sel_m, sel_d))
		end
	end

	local function rebuild_events()
		clear_box(ev_list)

		local t = os.time({ year = sel_y, month = sel_m, day = sel_d })
		local wd = WEEKDAYS_SHORT[tonumber(os.date("%w", t)) + 1]
		local is_today = (sel_y == today_y and sel_m == today_m and sel_d == today_d)
		local header_str = string.format("%s, %s %d%s", wd, SHORT_MONTHS[sel_m], sel_d, is_today and " · Today" or "")
		ev_date_lbl:set_label(search_query ~= "" and ("Search: " .. search_query) or header_str)

		local items = {}
		if search_query ~= "" then
			local q = search_query:lower()
			local keys = {}
			for k in pairs(events) do
				table.insert(keys, k)
			end
			table.sort(keys)
			for _, k in ipairs(keys) do
				for idx, ev in ipairs(events[k]) do
					if ev.title:lower():find(q, 1, true) or ev.note:lower():find(q, 1, true) then
						table.insert(items, { key = k, idx = idx, ev = ev, show_date = true })
					end
				end
			end
		else
			local k = date_key(sel_y, sel_m, sel_d)
			for idx, ev in ipairs(events[k] or {}) do
				table.insert(items, { key = k, idx = idx, ev = ev, show_date = false })
			end
		end

		ev_count_lbl:set_label(#items == 1 and "1 event" or (#items .. " events"))

		if #items == 0 then
			local empty = Gtk.Label({
				label = search_query ~= "" and "No matching tasks" or "No tasks scheduled",
				justify = Gtk.Justification.CENTER,
				margin_top = 24,
			})
			empty:add_css_class("empty-label")
			ev_list:append(empty)
			return
		end

		for i, item in ipairs(items) do
			local row = Gtk.Box({
				orientation = Gtk.Orientation.HORIZONTAL,
				spacing = 12,
			})
			row:add_css_class("event-row")
			apply_group_radius(row, i, #items)
			if i == 1 and is_today and search_query == "" then
				row:add_css_class("event-highlight")
			end

			local ic = Gtk.Label({ label = "󰃰", valign = Gtk.Align.CENTER })
			ic:add_css_class("event-icon-circle")

			local info = Gtk.Box({
				orientation = Gtk.Orientation.VERTICAL,
				spacing = 2,
				hexpand = true,
				valign = Gtk.Align.CENTER,
			})
			local t_lbl = Gtk.Label({
				label = item.ev.title,
				xalign = 0,
				ellipsize = Pango.EllipsizeMode.END,
			})
			t_lbl:add_css_class("event-title")

			local meta_parts = {}
			if item.show_date then
				table.insert(meta_parts, item.key)
			end
			if item.ev.time ~= "" then
				table.insert(meta_parts, item.ev.time)
			end
			if item.ev.note ~= "" then
				table.insert(meta_parts, item.ev.note)
			end
			local m_lbl = Gtk.Label({
				label = table.concat(meta_parts, " · "),
				xalign = 0,
				ellipsize = Pango.EllipsizeMode.END,
			})
			m_lbl:add_css_class("event-meta")

			info:append(t_lbl)
			info:append(m_lbl)

			local del_btn = Gtk.Button({
				label = "󰩺",
				css_classes = { "event-del-btn" },
				valign = Gtk.Align.CENTER,
				focusable = false,
				tooltip_text = "Delete event",
			})
			del_btn.on_clicked = function()
				table.remove(events[item.key], item.idx)
				if #events[item.key] == 0 then
					events[item.key] = nil
				end
				save_events(events)
				rebuild_all()
			end

			row:append(ic)
			row:append(info)
			row:append(del_btn)
			ev_list:append(row)
		end
	end

	rebuild_all = function()
		if current_view == "main" then
			month_title:set_label(MONTHS[view_m])
			year_sub:set_label(tostring(view_y))
		end
		grid_label:set_label(SHORT_MONTHS[view_m] .. " " .. tostring(view_y))

		clear_box(days_grid)

		local first_wd = first_weekday(view_y, view_m)
		local total_days = days_in_month(view_y, view_m)
		local prev_y = view_m == 1 and (view_y - 1) or view_y
		local prev_m = view_m == 1 and 12 or (view_m - 1)
		local prev_days = days_in_month(prev_y, prev_m)
		local next_y = view_m == 12 and (view_y + 1) or view_y
		local next_m = view_m == 12 and 1 or (view_m + 1)

		for cell = 0, 41 do
			local row_idx = math.floor(cell / 7)
			local col_idx = cell % 7
			local day_offset = cell - first_wd + 1
			local cy, cm, cd
			local in_month = true

			if day_offset < 1 then
				cy, cm, cd = prev_y, prev_m, prev_days + day_offset
				in_month = false
			elseif day_offset > total_days then
				cy, cm, cd = next_y, next_m, day_offset - total_days
				in_month = false
			else
				cy, cm, cd = view_y, view_m, day_offset
			end

			local btn = Gtk.Button({
				css_classes = { "cal-day" },
				focusable = false,
			})
			if not in_month then
				btn:add_css_class("day-muted")
			end
			if cy == today_y and cm == today_m and cd == today_d then
				btn:add_css_class("day-today")
			end
			if cy == sel_y and cm == sel_m and cd == sel_d then
				btn:add_css_class("day-selected")
			end

			local vbox = Gtk.Box({
				orientation = Gtk.Orientation.VERTICAL,
				spacing = 0,
				halign = Gtk.Align.CENTER,
				valign = Gtk.Align.CENTER,
			})
			local num_lbl = Gtk.Label({ label = tostring(cd) })
			num_lbl:add_css_class("day-num")
			vbox:append(num_lbl)

			local k = date_key(cy, cm, cd)
			if events[k] and #events[k] > 0 then
				local dot = Gtk.Label({ label = "•" })
				dot:add_css_class("day-dot")
				vbox:append(dot)
			end

			btn:set_child(vbox)
			btn.on_clicked = function()
				sel_y, sel_m, sel_d = cy, cm, cd
				view_y, view_m = cy, cm
				rebuild_all()
			end

			days_grid:attach(btn, col_idx, row_idx, 1, 1)
		end

		rebuild_events()
	end

	local function shift_month(delta)
		local m = view_m + delta
		local y = view_y
		while m < 1 do
			m = m + 12
			y = y - 1
		end
		while m > 12 do
			m = m - 12
			y = y + 1
		end
		view_y, view_m = y, m
		rebuild_all()
	end

	local function shift_day(delta)
		local t = os.time({ year = sel_y, month = sel_m, day = sel_d + delta })
		local d = os.date("*t", t)
		sel_y, sel_m, sel_d = d.year, d.month, d.day
		view_y, view_m = sel_y, sel_m
		rebuild_all()
	end

	-- ======================================
	-- CALLBACKS & KEYBOARD
	-- ======================================

	back_btn.on_clicked = function()
		if current_view ~= "main" then
			switch_view("main")
		else
			application:quit()
		end
	end

	prev_m_btn.on_clicked = function()
		shift_month(-1)
	end
	next_m_btn.on_clicked = function()
		shift_month(1)
	end

	today_btn.on_clicked = function()
		view_y, view_m = today_y, today_m
		sel_y, sel_m, sel_d = today_y, today_m, today_d
		rebuild_all()
	end

	search_toggle_btn.on_clicked = function()
		local vis = not search_entry:get_visible()
		search_entry:set_visible(vis)
		if vis then
			search_entry:grab_focus()
		else
			search_entry:set_text("")
			search_query = ""
			rebuild_events()
		end
	end

	search_entry.on_changed = function()
		search_query = search_entry:get_text()
		rebuild_events()
	end

	new_event_btn.on_clicked = function()
		add_title_entry:set_text("")
		add_time_entry:set_text("")
		add_note_entry:set_text("")
		switch_view("add")
		add_title_entry:grab_focus()
	end

	cancel_ev_btn.on_clicked = function()
		switch_view("main")
	end

	local function submit_event()
		local title = add_title_entry:get_text():match("^%s*(.-)%s*$")
		if title == "" then
			return
		end
		local tm = add_time_entry:get_text():match("^%s*(.-)%s*$")
		local note = add_note_entry:get_text():match("^%s*(.-)%s*$")
		local k = date_key(sel_y, sel_m, sel_d)
		events[k] = events[k] or {}
		table.insert(events[k], {
			time = tm ~= "" and tm or "All day",
			title = title,
			note = note,
		})
		save_events(events)
		switch_view("main")
		rebuild_all()
	end

	save_ev_btn.on_clicked = submit_event
	add_title_entry.on_activate = submit_event
	add_time_entry.on_activate = submit_event
	add_note_entry.on_activate = submit_event

	local keys = Gtk.EventControllerKey()
	keys:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)

	keys.on_key_pressed = function(_, keyval)
		if keyval == Gdk.KEY_Escape then
			if current_view ~= "main" then
				switch_view("main")
			elseif search_entry:get_visible() then
				search_entry:set_visible(false)
				search_entry:set_text("")
				search_query = ""
				rebuild_events()
			else
				application:quit()
			end
			return true
		end

		if current_view ~= "main" or search_entry:has_focus() then
			return false
		end

		if keyval == Gdk.KEY_Left or keyval == Gdk.KEY_KP_Left or keyval == Gdk.KEY_h then
			shift_day(-1)
			return true
		elseif keyval == Gdk.KEY_Right or keyval == Gdk.KEY_KP_Right or keyval == Gdk.KEY_l then
			shift_day(1)
			return true
		elseif keyval == Gdk.KEY_Up or keyval == Gdk.KEY_KP_Up or keyval == Gdk.KEY_k then
			shift_day(-7)
			return true
		elseif keyval == Gdk.KEY_Down or keyval == Gdk.KEY_KP_Down or keyval == Gdk.KEY_j then
			shift_day(7)
			return true
		elseif keyval == Gdk.KEY_Page_Up or keyval == Gdk.KEY_bracketleft then
			shift_month(-1)
			return true
		elseif keyval == Gdk.KEY_Page_Down or keyval == Gdk.KEY_bracketright then
			shift_month(1)
			return true
		elseif keyval == Gdk.KEY_Home then
			today_btn:activate()
			return true
		elseif keyval == Gdk.KEY_t or keyval == Gdk.KEY_T then
			new_event_btn:activate()
			return true
		elseif keyval == Gdk.KEY_slash then
			search_toggle_btn:activate()
			return true
		end

		return false
	end

	window:add_controller(keys)
	rebuild_all()
	window:set_opacity(0)
	window:present()
	local fade_start = GLib.get_monotonic_time()
	GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
		local t = math.min(1.0, (GLib.get_monotonic_time() - fade_start) / 110000)
		local eased = 1 - (1 - t) * (1 - t) * (1 - t)
		window:set_opacity(eased)
		return t < 1.0
	end)
end

return app:run(arg)
