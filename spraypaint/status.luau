--!nonstrict
-- Spray Paint: bar widget showing watcher status.
-- Reads shared state written by the watcher service (service.luau):
-- daemon_running (automatic recoloring armed) and last_output.
-- Left-click is bound to open the control panel via widget.actions; the
-- script's onClick is a safety net for anyone who clears the binding.

local STATE_KEY = "daemon_running"
local OUTPUT_KEY = "last_output"

local function render()
  local running = noctalia.state.get(STATE_KEY) == true
  local dropped = noctalia.state.get(OUTPUT_KEY)
  barWidget.setGlyph(running and "paint" or "paint-off")
  local tip = running
    and "Spray Paint: automatic recoloring is on"
    or "Spray Paint: automatic recoloring is off"
  if type(dropped) == "string" and dropped ~= "" then
    tip = tip .. "\nLast dropped: " .. dropped
  end
  barWidget.setTooltip(tip)
  if noctalia.getConfig("show_label") ~= false then
    barWidget.setText(running
      and "running"
      or "stopped")
  else
    barWidget.setText("")
  end
end

function update()
  -- Re-render every tick so the widget stays in sync with the service.
  render()
end

function onClick()
  noctalia.togglePanel("akinus/spraypaint:control")
end

-- Watch the shared state so we re-render immediately when the service
-- flips daemon_running or drops a new file, not just on the update
-- interval.
noctalia.state.watch(STATE_KEY, function()
  render()
end)

noctalia.state.watch(OUTPUT_KEY, function()
  render()
end)

-- Initial render so the widget has content on first load.
render()
