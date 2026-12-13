--!nonstrict
-- Niello Settings: bar widget showing the live authentication methods.
-- Reads shared state written by the engine service (service.luau):
-- sudo_status and login_status. Left-click is bound to open the
-- control panel via widget.actions; the script's onClick is a safety
-- net for anyone who clears the binding.

local SUDO_KEY = "sudo_status"
local LOGIN_KEY = "login_status"

local function state_str(key)
  local v = noctalia.state.get(key)
  if type(v) == "string" and v ~= "" then
    return v
  end
  return "unknown"
end

local function render()
  local sudo = state_str(SUDO_KEY)
  local login = state_str(LOGIN_KEY)
  barWidget.setGlyph("settings")
  barWidget.setTooltip(
    "Niello Settings\nSudo: " .. sudo .. "\nLogin: " .. login
  )
  if noctalia.getConfig("show_label") ~= false then
    barWidget.setText(sudo == "unknown" and "" or sudo)
  else
    barWidget.setText("")
  end
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("akinus/niello-settings:control")
end

noctalia.state.watch(SUDO_KEY, function()
  render()
end)

noctalia.state.watch(LOGIN_KEY, function()
  render()
end)

render()
