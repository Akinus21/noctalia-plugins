--!nonstrict
-- Niello Startup Manager: helpers shared by the loader service and the
-- control panel. Each entry gets its own copy of this module; the files
-- on disk (startup_entries.toml / startup.sh / config.kdl) are the
-- shared truth, and the enabled-entry count is published through
-- noctalia.state for the bar widget.

local M = {}

M.ENTRY_COUNT_KEY = "entry_count"
M.SPAWN_LINE = 'spawn-at-startup "bash" "-c" "source /etc/profile && bash ~/.config/niri/startup.sh"'

function M.paths()
  local home = noctalia.expandPath("~")
  if home == nil or home == "" then
    home = "/var/home/gabriel"
  end
  return {
    script = home .. "/.config/niri/startup.sh",
    toml = home .. "/.config/niri/startup_entries.toml",
    kdl = home .. "/.config/niri/config.kdl",
  }
end

-- ----------------------------------------------------------------
-- File helpers
-- ----------------------------------------------------------------

local function read_file(path)
  return noctalia.readFile(path) or ""
end

local function write_file(path, content)
  if content == "" or content == nil then
    noctalia.removeFile(path)
  else
    noctalia.writeFile(path, content)
  end
end

M.read_file = read_file
M.write_file = write_file

-- ----------------------------------------------------------------
-- config.kdl management
-- ----------------------------------------------------------------

-- Returns true if config.kdl already contains the SPAWN_LINE.
function M.has_spawn_line(kdl_path)
  return read_file(kdl_path):find(M.SPAWN_LINE, 1, true) ~= nil
end

-- Ensures the SPAWN_LINE exists in config.kdl; returns true when it
-- was added. The line is appended at end of file: EOF is always top
-- level in KDL, so the line can never land inside a block. (The old
-- inserter placed it before the closing brace of the first block in
-- the file — when that block was `input { }`, the line made the whole
-- config invalid and niri rejected it.)
function M.ensure_spawn_line(kdl_path)
  local content = read_file(kdl_path)
  if content == "" then
    return false
  end
  if content:find(M.SPAWN_LINE, 1, true) ~= nil then
    return false
  end
  if content:sub(-1) ~= "\n" then
    content = content .. "\n"
  end
  write_file(kdl_path, content .. M.SPAWN_LINE .. "\n")
  return true
end

-- ----------------------------------------------------------------
-- startup_entries.toml persistence
-- ----------------------------------------------------------------

function M.save_entries_toml(toml_path, list)
  local lines = { "# startup_entries.toml — managed by Niello Startup Manager" }
  for _, e in ipairs(list) do
    local cmd_str = table.concat(e.cmd, " "):gsub('"', '\\"')
    table.insert(lines, "[[entry]]")
    table.insert(lines, 'cmd = "' .. cmd_str .. '"')
    table.insert(lines, "shell = " .. (e.shell and "true" or "false"))
    table.insert(lines, "enabled = " .. (e.enabled and "true" or "false"))
  end
  write_file(toml_path, table.concat(lines, "\n") .. "\n")
end

function M.load_entries_toml(toml_path)
  local content = read_file(toml_path)
  if content == nil or content == "" then
    return {}
  end

  local result = {}
  local current = nil

  for _, raw_line in ipairs(content:split("\n")) do
    local trimmed = raw_line:match("^%s*(.*)$")
    local stripped = trimmed:gsub("^%s+", "")
    local is_blank = (trimmed == "" or trimmed:find("^#"))

    if is_blank then
      if current then
        table.insert(result, current)
        current = nil
      end
    elseif stripped == "[[entry]]" then
      if current then
        table.insert(result, current)
      end
      current = { cmd = {}, shell = false, enabled = true }
    elseif current then
      local k = stripped:match("^([^%s=]+)")
      if k == "cmd" then
        local v = trimmed:gsub("^%s+", ""):gsub("^cmd%s*=%s*\"", ""):gsub("\"%s*$", ""):gsub('\\"', '"')
        for w in v:gmatch("%S+") do table.insert(current.cmd, w) end
      elseif k == "shell" then
        current.shell = trimmed:match("true") ~= nil
      elseif k == "enabled" then
        current.enabled = trimmed:match("true") ~= nil
      end
    end
  end

  -- Flush final entry
  if current and #current.cmd > 0 then
    table.insert(result, current)
  end

  return result
end

-- ----------------------------------------------------------------
-- startup.sh generation
-- ----------------------------------------------------------------

function M.sh_content(list)
  local lines = {
    "#!/bin/bash",
    "# startup.sh — managed by Niello Startup Manager",
    "# Edit entries via the Noctalia panel, not by hand.",
    "",
  }
  for _, e in ipairs(list) do
    if not e.enabled then
      table.insert(lines, "# " .. table.concat(e.cmd, " "))
    else
      table.insert(lines, table.concat(e.cmd, " "))
    end
  end
  return table.concat(lines, "\n") .. "\n"
end

function M.save_entries_sh(script_path, list)
  write_file(script_path, M.sh_content(list))
end

-- Rewrite startup.sh only when its content drifted from the entries.
function M.sync_entries_sh(script_path, list)
  if read_file(script_path) ~= M.sh_content(list) then
    M.save_entries_sh(script_path, list)
  end
end

function M.save_entries(paths, list)
  M.save_entries_toml(paths.toml, list)
  M.save_entries_sh(paths.script, list)
end

function M.load_entries(paths)
  return M.load_entries_toml(paths.toml)
end

-- ----------------------------------------------------------------
-- niri reload (async — noctalia.runSync does not exist in the v5
-- runtime; calling it was the panel's "attempt to call a nil value")
-- ----------------------------------------------------------------

function M.reload_niri()
  noctalia.runAsync({ "niri", "msg", "action", "load-config-file" }, function()
  end)
end

-- ----------------------------------------------------------------
-- Count + full initialization
-- ----------------------------------------------------------------

function M.enabled_count(list)
  local count = 0
  for _, e in ipairs(list) do
    if e.enabled then
      count = count + 1
    end
  end
  return count
end

function M.publish_count(list)
  noctalia.state.set(M.ENTRY_COUNT_KEY, M.enabled_count(list))
end

-- Startup initialization, run by the loader service at shell start and
-- (idempotently) by the panel on open:
--   1. load the entries from startup_entries.toml
--   2. keep startup.sh in sync with them (creating both files on a
--      truly first run, never clobbering a hand-kept startup.sh that
--      has no toml beside it)
--   3. guarantee the niri spawn-at-startup line exists (top level) so
--      niri executes startup.sh at session start; reload niri when the
--      line had to be added
--   4. publish the enabled-entry count for the widget
-- Returns the entries and whether the spawn line was added.
function M.initialize()
  local paths = M.paths()
  local entries = M.load_entries(paths)

  local toml_exists = noctalia.fileExists(paths.toml)
  local sh_exists = noctalia.fileExists(paths.script)
  if toml_exists then
    M.sync_entries_sh(paths.script, entries)
  elseif not sh_exists then
    M.save_entries(paths, entries)
  end

  local added = false
  if noctalia.fileExists(paths.kdl) then
    added = M.ensure_spawn_line(paths.kdl)
    if added then
      M.reload_niri()
    end
  end

  M.publish_count(entries)
  return entries, added
end

return M
