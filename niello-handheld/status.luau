--!nonstrict
-- Niello Handheld: bar widget. Shows the pad mode (SHELL or GAME)
-- and the active TDP profile/wattage: the two pieces of state a
-- handheld user actually glances at (spec 8.5). Click opens quick
-- settings (also bound in plugin.toml widget.actions).

local common = require("./common.luau")
local KEY = common.KEY

local function render()
  local mode = common.state_str(KEY.mode)
  local tdp = common.state_str(KEY.tdp_profile)
  local watts = common.state_str(KEY.tdp_w)
  local battery = common.state_str(KEY.battery)
  barWidget.setGlyph("gamepad-2")
  local label = ""
  if mode == "game" then
    label = "GAME"
  elseif mode == "shell" then
    label = "SHELL"
  end
  if tdp ~= "" then
    label = label .. " " .. tdp
    if watts ~= "" and watts ~= "-1" then
      label = label .. " " .. watts .. "W"
    end
  end
  if noctalia.getConfig("show_label") ~= false then
    barWidget.setText(label)
  else
    barWidget.setText("")
  end
  barWidget.setTooltip(
    "Niello Handheld\nMode: " .. (mode ~= "" and mode or "unknown")
      .. "\nTDP: " .. (tdp ~= "" and tdp or "unknown")
      .. "\nBattery: " .. (battery ~= "" and battery .. "%" or "unknown")
  )
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("akinus/niello-handheld:quick")
end

noctalia.state.watch(KEY.mode, render)
noctalia.state.watch(KEY.tdp_profile, render)
noctalia.state.watch(KEY.tdp_w, render)
noctalia.state.watch(KEY.battery, render)

render()
