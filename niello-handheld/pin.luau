--!nonstrict
-- Niello Handheld: gamepad PIN pad (spec 8.4 lock adaptation).
--
-- A 0-9 grid navigable by D-pad, A enters a digit, plus delete and
-- submit. The buffer and all verification live in the engine
-- service and in Tongs: rate limiting, exponential backoff and the
-- 10-attempt latch to password-only are enforced by Tongs
-- (tongs pin verify), never by this panel. The PIN never
-- substitutes for the account password anywhere else (spec 12):
-- this surface only unlocks an already-authenticated session, and
-- on success the service issues loginctl unlock-session, which the
-- Noctalia lock observes.
--
-- Digits are shown as dots only. All colours are theme tokens.

local common = require("./common.luau")
local KEY = common.KEY

local function dots()
  local buf = common.state_str(KEY.pin_buffer)
  if buf == "" then
    return "Enter PIN"
  end
  return string.rep("•", #buf)
end

local function digit_btn(d)
  local digit = d
  return ui.button({
    text = digit,
    variant = "outline",
    controlSize = "lg",
    -- Closure, not a string spec: Noctalia looks a string
    -- onClick up as a global function name, so "onDigit:1"
    -- silently never fired from pointer input (see
    -- common.luau). Plain names ("onDelete") do work.
    onClick = function() onDigit(digit) end,
  })
end

local function build_tree()
  local status = common.state_str(KEY.pin_status)
  local rows = {
    ui.label({ text = dots(), color = "primary" }),
  }
  if status ~= "" then
    local msg = status
    if status == "ok" then
      msg = "Unlocked"
    elseif status == "disabled" then
      msg = "PIN disabled after too many attempts. Use your password."
    elseif status:sub(1, 6) == "wrong:" then
      msg = "Wrong PIN. Attempts left: " .. status:sub(7)
    elseif status:sub(1, 8) == "backoff:" then
      msg = "Too fast. Wait " .. status:sub(9) .. "s."
    elseif status == "not-configured" then
      msg = "No PIN set. Run: tongs pin set"
    end
    table.insert(rows, ui.label({ text = msg, color = "on_surface_variant", wrap = true, maxWidth = 300 }))
  end
  local grid = { "1", "2", "3", "4", "5", "6", "7", "8", "9" }
  for r = 0, 2 do
    local row = {}
    for c = 1, 3 do
      table.insert(row, digit_btn(grid[r * 3 + c]))
    end
    table.insert(rows, ui.row({ gap = 8, padding = 4 }, row))
  end
  table.insert(rows, ui.row({ gap = 8, padding = 4 }, {
    ui.button({ text = "Delete", variant = "outline", onClick = "onDelete" }),
    digit_btn("0"),
    ui.button({ text = "Unlock", variant = "default", onClick = "onSubmit" }),
  }))
  table.insert(rows, ui.button({
    text = "Use password instead",
    variant = "outline",
    onClick = "onPassword",
  }))
  return ui.column({ gap = 8, padding = 12 }, rows)
end

local is_open = false

function render()
  panel.render(build_tree())
end

function onOpen(_context)
  is_open = true
  common.issue("panel_open", { panel = "pin", open = true })
  render()
end

function onClose()
  is_open = false
  common.issue("panel_open", { panel = "pin", open = false })
end

function onDigit(d)
  common.issue("pin_digit", { digit = d })
end

function onDelete()
  -- Delete is a buffer edit; the service owns the buffer, so a
  -- clear-and-retype is the v1 behaviour for a single delete press
  -- being ambiguous in the request queue. (The buffer is short and
  -- masked; retyping is cheap. Refine on device in M4.)
  common.issue("pin_clear", {})
end

function onSubmit()
  common.issue("pin_submit", {})
end

function onPassword()
  -- Password path summons the OSK; the Noctalia lock's own password
  -- field is the entry point, this button just brings the keyboard
  -- up for it.
  common.issue("osk", {})
end

noctalia.state.watch(KEY.pin_buffer, function()
  if is_open then render() end
end)
noctalia.state.watch(KEY.pin_status, function()
  if is_open then render() end
end)
