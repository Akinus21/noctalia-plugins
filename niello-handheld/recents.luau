--!nonstrict
-- Niello Handheld: Recents panel (library home Option C,
-- library-home-options.md, Gabriel's decision Dec 28, 2026).
--
-- One surface for the 90% case — "resume the game I was
-- playing": running titles first, then installed Steam games
-- and BoilR non-Steam shortcuts, most recently played first,
-- as artwork tiles with playtime. Guide tap keeps the stock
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
-- (common.new_nav). Tiles are laid out four across; each
-- tile is a ui.row with closure onClick — string specs with
-- arguments never fire (Dec 25, 2026); the spec string is
-- only the cursor's identity for the tile.

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()
local is_open = false

-- Four tiles across and three down fit the panel as clamped
-- to the 720-logical screen height (tile budget ~200 px):
-- running titles first, then most recently played.
local COLS = 4
local MAX_TILES = COLS * 3

local function entries()
  local rows = noctalia.state.get(KEY.library)
  if type(rows) ~= "table" then
    return {}
  end
  local out = {}
  for i, e in ipairs(rows) do
    if i > MAX_TILES then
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

local function entry_tile(e)
  local spec = spec_for(e)
  local current = nav.is_current(spec)
  local art
  if e.artwork ~= "" then
    art = ui.image({
      path = e.artwork,
      width = 88,
      height = 120,
      fit = "cover",
      radius = 8,
    })
  else
    art = ui.row({
      width = 88,
      height = 120,
      align = "center",
      justify = "center",
      fill = "surface_variant",
      radius = 8,
    }, {
      ui.glyph({
        name = e.kind == "steam" and "gamepad-2" or "app-window",
        size = 24,
        color = "on_surface_variant",
      }),
    })
  end

  local kids = { art }
  if e.running then
    table.insert(kids, ui.label({
      text = "RUNNING",
      fontSize = 10,
      color = "primary",
      maxWidth = 132,
      maxLines = 1,
    }))
  end
  table.insert(kids, ui.label({
    text = e.name,
    fontSize = 12,
    color = current and "primary" or "on_surface",
    wrap = true,
    maxWidth = 132,
    maxLines = 2,
  }))
  table.insert(kids, ui.label({
    text = e.meta,
    fontSize = 10,
    color = e.running and "primary" or "on_surface_variant",
    wrap = true,
    maxWidth = 132,
    maxLines = 2,
  }))

  return ui.row({
    width = 146,
    gap = 0,
    align = "start",
    justify = "center",
    padding = 5,
    fill = current and "surface_variant" or nil,
    radius = 8,
    onClick = function() onLaunch(e.id) end,
  }, {
    ui.column({ gap = 3, align = "center" }, kids),
  })
end

function render()
  local list = entries()
  local grid = {}
  for i, e in ipairs(list) do
    local line_idx = math.floor((i - 1) / COLS) + 1
    if grid[line_idx] == nil then
      grid[line_idx] = {}
    end
    table.insert(grid[line_idx], spec_for(e))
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
    local tiles = {}
    for i, e in ipairs(list) do
      table.insert(tiles, entry_tile(e))
      if #tiles == COLS or i == #list then
        table.insert(lines, ui.row({ gap = 8, align = "start" }, tiles))
        tiles = {}
      end
    end
  end
  panel.render(ui.column({ gap = 6, padding = 12 }, lines))
end

function onOpen(_context)
  is_open = true
  nav.reset()
  -- Fresh data for every open; the service also polls the
  -- library on its 60 s cadence.
  common.issue("panel_open", { panel = "recents", open = true })
  common.issue("library_refresh", {})
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "recents", open = false })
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
