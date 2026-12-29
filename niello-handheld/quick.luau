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

-- Refresh rates the panel offers, from `tongs state`
-- (refresh_rates): the rates the internal display advertises at
-- its current resolution, so the panel can only offer modes that
-- exist. The panel previously hardcoded 120/90/60/40, but this
-- display has no 90 or 40 Hz mode at 1080p (only 120 and 60).
-- When tongs is too old to report rates, fall back to this
-- panel's verified modes.
local function refresh_rates()
  local rates = {}
  for hz in common.state_str(KEY.refresh_rates):gmatch("[^,]+") do
    table.insert(rates, hz)
  end
  if #rates == 0 then
    rates = { "120", "60" }
  end
  return rates
end

-- Audio tables from the service's pactl poll (audit row 31).
local function audio_sinks()
  local v = noctalia.state.get(KEY.audio_sinks)
  if type(v) == "table" then return v end
  return {}
end

local function audio_streams()
  local v = noctalia.state.get(KEY.audio_streams)
  if type(v) == "table" then return v end
  return {}
end

-- The panel's button grid, in render order (click specs). The
-- refresh row is built from the same rate list the row renders,
-- so the cursor grid always matches the visible buttons.
local function quick_grid()
  local refresh_row_specs = {}
  for _, hz in ipairs(refresh_rates()) do
    table.insert(refresh_row_specs, "onRefresh:" .. hz)
  end
  local grid = {
    { "onTdp:silent", "onTdp:performance", "onTdp:turbo", "onTdp:turbo-ac" },
    { "onCharge:80", "onCharge:100" },
    refresh_row_specs,
    { "onVrr:off", "onVrr:on" },
    { "onOverlay:off", "onOverlay:fps", "onOverlay:full" },
    { "onFps:0", "onFps:30", "onFps:40", "onFps:60", "onFps:120" },
    { "onScale:1.25", "onScale:1.5", "onScale:1.75" },
    { "onNight:off", "onNight:on" },
    { "onNightTemp:3000", "onNightTemp:4000", "onNightTemp:5000" },
  }
  -- Audio rows are dynamic: one button per live sink, the
  -- default sink's volume steppers, then one stepper pair per
  -- running stream (same order audio_row renders them).
  local sink_specs = {}
  for _, s in ipairs(audio_sinks()) do
    table.insert(sink_specs, "onSink:" .. s.name)
  end
  if #sink_specs > 0 then
    table.insert(grid, sink_specs)
    table.insert(grid, { "onVolDown", "onVolUp" })
    for _, st in ipairs(audio_streams()) do
      table.insert(grid, {
        "onStreamVol:" .. st.id .. ":-5",
        "onStreamVol:" .. st.id .. ":5",
      })
    end
  end
  table.insert(grid, { "onWifi:on", "onWifi:off", "onOsk", "onLock" })
  table.insert(grid, { "onResetInput", "onKeybinds", "onPergame", "onRecents", "onFirstRun" })
  table.insert(grid, { "onUpdateCheck", "onUpdateReboot" })
  table.insert(grid, { "onRollback" })
  return grid
end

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
  -- tdp_profile comes from the wattage PowerStation reports
  -- (derived in tongs state): "unavailable" means the daemon
  -- could not be read, and the row says so instead of marking a
  -- profile the hardware is not necessarily at.
  local label = "TDP"
  if cur == "unavailable" then
    label = "TDP (unavailable)"
  elseif watts ~= "" and watts ~= "-1" then
    label = "TDP (" .. watts .. "W)"
  end
  local src = common.state_str(KEY.tdp_source)
  if src ~= "" and src ~= "global" then
    label = label .. " — " .. src
  end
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
    ui.label({ text = label, color = "primary" }),
    ui.row({ gap = 8 }, {
      btn("silent", "Silent"),
      btn("performance", "Performance"),
      btn("turbo", "Turbo"),
      btn("turbo-ac", "Turbo AC"),
    }),
  })
end

