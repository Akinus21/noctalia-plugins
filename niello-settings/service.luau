--!nonstrict
-- Niello Settings: engine service.
--
-- This service is the plugin's engine: it starts with the shell (no
-- panel needs to be opened), resolves the niello-settings CLI, reads
-- the live authentication state, and applies changes. It is the only
-- entry that runs the CLI.
--
-- Two things can ask for a change, and both funnel into do_apply():
--   * the panel, through the shared "request" state key;
--   * the Settings -> Plugins -> Niello Settings dropdown: the
--     declared auth_method preference. onConfigChanged() compares it
--     against the config_seen state key — the last value this service
--     baselined or applied — and applies only a real change, so an
--     unrelated shell-setting change cannot snap anything back.
--
-- Applying runs `niello-settings auth <method>`; the CLI edits the
-- PAM files as root and self-elevates through pkexec, so an apply
-- raises a polkit prompt and the runAsync call returns once the user
-- has answered it.

local common = require("./common.luau")
local KEY = common.KEY

local busy = false

local function set_status(msg)
  noctalia.state.set(KEY.status, msg)
end

local function set_error(msg)
  noctalia.state.set(KEY.last_error, msg or "")
end

local function set_busy(value)
  busy = value
  noctalia.state.set(KEY.busy, value)
end

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("%s+$", ""))
end

-- ----------------------------------------------------------------
-- Jobs
-- ----------------------------------------------------------------

local function do_refresh()
  common.with_cli(function(cli)
    if cli == nil then
      noctalia.state.set(KEY.auth_status, "")
      noctalia.state.set(KEY.provisioned, "")
      set_error("niello-settings not found")
      set_status("niello-settings is not installed.")
      return
    end
    common.run_status(cli, function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.auth_status, trim(result.stdout))
      else
        set_error((result and result.stderr) or "status query failed")
      end
    end)
    common.run_provisioned(cli, function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.provisioned, trim(result.stdout))
      end
    end)
  end)
end

local function do_apply(method)
  if method ~= "duo" and method ~= "password" then
    set_error("unknown auth method: " .. tostring(method))
    return
  end
  if busy then
    return
  end
  set_busy(true)
  set_error("")
  set_status("Applying… approve the polkit prompt to continue.")
  common.with_cli(function(cli)
    if cli == nil then
      set_busy(false)
      set_error("niello-settings not found")
      set_status("niello-settings is not installed.")
      return
    end
    common.run_apply(cli, method, function(result)
      set_busy(false)
      if result ~= nil and result.exitCode == 0 then
        set_error("")
        set_status("Authentication method set to " .. trim(result.stdout) .. ".")
        noctalia.log("niello-settings: applied auth method " .. method)
      else
        local err = trim((result and result.stderr) or "")
        if err == "" then
          err = "apply failed (exit " .. tostring(result and result.exitCode) .. ")"
        end
        set_error(err)
        set_status("Apply failed.")
        noctalia.log("niello-settings: apply " .. method .. " failed: " .. err)
      end
      -- Whatever happened, re-read the ground truth.
      do_refresh()
    end)
  end)
end

-- ----------------------------------------------------------------
-- Panel requests (never replay one that predates this service load)
-- ----------------------------------------------------------------

local existing = noctalia.state.get(KEY.request)
local last_seq = 0
if type(existing) == "table" and type(existing.seq) == "number" then
  last_seq = existing.seq
end

noctalia.state.watch(KEY.request, function(cmd)
  if type(cmd) ~= "table" or type(cmd.seq) ~= "number" or cmd.seq <= last_seq then
    return
  end
  last_seq = cmd.seq
  if cmd.kind == "apply" then
    do_apply(cmd.method)
  elseif cmd.kind == "refresh" then
    do_refresh()
  end
end)

-- ----------------------------------------------------------------
-- The Settings dropdown: declared preference, applied on change
-- ----------------------------------------------------------------

-- Baseline at load: whatever the setting currently says is the last
-- value we have "seen" — starting the shell never re-applies it.
local function current_config()
  local v = noctalia.getConfig("auth_method")
  if type(v) == "string" and (v == "duo" or v == "password") then
    return v
  end
  return "duo" -- the manifest default
end

noctalia.state.set(KEY.config_seen, current_config())

function onConfigChanged()
  local now = current_config()
  local seen = noctalia.state.get(KEY.config_seen)
  if now ~= seen then
    noctalia.state.set(KEY.config_seen, now)
    do_apply(now)
  end
end

-- ----------------------------------------------------------------
-- Startup
-- ----------------------------------------------------------------

function onExit(_signal, _reason)
  noctalia.state.set(KEY.busy, false)
end

set_busy(false)
common.with_cli(function(cli)
  if cli ~= nil then
    noctalia.log("niello-settings: engine service up, CLI at " .. cli)
  else
    noctalia.log("niello-settings: engine service up, niello-settings NOT found")
    set_error("niello-settings not found")
    set_status("niello-settings is not installed.")
  end
end)
do_refresh()
