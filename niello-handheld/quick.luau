--!nonstrict
-- Niello Handheld: quick settings (spec 8.2, BUILD on Noctalia
-- plumbing). The 95 percent surface: TDP profile, refresh rate,
-- brightness, volume is Noctalia's own control, Wi-Fi, battery,
-- and the power/lock/OSK buttons. Opened by View, the Command
-- Center button, or the reclaim landing. All actions go through
-- the engine service; this panel runs no commands itself.
-- All colours are Noctalia theme tokens.
--
-- Pad/keyboard navigation: capture_keys (plugin.toml) + a grid
-- cursor (common.new_nav), same as the keybinds panel. Noctalia
-- gives panels Tab cycling only and its split-pane surfaces
-- never navigate with Left/Right, so the stick could not cross
-- the TDP / refresh rows without this. The item under the
-- cursor renders with the "primary" variant (the one strong
-- highlight; the current TDP profile keeps its own "default"
-- fill + " *" suffix, which is data, not a cursor). Return
-- activates the item under the cursor like a click.
--
-- Pointer clicks: buttons that take an argument use a closure
-- onClick, never a string spec — Noctalia looks a string spec
-- up as a global function name, so "onTdp:turbo" silently
-- never fired (see common.luau). Plain no-argument string
-- specs ("onOsk") do work and are kept where they occur.

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()

-- The panel's button grid, in render order (click specs).
local QUICK_GRID = {
  { "onTdp:silent", "onTdp:performance", "onTdp:turbo", "onTdp:turbo-ac" },
  { "onRefresh:120", "onRefresh:90", "onRefresh:60", "onRefresh:40" },
  { "onWifi:on", "onWifi:off", "onOsk", "onLock" },
  { "onResetInput", "onKeybinds" },
}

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
      variant = nav.is_current("onTdp:" .. name) and "primary"
        or (cur == name and "default" or "outline"),
      controlSize = "md",
      onClick = function() onTdp(name) end,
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
  local function btn(hz)
    return ui.button({
      text = hz,
      variant = nav.is_current("onRefresh:" .. hz) and "primary" or "outline",
      onClick = function() onRefresh(hz) end,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "Refresh rate", color = "primary" }),
    ui.row({ gap = 8 }, {
      btn("120"),
      btn("90"),
      btn("60"),
      btn("40"),
    }),
  })
end

local function system_row()
  local function btn(label, spec, handler)
    return ui.button({
      text = label,
      variant = nav.is_current(spec) and "primary" or "outline",
      onClick = handler,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "System", color = "primary" }),
    ui.row({ gap = 8 }, {
      btn("Wi-Fi on", "onWifi:on", function() onWifi("on") end),
      btn("Wi-Fi off", "onWifi:off", function() onWifi("off") end),
      btn("Keyboard", "onOsk", "onOsk"),
      btn("Lock", "onLock", "onLock"),
    }),
    ui.row({ gap = 8 }, {
      btn("Reset input config", "onResetInput", "onResetInput"),
      btn("Keybinds", "onKeybinds", "onKeybinds"),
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
  nav.set_grid(QUICK_GRID)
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
  nav.reset()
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

-- Captured chords (plugin.toml capture_keys): the arrows move
-- the grid cursor, Return activates the item under it through
-- the same handler a click would call.
local click_handlers = {
  onTdp = onTdp,
  onRefresh = onRefresh,
  onWifi = onWifi,
  onOsk = onOsk,
  onLock = onLock,
  onResetInput = onResetInput,
  onKeybinds = onKeybinds,
}

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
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
