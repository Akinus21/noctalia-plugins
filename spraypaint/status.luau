--!nonstrict
-- Spray Paint: bar widget showing daemon status.
-- Reads daemon_running from noctalia.state (written by the watcher service).
-- Left-click is bound to open the control panel via widget.actions; the
-- script's onClick is a safety net for anyone who clears the binding.

local STATE_KEY = "daemon_running"

local function render()
  local running = noctalia.state.get(STATE_KEY) == true
  barWidget.setGlyph(running and "paint" or "paint-off")
  barWidget.setTooltip(running
    and "Spray Paint: watch daemon is running"
    or "Spray Paint: watch daemon is stopped")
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

-- Watch the shared state so we re-render immediately when the watcher
-- flips daemon_running, not just on the update interval.
noctalia.state.watch(STATE_KEY, function()
  render()
end)

-- Initial render so the widget has content on first load.
render()
