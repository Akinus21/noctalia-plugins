--!nonstrict
-- Spray Paint: background service for GTK icon recoloring.
-- Polls ~/.cache/akspraypaint/icons-watch.pid every 5 seconds. If the file
-- exists and the process is dead, remove it and set icons_watcher_running=false.
-- If the file is absent, set icons_watcher_running=false (clean stop).

local STATE_KEY = "icons_watcher_running"
local PID_PATH = noctalia.expandPath("~/.cache/akspraypaint/icons-watch.pid")

local function loop()
  local pid_str = noctalia.readFile(PID_PATH)
  if pid_str == nil or pid_str == "" then
    noctalia.state.set(STATE_KEY, false)
    return
  end

  local pid = tonumber(pid_str)
  if pid == nil then
    noctalia.state.set(STATE_KEY, false)
    return
  end

  -- -0 means the process is still alive in Linux
  local alive = noctalia.runSync({"sh", "-c", string.format("kill -0 %d 2>/dev/null && echo alive || echo dead", pid)})
  if alive == nil or alive.stdout == nil or string.find(alive.stdout, "dead") then
    -- Stale PID file
    noctalia.runSync({"rm", "-f", PID_PATH})
    noctalia.state.set(STATE_KEY, false)
    return
  end

  noctalia.state.set(STATE_KEY, true)
end

-- Run once on startup to pick up any already-running daemon
loop()

-- Poll every 5 seconds
noctalia.setInterval(5, function()
  loop()
end)
