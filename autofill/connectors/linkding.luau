--!nonstrict
-- Autofill (AF): Linkding bookmarks connector.
--
-- Server-side search through the Linkding REST API
-- (GET /api/bookmarks/?q=...), authorized with the API token read
-- from a 0600 file (see common.linkding_token). The picked
-- bookmark's payload is its URL, known at search time, so rows
-- carry `value` and activation needs no second request.

local common = require("../common.luau")

local M = {}

-- Parses a Linkding /api/bookmarks/ response body into rows.
-- Returns nil on malformed output.
function M.parse_response(body)
  if type(body) ~= "string" or body == "" then
    return nil
  end
  local decoded = noctalia.json.decode(body)
  if type(decoded) ~= "table" or type(decoded.results) ~= "table" then
    return nil
  end
  local rows = {}
  for _, entry in ipairs(decoded.results) do
    if type(entry) == "table" and entry.url ~= nil and entry.url ~= "" then
      local title = entry.title
      if type(title) ~= "string" or title == "" then
        title = entry.url
      end
      local subtitle = entry.url
      if type(entry.description) == "string" and entry.description ~= "" then
        subtitle = subtitle .. " · " .. entry.description
      end
      table.insert(rows, {
        id = "ld:" .. tostring(entry.id),
        title = title,
        subtitle = subtitle,
        badge = "Linkding",
        glyph = "bookmark",
        value = entry.url,
      })
    end
  end
  return rows
end

-- search(query, done): done(rows) on success; done(nil, "no-token")
-- when no token file is readable; done(nil, "error") on HTTP or
-- parse failure.
function M.search(query, done)
  local token = common.linkding_token()
  if token == nil then
    done(nil, "no-token")
    return
  end
  local base = common.cfg("linkding_url")
  if type(base) ~= "string" or base == "" then
    base = "https://links.akinus21.com"
  end
  base = (base:gsub("/+$", ""))
  local url = base
    .. "/api/bookmarks/?limit=20&q="
    .. noctalia.string.urlEncode(query or "")
  noctalia.http({
    url = url,
    method = "GET",
    headers = {
      "Authorization: Token " .. token,
      "Accept: application/json",
    },
  }, function(res)
    if res == nil or res.ok ~= true or res.status ~= 200 then
      done(nil, "error")
      return
    end
    local rows = M.parse_response(res.body)
    if rows == nil then
      done(nil, "error")
      return
    end
    done(rows)
  end)
end

return M
