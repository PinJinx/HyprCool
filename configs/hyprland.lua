------------------
---- MONITORS ----
------------------

-- Default monitor config (overridden automatically when you save Display settings)
hl.monitor({
	output = "eDP-1",
	mode = "1920x1080@120.21",
	position = "0x0",
	scale = 1,
})

---------------------
---- AUTOSTART ------
---------------------

hl.on("hyprland.start", function()
	hl.exec_cmd("waypaper --restore")
	hl.exec_cmd(os.getenv("HOME") .. "/custom_widgets/HyprCool/launch.sh")
end)

-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------

hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")

-----------------------
---- LOOK AND FEEL ----
-----------------------

hl.config({
	general = {
		resize_on_border = true,
		extend_border_grab_area = 15,
	},

	animations = {
		enabled = true,
	},
})

-----------------------
---- ANIMATION CURVES -
-----------------------

hl.curve("smooth", {
	type = "bezier",
	points = {
		{ 0.05, 0.9 },
		{ 0.1, 1.0 },
	},
})

hl.curve("snappy", {
	type = "bezier",
	points = {
		{ 0.3, 0.8 },
		{ 0.1, 1.0 },
	},
})

-----------------------
---- ANIMATIONS ------
-----------------------

hl.animation({
	leaf = "windows",
	enabled = true,
	speed = 3,
	bezier = "snappy",
	style = "popin 80%",
})

hl.animation({
	leaf = "windowsOut",
	enabled = true,
	speed = 3,
	bezier = "snappy",
	style = "popin 80%",
})

hl.animation({
	leaf = "border",
	enabled = true,
	speed = 2,
	bezier = "default",
})

hl.animation({
	leaf = "fade",
	enabled = true,
	speed = 2,
	bezier = "smooth",
})

hl.animation({
	leaf = "workspaces",
	enabled = true,
	speed = 3,
	bezier = "snappy",
	style = "slide",
})

---------------
---- INPUT ----
---------------

hl.config({
	input = {
		natural_scroll = true,
		scroll_factor = 1.0,

		touchpad = {
			natural_scroll = true,
			scroll_factor = 1.0,
		},
	},
})
