--!nonstrict
-- Niello Startup Manager: bar widget.
-- Shows entry count and opens the control panel on click.

local ENTRY_COUNT_KEY = "entry_count"

local count = 0

local function render()
	barWidget.setGlyph("play")
	if count == 0 then
		barWidget.setText("")
		barWidget.setTooltip("Niello Startup Manager: no entries")
	else
		barWidget.setText(tostring(count))
		barWidget.setTooltip("Niello Startup Manager: " .. count .. " startup entr" .. (count == 1 and "y" or "ies"))
	end
end

function update()
	render()
end

-- Watch for entry count changes from the panel
noctalia.state.watch(ENTRY_COUNT_KEY, function(value)
	count = value or 0
	render()
end)

function onClick()
	noctalia.notify("Startup Manager", "Opening panel…")
	noctalia.togglePanel("akinus/niello-startup-manager:control")
end

-- Initial render so the widget is visible immediately on load
render()