-- Charge limit (spec 9.4): the spec default is 80 percent;
-- 100 is the travel setting. The current value comes from the
-- sysfs threshold via `tongs state` (charge_limit_pct), so the
-- marker only ever shows what the hardware actually holds.
-- Until an image carrying niello-hw-perms.service lands, a tap
-- records the preference in tongs.toml but the apply fails;
-- the service puts Tongs' error on the status line below.
local function charge_row()
  local cur = common.state_str(KEY.charge_limit)
  local fans = common.state_str(KEY.fan_rpm)
  local label = "Charge limit"
  if cur == "" or cur == "-1" then
    label = "Charge limit (unavailable)"
  else
    label = "Charge limit (" .. cur .. "%)"
  end
  if fans ~= "" and fans ~= "-1,-1" then
    label = label .. " · Fans " .. fans .. " RPM"
  end
  local function btn(pct)
    return ui.button({
      text = pct .. "%" .. (cur == pct and " *" or ""),
      variant = nav.is_current("onCharge:" .. pct) and "primary"
        or (cur == pct and "default" or "outline"),
      onClick = function() onCharge(pct) end,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = label, color = "primary" }),
    ui.row({ gap = 8 }, {
      btn("80"),
      btn("100"),
    }),
  })
end

-- Performance overlay + FPS limit (audit rows 9/10, P2-8).
-- Reach, stated on the labels: the overlay and the FPS limit
-- apply to MangoHud titles (Flatpak games run with the
-- MangoHud layer — Steam/Heroic/Lutris); the FPS limit ALSO
-- caps titles launched through `tongs launch` with a
-- gamescope preset (gamescope's own limiter). A title with
-- neither MangoHud nor the wrapper is reached by neither.
local function perf_row()
  local overlay = common.state_str(KEY.overlay)
  local fps = common.state_str(KEY.fps_limit)
  local function obtn(level, label)
    return ui.button({
      text = label .. (overlay == level and " *" or ""),
      variant = nav.is_current("onOverlay:" .. level) and "primary"
        or (overlay == level and "default" or "outline"),
      onClick = function() onOverlay(level) end,
    })
  end
  local function fbtn(v, label)
    return ui.button({
      text = label .. (fps == v and " *" or ""),
      variant = nav.is_current("onFps:" .. v) and "primary"
        or (fps == v and "default" or "outline"),
      onClick = function() onFps(v) end,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({ text = "Overlay (MangoHud titles)", color = "primary" }),
    ui.row({ gap = 8 }, {
      obtn("off", "Off"),
      obtn("fps", "FPS"),
      obtn("full", "Full"),
    }),
    ui.label({
      text = "FPS limit (MangoHud + gamescope-wrapper titles)",
      color = "primary",
    }),
    ui.row({ gap = 8 }, {
      fbtn("0", "Off"),
      fbtn("30", "30"),
      fbtn("40", "40"),
      fbtn("60", "60"),
      fbtn("120", "120"),
    }),
  })
end

-- Display scale picker (spec 11.1, audit row 28). The live
-- scale is read back from niri's outputs by the service; the
-- marker only ever shows the scale niri actually reports.
-- Applying is live-only: the image config pins 1.5, so a
-- reboot returns to 1.5 (the displays panel persists a scale
-- to the niri config for a permanent change).
local function display_row()
  local cur = common.state_str(KEY.display_scale)
  local function btn(v)
    return ui.button({
      text = v .. (cur == v and " *" or ""),
      variant = nav.is_current("onScale:" .. v) and "primary"
        or (cur == v and "default" or "outline"),
      onClick = function() onScale(v) end,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({
      text = "Display scale" .. (cur ~= "" and (" (" .. cur .. ")") or ""),
      color = "primary",
    }),
    ui.row({ gap = 8 }, {
      btn("1.25"),
      btn("1.5"),
      btn("1.75"),
    }),
    ui.label({
      text = "Games may need a relaunch after a scale change.",
      color = "on_surface_variant", wrap = true, maxWidth = 460,
    }),
  })
end

-- Night mode (audit row 29): Noctalia's native gamma engine.
-- On = forced night temperature (nightlight.force), applied
-- at output gamma by Noctalia itself; strength is the night
-- temperature. State is read back from
-- `noctalia msg config-get nightlight` by the service.
local function night_row()
  local force = common.state_str(KEY.night_force)
  local temp = common.state_str(KEY.night_temp)
  local on = force == "true"
  local function btn(label, spec, is_cur, handler)
    return ui.button({
      text = label .. (is_cur and " *" or ""),
      variant = nav.is_current(spec) and "primary"
        or (is_cur and "default" or "outline"),
      onClick = handler,
    })
  end
  return ui.column({ gap = 6, padding = 8 }, {
    ui.label({
      text = "Night mode" .. (on and temp ~= "" and (" (" .. temp .. "K)") or ""),
      color = "primary",
    }),
    ui.row({ gap = 8 }, {
      btn("Off", "onNight:off", not on, function() onNight("off") end),
      btn("On", "onNight:on", on, function() onNight("on") end),
      btn("3000K", "onNightTemp:3000", temp == "3000", function() onNightTemp("3000") end),
      btn("4000K", "onNightTemp:4000", temp == "4000", function() onNightTemp("4000") end),
      btn("5000K", "onNightTemp:5000", temp == "5000", function() onNightTemp("5000") end),
    }),
  })
end

local function refresh_row()
  local cur = common.state_str(KEY.refresh_current)
  local function btn(hz)
    return ui.button({
      text = hz .. (cur == hz and " *" or ""),
      variant = nav.is_current("onRefresh:" .. hz) and "primary"
        or (cur == hz and "default" or "outline"),
      onClick = function() onRefresh(hz) end,
    })
  end
  local btns = {}
  for _, hz in ipairs(refresh_rates()) do
    table.insert(btns, btn(hz))
  end
  -- VRR (spec 9.3, audit row 27): an independent toggle under
  -- the fixed rates. State is niri's own read-back via
  -- `tongs state` (vrr_supported / vrr_enabled from the Outputs
  -- reply), so the marker only shows what the panel is really
  -- doing. Note the fixed-rate row above and VRR interact:
  -- with VRR on, the panel varies refresh within the current
  -- mode's range instead of holding the fixed rate.
  local vrr_on = common.state_str(KEY.vrr_enabled) == "true"
  local vrr_ok = common.state_str(KEY.vrr_supported)
  local function vbtn(label, which, is_cur)
    return ui.button({
      text = label .. (is_cur and " *" or ""),
      variant = nav.is_current("onVrr:" .. which) and "primary"
        or (is_cur and "default" or "outline"),
      onClick = function() onVrr(which) end,
    })
  end
  local lines = {
    ui.label({ text = "Refresh rate", color = "primary" }),
    ui.row({ gap = 8 }, btns),
    ui.label({
      text = "VRR (FreeSync)" .. (vrr_ok == "false" and " — not supported on this panel" or ""),
      color = "primary",
    }),
  }
  if vrr_ok ~= "false" then
    table.insert(lines, ui.row({ gap = 8 }, {
      vbtn("Off", "off", not vrr_on),
      vbtn("On", "on", vrr_on),
    }))
  end
  return ui.column({ gap = 6, padding = 8 }, lines)
end

-- Audio (audit row 31): output picker + per-app volume, on
-- PipeWire via the service's pactl poll/actions. Noctalia's
-- own control centre has the same data, but plugin API 28
-- exposes none of it to plugins, so the service polls pactl
-- itself (see service.luau). The picker lists the sinks that
-- exist right now (speakers; a Bluetooth sink appears when a
-- headset connects); picking one sets the default AND moves
-- live streams. Volume steppers act on the default sink;
-- each running stream gets its own stepper pair.
local function short_desc(s)
  local d = s.desc or s.name
  if s.name:sub(1, 12) == "bluez_output" then
    return "Bluetooth"
  end
  if #d > 26 then
    d = d:sub(1, 26)
  end
  return d
end

local function audio_row()
  local sinks = audio_sinks()
  local default = common.state_str(KEY.audio_default)
  local lines = {
    ui.label({ text = "Audio output", color = "primary" }),
  }
  if #sinks == 0 then
    table.insert(lines, ui.label({
      text = "No output devices found",
      color = "on_surface_variant", wrap = true, maxWidth = 460,
    }))
    return ui.column({ gap = 6, padding = 8 }, lines)
  end
  local pick = {}
  local def_vol = ""
  for _, s in ipairs(sinks) do
    if s.name == default then def_vol = s.vol end
    table.insert(pick, ui.button({
      text = short_desc(s) .. (s.name == default and " *" or ""),
      variant = nav.is_current("onSink:" .. s.name) and "primary"
        or (s.name == default and "default" or "outline"),
      onClick = function() onSink(s.name) end,
    }))
  end
  table.insert(lines, ui.row({ gap = 8 }, pick))
  table.insert(lines, ui.label({
    text = "Volume" .. (def_vol ~= "" and (" (" .. def_vol .. "%)") or ""),
    color = "primary",
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    ui.button({
      text = "- 5%",
      variant = nav.is_current("onVolDown") and "primary" or "outline",
      onClick = "onVolDown",
    }),
    ui.button({
      text = "+ 5%",
      variant = nav.is_current("onVolUp") and "primary" or "outline",
      onClick = "onVolUp",
    }),
  }))
  for _, st in ipairs(audio_streams()) do
    local nm = st.name
    if #nm > 28 then nm = nm:sub(1, 28) end
    table.insert(lines, ui.label({
      text = nm .. (st.vol ~= "" and (" — " .. st.vol .. "%") or ""),
      color = "on_surface_variant", wrap = true, maxWidth = 460,
    }))
    table.insert(lines, ui.row({ gap = 8 }, {
      ui.button({
        text = "- 5%",
        variant = nav.is_current("onStreamVol:" .. st.id .. ":-5") and "primary" or "outline",
        onClick = function() onStreamVol(st.id, "-5") end,
      }),
      ui.button({
        text = "+ 5%",
        variant = nav.is_current("onStreamVol:" .. st.id .. ":5") and "primary" or "outline",
        onClick = function() onStreamVol(st.id, "5") end,
      }),
    }))
  end
  return ui.column({ gap = 6, padding = 8 }, lines)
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
      btn("Per-game", "onPergame", "onPergame"),
      btn("Games", "onRecents", "onRecents"),
      btn("First-run guide", "onFirstRun", "onFirstRun"),
    }),
  })
