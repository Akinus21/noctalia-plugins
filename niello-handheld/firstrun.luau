--!nonstrict
-- Niello Handheld: first-run guide (audit row 22, P2-12).
--
-- A short, pad-driven, skippable sequence shown ONCE on a fresh
-- install: the engine service auto-opens it at startup when the
-- completion flag (~/.local/state/niello-handheld/firstrun-done)
-- is absent, and finishing OR skipping writes the flag through
-- the service, so it never auto-opens again. It stays manually
-- launchable forever from quick settings ("First-run guide").
--
-- Steps: (1) Wi-Fi status + a deep-link into Noctalia's own
-- control-center network tab (the existing network surface —
-- nothing is rebuilt here), (2) Steam sign-in + adopting the
-- library that already exists on disk at ~/.local/share/Steam,
-- (3) pad basics in one screen (a summary of the base layer and
-- the L3 layers from niello-shortcut-mapping-v1.md, not the
-- whole table), (4) done.
--
-- Navigation: same grid cursor as the quick panel
-- (common.new_nav); buttons with arguments use closure onClick.

local common = require("./common.luau")
local KEY = common.KEY

local nav = common.new_nav()
local step = 1
local STEPS = 4

local function grid_for()
  if step == 1 then
    return { { "onNetwork" }, { "onNext", "onSkip" } }
  elseif step == 2 then
    return { { "onSteam" }, { "onBack", "onNext", "onSkip" } }
  elseif step == 3 then
    return { { "onBack", "onNext", "onSkip" } }
  end
  return { { "onDone" } }
end

local function nav_btn(label, spec, handler)
  return ui.button({
    text = label,
    variant = nav.is_current(spec) and "primary" or "outline",
    onClick = handler,
  })
end

local function header()
  return ui.row({ gap = 12, align = "center", padding = 12, fill = "surface_variant", radius = 8 }, {
    ui.glyph({ name = "gamepad-2", size = 18, color = "primary" }),
    ui.label({
      text = "Welcome to Niello Handheld — step " .. step .. " of " .. STEPS,
      color = "on_surface_variant",
    }),
  })
end

local function step_wifi(lines)
  local on = common.state_str(KEY.wifi_on)
  local ssid = common.state_str(KEY.wifi_ssid)
  local status
  if ssid ~= "" then
    status = "Wi-Fi is on and connected to \"" .. ssid .. "\". You are done here — press Next."
  elseif on == "enabled" then
    status = "Wi-Fi is on but not connected. Open Network, pick your network, and type the password with the on-screen keyboard (View button)."
  else
    status = "Wi-Fi is off. Open Network to turn it on and join your network."
  end
  table.insert(lines, ui.label({ text = "1. Wi-Fi", color = "primary" }))
  table.insert(lines, ui.label({
    text = status, color = "on_surface_variant", wrap = true, maxWidth = 560,
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Open Network", "onNetwork", function() onNetwork() end),
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Next", "onNext", function() onNext() end),
    nav_btn("Skip setup", "onSkip", function() onSkip() end),
  }))
end

local function step_steam(lines)
  table.insert(lines, ui.label({ text = "2. Steam", color = "primary" }))
  table.insert(lines, ui.label({
    text = "Open Steam and sign in. Then adopt the games library that is already on this device — no re-download:",
    color = "on_surface_variant", wrap = true, maxWidth = 560,
  }))
  table.insert(lines, ui.label({
    text = "In Steam: Menu > Settings > Storage. Open the library dropdown and choose \"Add a library folder\", then select ~/.local/share/Steam (the existing Steam folder in your home directory).",
    color = "on_surface_variant", wrap = true, maxWidth = 560,
  }))
  table.insert(lines, ui.label({
    text = "Your installed games appear in the library as soon as the folder is added. The whole step takes about two minutes; sign-in is the only typing (View opens the keyboard).",
    color = "on_surface_variant", wrap = true, maxWidth = 560,
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Open Steam", "onSteam", function() onSteam() end),
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Back", "onBack", function() onBack() end),
    nav_btn("Next", "onNext", function() onNext() end),
    nav_btn("Skip setup", "onSkip", function() onSkip() end),
  }))
end

local function step_pad(lines)
  table.insert(lines, ui.label({ text = "3. Pad basics", color = "primary" }))
  local rows = {
    "Guide — app launcher.  Quick Access — quick settings.",
    "View — on-screen keyboard.  Menu — Noctalia settings.",
    "A — Enter.  B — Back / Esc.  Y — Tab.  X — Backspace (hold X for the keyboard).",
    "D-Pad and left stick — move focus.  Right stick — pointer; RT clicks, LT right-clicks.",
    "L3 tap — close window.  L3 hold — keys Layer 1; Menu then cycles layers, L3 returns to Base.",
    "Layers: 1 Iron (browser keys), 2 Windows, 3 System (volume, brightness, lock), 4 More (screenshots live here and in Layer 2 on R3).",
    "Everything is rebindable: Quick settings > Keybinds.",
  }
  for _, r in ipairs(rows) do
    table.insert(lines, ui.label({
      text = r, color = "on_surface_variant", wrap = true, maxWidth = 560,
    }))
  end
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Back", "onBack", function() onBack() end),
    nav_btn("Next", "onNext", function() onNext() end),
    nav_btn("Skip setup", "onSkip", function() onSkip() end),
  }))
end

local function step_done(lines)
  table.insert(lines, ui.label({ text = "4. Done", color = "primary" }))
  table.insert(lines, ui.label({
    text = "That is the whole setup. This guide will not open on its own again; you can re-open it any time from Quick settings > First-run guide.",
    color = "on_surface_variant", wrap = true, maxWidth = 560,
  }))
  table.insert(lines, ui.row({ gap = 8 }, {
    nav_btn("Finish", "onDone", function() onDone() end),
  }))
end

function render()
  nav.set_grid(grid_for())
  local lines = { header() }
  if step == 1 then
    step_wifi(lines)
  elseif step == 2 then
    step_steam(lines)
  elseif step == 3 then
    step_pad(lines)
  else
    step_done(lines)
  end
  panel.render(ui.column({ gap = 10, padding = 12 }, lines))
end

local is_open = false

function onOpen(_context)
  is_open = true
  step = 1
  nav.reset()
  common.issue("panel_open", { panel = "firstrun", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "firstrun", open = false })
end

function onNext()
  if step < STEPS then step = step + 1 end
  render()
end

function onBack()
  if step > 1 then step = step - 1 end
  render()
end

function onSkip()
  -- Skippable AND never-again: skipping writes the same
  -- completion flag as finishing (the service closes the panel).
  common.issue("firstrun_done", {})
end

function onDone()
  common.issue("firstrun_done", {})
end

function onNetwork()
  common.issue("open_network", {})
end

function onSteam()
  common.issue("open_steam", {})
end

local click_handlers = {
  onNext = onNext,
  onBack = onBack,
  onSkip = onSkip,
  onDone = onDone,
  onNetwork = onNetwork,
  onSteam = onSteam,
}

function onKey(chord, pressed)
  local consumed = nav.on_key(chord, pressed, function(spec)
    common.dispatch_click(click_handlers, spec)
  end)
  if consumed and is_open then
    render()
  end
end

noctalia.state.watch(KEY.wifi_ssid, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.wifi_on, function()
  if is_open then render() end
end)
