--!nonstrict
-- Niello Handheld: keybind settings (spec 8.7).
--
-- Every binding of the InputPlumber shell profile, at a glance,
-- editable in place. Two ways to bind:
--   - pick a control, then pick its new action from the lists, or
--   - "Assign by press": pick the action first, then press the
--     physical control that should carry it. Tongs swaps in a
--     capture profile for the press, so the press identifies the
--     control and does nothing else.
-- "Find by press" runs the same capture to identify a control
-- without changing anything.
--
-- Bindings persist as a user InputPlumber profile that shadows
-- the shipped one (Tongs owns the file; the quick panel's "Reset
-- input config" deletes it and restores shipped behaviour).
-- Reserved rows are the shell's own lifelines (launcher, quick
-- settings, keyboard): they can be rebound like everything else,
-- but they are marked so the change is a deliberate one.
--
-- All state flows through the engine service; this panel runs no
-- commands itself. All colours are Noctalia theme tokens.
--
-- Pad/keyboard navigation: the panel declares capture_keys in
-- plugin.toml (the four arrows + Return) and keeps a grid cursor
-- over the buttons it renders (common.new_nav). Noctalia itself
-- gives panels Tab cycling only, and in its split-pane surfaces
-- Left/Right never navigate, so without this the pad's stick
-- could move up/down a list but never across these columns.
-- The item under the cursor renders with the "primary" variant
-- — the one strong highlight in this panel. The service-side
-- selection (bind_sel) never takes a fill; it is a text suffix
-- only, so the two can never be confused. Return activates the
-- item under the cursor through the same handler a click calls.
-- Escape stays with the host (Cancel cannot be captured), so
-- B/Esc still dismisses.
--
-- Pointer clicks: buttons that take an argument use a closure
-- onClick, never a string spec — Noctalia looks a string spec
-- up as a global function name, so "onPick:west" silently
-- never fired (see common.luau). Plain no-argument string
-- specs ("onBack") do work and are kept where they occur.

local common = require("./common.luau")
local KEY = common.KEY

local view = "list" -- list | cats | cat | chord | capture
local press_mode = false
local nav = common.new_nav()
local nav_view = "list" -- view the cursor position belongs to
local return_spec = nil -- list item the cursor lands on when the picker closes

local function rows()
  local b = noctalia.state.get(KEY.binds)
  if type(b) == "table" then
    return b
  end
  return {}
end

local function find_row(id)
  for _, r in ipairs(rows()) do
    if r.id == id then
      return r
    end
  end
  return nil
end

local function sel_row()
  return find_row(common.state_str(KEY.bind_sel))
end

-- ----------------------------------------------------------------
-- List view
-- ----------------------------------------------------------------

-- Appends a group's label and buttons directly into `acc`.
-- The section is NOT wrapped in its own column: on device,
-- buttons nested five containers deep (root column -> row ->
-- column -> column -> button) rendered and hovered but never
-- fired from pointer input, while shallower buttons did.
-- Keeping every button at most four levels deep keeps the
-- whole surface clickable.
local function group_section(name, acc)
  table.insert(acc, ui.label({ text = name, color = "primary" }))
  local sel = common.state_str(KEY.bind_sel)
  for _, r in ipairs(rows()) do
    if r.group == name then
      local id = r.id
      local text = r.display .. "  ->  " .. r.label
      if r.reserved then
        text = text .. "  (shell)"
      end
      if id == sel then
        -- The selection is a text suffix ONLY. The grid cursor
        -- (primary variant) is the single fill highlight in
        -- this view; a second fill for bind_sel read as a
        -- second, stuck cursor (Gabriel, Dec 25, 2026).
        text = text .. "  (selected)"
      end
      table.insert(acc, ui.button({
        text = text,
        variant = nav.is_current("onPick:" .. id) and "primary" or "outline",
        controlSize = "md",
        onClick = function() onPick(id) end,
      }))
    end
  end
