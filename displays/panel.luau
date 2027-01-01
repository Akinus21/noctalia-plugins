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
--
-- Two whole-setup tools sit above the tabs: Identify (the service
-- shows the identify overlay, one numbered instance per screen) and
-- Arrange (a drag-and-drop positioning canvas; see the Arrange
-- section below).

local common = require("./common.luau")
local KEY = common.KEY

-- Panel-local state.
local is_open = false
local top_view = "outputs" -- top-level view: "outputs" | "arrange"
local selected_id = nil -- stable identity of the output whose card is shown
local card_view = "modes" -- per-card view: "modes" | "settings"
local edit_id = nil -- identity whose advanced editor is open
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

-- The ordering lives in common.luau: the identify overlay numbers
-- screens by the same order the panel tabs use.
local is_enabled = common.is_enabled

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

local function mode_section(id, label, out, current_str)
  local buttons = {}
  for _, m in ipairs(dedup_modes(out)) do
    local s = m.str
    table.insert(buttons, ui.button({
      text = s .. (m.preferred and " ★" or ""),
      variant = s == current_str and "primary" or "outline",
      controlSize = "sm",
      enabled = not is_busy() and s ~= current_str,
      onClick = function()
        apply({ id, "mode", s }, label .. " mode set to " .. s)
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ id, "mode", "auto" }, label .. " mode set to auto")
    end,
  }))
  local children = { section_label("Mode") }
  for _, r in ipairs(chunk_rows(buttons, 2)) do
    table.insert(children, r)
  end
  return ui.column({ gap = 6 }, children)
end

local function scale_section(id, label, out)
  local cur = out.logical.scale
  local buttons = {}
  for _, s in ipairs(SCALES) do
    table.insert(buttons, ui.button({
      text = fmt_scale(s),
      variant = math.abs(cur - s) < 0.01 and "primary" or "outline",
      controlSize = "sm",
      enabled = not is_busy() and math.abs(cur - s) >= 0.01,
      onClick = function()
        apply({ id, "scale", fmt_scale(s) }, label .. " scale set to " .. fmt_scale(s))
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ id, "scale", "auto" }, label .. " scale set to auto")
    end,
  }))
  return ui.column({ gap = 6 }, {
    section_label("Scale"),
    ui.row({ gap = 6 }, buttons),
  })
end

local function transform_section(id, label, out)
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
        apply({ id, "transform", v }, label .. " transform set to " .. v)
      end,
    }))
  end
  local children = { section_label("Transform") }
  for _, r in ipairs(chunk_rows(buttons, 4)) do
    table.insert(children, r)
  end
  return ui.column({ gap = 6 }, children)
end

local function position_section(id, label, out, left_id, right_id)
  local buttons = {}
  if left_id ~= nil then
    table.insert(buttons, ui.button({
      text = "◀ Swap left",
      variant = "outline",
      controlSize = "sm",
      enabled = not is_busy(),
      onClick = function()
        issue("swap", { a = id, b = left_id })
      end,
    }))
  end
  if right_id ~= nil then
    table.insert(buttons, ui.button({
      text = "Swap right ▶",
      variant = "outline",
      controlSize = "sm",
      enabled = not is_busy(),
      onClick = function()
        issue("swap", { a = id, b = right_id })
      end,
    }))
  end
  table.insert(buttons, ui.button({
    text = "Auto",
    variant = "outline",
    controlSize = "sm",
    enabled = not is_busy(),
    onClick = function()
      apply({ id, "position", "auto" }, label .. " position set to auto")
    end,
  }))
  return ui.column({ gap = 6 }, {
    section_label("Position (" .. int(out.logical.x) .. ", " .. int(out.logical.y) .. ")"),
    ui.row({ gap = 6 }, buttons),
  })
end

local function vrr_section(id, label, out)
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
          apply({ id, "vrr", "off" }, label .. " VRR off")
        end,
      }),
      ui.button({
        text = "On",
        variant = on and "primary" or "outline",
        controlSize = "sm",
        enabled = not is_busy() and not on,
        onClick = function()
          apply({ id, "vrr", "on" }, label .. " VRR on")
        end,
      }),
      ui.button({
        text = "On-demand",
        variant = "outline",
        controlSize = "sm",
        enabled = not is_busy(),
        onClick = function()
          apply({ id, "vrr", "on", "--on-demand" }, label .. " VRR on-demand")
        end,
      }),
    }),
  })
end

