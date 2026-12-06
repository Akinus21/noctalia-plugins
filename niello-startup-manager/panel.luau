--!nonstrict
-- Niello Startup Manager: control panel.
--
-- Manages niri spawn-at-startup entries via a startup.sh bash script.
-- All file plumbing lives in common.luau and is initialized at shell
-- start by the loader service — opening this panel is never required
-- for entries to load or run. The panel loads the same entries (the
-- initialize call is idempotent) and edits them.
--
-- Each entry runs as the logged-in user when niri starts.

local common = require("./common.luau")

local ENTRY_COUNT_KEY = common.ENTRY_COUNT_KEY
local PLUGIN_VERSION = "2.2.12"

-- Paths (resolved in onOpen via common.paths())
local PATHS

-- State
local entries = {}
local niri_configured = false
local show_add_form = false
local new_cmd = ""
local new_args = ""
local edit_index = nil
local edit_cmd = ""
local edit_args = ""
local status_msg = ""
local status_ok = true

-- ----------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------

local function set_status(ok, msg)
  status_ok = ok
  status_msg = msg
end

local function save_entries(list)
  common.save_entries(PATHS, list)
end

local function reload_niri()
  common.reload_niri()
end

local function publish_count()
  common.publish_count(entries)
end

-- ----------------------------------------------------------------
-- Entry operations
-- ----------------------------------------------------------------

local function do_add()
  local cmd_str = new_cmd:gsub("^%s+", ""):gsub("%s+$", "")
  local args_str = new_args:gsub("^%s+", ""):gsub("%s+$", "")
  if cmd_str == "" then
    set_status(false, "Command cannot be empty.")
    return
  end

  local full = cmd_str .. (args_str ~= "" and " " .. args_str or "")
  local cmd_list = {}
  for token in full:gmatch("%S+") do table.insert(cmd_list, token) end
  if #cmd_list == 0 then cmd_list = { full } end

  table.insert(entries, { cmd = cmd_list, enabled = true })
  save_entries(entries)

  new_cmd = ""
  new_args = ""
  show_add_form = false

  set_status(true, "Entry added. Reloading niri…")
  reload_niri()
  publish_count()
end

local function do_run(i)
  if i < 1 or i > #entries then return end
  local e = entries[i]
  local cmd_str = table.concat(e.cmd, " ")
  noctalia.runAsync({
    "env",
    "PATH=/home/linuxbrew/.linuxbrew/bin:/var/home/gabriel/.local/bin:/usr/local/bin:/usr/bin:/bin:/home/linuxbrew/.linuxbrew/sbin",
    "bash", "-c", cmd_str .. " >/dev/null 2>&1 &"
  }, function(result)
    set_status(true, "Ran: " .. cmd_str)
  end)
end

local function do_delete(i)
  if i < 1 or i > #entries then return end
  table.remove(entries, i)
  save_entries(entries)
  set_status(true, "Entry deleted. Reloading niri…")
  reload_niri()
  publish_count()
end

local function do_toggle(i)
  if i < 1 or i > #entries then return end
  entries[i].enabled = not entries[i].enabled
  save_entries(entries)
  reload_niri()
  publish_count()
end

local function apply_edit()
  if edit_index == nil then return end
  local cmd_str = edit_cmd:gsub("^%s+", ""):gsub("%s+$", "")
  local args_str = edit_args:gsub("^%s+", ""):gsub("%s+$", "")
  if cmd_str == "" then
    set_status(false, "Command cannot be empty.")
    return
  end

  local full = cmd_str .. (args_str ~= "" and " " .. args_str or "")
  local cmd_list = {}
  for token in full:gmatch("%S+") do table.insert(cmd_list, token) end
  if #cmd_list == 0 then cmd_list = { full } end

  entries[edit_index].cmd = cmd_list
  save_entries(entries)

  edit_index = nil
  edit_cmd = ""
  edit_args = ""

  set_status(true, "Entry updated. Reloading niri…")
  reload_niri()
end

-- ----------------------------------------------------------------
-- UI
-- ----------------------------------------------------------------

local function entry_rows()
  local rows = {}
  for i, e in ipairs(entries) do
    local cmd_str = table.concat(e.cmd, " ")
    local toggle_row = ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
      ui.toggle({
        checked = e.enabled,
        enabled = (edit_index == nil),
        onChange = function()
          do_toggle(i)
          render()
        end,
      }),
      ui.label({
        text = cmd_str,
        color = e.enabled and "on_surface" or "on_surface_variant",
        fontWeight = e.enabled and "normal" or "thin",
        flexGrow = 1,
        maxWidth = 310,
        wrap = true,
      }),
    })
    local actions = ui.row({ gap = 4 }, {
      ui.button({
        text = "Run",
        variant = "outline",
        controlSize = "sm",
        enabled = (edit_index == nil),
        onClick = function()
          do_run(i)
        end,
      }),
      ui.button({
        text = "Edit",
        variant = "outline",
        controlSize = "sm",
        enabled = (edit_index == nil),
        onClick = function()
          edit_index = i
          edit_cmd = entries[i].cmd[1] or ""
          edit_args = table.concat(entries[i].cmd, " ", 2)
          render()
        end,
      }),
      ui.button({
        text = "Delete",
        variant = "destructive",
        controlSize = "sm",
        enabled = (edit_index == nil),
        onClick = function()
          do_delete(i)
          render()
        end,
      }),
    })
    table.insert(rows, ui.column({
      gap = 4,
      padding = 8,
      fill = e.enabled and "surface_variant" or "surface",
      radius = 6,
    }, {
      ui.row({ gap = 8, align = "center" }, { toggle_row, actions }),
    }))
  end
  return rows
