--!nonstrict
-- Spray Paint: watcher service.
--
-- This service is the plugin's engine: it starts with the shell (no
-- panel needs to be opened), resolves the akspraypaint CLI, and watches
-- the Noctalia palette (colors.json) and the current wallpaper. When the
-- theme changes it recolors the current wallpaper — palette from
-- Noctalia, recolor by the CLI — and drops the fresh file into the
-- active Noctalia wallpaper directory (noctalia.wallpaperDirectory()),
-- with that directory as the CLI's working directory.
--
-- When the "auto_apply" setting is on, a finished recolor is also
-- applied as the wallpaper (via `noctalia msg wallpaper-set`); with it
-- off, the dropped file waits in the wallpaper folder to be picked
-- from the wallpaper panel, as before.
--
-- The control panel issues jobs through the shared "request" state key;
-- this service is the only entry that runs the CLI.

local common = require("./common.luau")
local KEY = common.KEY

local COLORS_PATH = noctalia.expandPath("~/.config/noctalia/colors.json")

local busy = false
local initial_done = false
local startup_pending = false -- startup recolor waits for outputs
local pending_ticks = 0
local last_colors = nil -- last seen colors.json content
local last_wp = nil -- last seen current-wallpaper path

local function set_status(msg)
  noctalia.state.set(KEY.status, msg)
end

local function set_error(msg)
  noctalia.state.set(KEY.last_error, msg or "")
end

local function set_busy(value)
  busy = value
  noctalia.state.set(KEY.busy, value)
end

-- ----------------------------------------------------------------
-- Source selection
-- ----------------------------------------------------------------

local function source_file()
  local dir = noctalia.pluginDataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/source.txt"
end

local function stored_source()
  local p = source_file()
  if p == nil then
    return nil
  end
  local content = noctalia.readFile(p)
  if content == nil then
    return nil
  end
  content = (content:gsub("%s+$", ""))
  if content == "" then
    return nil
  end
  return content
end

-- True when `path` is one of this plugin's own dropped recolors
-- (the CLI names them <stem>-spraypaint.<ext>).
local function is_own_output(path)
  if path == nil then
    return false
  end
  local base = path:match("([^/]+)$") or path
  local stem = base:match("^(.*)%.[^%.]+$") or base
  -- "-spraypaint" is 11 characters. This check used to take the last
  -- 12, so it never matched: the watcher happily recolored its own
  -- recolors, generation after generation, each pass degrading the
  -- image further (the chain of <name>-spraypaint-spraypaint... files
  -- in the wallpaper folder, and a big part of why recolors looked
  -- washed out in practice).
  return stem:sub(-11) == "-spraypaint"
end

-- The original a recolor was made from, recovered mechanically:
-- strip every trailing "-spraypaint" group off the stem. Unlike the
-- recorded source (source.txt), this cannot be poisoned by a bad run
-- that wrote a recolor's path into it — the chain of suffixes is the
-- history.
local function original_of(path)
  local dir = path:match("^(.*)/[^/]+$") or ""
  local base = path:match("([^/]+)$") or path
  local stem = base:match("^(.*)%.[^%.]+$") or base
  local ext = base:match("%.([^%.]+)$")
  while stem:sub(-11) == "-spraypaint" do
    stem = stem:sub(1, -12)
  end
  if dir ~= "" then
    dir = dir .. "/"
  end
  if ext ~= nil then
    return dir .. stem .. "." .. ext
  end
  return dir .. stem
end

-- Decide which file to recolor. When the current wallpaper is one of
-- our own outputs, recolor the recorded original instead of recoloring
-- a recolor; when no original is known, refuse rather than degrade the
-- image chain.
local function pick_source(override)
  if override ~= nil and override ~= "" then
    return override
  end
  local cur = common.current_wallpaper()
  if cur == nil or cur == "" then
    cur = common.fallback_wallpaper()
  end
  if cur == nil or cur == "" then
    -- Last resort: the original we recorded on a previous run.
    local orig = stored_source()
    if orig ~= nil and noctalia.fileExists(orig) then
      return orig
    end
    return nil
  end
  if is_own_output(cur) then
    local orig = original_of(cur)
    if orig ~= cur and noctalia.fileExists(orig) then
      return orig
    end
    local stored = stored_source()
    if stored ~= nil and not is_own_output(stored) and noctalia.fileExists(stored) then
      return stored
    end
    return nil
  end
  return cur