local function advanced_section(id, label, out)
  if edit_id ~= id then
    return ui.button({
      text = "Advanced (custom mode, modeline, exact scale/position)",
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        edit_id = id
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
          apply({ id, "custom-mode", f_custom_mode }, label .. " custom mode " .. f_custom_mode)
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
          local tail = { id, "modeline" }
          for _, p in ipairs(parts) do
            table.insert(tail, p)
          end
          apply(tail, label .. " modeline applied (live only)")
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
          apply({ id, "scale", f_scale }, label .. " scale set to " .. f_scale)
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
            { id, "position", "set", f_pos_x, f_pos_y },
            label .. " position set to " .. f_pos_x .. ", " .. f_pos_y
          )
        end,
      }),
    }),
    ui.button({
      text = "Close advanced",
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        edit_id = nil
        render()
      end,
    }),
  })
end

-- id is the output's stable identity (what applies carry), conn its
-- current connector name (what labels show).
local function output_card(id, conn, out, left_id, right_id)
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
            apply({ id, "off" }, conn .. " disabled")
          else
            apply({ id, "on" }, conn .. " enabled")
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
    table.insert(children, mode_section(id, conn, out, current_str))
  elseif edit_id == id then
    table.insert(children, advanced_section(id, conn, out))
  else
    table.insert(children, scale_section(id, conn, out))
    table.insert(children, transform_section(id, conn, out))
    table.insert(children, position_section(id, conn, out, left_id, right_id))
    local vrr = vrr_section(id, conn, out)
    if vrr ~= nil then
      table.insert(children, vrr)
    end
    table.insert(children, advanced_section(id, conn, out))
  end

  return ui.column({
    gap = 10,
    padding = 12,
    fill = "surface_variant",
    radius = 8,
  }, children)
end

