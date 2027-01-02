--!nonstrict
-- Spray Paint: service.
--
-- This service is the plugin's engine: it starts with the shell (no
-- panel needs to be opened), resolves the akspraypaint CLI, runs the
-- panel's jobs, and does one catch-up recolor at shell start.
--
-- Theme changes are NOT watched by this service. Noctalia's own
-- theme-change hooks (colors_changed and theme_mode_changed) run
-- the orchestrator script this plugin installs at
-- ~/.local/bin/noctalia-recolor-apply, which recolors the wallpaper
-- through the CLI and the web app icons through
-- `ingot autocolor apply`. Wallpaper picks are not watched either:
-- Noctalia's wallpaper_changed hook runs a second, wallpaper-only
-- script (~/.local/bin/noctalia-recolor-wallpaper) that adopts the
-- picked file as the recolor base and applies its recolor, so a
-- manual pick in the wallpaper chooser replaces the base instead
-- of being overwritten by the next theme change's recolor of the
-- old base. The service keeps the hook entries in step with the
-- "enable_daemon" setting: present while automatic recoloring is
-- on, removed when it is turned off.
--
-- (Up to 1.3.2 this service polled colors.json every 3s and diffed
-- its content in memory. That watcher could not see mode flips at
-- all — the palette file the template renders carries the same
-- values in light and dark mode — and its baseline reset on every
-- plugin reload, so a change landing during a reload was silently
-- swallowed; the recolors that did fire were mostly this service's
-- own startup catch-up after each reload.)
--
-- A recolor drops the fresh file into the active Noctalia
-- wallpaper directory (noctalia.wallpaperDirectory()), with that
-- directory as the CLI's working directory. When the "auto_apply"
-- setting is on, a finished recolor is also applied as the
-- wallpaper (via `noctalia msg wallpaper-set`); with it off, the
-- dropped file waits in the wallpaper folder to be picked from
-- the wallpaper panel, as before.
--
-- The control panel issues jobs through the shared "request" state
-- key; this service is the only entry that runs the CLI.

local common = require("./common.luau")
local KEY = common.KEY