end

-- OS update + rollback (audit rows 19/20, P1-6). State comes
-- from the service's rpm-ostree poll (bootc status needs root).
-- Privilege shape, verified on device Dec 28, 2026:
--   Check/download and Roll back run `sudo bootc ...` in a
--   terminal the service opens — the single remaining step is
--   Gabriel's Duo approval of that sudo. Restart to apply uses
--   logind reboot, which the active local session may do
--   without auth. Rollback asks for a second tap to confirm.
local rollback_armed = false

local function update_row()
  local cur = common.state_str(KEY.os_version)
  local staged = common.state_str(KEY.os_staged)
  local rollback = common.state_str(KEY.os_rollback)
  local msg = common.state_str(KEY.os_msg)
  local storage = common.state_str(KEY.storage)
  local function btn(label, spec, handler)
    return ui.button({
      text = label,
      variant = nav.is_current(spec) and "primary" or "outline",
      onClick = handler,
    })
  end
  local lines = {
    ui.label({
      text = "System update: " .. (cur ~= "" and cur or "unknown")
        .. (staged ~= "" and (" — staged: " .. staged) or " — up to date"),
      color = "primary",
      wrap = true,
      maxWidth = 460,
    }),
    ui.label({
      text = "Storage: " .. (storage ~= "" and storage or "unknown"),
      color = "on_surface_variant",
      wrap = true,
      maxWidth = 460,
    }),
    ui.row({ gap = 8 }, {
      btn("Check / download (Duo)", "onUpdateCheck", "onUpdateCheck"),
      btn("Restart to apply", "onUpdateReboot", "onUpdateReboot"),
    }),
    ui.label({
      text = "Rollback: " .. (rollback ~= "" and rollback or "none available"),
      color = "on_surface_variant",
      wrap = true,
      maxWidth = 460,
    }),
    ui.row({ gap = 8 }, {
      btn(rollback_armed and "Tap again to confirm rollback (Duo)" or "Roll back (Duo)",
        "onRollback", "onRollback"),
    }),
  }
  if msg ~= "" then
    table.insert(lines, ui.label({
      text = msg, color = "on_surface_variant", wrap = true, maxWidth = 460,
    }))
  end
  return ui.column({ gap = 6, padding = 8 }, lines)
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
  nav.set_grid(quick_grid())
  panel.render(ui.column({ gap = 10, padding = 12 }, {
    header(),
    tdp_row(),
    charge_row(),
    refresh_row(),
    display_row(),
    night_row(),
    perf_row(),
    audio_row(),
    system_row(),
    update_row(),
    status_row(),
  }))