end

-- ----------------------------------------------------------------
-- Jobs
-- ----------------------------------------------------------------

local function do_recolor(reason, override)
  if busy then
    return
  end
  local source = pick_source(override)
  -- Belt and braces: never feed the CLI one of our own recolors, even
  -- via a panel override that names one directly. Resolve to the
  -- mechanical original (or a clean recorded source); refuse if
  -- neither exists.
  if is_own_output(source) then
    local orig = original_of(source)
    local stored = stored_source()
    if orig ~= source and noctalia.fileExists(orig) then
      source = orig
    elseif stored ~= nil and stored ~= source and not is_own_output(stored)
      and noctalia.fileExists(stored) then
      source = stored
    else
      set_status("Refusing to recolor a recolor.")
      return
    end
  end
  if source == nil then
    set_status("No source wallpaper to recolor.")
    return
  end
  set_busy(true)
  common.with_cli(function(cli)
    if cli == nil then
      set_busy(false)
      set_error("akspraypaint not found")
      set_status("akspraypaint is not installed.")
      return
    end
    local dir = common.wallpaper_dir()
    noctalia.mkdirAll(dir)
    common.run_recolor(cli, source, dir, function(result)
      set_busy(false)
      if result ~= nil and result.exitCode == 0 then
        -- The CLI prints the dropped file's path on stdout.
        local out = (result.stdout or ""):gsub("%s+$", "")
        local dropped = out:match("([^\n]+)$") or ""
        noctalia.state.set(KEY.last_output, dropped)
        noctalia.state.set(KEY.last_source, source)
        set_error("")
        local sf = source_file()
        if sf ~= nil then
          noctalia.writeFile(sf, source)
        end
        noctalia.log("spraypaint: recolored " .. source .. " -> " .. dropped)
        if noctalia.getConfig("auto_apply") == true and dropped ~= "" then
          common.apply_wallpaper(dropped, function(ok)
            if ok then
              set_status("Recolored (" .. reason .. ") and applied: " .. dropped)
              noctalia.log("spraypaint: applied " .. dropped)
            else
              set_error("auto-apply failed: noctalia msg wallpaper-set did not succeed")
              set_status("Recolored (" .. reason .. "), but auto-apply failed: " .. dropped)
              noctalia.log("spraypaint: auto-apply FAILED for " .. dropped)
            end
          end)
        else
          set_status("Recolored (" .. reason .. "): " .. dropped)
        end
      else
        local err = (result and result.stderr) or "unknown error"
        set_error(err)
        set_status("Recolor failed.")
        noctalia.log("spraypaint: recolor failed: " .. err)
      end
    end)
  end)
end

local function do_icons()
  if busy then
    return
  end
  set_busy(true)
  common.with_cli(function(cli)
    if cli == nil then
      set_busy(false)
      set_error("akspraypaint not found")
      return
    end
    common.run_icons(cli, function(result)
      set_busy(false)
      if result ~= nil and result.exitCode == 0 then
        set_error("")
        set_status("Icons recolored.")
        noctalia.notify("Spray Paint", "Icons recolored to the active theme.")
      else
        local err = (result and result.stderr) or "unknown error"
        set_error(err)
        set_status("Icon recolor failed.")
      end
    end)
  end)
end

local function do_clean(target)
  if busy then
    return
  end
  if target ~= "icons" and target ~= "wallpapers" and target ~= "all" then
    target = "all"
  end
  set_busy(true)
  common.with_cli(function(cli)
    if cli == nil then
      set_busy(false)
      set_error("akspraypaint not found")
      return
    end
    common.run_clean(cli, target, function(result)
      set_busy(false)
      if result ~= nil and result.exitCode == 0 then
        set_error("")
        set_status("Cache cleared (" .. target .. ").")
        noctalia.log("spraypaint: cache cleared (" .. target .. ")")
      else
        set_error((result and result.stderr) or "unknown error")
        set_status("Clear cache failed.")
      end
    end)
  end)
