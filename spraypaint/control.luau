--!nonstrict
-- Spray Paint: control panel.
--
-- Renders install status, unified daemon toggle, wallpaper picker,
-- set, recolor icons, and cache management. Re-renders on every state change
-- so the indicator tracks the service without polling.
--
-- v5 plugins can READ declared settings via noctalia.getConfig but cannot
-- write them. Settings UI (Settings -> Plugins -> Spray Paint) is the only
-- way to persist changes to enable_daemon / last_wallpaper.
-- The panel input is therefore:
--   - seeded from the last_wallpaper setting at onOpen
--   - editable for one-shot "Set" operations (the value persists for the
--     lifetime of the panel and is written to a plugin-data-dir override
--     file so reopening the panel preserves it)
--   - "Open settings" launches Settings -> Spray Paint so the user can
--     promote the picked path to the canonical daemon wallpaper.

local STATE_KEY = "daemon_running"
local GTKD_ENABLED_KEY = "gtkd_was_enabled"
local OVERRIDE_FILENAME = "wallpaper-override"
local WALLPAPER_EXTS = ".png .jpg .jpeg .webp .avif .bmp"

-- State (lives for the lifetime of the panel entry).
local installed = false
local running = false
local wallpaper = ""        -- panel-local wallpaper path (input field)
local canonical = ""        -- last_wallpaper from declared setting
local busy = false
local status_message = ""

local function tr(path)
  return noctalia.tr(path) or path
end

local function err_tr(path)
  return noctalia.tr(path) or path
end

local function expand_path(raw)
  if raw == nil or raw == "" then
    return ""
  end
  if string.sub(raw, 1, 1) == "~" then
    return noctalia.expandPath(raw)
  end
  return raw
end

local function override_path()
  local dir = noctalia.pluginDataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/" .. OVERRIDE_FILENAME
end

local function read_override()
  local p = override_path()
  if p == nil then
    return ""
  end
  local content = noctalia.readFile(p)
  if content == nil then
    return ""
  end
  -- Trim trailing whitespace/newlines that may have crept in.
  return (content:gsub("%s+$", ""))
end

local function write_override(value)
  local p = override_path()
  if p == nil then
    return
  end
  if value == nil or value == "" then
    noctalia.removeFile(p)
    return
  end
  noctalia.writeFile(p, value)
end

local function refresh_canonical()
  canonical = expand_path(noctalia.getConfig("last_wallpaper"))
end

-- Resolve the akspraypaint binary once, and remember the answer.
-- A bare-name lookup is not enough: Noctalia's session PATH often
-- lacks the install prefix (Homebrew's /home/linuxbrew/.linuxbrew/bin
-- is the common case — interactive shells source brew's shellenv,
-- the session does not), which made every call below fail with
-- command-not-found while the same commands worked in a terminal.
-- Mirrors the fallback chain the old QML plugin used.
local cli_path = nil
local cli_resolved = false

local function resolve_cli()
  if cli_resolved then
    return cli_path
  end
  cli_resolved = true
  local found = noctalia.runSync({
    "sh", "-c",
    "command -v akspraypaint 2>/dev/null || for d in /home/linuxbrew/.linuxbrew/bin \"$HOME/.local/bin\" /usr/local/bin; do if [ -x \"$d/akspraypaint\" ]; then echo \"$d/akspraypaint\"; break; fi; done",
  })
  if found ~= nil and found.stdout ~= nil then
    local p = (found.stdout:gsub("%s+$", ""))
    if p ~= "" then
      cli_path = p
    end
  end
  return cli_path
end

local function check_install()
  installed = resolve_cli() ~= nil
end

local function refresh_running()
  -- Check if akspraypaint gtkd is actually running
  local alive = noctalia.runSync({
    "sh", "-c", "pkill -0 -f 'akspraypaint gtkd' 2>/dev/null && echo alive || echo dead"
  })
  running = (alive ~= nil and alive.stdout ~= nil and string.find(alive.stdout, "alive") ~= nil)
end

local function set_status_message(ok, detail)
  if ok then
    status_message = "Wallpaper set."
  else
    status_message = detail or err_tr("errors.wallpaper_missing")
  end
end

local function recolor_once(path)
  if path == "" then
    set_status_message(false, err_tr("errors.wallpaper_missing"))
    render()
    return
  end
  local cli = resolve_cli()
  if cli == nil then
    set_status_message(false, "akspraypaint not found")
    render()
    return
  end
  busy = true
  render()
  noctalia.runAsync({
    cli, "run", "--wallpaper", path, "--no-cache",
  }, function(result)
    busy = false
    if result ~= nil and result.exitCode == 0 then
      set_status_message(true)
    else
      set_status_message(false, result and result.stderr or "unknown error")
    end
    render()
  end)
end

