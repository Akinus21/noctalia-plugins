--!nonstrict
-- Niello Settings: engine service.
--
-- This service is the plugin's engine: it starts with the shell (no
-- panel needs to be opened), resolves the niello-settings CLI, reads
-- the live state of both settings, and applies changes. It is the
-- only entry that runs the CLI.
--
-- Two things can ask for a change, and both funnel into one serial
-- apply queue:
--   * the panel, through the shared "request" state key;
--   * the Settings -> Plugins -> Niello Settings dropdowns: the
--     declared sudo_method / login_method preferences.
--     onConfigChanged() compares each against its config_seen state
--     key — the last value this service baselined or applied — and
--     enqueues only a real change, so an unrelated shell-setting
--     change cannot snap anything back.
--
-- Applying runs `niello-settings <group> <method>`; the CLI edits
-- the system files as root and self-elevates through pkexec, so an
-- apply raises a polkit prompt and the runAsync call returns once
-- the user has answered it. (With the sudo method set to "none"
-- there is no prompt — that is the point of the setting.)

local common = require("./common.luau")
local KEY = common.KEY

local queue = {}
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
-- Refresh: publish the live state of both settings
-- ----------------------------------------------------------------

local function do_refresh()
  common.with_cli(function(cli)
    if cli == nil then
      noctalia.state.set(KEY.sudo_status, "")
      noctalia.state.set(KEY.login_status, "")
      noctalia.state.set(KEY.provisioned, "")
      set_error("niello-settings not found")
      set_status("niello-settings is not installed.")
      return
    end
    common.run_status(cli, "sudo", function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.sudo_status, trim(result.stdout))
      else
        set_error((result and result.stderr) or "status query failed")
      end
    end)
    common.run_status(cli, "login", function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.login_status, trim(result.stdout))
      end
    end)
    common.run_provisioned(cli, function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.provisioned, trim(result.stdout))
      end
    end)
  end)
end

-- ----------------------------------------------------------------
-- Apply queue (one job at a time; applies can block on pkexec)
-- ----------------------------------------------------------------

local pump -- forward declaration

local function run_job(job)
  set_busy(true)
  set_error("")
  set_status("Applying… approve the polkit prompt to continue.")
  common.with_cli(function(cli)
    if cli == nil then
      set_busy(false)
      set_error("niello-settings not found")
      set_status("niello-settings is not installed.")
      pump()
      return
    end
    common.run_apply(cli, job.group, job.method, function(result)
      set_busy(false)
      if result ~= nil and result.exitCode == 0 then
        set_error("")
        set_status(job.group .. " method set to " .. trim(result.stdout) .. ".")
        noctalia.log("niello-settings: applied " .. job.group .. " method " .. job.method)
      else
        local err = trim((result and result.stderr) or "")
        if err == "" then
          err = "apply failed (exit " .. tostring(result and result.exitCode) .. ")"
        end
        set_error(err)
        set_status("Apply failed.")
        noctalia.log("niello-settings: apply " .. job.group .. " " .. job.method .. " failed: " .. err)
      end
      -- Whatever happened, re-read the ground truth, then continue.
      do_refresh()
      pump()
    end)
  end)
end

pump = function()
  if busy then
    return
  end
  local job = table.remove(queue, 1)
  if job ~= nil then
    run_job(job)
  end
end

local function enqueue(group, method)
  if not common.GROUPS[group] or not common.METHODS[method] then
    set_error("unknown setting or method: " .. tostring(group) .. " / " .. tostring(method))
    return
  end
  table.insert(queue, { group = group, method = method })
  pump()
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
    enqueue(cmd.group, cmd.method)
  elseif cmd.kind == "refresh" then
    do_refresh()
  end
end)

-- ----------------------------------------------------------------
-- The Settings dropdowns: declared preferences, applied on change
-- ----------------------------------------------------------------

-- Baseline at load: whatever each setting currently says is the last
-- value we have "seen" — starting the shell never re-applies it.
local CONFIG_KEYS = {
  { config = "sudo_method", group = "sudo", seen = KEY.config_seen_sudo, default = "duo" },
  { config = "login_method", group = "login", seen = KEY.config_seen_login, default = "password" },
}

local function current_config(entry)
  local v = noctalia.getConfig(entry.config)
  if type(v) == "string" and common.METHODS[v] then
    return v
  end
  return entry.default
end

for _, entry in ipairs(CONFIG_KEYS) do
  noctalia.state.set(entry.seen, current_config(entry))
end

function onConfigChanged()
  for _, entry in ipairs(CONFIG_KEYS) do
    local now = current_config(entry)
    local seen = noctalia.state.get(entry.seen)
    if now ~= seen then
      noctalia.state.set(entry.seen, now)
      enqueue(entry.group, now)
    end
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
