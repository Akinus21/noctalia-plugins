--!nonstrict
-- Displays: control panel.
--
-- A thin view over the engine service (service.luau): everything the
-- panel shows comes from the outputs JSON the service publishes, and
-- every change it starts is a request the service executes through
-- displays-helper (live niri IPC + config persistence). The panel
-- itself never runs the helper.
--
-- One card per output (shown one at a time via output tabs,
-- with Modes and Settings views so the panel always fits its frame),
-- with every option niri controls: enable/disable,
-- mode (plus custom mode and modeline), scale, transform, position
-- (with left/right swap against the neighbouring output), and VRR
-- including on-demand.

local common = require("./common.luau")
local KEY = common.KEY

-- Panel-local state.
local is_open = false
local selected_conn = nil -- output whose card is shown
local card_view = "modes" -- per-card view: "modes" | "settings"
local edit_connector = nil -- connector whose advanced editor is open
local f_custom_mode = ""
local f_modeline = ""
local f_scale = ""
local f_pos_x = ""
local f_pos_y = ""

local TRANSFORMS = {
  { value = "normal", label = "Normal" },
  { value = "90", label = "90°" },
  { value = "180", label = "180°" },
  { value = "270", label = "270°" },
  { value = "flipped", label = "Flipped" },
  { value = "flipped-90", label = "Flip 90°" },
  { value = "flipped-180", label = "Flip 180°" },
  { value = "flipped-270", label = "Flip 270°" },
}

local SCALES = { 1, 1.25, 1.5, 1.75, 2 }

-- ---------------------------------------------------------------------------
-- State access
-- ---------------------------------------------------------------------------

local function state_str(key)
  local v = noctalia.state.get(key)
  if type(v) == "string" then
    return v
  end
  return ""
end

local function is_busy()
  return noctalia.state.get(KEY.busy) == true
end

local function helper_found()
  return state_str(KEY.helper_path) ~= ""
end

local function outputs()
  local raw = state_str(KEY.outputs_json)
  if raw == "" then
    return nil
  end
  local decoded = noctalia.json.decode(raw)
  if type(decoded) ~= "table" then
    return nil
  end
  return decoded
end

local function issue(kind, extra)
  local cur = noctalia.state.get(KEY.request)
  local seq = 0
  if type(cur) == "table" and type(cur.seq) == "number" then
    seq = cur.seq
  end
  local cmd = { seq = seq + 1, kind = kind }
  if extra ~= nil then
    for k, v in pairs(extra) do
      cmd[k] = v
    end
  end
  noctalia.state.set(KEY.request, cmd)
end

local function apply(tail, note)
  issue("apply", { tail = tail, note = note })
end

-- ---------------------------------------------------------------------------
-- Formatting
-- ---------------------------------------------------------------------------

local function int(n)
  return math.floor(n + 0.5)
end

local function fmt_refresh(mhz)
  local whole = math.floor(mhz / 1000)
  local frac = math.floor(mhz) % 1000
  return string.format("%d.%03d", whole, frac)
end

local function mode_string(m)
  return string.format("%dx%d@%s", int(m.width), int(m.height), fmt_refresh(m.refresh_rate))
end

local function mode_label(m)
  return mode_string(m)
end

local function fmt_scale(v)
  if v == math.floor(v) then
    return tostring(math.floor(v))
  end
  return tostring(v)
end

local function normalize_transform(t)
  if type(t) ~= "string" then
    return ""
  end
  return (t:lower():gsub("[-_]", ""))
end

local function is_enabled(out)
  return out.logical ~= nil and out.current_mode ~= nil
end

-- Connectors in display order: enabled outputs by x (then y), disabled
-- outputs last, ties broken by name.
local function sorted_connectors(outs)
  local names = {}
  for name in pairs(outs) do
    table.insert(names, name)
  end
  table.sort(names, function(a, b)
    local oa, ob = outs[a], outs[b]
    local ea, eb = is_enabled(oa), is_enabled(ob)
    if ea ~= eb then
      return ea
    end
    if ea and eb then
      if oa.logical.x ~= ob.logical.x then
        return oa.logical.x < ob.logical.x
      end
      if oa.logical.y ~= ob.logical.y then
        return oa.logical.y < ob.logical.y
      end
    end
    return a < b
  end)
  return names
