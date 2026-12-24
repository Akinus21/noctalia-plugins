--!nonstrict
-- Niello Handheld: engine service.
--
-- Owns every tongs CLI invocation for the plugin. Polls
-- `tongs state` for mode / TDP / battery, builds the launcher tile
-- list from desktop entries, maintains the running-window list from
-- `tongs windows`, and executes panel requests (launch, focus, TDP,
-- refresh, Wi-Fi, brightness, lock, PIN) serially.

local common = require("./common.luau")
local KEY = common.KEY

local function set_status(msg)
  noctalia.state.set(KEY.status, msg)
end

local function set_error(msg)
  noctalia.state.set(KEY.last_error, msg or "")
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("%s+$", ""))
end

local function parse_kv(stdout)
  local out = {}
  if type(stdout) ~= "string" then
    return out
  end
  for line in stdout:gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k ~= nil then
      out[k] = trim(v)
    end
  end
  return out
end

-- ----------------------------------------------------------------
-- State polling
-- ----------------------------------------------------------------

local function poll_state()
  noctalia.runAsync({ "tongs", "state" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.mode ~= nil then noctalia.state.set(KEY.mode, kv.mode) end
    if kv.device ~= nil then noctalia.state.set(KEY.device, kv.device) end
    if kv.tdp_profile ~= nil then noctalia.state.set(KEY.tdp_profile, kv.tdp_profile) end
    if kv.tdp_w ~= nil then noctalia.state.set(KEY.tdp_w, kv.tdp_w) end
    if kv.on_ac ~= nil then noctalia.state.set(KEY.on_ac, kv.on_ac) end
    if kv.battery_pct ~= nil then noctalia.state.set(KEY.battery, kv.battery_pct) end
  end)
end

local function poll_windows()
  noctalia.runAsync({ "tongs", "windows" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local wins = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local id, app, title = line:match("^(%d+)\t([^\t]*)\t(.*)$")
      if id ~= nil then
        table.insert(wins, { id = tonumber(id), app_id = app, title = title })
      end
    end
    noctalia.state.set(KEY.windows, wins)
  end)
end

-- ----------------------------------------------------------------
-- Keybind surface data (spec 8.7)
-- ----------------------------------------------------------------

local function poll_binds()
  noctalia.runAsync({ "tongs", "binds", "list" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local rows = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local id, display, group, reserved, spec, label, kind =
        line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
      if id ~= nil then
        table.insert(rows, {
          id = id,
          display = display,
          group = group,
          reserved = reserved == "1",
          spec = spec,
          label = label,
          kind = kind,
        })
      end
    end
    if #rows > 0 then
      noctalia.state.set(KEY.binds, rows)
    end
  end)
end

-- Press-to-capture (spec 8.7): the daemon swaps in a capture
-- profile and reports the pressed control over its DBus service.
-- The service polls CaptureStatus here so the panel only watches
-- state. capture_spec is the binding to assign when the capture
-- completes; nil means identify-only ("find by press").
local capture_spec = nil
local capture_tries = 0

local function capture_poll()
  noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
    "/org/niello/Tongs", "org.niello.Tongs", "CaptureStatus" }, function(result)
    local status = trim(result and result.stdout or ""):match('^s "(.*)"$') or ""
    if status == "pending" and capture_tries < 16 then
      capture_tries = capture_tries + 1
      noctalia.runAsync({ "sleep", "1" }, capture_poll)
      return
    end
    if status == "" or status == "pending" or status == "timeout" or status == "idle" then
      capture_spec = nil
      noctalia.state.set(KEY.capture_status, "timeout")
      return
    end
    -- status is the captured control id.
    noctalia.state.set(KEY.bind_sel, status)
    if capture_spec ~= nil then
      local spec = capture_spec
      capture_spec = nil
      noctalia.runAsync({ "tongs", "binds", "set", status, spec }, function(r2)
        if r2 ~= nil and r2.code ~= nil and r2.code ~= 0 then
          set_error(trim((r2.stderr or "") .. " " .. (r2.stdout or "")))
        else
          noctalia.state.set(KEY.bind_msg, trim(r2 and r2.stdout or ""))
        end
        noctalia.state.set(KEY.capture_status, "done:" .. status)
        poll_binds()
      end)
    else
      noctalia.state.set(KEY.capture_status, "found:" .. status)
    end
  end)
end

local function capture_start(spec)
  capture_spec = spec
  capture_tries = 0
  noctalia.state.set(KEY.capture_status, "pending")
  noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
    "/org/niello/Tongs", "org.niello.Tongs", "StartCapture" }, function(result)
    local out = trim(result and result.stdout or "")
    if out ~= "b true" then
      capture_spec = nil
      noctalia.state.set(KEY.capture_status, "busy")
      return
    end
    capture_poll()
  end)
