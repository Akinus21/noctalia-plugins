--!nonstrict
-- Spray Paint: helpers shared by the watcher service and the control panel.
--
-- Each entry runs in its own Luau VM and gets its own copy of this module;
-- cross-entry communication goes through noctalia.state under the keys
-- below (the panel issues requests, the service executes them — exactly
-- one writer runs the CLI).
--
-- noctalia.runSync does not exist in the v5 runtime (it is not in the
-- plugin API at all): every subprocess here uses runAsync, and CLI
-- resolution is asynchronous with a caller queue.

local M = {}

M.KEY = {
  running = "daemon_running", -- bool: automatic recoloring is armed
  auto = "auto_enabled", -- bool: runtime auto mode (seeded from the enable_daemon setting)
  busy = "busy", -- bool: a CLI job is in flight
  cli_path = "cli_path", -- string: resolved akspraypaint binary ("" = not found)
  last_output = "last_output", -- string: path of the last dropped recolor
  last_source = "last_source", -- string: source wallpaper of the last recolor
  last_error = "last_error", -- string: last failure detail ("" = none)
  status = "status_message", -- string: human-readable last event
  request = "request", -- table { seq, kind, source?, target? }: panel -> service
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

-- Calls cb(path) with the resolved akspraypaint binary, or cb(nil) when
-- it is not installed. A bare-name lookup is not enough: Noctalia's
-- session PATH often lacks the install prefix (Homebrew's
-- /home/linuxbrew/.linuxbrew/bin is the common case — interactive shells
-- source brew's shellenv, the session does not).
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
    "command -v akspraypaint 2>/dev/null || for d in /home/linuxbrew/.linuxbrew/bin \"$HOME/.local/bin\" /usr/local/bin; do if [ -x \"$d/akspraypaint\" ]; then echo \"$d/akspraypaint\"; break; fi; done",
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
-- Wallpaper locations
-- ----------------------------------------------------------------

-- The directory the wallpaper panel is currently using, resolved by the
-- host for the active theme mode. Falls back to the conventional
-- location when the host has no directory configured.
function M.wallpaper_dir()
  local dir = noctalia.wallpaperDirectory()
  if dir ~= nil and dir ~= "" then
    return dir
  end
  return noctalia.expandPath("~/.config/noctalia/wallpapers")
end

-- The wallpaper Noctalia is actually showing, via the per-output
-- wallpaper source API. (Reading shell settings with getSetting was
-- tried first: on 5.6.0 'wallpaper.default.path' matches no config key
-- — those values live in the shell's own state, not the effective
-- config — and every miss logs a warning, so polling it spams the log.)
function M.current_wallpaper()
  local outs = noctalia.outputs()
  if type(outs) == "table" then
    for _, o in ipairs(outs) do
      if type(o) == "table" and type(o.name) == "string" then
        local p = noctalia.wallpaperPath(o.name)
        if p ~= nil and p ~= "" then
          return p
        end
      end
    end
  end
  local focused = noctalia.focusedOutputName()
  if focused ~= nil then
    local p = noctalia.wallpaperPath(focused)
    if p ~= nil and p ~= "" then
      return p
    end
  end
  return nil
end

-- The declared last_wallpaper setting, used as the recolor source when
-- the current wallpaper cannot be detected.
function M.fallback_wallpaper()
  local raw = noctalia.getConfig("last_wallpaper")
  if raw == nil or raw == "" then
    return nil
  end
  if string.sub(raw, 1, 1) == "~" then
    return noctalia.expandPath(raw)
  end
  return raw
end

-- ----------------------------------------------------------------
-- CLI jobs (all run with the wallpaper directory as working directory
-- where relevant; the argv form has no cwd, so cwd is set through sh
-- with positional parameters — no quoting pitfalls)
-- ----------------------------------------------------------------

function M.run_recolor(cli, source, dir, done)
  noctalia.runAsync({
    "sh", "-c", "cd \"$1\" && shift && exec \"$@\"", "sh",
    dir, cli, "run", "--wallpaper", source, "--output-dir", dir, "--no-apply",
  }, done)
end

function M.run_icons(cli, done)
  noctalia.runAsync({ cli, "icons", "recolor" }, done)
end

function M.run_clean(cli, target, done)
  noctalia.runAsync({ cli, "clean", target }, done)
end

-- ----------------------------------------------------------------
-- Applying a wallpaper
-- ----------------------------------------------------------------

-- Set `path` as the wallpaper through Noctalia itself
-- (`noctalia msg wallpaper-set <path>`, which also persists the
-- choice). The binary is resolved like the CLI's: a bare name is not
-- enough, because the session PATH of a plugin-spawned subprocess is
-- not guaranteed to contain it. Calls done(ok) asynchronously.
function M.apply_wallpaper(path, done)
  noctalia.runAsync({
    "sh", "-c",
    "command -v noctalia 2>/dev/null || for d in /usr/bin /usr/local/bin \"$HOME/.local/bin\" /home/linuxbrew/.linuxbrew/bin; do if [ -x \"$d/noctalia\" ]; then echo \"$d/noctalia\"; break; fi; done",
  }, function(result)
    local bin = nil
    if result ~= nil and result.stdout ~= nil then
      local p = (result.stdout:gsub("%s+$", ""))
      if p ~= "" then
        bin = p
      end
    end
    if bin == nil then
      done(false)
      return
    end
    noctalia.runAsync({ bin, "msg", "wallpaper-set", path }, function(r)
      done(r ~= nil and r.exitCode == 0)
    end)
  end)
end

return M
