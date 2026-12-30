--!nonstrict
-- Niello Handheld: helpers shared by the engine service and the
-- panels. Each entry runs in its own Luau VM; cross-entry
-- communication goes through noctalia.state. The service is the
-- only entry that runs the tongs CLI (exactly one writer, the same
-- pattern as akinus/niello-settings).

local M = {}

M.KEY = {
  mode = "mode",               -- string: shell | game | unknown
  device = "device",           -- string: tongs device profile id
  tdp_profile = "tdp_profile", -- string: silent | performance | turbo | turbo-ac | custom | unavailable
  tdp_w = "tdp_w",             -- string: current watts, "-1" = unknown
  refresh_rates = "refresh_rates", -- string: "120,60" offered by the panel (tongs state), "" = unknown
  refresh_current = "refresh_current", -- string: current panel refresh rate in Hz, "" = unknown
  on_ac = "on_ac",             -- string: "true" | "false"
  battery = "battery",         -- string: percent
  charge_limit = "charge_limit", -- string: charge limit percent from tongs state, "-1"/"" = unknown
  fan_rpm = "fan_rpm",         -- string: "cpu,gpu" fan RPM from tongs state, "" = unknown
  layer = "layer",             -- string: keys layer index "0".."4" (tongs state), "" = unknown
  layer_name = "layer_name",   -- string: keys layer display name (Base | Iron | Windows | System | More)
  profile = "profile",         -- string: resolved pad profile name for the focused app (tongs state), "" = unknown
  profile_label = "profile_label", -- string: resolved profile display label ("Generic Desktop", "Iron", ...)
  profile_class = "profile_class", -- string: game | tuned | generic
  profile_why = "profile_why", -- string: temporary | yours | shipped | detected | fallback (which ladder rung fired)
  temp_override = "temp_override", -- string: profile held by a Switch-now override, "" = none
  store_gen = "store_gen",     -- string: profile-store generation from the daemon; bumps when the store changes on disk
  binds = "binds",             -- table: keybind rows built by the service (spec 8.7)
  bind_actions = "bind_actions", -- table: action catalogue rows from `tongs binds actions` (spec 8.7.1)
  bind_sel = "bind_sel",       -- string: control id selected in the keybind surface
  bind_msg = "bind_msg",       -- string: last keybind action result
  capture_status = "capture_status", -- string: idle | pending | timeout | busy | found:<id> | done:<id>
  status = "status_message",   -- string: human-readable last event
  last_error = "last_error",   -- string
  request = "request",         -- table { seq, kind, ... }: panel -> service
  pin_buffer = "pin_buffer",   -- string: digits entered so far (service-owned)
  pin_status = "pin_status",   -- string: last PIN attempt outcome
  os_version = "os_version",   -- string: booted deployment version (rpm-ostree status), "" = unknown
  os_staged = "os_staged",     -- string: staged deployment version awaiting reboot, "" = none
  os_rollback = "os_rollback", -- string: rollback (previous) deployment version, "" = none
  os_msg = "os_msg",           -- string: last update/rollback action note for the panel
  overlay = "overlay",         -- string: MangoHud overlay level off | fps | full (tongs state, [perf])
  fps_limit = "fps_limit",     -- string: global FPS limit in Hz, "0" = off (tongs state, [perf])
  tdp_source = "tdp_source",   -- string: "global" | "per-game:<appid>" (tongs state)
  focused_app = "focused_app", -- string: app id of the focused window (tongs state), "" = none
  resolved_app = "resolved_app", -- string: app id the current profile resolution belongs to; survives a panel blanking the live focus
  last_app = "last_app", -- string: app id of the most recent real window focus; never blanked by a focus loss
  storage = "storage",         -- string: free-space line built by the service (df on home + Steam library, audit row 21)
  games = "games",             -- table: per-game override rows from `tongs game list`
  library = "library",         -- table: recents rows from `tongs library list` (library home Option C)
  library_msg = "library_msg", -- string: last library launch result
  game_msg = "game_msg",       -- string: last per-game action result
  firstrun_done = "firstrun_done", -- string: "true" when the first-run flag file exists (service-polled)
  wifi_on = "wifi_on",         -- string: "enabled" | "disabled" (nmcli radio wifi)
  wifi_ssid = "wifi_ssid",     -- string: active Wi-Fi connection name, "" = none
  display_scale = "display_scale", -- string: live output scale from niri outputs ("1.5"), "" = unknown
  night_force = "night_force", -- string: "true" | "false" (Noctalia nightlight.force)
  night_temp = "night_temp",   -- string: nightlight temperature_night in K ("4000")
  vrr_supported = "vrr_supported", -- string: "true" | "false" (tongs state), "" = unknown
  vrr_enabled = "vrr_enabled", -- string: "true" | "false" (tongs state), "" = unknown
  audio_sinks = "audio_sinks", -- table: { name, desc, vol, mute } sink rows from the service's pactl poll
  audio_default = "audio_default", -- string: node name of the default sink, "" = unknown
  audio_streams = "audio_streams", -- table: { id, name, vol } sink-input rows from the service's pactl poll
  wifi_radio = "wifi_radio",   -- string: "1" | "0" (NetworkManager WirelessEnabled) for the picker; KEY.wifi_on keeps its nmcli "enabled"/"disabled" semantics for the first-run panel
  wifi_networks = "wifi_networks", -- table: { ssid, signal, security, active, known } rows from the service's NetworkManager D-Bus poll (network picker, audit gap 9)
  bt_devices = "bt_devices",   -- table: { addr, name, connected, paired } rows from the service's BlueZ D-Bus poll (network picker)
  bt_on = "bt_on",             -- string: "true" | "false" (BlueZ adapter Powered), "" = unknown
  net_msg = "net_msg",         -- string: last network/Bluetooth action result for the picker panel
  profiles = "profiles",       -- table: profile rows from `tongs profiles list` (switcher panel): name, class, label, origin, internal
  profile_assocs = "profile_assocs", -- table: association rows from `tongs profiles associations`: app_id, profile, yours
  profile_msg = "profile_msg", -- string: last profile action result for the switcher panel
}