-- Config path for akspraypaint gtkd (gtk-bridge.toml)
local CONFIG_DIR = noctalia.expandPath("~/.config/akspraypaint")
local CONFIG_PATH = CONFIG_DIR .. "/gtk-bridge.toml"

-- Config is written inline in write_gtkd_config_and_start() for proper sequencing.

local function write_gtkd_config_and_start()
  local cli = resolve_cli()
  if cli == nil then
    noctalia.notifyError("Spray Paint", "akspraypaint not found")
    render()
    return
  end
  busy = true
  render()
  -- Write config file synchronously via sh -c, then start gtkd after config exists
  local config_lines = {
    "[settings]",
    "wallpaper = true",
    "icons = true",
    "flatpak = false",
    "gtk_theme = true",
    "cursor_theme = true",
    "font = false",
    "color_scheme = true",
    "",
    "[watch]",
    'apps = ["nemo"]',
    "",
    "[poll]",
    "interval_ms = 2000",
    "launch_grace_ms = 2500",
  }
  local config_content = table.concat(config_lines, "\n")
  -- Write config then immediately start gtkd in the same shell command
  local sh_cmd = (
    "mkdir -p " .. CONFIG_DIR .. " && " ..
    "printf '%s' " .. string.format("%q", config_content) .. " > " .. CONFIG_PATH .. " && " ..
    cli .. " gtkd"
  )
  noctalia.runAsync({ "sh", "-c", sh_cmd }, function(result)
    busy = false
    if result ~= nil and result.exitCode ~= 0 then
      noctalia.notifyError(
        "Spray Paint",
        "akspraypaint gtkd failed: " .. (result.stderr or "unknown")
      )
    end
    render()
  end)
end

local function stop_gtkd()
  busy = true
  render()
  noctalia.runAsync({
    "sh", "-c",
    "pkill -f 'akspraypaint gtkd' 2>/dev/null; rm -f " .. CONFIG_DIR .. "/gtk-bridge.toml"
  }, function()
    busy = false
    render()
  end)
end

local function clear_cache()
  busy = true
  render()
  noctalia.runAsync({
    "sh", "-c",
    "pkill -f 'akspraypaint gtkd' 2>/dev/null; rm -rf " .. CONFIG_DIR
  }, function()
    busy = false
    noctalia.log("spraypaint: cache cleared at " .. CONFIG_DIR)
    render()
  end)
end

-- UI building blocks. Constructing the tree directly per render keeps the
-- UI in sync with state without bookkeeping which props need updating.

