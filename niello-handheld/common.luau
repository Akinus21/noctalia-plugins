--!nonstrict
-- Niello Handheld: helpers shared by the engine service and the
-- panels. Each entry runs in its own Luau VM; cross-entry
-- communication goes through noctalia.state. The service is the
-- only entry that runs the tongs CLI (exactly one writer, the same
-- pattern as akinus/niello-settings).

local M = {}

M.KEY = {
  mode = "mode",               -- string: shell | game | unknown
  device = "device",           -- string: tongs device profile id
  tdp_profile = "tdp_profile", -- string: silent | performance | turbo | turbo-ac
  tdp_w = "tdp_w",             -- string: current watts, "-1" = unknown
  on_ac = "on_ac",             -- string: "true" | "false"
  battery = "battery",         -- string: percent
  tiles = "tiles",             -- table: launcher tiles built by the service
  windows = "windows",         -- table: running windows for the launcher
  binds = "binds",             -- table: keybind rows built by the service (spec 8.7)
  bind_sel = "bind_sel",       -- string: control id selected in the keybind surface
  bind_msg = "bind_msg",       -- string: last keybind action result
  capture_status = "capture_status", -- string: idle | pending | timeout | busy | found:<id> | done:<id>
  status = "status_message",   -- string: human-readable last event
  last_error = "last_error",   -- string
  request = "request",         -- table { seq, kind, ... }: panel -> service
  pin_buffer = "pin_buffer",   -- string: digits entered so far (service-owned)
  pin_status = "pin_status",   -- string: last PIN attempt outcome
}

function M.issue(kind, extra)
  local cur = noctalia.state.get(M.KEY.request)
  local seq = 0
  if type(cur) == "table" and type(cur.seq) == "number" then
    seq = cur.seq
  end
  local cmd = { seq = seq + 1, kind = kind }
  if extra ~= nil then
    for k, v in pairs(extra) do
      cmd[k] = v
    end
  end
  noctalia.state.set(M.KEY.request, cmd)
end

function M.state_str(key)
  local v = noctalia.state.get(key)
  if type(v) == "string" then
    return v
  end
  return ""
end

return M
