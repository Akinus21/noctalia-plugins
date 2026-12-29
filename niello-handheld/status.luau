--!nonstrict
-- Niello Handheld: bar widget. Shows the pad mode (SHELL or
-- GAME), the active keys layer in shell mode, and the TDP
-- profile/wattage: the state a handheld user actually glances
-- at (spec 8.5; layer segment spec 8.8, Dec 28, 2026). Click
-- opens quick settings (also bound in plugin.toml
-- widget.actions).

local common = require("./common.luau")
local KEY = common.KEY

local function render()
  local mode = common.state_str(KEY.mode)
  local layer = common.state_str(KEY.layer)
  local layer_name = common.state_str(KEY.layer_name)
  local tdp = common.state_str(KEY.tdp_profile)
  local watts = common.state_str(KEY.tdp_w)
  local battery = common.state_str(KEY.battery)
  barWidget.setGlyph("gamepad-2")
  local label = ""
  if mode == "game" then
    label = "GAME"
  elseif mode == "shell" then
    label = "SHELL"
    -- Keys-layer indicator: always rendered in shell mode,
    -- "Base" included — a missing segment would be
    -- indistinguishable from a dead widget, and the layer is
    -- precisely the state that silently changes what the pad
    -- buttons mean. Game mode clears the layer in Tongs, so
    -- no segment there. The OSK is NOT a layer and gets no
    -- segment: Tongs preserves the layer index across an OSK
    -- show/hide, so this label keeps naming the layer the pad
    -- returns to when the keyboard closes.
    if layer_name ~= "" then
      if layer ~= "" and layer ~= "0" then
        label = label .. " L" .. layer .. " " .. layer_name
      else
        label = label .. " " .. layer_name
      end
    end
  end
  if tdp ~= "" then
    label = label .. " " .. tdp
    if watts ~= "" and watts ~= "-1" then
      label = label .. " " .. watts .. "W"
    end
  end
  -- Update indicator (P1-6): a staged update waiting for a
  -- reboot gets a visible suffix on the bar label, so the state
  -- is glanceable without opening quick settings.
  local staged = common.state_str(KEY.os_staged)
  if staged ~= "" then
    label = label .. " [update staged]"
  end
  if noctalia.getConfig("show_label") ~= false then
    barWidget.setText(label)
  else
    barWidget.setText("")
  end
  local layer_line = "unknown"
  if mode == "game" then
    layer_line = "n/a (game mode)"
  elseif layer_name ~= "" then
    layer_line = layer_name
    if layer ~= "" and layer ~= "0" then
      layer_line = layer_line .. " (layer " .. layer .. ")"
    end
  end
  barWidget.setTooltip(
    "Niello Handheld\nMode: " .. (mode ~= "" and mode or "unknown")
      .. "\nLayer: " .. layer_line
      .. "\nTDP: " .. (tdp ~= "" and tdp or "unknown")
      .. "\nBattery: " .. (battery ~= "" and battery .. "%" or "unknown")
      .. "\nOS: " .. (common.state_str(KEY.os_version) ~= "" and common.state_str(KEY.os_version) or "unknown")
      .. (staged ~= "" and ("\nUpdate staged: " .. staged .. " (restart to apply)") or "\nUpdate: none staged")
  )
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("akinus/niello-handheld:quick")
end

noctalia.state.watch(KEY.mode, render)
noctalia.state.watch(KEY.layer, render)
noctalia.state.watch(KEY.layer_name, render)
noctalia.state.watch(KEY.tdp_profile, render)
noctalia.state.watch(KEY.tdp_w, render)
noctalia.state.watch(KEY.battery, render)
noctalia.state.watch(KEY.os_staged, render)
noctalia.state.watch(KEY.os_version, render)

render()
