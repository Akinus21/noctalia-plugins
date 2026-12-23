--!nonstrict
-- Displays: helpers shared by the engine service and the control
-- panel.
--
-- Each entry runs in its own Luau VM and gets its own copy of this
-- module; cross-entry communication goes through noctalia.state under
-- the keys below (the panel issues requests, the service executes
-- them — exactly one writer runs the helper).
--
-- noctalia.runSync does not exist in the v5 runtime: every subprocess
-- here uses runAsync, and helper resolution is asynchronous with a
-- caller queue.

local M = {}

M.KEY = {
  outputs_json = "outputs_json", -- string: raw `displays-helper outputs` JSON ("" = not read yet)
  busy = "busy", -- bool: a helper job is in flight
  helper_path = "helper_path_state", -- string: resolved displays-helper binary ("" = not found)
  last_error = "last_error", -- string: last failure detail ("" = none)
  status = "status_message", -- string: human-readable last event
  request = "request", -- table { seq, kind, ... }: panel -> service
}

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------

local DEFAULTS = {
  helper_path = "",
}

-- Reads a declared plugin setting, falling back to the manifest
-- default when the host returns nil.
function M.cfg(key)
  local v = noctalia.getConfig(key)
  if v == nil then
    return DEFAULTS[key]
  end
  return v
end

-- ---------------------------------------------------------------------------
-- Small utilities
-- ---------------------------------------------------------------------------

function M.trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- ---------------------------------------------------------------------------
-- Output ordering (shared by the panel tabs and the identify overlay,
-- so the number on a screen always matches its panel tab)
-- ---------------------------------------------------------------------------

-- True when niri reports the output enabled: it has a logical
-- position and a current mode.
function M.is_enabled(out)
  return out.logical ~= nil and out.current_mode ~= nil
end

-- The stable identity of an output: the "Make Model Serial" string
-- niri matches config blocks by. Falls back to the connector name
-- when the monitor reports no serial — connector names are assigned
-- by the kernel in probe order and change between boots (DP-5/DP-7
-- one boot, DP-6/DP-9 the next), so they cannot key saved state.
function M.output_id(out, conn)
  if type(out) ~= "table" then
    return conn
  end
  local serial = M.trim(out.serial or "")
  if serial == "" then
    return conn
  end
  local id = M.trim(string.format("%s %s %s", out.make or "", out.model or "", serial))
  if id == "" then
    return conn
  end
  return id
end

-- Stable identities in display order, with the id<->connector maps.
-- The order is computed through sorted_connectors so the panel tabs,
-- the arrange canvas, and the identify overlay always agree.
-- Outputs whose identities collide (identical make/model/serial)
-- fall back to their connector names as ids.
function M.sorted_ids(outs)
  local id_of, conn_of = {}, {}
  local counts = {}
  for conn, out in pairs(outs) do
    local id = M.output_id(out, conn)
    id_of[conn] = id
    counts[id] = (counts[id] or 0) + 1
  end
  for conn, id in pairs(id_of) do
    if counts[id] > 1 then
      id_of[conn] = conn
    end
  end
  local ids = {}
  for _, conn in ipairs(M.sorted_connectors(outs)) do
    local id = id_of[conn]
    table.insert(ids, id)
    conn_of[id] = conn
  end
  return ids, id_of, conn_of
end

-- Connectors in display order: enabled outputs by x (then y),
-- disabled outputs last, ties broken by name.
function M.sorted_connectors(outs)
  local names = {}
  for name in pairs(outs) do
    table.insert(names, name)
  end
  table.sort(names, function(a, b)
    local oa, ob = outs[a], outs[b]
    local ea, eb = M.is_enabled(oa), M.is_enabled(ob)
    if ea ~= eb then
      return ea
    end
    if ea and eb then
      if oa.logical.x ~= ob.logical.x then
        return oa.logical.x < ob.logical.x
      end
      if oa.logical.y ~= ob.logical.y then
        return oa.logical.y < ob.logical.y
      end
    end
    return a < b
  end)
  return names
end

-- ---------------------------------------------------------------------------
-- Helper resolution
-- ---------------------------------------------------------------------------

local helper_path = nil -- nil = unresolved, false = not found, string = path
local helper_queue = {}

local function flush_queue()
  local q = helper_queue
  helper_queue = {}
  for _, cb in ipairs(q) do
    cb(helper_path or nil)
  end
end

-- Calls cb(path) with the resolved displays-helper binary, or cb(nil)
-- when it is not installed. Resolution order: the helper_path setting,
-- then a PATH lookup that also probes the prefixes a Noctalia session
-- PATH commonly lacks (Homebrew, ~/.local/bin).
function M.with_helper(cb)
  local configured = M.cfg("helper_path")
  if type(configured) == "string" and configured ~= "" then
    cb(noctalia.expandPath(configured))
    return
  end
  if helper_path ~= nil then
    cb(helper_path or nil)
    return
  end
  table.insert(helper_queue, cb)
  if #helper_queue > 1 then
    return -- resolution already in flight
  end
  noctalia.runAsync({
    "sh", "-c",
    "command -v displays-helper 2>/dev/null || for d in /home/linuxbrew/.linuxbrew/bin \"$HOME/.local/bin\" /usr/local/bin; do if [ -x \"$d/displays-helper\" ]; then echo \"$d/displays-helper\"; break; fi; done",
  }, function(result)
    local found = nil
    if result ~= nil and result.stdout ~= nil then
      local p = M.trim(result.stdout)
      if p ~= "" then
        found = p
      end
    end
    helper_path = found or false
    noctalia.state.set(M.KEY.helper_path, found or "")
    flush_queue()
  end)
end

-- Forget the cached resolution (panel "Recheck"). The next with_helper
-- re-probes and overwrites the published helper_path state.
function M.reset_helper()
  helper_path = nil
end

-- ---------------------------------------------------------------------------
-- Helper jobs (argv form throughout)
-- ---------------------------------------------------------------------------

function M.run_outputs(helper, done)
  noctalia.runAsync({ helper, "outputs" }, done)
end

-- tail is the argument list after "apply", e.g.
-- { "DP-5", "mode", "1920x1080@60.000" }. The first element is the
-- output's stable identity (or connector; the helper accepts both).
function M.run_apply(helper, tail, done)
  local argv = { helper, "apply" }
  for _, a in ipairs(tail) do
    table.insert(argv, a)
  end
  noctalia.runAsync(argv, done)
end

-- Persistence housekeeping in the helper: displays.kdl creation,
-- block migration out of the main config, include repair.
function M.run_ensure(helper, done)
  noctalia.runAsync({ helper, "ensure" }, done)
end

return M
