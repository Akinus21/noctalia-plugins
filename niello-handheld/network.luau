--!nonstrict
-- Niello Handheld: network + Bluetooth picker (audit gap 9,
-- Dec 29, 2026 — the route-around option Gabriel approved).
--
-- Why this exists: Noctalia's control-centre network and
-- Bluetooth pages can be OPENED by pad shortcut but their
-- content never takes pad focus — the network rows, the
-- Wi-Fi toggle and every connect button are unreachable
-- (audit Addition 1b/c, proven on device). This panel is
-- the same job inside the handheld plugin, where the grid
-- cursor model works: list Wi-Fi networks and connect /
-- disconnect, list Bluetooth devices and connect /
-- disconnect (and attempt pairing), all pad-navigable.
--
-- All system work lives in the engine service, which talks
-- to NetworkManager and BlueZ over the system bus (D-Bus
-- via a python/Gio helper); this panel renders rows and
-- issues requests, like every other panel here.
--
-- Wi-Fi safety shape: connecting to another network drops
-- the current one, and disconnecting drops it too, so a
-- network press ARMS first ("Tap again to ...") and only
-- the second press executes — the rollback two-tap pattern.
-- Bluetooth connect/disconnect is single-press: it cannot
-- strand the shell's own connectivity.
--
-- Pairing honesty: Pair calls BlueZ Device1.Pair, which is
-- answered by whatever agent the shell registered
-- (Noctalia's). This surface runs no PIN agent of its own;
-- when pairing cannot complete, BlueZ's error lands on the
-- status line verbatim.

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()
local is_open = false
local armed_ssid = nil -- network row armed for its second tap

local function networks()
  local v = noctalia.state.get(KEY.wifi_networks)
  if type(v) == "table" then return v end
  return {}
end

local function devices()
  local v = noctalia.state.get(KEY.bt_devices)
  if type(v) == "table" then return v end
  return {}
end

local function net_spec(n)
  return "onNet:" .. n.ssid
end

local function bt_spec(d)
  return "onBt:" .. d.addr
end

-- Grid lines in render order, each with the key of the row
-- that renders it (scroll-follow, same pattern as the quick
-- panel): radio row, one line per network, one per device,
-- the refresh row.
local function net_lines()
  local lines = {
    { key = "nl-radio", specs = { "onWifi:on", "onWifi:off" } },
  }
  for i, n in ipairs(networks()) do
    table.insert(lines, { key = "nl-net-" .. i, specs = { net_spec(n) } })
  end
  for i, d in ipairs(devices()) do
    table.insert(lines, { key = "nl-bt-" .. i, specs = { bt_spec(d) } })
  end
  table.insert(lines, { key = "nl-refresh", specs = { "onRefresh" } })
  return lines
end

function onWifi(which)
  armed_ssid = nil
  common.issue("wifi", { on = which == "on" })
end

function onNet(ssid)
  local target = nil
  for _, n in ipairs(networks()) do
    if n.ssid == ssid then
      target = n
      break
    end
  end
  if target == nil then
    armed_ssid = nil
    return
  end
  if armed_ssid ~= ssid then
    -- First tap arms; the row re-renders with the exact
    -- consequence on its label.
    armed_ssid = ssid
    render()
    return
  end
  armed_ssid = nil
  if target.active then
    common.issue("wifi_disconnect", {})
  else
    common.issue("wifi_connect", { ssid = ssid })
  end
end

function onBt(addr)
  local target = nil
  for _, d in ipairs(devices()) do
    if d.addr == addr then
      target = d
      break
    end
  end
  if target == nil then
    return
  end
  armed_ssid = nil
  if target.connected then
    common.issue("bt_disconnect", { addr = addr })
  elseif target.paired then
    common.issue("bt_connect", { addr = addr })
  else
    common.issue("bt_pair", { addr = addr })
  end
end

function onRefresh()
  armed_ssid = nil
  common.issue("net_refresh", {})
end

local click_handlers = {
  onWifi = onWifi,
  onNet = onNet,
  onBt = onBt,
  onRefresh = onRefresh,
}

local function header()
  local ssid = common.state_str(KEY.wifi_ssid)
  local radio = common.state_str(KEY.wifi_radio)
  local bt = common.state_str(KEY.bt_on)
  local right = "Wi-Fi " .. (radio == "1" and "on" or "off")
    .. (ssid ~= "" and (" · " .. ssid) or "")
    .. " · BT " .. (bt == "true" and "on" or "off")
  return ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
    ui.glyph({ name = "wifi", size = 18, color = "primary" }),
    ui.label({ text = "Network & Bluetooth", color = "on_surface_variant" }),
    ui.spacer({ flexGrow = 1 }),
    ui.label({ text = right, color = "on_surface_variant" }),
  })
