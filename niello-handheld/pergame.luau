--!nonstrict
-- Niello Handheld: per-game performance page (spec 6.8,
-- audit rows 5/6). One place for every per-game choice:
-- TDP (profile or custom watts), launch preset, and the
-- virtual gamepad target. The game list is the currently
-- focused app (from `tongs state`) merged with every app
-- that already has an override (from `tongs game list`).
-- All writes go through the engine service to the Tongs
-- CLI, which persists them in the 6.8 override table; this
-- panel never edits tongs.toml itself. A TDP choice applies
-- on the game's next focus (or immediately if it is focused
-- and refocused); the daemon restores the global TDP on
-- focus-out — see Tongs' plan_tdp_transition for the exact
-- restore semantics.
--
-- Navigation: same grid cursor as the quick panel
-- (common.new_nav); buttons with arguments use closure
-- onClick (string specs with arguments never fire).

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()
local sel_idx = 1

local TDP_PROFILES = {
  { value = "global", label = "Global" },
  { value = "silent", label = "Silent" },
  { value = "performance", label = "Performance" },
  { value = "turbo", label = "Turbo" },
  { value = "turbo-ac", label = "Turbo AC" },
}
local TDP_WATTS = { "10", "15", "20", "25", "30" }
local PRESETS = {
  { value = "none", label = "None" },
  { value = "battery", label = "Battery" },
  { value = "quality", label = "Quality" },
  { value = "force-gamescope", label = "Force GS" },
}
local TARGETS = {
  { value = "xbox", label = "Xbox" },
  { value = "dualsense", label = "DualSense" },
  { value = "none", label = "Default" },
}

-- The merged game list: focused app first (marked), then
-- override rows in the service's order, de-duplicated.
local function game_list()
  local out = {}
  local seen = {}
  local focused = common.state_str(KEY.focused_app)
  local rows = noctalia.state.get(KEY.games)
  local by_id = {}
  if type(rows) == "table" then
    for _, r in ipairs(rows) do
      by_id[r.app_id] = r
    end
  end
  if focused ~= "" then
    local r = by_id[focused] or { app_id = focused, tdp = "", preset = "", target = "" }
    table.insert(out, { app_id = focused, tdp = r.tdp, preset = r.preset, target = r.target, focused = true })
    seen[focused] = true
  end
  if type(rows) == "table" then
    for _, r in ipairs(rows) do
      if not seen[r.app_id] then
        table.insert(out, { app_id = r.app_id, tdp = r.tdp, preset = r.preset, target = r.target, focused = false })
        seen[r.app_id] = true
      end
    end
  end
  return out
end

local function selected()
  local games = game_list()
  if #games == 0 then
    return nil, games
  end
  if sel_idx > #games then sel_idx = #games end
  if sel_idx < 1 then sel_idx = 1 end
  return games[sel_idx], games
end

local function grid_for()
  local rows = {
    { "onGamePrev", "onGameNext" },
    {},
    {},
    {},
    {},
  }
  for _, p in ipairs(TDP_PROFILES) do
    table.insert(rows[2], "onTdp:" .. p.value)
  end
  for _, w in ipairs(TDP_WATTS) do
    table.insert(rows[3], "onTdp:" .. w)
  end
  for _, p in ipairs(PRESETS) do
    table.insert(rows[4], "onPreset:" .. p.value)
  end
  for _, t in ipairs(TARGETS) do
    table.insert(rows[5], "onTarget:" .. t.value)
  end
  return rows
end

local function choice_btn(spec, label, is_current, handler)
  return ui.button({
    text = label .. (is_current and " *" or ""),
    variant = nav.is_current(spec) and "primary"
      or (is_current and "default" or "outline"),
    controlSize = "md",
    onClick = handler,
  })
end

