--!nonstrict
-- Niello Settings: helpers shared by the engine service and the
-- control panel.
--
-- Each entry runs in its own Luau VM and gets its own copy of this
-- module; cross-entry communication goes through noctalia.state under
-- the keys below (the panel issues requests, the service executes
-- them — exactly one writer runs the CLI).
--
-- noctalia.runSync does not exist in the v5 runtime (it is not in the
-- plugin API at all): every subprocess here uses runAsync, and CLI
-- resolution is asynchronous with a caller queue.

local M = {}

M.KEY = {
  sudo_status = "sudo_status", -- string: none | password | duo | not-installed | mixed ("" = unknown)
  login_status = "login_status", -- string: same tokens, for the login setting
  provisioned = "provisioned", -- string: "yes" | "no" | "unknown" ("" = not yet read)
  busy = "busy", -- bool: a CLI job is in flight
  cli_path = "cli_path", -- string: resolved niello-settings binary ("" = not found)
  last_error = "last_error", -- string: last failure detail ("" = none)
  status = "status_message", -- string: human-readable last event
  request = "request", -- table { seq, kind, group?, method? }: panel -> service
  config_seen_sudo = "config_seen_sudo", -- string: last sudo_method config value the service baselined/applied
  config_seen_login = "config_seen_login", -- string: last login_method config value the service baselined/applied
}

M.METHODS = { none = true, password = true, duo = true }
M.GROUPS = { sudo = true, login = true }

-- ----------------------------------------------------------------
-- CLI resolution
-- ----------------------------------------------------------------

local cli_path = nil -- nil = unresolved, false = not found, string = path
local cli_queue = {}

local function flush_queue()
  local q = cli_queue
  cli_queue = {}
  for _, cb in ipairs(q) do
    cb(cli_path or nil)
  end
end

-- Calls cb(path) with the resolved niello-settings binary, or cb(nil)
-- when it is not installed. A bare-name lookup is not enough:
-- Noctalia's session PATH often lacks the install prefix (Homebrew's
-- /home/linuxbrew/.linuxbrew/bin is the common case — interactive
-- shells source brew's shellenv, the session does not).
function M.with_cli(cb)
  if cli_path ~= nil then
    cb(cli_path or nil)
    return
  end
  table.insert(cli_queue, cb)
  if #cli_queue > 1 then
    return -- resolution already in flight
  end
  noctalia.runAsync({
    "sh", "-c",
    "command -v niello-settings 2>/dev/null || for d in /home/linuxbrew/.linuxbrew/bin \"$HOME/.local/bin\" /usr/local/bin; do if [ -x \"$d/niello-settings\" ]; then echo \"$d/niello-settings\"; break; fi; done",
  }, function(result)
    local found = nil
    if result ~= nil and result.stdout ~= nil then
      local p = (result.stdout:gsub("%s+$", ""))
      if p ~= "" then
        found = p
      end
    end
    cli_path = found or false
    noctalia.state.set(M.KEY.cli_path, found or "")
    flush_queue()
  end)
end

-- Forget the cached resolution (panel "Recheck"). The next with_cli
-- re-probes and overwrites the published cli_path state when it lands.
function M.reset_cli()
  cli_path = nil
end

-- ----------------------------------------------------------------
-- CLI jobs (argv form throughout; the CLI self-elevates via pkexec
-- for mutations, so an apply can block on the polkit prompt — that is
-- expected, and its exit code reflects the outcome)
-- ----------------------------------------------------------------

function M.run_status(cli, group, done)
  noctalia.runAsync({ cli, group, "status" }, done)
end

function M.run_provisioned(cli, done)
  noctalia.runAsync({ cli, "duo", "provisioned" }, done)
end

function M.run_apply(cli, group, method, done)
  noctalia.runAsync({ cli, group, method }, done)
end

return M
