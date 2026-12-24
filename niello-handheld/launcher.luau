--!nonstrict
-- Niello Handheld: gamepad-first launcher (spec 8.1, BUILD).
--
-- Full-screen tile grid. Sections mirror the shelves: Games, Apps,
-- System, plus Running (open windows in strip order, which doubles
-- as the task switcher). Tiles come from the engine service
-- (desktop entries); Running comes from `tongs windows`.
--
-- Gamepad model: D-pad and stick move a visible focus between
-- tiles; Noctalia panels receive pad input as keyboard navigation
-- in shell mode (Tongs maps D-pad to arrows, A to Return), so the
-- grid is built from real buttons in reading order and focus order
-- is grid order. A launches (or focuses, for Running tiles). B
-- closes the panel (Noctalia default). Search is a tile that
-- summons the OSK through the service; it is never required.
--
-- All colours are Noctalia theme tokens. Nothing is hardcoded.

local common = require("./common.luau")
local KEY = common.KEY

local function tiles()
  local t = noctalia.state.get(KEY.tiles)
  if type(t) == "table" then
    return t
  end
  return {}
end

local function windows()
  local w = noctalia.state.get(KEY.windows)
  if type(w) == "table" then
    return w
  end
  return {}
end

local function tile_button(tile)
  return ui.button({
    text = tile.name or tile.id,
    variant = "outline",
    controlSize = "lg",
    onClick = "onLaunch:" .. tile.id,
  })
end

local function section_row(title, items, make)
  if #items == 0 then
    return nil
  end
  local rows = {
    ui.label({ text = title, color = "primary" }),
  }
  -- Four tiles per row: at 150 percent scale on a 7 inch panel,
  -- four large tiles are the widest grid that stays thumbable.
  local row = {}
  for i, item in ipairs(items) do
    table.insert(row, make(item))
    if #row == 4 or i == #items then
      table.insert(rows, ui.row({ gap = 12, padding = 6 }, row))
      row = {}
    end
  end
  return ui.column({ gap = 6, padding = 8 }, rows)
end

local function build_tree()
  local all = tiles()
  local games, apps, system = {}, {}, {}
  for _, t in ipairs(all) do
    if t.section == "games" then
      table.insert(games, t)
    elseif t.section == "system" then
      table.insert(system, t)
    else
      table.insert(apps, t)
    end
  end
  local running = {}
  for _, w in ipairs(windows()) do
    table.insert(running, w)
  end

  local children = {}
  local function add(node)
    if node ~= nil then
      table.insert(children, node)
    end
  end
  add(section_row("Running", running, function(w)
    return ui.button({
      text = (w.title ~= "" and w.title) or w.app_id,
      variant = "outline",
      controlSize = "lg",
      onClick = "onFocus:" .. tostring(w.id),
    })
  end))
  add(section_row("Games", games, tile_button))
  add(section_row("Apps", apps, tile_button))
  add(section_row("System", system, tile_button))
  if #children == 0 then
    table.insert(children, ui.label({
      text = "No apps found yet. The engine is still scanning.",
      color = "on_surface_variant",
    }))
  end
  return ui.column({ gap = 10, padding = 12 }, children)
end

-- Panel entry points. Noctalia calls render() when the panel
-- opens; the tree must be handed to panel.render() (returning it
-- paints nothing). Watched state re-renders while open.
local is_open = false

function render()
  panel.render(build_tree())
end

function onOpen(_context)
  is_open = true
  render()
end

function onClose()
  is_open = false
end

function onLaunch(id)
  common.issue("launch", { id = id })
end

function onFocus(id)
  common.issue("focus", { id = tonumber(id) })
end

noctalia.state.watch(KEY.tiles, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.windows, function()
  if is_open then render() end
end)
