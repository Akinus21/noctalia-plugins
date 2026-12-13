--!nonstrict
-- Autofill (AF): 1Password connector.
--
-- Iron's autofill rules, unchanged:
--   * Listing is metadata only (title, username, URL) — the list
--     call never requests a secret field.
--   * Metadata is cached in memory for at most 5 minutes.
--   * A secret is fetched only for the single item the user picked,
--     used to fill the clipboard, and dropped — never written to
--     disk, never logged.
--   * A locked vault fails closed with an "unlock" row.
--
-- The CLI is Gabriel's op-iron wrapper (the 1Password CLI inside the
-- cli distrobox, where the desktop-app session lives).

local common = require("../common.luau")

local M = {}

local TTL_MS = 5 * 60 * 1000
local cache = { items = nil, fetched_ms = 0 }

local function op_path()
  local p = common.cfg("op_path")
  if type(p) ~= "string" or p == "" then
    p = "~/.local/bin/op-iron"
  end
  return noctalia.expandPath(p)
end

-- Parses `op item list --format json` output into plain item
-- tables: { raw_id, title, username, url }. Secret-free by
-- construction: only the fields below are read. Returns nil on
-- malformed output.
function M.parse_list(stdout)
  if type(stdout) ~= "string" or stdout == "" then
    return nil
  end
  local decoded = noctalia.json.decode(stdout)
  if type(decoded) ~= "table" then
    return nil
  end
  local items = {}
  for _, entry in ipairs(decoded) do
    if type(entry) == "table" and entry.id ~= nil then
      local url = ""
      if type(entry.urls) == "table" and type(entry.urls[1]) == "table" then
        url = entry.urls[1].href or ""
      end
      table.insert(items, {
        raw_id = tostring(entry.id),
        title = entry.title or "",
        username = entry.additional_information or "",
        url = url,
      })
    end
  end
  return items
end

local function item_to_row(item)
  local subtitle = item.username or ""
  if item.url ~= nil and item.url ~= "" then
    if subtitle ~= "" then
      subtitle = subtitle .. " · "
    end
    subtitle = subtitle .. item.url
  end
  return {
    id = "op:" .. item.raw_id,
    title = item.title,
    subtitle = subtitle,
    badge = "1Password",
    glyph = "key",
  }
end

-- Heuristic locked-vault detection from op's stderr.
local function looks_locked(result)
  local err = (result and result.stderr) or ""
  err = err:lower()
  return err:find("not signed in", 1, true) ~= nil
    or err:find("no account", 1, true) ~= nil
    or err:find("sign in", 1, true) ~= nil
    or err:find("locked", 1, true) ~= nil
end

-- search(done): done(rows) on success; done(nil, "locked") when the
-- vault is locked; done(nil, "error") on any other failure. The
-- callback may fire synchronously (fresh cache) or asynchronously.
function M.search(done)
  local now = noctalia.nowMs()
  if cache.items ~= nil and (now - cache.fetched_ms) < TTL_MS then
    local rows = {}
    for _, item in ipairs(cache.items) do
      table.insert(rows, item_to_row(item))
    end
    done(rows)
    return
  end
  noctalia.runAsync({ op_path(), "item", "list", "--format", "json" }, function(result)
    if result == nil or result.exitCode ~= 0 then
      if looks_locked(result) then
        done(nil, "locked")
      else
        done(nil, "error")
      end
      return
    end
    local items = M.parse_list(result.stdout)
    if items == nil then
      done(nil, "error")
      return
    end
    cache.items = items
    cache.fetched_ms = noctalia.nowMs()
    local rows = {}
    for _, item in ipairs(items) do
      table.insert(rows, item_to_row(item))
    end
    done(rows)
  end)
end

-- resolve(raw_id, done): fetches the picked item's password, or its
-- one-time code when the item has no password field. done(value) on
-- success, done(nil) on failure. The value is passed straight to
-- the clipboard insert and never stored.
function M.resolve(raw_id, done)
  noctalia.runAsync(
    { op_path(), "item", "get", raw_id, "--fields", "password" },
    function(result)
      local value = ""
      if result ~= nil and result.exitCode == 0 then
        value = common.trim(result.stdout)
      end
      if value ~= "" then
        done(value)
        return
      end
      noctalia.runAsync({ op_path(), "item", "get", raw_id, "--otp" }, function(otp_result)
        local otp = ""
        if otp_result ~= nil and otp_result.exitCode == 0 then
          otp = common.trim(otp_result.stdout)
        end
        if otp ~= "" then
          done(otp)
        else
          done(nil)
        end
      end)
    end
  )
end

-- Test hook: forget the cached metadata (used by the test harness;
-- harmless in production).
function M._reset_cache()
  cache.items = nil
  cache.fetched_ms = 0
end

return M