end

-- ----------------------------------------------------------------
-- Launcher tiles from desktop entries
-- ----------------------------------------------------------------

-- Pinned first row: the launchers, when installed (spec 8.1).
local PINNED_SECTION = {
  ["com.valvesoftware.Steam"] = "games",
  ["com.heroicgameslauncher.hgl"] = "games",
  ["net.lutris.Lutris"] = "games",
}

local function build_tiles()
  -- The id extraction happens in the shell command, not in this
  -- callback: the async callback runs under a small CPU budget,
  -- and the original per-line path:match over ~75 desktop files
  -- exceeded it at every startup ("script callback 'async command
  -- callback' exceeded its CPU budget"), so the tiles state was
  -- never set and the launcher showed no Apps/Games sections
  -- (fixed Dec 23, 2026). The poll loop retries while the tiles
  -- state is unset, so a budget kill self-heals on a later pass.
  noctalia.runAsync({
    "sh", "-c",
    "for d in /usr/share/applications /var/lib/flatpak/exports/share/applications \"$HOME/.local/share/flatpak/exports/share/applications\" \"$HOME/.local/share/applications\"; do [ -d \"$d\" ] || continue; for f in \"$d\"/*.desktop; do [ -e \"$f\" ] || continue; b=${f##*/}; echo \"${b%.desktop}\"; done; done | sort -u",
  }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local tiles = {}
    for id in result.stdout:gmatch("[^\n]+") do
      -- Name= parsing is done by a follow-up probe only for the
      -- pinned launchers in v1; other tiles show their desktop id
      -- until the on-device pass replaces this with a tongs-side
      -- desktop entry parser (spec 8.1 time-box, M4).
      table.insert(tiles, { id = id, name = id, section = PINNED_SECTION[id] or "apps" })
    end
    if #tiles > 0 then
      noctalia.state.set(KEY.tiles, tiles)
    end
  end)
end

-- ----------------------------------------------------------------
-- Request execution (panel -> service, serial)
-- ----------------------------------------------------------------

local busy = false
local pending = nil

local function run_next()
  if busy or pending == nil then
    return
  end
  local req = pending
  pending = nil
  busy = true
  local function done(result)
    busy = false
    if result ~= nil and result.code ~= nil and result.code ~= 0 then
      set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
    end
    poll_state()
    poll_windows()
    poll_binds()
    run_next()
  end
  local kind = req.kind
  if kind == "launch" and type(req.id) == "string" then
    noctalia.runAsync({ "gtk-launch", req.id }, done)
  elseif kind == "focus" and type(req.id) == "number" then
    noctalia.runAsync({ "tongs", "focus", tostring(req.id) }, done)
  elseif kind == "tdp" and type(req.profile) == "string" then
    noctalia.runAsync({ "tongs", "hw", "set-tdp", req.profile }, done)
  elseif kind == "refresh" and type(req.hz) == "number" then
    noctalia.runAsync({ "tongs", "set-refresh", tostring(req.hz) }, done)
  elseif kind == "wifi" and type(req.on) == "boolean" then
    noctalia.runAsync({ "nmcli", "radio", "wifi", req.on and "on" or "off" }, done)
  elseif kind == "brightness" and type(req.pct) == "number" then
    noctalia.runAsync({ "brightnessctl", "set", tostring(req.pct) .. "%" }, done)
  elseif kind == "lock" then
    noctalia.runAsync({ "loginctl", "lock-session" }, done)
  elseif kind == "osk" then
    noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
      "/org/niello/Tongs", "org.niello.Tongs", "ToggleOsk" }, done)
  elseif kind == "open_keybinds" then
    -- From the quick settings panel (spec 8.7): open the keybind
    -- surface and close quick settings behind it.
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:keybinds" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:quick" }, function() end)
  elseif kind == "binds_refresh" then
    poll_binds()
    busy = false
    run_next()
  elseif kind == "bind_select" and type(req.control) == "string" then
    noctalia.state.set(KEY.bind_sel, req.control)
    busy = false
    run_next()
  elseif kind == "binds_set" and type(req.control) == "string" and type(req.spec) == "string" then
    noctalia.runAsync({ "tongs", "binds", "set", req.control, req.spec }, function(result)
      busy = false
      if result ~= nil and result.code ~= nil and result.code ~= 0 then
        set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
      else
        set_error("")
        noctalia.state.set(KEY.bind_msg, trim(result and result.stdout or ""))
      end
      poll_binds()
      run_next()
    end)
  elseif kind == "binds_capture" then
    -- Runs outside the serial queue: capture_start polls the
    -- daemon independently until the capture resolves.
    if type(req.spec) == "string" then
      capture_start(req.spec)
    else
      capture_start(nil)
    end
    busy = false
    run_next()
  elseif kind == "binds_capture_cancel" then
    capture_spec = nil
    noctalia.state.set(KEY.capture_status, "idle")
    noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
      "/org/niello/Tongs", "org.niello.Tongs", "CancelCapture" }, done)
  elseif kind == "reset_input" then
    -- Spec 7.4 config-corruption escape: remove user overrides and
    -- restart Tongs; shipped profiles in the image take over.
    noctalia.runAsync({ "sh", "-c",
      "rm -f \"$HOME/.config/niello/tongs.toml\" \"$HOME/.config/inputplumber/profiles/niello-shell.yaml\" \"$HOME/.config/inputplumber/profiles/niello-game.yaml\"; systemctl --user restart tongs.service" }, done)
  elseif kind == "pin_digit" and type(req.digit) == "string" then
    local buf = common.state_str(KEY.pin_buffer) .. req.digit
    noctalia.state.set(KEY.pin_buffer, buf)
    busy = false
    run_next()
  elseif kind == "pin_clear" then
    noctalia.state.set(KEY.pin_buffer, "")
    busy = false
    run_next()
  elseif kind == "pin_submit" then
    local buf = common.state_str(KEY.pin_buffer)
    noctalia.state.set(KEY.pin_buffer, "")
    noctalia.runAsync({ "tongs", "pin", "verify", buf }, function(result)
      busy = false
      local out = trim(result and result.stdout or "")
      noctalia.state.set(KEY.pin_status, out)
      if out == "ok" then
        -- PIN verified by Tongs (rate limiting and the 10-attempt
        -- latch live in Tongs, spec 12). Unlock the session; the
        -- Noctalia lock observes the logind unlock signal.
        noctalia.runAsync({ "loginctl", "unlock-session" }, function() end)
      end
      run_next()
    end)
  else
    busy = false
    run_next()
  end
end

noctalia.state.watch(KEY.request, function()
  local req = noctalia.state.get(KEY.request)
  if type(req) == "table" and type(req.kind) == "string" then
    pending = req
    run_next()
  end
end)

-- ----------------------------------------------------------------
-- Startup + poll loop
-- ----------------------------------------------------------------

poll_state()
poll_windows()
poll_binds()
build_tiles()
set_status("Niello Handheld engine running")

-- Poll on a slow timer via a self-rescheduling async sleep.
local function loop()
  noctalia.runAsync({ "sleep", "5" }, function()
    poll_state()
    poll_windows()
    if noctalia.state.get(KEY.binds) == nil then
      poll_binds()
    end
    if noctalia.state.get(KEY.tiles) == nil then
      build_tiles()
    end
    loop()
  end)
end
loop()
