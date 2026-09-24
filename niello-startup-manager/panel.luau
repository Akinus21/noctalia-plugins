--!nonstrict
-- Niello Startup Manager: control panel v1.0.3 - minimal debug

function render()
	local items = {
		ui.label({ text = "panel loaded", fontSize = 14 }),
		ui.label({ text = "NIRI_CONFIG_DIR = " .. tostring(NIRI_CONFIG_DIR), fontSize = 12 }),
		ui.label({ text = "STARTUP_KDL = " .. tostring(STARTUP_KDL), fontSize = 12 }),
	}
	panel.render(ui.column({ gap = 8, padding = 20 }, items))
end

function onOpen(_context)
	NIRI_CONFIG_DIR = noctalia.expandPath("~/.config/niri")
	STARTUP_KDL = NIRI_CONFIG_DIR .. "/startup.kdl"
	CONFIG_KDL = NIRI_CONFIG_DIR .. "/config.kdl"
	render()
end

function onClose()
end