end

local function dedup_modes(out)
  local seen = {}
  local list = {}
  for _, m in ipairs(out.modes or {}) do
    local s = mode_string(m)
    if not seen[s] then
      seen[s] = true
      table.insert(list, {
        str = s,
        w = m.width,
        h = m.height,
        r = m.refresh_rate,
        preferred = m.is_preferred == true,
      })
    end
  end
  table.sort(list, function(a, b)
    if a.w ~= b.w then
      return a.w > b.w
    end
    if a.h ~= b.h then
      return a.h > b.h
    end
    return a.r > b.r
  end)
  return list
end

-- ---------------------------------------------------------------------------
-- UI building blocks
-- ---------------------------------------------------------------------------

local function chunk_rows(items, per)
  local rows = {}
  local cur = {}
  for _, it in ipairs(items) do
    table.insert(cur, it)
    if #cur >= per then
      table.insert(rows, ui.row({ gap = 6 }, cur))
      cur = {}
    end
  end
  if #cur > 0 then
    table.insert(rows, ui.row({ gap = 6 }, cur))
  end
  return rows
end

local function section_label(text)
  return ui.label({
    text = text,
    fontSize = 11,
    color = "on_surface_variant",
    fontWeight = "medium",
  })
end

-- ---------------------------------------------------------------------------
-- Per-output sections
-- ---------------------------------------------------------------------------

local function mode_section(conn, out, current_str)
  local buttons = {}
  for _, m in ipairs(dedup_modes(out)) do
    local s = m.str
    table.insert(buttons, ui.button({
      text = s .. (m.preferred and " ★" or ""),
      variant = s == current_str and "primary" or "outline",
      controlSize = "sm",
      enabled = not is_busy() and s ~= current_str,
      onClick = function()
        apply({ conn, "mode", s }, conn .. " mode set to " .. s)
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ conn, "mode", "auto" }, conn .. " mode set to auto")
    end,
  }))
  local children = { section_label("Mode") }
  for _, r in ipairs(chunk_rows(buttons, 2)) do
    table.insert(children, r)
  end
  return ui.column({ gap = 6 }, children)
end

local function scale_section(conn, out)
  local cur = out.logical.scale
  local buttons = {}
  for _, s in ipairs(SCALES) do
    table.insert(buttons, ui.button({
      text = fmt_scale(s),
      variant = math.abs(cur - s) < 0.01 and "primary" or "outline",
      controlSize = "sm",
      enabled = not is_busy() and math.abs(cur - s) >= 0.01,
      onClick = function()
        apply({ conn, "scale", fmt_scale(s) }, conn .. " scale set to " .. fmt_scale(s))
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ conn, "scale", "auto" }, conn .. " scale set to auto")
    end,
  }))
  return ui.column({ gap = 6 }, {
    section_label("Scale"),
    ui.row({ gap = 6 }, buttons),
  })
end

local function transform_section(conn, out)
  local cur = normalize_transform(out.logical.transform)
  local buttons = {}
  for _, t in ipairs(TRANSFORMS) do
    local v = t.value
    table.insert(buttons, ui.button({
      text = t.label,
      variant = normalize_transform(v) == cur and "primary" or "outline",
      controlSize = "sm",
      enabled = not is_busy() and normalize_transform(v) ~= cur,
      onClick = function()
        apply({ conn, "transform", v }, conn .. " transform set to " .. v)
      end,
    }))
  end
  local children = { section_label("Transform") }
  for _, r in ipairs(chunk_rows(buttons, 4)) do
    table.insert(children, r)
  end
  return ui.column({ gap = 6 }, children)
end

