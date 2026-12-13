--!nonstrict
-- Autofill (AF): the /af launcher provider.
--
-- One unified fuzzy search across every enabled connector
-- (snippets, 1Password, Linkding): the user types behind /af and
-- matches from all sources merge into a single ranked list — no
-- per-connector sub-prompts. Results publish progressively: local
-- sources answer immediately, network/subprocess sources re-publish
-- the merged list when they land (setResults echoes the query, so
-- late answers map to the query they belong to).
--
-- Picking a result copies its value to the clipboard via
-- common.insert (which also schedules the auto-clear and the
-- optional auto-paste). 1Password values are fetched at pick time
-- only; Linkding and snippet values are known at search time and
-- ride along in memory — never on disk, never logged.

local common = require("./common.luau")
local core = require("./core.luau")
local op = require("./connectors/op.luau")
local linkding = require("./connectors/linkding.luau")
local snippets = require("./connectors/snippets.luau")

-- Values for results whose payload is known at search time,
-- keyed by result id. In-memory only, this VM only.
local values = {}

-- Per-query state. `generation` invalidates callbacks from
-- superseded queries.
local generation = 0
local buckets = {} -- source name -> rows (normal results)
local specials = {} -- source name -> rows (status/guidance rows)
local SOURCE_ORDER = { "snippets", "op", "linkding" }

local function publish(query)
  local ordered = {}
  for _, name in ipairs(SOURCE_ORDER) do
    if buckets[name] ~= nil then
      table.insert(ordered, buckets[name])
    end
  end
  local ranked = core.rank(query, core.merge(ordered), noctalia.fuzzyScore)

  local results = {}
  local max = common.cfg("max_results")
  if type(max) ~= "number" or max < 1 then
    max = 30
  end
  for _, row in ipairs(ranked) do
    if #results >= max then
      break
    end
    if row.value ~= nil then
      values[row.id] = row.value
    end
    -- Publish a value-free copy: the host needs display fields only.
    table.insert(results, {
      id = row.id,
      title = row.title,
      subtitle = row.subtitle,
      glyph = row.glyph,
      badge = row.badge,
      score = row.score,
    })
  end
  -- Guidance rows (locked vault, missing token, ...) always show,
  -- below the real matches.
  for _, name in ipairs(SOURCE_ORDER) do
    local rows = specials[name]
    if rows ~= nil then
      for _, row in ipairs(rows) do
        table.insert(results, {
          id = row.id,
          title = row.title,
          subtitle = row.subtitle,
          glyph = row.glyph,
          badge = row.badge,
        })
      end
    end
  end
  if #results == 0 and query == "" then
    table.insert(results, {
      id = "af:hint",
      title = "Type to search 1Password, Linkding, and snippets",
      glyph = "key",
    })
  end
  launcher.setResults(query, results)
end

function onQuery(text)
  local query = common.trim(text or "")
  generation = generation + 1
  local gen = generation
  buckets = {}
  specials = {}

  local function collect(source)
    return function(rows, err)
      if gen ~= generation then
        return -- a newer query owns the launcher now
      end
      if rows ~= nil then
        buckets[source] = rows
      elseif err == "locked" and source == "op" then
        specials[source] = { {
          id = "af:locked",
          title = "1Password is locked",
          subtitle = "Unlock 1Password, then search again",
          glyph = "lock",
          badge = "1Password",
        } }
      elseif err == "no-token" and source == "linkding" then
        specials[source] = { {
          id = "af:notoken",
          title = "Linkding token not configured",
          subtitle = "Put the API token in the token file (see the plugin README)",
          glyph = "bookmark",
          badge = "Linkding",
        } }
      elseif err == "needs-helper" and source == "snippets" then
        specials[source] = { {
          id = "af:needs-helper",
          title = "Snippets need the af-helper companion",
          subtitle = "Install af-helper or provide snippets.json instead of snippets.toml",
          glyph = "note",
          badge = "Snippets",
        } }
      elseif err ~= nil and err ~= "unconfigured" then
        noctalia.log("autofill: " .. source .. " search failed (" .. tostring(err) .. ")")
      end
      publish(query)
    end
  end

  if common.cfg("enable_snippets") == true then
    snippets.search(collect("snippets"))
  end
  if common.cfg("enable_op") == true then
    op.search(collect("op"))
  end
  if common.cfg("enable_linkding") == true then
    linkding.search(query, collect("linkding"))
  end
  -- When every source is disabled, still answer the query.
  if common.cfg("enable_snippets") ~= true
    and common.cfg("enable_op") ~= true
    and common.cfg("enable_linkding") ~= true then
    publish(query)
  end
end

function onActivate(id)
  local source, raw = core.parse_id(id)
  if source == nil then
    return
  end

  if source == "af" then
    if raw == "locked" then
      noctalia.notifyError("Autofill", "1Password is locked. Unlock it, then try /af again.")
    elseif raw == "notoken" then
      noctalia.notifyError("Autofill", "No Linkding token file found. See the plugin README for where it goes.")
    elseif raw == "needs-helper" then
      noctalia.notifyError("Autofill", "snippets.toml needs the af-helper companion binary, or provide snippets.json.")
    end
    return
  end

  if source == "op" then
    -- The only place a secret is ever fetched: the picked item,
    -- at pick time, straight to the clipboard.
    op.resolve(raw, function(value)
      if value == nil then
        noctalia.notifyError("Autofill", "Could not fetch that item from 1Password.")
        return
      end
      if not common.insert(value) then
        noctalia.notifyError("Autofill", "Clipboard copy failed.")
      end
    end)
    return
  end

  -- Linkding and snippets: value was captured at search time.
  local value = values[id]
  if value == nil then
    noctalia.notifyError("Autofill", "That result is no longer available. Search again.")
    return
  end
  if not common.insert(value) then
    noctalia.notifyError("Autofill", "Clipboard copy failed.")
  end
end
