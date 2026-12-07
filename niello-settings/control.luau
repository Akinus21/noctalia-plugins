--!nonstrict
-- Niello Settings: control panel.
--
-- A thin view over the engine service (service.luau): everything the
-- panel shows comes from shared plugin state, and every change it
-- starts is a request the service executes. The panel itself never
-- runs the CLI.
--
-- What the panel shows is the LIVE system state (ground truth from
-- `niello-settings auth status`), which is not the same thing as the
-- declared preference in Settings -> Plugins -> Niello Settings: the
-- service applies the preference when it changes, and this panel can
-- also apply immediately with the buttons below.
--
-- v5 plugins can READ declared settings via noctalia.getConfig but
-- cannot write them; the persistent auth_method preference lives in
-- Settings -> Plugins -> Niello Settings.

local common = require("./common.luau")
local KEY = common.KEY

-- Panel-local state.
local is_open = false
local checked_cli = nil -- nil = unknown, false = not found, string = path

local function tr(path)
  return noctalia.tr(path) or path
end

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

local function installed()
  if checked_cli ~= nil then
    return checked_cli ~= false
  end
  local published = noctalia.state.get(KEY.cli_path)
  if type(published) == "string" then
    return published ~= ""
  end
  return false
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

-- ----------------------------------------------------------------
-- UI rows
-- ----------------------------------------------------------------

local function install_row()
  local ok = installed()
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
        and tr("settings.installed.label")
        or tr("settings.not_installed.label"),
      color = "on_surface_variant",
      maxWidth = 240,
      wrap = true,
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      text = tr("settings.recheck.label"),
      variant = "outline",
      controlSize = "sm",
      onClick = "onRecheck",
    }),
  })
end

local function method_value_text()
  local s = state_str(KEY.auth_status)
  if s == "duo" then
    return tr("settings.method_duo.label")
  elseif s == "password" then
    return tr("settings.method_password.label")
  elseif s == "not-installed" then
    return tr("settings.method_not_installed.label")
  elseif s == "mixed" then
    return tr("settings.method_mixed.label")
  end
  return tr("settings.method_unknown.label")
end

local function method_row()
  local s = state_str(KEY.auth_status)
  local children = {
    ui.label({
      text = tr("settings.auth_method.label"),
      fontWeight = "medium",
    }),
    ui.label({
      text = method_value_text(),
      color = "on_surface_variant",
      fontSize = 12,
      wrap = true,
      maxWidth = 400,
    }),
  }
  if s == "duo" or s == "password" then
    local prov = state_str(KEY.provisioned)
    children[#children + 1] = ui.label({
      text = prov == "yes"
        and tr("settings.provisioned_yes.label")
        or tr("settings.provisioned_no.label"),
      color = "on_surface_variant",
      fontSize = 12,
      wrap = true,
      maxWidth = 400,
    })
    if s == "duo" and prov == "no" then
      children[#children + 1] = ui.label({
        text = tr("settings.unprovisioned_note.label"),
        color = "on_surface_variant",
        fontSize = 11,
        wrap = true,
        maxWidth = 400,
      })
    end
  elseif s == "not-installed" then
    children[#children + 1] = ui.label({
      text = tr("settings.not_installed_note.label"),
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
    })
  elseif s == "mixed" then
    children[#children + 1] = ui.label({
      text = tr("settings.mixed_note.label"),
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
    })
  end
  return ui.column({ gap = 6 }, children)
end

local function status_row()
  local err = state_str(KEY.last_error)
  if err ~= "" then
    return ui.label({
      text = err,
      color = "destructive",
      fontSize = 12,
      wrap = true,
      maxWidth = 400,
    })
  end
  local msg = state_str(KEY.status)
  if msg == "" then
    return nil
  end
  return ui.label({
    text = is_busy() and "Working…" or msg,
    color = "on_surface_variant",
    fontSize = 12,
    wrap = true,
    maxWidth = 400,
  })
end

function render()
  local s = state_str(KEY.auth_status)
  local wired = s == "duo" or s == "password" or s == "mixed"
  panel.render(ui.scroll({
    padding = 20,
    gap = 16,
    stickToBottom = false,
  }, {
    install_row(),
    method_row(),
    ui.separator({ thickness = 1 }),
    ui.row({
      gap = 8,
    }, {
      ui.button({
        text = tr("settings.use_duo.label"),
        variant = "primary",
        enabled = installed() and wired and not is_busy() and s ~= "duo",
        onClick = "onUseDuo",
      }),
      ui.button({
        text = tr("settings.use_password.label"),
        variant = "outline",
        enabled = installed() and wired and not is_busy() and s ~= "password",
        onClick = "onUsePassword",
      }),
    }),
    ui.label({
      text = tr("settings.apply_note.label"),
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
    }),
    status_row(),
    ui.button({
      text = "Open settings",
      variant = "outline",
      enabled = not is_busy(),
      onClick = "onOpenSettings",
    }),
  }))
end

-- Re-render while open whenever the service publishes new state.
for _, key in ipairs({
  KEY.auth_status, KEY.provisioned, KEY.busy, KEY.cli_path,
  KEY.last_error, KEY.status,
}) do
  noctalia.state.watch(key, function()
    if is_open then
      render()
    end
  end)
end

-- ----------------------------------------------------------------
-- Callbacks (named globals, referenced from ui.* handlers)
-- ----------------------------------------------------------------

function onOpen(_context)
  is_open = true
  issue("refresh")
  common.with_cli(function(cli)
    checked_cli = cli or false
    if is_open then
      render()
    end
  end)
  render()
end

function onClose()
  is_open = false
end

function onRecheck()
  common.reset_cli()
  checked_cli = nil
  issue("refresh")
  common.with_cli(function(cli)
    checked_cli = cli or false
    if is_open then
      render()
    end
  end)
  render()
end

function onUseDuo()
  issue("apply", { method = "duo" })
end

function onUsePassword()
  issue("apply", { method = "password" })
end

function onOpenSettings()
  noctalia.openSettings()
end
