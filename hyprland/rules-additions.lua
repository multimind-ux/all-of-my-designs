-- Add to hyprland/rules.lua

-- CachyOS screensaver must always be true fullscreen on its monitor.
hl.window_rule({ match = { class = "org.screensaver" }, fullscreen = true })
