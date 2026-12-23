--!nonstrict
-- Spray Paint: control panel.
--
-- A thin view over the watcher service (service.luau): everything the
-- panel shows comes from shared plugin state, and every job it starts is
-- a request the service executes. The panel itself never runs the CLI
-- for mutations and never starts daemons. Recolored files are dropped
-- into the wallpaper folder by the service; whether the service also
-- applies them is the "auto_apply" setting's business, not the panel's.
--
-- v5 plugins can READ declared settings via noctalia.getConfig but
-- cannot write them; the persistent "enable_daemon" default lives in
-- Settings -> Plugins -> Spray Paint. The toggle here flips the runtime
-- switch (shared state) only.

local common = require("./common.luau")
local KEY = common.KEY

local WALLPAPER_EXTS = ".png .jpg .jpeg .webp .avif .bmp"

-- Panel-local state.
local is_open = false
local override = "" -- one-shot source path typed/picked in the panel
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

local function auto_enabled()
  local v = noctalia.state.get(KEY.auto)
  if v == nil then
    return noctalia.getConfig("enable_daemon") == true
  end
  return v == true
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

local function auto_row()
  local auto = auto_enabled()
  return ui.row({
    gap = 12,
    align = "center",
  }, {
    ui.toggle({
      checked = auto,
      enabled = not is_busy(),
      onChange = "onToggleAuto",
    }),
    ui.column({
      gap = 2,
      flexGrow = 1,
    }, {
      ui.label({
        text = tr("settings.enable_daemon.label"),
        fontWeight = "medium",
      }),
      ui.label({
        text = auto
          and tr("settings.daemon_running.label")
          or tr("settings.daemon_stopped.label"),
        color = "on_surface_variant",
        fontSize = 12,
      }),
      ui.label({
        text = "Runtime switch. Set the persistent default in Settings -> Spray Paint.",
        color = "on_surface_variant",
        fontSize = 11,
        wrap = true,
        maxWidth = 380,
      }),
    }),
  })
end

local function source_row()
  -- Deliberately does not call the getSetting-based current-wallpaper
  -- lookup: reading shell settings from the panel would make the host
  -- reload this panel whenever the wallpaper changes. The service
  -- publishes the source it used; before the first recolor, show the
  -- configured fallback.
  local last_source = state_str(KEY.last_source)
  local current = last_source ~= "" and last_source or (common.fallback_wallpaper() or "")
  return ui.column({
    gap = 6,
  }, {
    ui.label({
      text = "Source wallpaper",
      fontWeight = "medium",
    }),
    ui.label({
      text = current ~= "" and current or "No wallpaper detected.",
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
    }),
    ui.row({
      gap = 8,
      align = "center",
    }, {
      ui.input({
        value = override,
        placeholder = "One-shot override: paste a different image path",
        flexGrow = 1,
        enabled = installed() and not is_busy(),
        onChange = "onOverrideChange",
      }),
      ui.button({
        text = tr("settings.browse.label"),
        variant = "outline",
        controlSize = "md",
        enabled = installed() and not is_busy(),
        onClick = "onBrowse",
      }),
    }),
  })
end

local function output_row()
  local last_output = state_str(KEY.last_output)
  return ui.column({
    gap = 6,
  }, {
    ui.label({
      text = "Output folder (the wallpaper panel's folder)",
      fontWeight = "medium",
    }),
    ui.label({
      text = common.wallpaper_dir(),
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
    }),
    ui.label({
      text = last_output ~= ""
        and ("Last dropped: " .. last_output)
        or (noctalia.getConfig("auto_apply") == true
          and "Nothing dropped yet this session. Finished recolors are applied automatically (Auto apply is on)."
          or "Nothing dropped yet this session. Recolors are not applied automatically — pick the result in the wallpaper panel."),
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 400,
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
  panel.render(ui.scroll({
    padding = 20,
    gap = 16,
    stickToBottom = false,
  }, {
    install_row(),
    auto_row(),
    ui.separator({ thickness = 1 }),
    source_row(),
    output_row(),
    status_row(),
    ui.row({
      gap = 8,
    }, {
      ui.button({
        text = tr("settings.set.label"),
        variant = "primary",
        enabled = installed() and not is_busy(),
        onClick = "onRecolorNow",
      }),
      ui.button({
        text = "Open settings",
        variant = "outline",
        enabled = not is_busy(),
        onClick = "onOpenSettings",
      }),
    }),
    ui.row({
      gap = 8,
    }, {
      ui.button({
        text = tr("settings.recolor_icons.label"),
        variant = "outline",
        enabled = installed() and not is_busy(),
        onClick = "onRecolorIcons",
      }),
      ui.button({
        text = tr("settings.clear_icons_cache.label"),
        variant = "outline",
        enabled = installed() and not is_busy(),
        onClick = "onClearIconsCache",
      }),
    }),
    ui.button({
      text = tr("settings.clear_cache.label"),
      variant = "outline",
      enabled = installed() and not is_busy(),
      onClick = "onClearCache",
    }),
  }))
end

-- Re-render while open whenever the service publishes new state.
for _, key in ipairs({
  KEY.auto, KEY.busy, KEY.cli_path, KEY.last_output,
  KEY.last_source, KEY.last_error, KEY.status,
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
  override = ""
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
  common.with_cli(function(cli)
    checked_cli = cli or false
    if is_open then
      render()
    end
  end)
  render()
end

function onToggleAuto(value)
  -- onChange delivers toggle values as strings ("true"/"false").
  noctalia.state.set(KEY.auto, value == "true")
  render()
end

function onOverrideChange(value)
  override = value
end

function onBrowse()
  -- v5 plugins don't ship a native file picker (only colors via the
  -- host). Fall back to zenity / kdialog on PATH; if neither exists,
  -- instruct the user to paste the path.
  local has_zenity = noctalia.commandExists("zenity")
  local has_kdialog = noctalia.commandExists("kdialog")
  if not has_zenity and not has_kdialog then
    noctalia.notify(
      "Spray Paint",
      "Type or paste the wallpaper path directly. (No zenity/kdialog found.)"
    )
    return
  end
  local picker = has_zenity and "zenity" or "kdialog"
  local argv
  if picker == "zenity" then
    argv = {
      "zenity", "--file-selection",
      "--title=Choose wallpaper",
      "--file-filter=" .. WALLPAPER_EXTS,
    }
  else
    argv = {
      "kdialog", "--getopenfilename",
      ".", "*.png *.jpg *.jpeg *.webp *.avif *.bmp",
    }
  end
  noctalia.runAsync(argv, function(result)
    if result ~= nil and result.exitCode == 0 and result.stdout ~= nil then
      local path = result.stdout:gsub("%s+$", "")
      if path ~= "" then
        override = path
      end
    end
    if is_open then
      render()
    end
  end)
end

function onRecolorNow()
  local src = nil
  if override ~= "" then
    src = override
  end
  issue("recolor", { source = src })
end

function onRecolorIcons()
  issue("icons")
end

function onClearIconsCache()
  issue("clean", { target = "icons" })
end

function onClearCache()
  issue("clean", { target = "wallpapers" })
end

function onOpenSettings()
  noctalia.openSettings()
end