end

-- ----------------------------------------------------------------
-- Panel requests (never replay one that predates this service load)
-- ----------------------------------------------------------------

local existing = noctalia.state.get(KEY.request)
local last_seq = 0
if type(existing) == "table" and type(existing.seq) == "number" then
  last_seq = existing.seq
end

noctalia.state.watch(KEY.request, function(cmd)
  if type(cmd) ~= "table" or type(cmd.seq) ~= "number" or cmd.seq <= last_seq then
    return
  end
  last_seq = cmd.seq
  if cmd.kind == "recolor" then
    do_recolor("manual", cmd.source)
  elseif cmd.kind == "icons" then
    do_icons()
  elseif cmd.kind == "clean" then
    do_clean(cmd.target)
  end
end)

-- ----------------------------------------------------------------
-- Automatic mode
-- ----------------------------------------------------------------

local function auto_enabled()
  local v = noctalia.state.get(KEY.auto)
  if v == nil then
    v = noctalia.getConfig("enable_daemon") == true
    noctalia.state.set(KEY.auto, v)
  end
  return v == true
end

local function publish_running()
  noctalia.state.set(KEY.running, auto_enabled())
end

noctalia.state.watch(KEY.auto, function()
  publish_running()
end)

-- The Settings page owns the persistent default. onConfigChanged can
-- also fire for unrelated shell-setting changes, so only follow it when
-- the plugin's own setting actually changed — a runtime toggle from
-- the panel must not be snapped back by an unrelated change.
local last_setting = noctalia.getConfig("enable_daemon") == true

function onConfigChanged()
  local now = noctalia.getConfig("enable_daemon") == true
  if now ~= last_setting then
    last_setting = now
    noctalia.state.set(KEY.auto, now)
    publish_running()
  end
end

-- ----------------------------------------------------------------
-- Watch loop: palette changes and wallpaper changes
-- ----------------------------------------------------------------

function update()
  local content = noctalia.readFile(COLORS_PATH)
  local wp = common.current_wallpaper()

  if not initial_done then
    initial_done = true
    last_colors = content
    last_wp = wp
    publish_running()
    -- Run the flow once at shell start so a fresh recolor is waiting in
    -- the wallpaper folder — but outputs may not be enumerated yet this
    -- early, in which case the current wallpaper is not resolvable and
    -- the recolor would use the fallback source. Defer to the first
    -- tick that can see a wallpaper (bounded: ~15s, then fall back).
    startup_pending = auto_enabled()
    return
  end

  if startup_pending then
    if wp ~= nil or pending_ticks >= 5 then
      startup_pending = false
      if auto_enabled() then
        do_recolor("startup")
      end
    else
      pending_ticks = pending_ticks + 1
    end
  end

  local theme_changed = content ~= nil and last_colors ~= nil and content ~= last_colors
  if content ~= nil then
    last_colors = content
  end
  local wp_changed = wp ~= nil and last_wp ~= nil and wp ~= last_wp and not is_own_output(wp)
  if wp ~= nil then
    last_wp = wp
  end

  if (theme_changed or wp_changed) and auto_enabled() then
    do_recolor(theme_changed and "theme change" or "wallpaper change")
  end
end

function onExit(_signal, _reason)
  noctalia.state.set(KEY.running, false)
  noctalia.state.set(KEY.busy, false)
end

-- Startup: publish state and resolve the CLI up front so the panel and
-- the widget are truthful from the first second.
publish_running()
set_busy(false)
common.with_cli(function(cli)
  if cli ~= nil then
    noctalia.log("spraypaint: watcher service up, CLI at " .. cli)
  else
    noctalia.log("spraypaint: watcher service up, akspraypaint NOT found")
    set_error("akspraypaint not found")
    set_status("akspraypaint is not installed.")
  end
end)

noctalia.setUpdateInterval(3000)
