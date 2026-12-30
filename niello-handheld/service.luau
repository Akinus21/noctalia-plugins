--!nonstrict
-- Niello Handheld: engine service.
--
-- Owns every tongs CLI invocation for the plugin. Polls
-- `tongs state` for mode / TDP / battery and executes panel
-- requests (TDP, refresh, Wi-Fi, brightness, lock, OSK, keybinds,
-- PIN) serially. The custom tile launcher was removed Dec 24,
-- 2026 (spec 8.1 as amended): Guide opens Noctalia's stock
-- launcher, driven by Tongs, so the service no longer builds
-- tiles or polls windows.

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

-- OSD (handheld spec): volume and brightness already pop
-- Noctalia's own OSD via the niri hardware-key binds; TDP and
-- refresh-rate changes go through the custom OSD kind instead
-- (`noctalia msg osd-show <icon> <value>`, Noctalia v5.6.0 IPC,
-- gated by [osd.kinds] custom = true in Niello's shipped
-- Noctalia settings). The IPC form is used rather than
-- noctalia.osd.show because that plugin API requires
-- plugin_api >= 39 and this plugin declares 28.
-- For TDP the popup waits for the follow-up state poll so it
-- can show the wattage Tongs actually applied, not the value
-- the panel asked for; it only fires when the polled profile
-- matches the requested one, and expires after a few polls so
-- a dead daemon cannot surface a stale popup later. The quick
-- panel status line stays as the fallback record either way.
local osd_pending_profile = nil
local osd_pending_polls = 0

local function show_osd(icon, value)
  noctalia.runAsync({ "noctalia", "msg", "osd-show", icon, value }, function() end)
end

local TDP_LABELS = {
  silent = "Silent",
  performance = "Performance",
  turbo = "Turbo",
  ["turbo-ac"] = "Turbo AC",
}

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
    if kv.refresh_rates ~= nil then noctalia.state.set(KEY.refresh_rates, kv.refresh_rates) end
    if kv.refresh_current ~= nil then noctalia.state.set(KEY.refresh_current, kv.refresh_current) end
    if kv.vrr_supported ~= nil then noctalia.state.set(KEY.vrr_supported, kv.vrr_supported) end
    if kv.vrr_enabled ~= nil then noctalia.state.set(KEY.vrr_enabled, kv.vrr_enabled) end
    if kv.on_ac ~= nil then noctalia.state.set(KEY.on_ac, kv.on_ac) end
    if kv.battery_pct ~= nil then noctalia.state.set(KEY.battery, kv.battery_pct) end
    if kv.charge_limit_pct ~= nil then noctalia.state.set(KEY.charge_limit, kv.charge_limit_pct) end
    if kv.fan_rpm ~= nil then noctalia.state.set(KEY.fan_rpm, kv.fan_rpm) end
    if kv.overlay ~= nil then noctalia.state.set(KEY.overlay, kv.overlay) end
    if kv.fps_limit ~= nil then noctalia.state.set(KEY.fps_limit, kv.fps_limit) end
    if kv.tdp_source ~= nil then noctalia.state.set(KEY.tdp_source, kv.tdp_source) end
    if kv.focused_app ~= nil then noctalia.state.set(KEY.focused_app, kv.focused_app) end
    -- Keys layer (spec 8.8): this poll feeds only the
    -- persistent bar indicator in status.luau. The layer-change
    -- TOAST is fired by Tongs itself at the moment of change:
    -- layer changes originate in the daemon (pad events), the
    -- plugin API has no D-Bus subscription the service could
    -- react with, and a toast riding this 5 s poll would arrive
    -- seconds after the buttons already changed meaning.
    if kv.layer ~= nil then noctalia.state.set(KEY.layer, kv.layer) end
    if kv.layer_name ~= nil then noctalia.state.set(KEY.layer_name, kv.layer_name) end
    -- Per-app profile resolution (proposal Dec 29, 2026):
    -- the profile in force for the focused app, its label,
    -- and which ladder rung fired. Feeds the bar indicator
    -- (status.luau) and the profile switcher panel. Like the
    -- layer, the change TOAST is the daemon's (it fires at
    -- the moment of the focus change, debounced there); this
    -- poll owns only the persistent state.
    if kv.profile ~= nil then noctalia.state.set(KEY.profile, kv.profile) end
    if kv.profile_label ~= nil then noctalia.state.set(KEY.profile_label, kv.profile_label) end
    if kv.profile_class ~= nil then noctalia.state.set(KEY.profile_class, kv.profile_class) end
    if kv.profile_why ~= nil then noctalia.state.set(KEY.profile_why, kv.profile_why) end
    if kv.temp_override ~= nil then noctalia.state.set(KEY.temp_override, kv.temp_override) end
    if kv.store_gen ~= nil then noctalia.state.set(KEY.store_gen, kv.store_gen) end
    if osd_pending_profile ~= nil then
      osd_pending_polls = osd_pending_polls + 1
      if kv.tdp_profile == osd_pending_profile then
        local label = TDP_LABELS[osd_pending_profile] or osd_pending_profile
        local text = "TDP: " .. label
        if kv.tdp_w ~= nil and kv.tdp_w ~= "-1" and kv.tdp_w ~= "" then
          text = text .. " (" .. kv.tdp_w .. "W)"
        end
        osd_pending_profile = nil
        show_osd("gauge", text)
      elseif osd_pending_polls >= 4 then
        osd_pending_profile = nil
      end
    end
  end)
end

