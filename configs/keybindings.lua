---------------------
---- VARIABLES ------
---------------------

local source = debug.getinfo(1, "S").source
local current_file = source:sub(1, 1) == "@" and source:sub(2) or source
local config_dir = current_file:match("^(.*)/[^/]+$") or "."
local project_dir = config_dir:match("^(.*)/configs$") or config_dir

local mainMod = "SUPER"
local terminal = "kitty"
local fileManager = "nautilus"
local menu = "'" .. project_dir .. "/launch.sh' --appdrawer"
local browser = "brave"
local home = os.getenv("HOME")

---------------------
---- KEYBINDINGS ----
---------------------

-- Terminal
hl.bind(mainMod .. " + RETURN", hl.dsp.exec_cmd(terminal))

-- Close active window
hl.bind(mainMod .. " + Q", hl.dsp.window.close())

-- Exit Hyprland
hl.bind(
	mainMod .. " + Escape",
	hl.dsp.exec_cmd("if command -v hyprshutdown >/dev/null 2>&1; then hyprshutdown; else hyprctl dispatch exit; fi")
)

-- File manager
hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(fileManager))

-- Toggle floating
hl.bind(mainMod .. " + T", hl.dsp.window.float({ action = "toggle" }))

-- Application launcher
hl.bind(mainMod .. " + D", hl.dsp.exec_cmd(menu))

-- Browser
hl.bind(mainMod .. " + B", hl.dsp.exec_cmd(browser))

-- Fullscreen
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ action = "toggle" }))

-- Maximize
hl.bind(mainMod .. " + M", hl.dsp.window.fullscreen({ action = "toggle", mode = "maximized" }))

-- Previous window
hl.bind("ALT + TAB", hl.dsp.focus({ last = true }))

---------------------
---- SCREENSHOTS ----
---------------------

local screenshot_dir = home .. "/Screenshots"

-- Full screenshot
hl.bind(
	mainMod .. " + S",
	hl.dsp.exec_cmd(
		'mkdir -p "' .. screenshot_dir .. '" && grim "' .. screenshot_dir .. '/screenshot@$(date +%d-%m-%Y_%H%M%S).png"'
	)
)

-- Region screenshot to clipboard
hl.bind("SUPER + SHIFT + S", hl.dsp.exec_cmd('grim -g "$(slurp)" - | wl-copy'))

---------------------
---- MOUSE BINDS ----
---------------------

hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })

hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

---------------------
---- BRIGHTNESS ------
---------------------

hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd("brightnessctl set 10%+"), { locked = true, repeating = true })

hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 10%-"), { locked = true, repeating = true })

---------------------
---- AUDIO ----------
---------------------

hl.bind(
	"XF86AudioRaiseVolume",
	hl.dsp.exec_cmd("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"),
	{ locked = true, repeating = true }
)

hl.bind(
	"XF86AudioLowerVolume",
	hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),
	{ locked = true, repeating = true }
)

hl.bind("XF86AudioMute", hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })

hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true })

---------------------
---- WORKSPACES -----
---------------------

-- SUPER + 1..9
-- SUPER + SHIFT + 1..9 moves active window

for i = 1, 9 do
	hl.bind(mainMod .. " + " .. i, hl.dsp.focus({ workspace = i }))

	hl.bind(mainMod .. " + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end

-- SUPER + 0 = workspace 10
hl.bind(mainMod .. " + 0", hl.dsp.focus({ workspace = 10 }))

hl.bind(mainMod .. " + SHIFT + 0", hl.dsp.window.move({ workspace = 10 }))

-----------------------------
---- CYCLE WORKSPACES ------
-----------------------------

hl.bind("SUPER + RIGHT", hl.dsp.focus({ workspace = "e+1" }))

hl.bind("SUPER + LEFT", hl.dsp.focus({ workspace = "e-1" }))