end

function onOpen(_context)
  is_open = true
  rollback_armed = false
  nav.reset()
  render()
end

function onClose()
  is_open = false
end

function onTdp(profile)
  common.issue("tdp", { profile = profile })
end

function onCharge(pct)
  common.issue("charge_limit", { pct = tonumber(pct) })
end

function onRefresh(hz)
  common.issue("refresh", { hz = tonumber(hz) })
end

function onVrr(which)
  common.issue("vrr", { on = which == "on" })
end

function onSink(name)
  common.issue("audio_default", { name = name })
end

function onVolDown()
  local def = common.state_str(KEY.audio_default)
  if def ~= "" then
    common.issue("audio_sink_vol", { name = def, delta = -5 })
  end
end

function onVolUp()
  local def = common.state_str(KEY.audio_default)
  if def ~= "" then
    common.issue("audio_sink_vol", { name = def, delta = 5 })
  end
end

function onStreamVol(id, delta)
  -- Nav dispatch passes one arg ("<id>:<delta>"); a pointer
  -- click passes both. Normalise here.
  if delta == nil and type(id) == "string" then
    local i, d = id:match("^([^:]+):(.+)$")
    if i ~= nil then
      id, delta = i, d
    end
  end
  common.issue("audio_stream_vol", { id = id, delta = tonumber(delta) })
