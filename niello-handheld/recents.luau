--!nonstrict
-- Niello Handheld: Recents panel (library home Option C,
-- library-home-options.md, Gabriel's decision Dec 28, 2026).
--
-- One surface for the 90% case — "resume the game I was
-- playing": running titles first, then installed Steam games
-- and BoilR non-Steam shortcuts, most recently played first,
-- with capsule artwork and playtime. Guide keeps the stock
-- launcher (Gabriel's Dec 24, 2026 decision); this panel is
-- reached from the quick settings Games button or by holding
-- Guide (Tongs' tap/hold split).
--
-- All parsing lives in Tongs (`tongs library list`, the
-- paper's Q2 ruling); the service publishes rows and this
-- panel only renders them. Launch goes back through the
-- service to `tongs library launch <id>`; the daemon's focus
-- machinery applies the per-game TDP / preset / target when
-- the game's window appears, as for any launch.
--
-- Navigation: same grid cursor as the other panels
-- (common.new_nav). Rows are ui.row with closure onClick —
-- string specs with arguments never fire (Dec 25, 2026);
-- the spec string is only the cursor's identity for the row.

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()
local is_open = false

-- Rows that fit the 800 px panel under the header; recency
-- order means the tail beyond this is stale by construction.
local MAX_ROWS = 12

local function entries()
  local rows = noctalia.state.get(KEY.library)
  if type(rows) ~= "table" then
    return {}
  end
  local out = {}
  for i, e in ipairs(rows) do
    if i > MAX_ROWS then
      break
    end
    table.insert(out, e)
  end
  return out
end

local function spec_for(e)
  return "onLaunch:" .. e.id
end

function onLaunch(id)
  common.issue("library_launch", { id = id })
end

local click_handlers = { onLaunch = onLaunch }

local function entry_row(e)
  local spec = spec_for(e)
  local current = nav.is_current(spec)
  local kids = {}
  if e.artwork ~= "" then
    table.insert(kids, ui.image({
      path = e.artwork,
      width = 40,
      height = 60,
      fit = "cover",
      radius = 6,
    }))
  else
    table.insert(kids, ui.row({
      width = 40,
      height = 60,
      align = "center",
      justify = "center",
      fill = "surface_variant",
      radius = 6,
    }, {
      ui.glyph({
        name = e.kind == "steam" and "gamepad-2" or "app-window",
        size = 18,
        color = "on_surface_variant",
      }),
    }))
  end
  table.insert(kids, ui.column({ gap = 2 }, {
    ui.label({
      text = e.name,
      fontSize = 15,
      color = current and "primary" or "on_surface",
      maxWidth = 520,
      maxLines = 1,
    }),
    ui.label({
      text = e.meta,
      fontSize = 12,
      color = e.running and "primary" or "on_surface_variant",
    }),
  }))
  return ui.row({
    gap = 10,
    align = "center",
    padding = 8,
    fill = current and "surface_variant" or nil,
    radius = 8,
    onClick = function() onLaunch(e.id) end,
  }, kids)
end

function render()
  local list = entries()
  local grid = {}
  for _, e in ipairs(list) do
    table.insert(grid, { spec_for(e) })
  end
  nav.set_grid(grid)

  local lines = {
    ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "history", size = 18, color = "primary" }),
      ui.label({ text = "Recent games", color = "on_surface_variant" }),
    }),
  }
  if #list == 0 then
    table.insert(lines, ui.label({
      text = "No games found yet. Titles you play on Steam, and shortcuts added to Steam, will appear here most-recently-played first.",
      color = "on_surface_variant",
      wrap = true,
      maxWidth = 560,
    }))
  else
    local shown_running_header = false
    local shown_recent_header = false
    for _, e in ipairs(list) do
      if e.running then
        -- Running entries sort first (Tongs); one header
        -- above the group is enough.
        if not shown_running_header then
          shown_running_header = true
          table.insert(lines, ui.label({
            text = "Running",
            fontSize = 12,
            color = "primary",
          }))
        end
      elseif not shown_recent_header then
        shown_recent_header = true
        local any_running = false
        for _, x in ipairs(list) do
          if x.running then
            any_running = true
            break
          end
        end
        if any_running then
          table.insert(lines, ui.label({
            text = "Recent",
            fontSize = 12,
            color = "on_surface_variant",
          }))
        end
      end
      table.insert(lines, entry_row(e))
    end
  end
  panel.render(ui.column({ gap = 8, padding = 12 }, lines))
end

function onOpen(_context)
  is_open = true
  nav.reset()
  -- Fresh data for every open; the service also polls the
  -- library on its 60 s cadence.
  common.issue("library_refresh", {})
  render()
end

function onClose()
  is_open = false
end

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

noctalia.state.watch(KEY.library, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.library_msg, function()
  if is_open then render() end
end)