local function install_row()
  return ui.row({
    gap = 12,
    align = "center",
    padding = 12,
    fill = "surface_variant",
    radius = 8,
  }, {
    ui.glyph({
      name = installed and "check" or "x",
      size = 16,
      color = installed and "primary" or "destructive",
    }),
    ui.label({
      text = installed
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

local function daemon_row()
  return ui.row({
    gap = 12,
    align = "center",
  }, {
    ui.toggle({
      checked = running,
      enabled = installed and not busy,
      onChange = "onToggleDaemon",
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
        text = running
          and tr("settings.daemon_running.label")
          or tr("settings.daemon_stopped.label"),
        color = "on_surface_variant",
        fontSize = 12,
      }),
    }),
  })
end

local function wallpaper_row()
  return ui.column({
    gap = 6,
  }, {
    ui.label({
      text = tr("settings.last_wallpaper.label"),
      fontWeight = "medium",
    }),
    ui.row({
      gap = 8,
      align = "center",
    }, {
      ui.input({
        value = wallpaper,
        placeholder = canonical ~= ""
          and ("Saved wallpaper: " .. canonical)
          or tr("settings.last_wallpaper.description"),
        flexGrow = 1,
        enabled = installed and not busy,
        onChange = "onWallpaperChange",
      }),
      ui.button({
        text = tr("settings.browse.label"),
        variant = "outline",
        controlSize = "md",
        enabled = installed and not busy,
        onClick = "onBrowse",
      }),
    }),
    ui.label({
      text = "The input is a one-shot path. Click Set to recolor once. "
        .. "Promote it to the daemon wallpaper via Settings -> Spray Paint.",
      color = "on_surface_variant",
      fontSize = 11,
      wrap = true,
      maxWidth = 380,
    }),
  })
end

local function status_row()
  if status_message == "" then
    return nil
  end
  return ui.label({
    text = status_message,
    color = "on_surface_variant",
    fontSize = 12,
  })
end

function render()
  refresh_canonical()
  refresh_running()
  panel.render(ui.scroll({
    padding = 20,
    gap = 16,
    stickToBottom = false,
  }, {
    install_row(),
    daemon_row(),
    ui.separator({ thickness = 1 }),
    wallpaper_row(),
    status_row(),
    ui.row({
      gap = 8,
    }, {
      ui.button({
        text = tr("settings.set.label"),
        variant = "primary",
        enabled = installed and wallpaper ~= "" and not busy,
        onClick = "onSet",
      }),
      ui.button({
        text = "Open settings",
        variant = "outline",
        enabled = not busy,
        onClick = "onOpenSettings",
      }),
    }),
    ui.row({
      gap = 8,
    }, {
      ui.button({
        text = tr("settings.recolor_icons.label"),
        variant = "outline",
        enabled = installed and not busy,
        onClick = "onRecolorIcons",
      }),
      ui.button({
        text = tr("settings.clear_icons_cache.label"),
        variant = "outline",
        enabled = installed and not busy,
        onClick = "onClearIconsCache",
      }),
    }),
    ui.button({
      text = tr("settings.clear_cache.label"),
      variant = "outline",
      enabled = installed and not busy,
      onClick = "onClearCache",
    }),
  }))
end

-- Global callbacks (referenced by name from ui.* onClick / onChange).
-- Using named handlers avoids re-binding closures across re-renders.

function onOpen(_context)
  status_message = ""
  check_install()
  -- Seed the panel-local input from the override file (preferred) so a
  -- picked path survives close/reopen, then fall back to the canonical
  -- setting.
  local override = read_override()
  if override ~= "" then
    wallpaper = override
  else
    wallpaper = canonical
  end
  -- If gtkd was enabled before a restart/logout, restore it
  local was_enabled = noctalia.state.get(GTKD_ENABLED_KEY) == true
  if was_enabled then
    local alive = noctalia.runSync({
      "sh", "-c", "pkill -0 -f 'akspraypaint gtkd' 2>/dev/null && echo alive || echo dead"
    })
    if alive == nil or alive.stdout == nil or string.find(alive.stdout, "alive") == nil then
      write_gtkd_config_and_start()
    end
  end
  render()
end

function onClose()
  -- Nothing to release: no file watchers or open streams owned by the panel.
end

function onRecheck()
  check_install()
  render()
end

function onToggleDaemon(value)
  -- onChange delivers toggle values as strings ("true"/"false").
  -- Starts or stops akspraypaint gtkd (handles both wallpaper and icon recolor).
  if value == "true" then
    noctalia.state.set(GTKD_ENABLED_KEY, true)
    write_gtkd_config_and_start()
  else
    noctalia.state.set(GTKD_ENABLED_KEY, false)
    stop_gtkd()
  end
end

function onWallpaperChange(value)
  -- ui.input is uncontrolled: value seeds the field, edits arrive here.
  -- Persist to the override file so reopen preserves the choice. The
  -- canonical setting remains whatever the user configured in Settings.
  wallpaper = value
  write_override(value)
end

function onBrowse()
  -- v5 plugins don't ship a native file picker (only colors via the host).
  -- Fall back to zenity / kdialog on PATH; if neither exists, instruct the
  -- user to paste the path.
  local has_zenity = noctalia.commandExists("zenity")
  local has_kdialog = noctalia.commandExists("kdialog")
  if not has_zenity and not has_kdialog then
    noctalia.notify(
      "Spray Paint",
      "Type or paste the wallpaper path directly. (No zenity/kdialog found.)"
    )
    return
  end
  busy = true
  render()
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
    busy = false
    if result ~= nil and result.exitCode == 0 and result.stdout ~= nil then
      local path = result.stdout:gsub("%s+$", "")
      if path ~= "" then
        wallpaper = path
        write_override(path)
      end
    end
    render()
  end)
end

function onSet()
  recolor_once(wallpaper)
end

function onOpenSettings()
  -- Opens the user's settings UI on this plugin's own page. Used to
  -- promote the panel-picked wallpaper to the canonical daemon setting.
  noctalia.openSettings()
end

function onClearCache()
  clear_cache()
end

function onRecolorIcons()
  local cli = resolve_cli()
  if cli == nil then
    noctalia.notifyError("Spray Paint", "akspraypaint not found")
    return
  end
  busy = true
  render()
  noctalia.runAsync({ cli, "icons", "recolor" }, function(result)
    busy = false
    if result ~= nil and result.exitCode == 0 then
      noctalia.notify("Spray Paint", "Icons recolored to PurpleHaze.")
    else
      noctalia.notifyError(
        "Spray Paint",
        "Icons recolor failed: " .. (result and result.stderr or "unknown")
      )
    end
    render()
  end)
end

function onClearIconsCache()
  local cli = resolve_cli()
  if cli == nil then
    return
  end
  busy = true
  render()
  noctalia.runAsync({ cli, "icons", "clean" }, function(result)
    busy = false
    noctalia.log("spraypaint: icons cache cleared")
    render()
  end)
end

-- Toggle reflects live process state via refresh_running() on every render.
