--!nonstrict
-- Niello Handheld: profile switcher (per-app pad profiles,
-- proposal Dec 29, 2026, Phase 2). The panel is a SWITCHER
-- only — full profile editing lives in the Billet editor
-- app. Three distinct actions, in the proposal's words:
--
--   Switch now                      — hold a profile for the
--                                     focused app until focus
--                                     moves (temporary).
--   Use this profile for THIS app   — associate it: the app
--                                     gets it on every focus.
--   Create a new profile for
--   this app                        — a copy of the profile
--                                     the app is using now,
--                                     named after the app,
--                                     associated immediately.
--   Stop using a profile for
--   this app                        — remove his association
--                                     (shown only when one
--                                     exists).
--
-- The app is snapshotted at open: Noctalia panels are layer
-- surfaces and never take niri focus, so the daemon's
-- focused app at open IS the app this panel acts on, and it
-- stays the focused app while the panel is up. All writes
-- go through the engine service to the Tongs CLI; this
-- panel never edits the store itself.
--
-- Navigation: same grid cursor as the quick panel
-- (common.new_nav); buttons with arguments use closure
-- onClick (string specs with arguments never fire).

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()

-- The app this panel acts on. The source of truth is the
-- daemon's RESOLVED app (KEY.resolved_app): the app the
-- current profile resolution belongs to. It survives this
-- panel holding the shell — the live focused_app reads
-- empty the whole time a panel is open, and the pre-open
-- polled value can be one cycle stale (both seen on
-- device Dec 30, 2026: a panel over Loupe rendering "No
-- app is focused", and one naming Iron from seconds
-- before). focused_app is only the fallback for an old
-- daemon that does not report resolved_app. The snapshot
-- is taken in onOpen and, until the user's first
-- interaction (`acted`), follows fresher values (see the
-- watches at the bottom) so the panel_open state poll can
-- still correct a just-changed focus.
local app_id = ""
local acted = false

-- The panel's current best target app: the resolved app
-- when the daemon reports one; else the most recent real
-- focus (never blanked by a focus loss); else the polled
-- live focus (old daemons report only that).
local function target_app()
  local r = common.state_str(KEY.resolved_app)
  if r ~= "" then return r end
  local l = common.state_str(KEY.last_app)
  if l ~= "" then return l end
  return common.state_str(KEY.focused_app)
end
-- The profile the action buttons act on (the list cursor's
-- selection is separate: the cursor is navigation, this is
-- the pick). Starts at the active profile.
local chosen = ""

local WHY_PHRASE = {
  temporary = "temporary override",
  yours = "your profile",
  shipped = "built-in profile",
  detected = "detected game",
  fallback = "no profile for this app",
}

local ORIGIN_TEXT = {
  shipped = "built-in",
  user = "yours",
  modified = "yours, edited",
}

local function profile_rows()
  local out = {}
  local rows = noctalia.state.get(KEY.profiles)
  if type(rows) == "table" then
    for _, r in ipairs(rows) do
      if not r.internal then
        table.insert(out, r)
      end
    end
  end
  return out
end

local function row_for(name)
  for _, r in ipairs(profile_rows()) do
    if r.name == name then
      return r
    end
  end
  return nil
end

-- His association for the snapshot app, if any.
local function his_association()
  local rows = noctalia.state.get(KEY.profile_assocs)
  if type(rows) == "table" then
    for _, r in ipairs(rows) do
      if r.app_id == app_id and r.yours then
        return r.profile
      end
    end
  end
  return nil
end

-- A name for a new profile for the app: the app id's last
-- segment, lowercased ("com.spotify.Client" -> "client" is
-- a poor name; prefer a recognisable middle segment when
-- the last is generic). Deduped against the store with
-- -2, -3, ... suffixes.
local GENERIC_SEGMENTS = {
  client = true, app = true, application = true,
  main = true, desktop = true,
}

local function create_name()
  local segs = {}
  for s in app_id:gmatch("[^%.]+") do
    table.insert(segs, s)
  end
  local base = ""
  for i = #segs, 1, -1 do
    local s = segs[i]:lower():gsub("[^%w%-_]", "-")
    if s ~= "" and not GENERIC_SEGMENTS[s] then
      base = s
      break
    end
  end
  if base == "" then
    base = app_id:lower():gsub("[^%w%-_]", "-")
  end
  base = base:gsub("^%-+", ""):gsub("%-+$", "")
  if base == "" then base = "app" end
  if row_for(base) == nil then
    return base
  end
  local n = 2
  while row_for(base .. "-" .. n) ~= nil do
    n = n + 1
  end
  return base .. "-" .. n
end

local function grid_for(rows, has_assoc)
  local grid = {}
  for _, r in ipairs(rows) do
    table.insert(grid, { "onPick:" .. r.name })
  end
  table.insert(grid, { "onSwitch" })
  table.insert(grid, { "onAssociate" })
  table.insert(grid, { "onCreate" })
  if has_assoc then
    table.insert(grid, { "onUnassociate" })
  end
  table.insert(grid, { "onEditor" })
  return grid
end

local function action_btn(spec, text, handler)
  return ui.button({
    text = text,
    variant = nav.is_current(spec) and "primary" or "outline",
    controlSize = "md",
    onClick = handler,
  })
end

