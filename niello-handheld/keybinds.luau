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

local common = require("./common.luau")
local KEY = common.KEY

local view = "list" -- list | actions | capture
local press_mode = false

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
      local text = r.display .. "  ->  " .. r.label
      if r.reserved then
        text = text .. "  (shell)"
      end
      table.insert(acc, ui.button({
        text = text,
        variant = r.id == sel and "filled" or "outline",
        controlSize = "md",
        onClick = "onPick:" .. r.id,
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
      ui.button({ text = "Assign by press", variant = "filled", controlSize = "md", onClick = "onAssignByPress" }),
      ui.button({ text = "Find by press", variant = "outline", controlSize = "md", onClick = "onFindByPress" }),
      ui.button({ text = "Reset to defaults", variant = "outline", controlSize = "md", onClick = "onReset" }),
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
-- Action picker
-- ----------------------------------------------------------------

local SHELL_ACTIONS = {
  { "Launcher", "dbus:ui_guide" },
  { "Quick settings", "dbus:ui_quick" },
  { "Keyboard", "dbus:ui_osk" },
  { "Backspace / hold: keyboard", "dbus:ui_action" },
  { "Lock", "dbus:ui_lock" },
  { "Screenshot", "dbus:ui_screenshot" },
}

local MOUSE_ACTIONS = {
  { "Left click", "mouse:button:Left" },
  { "Right click", "mouse:button:Right" },
  { "Middle click", "mouse:button:Middle" },
  { "Scroll up", "mouse:wheel:up" },
  { "Scroll down", "mouse:wheel:down" },
  { "Pointer", "mouse:motion" },
}

local KEY_ACTIONS_1 = {
  { "Enter", "keyboard:KeyEnter" },
  { "Esc", "keyboard:KeyEsc" },
  { "Tab", "keyboard:KeyTab" },
  { "Backspace", "keyboard:KeyBackspace" },
  { "Space", "keyboard:KeySpace" },
}

local KEY_ACTIONS_2 = {
  { "Up", "keyboard:KeyUp" },
  { "Down", "keyboard:KeyDown" },
  { "Left", "keyboard:KeyLeft" },
  { "Right", "keyboard:KeyRight" },
}

local KEY_ACTIONS_3 = {
  { "F13", "keyboard:KeyF13" },
  { "F14", "keyboard:KeyF14" },
  { "F15", "keyboard:KeyF15" },
  { "F16", "keyboard:KeyF16" },
}

local KEY_ACTIONS_4 = {
  { "Meta", "keyboard:KeyLeftMeta" },
  { "Shift", "keyboard:KeyLeftShift" },
  { "Ctrl", "keyboard:KeyLeftCtrl" },
  { "Alt", "keyboard:KeyLeftAlt" },
  { "Meta+Shift", "keyboard:KeyLeftMeta+keyboard:KeyLeftShift" },
}

local KEY_ACTIONS_5 = {
  { "Volume up", "keyboard:KeyVolumeUp" },
  { "Volume down", "keyboard:KeyVolumeDown" },
  { "Brightness up", "keyboard:KeyBrightnessUp" },
  { "Brightness down", "keyboard:KeyBrightnessDown" },
}

local function action_row(actions)
  local btns = {}
  for _, a in ipairs(actions) do
    table.insert(btns, ui.button({
      text = a[1],
      variant = "outline",
      controlSize = "md",
      onClick = "onAction:" .. a[2],
    }))
  end
  return ui.row({ gap = 6 }, btns)
end

-- Inserts a section's label and button row directly into
-- `acc` (no wrapping column; see group_section for why).
local function action_section(acc, title, actions)
  table.insert(acc, ui.label({ text = title, color = "primary" }))
  table.insert(acc, action_row(actions))
end

local function actions_tree()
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
  local sections = {
    ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
      ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
      ui.label({ text = title, color = "on_surface_variant" }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({ text = sub, color = "on_surface_variant" }),
    }),
  }
  action_section(sections, "Shell", SHELL_ACTIONS)
  action_section(sections, "Mouse", MOUSE_ACTIONS)
  table.insert(sections, ui.label({ text = "Keyboard", color = "primary" }))
  table.insert(sections, action_row(KEY_ACTIONS_1))
  table.insert(sections, action_row(KEY_ACTIONS_2))
  table.insert(sections, action_row(KEY_ACTIONS_3))
  table.insert(sections, action_row(KEY_ACTIONS_4))
  table.insert(sections, action_row(KEY_ACTIONS_5))
  if press_mode or (r ~= nil and r.kind == "button") then
    action_section(sections, "Gamepad", {
      { "Native (passthrough)", "gamepad:self" },
    })
  end
  local bottom = {}
  if not press_mode then
    table.insert(bottom, ui.button({
      text = "Unbind",
      variant = "outline",
      controlSize = "md",
      onClick = "onAction:none",
    }))
  end
  table.insert(bottom, ui.button({
    text = "Back",
    variant = "filled",
    controlSize = "md",
    onClick = "onBack",
  }))
  table.insert(sections, ui.row({ gap = 8, padding = 6 }, bottom))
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
    ui.button({ text = "Cancel", variant = "outline", controlSize = "md", onClick = "onCaptureCancel" }),
  })
end

-- ----------------------------------------------------------------
-- Panel plumbing
-- ----------------------------------------------------------------

local is_open = false

function render()
  if view == "actions" then
    panel.render(actions_tree())
  elseif view == "capture" then
    panel.render(capture_tree())
  else
    panel.render(list_tree())
  end
end

function onOpen(_context)
  is_open = true
  view = "list"
  press_mode = false
  common.issue("binds_refresh", {})
  render()
end

function onClose()
  is_open = false
end

function onPick(id)
  press_mode = false
  view = "actions"
  common.issue("bind_select", { control = id })
  render()
end

function onAssignByPress()
  press_mode = true
  view = "actions"
  render()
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
    end
    view = "list"
  end
  render()
end

function onBack()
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

noctalia.state.watch(KEY.binds, function()
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.bind_sel, function()
  if is_open and view == "list" then render() end
end)
noctalia.state.watch(KEY.bind_msg, function()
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