local function position_section(conn, out, left_name, right_name)
  local buttons = {}
  if left_name ~= nil then
    table.insert(buttons, ui.button({
      text = "◀ Swap left",
      variant = "outline",
      controlSize = "sm",
      enabled = not is_busy(),
      onClick = function()
        issue("swap", { a = conn, b = left_name })
      end,
    }))
  end
  if right_name ~= nil then
    table.insert(buttons, ui.button({
      text = "Swap right ▶",
      variant = "outline",
      controlSize = "sm",
      enabled = not is_busy(),
      onClick = function()
        issue("swap", { a = conn, b = right_name })
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ conn, "position", "auto" }, conn .. " position set to auto")
    end,
  }))
  return ui.column({ gap = 6 }, {
    section_label("Position (" .. int(out.logical.x) .. ", " .. int(out.logical.y) .. ")"),
    ui.row({ gap = 6 }, buttons),
  })
end

local function vrr_section(conn, out)
  if out.vrr_supported ~= true then
    return nil
  end
  local on = out.vrr_enabled == true
  return ui.column({ gap = 6 }, {
    section_label("Variable refresh rate"),
    ui.row({ gap = 6 }, {
      ui.button({
        text = "Off",
        variant = not on and "primary" or "outline",
        controlSize = "sm",
        enabled = not is_busy() and on,
        onClick = function()
          apply({ conn, "vrr", "off" }, conn .. " VRR off")
        end,
      }),
      ui.button({
        text = "On",
        variant = on and "primary" or "outline",
        controlSize = "sm",
        enabled = not is_busy() and not on,
        onClick = function()
          apply({ conn, "vrr", "on" }, conn .. " VRR on")
        end,
      }),
      ui.button({
        text = "On-demand",
        variant = "outline",
        controlSize = "sm",
        enabled = not is_busy(),
        onClick = function()
          apply({ conn, "vrr", "on", "--on-demand" }, conn .. " VRR on-demand")
        end,
      }),
    }),
  })
end

local function advanced_section(conn, out)
  if edit_connector ~= conn then
    return ui.button({
      text = "Advanced (custom mode, modeline, exact scale/position)",
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        edit_connector = conn
        f_custom_mode = ""
        f_modeline = ""
        f_scale = fmt_scale(out.logical.scale)
        f_pos_x = tostring(int(out.logical.x))
        f_pos_y = tostring(int(out.logical.y))
        render()
      end,
    })
  end
  return ui.column({ gap = 8 }, {
    section_label("Custom mode"),
    ui.row({ gap = 6 }, {
      ui.input({
        value = f_custom_mode,
        placeholder = "e.g. 1920x1080@60.000",
        flexGrow = 1,
        onChange = function(val)
          f_custom_mode = val
        end,
      }),
      ui.button({
        text = "Apply",
        variant = "primary",
        controlSize = "sm",
        enabled = not is_busy() and f_custom_mode ~= "",
        onClick = function()
          apply({ conn, "custom-mode", f_custom_mode }, conn .. " custom mode " .. f_custom_mode)
        end,
      }),
    }),
    section_label("Modeline (live only — the niri config has no modeline key)"),
    ui.row({ gap = 6 }, {
      ui.input({
        value = f_modeline,
        placeholder = "clock hdisp hsync-start hsync-end htotal vdisp vsync-start vsync-end vtotal +hsync +vsync",
        flexGrow = 1,
        onChange = function(val)
          f_modeline = val
        end,
      }),
      ui.button({
        text = "Apply",
        variant = "primary",
        controlSize = "sm",
        enabled = not is_busy() and f_modeline ~= "",
        onClick = function()
          local parts = {}
          for tok in f_modeline:gmatch("%S+") do
            table.insert(parts, tok)
          end
          if #parts ~= 11 then
            return
          end
          local tail = { conn, "modeline" }
          for _, p in ipairs(parts) do
            table.insert(tail, p)
          end
          apply(tail, conn .. " modeline applied (live only)")
        end,
      }),
    }),
    section_label("Exact scale"),
    ui.row({ gap = 6 }, {
      ui.input({
        value = f_scale,
        placeholder = "e.g. 1.33",
        flexGrow = 1,
        onChange = function(val)
          f_scale = val
        end,
      }),
      ui.button({
        text = "Apply",
        variant = "primary",
        controlSize = "sm",
        enabled = not is_busy() and f_scale ~= "",
        onClick = function()
          apply({ conn, "scale", f_scale }, conn .. " scale set to " .. f_scale)
        end,
      }),
    }),
    section_label("Exact position"),
    ui.row({ gap = 6 }, {
      ui.input({
        value = f_pos_x,
        placeholder = "x",
        flexGrow = 1,
        onChange = function(val)
          f_pos_x = val
        end,
      }),
      ui.input({
        value = f_pos_y,
        placeholder = "y",
        flexGrow = 1,
        onChange = function(val)
          f_pos_y = val
        end,
      }),
      ui.button({
        text = "Apply",
        variant = "primary",
        controlSize = "sm",
        enabled = not is_busy() and f_pos_x ~= "" and f_pos_y ~= "",
        onClick = function()
          apply(
            { conn, "position", "set", f_pos_x, f_pos_y },
            conn .. " position set to " .. f_pos_x .. ", " .. f_pos_y
          )
        end,
      }),
    }),
    ui.button({
      text = "Close advanced",
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        edit_connector = nil
        render()
      end,
    }),
  })
