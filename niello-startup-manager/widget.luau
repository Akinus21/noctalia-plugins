--!nonstrict
-- Niello Startup Manager: bar widget.
-- Shows entry count and opens the control panel on click.

local ENTRY_COUNT_KEY = "entry_count"

local count = 0

local function render()
	barWidget.setGlyph("player-play")
	if count == 0 then
		barWidget.setText("")
		barWidget.setTooltip("Niello Startup Manager: no entries")
	else
		barWidget.setText(tostring(count))
		barWidget.setTooltip("Niello Startup Manager: " .. count .. " startup entr" .. (count == 1 and "y" or "ies"))
	end
end

function update()
	-- Re-read the count the loader service published so the widget is
	-- correct even when it loaded before the service ran.
	local v = noctalia.state.get(ENTRY_COUNT_KEY)
	if type(v) == "number" then
		count = v
	end
	render()
end

-- Watch for entry count changes from the panel
noctalia.state.watch(ENTRY_COUNT_KEY, function(value)
	count = value or 0
	render()
end)

function onClick()
	noctalia.togglePanel("akinus/niello-startup-manager:control")
end

-- Initial render so the widget is visible immediately on load
render()