-- ----------------------------------------------------------------
-- OS update state (audit rows 19/20, P1-6)
-- ----------------------------------------------------------------
-- `bootc status --json` refuses non-root callers on this image
-- (verified on device Dec 28, 2026: "This command must be
-- executed as the root user"), so the unattended source is
-- `rpm-ostree status --json`, which the unprivileged user can
-- read. Its JSON is far too large to decode inside an async
-- callback's CPU budget (the Dec 23 launcher-tiles lesson), so a
-- python one-liner on the device reduces it to three KV lines.
-- Deployments: booted -> current version; staged -> update
-- waiting for reboot; first remaining -> rollback target.
local UPDATE_POLL_CMD = "python3 -c 'import json,subprocess;"
  .. "d=json.loads(subprocess.check_output([\"rpm-ostree\",\"status\",\"--json\"]));"
  .. "ds=d[\"deployments\"];"
  .. "b=[x for x in ds if x.get(\"booted\")];"
  .. "s=[x for x in ds if x.get(\"staged\")];"
  .. "r=[x for x in ds if not x.get(\"booted\") and not x.get(\"staged\")];"
  .. "print(\"os_version=\"+((b[0].get(\"version\") or \"\") if b else \"\"));"
  .. "print(\"os_staged=\"+((s[0].get(\"version\") or \"\") if s else \"\"));"
  .. "print(\"os_rollback=\"+((r[0].get(\"version\") or \"\") if r else \"\"))'"

local function poll_update()
  noctalia.runAsync({ "sh", "-c", UPDATE_POLL_CMD }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.os_version ~= nil then noctalia.state.set(KEY.os_version, kv.os_version) end
    if kv.os_staged ~= nil then noctalia.state.set(KEY.os_staged, kv.os_staged) end
    if kv.os_rollback ~= nil then noctalia.state.set(KEY.os_rollback, kv.os_rollback) end
  end)
end

-- ----------------------------------------------------------------
-- Storage free space (audit row 21, P2-14)
-- ----------------------------------------------------------------
-- One line per filesystem that matters on a handheld: the
-- home volume (which also holds the adopted Steam library at
-- ~/.local/share/Steam — same filesystem, stated once with
-- both names so nobody reads it as two disks) and any mounted
-- microSD under /run/media. Reduced to a single display string
-- by a python one-liner, same pattern as the update poll (the
-- Luau callback stays a cheap KV parse). Values are df's:
-- shutil.disk_usage reads the same statvfs numbers.
local STORAGE_POLL_CMD = "python3 -c 'import os,shutil;"
  .. "u=shutil.disk_usage(os.path.expanduser(\"~\"));"
  .. "print(\"storage_free=\"+(\"Home / Steam library: %.0f GB free of %.0f GB\"%(u.free/1e9,u.total/1e9)));"
  .. "m=\"/run/media\";"
  .. "cards=[os.path.join(m,d) for d in (os.listdir(m) if os.path.isdir(m) else [])];"
  .. "print(\"storage_card=\"+(\"microSD: %.0f GB free of %.0f GB\"%((lambda v:(v.free/1e9,v.total/1e9))(shutil.disk_usage(cards[0]))) if cards else \"\"))'"

local function poll_storage()
  noctalia.runAsync({ "sh", "-c", STORAGE_POLL_CMD }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.storage_free ~= nil and kv.storage_free ~= "" then
      local line = kv.storage_free
      if kv.storage_card ~= nil and kv.storage_card ~= "" then
        line = line .. " · " .. kv.storage_card
      end
      noctalia.state.set(KEY.storage, line)
    end
  end)
end

-- ----------------------------------------------------------------
-- Display scale + night mode + Wi-Fi + first-run state
-- (audit rows 28/29/22, P3-19/P3-17/P2-12)
-- ----------------------------------------------------------------
-- Scale: the live value comes from `niri msg -j outputs`,
-- reduced to one KV line by a python one-liner (same pattern as
-- the update poll: the full JSON is too large for a callback's
-- CPU budget). The internal panel (eDP-*) wins; logical.scale
-- is the effective scale. Applying goes through the niri CLI
-- output verb (`niri msg output <conn> scale <v>`), the same
-- verb the displays plugin's helper uses; the follow-up poll
-- is the read-back. Live-only by design here: the image config
-- pins 1.5, so a reboot returns to 1.5 unless the choice is
-- also made in the displays panel (which persists to kdl).
local DISPLAY_POLL_CMD = "NIRI_SOCKET=$(ls -t ${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/niri.*.sock 2>/dev/null | head -1)"
  .. " python3 -c 'import json,subprocess;"
  .. "d=json.loads(subprocess.check_output([\"niri\",\"msg\",\"-j\",\"outputs\"]));"
  .. "ks=sorted(d.keys(),key=lambda k:(not k.startswith(\"eDP\"),k));"
  .. "s=\"\";"
  .. "\nfor k in ks:"
  .. "\n l=d[k].get(\"logical\") or {}"
  .. "\n if l.get(\"scale\") is not None:"
  .. "\n  s=\"%g\" % l[\"scale\"]; break"
  .. "\nprint(\"display_scale=\"+s)'"

local SCALE_APPLY_CMD = "NIRI_SOCKET=$(ls -t ${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/niri.*.sock 2>/dev/null | head -1)"
  .. " python3 -c 'import json,subprocess,sys;"
  .. "v=sys.argv[1];"
  .. "d=json.loads(subprocess.check_output([\"niri\",\"msg\",\"-j\",\"outputs\"]));"
  .. "ks=sorted(d.keys(),key=lambda k:(not k.startswith(\"eDP\"),k));"
  .. "c=ks[0] if ks else \"\";"
  .. "sys.exit(subprocess.call([\"niri\",\"msg\",\"output\",c,\"scale\",v])) if c else sys.exit(1)'"

local function poll_display()
  noctalia.runAsync({ "sh", "-c", DISPLAY_POLL_CMD }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.display_scale ~= nil then noctalia.state.set(KEY.display_scale, kv.display_scale) end
  end)
end

-- Night mode: Noctalia v5.6.0 has a native gamma engine —
-- `noctalia msg config-get nightlight` reports enabled / force
-- / temperature_day / temperature_night (verified on device
-- Dec 28, 2026: config-set nightlight.force true logs
-- "[gamma] target 4000K (force=true)" in the noctalia journal
-- and the temperature is applied at output gamma, so screen-
-- shots, which capture pre-gamma pixels, do not show it).
-- The toggle is the FORCED mode (temperature_night, now,
-- regardless of the sun schedule); strength is
-- temperature_night itself. No gammastep/wlsunset is installed
-- or needed. The msg nightlight-*-toggle commands return "ok"
-- but do not reflect in config-get, so the service always sets
-- explicit values with config-set and reads back here.
local function poll_night()
  noctalia.runAsync({ "noctalia", "msg", "config-get", "nightlight" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    for line in result.stdout:gmatch("[^\n]+") do
      local k, v = line:match("^([%w_]+)%s*=%s*(.-)%s*$")
      if k == "force" then
        noctalia.state.set(KEY.night_force, v)
      elseif k == "temperature_night" then
        noctalia.state.set(KEY.night_temp, v)
      end
    end
  end)
end

-- Wi-Fi state for the first-run panel: radio state plus the
-- active wireless connection name (nmcli, cheap text only).
local WIFI_POLL_CMD = "printf 'wifi_on=%s\\n' \"$(nmcli radio wifi 2>/dev/null)\";"
  .. "printf 'wifi_ssid=%s\\n' \"$(nmcli -t -f NAME,TYPE connection show --active 2>/dev/null"
  .. " | awk -F: '$2==\"802-11-wireless\"{print $1; exit}')\""

local function poll_wifi()
  noctalia.runAsync({ "sh", "-c", WIFI_POLL_CMD }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.wifi_on ~= nil then noctalia.state.set(KEY.wifi_on, kv.wifi_on) end
    if kv.wifi_ssid ~= nil then noctalia.state.set(KEY.wifi_ssid, kv.wifi_ssid) end
  end)
end

-- First-run completion flag: a plain file, so it survives
-- noctalia restarts and plugin updates. Absent = never run.
local FIRSTRUN_FILE = ".local/state/niello-handheld/firstrun-done"
local firstrun_autoshown = false

local function poll_firstrun()
  noctalia.runAsync({ "sh", "-c",
    "if [ -f \"$HOME/" .. FIRSTRUN_FILE .. "\" ]; then echo firstrun_done=true;"
      .. " else echo firstrun_done=false; fi" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local kv = parse_kv(result.stdout)
    if kv.firstrun_done ~= nil then
      noctalia.state.set(KEY.firstrun_done, kv.firstrun_done)
    end
  end)
end

-- Shown once: on a fresh install (flag absent) the guide opens
-- itself shortly after the shell is up; it never auto-opens
-- again once the flag exists. Driven from the poll loop below
-- (ticks ~10-20 s after service start), not from the startup
-- poll: a panel-open issued in the first seconds after a
-- noctalia restart races shell readiness and is silently
-- dropped (verified on device Dec 28, 2026 — the startup-poll
-- sleep chain never landed the panel in 30 s, while the same
-- command from a settled shell opens it at once).
local function firstrun_autoshow_tick(tick)
  if firstrun_autoshown or tick < 2 or tick > 4 then
    return
  end
  -- Check the file directly at each tick: the startup poll's
  -- state write proved unreliable for this (0.3.8/0.3.9 device
  -- tests: flag absent for 30 s+, no auto-open, while the
  -- file check below and a manual panel-open both work).
  noctalia.runAsync({ "sh", "-c",
    "if [ -f \"$HOME/" .. FIRSTRUN_FILE .. "\" ]; then echo present; else echo absent; fi" },
    function(result)
      if firstrun_autoshown or result == nil or result.stdout == nil then
        return
      end
      firstrun_autoshown = true
      if trim(result.stdout) == "absent" then
        noctalia.runAsync({ "noctalia", "msg", "panel-open",
          "akinus/niello-handheld:firstrun" }, function() end)
      end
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
    -- Keep this callback cheap: async command callbacks run
    -- under a small CPU budget (the Dec 23, 2026 launcher-tiles
    -- lesson), and a seven-capture pattern match per line was
    -- enough to get the callback killed before it could set the
    -- state, leaving the panel empty. Splitting on tabs with
    -- gmatch is the pattern the tiles fix proved.
    local rows = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if #f >= 7 then
        table.insert(rows, {
          id = f[1],
          display = f[2],
          group = f[3],
          reserved = f[4] == "1",
          spec = f[5],
          label = f[6],
          kind = f[7],
        })
      end
    end
    if #rows > 0 then
      noctalia.state.set(KEY.binds, rows)
    end
  end)
end

-- The action catalogue (spec 8.7.1): every bindable target —
-- the shell's own actions, the full niri action list, the full
-- Noctalia command list, and the keyboard keys — comes from
-- `tongs binds actions`, so the picker and the daemon's
-- execution table can never drift apart. Rows are
-- spec <TAB> label <TAB> category. When the command fails
-- (pre-catalogue Tongs), the state stays empty and the panel
-- falls back to its built-in static lists.
-- The catalogue is fetched in small chunks, one runAsync per
-- chunk: an async callback runs under a small CPU budget (the
-- Dec 23, 2026 lesson — a heavy per-line parse gets the
-- callback killed before it can set state), and one callback
-- parsing all ~475 rows never landed. Fifty rows per callback
-- is the same order of work as poll_binds, which is proven.
local ACTIONS_CHUNK = 50
local actions_acc = nil

local function poll_actions_chunk(first)
  noctalia.runAsync({ "sh", "-c",
    "tongs binds actions | sed -n '" .. first .. ","
      .. (first + ACTIONS_CHUNK - 1) .. "p'" }, function(result)
    if result == nil or result.stdout == nil then
      actions_acc = nil
      return
    end
    local n = 0
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if #f >= 3 then
        table.insert(actions_acc, { spec = f[1], label = f[2], category = f[3] })
        n = n + 1
      end
    end
    if n == ACTIONS_CHUNK then
      poll_actions_chunk(first + ACTIONS_CHUNK)
    else
      if #actions_acc > 0 then
        noctalia.state.set(KEY.bind_actions, actions_acc)
      end
      actions_acc = nil
    end
  end)
end

local function poll_actions()
  if actions_acc ~= nil then
    return -- a fetch is already in flight
  end
  actions_acc = {}
  poll_actions_chunk(1)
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
-- Per-game override data (spec 6.8, audit rows 5/6)
-- ----------------------------------------------------------------
-- Rows from `tongs game list`: app_id <TAB> tdp <TAB>
-- launch_preset <TAB> virtual_target. Same cheap tab-split
-- parsing as poll_binds. The focused game comes from
-- poll_state's focused_app; the panel merges the two.

local function poll_games()
  noctalia.runAsync({ "tongs", "game", "list" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local rows = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if f[1] ~= nil then
        local function undash(v)
          if v == nil or v == "-" then return "" end
          return v
        end
        table.insert(rows, {
          app_id = f[1],
          tdp = undash(f[2]),
          preset = undash(f[3]),
          target = undash(f[4]),
        })
      end
    end
    noctalia.state.set(KEY.games, rows)
  end)
end

-- ----------------------------------------------------------------
-- Library / Recents (library home Option C, Dec 28, 2026)
-- ----------------------------------------------------------------
-- Rows from `tongs library list`: kind, id, name, last_played,
-- playtime_min, artwork ("-" when none), running, meta. The
-- parsing lives in Tongs by the options paper's Q2 ruling
-- (the Dec 23 launcher-tiles CPU lesson: the service never
-- parses Steam's files itself); this is the same cheap
-- tab-split as poll_games. No field is ever empty, so the
-- split cannot shift columns.

local function poll_library()
  noctalia.runAsync({ "tongs", "library", "list" }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local rows = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if f[1] ~= nil and f[2] ~= nil then
        table.insert(rows, {
          kind = f[1],
          id = f[2],
          name = f[3] or "",
          last_played = tonumber(f[4]) or 0,
          playtime_min = tonumber(f[5]) or 0,
          artwork = (f[6] ~= nil and f[6] ~= "-") and f[6] or "",
          running = f[7] == "1",
          meta = f[8] or "",
        })
      end
    end
    noctalia.state.set(KEY.library, rows)
  end)
end

-- ----------------------------------------------------------------
-- Audio state (audit row 31, P2-13)
-- ----------------------------------------------------------------
-- What Noctalia's own plumbing exposes to plugins: the shell's
-- PipeWire service drives its control-centre mixer (output
-- device + per-stream "Application Volumes"), but plugin API
-- 28 has NO audio namespace — no sink enumeration, no stream
-- list, no setters (checked against the v5.6.0 binary's msg
-- command list on device, Dec 28, 2026: volume commands cover
-- only the default sink's level/mute and the mic). So the
-- service polls PipeWire directly through pactl (the stack is
-- PipeWire + pipewire-pulse; wpctl agrees), reduced to tab
-- rows by a python one-liner — the UPDATE_POLL_CMD pattern.
-- Rows: "default<TAB><node name>", then one
-- "sink<TAB>name<TAB>desc<TAB>vol%<TAB>mute" per sink and one
-- "stream<TAB>id<TAB>name<TAB>vol%" per sink input. Text is
-- tab/newline-sanitised in the one-liner.
local AUDIO_POLL_CMD = "python3 -c 'import re,subprocess\n"
  .. "def run(a):\n"
  .. " return subprocess.run(a,capture_output=True,text=True).stdout\n"
  .. "def clean(s):\n"
  .. " return s.replace(chr(9),\" \").strip()\n"
  .. "print(\"default\\t\"+run([\"pactl\",\"get-default-sink\"]).strip())\n"
  .. "sinks=[];cur=None\n"
  .. "for line in run([\"pactl\",\"list\",\"sinks\"]).splitlines():\n"
  .. " m=re.match(r\"Sink #(\\d+)\",line)\n"
  .. " if m:\n"
  .. "  cur={\"id\":m.group(1)};sinks.append(cur);continue\n"
  .. " if cur is None: continue\n"
  .. " s=line.strip()\n"
  .. " if s.startswith(\"Name:\"): cur[\"name\"]=s[5:].strip()\n"
  .. " elif s.startswith(\"Description:\"): cur[\"desc\"]=s[12:].strip()\n"
  .. " elif s.startswith(\"Mute:\"): cur[\"mute\"]=\"1\" if s[5:].strip()==\"yes\" else \"0\"\n"
  .. " elif s.startswith(\"Volume:\"):\n"
  .. "  mm=re.search(r\"(\\d+)%\",s);cur[\"vol\"]=mm.group(1) if mm else \"\"\n"
  .. "for sk in sinks:\n"
  .. " print(\"sink\\t%s\\t%s\\t%s\\t%s\"%(sk.get(\"name\",\"\"),clean(sk.get(\"desc\",\"\")),sk.get(\"vol\",\"\"),sk.get(\"mute\",\"0\")))\n"
  .. "streams=[];cur=None\n"
  .. "for line in run([\"pactl\",\"list\",\"sink-inputs\"]).splitlines():\n"
  .. " m=re.match(r\"Sink Input #(\\d+)\",line)\n"
  .. " if m:\n"
  .. "  cur={\"id\":m.group(1)};streams.append(cur);continue\n"
  .. " if cur is None: continue\n"
  .. " s=line.strip()\n"
  .. " if s.startswith(\"Volume:\"):\n"
  .. "  mm=re.search(r\"(\\d+)%\",s);cur[\"vol\"]=mm.group(1) if mm else \"\"\n"
  .. " elif \"application.name\" in s and \"=\" in s: cur[\"app\"]=s.split(\"=\",1)[1].strip().strip(chr(34))\n"
  .. " elif \"media.name\" in s and \"=\" in s and \"app\" not in cur: cur[\"media\"]=s.split(\"=\",1)[1].strip().strip(chr(34))\n"
  .. "for st in streams:\n"
  .. " print(\"stream\\t%s\\t%s\\t%s\"%(st[\"id\"],clean(st.get(\"app\") or st.get(\"media\") or \"Stream\"),st.get(\"vol\",\"\")))'"

local function poll_audio()
  noctalia.runAsync({ "sh", "-c", AUDIO_POLL_CMD }, function(result)
    if result == nil or result.stdout == nil then
      return
    end
    local sinks = {}
    local streams = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if f[1] == "default" and f[2] ~= nil then
        noctalia.state.set(KEY.audio_default, f[2])
      elseif f[1] == "sink" and f[2] ~= nil then
        table.insert(sinks, {
          name = f[2], desc = f[3] or f[2], vol = f[4] or "", mute = f[5] or "0",
        })
      elseif f[1] == "stream" and f[2] ~= nil then
        table.insert(streams, {
          id = f[2], name = f[3] or "Stream", vol = f[4] or "",
        })
      end
    end
    noctalia.state.set(KEY.audio_sinks, sinks)
    noctalia.state.set(KEY.audio_streams, streams)
  end)
end

-- ----------------------------------------------------------------
-- Network + Bluetooth picker state (audit gap 9 route-around)
-- ----------------------------------------------------------------
-- Noctalia's control-centre network/Bluetooth pages never
-- take pad focus (audit Addition 1b/c), so the picker lives
-- in this plugin and talks to the system stacks directly:
-- NetworkManager and BlueZ over the SYSTEM bus, via one
-- python/Gio helper (the AUDIO_POLL_CMD pattern — a script
-- reduced to tab rows). No interactive tools are shelled:
-- nmcli/bluetoothctl are not used for this surface at all.
-- The helper runs as /usr/bin/python3 from a file the
-- service writes at startup (see NET_HELPER below); SSIDs
-- and addresses travel as separate argv entries, and it
-- pins DBUS_SYSTEM_BUS_ADDRESS itself because an
-- interpreter from Homebrew resolves the system bus into
-- its own prefix.
-- Pairing: the helper calls Device1.Pair, which BlueZ routes
-- to whatever agent is registered (Noctalia registers one
-- for its control centre); when no agent answers, BlueZ's
-- error is surfaced verbatim on the panel — this surface
-- does not run its own PIN agent.
local NET_PY = [[import os, sys
# The system-bus address is set explicitly: this interpreter
# may be Homebrew's, whose GLib defaults the system bus path
# to its own prefix and fails to connect (found on device
# Dec 29, 2026). /usr/bin/python3 is what the service runs.
os.environ.setdefault("DBUS_SYSTEM_BUS_ADDRESS",
                      "unix:path=/run/dbus/system_bus_socket")
import gi
gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

NM = "org.freedesktop.NetworkManager"
NM_PATH = "/org/freedesktop/NetworkManager"
bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)

def call(name, path, iface, method, params=None, timeout=15000):
    return bus.call_sync(name, path, iface, method, params, None,
                         Gio.DBusCallFlags.NONE, timeout, None)

def getall(name, path, iface):
    v = call(name, path, "org.freedesktop.DBus.Properties", "GetAll",
             GLib.Variant("(s)", (iface,)))
    return v.unpack()[0]

def clean(s):
    return str(s).replace("\t", " ").replace("\n", " ").strip()

def errmsg(e):
    # GLib.Error strings arrive as "g-io-error-quark:
    # GDBus.Error:org.bluez.Error.Failed: br-connection-page-
    # timeout (36)"; keep the part a human can act on.
    msg = str(e)
    if "GDBus.Error:" in msg:
        msg = msg.split("GDBus.Error:", 1)[1].strip()
    return clean(msg)

def wifi_devices():
    out = []
    devs = call(NM, NM_PATH, NM, "GetDevices").unpack()[0]
    for dp in devs:
        try:
            dprops = getall(NM, dp, "org.freedesktop.NetworkManager.Device")
        except Exception:
            continue
        if dprops.get("DeviceType") == 2:
            out.append(dp)
    return out

def saved_wifi():
    # ssid -> connection path
    out = {}
    try:
        conns = call(NM, NM_PATH + "/Settings",
                     "org.freedesktop.NetworkManager.Settings",
                     "ListConnections").unpack()[0]
    except Exception:
        return out
    for cp in conns:
        try:
            st = call(NM, cp, "org.freedesktop.NetworkManager.Settings.Connection",
                      "GetSettings").unpack()[0]
        except Exception:
            continue
        w = st.get("802-11-wireless")
        if w and "ssid" in w:
            out[bytes(w["ssid"]).decode("utf-8", "replace")] = cp
    return out

def scan_aps():
    # ssid -> [signal, security, active, ap_path, dev_path]
    best = {}
    for dp in wifi_devices():
        wprops = getall(NM, dp, "org.freedesktop.NetworkManager.Device.Wireless")
        active_ap = wprops.get("ActiveAccessPoint")
        for app in wprops.get("AccessPoints", []):
            ap = getall(NM, app, "org.freedesktop.NetworkManager.AccessPoint")
            ssid = bytes(ap.get("Ssid", b"")).decode("utf-8", "replace")
            if not ssid:
                continue
            sig = int(ap.get("Strength", 0))
            flags = int(ap.get("Flags", 0))
            wpa = int(ap.get("WpaFlags", 0))
            rsn = int(ap.get("RsnFlags", 0))
            sec = "WPA" if (wpa or rsn) else ("WEP" if (flags & 1) else "Open")
            act = 1 if app == active_ap else 0
            cur = best.get(ssid)
            if cur is None:
                best[ssid] = [sig, sec, act, app, dp]
            else:
                if sig > cur[0]:
                    cur[0] = sig
                    cur[1] = sec
                    cur[3] = app
                    cur[4] = dp
                if act:
                    cur[2] = 1
    return best

def bluez_objects():
    om = Gio.DBusObjectManagerClient.new_for_bus_sync(
        Gio.BusType.SYSTEM, Gio.DBusObjectManagerClientFlags.NONE,
        "org.bluez", "/", None, None, None)
    return om.get_objects()

def poll():
    try:
        nmprops = getall(NM, NM_PATH, NM)
        print("wifion\t" + ("1" if nmprops.get("WirelessEnabled") else "0"))
        known = saved_wifi()
        best = scan_aps()
        rows = sorted(best.items(), key=lambda kv: (-kv[1][2], -kv[1][0]))
        for ssid, (sig, sec, act, _ap, _dp) in rows:
            print("net\t%s\t%d\t%s\t%d\t%d" % (
                clean(ssid), sig, sec, act, 1 if ssid in known else 0))
    except Exception as e:
        print("err\tWi-Fi: " + errmsg(e))
    try:
        devs = []
        for obj in bluez_objects():
            ad = obj.get_interface("org.bluez.Adapter1")
            if ad is not None:
                v = ad.get_cached_property("Powered")
                print("bton\t" + ("1" if (v is not None and v.unpack()) else "0"))
            dv = obj.get_interface("org.bluez.Device1")
            if dv is not None:
                def gp(n, d=None):
                    v = dv.get_cached_property(n)
                    return v.unpack() if v is not None else d
                devs.append((gp("Address", ""), gp("Name") or gp("Alias")
                             or gp("Address", ""), 1 if gp("Connected") else 0,
                             1 if gp("Paired") else 0))
        devs.sort(key=lambda d: (-d[2], -d[3], str(d[1]).lower()))
        for addr, name, conn, pair in devs:
            print("dev\t%s\t%s\t%d\t%d" % (addr, clean(name), conn, pair))
    except Exception as e:
        print("err\tBluetooth: " + errmsg(e))

def wifi_connect(ssid):
    known = saved_wifi()
    best = scan_aps()
    ent = best.get(ssid)
    if ent is None:
        print("err\t%s is not in range" % clean(ssid))
        return
    _sig, sec, _act, app, dp = ent
    if ssid in known:
        call(NM, NM_PATH, NM, "ActivateConnection",
             GLib.Variant("(ooo)", (known[ssid], dp, app)), timeout=30000)
        print("ok\tConnecting to %s" % clean(ssid))
    elif sec == "Open":
        settings = {
            "connection": {
                "id": GLib.Variant("s", ssid),
                "type": GLib.Variant("s", "802-11-wireless"),
                "autoconnect": GLib.Variant("b", True),
            },
            "802-11-wireless": {
                "ssid": GLib.Variant("ay", ssid.encode()),
                "mode": GLib.Variant("s", "infrastructure"),
            },
            "ipv4": {"method": GLib.Variant("s", "auto")},
            "ipv6": {"method": GLib.Variant("s", "auto")},
        }
        call(NM, NM_PATH, NM, "AddAndActivateConnection",
             GLib.Variant("(a{sa{sv}}oo)", (settings, dp, app)), timeout=30000)
        print("ok\tConnecting to %s" % clean(ssid))
    else:
        print("err\tNo saved connection for %s. A secured network needs its "
              "password saved first (desktop or Noctalia control centre); "
              "this picker connects saved networks." % clean(ssid))

def wifi_disconnect():
    nmprops = getall(NM, NM_PATH, NM)
    done = False
    for acp in nmprops.get("ActiveConnections", []):
        aprops = getall(NM, acp, "org.freedesktop.NetworkManager.Connection.Active")
        if aprops.get("Type") == "802-11-wireless":
            call(NM, NM_PATH, NM, "DeactivateConnection",
                 GLib.Variant("(o)", (acp,)))
            done = True
    print("ok\tWi-Fi disconnected" if done else "err\tWi-Fi is not connected")

def bt_action(mode, addr):
    target = None
    for obj in bluez_objects():
        dv = obj.get_interface("org.bluez.Device1")
        if dv is None:
            continue
        v = dv.get_cached_property("Address")
        if v is not None and v.unpack().lower() == addr.lower():
            target = obj.get_object_path()
            break
    if target is None:
        print("err\tDevice %s not found" % clean(addr))
        return
    method = {"bt-connect": "Connect", "bt-disconnect": "Disconnect",
              "bt-pair": "Pair"}[mode]
    timeout = 60000 if method in ("Connect", "Pair") else 15000
    try:
        call("org.bluez", target, "org.bluez.Device1", method, None,
             timeout=timeout)
        print("ok\t%s %s" % (method, clean(addr)))
    except Exception as e:
        print("err\t%s failed: %s" % (method, errmsg(e)))

mode = sys.argv[1] if len(sys.argv) > 1 else "poll"
arg = sys.argv[2] if len(sys.argv) > 2 else ""
try:
    if mode == "poll":
        poll()
    elif mode == "wifi-connect":
        wifi_connect(arg)
    elif mode == "wifi-disconnect":
        wifi_disconnect()
    elif mode in ("bt-connect", "bt-disconnect", "bt-pair"):
        bt_action(mode, arg)
    else:
        print("err\tunknown mode " + clean(mode))
except Exception as e:
    print("err\t" + errmsg(e))]]

-- The helper is written to disk at service start and run by
-- path. Passing the whole script as one -c argv to runAsync
-- silently produced no output on device (0.3.18/0.3.19: the
-- panel showed every radio off and no devices, while the
-- same script run from a file printed full rows); every
-- other poll in this service runs a short command, and the
-- small-argv form is the one that works here. The write is
-- a quoted heredoc, so the script body needs no escaping.
local NET_HELPER_CMD = "/usr/bin/python3"
  .. " \"$HOME/.local/state/niello-handheld/net_helper.py\""
local net_helper_written = false
local function write_net_helper(done)
  local cmd = "mkdir -p \"$HOME/.local/state/niello-handheld\""
    .. " && cat > \"$HOME/.local/state/niello-handheld/net_helper.py\""
    .. " <<'NETPY_EOF'\n" .. NET_PY .. "\nNETPY_EOF"
  noctalia.runAsync({ "sh", "-c", cmd }, function(result)
    net_helper_written = result ~= nil
      and (result.code == nil or result.code == 0)
    if done then done() end
  end)
end
-- Single-quote a value for an sh -c command string (the
-- service's other polls all run through sh -c). Used for
-- the SSID argument; MAC addresses are pattern-pinned by
-- the caller before they get here.
local function shell_quote(s)
  return "'" .. (s:gsub("'", "'\\''")) .. "'"
end

local function poll_networks()
  if not net_helper_written then
    write_net_helper(function() poll_networks() end)
    return
  end
  noctalia.runAsync({ "sh", "-c", NET_HELPER_CMD .. " poll" }, function(result)
    if result == nil or result.stdout == nil or result.stdout == "" then
      set_error("network poll returned nothing (helper failed)")
      return
    end
    local networks = {}
    local devices = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local f = {}
      for field in line:gmatch("[^\t]+") do
        table.insert(f, field)
      end
      if f[1] == "wifion" and f[2] ~= nil then
        noctalia.state.set(KEY.wifi_radio, f[2])
      elseif f[1] == "net" and f[2] ~= nil then
        table.insert(networks, {
          ssid = f[2],
          signal = f[3] or "0",
          security = f[4] or "",
          active = f[5] == "1",
          known = f[6] == "1",
        })
      elseif f[1] == "bton" and f[2] ~= nil then
        noctalia.state.set(KEY.bt_on, f[2] == "1" and "true" or "false")
      elseif f[1] == "dev" and f[2] ~= nil then
        table.insert(devices, {
          addr = f[2],
          name = f[3] or f[2],
          connected = f[4] == "1",
          paired = f[5] == "1",
        })
      elseif f[1] == "err" and f[2] ~= nil then
        noctalia.state.set(KEY.net_msg, f[2])
      end
    end
    noctalia.state.set(KEY.wifi_networks, networks)
    noctalia.state.set(KEY.bt_devices, devices)
  end)
end

-- Runs one picker action through the same helper. The
-- result line ("ok ..."/"err ...") becomes the panel's
-- net_msg; failures also land on the shared error line.
-- Ends the serial request (busy/run_next) like game_set.
-- Forward-declared here; the definition sits after
-- run_next (it closes over the queue's busy flag).
local net_action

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
  local kind = req.kind
  local function done(result)
    busy = false
    local failed = result ~= nil and result.code ~= nil and result.code ~= 0
    if failed then
      set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
    elseif kind == "tdp" and type(req.profile) == "string" then
      -- Arm the OSD; poll_state fires it with the applied
      -- wattage once the daemon reports the new profile.
      osd_pending_profile = req.profile
      osd_pending_polls = 0
    elseif kind == "wifi" and type(req.on) == "boolean" then
      -- The service drives nmcli directly, so Noctalia's own
      -- Wi-Fi OSD never fires; show the custom popup instead.
      show_osd(req.on and "wifi" or "wifi-off", req.on and "Wi-Fi on" or "Wi-Fi off")
    elseif kind == "refresh" and type(req.hz) == "number" then
      -- The popup uses the requested rate; the success signal is
      -- the command's exit code, and tongs set-refresh verifies
      -- against niri's readback before exiting 0, so an OSD here
      -- means the mode actually changed.
      show_osd("refresh", "Refresh rate: " .. tostring(req.hz) .. " Hz")
    end
    poll_state()
    poll_binds()
    poll_display()
    poll_audio()
    run_next()
  end
  if kind == "tdp" and type(req.profile) == "string" then
    noctalia.runAsync({ "tongs", "hw", "set-tdp", req.profile }, done)
  elseif kind == "charge_limit" and type(req.pct) == "number" then
    -- Tongs records the preference in tongs.toml and applies
    -- it to the ASUS sysfs threshold with read-back. Until an
    -- image carrying niello-hw-perms.service lands the apply
    -- fails with a permission error, which surfaces on the
    -- panel's status line; the recorded preference applies
    -- automatically once the permissions exist.
    noctalia.runAsync({ "tongs", "hw", "set-charge-limit", tostring(req.pct) }, done)
  elseif kind == "perf_overlay" and type(req.level) == "string" then
    -- Tongs records [perf] overlay and rewrites the MangoHud
    -- configs (host + Flatpak sandboxes) the level reaches.
    noctalia.runAsync({ "tongs", "perf", "set", "--overlay", req.level }, done)
  elseif kind == "perf_fps" and type(req.fps) == "number" then
    noctalia.runAsync({ "tongs", "perf", "set", "--fps-limit", tostring(req.fps) }, done)
  elseif kind == "game_set" and type(req.app_id) == "string"
      and type(req.field) == "string" and type(req.value) == "string" then
    -- All per-game writes go through the Tongs CLI, which
    -- persists into the 6.8 override table in tongs.toml;
    -- the panel never edits the file itself. The daemon
    -- picks the change up on the next focus change.
    local flag = "--tdp"
    if req.field == "preset" then
      flag = "--preset"
    elseif req.field == "target" then
      flag = "--virtual-target"
    end
    noctalia.runAsync({ "tongs", "game", "set", req.app_id, flag, req.value },
      function(result)
        busy = false
        if result ~= nil and result.code ~= nil and result.code ~= 0 then
          set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
        else
          set_error("")
          noctalia.state.set(KEY.game_msg, trim(result and result.stdout or ""))
        end
        poll_games()
        poll_state()
        run_next()
      end)
  elseif kind == "open_pergame" then
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:pergame" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:quick" }, function() end)
  elseif kind == "open_recents" then
    -- The Recents panel (library home Option C): same
    -- open-and-close-quick shape as open_pergame. Tongs'
    -- Guide hold opens the panel directly, without the
    -- service; this path is the quick panel's Games button.
    poll_library()
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:recents" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:quick" }, function() end)
  elseif kind == "library_refresh" then
    poll_library()
    busy = false
    run_next()
  elseif kind == "library_launch" and type(req.id) == "string"
      and req.id:match("^[%w:]+$") ~= nil then
    -- The id comes from the service's own poll rows
    -- ("steam:<appid>" / "shortcut:<appid>"); the pattern
    -- keeps it a single argv token for the CLI. Tongs does
    -- the spawn (detached); the daemon's focus machinery
    -- applies the per-game profile when the game window
    -- appears, as for any launch.
    noctalia.runAsync({ "tongs", "library", "launch", req.id }, function(result)
      busy = false
      if result ~= nil and result.code ~= nil and result.code ~= 0 then
        set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
      else
        set_error("")
        noctalia.state.set(KEY.library_msg, "Launched " .. req.id)
      end
      run_next()
    end)
    noctalia.runAsync({ "noctalia", "msg", "panel-close",
      "akinus/niello-handheld:recents" }, function() end)
  elseif kind == "refresh" and type(req.hz) == "number" then
    noctalia.runAsync({ "tongs", "set-refresh", tostring(req.hz) }, done)
  elseif kind == "vrr" and type(req.on) == "boolean" then
    -- Tongs owns the niri IPC (same split as refresh): it sets
    -- VRR on the internal panel and verifies by read-back
    -- before exiting 0, so a clean return means niri's outputs
    -- really report the requested vrr_enabled.
    noctalia.runAsync({ "tongs", "set-vrr", req.on and "on" or "off" }, done)
  elseif kind == "audio_default" and type(req.name) == "string"
      and req.name:match("^[%w%.%-%_]+$") ~= nil then
    -- Output picker: set the default sink, then move every
    -- live stream onto it so running apps follow the pick
    -- (WirePlumber only reroutes NEW streams on a default
    -- change). The name is a PipeWire node name from the
    -- service's own poll; the pattern check keeps it a single
    -- shell-safe token for the move loop.
    noctalia.runAsync({ "sh", "-c",
      "pactl set-default-sink '" .. req.name .. "' && "
        .. "for i in $(pactl list short sink-inputs | cut -f1); do "
        .. "pactl move-sink-input \"$i\" '" .. req.name .. "' 2>/dev/null || true; done" }, done)
  elseif kind == "audio_sink_vol" and type(req.name) == "string"
      and req.name:match("^[%w%.%-%_]+$") ~= nil
      and type(req.delta) == "number" then
    noctalia.runAsync({ "pactl", "set-sink-volume", req.name,
      (req.delta >= 0 and "+" or "-") .. tostring(math.abs(req.delta)) .. "%" }, done)
  elseif kind == "audio_stream_vol" and type(req.id) == "string"
      and req.id:match("^%d+$") ~= nil and type(req.delta) == "number" then
    noctalia.runAsync({ "pactl", "set-sink-input-volume", req.id,
      (req.delta >= 0 and "+" or "-") .. tostring(math.abs(req.delta)) .. "%" }, done)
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
  elseif kind == "open_netpicker" then
    -- The network/Bluetooth picker (audit gap 9): open it
    -- and close quick settings behind it, same shape as
    -- open_keybinds. A fresh poll rides along so the list
    -- is current when the panel renders.
    poll_networks()
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:network" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:quick" }, function() end)
  elseif kind == "net_refresh" then
    poll_networks()
    busy = false
    run_next()
  elseif kind == "wifi_connect" and type(req.ssid) == "string"
      and req.ssid ~= "" and #req.ssid <= 64
      and req.ssid:find("[\t\n]") == nil then
    -- The SSID comes from the service's own poll rows; the
    -- checks keep it a single clean argv entry for the
    -- helper (which passes it to NetworkManager as data).
    net_action("wifi-connect", req.ssid)
  elseif kind == "wifi_disconnect" then
    net_action("wifi-disconnect", nil)
  elseif (kind == "bt_connect" or kind == "bt_disconnect" or kind == "bt_pair")
      and type(req.addr) == "string"
      and req.addr:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil then
    -- The address comes from the service's own poll rows;
    -- the pattern pins it to MAC shape before it becomes
    -- an argv entry.
    net_action(kind:gsub("_", "-"), req.addr)
  elseif kind == "panel_open" and type(req.panel) == "string"
      and req.panel:match("^[%w%-]+$") ~= nil
      and type(req.open) == "boolean" then
    -- Panel focus state for Tongs (audit gap 11): a panel
    -- holding the shell's focus swaps the pad to the panel
    -- profile, where RT is Enter (activate the highlighted
    -- item) instead of a mouse click at the pointer's
    -- resting place. The close only clears the state when
    -- it names the panel Tongs currently holds, so an
    -- open/close race between two panels cannot strand the
    -- state on the wrong one. Startup asserts the cleared
    -- state once (below), so a service restart cannot leave
    -- a stale panel held either.
    -- The panel's own open-time refresh request is issued
    -- just before panel_open, and the single-slot request
    -- state keeps only the last write, so the refresh runs
    -- here instead of relying on that lost request.
    if req.open then
      if req.panel == "keybinds" then poll_binds()
      elseif req.panel == "recents" then poll_library()
      elseif req.panel == "network" then poll_networks()
      end
    end
    noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
      "/org/niello/Tongs", "org.niello.Tongs", "SetPanelOpen", "sb",
      req.panel, req.open and "true" or "false" }, done)
  elseif kind == "binds_refresh" then
    poll_binds()
    poll_actions()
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
  elseif kind == "update_check" then
    -- PRIVILEGE (verified Dec 28, 2026): `bootc upgrade` needs
    -- root; sudo and polkit both route through pam_duo, and the
    -- image ships no polkit rule for bootc (bootc has no polkit
    -- action at all). There is no legitimate unattended path
    -- today, so this action does the honest console thing: it
    -- opens a terminal with the exact command running, and the
    -- ONE remaining step is Gabriel approving the Duo push that
    -- sudo raises. (Background staging already happens
    -- unattended via the image's bootc-fetch-apply-updates
    -- timer, ~every 8 h.) The image-side fix — a narrow polkit
    -- rule / privileged helper for bootc — is committed in the
    -- niello repo as image-pending.
    noctalia.state.set(KEY.os_msg,
      "Terminal opened: approve the Duo push to run bootc upgrade")
    noctalia.runAsync({ "alacritty", "-e", "sh", "-c",
      "sudo bootc upgrade; echo; echo 'Press Enter to close'; read _" }, done)
  elseif kind == "update_reboot" then
    -- PRIVILEGE: org.freedesktop.login1.reboot has
    -- allow_active=yes in the shipped logind polkit policy and
    -- logind CanReboot returned "yes" on device, so the active
    -- local session may reboot WITHOUT auth (no Duo). This is
    -- the unattended path for applying a staged update.
    noctalia.state.set(KEY.os_msg, "Rebooting to apply staged update")
    noctalia.runAsync({ "systemctl", "reboot" }, done)
  elseif kind == "rollback" then
    -- Same privilege shape as update_check: `bootc rollback`
    -- needs root -> sudo -> one Duo approval in the terminal
    -- this opens. The panel confirms before issuing this.
    noctalia.state.set(KEY.os_msg,
      "Terminal opened: approve the Duo push to stage the rollback (applies on next reboot)")
    noctalia.runAsync({ "alacritty", "-e", "sh", "-c",
      "sudo bootc rollback; echo; echo 'Press Enter to close'; read _" }, done)
  elseif kind == "scale_set" and type(req.scale) == "string" then
    -- niri output scale verb on the internal panel, resolved
    -- inside the command; done() re-polls the live scale as
    -- the read-back. Live-only (see poll_display header).
    noctalia.runAsync({ "sh", "-c", SCALE_APPLY_CMD .. " " .. req.scale }, done)
  elseif kind == "night_set" and type(req.on) == "boolean" then
    noctalia.runAsync({ "noctalia", "msg", "config-set", "nightlight.force",
      req.on and "true" or "false" }, function(result)
      busy = false
      if result ~= nil and result.code ~= nil and result.code ~= 0 then
        set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
      end
      poll_night()
      run_next()
    end)
  elseif kind == "night_temp" and type(req.temp) == "number" then
    noctalia.runAsync({ "noctalia", "msg", "config-set", "nightlight.temperature_night",
      tostring(req.temp) }, function(result)
      busy = false
      if result ~= nil and result.code ~= nil and result.code ~= 0 then
        set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
      end
      poll_night()
      run_next()
    end)
  elseif kind == "firstrun_done" then
    -- Finish or skip: write the flag, close the guide. The
    -- flag is the only record; deleting the file re-arms the
    -- first-run auto-open on the next service start.
    noctalia.runAsync({ "sh", "-c",
      "mkdir -p \"$HOME/.local/state/niello-handheld\" && touch \"$HOME/"
        .. FIRSTRUN_FILE .. "\"" }, function(result)
      busy = false
      if result ~= nil and result.code ~= nil and result.code ~= 0 then
        set_error(trim((result.stderr or "") .. " " .. (result.stdout or "")))
      end
      noctalia.runAsync({ "noctalia", "msg", "panel-close",
        "akinus/niello-handheld:firstrun" }, function() end)
      poll_firstrun()
      run_next()
    end)
  elseif kind == "open_firstrun" then
    noctalia.runAsync({ "noctalia", "msg", "panel-open",
      "akinus/niello-handheld:firstrun" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle",
      "akinus/niello-handheld:quick" }, function() end)
  elseif kind == "open_network" then
    -- Deep-link into Noctalia's existing control-center
    -- network tab (verified on device Dec 28, 2026:
    -- panel-open control-center network lands on the network
    -- surface); the guide closes behind it.
    noctalia.runAsync({ "noctalia", "msg", "panel-open",
      "control-center", "network" }, done)
    noctalia.runAsync({ "noctalia", "msg", "panel-close",
      "akinus/niello-handheld:firstrun" }, function() end)
  elseif kind == "open_steam" then
    -- Launch the Steam Flatpak detached (systemd-run returns
    -- at once; the client keeps running in its own scope).
    noctalia.runAsync({ "systemd-run", "--user", "--quiet",
      "flatpak", "run", "com.valvesoftware.Steam" }, done)
  elseif kind == "reset_input" then
    -- Spec 7.4 config-corruption escape: remove user overrides and
    -- restart Tongs; shipped profiles in the image take over.
    noctalia.runAsync({ "sh", "-c",
      "rm -f \"$HOME/.config/niello/tongs.toml\" \"$HOME/.config/inputplumber/profiles/niello-shell.yaml\" \"$HOME/.config/inputplumber/profiles/niello-game.yaml\" \"$HOME/.config/inputplumber/profiles/niello-game-dualsense.yaml\" \"$HOME/.config/inputplumber/profiles/niello-panel.yaml\"; systemctl --user restart tongs.service" }, done)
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