function render()
  local rows = profile_rows()
  local active = common.state_str(KEY.profile)
  local active_label = common.state_str(KEY.profile_label)
  local why = common.state_str(KEY.profile_why)
  local temp = common.state_str(KEY.temp_override)
  if chosen == "" or row_for(chosen) == nil then
    chosen = active
  end
  local assoc = his_association()
  if #rows == 0 then
    nav.set_grid({})
  else
    nav.set_grid(grid_for(rows, assoc ~= nil))
  end
  local lines = {
    ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
      ui.label({ text = "Pad profile", color = "on_surface_variant" }),
    }),
  }
  if app_id == "" then
    table.insert(lines, ui.label({
      text = "No app is focused. Focus an app, then open this panel to switch its pad profile.",
      color = "on_surface_variant", wrap = true, maxWidth = 560,
    }))
  else
    table.insert(lines, ui.label({
      text = "App: " .. app_id,
      color = "primary", wrap = true, maxWidth = 560,
    }))
    local now = "Now using: " .. (active_label ~= "" and active_label or active)
    local phrase = WHY_PHRASE[why]
    if phrase ~= nil then
      now = now .. " — " .. phrase
    end
    if temp ~= "" then
      now = now .. " (until focus changes)"
    end
    table.insert(lines, ui.label({
      text = now, color = "on_surface_variant", wrap = true, maxWidth = 560,
    }))
    if assoc ~= nil then
      local r = row_for(assoc)
      table.insert(lines, ui.label({
        text = "Your profile for this app: " .. (r ~= nil and r.label or assoc),
        color = "on_surface_variant", wrap = true, maxWidth = 560,
      }))
    end
    -- The profile list: one button per profile. The cursor
    -- (grid nav) renders primary; the CHOSEN profile (the
    -- one the actions below act on) renders default and is
    -- named in the action buttons themselves.
    for _, r in ipairs(rows) do
      local spec = "onPick:" .. r.name
      local text = r.label .. "  ·  " .. r.class
        .. "  ·  " .. (ORIGIN_TEXT[r.origin] or r.origin)
      if r.name == active then
        text = text .. "  *"
      end
      local name = r.name
      table.insert(lines, ui.button({
        text = text,
        variant = nav.is_current(spec) and "primary"
          or (name == chosen and "default" or "outline"),
        controlSize = "md",
        onClick = function() onPick(name) end,
      }))
    end
    if #rows == 0 then
      table.insert(lines, ui.label({
        text = "Loading profiles…",
        color = "on_surface_variant", wrap = true, maxWidth = 560,
      }))
    else
      local chosen_row = row_for(chosen)
      local chosen_label = chosen_row ~= nil and chosen_row.label or chosen
      table.insert(lines, ui.label({ text = "With \"" .. chosen_label .. "\":", color = "primary" }))
      table.insert(lines, action_btn("onSwitch", "Switch now",
        function() onSwitch() end))
      table.insert(lines, action_btn("onAssociate", "Use this profile for THIS app",
        function() onAssociate() end))
      table.insert(lines, action_btn("onCreate",
        "Create a new profile for this app (from " .. (active_label ~= "" and active_label or active) .. ")",
        function() onCreate() end))
      if assoc ~= nil then
        table.insert(lines, action_btn("onUnassociate", "Stop using a profile for this app",
          function() onUnassociate() end))
      end
      table.insert(lines, action_btn("onEditor", "Open in Editor (Billet)",
        function() onEditor() end))
    end
  end
  local msg = common.state_str(KEY.profile_msg)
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
  acted = false
  app_id = target_app()
  chosen = common.state_str(KEY.profile)
  nav.reset()
  -- panel_open is the LAST request issued on open (the
  -- single-slot request state keeps only the last write);
  -- the service refreshes the profile store inside its
  -- panel_open handling for this panel.
  common.issue("panel_open", { panel = "profiles", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "profiles", open = false })
end

function onPick(name)
  acted = true
  chosen = name
  render()
end

function onSwitch()
  acted = true
  if chosen ~= "" then
    common.issue("profile_switch", { profile = chosen })
  end
end

function onAssociate()
  acted = true
  if app_id ~= "" and chosen ~= "" then
    common.issue("profile_associate", { app_id = app_id, profile = chosen })
  end
end

function onCreate()
  acted = true
  if app_id ~= "" then
    common.issue("profile_create", { app_id = app_id, name = create_name() })
  end
end

function onUnassociate()
  acted = true
  if app_id ~= "" then
    common.issue("profile_unassociate", { app_id = app_id })
  end
end

-- Deep link into the Billet editor (proposal 5.1/6): the
-- switcher never edits bindings; it hands the editor the
-- app it snapshotted and the chosen profile.
function onEditor()
  acted = true
  if app_id ~= "" then
    common.issue("open_editor", { app_id = app_id, profile = chosen })
  end
end

local click_handlers = {
  onPick = onPick,
  onSwitch = onSwitch,
  onAssociate = onAssociate,
  onCreate = onCreate,
  onUnassociate = onUnassociate,
  onEditor = onEditor,
}

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

-- Snapshot correction: adopt a fresher target until the
-- first interaction locks it. The panel_open handling
-- polls state as the panel opens, so a just-changed focus
-- lands within about a second; the resolved app (which a
-- held panel cannot blank) is the value that matters.
local function adopt_target()
  if is_open and not acted then
    local v = target_app()
    if v ~= "" and v ~= app_id then
      app_id = v
      render()
    end
  end
end
noctalia.state.watch(KEY.resolved_app, adopt_target)
noctalia.state.watch(KEY.last_app, adopt_target)
noctalia.state.watch(KEY.focused_app, adopt_target)
noctalia.state.watch(KEY.profiles, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.profile_assocs, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.profile, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.profile_why, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.temp_override, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.profile_msg, function()
  if is_open then render() end
end)
