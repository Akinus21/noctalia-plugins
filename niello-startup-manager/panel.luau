--!nonstrict
-- Niello Startup Manager: control panel v1.0.4

function render()
	local home = noctalia.expandPath("~")
	local items = {
		ui.label({ text = "panel loaded", fontSize = 14 }),
		ui.label({ text = "home = " .. tostring(home), fontSize = 12 }),
	}
	panel.render(ui.column({ gap = 8, padding = 20 }, items))
end

function onOpen(_context)
	render()
end

function onClose()
end