local busy = false
local initial_done = false
local startup_pending = false -- startup recolor waits for outputs
local pending_ticks = 0
local sync_hooks -- forward declaration; defined in the hooks section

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
          -- Noctalia caches the wallpaper image by path, so
          -- setting the path already showing does not reload
          -- the new bytes (see the hook script's apply for the
          -- live failure). Cycle through the source first: the
          -- final set is a genuine path change and forces the
          -- reload.
          common.apply_wallpaper(source, function()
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
  sync_hooks(auto_enabled())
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
-- Theme + wallpaper hooks: the hook scripts + Noctalia hook entries
-- ----------------------------------------------------------------
--
-- The first script below is the trigger path for automatic
-- recolors on theme changes. It is written to
-- ~/.local/bin/noctalia-recolor-apply and registered in Noctalia's
-- hooks settings for the colors_changed and theme_mode_changed
-- events while automatic recoloring is on. It recolors the
-- wallpaper via the akspraypaint CLI, the web app icons via
-- `ingot autocolor apply`, and standalone raster icons (the flux
-- tray icon) via `akspraypaint icons recolor-raster`, logging to
-- ~/.local/state/noctalia/recolor-apply.log. It re-execs itself
-- as a transient systemd user unit so the shell restart a
-- successful icon apply causes cannot kill it mid-run, and it
-- serializes runs with an flock (a lock directory stranded a
-- killed run's lock in 1.4.0 — see the script's own comments).
--
-- The second script is the trigger path for wallpaper picks. It
-- is written to ~/.local/bin/noctalia-recolor-wallpaper and
-- registered for the wallpaper_changed event. It runs ONLY the
-- wallpaper flow (icons follow the theme, not the wallpaper, and
-- an icon pass can restart the shell — far too heavy an echo for
-- a wallpaper set), adopting the picked file as the base. It
-- shares the first script's flock, state and log, so the two
-- serialize against each other.

local HOOK_SCRIPT_PATH = noctalia.expandPath("~/.local/bin/noctalia-recolor-apply")
local WP_HOOK_SCRIPT_PATH = noctalia.expandPath("~/.local/bin/noctalia-recolor-wallpaper")
local HOOK_BINDINGS = {
  { event = "colors_changed", path = HOOK_SCRIPT_PATH },
  { event = "theme_mode_changed", path = HOOK_SCRIPT_PATH },
  { event = "wallpaper_changed", path = WP_HOOK_SCRIPT_PATH },
}

local HOOK_SCRIPT = [==[#!/bin/sh
# noctalia-recolor-apply — recolor the wallpaper, the web app
# icons and standalone raster icons to the active Noctalia theme.
#
# Run by Noctalia's own theme-change hooks (hooks.colors_changed
# and hooks.theme_mode_changed in settings.toml). The SprayPaint
# plugin (akinus/spraypaint) writes this file and keeps the hook
# entries in step with its "enable_daemon" setting; see that
# plugin's service.luau. Self-contained on purpose: it talks to
# the shell only through `noctalia msg` and to the recolor
# engines only through their CLIs, so it works with every panel
# and window closed.
set -u
PATH="$HOME/.local/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

STATE="$HOME/.local/state/noctalia"
LOG="$STATE/recolor-apply.log"
SETTINGS="$STATE/settings.toml"
DATA="$STATE/plugins/data/akinus/spraypaint"
COLORS="$HOME/.config/noctalia/colors.json"
mkdir -p "$STATE"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"; }

# Noctalia caches a wallpaper's decoded image by path for the
# whole session: once a path has been shown, setting it again
# never reloads the file, however its bytes change. (Live
# failure, 2027-01-01: theme flips rewrote the recolor in
# place and logged "applied" while the screen kept the first
# render loaded that session.) Applies therefore go through
# a content-addressed copy under the live dir: the path is a
# pure function of the recolor's bytes, so it is a path the
# session has never loaded exactly when the bytes are new.
LIVE_DIR="$HOME/.cache/akspraypaint/live"
live_path_for() {
  h=$(md5sum "$1" 2>/dev/null | cut -c1-12)
  if [ -z "$h" ]; then
    printf '%s' "$1"
    return
  fi
  mkdir -p "$LIVE_DIR"
  lb=${1##*/}; lstem=${lb%.*}; lext=${lb##*.}
  # The name must still end in -spraypaint before the
  # extension: every own-output check in this plugin (the
  # daemon's is_own_output, both scripts' recolor guards)
  # recognises recolors by that suffix, and a name ending in
  # the hash was treated as an original and recolored (live
  # failure, 2027-01-01, on shell restart).
  lstem=${lstem%-spraypaint}
  lp="$LIVE_DIR/$lstem-$h-spraypaint.$lext"
  if [ ! -f "$lp" ]; then
    cp "$1" "$lp"
  fi
  printf '%s' "$lp"
}

# Detach into a transient user unit. A successful icon apply
# restarts the shell, and a process still running as the
# shell's child dies with it — mid-run. As its own unit this
# script survives shell restarts. (The first version ran
# inline under the shell and was killed by exactly that
# restart, stranding its lock; see the flock note below.)
if [ "${RECOLOR_DETACHED:-}" != "1" ] && command -v systemd-run >/dev/null 2>&1; then
  if systemd-run --user --quiet --collect \
      --unit="noctalia-recolor-apply-$(date +%s)-$$" \
      --setenv=RECOLOR_DETACHED=1 \
      --setenv=XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
      --setenv=DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
      --setenv=WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
      --setenv=DISPLAY="${DISPLAY:-}" \
      "$0" "$@" 2>>"$LOG"; then
    exit 0
  fi
  log "detach via systemd-run failed; running inline"
fi

# One run at a time. The lock is an flock held on an open fd:
# the kernel releases it when the holder dies, however it
# dies. (The first version used a lock directory removed by
# an EXIT trap; a killed run never ran the trap and every
# later run skipped forever.)
[ -d "$STATE/recolor-apply.lock" ] && rmdir "$STATE/recolor-apply.lock" 2>/dev/null
exec 9>"$STATE/recolor-apply.lock"
if ! flock -n 9; then
  log "skip: another run is in progress"
  exit 0
fi

# Master switch: the plugin's persisted enable_daemon setting.
# (The plugin also removes the hook entries when it is turned
# off; this guards a leftover hook entry after the plugin is
# removed.)
plugin_setting() {
  awk -v key="$1" '
    /^\[plugin_settings\."akinus\/spraypaint"\]/ { in_sec = 1; next }
    /^\[/ { in_sec = 0 }
    in_sec && $0 ~ "^" key " = " { sub("^" key " = ", ""); print; exit }
  ' "$SETTINGS" 2>/dev/null
}
if [ "$(plugin_setting enable_daemon)" != "true" ]; then
  log "skip: spraypaint enable_daemon is off"
  exit 0
fi

# A hook can fire a moment before the palette file lands; if
# colors.json is clearly older than this run, give it a short
# grace period to catch up.
now=$(date +%s)
mt=$(stat -c %Y "$COLORS" 2>/dev/null || echo 0)
waited=0
while [ "$mt" -lt $((now - 3)) ] && [ "$waited" -lt 6 ]; do
  sleep 0.5
  waited=$((waited + 1))
  mt=$(stat -c %Y "$COLORS" 2>/dev/null || echo 0)
done

do_run() {
  # --- wallpaper -------------------------------------------------
  NOCTALIA=$(command -v noctalia || true)
  CLI=$(command -v akspraypaint || true)
  if [ -n "$NOCTALIA" ] && [ -n "$CLI" ]; then
    CUR=$("$NOCTALIA" msg wallpaper-get 2>/dev/null | head -1)
    BASE=""
    case "$CUR" in
      "$HOME/.cache/akspraypaint/live/"*)
        # Our own content-addressed apply path is showing:
        # the base is the recorded one.
        if [ -s "$DATA/source.txt" ]; then
          BASE=$(cat "$DATA/source.txt")
        fi
        ;;
      *-spraypaint.*)
        # Our own recolor is showing: recolor its original,
        # never the recolor itself.
        if [ -s "$DATA/source.txt" ]; then
          BASE=$(cat "$DATA/source.txt")
        fi
        if [ -z "$BASE" ] || [ ! -f "$BASE" ]; then
          # Mechanical fallback: strip -spraypaint suffixes
          # and search the places originals live (beside the
          # recolor, then the picture folders) — the
          # original is not necessarily beside the recolor.
          d=${CUR%/*}; b=${CUR##*/}; stem=${b%.*}; ext=${b##*.}
          while [ "${stem%-spraypaint}" != "$stem" ]; do
            stem=${stem%-spraypaint}
          done
          BASE=""
          for cand in "$d/$stem.$ext" "$HOME/Pictures/Wallpapers/$stem.$ext" "$HOME/Pictures/$stem.$ext"; do
            if [ -f "$cand" ]; then
              BASE=$cand
              break
            fi
          done
        fi
        ;;
      *) BASE=$CUR ;;
    esac
    case "$BASE" in
      *-spraypaint.*)
        log "wallpaper: refusing to recolor a recolor ($BASE)"
        BASE=""
        ;;
    esac
    if [ -n "$BASE" ] && [ -f "$BASE" ]; then
      WPDIR=${BASE%/*}
      OUT=$(cd "$WPDIR" && "$CLI" run --wallpaper "$BASE" --output-dir "$WPDIR" --no-apply 2>>"$LOG" | tail -1)
      if [ -n "$OUT" ] && [ -f "$OUT" ]; then
        mkdir -p "$DATA"
        printf '%s' "$BASE" >"$DATA/source.txt"
        if [ "$(plugin_setting auto_apply)" = "true" ]; then
          # Apply the content-addressed live copy, not $OUT
          # itself. Noctalia caches the wallpaper image by
          # path for the whole session (live failure,
          # 2027-01-01: Purple Haze -> Gruvbox flips rewrote
          # the file and logged "applied" while the display
          # never changed), and returning to a previously
          # shown path serves its cached image too, so the
          # 1.5.2 cycle through the base did not help. The
          # live path is new to the session exactly when the
          # bytes are new; its wallpaper_changed echoes
          # resolve it to the recorded base and no-op.
          LIVE=$(live_path_for "$OUT")
          if "$NOCTALIA" msg wallpaper-set "$LIVE" >/dev/null 2>&1; then
            log "wallpaper: recolored $BASE -> $OUT and applied"
          else
            log "wallpaper: recolored $BASE -> $OUT; APPLY FAILED"
          fi
        else
          log "wallpaper: recolored $BASE -> $OUT (auto_apply off, not applied)"
        fi
      else
        log "wallpaper: akspraypaint run produced no output for $BASE"
      fi
    else
      log "wallpaper: no base wallpaper resolved (current: $CUR)"
    fi
  else
    log "wallpaper: skipped (noctalia or akspraypaint not found)"
  fi

  # --- web app icons ----------------------------------------------
  INGOT=$(command -v ingot || true)
  if [ -n "$INGOT" ]; then
    MSG=$("$INGOT" autocolor apply 2>&1)
    case "$MSG" in
      *"auto color is not enabled"*) log "icons: skipped (ingot auto color off)" ;;
      *) log "icons: $MSG" ;;
    esac
  else
    log "icons: skipped (ingot not found)"
  fi

  # --- standalone raster icons --------------------------------------
  # Icons that live as plain raster files in the hicolor theme and
  # belong to no icon pack and no web app entry — the flux tray icon
  # is the one that exists. akspraypaint keeps each file's original,
  # recolors it with the same slot-mediated engine as the wallpaper,
  # and swaps the themed render in place; the shell restart the web
  # app icon apply above causes is what makes the bar pick the new
  # file up.
  if [ -n "$CLI" ]; then
    RMSG=$("$CLI" icons recolor-raster \
      "$HOME/.local/share/icons/hicolor/256x256/apps/flux.png" \
      "$HOME/.local/share/icons/hicolor/512x512/apps/flux.png" 2>&1)
    log "raster icons: $RMSG"
  else
    log "raster icons: skipped (akspraypaint not found)"
  fi
}

# If the palette moves again while a pass is running (a theme
# switch and a mode flip landing together), run one more pass
# so the end state matches the final palette, not an
# intermediate one.
sig() { sha256sum "$COLORS" 2>/dev/null | cut -d' ' -f1; }
pass=1
while [ "$pass" -le 2 ]; do
  before=$(sig)
  do_run
  after=$(sig)
  if [ "$before" = "$after" ] || [ "$pass" -eq 2 ]; then
    break
  fi
  log "palette moved during pass $pass; running pass 2"
  pass=$((pass + 1))
done
log "done"
]==]

local WP_HOOK_SCRIPT = [==[#!/bin/sh
# noctalia-recolor-wallpaper — adopt a manual wallpaper pick as
# SprayPaint's base and show its recolor.
#
# Run by Noctalia's wallpaper_changed hook (hooks.wallpaper_changed
# in settings.toml). The SprayPaint plugin (akinus/spraypaint)
# writes this file and keeps the hook entry in step with its
# "enable_daemon" setting; see that plugin's service.luau.
#
# The hook fires once per output whenever the wallpaper is set —
# a pick in Noctalia's wallpaper chooser, a `noctalia msg
# wallpaper-set`, this plugin's own applies — with the new path
# in $NOCTALIA_WALLPAPER_PATH. A picked file becomes the base:
# it is recolored to the active theme, recorded as the source
# in the plugin's data (source.txt), and (with auto_apply on)
# applied — the wallpaper half of what noctalia-recolor-apply
# does on a theme change. The icon passes are deliberately not
# here: icons follow the theme, not the wallpaper, and an icon
# apply can restart the shell.
#
# The apply below sets the wallpaper again, which fires this
# hook again. That echo is a no-op by construction: by the time
# it runs, the current wallpaper is our own recolor, the base
# resolves back to the picked file, that file's recolor is the
# one already showing, and a recolor already showing is never
# re-set (see the OUT = CUR check). No loop, no icon churn.
set -u
PATH="$HOME/.local/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

STATE="$HOME/.local/state/noctalia"
LOG="$STATE/recolor-apply.log"
SETTINGS="$STATE/settings.toml"
DATA="$STATE/plugins/data/akinus/spraypaint"
mkdir -p "$STATE"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"; }

# Noctalia caches a wallpaper's decoded image by path for the
# whole session: once a path has been shown, setting it again
# never reloads the file, however its bytes change. Applies
# therefore go through a content-addressed copy under the
# live dir: the path is a pure function of the recolor's
# bytes, so it is a path the session has never loaded exactly
# when the bytes are new. (See the theme script's copy of
# this note for the 2027-01-01 live failure.)
LIVE_DIR="$HOME/.cache/akspraypaint/live"
live_path_for() {
  h=$(md5sum "$1" 2>/dev/null | cut -c1-12)
  if [ -z "$h" ]; then
    printf '%s' "$1"
    return
  fi
  mkdir -p "$LIVE_DIR"
  lb=${1##*/}; lstem=${lb%.*}; lext=${lb##*.}
  # The name must still end in -spraypaint before the
  # extension: every own-output check in this plugin (the
  # daemon's is_own_output, both scripts' recolor guards)
  # recognises recolors by that suffix, and a name ending in
  # the hash was treated as an original and recolored (live
  # failure, 2027-01-01, on shell restart).
  lstem=${lstem%-spraypaint}
  lp="$LIVE_DIR/$lstem-$h-spraypaint.$lext"
  if [ ! -f "$lp" ]; then
    cp "$1" "$lp"
  fi
  printf '%s' "$lp"
}

# Detach into a transient user unit, like the theme script: a
# hook child dies with the shell if the shell restarts mid-run
# for any reason, and a recolor takes seconds.
if [ "${RECOLOR_WP_DETACHED:-}" != "1" ] && command -v systemd-run >/dev/null 2>&1; then
  if systemd-run --user --quiet --collect \
      --unit="noctalia-recolor-wallpaper-$(date +%s)-$$" \
      --setenv=RECOLOR_WP_DETACHED=1 \
      --setenv=XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
      --setenv=DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
      --setenv=WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
      --setenv=DISPLAY="${DISPLAY:-}" \
      --setenv=NOCTALIA_WALLPAPER_PATH="${NOCTALIA_WALLPAPER_PATH:-}" \
      --setenv=NOCTALIA_WALLPAPER_CONNECTOR="${NOCTALIA_WALLPAPER_CONNECTOR:-}" \
      "$0" "$@" 2>>"$LOG"; then
    exit 0
  fi
  log "wallpaper-pick: detach via systemd-run failed; running inline"
fi

# Serialize against the theme script and against the sibling
# invocations of this one (the hook fires once per output) on
# the SAME flock file. Unlike the theme script, wait for the
# lock instead of skipping: a pick that lands while a theme
# pass holds the lock must not be dropped — when the wait ends
# the state has settled and this pass re-resolves it, doing the
# work only if it is still to do.
[ -d "$STATE/recolor-apply.lock" ] && rmdir "$STATE/recolor-apply.lock" 2>/dev/null
exec 9>"$STATE/recolor-apply.lock"
if ! flock -w 120 9; then
  log "wallpaper-pick: giving up after 120s waiting for the recolor lock"
  exit 0
fi

# Master switch: the plugin's persisted enable_daemon setting.
plugin_setting() {
  awk -v key="$1" '
    /^\[plugin_settings\."akinus\/spraypaint"\]/ { in_sec = 1; next }
    /^\[/ { in_sec = 0 }
    in_sec && $0 ~ "^" key " = " { sub("^" key " = ", ""); print; exit }
  ' "$SETTINGS" 2>/dev/null
}
if [ "$(plugin_setting enable_daemon)" != "true" ]; then
  log "wallpaper-pick: skip: spraypaint enable_daemon is off"
  exit 0
fi

NOCTALIA=$(command -v noctalia || true)
CLI=$(command -v akspraypaint || true)
if [ -z "$NOCTALIA" ] || [ -z "$CLI" ]; then
  log "wallpaper-pick: skipped (noctalia or akspraypaint not found)"
  exit 0
fi

log "wallpaper-pick: fired for ${NOCTALIA_WALLPAPER_PATH:-?} on ${NOCTALIA_WALLPAPER_CONNECTOR:-?}"

# Resolve the CURRENT wallpaper from the shell, not from the
# hook's environment: the hook fires after the change lands, and
# by the time a queued invocation gets the lock the state has
# settled — resolving live is what makes the echo invocations
# (and per-output duplicates) converge on a no-op instead of
# replaying a stale pick. The environment path is the fallback
# for when the shell cannot be asked.
CUR=$("$NOCTALIA" msg wallpaper-get 2>/dev/null | head -1)
if [ -z "$CUR" ] || [ ! -f "$CUR" ]; then
  CUR=${NOCTALIA_WALLPAPER_PATH:-}
fi
if [ -z "$CUR" ] || [ ! -f "$CUR" ]; then
  log "wallpaper-pick: no current wallpaper resolved"
  exit 0
fi

case "$CUR" in
  "$HOME/.cache/akspraypaint/live/"*)
    # The theme script's content-addressed apply path: the
    # recorded base's recolor, applied by the theme script
    # itself. Nothing to adopt, nothing to re-set.
    log "wallpaper-pick: $CUR is the live apply path; its recolor is already showing, not re-setting"
    exit 0
    ;;
esac

# Resolve the base: the original the current wallpaper was made
# from, or the current wallpaper itself when it is an original.
BASE=""
case "$CUR" in
  *-spraypaint.*)
    REC=""
    if [ -s "$DATA/source.txt" ]; then
      REC=$(cat "$DATA/source.txt")
    fi
    # The recolor the recorded base produces: same directory,
    # <stem>-spraypaint.<ext> (the CLI's output naming).
    REC_OUT=""
    if [ -n "$REC" ]; then
      rd=${REC%/*}; rb=${REC##*/}; rdstem=${rb%.*}; rext=${rb##*.}
      REC_OUT="$rd/$rdstem-spraypaint.$rext"
    fi
    if [ -n "$REC_OUT" ] && [ "$REC_OUT" = "$CUR" ]; then
      # The echo of our own apply (or the recorded base's
      # recolor picked directly): the base is the recorded one.
      BASE=$REC
    else
      # A recolor picked directly whose original is not the
      # recorded base: adopt ITS original, recovered
      # mechanically by stripping the -spraypaint suffixes.
      # The original is NOT necessarily beside the recolor:
      # the chooser lists the wallpaper directory, where our
      # recolors are dropped, while originals commonly live
      # in the user's picture folders. (Live failure,
      # 2027-01-01: a chooser pick of a recolor whose
      # original sits in ~/Pictures/Wallpapers silently
      # never moved the base.) Search the places originals
      # live, in order: beside the recolor, then
      # ~/Pictures/Wallpapers, then ~/Pictures. First
      # existing file wins.
      d=${CUR%/*}; b=${CUR##*/}; stem=${b%.*}; ext=${b##*.}
      while [ "${stem%-spraypaint}" != "$stem" ]; do
        stem=${stem%-spraypaint}
      done
      BASE=""
      for cand in "$d/$stem.$ext" "$HOME/Pictures/Wallpapers/$stem.$ext" "$HOME/Pictures/$stem.$ext"; do
        if [ -f "$cand" ]; then
          BASE=$cand
          break
        fi
      done
      if [ -n "$BASE" ]; then
        if [ "$BASE" != "$d/$stem.$ext" ]; then
          log "wallpaper-pick: recovered original for $CUR at $BASE"
        fi
      else
        # No original anywhere we know to look. Either it is
        # an orphan recolor picked directly (its original is
        # gone; adopting it would mean recoloring a recolor)
        # or it is our own recolor of the recorded base
        # dropped in a different directory than the base (the
        # recorded base already IS the base). Both are
        # leave-as-is: never yank a deliberate pick back to
        # the recorded base's recolor.
        log "wallpaper-pick: $CUR is a recolor with no recoverable original; leaving it and the base unchanged"
        exit 0
      fi
    fi
    ;;
  *) BASE=$CUR ;;
esac
case "$BASE" in
  *-spraypaint.*)
    log "wallpaper-pick: refusing to recolor a recolor ($BASE)"
    exit 0
    ;;
esac
if [ ! -f "$BASE" ]; then
  log "wallpaper-pick: base $BASE does not exist"
  exit 0
fi

WPDIR=${BASE%/*}
OUT=$(cd "$WPDIR" && "$CLI" run --wallpaper "$BASE" --output-dir "$WPDIR" --no-apply 2>>"$LOG" | tail -1)
if [ -z "$OUT" ] || [ ! -f "$OUT" ]; then
  log "wallpaper-pick: akspraypaint run produced no output for $BASE"
  exit 0
fi
mkdir -p "$DATA"
printf '%s' "$BASE" >"$DATA/source.txt"
LIVE=$(live_path_for "$OUT")
if [ "$OUT" = "$CUR" ] || [ "$LIVE" = "$CUR" ]; then
  # The loop-breaker: the recolor of the (possibly newly
  # adopted) base is already the showing wallpaper — either
  # the canonical file or the live copy of the same bytes.
  # Setting it again would fire this hook again for nothing.
  log "wallpaper-pick: base is $BASE; its recolor is already showing, not re-setting"
elif [ "$(plugin_setting auto_apply)" = "true" ]; then
  # Apply the content-addressed live copy, not $OUT itself:
  # Noctalia's session image cache is keyed by path, so
  # setting $OUT's path would show the bytes it first loaded
  # this session, not the render just written.
  if "$NOCTALIA" msg wallpaper-set "$LIVE" >/dev/null 2>&1; then
    log "wallpaper-pick: adopted $BASE -> $OUT and applied"
  else
    log "wallpaper-pick: adopted $BASE -> $OUT; APPLY FAILED"
  fi
else
  log "wallpaper-pick: adopted $BASE -> $OUT (auto_apply off, not applied)"
fi
]==]

local function install_script(path, content)
  if noctalia.readFile(path) ~= content then
    local dir = path:match("^(.*)/[^/]+$")
    if dir ~= nil then
      noctalia.mkdirAll(dir)
    end
    noctalia.writeFile(path, content)
    noctalia.runAsync({ "chmod", "+x", path }, function() end)
  end
end

local function install_hook_script()
  install_script(HOOK_SCRIPT_PATH, HOOK_SCRIPT)
  install_script(WP_HOOK_SCRIPT_PATH, WP_HOOK_SCRIPT)
end

-- Resolve the noctalia binary the same way common.apply_wallpaper
-- does (the plugin sandbox PATH is not the user's PATH).
local function noctalia_bin(done)
  noctalia.runAsync({
    "sh", "-c",
    "command -v noctalia 2>/dev/null || for d in /usr/bin /usr/local/bin \"$HOME/.local/bin\" /home/linuxbrew/.linuxbrew/bin; do if [ -x \"$d/noctalia\" ]; then echo \"$d/noctalia\"; break; fi; done",
  }, function(result)
    local bin = nil
    if result ~= nil and result.stdout ~= nil then
      local p = (result.stdout:gsub("%s+$", ""))
      if p ~= "" then
        bin = p
      end
    end
    done(bin)
  end)
end

local function parse_hook_entries(stdout)
  -- config-get renders TOML arrays with single-quoted strings
  -- (and double-quoted ones appear if the file was written that
  -- way); accept both so an already-installed entry is seen.
  local entries = {}
  for s in (stdout or ""):gmatch('"([^"]*)"') do
    entries[#entries + 1] = s
  end
  for s in (stdout or ""):gmatch("'([^']*)'") do
    entries[#entries + 1] = s
  end
  return entries
end

local function hooks_value(entries)
  local parts = {}
  for i, e in ipairs(entries) do
    parts[i] = '"' .. e .. '"'
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

-- Bring the hook entries in line with `want`, preserving any
-- other commands the user has on the same events.
sync_hooks = function(want)
  noctalia_bin(function(bin)
    if bin == nil then
      noctalia.log("spraypaint: cannot sync hooks: noctalia binary not found")
      return
    end
    if want then
      install_hook_script()
    end
    for _, binding in ipairs(HOOK_BINDINGS) do
      local ev = binding.event
      local script = binding.path
      local key = "hooks." .. ev
      noctalia.runAsync({ bin, "msg", "config-get", key }, function(res)
        local entries = parse_hook_entries(res and res.stdout)
        local has = false
        local kept = {}
        for _, e in ipairs(entries) do
          if e == script then
            has = true
          else
            kept[#kept + 1] = e
          end
        end
        local changed = false
        if want and not has then
          kept[#kept + 1] = script
          changed = true
        elseif not want and has then
          changed = true
        end
        if changed then
          noctalia.runAsync({ bin, "msg", "config-set", key, hooks_value(kept) }, function(r2)
            if r2 ~= nil and r2.exitCode == 0 then
              noctalia.log("spraypaint: hook " .. ev .. (want and " installed" or " removed"))
            else
              noctalia.log("spraypaint: hook " .. ev .. " sync FAILED")
            end
          end)
        end
      end)
    end
  end)
end

-- ----------------------------------------------------------------
-- Startup catch-up (the only recolor this service still runs on
-- its own; theme changes arrive through the hooks above)
-- ----------------------------------------------------------------

function update()
  if not initial_done then
    initial_done = true
    publish_running()
    -- Run the flow once at shell start so a fresh recolor is
    -- waiting in the wallpaper folder — but outputs may not be
    -- enumerated yet this early, in which case the current
    -- wallpaper is not resolvable and the recolor would use the
    -- fallback source. Defer to the first tick that can see a
    -- wallpaper (bounded: ~15s, then fall back).
    startup_pending = auto_enabled()
    return
  end

  if startup_pending then
    local wp = common.current_wallpaper()
    if wp ~= nil or pending_ticks >= 5 then
      startup_pending = false
      if auto_enabled() then
        do_recolor("startup")
      end
    else
      pending_ticks = pending_ticks + 1
    end
  end
end

function onExit(_signal, _reason)
  noctalia.state.set(KEY.running, false)
  noctalia.state.set(KEY.busy, false)
end

-- Startup: publish state, sync the hooks with the auto
-- setting, and resolve the CLI up front so the panel and the
-- widget are truthful from the first second.
publish_running()
set_busy(false)
sync_hooks(auto_enabled())
common.with_cli(function(cli)
  if cli ~= nil then
    noctalia.log("spraypaint: service up, CLI at " .. cli)
  else
    noctalia.log("spraypaint: service up, akspraypaint NOT found")
    set_error("akspraypaint not found")
    set_status("akspraypaint is not installed.")
  end
end)

noctalia.setUpdateInterval(3000)
