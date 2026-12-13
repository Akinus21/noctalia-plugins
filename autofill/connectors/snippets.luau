--!nonstrict
-- Autofill (AF): snippets vault connector.
--
-- The vault is the designated snippets notebook inside the notes
-- repo clone: a folder holding snippets.toml (canonical; the notes
-- app maintains it) or snippets.json (same schema, readable without
-- the helper). Only NON-SECRET snippets live here — email addresses,
-- phone numbers, boilerplate text. Passwords stay in 1Password.
--
-- TOML parsing is delegated to the af-helper Rust companion (Luau
-- has no TOML parser): `af-helper snippets --file <path>` prints
-- the snippets as JSON. Results are cached against the file's
-- mtime, so the helper runs at most once per file change, not per
-- keystroke.

local common = require("../common.luau")

local M = {}

local cache = { stamp = nil, rows = nil }

local function snippets_dir()
  local dir = common.cfg("snippets_dir")
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  return noctalia.expandPath(dir)
end

-- Resolves the af-helper binary: the helper_path setting when set,
-- else "af-helper" when it is on PATH. Returns nil when neither.
local function helper_cmd()
  local configured = common.cfg("helper_path")
  if type(configured) == "string" and configured ~= "" then
    return noctalia.expandPath(configured)
  end
  if noctalia.commandExists("af-helper") then
    return "af-helper"
  end
  return nil
end

-- Turns parsed snippet tables into launcher rows.
function M.rows_from_items(items)
  local rows = {}
  if type(items) ~= "table" then
    return rows
  end
  for _, item in ipairs(items) do
    if type(item) == "table" and item.key ~= nil and item.value ~= nil then
      local subtitle = "Snippet"
      if type(item.tags) == "table" and #item.tags > 0 then
        subtitle = table.concat(item.tags, ", ")
      end
      table.insert(rows, {
        id = "snip:" .. tostring(item.key),
        title = item.title or tostring(item.key),
        subtitle = subtitle,
        badge = "Snippets",
        glyph = "note",
        value = item.value,
      })
    end
  end
  return rows
end

-- Parses the JSON array printed by af-helper (or stored in
-- snippets.json) into rows. Returns nil on malformed input.
function M.parse_json(text)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local decoded = noctalia.json.decode(text)
  if type(decoded) ~= "table" then
    return nil
  end
  return M.rows_from_items(decoded)
end

local function file_stamp(path)
  local info = noctalia.fileInfo(path)
  if info == nil then
    return nil
  end
  return tostring(info.mtime) .. ":" .. tostring(info.size)
end

-- search(done): done(rows) on success (possibly empty);
-- done(nil, "unconfigured") when no snippets folder is set;
-- done(nil, "needs-helper") when only snippets.toml exists and no
-- af-helper is available; done(nil, "error") on parse failure.
function M.search(done)
  local dir = snippets_dir()
  if dir == nil then
    done(nil, "unconfigured")
    return
  end
  local toml_path = dir .. "/snippets.toml"
  local json_path = dir .. "/snippets.json"
  local toml_stamp = file_stamp(toml_path)
  local json_stamp = file_stamp(json_path)
  local stamp = "toml=" .. tostring(toml_stamp) .. ";json=" .. tostring(json_stamp)

  if cache.rows ~= nil and cache.stamp == stamp then
    done(cache.rows)
    return
  end

  local function finish(rows)
    cache.stamp = stamp
    cache.rows = rows
    done(rows)
  end

  -- snippets.toml is canonical when it exists and the helper can
  -- read it; snippets.json is the no-helper fallback.
  if toml_stamp ~= nil then
    local helper = helper_cmd()
    if helper ~= nil then
      noctalia.runAsync({ helper, "snippets", "--file", toml_path }, function(result)
        if result == nil or result.exitCode ~= 0 then
          done(nil, "error")
          return
        end
        local rows = M.parse_json(result.stdout)
        if rows == nil then
          done(nil, "error")
          return
        end
        finish(rows)
      end)
      return
    end
  end

  if json_stamp ~= nil then
    local rows = M.parse_json(noctalia.readFile(json_path))
    if rows == nil then
      done(nil, "error")
      return
    end
    finish(rows)
    return
  end

  if toml_stamp ~= nil then
    done(nil, "needs-helper")
    return
  end

  -- Neither file exists yet: an empty (but configured) vault.
  finish({})
end

-- Test hook.
function M._reset_cache()
  cache.stamp = nil
  cache.rows = nil
end

return M