end

local function message_line()
  local cap = common.state_str(KEY.capture_status)
  local err = common.state_str(KEY.last_error)
  local msg = common.state_str(KEY.bind_msg)
  local text, color = "", "on_surface_variant"
  if err ~= "" then
    text, color = "Error: " .. err, "destructive"
  elseif cap:sub(1, 6) == "found:" then
    local r = find_row(cap:sub(7))
    text = "That was " .. (r ~= nil and r.display or cap:sub(7)) .. "."
  elseif cap:sub(1, 5) == "done:" then
    local r = find_row(cap:sub(6))
    text = (r ~= nil and r.display or cap:sub(6)) .. " bound: " .. (r ~= nil and r.label or "")
  elseif cap == "timeout" then
    text = "No press seen; capture cancelled."
  elseif cap == "busy" then
    text = "Capture is already running."
  elseif msg ~= "" then
    text = msg
  else
    text = "Pick a binding to change it, or assign by pressing."
  end
  return ui.label({ text = text, color = color, wrap = true, maxWidth = 820 })
end

local function list_tree()
  local left, mid, right = {}, {}, {}
  group_section("System", left)
  group_section("D-Pad", left)
  group_section("Face", mid)
  group_section("Shoulders", mid)
  group_section("Sticks", right)
  return ui.column({ gap = 6, padding = 10 }, {
    ui.row({ gap = 12, align = "center", padding = 10, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
      ui.label({ text = "Keybinds", color = "on_surface_variant" }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({ text = "Shell profile", color = "on_surface_variant" }),
    }),
    ui.row({ gap = 8 }, {
      ui.button({ text = "Assign by press", variant = nav.is_current("onAssignByPress") and "primary" or "outline", controlSize = "md", onClick = "onAssignByPress" }),
      ui.button({ text = "Find by press", variant = nav.is_current("onFindByPress") and "primary" or "outline", controlSize = "md", onClick = "onFindByPress" }),
      ui.button({ text = "Reset to defaults", variant = nav.is_current("onReset") and "primary" or "outline", controlSize = "md", onClick = "onReset" }),
    }),
    ui.row({ gap = 8 }, {
      ui.column({ gap = 4 }, left),
      ui.column({ gap = 4 }, mid),
      ui.column({ gap = 4 }, right),
    }),
    message_line(),
  })
end

-- ----------------------------------------------------------------
-- Action picker (spec 8.7.1): two levels over the Tongs action
-- catalogue — a category list, then a paged grid of that
-- category's actions — plus a chord builder. The catalogue
-- comes from the service (`tongs binds actions`: the shell's
-- own actions, every niri action, every Noctalia command, the
-- full keyboard list). When it is unavailable (pre-catalogue
-- Tongs) the panel falls back to static lists in the same
-- shape, so the surface never empties.
--
-- Modifiers are labelled "(hold)" on purpose: an InputPlumber
-- keyboard target follows the pad button's state, so a lone
-- modifier binding applies only WHILE the button is held —
-- it does not latch like the Steam keyboard's shift. As plain
-- "Shift" the entry promised a tap-to-shift it cannot deliver
-- (Gabriel, Dec 25, 2026: "the shift does not really apply
-- shift"). The hold itself is the same mechanism as the
-- shipped RB -> Meta+Shift chord.
-- ----------------------------------------------------------------

local cat = nil -- category shown by the "cat" view
local page = 1 -- page within the category / chord key grid
local cat_return = nil -- cats-view cursor target after Back
local chord_mods = {} -- set of modifier key names for the chord builder

local FALLBACK = nil

local function fallback_rows()
  if FALLBACK ~= nil then
    return FALLBACK
  end
  local rows = {}
  local function add(spec, label, category)
    table.insert(rows, { spec = spec, label = label, category = category })
  end
  for _, a in ipairs({
    { "Launcher", "dbus:ui_guide" }, { "Quick settings", "dbus:ui_quick" },
    { "Keyboard", "dbus:ui_osk" }, { "Backspace / hold: keyboard", "dbus:ui_action" },
    { "Lock", "dbus:ui_lock" }, { "Screenshot", "dbus:ui_screenshot" },
  }) do
    add(a[2], a[1], "Shell")
  end
  for _, a in ipairs({
    { "Left click", "mouse:button:Left" }, { "Right click", "mouse:button:Right" },
    { "Middle click", "mouse:button:Middle" }, { "Scroll up", "mouse:wheel:up" },
    { "Scroll down", "mouse:wheel:down" }, { "Pointer", "mouse:motion" },
  }) do
    add(a[2], a[1], "Mouse")
  end
  for c = 65, 90 do
    local ch = string.char(c)
    add("keyboard:Key" .. ch, ch, "Keyboard: Letters & digits")
  end
  for d = 0, 9 do
    add("keyboard:Key" .. d, tostring(d), "Keyboard: Letters & digits")
  end
  for i = 1, 24 do
    add("keyboard:KeyF" .. i, "F" .. i, "Keyboard: Function keys")
  end
  for _, a in ipairs({
    { "Enter", "KeyEnter" }, { "Esc", "KeyEsc" }, { "Tab", "KeyTab" },
    { "Backspace", "KeyBackspace" }, { "Space", "KeySpace" },
    { "Up", "KeyUp" }, { "Down", "KeyDown" }, { "Left", "KeyLeft" },
    { "Right", "KeyRight" }, { "Home", "KeyHome" }, { "End", "KeyEnd" },
    { "PgUp", "KeyPageUp" }, { "PgDn", "KeyPageDown" },
    { "Insert", "KeyInsert" }, { "Delete", "KeyDelete" },
  }) do
    add("keyboard:" .. a[2], a[1], "Keyboard: Editing & navigation")
  end
  for _, a in ipairs({
    { "Meta (hold)", "KeyLeftMeta" }, { "Shift (hold)", "KeyLeftShift" },
    { "Ctrl (hold)", "KeyLeftCtrl" }, { "Alt (hold)", "KeyLeftAlt" },
  }) do
    add("keyboard:" .. a[2], a[1], "Keyboard: Modifiers (hold)")
  end
  add("keyboard:KeyLeftMeta+keyboard:KeyLeftShift", "Meta+Shift (hold)",
    "Keyboard: Modifiers (hold)")
  FALLBACK = rows
  return rows
end

local function catalogue()
  local a = noctalia.state.get(KEY.bind_actions)
  if type(a) == "table" and #a > 0 then
    return a
  end
  return fallback_rows()
end

local GAMEPAD_CAT = "Gamepad"
local CHORD_CAT = "Build a chord"

local function gamepad_allowed()
  if press_mode then
    return true
  end
  local r = sel_row()
  return r ~= nil and r.kind == "button"
end

local function categories()
  local cats, seen = {}, {}
  for _, r in ipairs(catalogue()) do
    if not seen[r.category] then
      seen[r.category] = true
      table.insert(cats, r.category)
    end
  end
  if gamepad_allowed() then
    table.insert(cats, GAMEPAD_CAT)
  end
  table.insert(cats, CHORD_CAT)
  return cats
end

local function cat_rows(name)
  if name == GAMEPAD_CAT then
    return { { spec = "gamepad:self", label = "Native (passthrough)", category = name } }
  end
  local out = {}
  for _, r in ipairs(catalogue()) do
    if r.category == name then
      table.insert(out, r)
    end
  end
  return out
end

local function per_row(name)
  if name ~= nil and name:sub(1, 9) == "Keyboard:" then
    return 3
  end
  return 2
end

local PAGE_ROWS = 8

local function picker_header()
  local r = sel_row()
  local title, sub
  if press_mode then
    title = "Assign by press"
    sub = "Pick an action, then press the button that should do it."
  elseif r ~= nil then
    title = "Bind: " .. r.display
    sub = "Now: " .. r.label .. (r.reserved and "  (shell binding)" or "")
  else
    title = "Bind"
    sub = ""
  end
  return ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
    ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
    ui.label({ text = title, color = "on_surface_variant" }),
    ui.spacer({ flexGrow = 1 }),
    ui.label({ text = sub, color = "on_surface_variant" }),
  })
