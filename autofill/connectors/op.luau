--!nonstrict
-- Autofill (AF): 1Password connector.
--
-- Iron's autofill rules, unchanged:
--   * Listing is metadata only (title, username, URL) — the list
--     call never requests a secret field.
--   * Metadata is cached for at most 5 minutes.
--   * A secret is fetched only for the single item the user picked,
--     used to fill the clipboard, and dropped — never written to
--     disk, never logged.
--   * A locked vault fails closed with an "unlock" row.
--
-- The cache lives in two places:
--   * in memory, per entry VM (fast path for repeated searches), and
--   * in noctalia.state as a JSON string + timestamp, shared across
--     entries. The clipboard-guard service keeps the shared copy
--     warm (see M.warm and service.luau), so the launcher's first
--     search of a session usually finds fresh metadata already
--     there and makes no `op` call of its own — each fresh list
--     call is what pops the 1Password auth prompt. The shared copy
--     is metadata only, exactly what parse_list produces; it never
--     contains a secret, because the list path never sees one.
--
-- The CLI is Gabriel's op-iron wrapper (the 1Password CLI inside the
-- cli distrobox, where the desktop-app session lives).

local common = require("../common.luau")
local KEY = common.KEY

local M = {}

local TTL_MS = 5 * 60 * 1000
-- The warmer refreshes once the shared cache is this old — one
-- minute before it would expire, so a refresh lands while the old
-- copy is still valid for searches. Together with the freshness
-- gate in M.warm this bounds warming to at most one `op item list`
-- call per cache lifetime.
local REFRESH_AFTER_MS = TTL_MS - 60 * 1000
-- After a failed warm attempt (locked vault, op error) the service
-- waits this long before trying again: a locked vault must not turn
-- the warmer into an auth-prompt generator.
local FAILURE_BACKOFF_MS = 15 * 60 * 1000

M.TTL_MS = TTL_MS
M.REFRESH_AFTER_MS = REFRESH_AFTER_MS
M.FAILURE_BACKOFF_MS = FAILURE_BACKOFF_MS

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

-- ---------------------------------------------------------------------------
-- Shared metadata cache (noctalia.state)
-- ---------------------------------------------------------------------------

local function shared_fetched_ms()
  local fetched = noctalia.state.get(KEY.op_items_fetched_ms)
  if type(fetched) == "number" and fetched > 0 then
    return fetched
  end
  return nil
end

-- Returns the shared items and their fetch time, or nil when no
-- usable shared cache exists. The payload is the parse_list shape —
-- metadata only, by construction.
local function read_shared()
  local fetched = shared_fetched_ms()
  if fetched == nil then
    return nil
  end
  local payload = noctalia.state.get(KEY.op_items_json)
  if type(payload) ~= "string" or payload == "" then
    return nil
  end
  local items = noctalia.json.decode(payload)
  if type(items) ~= "table" then
    return nil
  end
  return items, fetched
end

-- Stores freshly fetched metadata in both cache layers. Only ever
-- called with parse_list output, so the JSON written to the shared
-- channel is metadata only — the list path never holds a secret.
local function store_cache(items)
  local now = noctalia.nowMs()
  cache.items = items
  cache.fetched_ms = now
  noctalia.state.set(KEY.op_items_json, noctalia.json.encode(items))
  noctalia.state.set(KEY.op_items_fetched_ms, now)
end

local function rows_of(items)
  local rows = {}
  for _, item in ipairs(items) do
    table.insert(rows, item_to_row(item))
  end
  return rows
end

-- One `op item list` call. done(items) on success (both cache
-- layers updated); done(nil, "locked") when the vault is locked;
-- done(nil, "error") on any other failure (caches left untouched).
local function fetch_metadata(done)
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
    store_cache(items)
    done(items)
  end)
end

-- search(done): done(rows) on success; done(nil, "locked") when the
-- vault is locked; done(nil, "error") on any other failure. The
-- callback may fire synchronously (fresh cache) or asynchronously.
function M.search(done)
  local now = noctalia.nowMs()
  if cache.items ~= nil and (now - cache.fetched_ms) < TTL_MS then
    done(rows_of(cache.items))
    return
  end
  local shared, fetched = read_shared()
  if shared ~= nil and (now - fetched) < TTL_MS then
    cache.items = shared
    cache.fetched_ms = fetched
    done(rows_of(shared))
    return
  end
  fetch_metadata(function(items, err)
    if items == nil then
      done(nil, err)
      return
    end
    done(rows_of(items))
  end)
end

-- warm(done): one cache-warming attempt, driven by the guard
-- service. done("fresh") when the shared cache is still inside the
-- refresh window — no `op` call is made, which is what bounds
-- warming to at most one list call per cache lifetime. Otherwise
-- one fetch is attempted: done("ok") on success, done("locked") or
-- done("error") on failure (the previous cache, if any, is left
-- untouched). The warmer never resolves items, so it never fetches
-- a secret.
function M.warm(done)
  local fetched = shared_fetched_ms()
  if fetched ~= nil and (noctalia.nowMs() - fetched) < REFRESH_AFTER_MS then
    done("fresh")
    return
  end
  fetch_metadata(function(items, err)
    if items == nil then
      done(err)
    else
      done("ok")
    end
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

-- Test hooks: forget cached metadata (used by the test harness;
-- harmless in production). _reset_cache clears both layers;
-- _drop_memory_cache clears only this VM's copy, simulating a
-- cold launcher entry reading the shared cache.
function M._reset_cache()
  cache.items = nil
  cache.fetched_ms = 0
  noctalia.state.set(KEY.op_items_json, "")
  noctalia.state.set(KEY.op_items_fetched_ms, 0)
end

function M._drop_memory_cache()
  cache.items = nil
  cache.fetched_ms = 0
end

return M
