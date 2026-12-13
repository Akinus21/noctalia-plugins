--!nonstrict
-- Autofill (AF): pure search logic — result-id routing and the
-- unified merge + fuzzy ranking across connectors.
--
-- This module never touches the `noctalia` global: the fuzzy scorer
-- is injected, which keeps the whole module unit-testable outside
-- Noctalia (see tests/). Connector rows are plain tables:
--   { id, title, subtitle, badge, glyph, value? }
-- `value` is present only for sources whose payload is known at
-- search time (Linkding URLs, snippets). 1Password rows never carry
-- a value: the secret is fetched at pick time only.

local M = {}

-- Result ids encode their source so one onActivate can route the
-- resolve step: "op:<item-id>", "ld:<bookmark-id>", "snip:<key>".
function M.make_id(source, raw)
  return source .. ":" .. raw
end

-- Splits an id on its FIRST colon (raw ids may themselves contain
-- colons). Returns source, raw — or nil when there is no colon.
function M.parse_id(id)
  if type(id) ~= "string" then
    return nil
  end
  local pos = id:find(":", 1, true)
  if pos == nil then
    return nil
  end
  return id:sub(1, pos - 1), id:sub(pos + 1)
end

-- Ranks `rows` against `query` with fuzzy(pattern, text) ->
-- number|nil (noctalia.fuzzyScore in production, a test scorer under
-- test). Title matches win; a subtitle-only match is discounted.
-- An empty query keeps insertion order (connectors list in their
-- natural order). The input rows are not mutated; the returned rows
-- are shallow copies with `score` set.
function M.rank(query, rows, fuzzy)
  local out = {}
  if query == "" then
    for i, row in ipairs(rows) do
      local copy = {}
      for k, v in pairs(row) do
        copy[k] = v
      end
      copy.score = 100000 - i
      table.insert(out, copy)
    end
    return out
  end
  for _, row in ipairs(rows) do
    local score = fuzzy(query, row.title or "")
    if score == nil and row.subtitle ~= nil and row.subtitle ~= "" then
      local sub = fuzzy(query, row.subtitle)
      if sub ~= nil then
        score = sub * 0.6
      end
    end
    if score ~= nil then
      local copy = {}
      for k, v in pairs(row) do
        copy[k] = v
      end
      copy.score = score
      table.insert(out, copy)
    end
  end
  table.sort(out, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    return (a.title or "") < (b.title or "")
  end)
  return out
end

-- Concatenates per-source row lists into one, preserving source
-- order (callers pass buckets in display priority order).
function M.merge(buckets)
  local out = {}
  for _, bucket in ipairs(buckets) do
    for _, row in ipairs(bucket) do
      table.insert(out, row)
    end
  end
  return out
end

return M