end

local function nav_button(text, spec, handler)
  return ui.button({
    text = text,
    variant = nav.is_current(spec) and "primary" or "outline",
    controlSize = "md",
    onClick = handler,
  })
end

-- Renders one page of `rows` as button rows and returns the
-- section list plus the nav-grid lines for the same page.
-- `spec_of` maps a row to its nav spec; `handler_of` maps a
-- row to its click closure.
local function paged_sections(rows, pr, spec_of, handler_of)
  local sections, lines = {}, {}
  local size = pr * PAGE_ROWS
  local pages = math.max(1, math.ceil(#rows / size))
  if page > pages then
    page = pages
  end
  if page < 1 then
    page = 1
  end
  local first = (page - 1) * size + 1
  local last = math.min(#rows, first + size - 1)
  for i = first, last, pr do
    local btns, line = {}, {}
    for j = i, math.min(i + pr - 1, last) do
      local a = rows[j]
      local spec = spec_of(a)
      table.insert(btns, ui.button({
        text = a.label,
        variant = nav.is_current(spec) and "primary" or "outline",
        controlSize = "md",
        onClick = handler_of(a),
      }))
      table.insert(line, spec)
    end
    table.insert(sections, ui.row({ gap = 6 }, btns))
    table.insert(lines, line)
  end
  return sections, lines, pages
end

local function pager_bottom(pages, back_spec, back_handler, back_text)
  local bottom, line = {}, {}
  if pages > 1 and page > 1 then
    table.insert(bottom, nav_button("Prev", "onPage:prev", function() onPage("prev") end))
    table.insert(line, "onPage:prev")
  end
  if pages > 1 and page < pages then
    table.insert(bottom, nav_button("Next", "onPage:next", function() onPage("next") end))
    table.insert(line, "onPage:next")
  end
  if pages > 1 then
    table.insert(bottom, ui.label({
      text = page .. " / " .. pages, color = "on_surface_variant",
    }))
  end
  table.insert(bottom, nav_button(back_text, back_spec, back_handler))
  table.insert(line, back_spec)
  return ui.row({ gap = 8, padding = 6 }, bottom), line
end

local function cats_tree()
  local sections = { picker_header() }
  local cats = categories()
  for i = 1, #cats, 2 do
    local btns = {}
    for j = i, math.min(i + 1, #cats) do
      local name = cats[j]
      table.insert(btns, ui.button({
        text = name,
        variant = nav.is_current("onCat:" .. name) and "primary" or "outline",
        controlSize = "md",
        onClick = function() onCat(name) end,
      }))
    end
    table.insert(sections, ui.row({ gap = 6 }, btns))
  end
  local bottom = {}
  if not press_mode then
    table.insert(bottom, nav_button("Unbind", "onAction:none",
      function() onAction("none") end))
  end
  table.insert(bottom, nav_button("Back", "onBack", "onBack"))
  table.insert(sections, ui.row({ gap = 8, padding = 6 }, bottom))
  return ui.column({ gap = 6, padding = 12 }, sections)
end

local function cat_tree()
  local sections = { picker_header() }
  table.insert(sections, ui.label({ text = cat, color = "primary" }))
  local rows = cat_rows(cat)
  local body, _lines, pages = paged_sections(rows, per_row(cat),
    function(a) return "onAction:" .. a.spec end,
    function(a)
      local spec = a.spec
      return function() onAction(spec) end
    end)
  for _, s in ipairs(body) do
    table.insert(sections, s)
  end
  local bottom = pager_bottom(pages, "onBackToCats",
    function() onBackToCats() end, "Back")
  table.insert(sections, bottom)
  return ui.column({ gap = 6, padding = 12 }, sections)
end

-- Chord builder: toggle modifiers, then pick any single key;
-- the binding is the modifiers joined ahead of the key with
-- '+' (e.g. keyboard:KeyLeftCtrl+keyboard:KeyLeftShift+
-- keyboard:KeyTab). With no modifier toggled it is the plain
-- key. The key grid is every non-modifier single key in the
-- keyboard categories.
local CHORD_MODS = {
  { "Ctrl", "KeyLeftCtrl" },
  { "Alt", "KeyLeftAlt" },
  { "Shift", "KeyLeftShift" },
  { "Meta", "KeyLeftMeta" },
}

local MOD_KEYS = {
  KeyLeftCtrl = true, KeyRightCtrl = true, KeyLeftAlt = true,
  KeyRightAlt = true, KeyLeftShift = true, KeyRightShift = true,
  KeyLeftMeta = true, KeyRightMeta = true,
}

local function chord_keys()
  local out = {}
  for _, r in ipairs(catalogue()) do
    if r.category:sub(1, 9) == "Keyboard:"
      and not r.spec:find("+", 1, true)
      and not MOD_KEYS[r.spec:sub(10)] then
      table.insert(out, r)
    end
  end
  return out
end

local function chord_prefix()
  local parts = {}
  for _, m in ipairs(CHORD_MODS) do
    if chord_mods[m[2]] then
      table.insert(parts, "keyboard:" .. m[2])
    end
  end
  return parts
end

local function chord_tree()
  local sections = { picker_header() }
  table.insert(sections, ui.label({ text = "Build a chord", color = "primary" }))
  local mods = {}
  for _, m in ipairs(CHORD_MODS) do
    local key = m[2]
    table.insert(mods, ui.button({
      text = m[1],
      variant = nav.is_current("onChordMod:" .. key) and "primary"
        or (chord_mods[key] and "secondary" or "outline"),
      controlSize = "md",
      onClick = function() onChordMod(key) end,
    }))
  end
  table.insert(sections, ui.row({ gap = 6 }, mods))
  local parts = chord_prefix()
  local preview = "Pick a key"
  if #parts > 0 then
    local names = {}
    for _, p in ipairs(parts) do
      table.insert(names, p:sub(10))
    end
    preview = table.concat(names, " + ") .. " + …"
  end
  table.insert(sections, ui.label({ text = preview, color = "on_surface_variant" }))
  local body, _lines, pages = paged_sections(chord_keys(), 3,
    function(a) return "onChordKey:" .. a.spec end,
    function(a)
      local spec = a.spec
      return function() onChordKey(spec) end
    end)
  for _, s in ipairs(body) do
    table.insert(sections, s)
  end
  local bottom = pager_bottom(pages, "onBackToCats",
    function() onBackToCats() end, "Back")
  table.insert(sections, bottom)
  return ui.column({ gap = 6, padding = 12 }, sections)
end

-- ----------------------------------------------------------------
-- Capture view
-- ----------------------------------------------------------------

local function capture_tree()
  return ui.column({ gap = 10, padding = 12 }, {
    ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
      ui.label({ text = "Listening...", color = "on_surface_variant" }),
    }),
    ui.label({
      text = "Press a button on the pad. The press only identifies the button; nothing else happens. Capture cancels itself after about 12 seconds.",
      color = "on_surface_variant",
      wrap = true,
      maxWidth = 500,
    }),
    ui.button({ text = "Cancel", variant = nav.is_current("onCaptureCancel") and "primary" or "outline", controlSize = "md", onClick = "onCaptureCancel" }),
  })
end

-- ----------------------------------------------------------------
-- Navigation grids (one per view, mirroring the trees above)
-- ----------------------------------------------------------------

-- List view columns, in render order: the groups stacked in
-- each of the three visual columns.
local COLUMN_GROUPS = { { "System", "D-Pad" }, { "Face", "Shoulders" }, { "Sticks" } }

local function list_grid()
  local lines = { { "onAssignByPress", "onFindByPress", "onReset" } }
  local cols = {}
  for ci, groups in ipairs(COLUMN_GROUPS) do
    local col = {}
    for _, g in ipairs(groups) do
      for _, r in ipairs(rows()) do
        if r.group == g then
          table.insert(col, "onPick:" .. r.id)
        end
      end
    end
    cols[ci] = col
  end
  local maxlen = 0
  for _, c in ipairs(cols) do
    if #c > maxlen then
      maxlen = #c
    end
  end
  for i = 1, maxlen do
    local line = {}
    for ci = 1, 3 do
      if cols[ci][i] ~= nil then
        table.insert(line, cols[ci][i])
      end
    end
    table.insert(lines, line)
  end
  return lines
end

local function cats_grid()
  local lines = {}
  local cats = categories()
  for i = 1, #cats, 2 do
    local line = {}
    for j = i, math.min(i + 1, #cats) do
      table.insert(line, "onCat:" .. cats[j])
    end
    table.insert(lines, line)
  end
  local bottom = {}
  if not press_mode then
    table.insert(bottom, "onAction:none")
  end
  table.insert(bottom, "onBack")
  table.insert(lines, bottom)
  return lines
end

-- The grid mirrors the CURRENT page of the category view (the
-- same paging math as paged_sections).
local function page_grid(rows, pr, spec_of, back_spec)
  local _s, lines, pages = paged_sections(rows, pr, spec_of,
    function(a) return function() end end)
  local bottom = {}
  if pages > 1 and page > 1 then
    table.insert(bottom, "onPage:prev")
  end
  if pages > 1 and page < pages then
    table.insert(bottom, "onPage:next")
  end
  table.insert(bottom, back_spec)
  table.insert(lines, bottom)
  return lines
end

local function cat_grid()
  return page_grid(cat_rows(cat), per_row(cat),
    function(a) return "onAction:" .. a.spec end, "onBackToCats")
end

local function chord_grid()
  local lines = {}
  local mods = {}
  for _, m in ipairs(CHORD_MODS) do
    table.insert(mods, "onChordMod:" .. m[2])
  end
  table.insert(lines, mods)
  local grid = page_grid(chord_keys(), 3,
    function(a) return "onChordKey:" .. a.spec end, "onBackToCats")
  for _, l in ipairs(grid) do
    table.insert(lines, l)
  end
  return lines
end

-- ----------------------------------------------------------------
-- Panel plumbing
-- ----------------------------------------------------------------

local is_open = false

function render()
  -- The cursor position belongs to a view; switching views
  -- restarts it at the first item (activity carries over, so
  -- the highlight is visible immediately).
  if view ~= nav_view then
    nav_view = view
    nav.line = 1
    nav.idx = 1
  end
  if view == "cats" then
    nav.set_grid(cats_grid())
    if cat_return ~= nil then
      nav.set_current(cat_return)
      cat_return = nil
    end
    panel.render(cats_tree())
  elseif view == "cat" then
    nav.set_grid(cat_grid())
    panel.render(cat_tree())
  elseif view == "chord" then
    nav.set_grid(chord_grid())
    panel.render(chord_tree())
  elseif view == "capture" then
    nav.set_grid({ { "onCaptureCancel" } })
    panel.render(capture_tree())
  else
    nav.set_grid(list_grid())
    if return_spec ~= nil then
      -- One cursor, shared by pointer and keys: after picking
      -- a row (by click or by Return) and coming back, the
      -- cursor sits on that row, not back at the top.
      nav.set_current(return_spec)
      return_spec = nil
    end
    panel.render(list_tree())
  end
end

function onOpen(_context)
  is_open = true
  view = "list"
  press_mode = false
  return_spec = nil
  nav.reset()
  common.issue("binds_refresh", {})
  common.issue("panel_open", { panel = "keybinds", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "keybinds", open = false })
end

function onPick(id)
  press_mode = false
  view = "cats"
  common.issue("bind_select", { control = id })
  render()
end

function onAssignByPress()
  press_mode = true
  view = "cats"
  render()
end

function onCat(name)
  cat_return = "onCat:" .. name
  if name == CHORD_CAT then
    chord_mods = {}
    page = 1
    view = "chord"
  else
    cat = name
    page = 1
    view = "cat"
  end
  render()
end

function onBackToCats()
  view = "cats"
  render()
end

function onPage(dir)
  if dir == "next" then
    page = page + 1
  elseif dir == "prev" then
    page = page - 1
  end
  if page < 1 then
    page = 1
  end
  render()
end

function onChordMod(key)
  if chord_mods[key] then
    chord_mods[key] = nil
  else
    chord_mods[key] = true
  end
  render()
end

function onChordKey(keyspec)
  local parts = chord_prefix()
  table.insert(parts, keyspec)
  onAction(table.concat(parts, "+"))
end

function onFindByPress()
  view = "capture"
  common.issue("binds_capture", {})
  render()
end

function onAction(spec)
  if press_mode then
    view = "capture"
    common.issue("binds_capture", { spec = spec })
  else
    local sel = common.state_str(KEY.bind_sel)
    if sel ~= "" then
      common.issue("binds_set", { control = sel, spec = spec })
      return_spec = "onPick:" .. sel
    end
    view = "list"
  end
  render()
end

function onBack()
  local sel = common.state_str(KEY.bind_sel)
  if not press_mode and sel ~= "" then
    return_spec = "onPick:" .. sel
  end
  view = "list"
  press_mode = false
  render()
end

function onCaptureCancel()
  common.issue("binds_capture_cancel", {})
  view = "list"
  render()
end

function onReset()
  -- Same escape hatch as the quick panel (spec 7.4): deleting
  -- the user profiles restores the shipped bindings.
  common.issue("reset_input", {})
end

-- Captured chords (plugin.toml capture_keys): the arrows move
-- the grid cursor, Return activates the item under it through
-- the same handler a click would call.
local click_handlers = {
  onPick = onPick,
  onAssignByPress = onAssignByPress,
  onFindByPress = onFindByPress,
  onReset = onReset,
  onAction = onAction,
  onCat = onCat,
  onBackToCats = onBackToCats,
  onPage = onPage,
  onChordMod = onChordMod,
  onChordKey = onChordKey,
  onBack = onBack,
  onCaptureCancel = onCaptureCancel,
}

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

noctalia.state.watch(KEY.binds, function()
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.bind_actions, function()
  -- The catalogue arrives asynchronously after the panel
  -- opens; re-render the picker so it replaces the fallback
  -- lists as soon as it lands.
  if is_open and view ~= "list" then render() end
end)
noctalia.state.watch(KEY.bind_sel, function()
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.bind_msg, function()
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.last_error, function()
  -- A failed binds_set changes ONLY this state (bind_msg is
  -- untouched and the re-polled binds list is identical), so
  -- without this watch the panel never re-rendered and the
  -- failure was invisible: the pick silently did nothing
  -- (Gabriel, Dec 25, 2026). The message line already renders
  -- last_error; it just never got a fresh render to show it.
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.capture_status, function()
  if not is_open then
    return
  end
  local cap = common.state_str(KEY.capture_status)
  if view == "capture" and cap ~= "pending" and cap ~= "idle" then
    view = "list"
    press_mode = false
    render()
  elseif view == "list" then
    render()
  end
end)