function render()
  local game, games = selected()
  nav.set_grid(grid_for())
  local lines = {
    ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
      ui.label({ text = "Per-game performance", color = "on_surface_variant" }),
    }),
  }
  if game == nil then
    table.insert(lines, ui.label({
      text = "No game focused and no per-game overrides yet. Focus a game, then open this page to set its TDP, launch preset and controller target.",
      color = "on_surface_variant", wrap = true, maxWidth = 560,
    }))
  else
    table.insert(lines, ui.row({ gap = 8, align = "center" }, {
      ui.button({
        text = "<",
        variant = nav.is_current("onGamePrev") and "primary" or "outline",
        onClick = function() onGamePrev() end,
      }),
      ui.label({
        text = game.app_id .. (game.focused and " (focused)" or "")
          .. "  " .. sel_idx .. "/" .. #games,
        color = "primary", wrap = true, maxWidth = 440,
      }),
      ui.button({
        text = ">",
        variant = nav.is_current("onGameNext") and "primary" or "outline",
        onClick = function() onGameNext() end,
      }),
    }))
    -- TDP row: profile chips. The stored value is the
    -- profile name, or "<w>W" for a custom wattage.
    local tdp_btns = {}
    for _, p in ipairs(TDP_PROFILES) do
      local v = p.value
      local cur = (v == "global" and game.tdp == "") or game.tdp == v
      table.insert(tdp_btns, choice_btn("onTdp:" .. v, p.label, cur,
        function() onTdp(v) end))
    end
    table.insert(lines, ui.label({ text = "TDP (applies on focus; global restored on focus-out)", color = "primary" }))
    table.insert(lines, ui.row({ gap = 8 }, tdp_btns))
    local watt_btns = {}
    for _, w in ipairs(TDP_WATTS) do
      local cur = game.tdp == (w .. "W")
      table.insert(watt_btns, choice_btn("onTdp:" .. w, w .. "W", cur,
        function() onTdp(w) end))
    end
    table.insert(lines, ui.row({ gap = 8 }, watt_btns))
    local preset_btns = {}
    for _, p in ipairs(PRESETS) do
      local v = p.value
      local cur = (v == "none" and game.preset == "") or game.preset == v
      table.insert(preset_btns, choice_btn("onPreset:" .. v, p.label, cur,
        function() onPreset(v) end))
    end
    table.insert(lines, ui.label({
      text = "Launch preset (used by tongs launch --app <id>)",
      color = "primary",
    }))
    table.insert(lines, ui.row({ gap = 8 }, preset_btns))
    local target_btns = {}
    for _, t in ipairs(TARGETS) do
      local v = t.value
      local cur = (v == "xbox" and (game.target == "" or game.target == "xbox"))
        or game.target == v
      table.insert(target_btns, choice_btn("onTarget:" .. v, t.label, cur,
        function() onTarget(v) end))
    end
    table.insert(lines, ui.label({ text = "Virtual controller target", color = "primary" }))
    table.insert(lines, ui.row({ gap = 8 }, target_btns))
  end
  local msg = common.state_str(KEY.game_msg)
  local err = common.state_str(KEY.last_error)
  table.insert(lines, ui.label({
    text = err ~= "" and ("Error: " .. err) or msg,
    color = err ~= "" and "destructive" or "on_surface_variant",
    wrap = true, maxWidth = 560,
  }))
  panel.render(ui.column({ gap = 10, padding = 12 }, lines))
end

local is_open = false

function onOpen(_context)
  is_open = true
  sel_idx = 1
  nav.reset()
  common.issue("panel_open", { panel = "pergame", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "pergame", open = false })
end

function onGamePrev()
  local _, games = selected()
  if #games > 0 then
    sel_idx = sel_idx - 1
    if sel_idx < 1 then sel_idx = #games end
  end
  render()
end

function onGameNext()
  local _, games = selected()
  if #games > 0 then
    sel_idx = sel_idx + 1
    if sel_idx > #games then sel_idx = 1 end
  end
  render()
end

function onTdp(value)
  local game = selected()
  if game ~= nil then
    common.issue("game_set", { app_id = game.app_id, field = "tdp", value = value })
  end
end

function onPreset(value)
  local game = selected()
  if game ~= nil then
    common.issue("game_set", { app_id = game.app_id, field = "preset", value = value })
  end
end

function onTarget(value)
  local game = selected()
  if game ~= nil then
    common.issue("game_set", { app_id = game.app_id, field = "target", value = value })
  end
end

local click_handlers = {
  onGamePrev = onGamePrev,
  onGameNext = onGameNext,
  onTdp = onTdp,
  onPreset = onPreset,
  onTarget = onTarget,
}

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

noctalia.state.watch(KEY.games, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.focused_app, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.game_msg, function()
  if is_open then render() end
end)