-- ---------------------------------------------------------------------------
-- Arrange view: drag-and-drop positioning on a pixel-stream canvas
--
-- The panel owns the model (each enabled output's logical rect),
-- keyed by the output's stable identity, never its connector name;
-- displays-helper's canvas mode only rasterizes the state file the
-- panel rewrites on every pointer move. On release the drop does NOT
-- commit the dragged output's raw drop point: a lone `position set`
-- into a spot another output occupies makes niri reposition outputs
-- to resolve the overlap (the dragged display lands wherever niri
-- puts it and its neighbours jump), and a drop point above the
-- layout's top edge is a negative coordinate, which niri's argument
-- parser rejects outright. Instead finalize_drop() turns the drop
-- into a whole-layout move list — drop onto another display swaps
-- the two, the row is compacted edge to edge, and the layout is
-- normalised to the origin — and the service's "layout" job stages
-- and places every moved output so niri's overlap resolution never
-- gets a say. Drags are ignored while an apply is in flight: the
-- model is built from the service's last published outputs, and
-- dragging against a stale model while applies queue up behind it
-- is how saved positions used to ratchet away from the layout on
-- screen.
-- ---------------------------------------------------------------------------

local CANVAS_W, CANVAS_H = 520, 320
local SNAP_PX = 6 -- edge-snapping distance, in canvas pixels

local arrange = nil -- { rects = {id -> {x,y,w,h}}, order = {id...}, conn_of, scale, ox, oy, minx, miny }
local drag = nil -- { id, grab_dx, grab_dy, start_x, start_y, moved }

local function canvas_paths()
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then
    return nil, nil
  end
  return dir .. "/canvas.sock", dir .. "/canvas-state.json"
end

local function theme_color(role, fallback)
  local c = noctalia.getColor(role)
  if type(c) == "string" and c ~= "" then
    return c
  end
  return fallback
end

local function write_canvas_state()
  local _, state_path = canvas_paths()
  if state_path == nil or arrange == nil then
    return
  end
  local rects = {}
  for i, id in ipairs(arrange.order) do
    local r = arrange.rects[id]
    table.insert(rects, {
      x = int(arrange.ox + (r.x - arrange.minx) * arrange.scale),
      y = int(arrange.oy + (r.y - arrange.miny) * arrange.scale),
      w = int(r.w * arrange.scale),
      h = int(r.h * arrange.scale),
      label = string.format("%d %s", i, arrange.conn_of[id] or id),
      sub = string.format("%dx%d", int(r.w), int(r.h)),
      active = drag ~= nil and drag.id == id,
    })
  end
  noctalia.writeFile(state_path, noctalia.json.encode({
    width = CANVAS_W,
    height = CANVAS_H,
    colors = {
      bg = theme_color("surface", "#11111b"),
      rect = theme_color("surface_variant", "#313244"),
      active = theme_color("surface_variant", "#45475a"),
      border = theme_color("on_surface_variant", "#7f849c"),
      accent = theme_color("primary", "#89b4fa"),
      text = theme_color("on_surface", "#cdd6f4"),
    },
    rects = rects,
  }))
end

-- (Re)build the drag model from niri's current outputs. Enabled
-- outputs only, scaled to fit the canvas with a small margin.
local function arrange_build(outs)
  local rects, order = {}, {}
  local ids, _, conn_of = common.sorted_ids(outs)
  local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
  for _, id in ipairs(ids) do
    local out = outs[conn_of[id]]
    if is_enabled(out) then
      local L = out.logical
      rects[id] = { x = L.x, y = L.y, w = L.width, h = L.height }
      table.insert(order, id)
      minx = math.min(minx, L.x)
      miny = math.min(miny, L.y)
      maxx = math.max(maxx, L.x + L.width)
      maxy = math.max(maxy, L.y + L.height)
    end
  end
  if #order == 0 then
    arrange = nil
    return
  end
  local spanx, spany = maxx - minx, maxy - miny
  local scale = math.min((CANVAS_W - 24) / spanx, (CANVAS_H - 24) / spany)
  arrange = {
    rects = rects,
    order = order,
    conn_of = conn_of,
    scale = scale,
    ox = (CANVAS_W - spanx * scale) / 2,
    oy = (CANVAS_H - spany * scale) / 2,
    minx = minx,
    miny = miny,
  }
end

-- Snap a dragged rect's edges to the other rects' edges (left to
-- left or right, right to right or left, same vertically) when
-- within SNAP_PX canvas pixels.
local function snap_position(id, lx, ly)
  local r = arrange.rects[id]
  local threshold = SNAP_PX / arrange.scale
  local best_x, best_y = nil, nil
  for _, other in ipairs(arrange.order) do
    if other ~= id then
      local o = arrange.rects[other]
      for _, cand in ipairs({
        o.x - lx,
        (o.x + o.w) - lx,
        o.x - (lx + r.w),
        (o.x + o.w) - (lx + r.w),
      }) do
        if math.abs(cand) <= threshold and (best_x == nil or math.abs(cand) < math.abs(best_x)) then
          best_x = cand
        end
      end
      for _, cand in ipairs({
        o.y - ly,
        (o.y + o.h) - ly,
        o.y - (ly + r.h),
        (o.y + o.h) - (ly + r.h),
      }) do
        if math.abs(cand) <= threshold and (best_y == nil or math.abs(cand) < math.abs(best_y)) then
          best_y = cand
        end
      end
    end
  end
  if best_x ~= nil then
    lx = lx + best_x
  end
  if best_y ~= nil then
    ly = ly + best_y
  end
  return lx, ly
end

-- Pointer coordinates arrive as normalized strings ("0.0000".."1.0000")
-- relative to the streamed frame, which is exactly CANVAS_W x CANVAS_H.
local function canvas_point(nx, ny)
  return (tonumber(nx) or 0) * CANVAS_W, (tonumber(ny) or 0) * CANVAS_H
end

local function on_canvas_down(nx, ny)
  if arrange == nil or is_busy() then
    return
  end
  local px, py = canvas_point(nx, ny)
  -- Topmost rect wins: later entries draw over earlier ones.
  for i = #arrange.order, 1, -1 do
    local id = arrange.order[i]
    local r = arrange.rects[id]
    local cx = arrange.ox + (r.x - arrange.minx) * arrange.scale
    local cy = arrange.oy + (r.y - arrange.miny) * arrange.scale
    if px >= cx and px <= cx + r.w * arrange.scale and py >= cy and py <= cy + r.h * arrange.scale then
      -- Snapshot every rect: the drop commits a whole layout, diffed
      -- against where all displays stood when the drag began.
      local snapshot = {}
      for sid, sr in pairs(arrange.rects) do
        snapshot[sid] = { x = sr.x, y = sr.y, w = sr.w, h = sr.h }
      end
      drag = {
        id = id,
        grab_dx = px - cx,
        grab_dy = py - cy,
        start_x = r.x,
        start_y = r.y,
        start_rects = snapshot,
        moved = false,
      }
      write_canvas_state()
      return
    end
  end
end

local function on_canvas_move(nx, ny)
  if drag == nil or arrange == nil then
    return
  end
  local px, py = canvas_point(nx, ny)
  local lx = arrange.minx + (px - drag.grab_dx - arrange.ox) / arrange.scale
  local ly = arrange.miny + (py - drag.grab_dy - arrange.oy) / arrange.scale
  lx, ly = snap_position(drag.id, lx, ly)
  local r = arrange.rects[drag.id]
  r.x, r.y = int(lx), int(ly)
  drag.moved = true
  write_canvas_state()
end

-- Turn a finished drag into the whole layout it commits, mutating
-- the model rects to their targets. Three rules, in order:
--
-- 1. Reorder: if the dragged rect lands on another display (its
--    centre inside the other rect, or the overlap covering at least
--    half the dragged rect), the two swap places — the dragged
--    display takes the other's drag-start position and vice versa.
--    Dragging across a display reorders; it never asks niri to
--    overlap the two and push one aside.
-- 2. Compact: in left-to-right order, a display whose vertical span
--    overlaps its left neighbour's by at least half the shorter
--    span is pulled (or pushed) until the two touch exactly. A
--    layout carries no gaps: a gap is desktop the pointer cannot
--    cross into. Displays stacked in a separate row band (vertical
--    overlap below the threshold) keep their x.
-- 3. Normalise: the whole layout shifts so its leftmost x and
--    topmost y are 0. Coordinates are never negative (niri's
--    argument parser rejects a leading-dash value, so a drop above
--    the old top edge used to fail outright), and the layout cannot
--    ratchet away from the origin over successive drags.
--
-- Returns the moves versus the drag-start snapshot as
-- { { id, x, y }, ... } in left-to-right target order.
local function finalize_drop(done)
  local rects = arrange.rects
  local dragged = rects[done.id]
  if dragged == nil or done.start_rects == nil then
    return {}
  end

  local dcx = dragged.x + dragged.w / 2
  local dcy = dragged.y + dragged.h / 2
  for _, other in ipairs(arrange.order) do
    if other ~= done.id then
      local o = rects[other]
      local overlap_x = math.min(dragged.x + dragged.w, o.x + o.w) - math.max(dragged.x, o.x)
      local overlap_y = math.min(dragged.y + dragged.h, o.y + o.h) - math.max(dragged.y, o.y)
      local centre_in = dcx >= o.x and dcx <= o.x + o.w and dcy >= o.y and dcy <= o.y + o.h
      local mostly_on = overlap_x > 0 and overlap_y > 0
        and (overlap_x * overlap_y) >= 0.5 * dragged.w * dragged.h
      if centre_in or mostly_on then
        dragged.x, dragged.y = o.x, o.y
        o.x, o.y = done.start_x, done.start_y
        break
      end
    end
  end

  local sorted = {}
  for _, id in ipairs(arrange.order) do
    table.insert(sorted, id)
  end
  table.sort(sorted, function(a, b)
    local ra, rb = rects[a], rects[b]
    if ra.x ~= rb.x then
      return ra.x < rb.x
    end
    return ra.y < rb.y
  end)
  local prev = nil
  for _, id in ipairs(sorted) do
    local r = rects[id]
    if prev ~= nil then
      local overlap_y = math.min(r.y + r.h, prev.y + prev.h) - math.max(r.y, prev.y)
      if overlap_y >= 0.5 * math.min(r.h, prev.h) and r.x ~= prev.x + prev.w then
        r.x = prev.x + prev.w
      end
    end
    prev = r
  end

  local minx, miny = math.huge, math.huge
  for _, id in ipairs(arrange.order) do
    local r = rects[id]
    minx = math.min(minx, r.x)
    miny = math.min(miny, r.y)
  end
  if minx ~= 0 or miny ~= 0 then
    for _, id in ipairs(arrange.order) do
      local r = rects[id]
      r.x = r.x - minx
      r.y = r.y - miny
    end
  end

  local moves = {}
  for _, id in ipairs(sorted) do
    local r = rects[id]
    local s = done.start_rects[id]
    if s ~= nil and (r.x ~= s.x or r.y ~= s.y) then
      table.insert(moves, { id = id, x = r.x, y = r.y })
    end
  end
  return moves
end

local function on_canvas_up()
  if drag == nil then
    return
  end
  local done = drag
  drag = nil
  if arrange ~= nil and done.moved then
    local moves = finalize_drop(done)
    if #moves > 0 then
      issue("layout", {
        moves = moves,
        note = "Arranged " .. #moves .. " display" .. (#moves == 1 and "" or "s"),
      })
    end
  end
  write_canvas_state()
end

local function on_canvas_cancel()
  if drag == nil or arrange == nil then
    drag = nil
    return
  end
  local r = arrange.rects[drag.id]
  if r ~= nil then
    r.x, r.y = drag.start_x, drag.start_y
  end
  drag = nil
  write_canvas_state()
end

local function enter_arrange()
  local outs = outputs()
  if outs == nil then
    return
  end
  arrange_build(outs)
  if arrange == nil then
    return
  end
  top_view = "arrange"
  drag = nil
  write_canvas_state()
  -- Spawn the canvas companion detached; if one is already running
  -- (the view was open before) it exits on its own and the running
  -- one keeps serving.
  local sock, state_path = canvas_paths()
  if sock ~= nil then
    common.with_helper(function(helper)
      if helper ~= nil then
        noctalia.runAsync({ helper, "canvas", sock, state_path })
      end
    end)
  end
  render()
end

local function arrange_view(outs)
  if drag == nil and outs ~= nil then
    -- Keep the model in sync with niri between drags (an apply just
    -- landed, an output was toggled, ...). During a drag the model
    -- is the user's, not niri's.
    arrange_build(outs)
    write_canvas_state()
  end
  local children = {
    ui.row({ gap = 6, align = "center" }, {
      ui.button({
        text = "‹ Back",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          top_view = "outputs"
          drag = nil
          render()
        end,
      }),
      ui.label({ text = "Arrange displays", fontWeight = "medium", fontSize = 14 }),
    }),
    ui.label({
      text = "Drag a display to move it; drop it onto another display to swap them. On release the row is set edge to edge, applied live, and saved to the config.",
      fontSize = 12,
      color = "on_surface_variant",
      wrap = true,
      maxWidth = 500,
    }),
  }
  local sock = canvas_paths()
  if sock == nil then
    table.insert(children, ui.label({
      text = "Plugin data directory unavailable, so the canvas cannot start.",
      color = "destructive",
      fontSize = 12,
      wrap = true,
      maxWidth = 500,
    }))
  elseif arrange == nil then
    table.insert(children, ui.label({
      text = "No enabled outputs to arrange.",
      color = "on_surface_variant",
      fontSize = 12,
    }))
  else
    table.insert(children, ui.pixelStream({
      key = "arrange",
      path = sock,
      width = CANVAS_W,
      height = CANVAS_H,
      radius = 8,
      onPointerDown = on_canvas_down,
      onPointerMove = on_canvas_move,
      onPointerUp = on_canvas_up,
      onPointerCancel = on_canvas_cancel,
    }))
    local summary = {}
    for i, id in ipairs(arrange.order) do
      local r = arrange.rects[id]
      table.insert(summary, ui.label({
        text = string.format("%d  %s — %d, %d", i, arrange.conn_of[id] or id, int(r.x), int(r.y)),
        fontSize = 12,
        color = "on_surface_variant",
      }))
    end
    table.insert(children, ui.column({ gap = 2 }, summary))
  end
  return ui.column({ gap = 10 }, children)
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
  if outs ~= nil then
    table.insert(children, ui.row({ gap = 6 }, {
      ui.button({
        text = "Identify",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          issue("identify")
        end,
      }),
      ui.button({
        text = "Arrange",
        variant = top_view == "arrange" and "primary" or "outline",
        controlSize = "sm",
        enabled = top_view ~= "arrange",
        onClick = function()
          enter_arrange()
        end,
      }),
    }))
  end

  if top_view == "arrange" and outs ~= nil then
    table.insert(children, arrange_view(outs))
  elseif outs == nil then
    table.insert(children, ui.label({
      text = helper_found() and "Reading outputs…" or "Outputs unavailable.",
      color = "on_surface_variant",
      fontSize = 12,
    }))
  else
    local ids, _, conn_of = common.sorted_ids(outs)
    -- Neighbours among enabled outputs, in position order.
    local enabled_order = {}
    for _, id in ipairs(ids) do
      if is_enabled(outs[conn_of[id]]) then
        table.insert(enabled_order, id)
      end
    end
    local neighbour = {}
    for i, id in ipairs(enabled_order) do
      neighbour[id] = { left = enabled_order[i - 1], right = enabled_order[i + 1] }
    end

    if selected_id == nil or conn_of[selected_id] == nil then
      selected_id = enabled_order[1] or ids[1]
    end

    local tabs = {}
    for _, id in ipairs(ids) do
      local tab_id = id
      table.insert(tabs, ui.button({
        text = conn_of[id],
        variant = id == selected_id and "primary" or "outline",
        controlSize = "sm",
        onClick = function()
          selected_id = tab_id
          card_view = "modes"
          edit_id = nil
          render()
        end,
      }))
    end
    table.insert(children, ui.row({ gap = 6 }, tabs))

    local nb = neighbour[selected_id] or {}
    local sel_conn = conn_of[selected_id]
    table.insert(children, output_card(selected_id, sel_conn, outs[sel_conn], nb.left, nb.right))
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
  top_view = "outputs"
  drag = nil
  selected_id = nil
  card_view = "modes"
  edit_id = nil
  issue("refresh")
  render()
end

function onClose()
  is_open = false
  top_view = "outputs"
  drag = nil
  edit_id = nil
end
