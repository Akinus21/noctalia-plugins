--!nonstrict
-- Niello Handheld: quick settings (spec 8.2, BUILD on Noctalia
-- plumbing). The 95 percent surface: TDP profile, refresh rate,
-- brightness, volume is Noctalia's own control, Wi-Fi, battery,
-- and the power/lock/OSK buttons. Opened by View, the Command
-- Center button, or the reclaim landing. All actions go through
-- the engine service; this panel runs no commands itself.
-- All colours are Noctalia theme tokens.

local common = require("./common.luau")
local KEY = common.KEY

local function header()
  local mode = common.state_str(KEY.mode)
  local battery = common.state_str(KEY.battery)
  local ac = common.state_str(KEY.on_ac)
  return ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
    ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
    ui.label({
      text = "Mode: " .. (mode ~= "" and mode or "unknown"),
      color = "on_surface_variant",
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.label({
      text = "Battery: " .. (battery ~= "" and battery .. "%" or "?")
        .. (ac == "true" and " (AC)" or ""),
      color = "on_surface_variant",
    }),
  })
end

local function tdp_row()
  local cur = common.state_str(KEY.tdp_profile)
  local watts = common.state_str(KEY.tdp_w)
  local function btn(name, label)
    return ui.button({
      text = label .. (cur == name and " *" or ""),
      variant = cur == name and "filled" or "outline",
      controlSize = "md",
      onClick = "onTdp:" .. name,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "TDP" .. (watts ~= "" and watts ~= "-1" and (" (" .. watts .. "W)") or ""), color = "primary" }),
    ui.row({ gap = 8 }, {
      btn("silent", "Silent"),
      btn("performance", "Performance"),
      btn("turbo", "Turbo"),
      btn("turbo-ac", "Turbo AC"),
    }),
  })
end

local function refresh_row()
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "Refresh rate", color = "primary" }),
    ui.row({ gap = 8 }, {
      ui.button({ text = "120", variant = "outline", onClick = "onRefresh:120" }),
      ui.button({ text = "90", variant = "outline", onClick = "onRefresh:90" }),
      ui.button({ text = "60", variant = "outline", onClick = "onRefresh:60" }),
      ui.button({ text = "40", variant = "outline", onClick = "onRefresh:40" }),
    }),
  })
end

local function system_row()
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "System", color = "primary" }),
    ui.row({ gap = 8 }, {
      ui.button({ text = "Wi-Fi on", variant = "outline", onClick = "onWifi:on" }),
      ui.button({ text = "Wi-Fi off", variant = "outline", onClick = "onWifi:off" }),
      ui.button({ text = "Keyboard", variant = "outline", onClick = "onOsk" }),
      ui.button({ text = "Lock", variant = "outline", onClick = "onLock" }),
    }),
    ui.row({ gap = 8 }, {
      ui.button({ text = "Reset input config", variant = "outline", onClick = "onResetInput" }),
      ui.button({ text = "Keybinds", variant = "outline", onClick = "onKeybinds" }),
    }),
  })
end

local function status_row()
  local s = common.state_str(KEY.status)
  local e = common.state_str(KEY.last_error)
  return ui.label({
    text = e ~= "" and ("Error: " .. e) or s,
    color = e ~= "" and "destructive" or "on_surface_variant",
    wrap = true,
    maxWidth = 460,
  })
end

local is_open = false

function render()
  panel.render(ui.column({ gap = 10, padding = 12 }, {
    header(),
    tdp_row(),
    refresh_row(),
    system_row(),
    status_row(),
  }))
end

function onOpen(_context)
  is_open = true
  render()
end

function onClose()
  is_open = false
end

function onTdp(profile)
  common.issue("tdp", { profile = profile })
end

function onRefresh(hz)
  common.issue("refresh", { hz = tonumber(hz) })
end

function onWifi(which)
  common.issue("wifi", { on = which == "on" })
end

function onOsk()
  common.issue("osk", {})
end

function onLock()
  common.issue("lock", {})
end

function onResetInput()
  -- Spec 7.4: deleting the user overrides restores shipped input
  -- behaviour. The service performs the deletion and the daemon
  -- restart; the panel only asks.
  common.issue("reset_input", {})
end

function onKeybinds()
  -- Spec 8.7: the keybind settings surface. The service opens it
  -- (and closes this panel) via noctalia msg.
  common.issue("open_keybinds", {})
end

noctalia.state.watch(KEY.mode, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.tdp_profile, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.battery, function()
  if is_open then render() end
end)