end

local function wifi_section()
  local radio = common.state_str(KEY.wifi_radio)
  local on = radio == "1"
  local lines = {
    ui.label({ text = "Wi-Fi", color = "primary" }),
    ui.row({ gap = 8, key = "nl-radio" }, {
      ui.button({
        text = "On" .. (on and " *" or ""),
        variant = nav.is_current("onWifi:on") and "primary"
          or (on and "default" or "outline"),
        onClick = function() onWifi("on") end,
      }),
      ui.button({
        text = "Off" .. (not on and " *" or ""),
        variant = nav.is_current("onWifi:off") and "primary"
          or (not on and "default" or "outline"),
        onClick = function() onWifi("off") end,
      }),
    }),
  }
  local nets = networks()
  if not on then
    table.insert(lines, ui.label({
      text = "Wi-Fi is off.",
      color = "on_surface_variant", wrap = true, maxWidth = 500,
    }))
  elseif #nets == 0 then
    table.insert(lines, ui.label({
      text = "Scanning… no networks seen yet. Refresh in a moment.",
      color = "on_surface_variant", wrap = true, maxWidth = 500,
    }))
  end
  for i, n in ipairs(nets) do
    local armed = armed_ssid == n.ssid
    local text
    if armed and n.active then
      text = "Tap again to disconnect " .. n.ssid
    elseif armed then
      text = "Tap again to connect to " .. n.ssid .. " (drops the current network)"
    else
      text = n.ssid .. " · " .. n.signal .. "% · " .. n.security
        .. (n.known and " · saved" or "")
        .. (n.active and " · connected" or "")
    end
    table.insert(lines, ui.row({ gap = 8, key = "nl-net-" .. i }, {
      ui.button({
        text = text,
        variant = nav.is_current(net_spec(n)) and "primary"
          or (n.active and "default" or "outline"),
        contentAlign = "start",
        onClick = function() onNet(n.ssid) end,
      }),
    }))
  end
  return ui.column({ gap = 6, padding = 8 }, lines)
end

local function bt_section()
  local bt = common.state_str(KEY.bt_on)
  local lines = {
    ui.label({
      text = "Bluetooth" .. (bt == "false" and " (adapter off)" or ""),
      color = "primary",
    }),
  }
  local devs = devices()
  if #devs == 0 then
    table.insert(lines, ui.label({
      text = "No Bluetooth devices known. Pair a device once (Noctalia control centre) and it will appear here.",
      color = "on_surface_variant", wrap = true, maxWidth = 500,
    }))
  end
  for i, d in ipairs(devs) do
    local state = d.connected and "connected"
      or (d.paired and "paired" or "not paired — tap to pair")
    table.insert(lines, ui.row({ gap = 8, key = "nl-bt-" .. i }, {
      ui.button({
        text = d.name .. " · " .. state,
        variant = nav.is_current(bt_spec(d)) and "primary"
          or (d.connected and "default" or "outline"),
        contentAlign = "start",
        onClick = function() onBt(d.addr) end,
      }),
    }))
  end
  return ui.column({ gap = 6, padding = 8 }, lines)
end

local function footer()
  local msg = common.state_str(KEY.net_msg)
  local e = common.state_str(KEY.last_error)
  return ui.column({ gap = 6, padding = 8 }, {
    ui.row({ gap = 8, key = "nl-refresh" }, {
      ui.button({
        text = "Refresh",
        variant = nav.is_current("onRefresh") and "primary" or "outline",
        onClick = "onRefresh",
      }),
    }),
    ui.label({
      text = e ~= "" and ("Error: " .. e) or msg,
      color = e ~= "" and "destructive" or "on_surface_variant",
      wrap = true,
      maxWidth = 500,
    }),
  })
end

function render()
  local lines = net_lines()
  local grid = {}
  for _, line in ipairs(lines) do
    table.insert(grid, line.specs)
  end
  nav.set_grid(grid)
  local reveal = nil
  if nav.active and lines[nav.line] ~= nil then
    reveal = lines[nav.line].key
  end
  panel.render(ui.scroll({ gap = 10, padding = 12, revealKey = reveal }, {
    header(),
    wifi_section(),
    bt_section(),
    footer(),
  }))
end

function onOpen(_context)
  is_open = true
  armed_ssid = nil
  nav.reset()
  common.issue("net_refresh", {})
  common.issue("panel_open", { panel = "network", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "network", open = false })
end

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

noctalia.state.watch(KEY.wifi_networks, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.wifi_radio, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.wifi_ssid, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.bt_devices, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.bt_on, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.net_msg, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.last_error, function()
  if is_open then render() end
end)
