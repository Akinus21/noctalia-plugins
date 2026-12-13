--!nonstrict
-- Autofill (AF): helpers shared by the launcher provider and the
-- clipboard guard service.
--
-- Each entry runs in its own Luau VM and gets its own copy of this
-- module; cross-entry communication goes through noctalia.state under
-- the keys below (the launcher schedules a clipboard clear, the guard
-- service executes it on its update() tick — launcher entries have no
-- tick of their own; the same channel carries the shared 1Password
-- metadata cache the guard service keeps warm for the launcher).

local M = {}

M.KEY = {
  clip_value = "clip_value", -- string: the value the guard may clear ("" = none pending)
  clip_clear_at = "clip_clear_at", -- number: nowMs() deadline for the clear (0 = none pending)
  op_items_json = "op_items_json", -- string: JSON array of 1Password item metadata (never secrets)
  op_items_fetched_ms = "op_items_fetched_ms", -- number: nowMs() when op_items_json was fetched (0 = none)
}

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------

local DEFAULTS = {
  enable_op = true,
  op_path = "~/.local/bin/op-iron",
  enable_linkding = true,
  linkding_url = "https://links.akinus21.com",
  linkding_token_file = "",
  enable_snippets = true,
  snippets_dir = "",
  helper_path = "",
  clipboard_clear_seconds = 30,
  auto_paste = false,
  auto_paste_delay_ms = 350,
  max_results = 30,
}

-- Reads a declared plugin setting, falling back to the manifest
-- default when the host returns nil (undeclared keys log a warning in
-- the host; every key read here is declared in plugin.toml).
function M.cfg(key)
  local v = noctalia.getConfig(key)
  if v == nil then
    return DEFAULTS[key]
  end
  return v
end

-- ---------------------------------------------------------------------------
-- Small utilities
-- ---------------------------------------------------------------------------

function M.trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local data_dir = nil
function M.data_dir()
  if data_dir == nil then
    local dir = noctalia.pluginDataDir()
    data_dir = dir or ""
  end
  return data_dir
end

-- The Linkding API token: read at runtime from a 0600 file, never
-- from settings (settings.toml is plaintext). Returns the trimmed
-- token, or nil when no readable token file exists.
function M.linkding_token()
  local path = M.cfg("linkding_token_file")
  if type(path) ~= "string" or path == "" then
    local dir = M.data_dir()
    if dir == "" then
      return nil
    end
    path = dir .. "/linkding.token"
  else
    path = noctalia.expandPath(path)
  end
  local raw = noctalia.readFile(path)
  if raw == nil then
    return nil
  end
  local token = M.trim(raw)
  if token == "" then
    return nil
  end
  return token
end

-- ---------------------------------------------------------------------------
-- Insertion: clipboard first, optional ydotool auto-paste
-- ---------------------------------------------------------------------------

-- Copies `value` to the clipboard, schedules the guard service to
-- auto-clear it after the configured delay (only if the clipboard
-- still holds exactly this value), and — when the experimental
-- auto-paste setting is on — sends Ctrl+V via ydotool after a short
-- delay so the launcher can close and focus can return to the app.
-- Returns true when the copy was accepted.
function M.insert(value)
  if type(value) ~= "string" or value == "" then
    return false
  end
  local ok = noctalia.copyToClipboard(value, "text/plain")
  if not ok then
    return false
  end

  local clear_seconds = M.cfg("clipboard_clear_seconds")
  if type(clear_seconds) == "number" and clear_seconds > 0 then
    noctalia.state.set(M.KEY.clip_value, value)
    noctalia.state.set(M.KEY.clip_clear_at, noctalia.nowMs() + clear_seconds * 1000)
  else
    noctalia.state.set(M.KEY.clip_value, "")
    noctalia.state.set(M.KEY.clip_clear_at, 0)
  end

  if M.cfg("auto_paste") == true then
    local delay_ms = M.cfg("auto_paste_delay_ms")
    if type(delay_ms) ~= "number" or delay_ms < 0 then
      delay_ms = 350
    end
    -- String form runs through /bin/sh -c. The only interpolated
    -- value is the numeric delay computed above — never user data.
    -- Keycodes: 29 = KEY_LEFTCTRL, 47 = KEY_V (evdev).
    local cmd = string.format(
      "sleep %.3f; ydotool key 29:1 47:1 47:0 29:0",
      delay_ms / 1000
    )
    noctalia.runAsync(cmd)
  end

  return true
end

return M
