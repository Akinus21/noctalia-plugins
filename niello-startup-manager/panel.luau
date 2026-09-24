--!nonstrict
-- v1.0.7 debug panel

function render()
	panel.render(ui.column({ gap = 8, padding = 20 }, {
		ui.label({ text = "v1.0.7 panel loaded", fontSize = 14 }),
		ui.label({ text = "NIRI_CONFIG_DIR = " .. tostring(NIRI_CONFIG_DIR), fontSize = 12 }),
	}))
end

function onOpen(_context)
	NIRI_CONFIG_DIR = noctalia.expandPath("~") .. "/.config/niri"
	STARTUP_KDL = NIRI_CONFIG_DIR .. "/startup.kdl"
	CONFIG_KDL = NIRI_CONFIG_DIR .. "/config.kdl"

	-- Try has_include
	local configured = has_include()
	panel.render(ui.column({ gap = 8, padding = 20 }, {
		ui.label({ text = "v1.0.7 loaded, configured=" .. tostring(configured), fontSize = 14 }),
		ui.label({ text = "STARTUP_KDL = " .. tostring(STARTUP_KDL), fontSize = 12 }),
		ui.label({ text = "CONFIG_KDL = " .. tostring(CONFIG_KDL), fontSize = 12 }),
	}))
end

function onClose()
end

local function has_include()
	local content = noctalia.readFile(CONFIG_KDL)
	return content and content:find("include \"./startup.kdl\"", 1, true) ~= nil
end
