--!nonstrict
-- Niello Handheld: bar widget. Shows the pad mode (SHELL or
-- GAME), the active keys layer in shell mode, and the TDP
-- profile/wattage: the state a handheld user actually glances
-- at (spec 8.5; layer segment spec 8.8, Dec 28, 2026). Click
-- opens quick settings (also bound in plugin.toml
-- widget.actions).

local common = require("./common.luau")
local KEY = common.KEY

-- Why-phrases for the tooltip, mirroring the daemon's
-- wording (tongs resolve::Why::phrase): the indicator names
-- the active profile AND why it is in force.
local WHY_PHRASE = {
  temporary = "temporary override",
  yours = "your profile",
  shipped = "built-in profile",
  detected = "detected game",
  fallback = "no profile for this app",
}

local function render()
  local mode = common.state_str(KEY.mode)
  local layer = common.state_str(KEY.layer)
  local layer_name = common.state_str(KEY.layer_name)
  local profile = common.state_str(KEY.profile)
  local profile_label = common.state_str(KEY.profile_label)
  local profile_class = common.state_str(KEY.profile_class)
  local temp_override = common.state_str(KEY.temp_override)
  local tdp = common.state_str(KEY.tdp_profile)
  local watts = common.state_str(KEY.tdp_w)
  local battery = common.state_str(KEY.battery)
  barWidget.setGlyph("gamepad-2")
  local label = ""
  if mode == "game" then
    label = "GAME"
    -- A named game profile (a remapped scheme, not the
    -- passthrough pair) is named on the bar; passthrough is
    -- the understood default and stays unadorned.
    if profile_class == "game" and profile_label ~= ""
      and profile ~= "niello-game" and profile ~= "niello-game-dualsense" then
      label = label .. " " .. profile_label
    end
  elseif mode == "shell" then
    label = "SHELL"
    -- Profile indicator (per-app profiles, Dec 29, 2026):
    -- layer 0 is no longer a fixed scheme — it is the
    -- profile the ladder resolved for the focused app, so
    -- the segment names THAT profile. Generic Desktop keeps
    -- the familiar "Base" word (its label is too long for
    -- the bar; the tooltip carries the full name). A keys
    -- layer excursion (layer > 0) still renders as before:
    -- "L<n> <name>". The OSK is NOT a layer and gets no
    -- segment: Tongs preserves the layer index across an OSK
    -- show/hide, so this label keeps naming the profile the
    -- pad returns to when the keyboard closes.
    if layer ~= "" and layer ~= "0" and layer_name ~= "" then
      label = label .. " L" .. layer .. " " .. layer_name
    elseif profile_label ~= "" and profile ~= "niello-shell" then
      label = label .. " " .. profile_label
    elseif layer_name ~= "" then
      label = label .. " " .. layer_name
    end
    if temp_override ~= "" then
      label = label .. " (temp)"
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
  local profile_why = common.state_str(KEY.profile_why)
  local focused_app = common.state_str(KEY.focused_app)
  local profile_line = "unknown"
  if profile_label ~= "" then
    profile_line = profile_label
    local phrase = WHY_PHRASE[profile_why]
    if phrase ~= nil then
      profile_line = profile_line .. " — " .. phrase
    end
  end
  barWidget.setTooltip(
    "Niello Handheld\nMode: " .. (mode ~= "" and mode or "unknown")
      .. "\nLayer: " .. layer_line
      .. "\nProfile: " .. profile_line
      .. (focused_app ~= "" and ("\nApp: " .. focused_app) or "")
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
noctalia.state.watch(KEY.profile, render)
noctalia.state.watch(KEY.profile_label, render)
noctalia.state.watch(KEY.profile_class, render)
noctalia.state.watch(KEY.profile_why, render)
noctalia.state.watch(KEY.temp_override, render)
noctalia.state.watch(KEY.focused_app, render)
noctalia.state.watch(KEY.tdp_profile, render)
noctalia.state.watch(KEY.tdp_w, render)
noctalia.state.watch(KEY.battery, render)
noctalia.state.watch(KEY.os_staged, render)
noctalia.state.watch(KEY.os_version, render)

render()