end

function onOverlay(level)
  common.issue("perf_overlay", { level = level })
end

function onFps(v)
  common.issue("perf_fps", { fps = tonumber(v) })
end

function onPergame()
  common.issue("open_pergame", {})
end

function onRecents()
  -- Library home Option C: the Recents panel (recent games
  -- with artwork). The service opens it and closes this
  -- panel; holding Guide opens it directly too.
  common.issue("open_recents", {})
end

function onScale(v)
  common.issue("scale_set", { scale = v })
end

function onNight(which)
  common.issue("night_set", { on = which == "on" })
end

function onNightTemp(k)
  common.issue("night_temp", { temp = tonumber(k) })
end

function onFirstRun()
  common.issue("open_firstrun", {})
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

function onUpdateCheck()
  rollback_armed = false
  common.issue("update_check", {})
end

function onUpdateReboot()
  rollback_armed = false
  -- Only meaningful with a staged update; the service's
  -- reboot path itself is auth-free for the active session.
  common.issue("update_reboot", {})
end

function onRollback()
  if not rollback_armed then
    rollback_armed = true
    render()
    return
  end
  rollback_armed = false
  common.issue("rollback", {})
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
  onCharge = onCharge,
  onRefresh = onRefresh,
  onVrr = onVrr,
  onSink = onSink,
  onVolDown = onVolDown,
  onVolUp = onVolUp,
  onStreamVol = onStreamVol,
  onOverlay = onOverlay,
  onFps = onFps,
  onScale = onScale,
  onNight = onNight,
  onNightTemp = onNightTemp,
  onFirstRun = onFirstRun,
  onPergame = onPergame,
  onRecents = onRecents,
  onWifi = onWifi,
  onOsk = onOsk,
  onLock = onLock,
  onResetInput = onResetInput,
  onKeybinds = onKeybinds,
  onUpdateCheck = onUpdateCheck,
  onUpdateReboot = onUpdateReboot,
  onRollback = onRollback,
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
noctalia.state.watch(KEY.charge_limit, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.fan_rpm, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.battery, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.overlay, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.fps_limit, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.display_scale, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.night_force, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.night_temp, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.vrr_enabled, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.vrr_supported, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.audio_sinks, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.audio_default, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.audio_streams, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.refresh_rates, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.refresh_current, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.os_version, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.os_staged, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.os_rollback, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.os_msg, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.storage, function()
  if is_open then render() end
end)
