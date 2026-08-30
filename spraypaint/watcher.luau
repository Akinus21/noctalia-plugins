--!nonstrict
-- Spray Paint: background service that keeps the daemon state in sync.
-- Polls ~/.cache/akspraypaint/watch.pid every 5 seconds. If the file exists
-- and the process is alive, the daemon is running; otherwise it's stopped.
-- Writes the boolean to noctalia.state.daemon_running so the bar widget and
-- panel can read it without sharing Lua memory.
--
-- Toggling enable_daemon in the settings UI restarts this service, so the
-- top-level chunk re-reads the setting and re-launches the daemon if needed.
-- onExit kills the daemon cleanly when the plugin is disabled.

local STATE_KEY = "daemon_running"
local POLL_MS = 5000

local function pidfile_path()
  local cache = noctalia.getConfig("cache_dir")
  if cache == nil or cache == "" then
    cache = "~/.cache/akspraypaint"
  end
  return noctalia.expandPath(cache) .. "/watch.pid"
end

local function expand_wallpaper()
  local raw = noctalia.getConfig("last_wallpaper")
  if raw == nil or raw == "" then
    return nil
  end
  if string.sub(raw, 1, 1) == "~" then
    return noctalia.expandPath(raw)
  end
  return raw
end

local function akspraypaint_path()
  if noctalia.commandExists("akspraypaint") then
    return "akspraypaint"
  end
  local brew_paths = {
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/home/linuxbrew/.linuxbrew/bin",
  }
  for _, path in ipairs(brew_paths) do
    if noctalia.commandExists(path .. "/akspraypaint") then
      return path .. "/akspraypaint"
    end
  end
  return nil
end

local function command_exists()
  return akspraypaint_path() ~= nil
end

local function set_state(running)
  if noctalia.state.get(STATE_KEY) ~= running then
    noctalia.state.set(STATE_KEY, running)
  end
end

local function read_pidfile(path)
  local content = noctalia.readFile(path)
  if content == nil then
    return nil
  end
  local pid = string.match(content, "%d+")
  return pid and tonumber(pid) or nil
end

-- pid_alive: async "kill -0 <pid>" probe. v5 plugin runtime forbids
-- synchronous shell-outs (os.execute blocks the entry thread), so each
-- update() tick queues an async probe and writes its result via state. A
-- late callback for an older probe must not clobber a newer one, so we tag
-- each probe with the PID it asked about and ignore callbacks whose PID is
-- no longer current.
local current_probe_pid = nil

local function probe_alive(pid)
  current_probe_pid = pid
  noctalia.runAsync({ "sh", "-c",
    string.format("kill -0 %d 2>/dev/null", pid)
  }, function(result)
    if current_probe_pid ~= pid then
      return
    end
    if result ~= nil and result.exitCode == 0 then
      set_state(true)
    else
      set_state(false)
    end
  end)
end

local function start_daemon(wallpaper)
  local bin = akspraypaint_path()
  if bin == nil then
    noctalia.log("spraypaint: akspraypaint not found")
    return
  end
  local argv = {
    bin,
    "watch",
    "--wallpaper",
    wallpaper,
  }
  noctalia.runAsync(argv)
  noctalia.log("spraypaint: started watch daemon for " .. wallpaper)
end

local function stop_daemon()
  local pidfile = pidfile_path()
  local pid = read_pidfile(pidfile)
  if pid ~= nil then
    noctalia.runAsync({ "kill", tostring(pid) })
    noctalia.log("spraypaint: stopped watch daemon (pid " .. pid .. ")")
  end
  noctalia.runAsync({ "sh", "-c", "rm -f " .. pidfile })
end

-- Top-level: cache the initial enable state, schedule the poll loop, and
-- start the daemon if the user already had it enabled.
local enabled = noctalia.getConfig("enable_daemon") == true
local installed = command_exists()
local wallpaper = expand_wallpaper()

noctalia.state.set(STATE_KEY, false)
noctalia.setUpdateInterval(POLL_MS)

if enabled and installed and wallpaper ~= nil then
  start_daemon(wallpaper)
end

function update()
  local pidfile = pidfile_path()
  local pid = read_pidfile(pidfile)
  if pid == nil then
    -- No PID file: the daemon is definitively stopped. Clear state without
    -- a probe round-trip so the widget reflects reality immediately.
    current_probe_pid = nil
    set_state(false)
  else
    probe_alive(pid)
  end
end

function onEnable()
  -- Service was just enabled by the user (or re-enabled after disable).
  if command_exists() then
    local wp = expand_wallpaper()
    if wp ~= nil then
      start_daemon(wp)
    else
      noctalia.notify(
        "Spray Paint",
        "Pick a wallpaper first, then enable the daemon."
      )
    end
  else
    noctalia.notifyError(
      "Spray Paint",
      "AKSprayPaint not found on PATH."
    )
  end
end

function onConfigChanged()
  -- enable_daemon flipped via the settings UI; react without a restart.
  local now_enabled = noctalia.getConfig("enable_daemon") == true
  if now_enabled and not enabled then
    enabled = true
    if command_exists() then
      local wp = expand_wallpaper()
      if wp ~= nil then
        start_daemon(wp)
      end
    end
  elseif not now_enabled and enabled then
    enabled = false
    stop_daemon()
  end
end

function onExit(_signal, reason)
  -- Detached so cleanup survives the runtime being destroyed.
  if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
    noctalia.runAsync({ "sh", "-c",
      'PID=$(cat ' .. pidfile_path() .. ' 2>/dev/null) && [ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -f ' .. pidfile_path()
    })
  end
end