end

local function output_card(conn, out, left_name, right_name)
  local enabled = is_enabled(out)
  local title = conn
  local make_model = common.trim((out.make or "") .. " " .. (out.model or ""))
  if make_model ~= "" then
    title = title .. " — " .. make_model
  end

  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "monitor", size = 16, color = enabled and "primary" or "on_surface_variant" }),
      ui.label({
        text = title,
        fontWeight = "medium",
        flexGrow = 1,
        wrap = true,
      }),
      ui.toggle({
        checked = enabled,
        enabled = not is_busy(),
        onChange = function()
          if enabled then
            apply({ conn, "off" }, conn .. " disabled")
          else
            apply({ conn, "on" }, conn .. " enabled")
          end
        end,
      }),
    }),
  }

  local meta = {}
  if out.serial ~= nil and out.serial ~= "" then
    table.insert(meta, "serial " .. tostring(out.serial))
  end
  if type(out.physical_size) == "table" and out.physical_size[1] ~= nil then
    table.insert(meta, int(out.physical_size[1]) .. "×" .. int(out.physical_size[2]) .. " mm")
  end
  if #meta > 0 then
    table.insert(children, ui.label({
      text = table.concat(meta, " · "),
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end

  if not enabled then
    table.insert(children, ui.label({
      text = "Output is off. Toggle it on to configure it.",
      fontSize = 12,
      color = "on_surface_variant",
    }))
    return ui.column({
      gap = 8,
      padding = 12,
      fill = "surface_variant",
      radius = 8,
    }, children)
  end

  local current_str = nil
  if out.current_mode ~= nil and out.modes ~= nil then
    local m = out.modes[out.current_mode + 1]
    if m ~= nil then
      current_str = mode_string(m)
    end
  end

  local state_parts = {}
  if current_str ~= nil then
    table.insert(state_parts, current_str .. (out.is_custom_mode and " (custom)" or ""))
  end
  table.insert(state_parts, "scale " .. fmt_scale(out.logical.scale))
  table.insert(state_parts, "at " .. int(out.logical.x) .. ", " .. int(out.logical.y))
  table.insert(state_parts, "logical " .. int(out.logical.width) .. "×" .. int(out.logical.height))
  table.insert(children, ui.label({
    text = table.concat(state_parts, " · "),
    fontSize = 12,
    color = "on_surface_variant",
    wrap = true,
  }))

  table.insert(children, ui.row({ gap = 6 }, {
    ui.button({
      text = "Modes",
      variant = card_view == "modes" and "primary" or "outline",
      controlSize = "sm",
      onClick = function()
        card_view = "modes"
        render()
      end,
    }),
    ui.button({
      text = "Settings",
      variant = card_view == "settings" and "primary" or "outline",
      controlSize = "sm",
      onClick = function()
        card_view = "settings"
        render()
      end,
    }),
  }))
  if card_view == "modes" then
    table.insert(children, mode_section(conn, out, current_str))
  elseif edit_connector == conn then
    table.insert(children, advanced_section(conn, out))
  else
    table.insert(children, scale_section(conn, out))
    table.insert(children, transform_section(conn, out))
    table.insert(children, position_section(conn, out, left_name, right_name))
    local vrr = vrr_section(conn, out)
    if vrr ~= nil then
      table.insert(children, vrr)
    end
    table.insert(children, advanced_section(conn, out))
  end

  return ui.column({
    gap = 10,
    padding = 12,
    fill = "surface_variant",
    radius = 8,
  }, children)
end

-- ---------------------------------------------------------------------------
-- Chrome: helper status, messages, footer
-- ---------------------------------------------------------------------------

local function helper_row()
  local ok = helper_found()
  return ui.row({
    gap = 12,
    align = "center",
    padding = 12,
    fill = "surface_variant",
    radius = 8,
  }, {
    ui.glyph({
      name = ok and "check" or "x",
      size = 16,
      color = ok and "primary" or "destructive",
    }),
    ui.label({
      text = ok
        and "displays-helper is installed"
        or "displays-helper not found — install it on PATH or set its path in Settings -> Plugins -> Displays.",
      color = "on_surface_variant",
      maxWidth = 360,
      wrap = true,
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      text = "Refresh",
      variant = "outline",
      controlSize = "sm",
      enabled = not is_busy(),
      onClick = function()
        issue("refresh")
      end,
    }),
  })
end

local function status_row()
  local err = state_str(KEY.last_error)
  if err ~= "" then
    return ui.label({
      text = err,
      color = "destructive",
      fontSize = 12,
      wrap = true,
      maxWidth = 480,
    })
  end
  local msg = state_str(KEY.status)
  if is_busy() then
    msg = "Working…"
  end
  if msg == "" then
    return nil
  end
  return ui.label({
    text = msg,
    color = "on_surface_variant",
    fontSize = 12,
    wrap = true,
    maxWidth = 480,
  })
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

function render()
  local children = {
    ui.label({ text = "Displays", fontWeight = "bold", fontSize = 16 }),
    helper_row(),
  }

  local outs = outputs()
  if outs == nil then
    table.insert(children, ui.label({
      text = helper_found() and "Reading outputs…" or "Outputs unavailable.",
      color = "on_surface_variant",
      fontSize = 12,
    }))
  else
    local names = sorted_connectors(outs)
    -- Neighbours among enabled outputs, in position order.
    local enabled_order = {}
    for _, n in ipairs(names) do
      if is_enabled(outs[n]) then
        table.insert(enabled_order, n)
      end
    end
    local neighbour = {}
    for i, n in ipairs(enabled_order) do
      neighbour[n] = { left = enabled_order[i - 1], right = enabled_order[i + 1] }
    end

    if selected_conn == nil or outs[selected_conn] == nil then
      selected_conn = enabled_order[1] or names[1]
    end

    local tabs = {}
    for _, n in ipairs(names) do
      local conn = n
      table.insert(tabs, ui.button({
        text = conn,
        variant = conn == selected_conn and "primary" or "outline",
        controlSize = "sm",
        onClick = function()
          selected_conn = conn
          card_view = "modes"
          edit_connector = nil
          render()
        end,
      }))
    end
    table.insert(children, ui.row({ gap = 6 }, tabs))

    local nb = neighbour[selected_conn] or {}
    table.insert(children, output_card(selected_conn, outs[selected_conn], nb.left, nb.right))
  end

  local sr = status_row()
  if sr ~= nil then
    table.insert(children, sr)
  end

  panel.render(ui.column({
    padding = 20,
    gap = 12,
  }, children))
end

-- Re-render while open whenever the service publishes new state.
for _, key in ipairs({
  KEY.outputs_json, KEY.busy, KEY.helper_path, KEY.last_error, KEY.status,
}) do
  noctalia.state.watch(key, function()
    if is_open then
      render()
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Callbacks
-- ---------------------------------------------------------------------------

function onOpen(_context)
  is_open = true
  selected_conn = nil
  card_view = "modes"
  edit_connector = nil
  issue("refresh")
  render()
end

function onClose()
  is_open = false
  edit_connector = nil
end
