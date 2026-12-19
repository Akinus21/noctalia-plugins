--!nonstrict
-- Displays: bar widget.
-- Shows a monitor glyph and the number of enabled outputs; the
-- tooltip lists each output with its current mode. Data comes from
-- the outputs JSON the engine service publishes (state key below —
-- kept in sync with common.luau). Left click is bound to open the
-- control panel via widget.actions; onClick is the fallback.

local OUTPUTS_KEY = "outputs_json"

local function read_outputs()
  local raw = noctalia.state.get(OUTPUTS_KEY)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  local decoded = noctalia.json.decode(raw)
  if type(decoded) ~= "table" then
    return nil
  end
  return decoded
end

local function fmt_refresh(mhz)
  local whole = math.floor(mhz / 1000)
  local frac = math.floor(mhz) % 1000
  return string.format("%d.%03d", whole, frac)
end

local function render()
  barWidget.setGlyph("monitor")
  local outs = read_outputs()
  if outs == nil then
    barWidget.setText("")
    barWidget.setTooltip("Displays: reading outputs…")
    return
  end
  local names = {}
  for name in pairs(outs) do
    table.insert(names, name)
  end
  table.sort(names)
  local enabled = 0
  local lines = { "Displays" }
  for _, name in ipairs(names) do
    local out = outs[name]
    if out.logical ~= nil and out.current_mode ~= nil then
      enabled = enabled + 1
      local m = out.modes ~= nil and out.modes[out.current_mode + 1] or nil
      if m ~= nil then
        table.insert(lines, string.format(
          "%s: %dx%d@%s",
          name,
          math.floor(m.width + 0.5),
          math.floor(m.height + 0.5),
          fmt_refresh(m.refresh_rate)
        ))
      else
        table.insert(lines, name .. ": on")
      end
    else
      table.insert(lines, name .. ": off")
    end
  end
  if noctalia.getConfig("show_label") ~= false then
    barWidget.setText(enabled > 0 and tostring(enabled) or "")
  else
    barWidget.setText("")
  end
  barWidget.setTooltip(table.concat(lines, "\n"))
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("akinus/displays:control")
end

noctalia.state.watch(OUTPUTS_KEY, function()
  render()
end)

render()