-- The picker action runner, defined here so it can close
-- over the serial queue (see the forward declaration in the
-- network section above).
net_action = function(mode, arg)
  if not net_helper_written then
    write_net_helper(function() net_action(mode, arg) end)
    return
  end
  local cmd = NET_HELPER_CMD .. " " .. mode
  if arg ~= nil then
    cmd = cmd .. " " .. shell_quote(arg)
  end
  noctalia.runAsync({ "sh", "-c", cmd }, function(result)
    busy = false
    local out = trim(result and result.stdout or "")
    local msg = out:match("^ok\t(.*)$") or out:match("^err\t(.*)$")
    if msg ~= nil then
      noctalia.state.set(KEY.net_msg, msg)
    end
    if result ~= nil and result.code ~= nil and result.code ~= 0 then
      set_error(trim((result.stderr or "") .. " " .. out))
    elseif out:sub(1, 3) == "err" then
      set_error(msg or out)
    else
      set_error("")
    end
    poll_networks()
    run_next()
  end)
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
poll_binds()
poll_actions()
poll_update()
poll_storage()
poll_games()
poll_library()
poll_audio()
poll_display()
poll_night()
poll_wifi()
poll_firstrun()
write_net_helper(function() poll_networks() end)
-- Panel focus state starts cleared on every service start
-- (audit gap 11): if the service restarted while a panel
-- was open, Tongs must not keep holding the panel profile.
noctalia.runAsync({ "busctl", "--user", "call", "org.niello.Tongs",
  "/org/niello/Tongs", "org.niello.Tongs", "SetPanelOpen", "sb",
  "", "false" }, function() end)
set_status("Niello Handheld engine running")

-- Poll on a slow timer via a self-rescheduling async sleep.
-- Update state changes rarely and rpm-ostree status is not
-- free, so it polls every 12th tick (~60 s), not every 5 s.
local loop_ticks = 0
local function loop()
  noctalia.runAsync({ "sleep", "5" }, function()
    poll_state()
    poll_audio()
    loop_ticks = loop_ticks + 1
    firstrun_autoshow_tick(loop_ticks)
    if loop_ticks % 12 == 0 then
      poll_update()
      poll_storage()
      poll_games()
      poll_library()
      poll_display()
      poll_night()
      poll_wifi()
      poll_firstrun()
    end
    if noctalia.state.get(KEY.binds) == nil then
      poll_binds()
    end
    loop()
  end)
end
loop()
