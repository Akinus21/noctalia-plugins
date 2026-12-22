--!nonstrict
-- Displays: identify overlay.
--
-- A [[layer]] entry shown by the engine service when the panel's
-- Identify button is pressed. One instance runs per output
-- (output = "all"); each instance draws the number the control
-- panel's tab order assigns to its own output, so the screens can be
-- matched to the panel tabs at a glance. Clicking anywhere hides the
-- overlay on every output; the service also hides it after a few
-- seconds.

local common = require("./common.luau")
local KEY = common.KEY

local function render()
  local conn = layer.outputName()
  local number = nil
  local raw = noctalia.state.get(KEY.outputs_json)
  if conn ~= nil and type(raw) == "string" and raw ~= "" then
    local outs = noctalia.json.decode(raw)
    if type(outs) == "table" then
      for i, name in ipairs(common.sorted_connectors(outs)) do
        if name == conn then
          number = i
          break
        end
      end
    end
  end

  local children = {}
  if number ~= nil then
    children = {
      ui.label({
        text = tostring(number),
        fontSize = 200,
        fontWeight = "bold",
        color = "on_surface",
      }),
      ui.label({
        text = conn,
        fontSize = 28,
        color = "on_surface",
      }),
      ui.label({
        text = "Click to dismiss",
        fontSize = 14,
        color = "on_surface_variant",
      }),
    }
  end

  layer.render(ui.column({
    fill = "#000000b3",
    flexGrow = 1,
    align = "center",
    justify = "center",
    gap = 12,
    onClick = function()
      noctalia.layer.hide("identify")
    end,
  }, children))
end

-- The outputs can change while the overlay is up; keep the number
-- in sync with the panel's ordering.
noctalia.state.watch(KEY.outputs_json, function()
  render()
end)

render()