end

local function add_form()
  if not show_add_form then
    return ui.button({
      text = "Add entry",
      variant = "primary",
      enabled = (edit_index == nil),
      onClick = function()
        show_add_form = true
        render()
      end,
    })
  end
  return ui.column({
    gap = 8,
    padding = 12,
    radius = 8,
    flexGrow = 1,
  }, {
    ui.label({ text = "New startup entry", fontWeight = "medium" }),
    ui.input({
      value = new_cmd,
      placeholder = "Program (e.g. waybar)",
      flexGrow = 1,
      onChange = function(val) new_cmd = val end,
    }),
    ui.input({
      value = new_args,
      placeholder = "Arguments (e.g. -c config.json)",
      flexGrow = 1,
      onChange = function(val) new_args = val end,
    }),
    ui.row({ gap = 8 }, {
      ui.button({
        text = "Add",
        variant = "primary",
        onClick = function()
          do_add()
          show_add_form = false
          render()
        end,
      }),
      ui.button({
        text = "Cancel",
        variant = "outline",
        onClick = function()
          show_add_form = false
          new_cmd = ""
          new_args = ""
          render()
        end,
      }),
    }),
  })
end

local function edit_form()
  if edit_index == nil then return nil end
  return ui.column({
    gap = 8,
    padding = 12,
    radius = 8,
    flexGrow = 1,
  }, {
    ui.label({ text = "Edit entry", fontWeight = "medium" }),
    ui.input({
      value = edit_cmd,
      placeholder = "Program",
      flexGrow = 1,
      onChange = function(val) edit_cmd = val end,
    }),
    ui.input({
      value = edit_args,
      placeholder = "Arguments",
      flexGrow = 1,
      onChange = function(val) edit_args = val end,
    }),
    ui.row({ gap = 8 }, {
      ui.button({
        text = "Apply",
        variant = "primary",
        enabled = edit_cmd ~= "",
        onClick = function()
          apply_edit()
          render()
        end,
      }),
      ui.button({
        text = "Cancel",
        variant = "outline",
        onClick = function()
          edit_index = nil
          edit_cmd = ""
          edit_args = ""
          render()
        end,
      }),
    }),
  })
end

local function status_row()
  if status_msg == "" then return nil end
  return ui.label({
    text = status_msg,
    color = status_ok and "primary" or "destructive",
    fontSize = 12,
  })
end

-- ----------------------------------------------------------------
-- Render
-- ----------------------------------------------------------------

function render()
  local body = {
    ui.label({ text = "Niri Startup Manager v" .. PLUGIN_VERSION, fontWeight = "bold", fontSize = 16 }),
    ui.label({
      text = niri_configured and "niri config: ok" or "niri config: adding spawn line…",
      color = niri_configured and "on_surface_variant" or "destructive",
      fontSize = 12,
    }),
    ui.label({
      text = #entries .. " entries | toml: startup_entries.toml",
      color = "on_surface_variant",
      fontSize = 10,
    }),
    ui.separator({}),
    add_form(),
  }

  local ef = edit_form()
  if ef then table.insert(body, ef) end

  local sr = status_row()
  if sr then table.insert(body, sr) end

  local rows = entry_rows()
  if #rows == 0 then
    table.insert(body, ui.label({
      text = "No startup entries yet. Click Add entry above.",
      color = "on_surface_variant",
      fontSize = 12,
    }))
  else
    for _, r in ipairs(rows) do table.insert(body, r) end
  end

  panel.render(ui.column({
    padding = 20,
    gap = 12,
  }, body))
end

-- ----------------------------------------------------------------
-- Callbacks
-- ----------------------------------------------------------------

function onOpen(_context)
  PATHS = common.paths()

  -- Idempotent: the loader service already did this at shell start;
  -- running it again just re-reads the entries and re-checks the wiring.
  local loaded, added = common.initialize()
  entries = loaded
  niri_configured = common.has_spawn_line(PATHS.kdl)
  if added then
    set_status(true, "Added startup.sh spawn line to niri config.")
  else
    set_status(true, "Loaded " .. #entries .. " entries from startup_entries.toml")
  end

  status_msg = ""
  status_ok = true
  show_add_form = false
  edit_index = nil
  render()
end

function onClose()
end