function M.issue(kind, extra)
  local cur = noctalia.state.get(M.KEY.request)
  local seq = 0
  if type(cur) == "table" and type(cur.seq) == "number" then
    seq = cur.seq
  end
  local cmd = { seq = seq + 1, kind = kind }
  if extra ~= nil then
    for k, v in pairs(extra) do
      cmd[k] = v
    end
  end
  noctalia.state.set(M.KEY.request, cmd)
end

function M.state_str(key)
  local v = noctalia.state.get(key)
  if type(v) == "string" then
    return v
  end
  return ""
end

-- Calls the handler named by an onClick spec ("onPick:guide" ->
-- handlers.onPick("guide"); "onBack" -> handlers.onBack(nil)).
-- The arg is everything after the FIRST colon, so specs whose
-- payload contains colons ("onAction:mouse:button:Left") survive.
function M.dispatch_click(handlers, spec)
  local name, arg = spec:match("^([^:]+):(.*)$")
  if name == nil then
    name, arg = spec, nil
  end
  local fn = handlers[name]
  if fn ~= nil then
    fn(arg)
  end
end

-- ----------------------------------------------------------------
-- Grid navigation (gamepad / keyboard) for panels.
--
-- Noctalia's framework gives panels Tab focus cycling only:
-- arrow keys are delivered to the focused control, and a button
-- ignores them (v5.6.0: lib/ui/split_pane_focus.cpp handles
-- Up/Down in split-pane surfaces but never Left/Right, and the
-- plugin input dispatcher handles no arrows at all). A panel
-- that wants arrow navigation declares capture_keys in
-- plugin.toml and keeps its own cursor over the button grid it
-- renders: arrows move the cursor (the item under it renders
-- with the filled variant), Return activates the item through
-- the same handler a pointer click would call.
--
-- The grid is a list of lines; each line is a list of onClick
-- specs in visual left-to-right order. Movement clamps, never
-- wraps; moving onto a shorter line clamps the column to its
-- last item. The first Return while the cursor is inactive
-- only arms the highlight, so a pointer/Tab user pressing
-- Enter is not hijacked into activating item (1,1).
--
-- The spec strings are ONLY the cursor's identity for an item.
-- They are not the button's click handler: Noctalia dispatches
-- a string onClick by looking up a global function with that
-- exact name, so "onPick:west" names nothing and a pointer
-- click on such a button silently does nothing (proven on
-- device, Dec 25, 2026 — plain names like "onBack" fired,
-- every ":arg" spec did not). Buttons that take an argument
-- must use a closure onClick (function() onPick(id) end, the
-- displays plugin's pattern); the nav cursor keeps using the
-- spec string to know which item it is on.
-- ----------------------------------------------------------------

function M.new_nav()
  local nav = { active = false, line = 1, idx = 1, grid = {} }

  function nav.set_grid(grid)
    nav.grid = grid
  end

  function nav.reset()
    nav.active = false
    nav.line = 1
    nav.idx = 1
  end

  function nav.current()
    if #nav.grid == 0 then
      return nil
    end
    if nav.line > #nav.grid then
      nav.line = #nav.grid
    end
    local line = nav.grid[nav.line]
    if nav.idx > #line then
      nav.idx = #line
    end
    return line[nav.idx]
  end

  function nav.is_current(spec)
    return nav.active and nav.current() == spec
  end

  -- Positions the cursor on the item with the given spec and
  -- activates it (used when returning to a view after a pointer
  -- click picked the item, so keyboard and pointer share one
  -- visible cursor). No-op when the spec is not in the grid.
  function nav.set_current(spec)
    for li, line in ipairs(nav.grid) do
      for ii, s in ipairs(line) do
        if s == spec then
          nav.line = li
          nav.idx = ii
          nav.active = true
          return
        end
      end
    end
  end

  function nav.move(dx, dy)
    if #nav.grid == 0 then
      return
    end
    nav.active = true
    if dy ~= 0 then
      local nl = nav.line + dy
      if nl < 1 then
        nl = 1
      end
      if nl > #nav.grid then
        nl = #nav.grid
      end
      nav.line = nl
      if nav.idx > #nav.grid[nav.line] then
        nav.idx = #nav.grid[nav.line]
      end
    end
    if dx ~= 0 then
      local line = nav.grid[nav.line]
      local ni = nav.idx + dx
      if ni < 1 then
        ni = 1
      end
      if ni > #line then
        ni = #line
      end
      nav.idx = ni
    end
  end

  -- Handles one captured chord. Returns true when navigation
  -- consumed it and the panel should re-render (activation also
  -- re-renders through the handler it dispatches to; the extra
  -- render is idempotent).
  function nav.on_key(chord, pressed, dispatch)
    if not pressed then
      return false
    end
    if chord == "left" then
      nav.move(-1, 0)
    elseif chord == "right" then
      nav.move(1, 0)
    elseif chord == "up" then
      nav.move(0, -1)
    elseif chord == "down" then
      nav.move(0, 1)
    elseif chord == "return" or chord == "kp_enter" then
      if not nav.active then
        nav.active = true
        return true
      end
      local spec = nav.current()
      if spec ~= nil and dispatch ~= nil then
        dispatch(spec)
      end
      return true
    else
      return false
    end
    return true
  end

  return nav
end

return M
