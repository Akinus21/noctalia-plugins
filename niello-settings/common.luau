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
  auth_status = "auth_status", -- string: duo | password | not-installed | mixed ("" = unknown)
  provisioned = "provisioned", -- string: "yes" | "no" ("" = unknown)
  busy = "busy", -- bool: a CLI job is in flight
  cli_path = "cli_path", -- string: resolved niello-settings binary ("" = not found)
  last_error = "last_error", -- string: last failure detail ("" = none)
  status = "status_message", -- string: human-readable last event
  request = "request", -- table { seq, kind, method? }: panel -> service
  config_seen = "config_seen", -- string: last auth_method config value the service baselined/applied
}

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

function M.run_status(cli, done)
  noctalia.runAsync({ cli, "auth", "status" }, done)
end

function M.run_provisioned(cli, done)
  noctalia.runAsync({ cli, "auth", "provisioned" }, done)
end

function M.run_apply(cli, method, done)
  noctalia.runAsync({ cli, "auth", method }, done)
end

return M
