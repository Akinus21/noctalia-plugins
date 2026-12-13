--!nonstrict
-- Autofill (AF): guard service.
--
-- Two jobs, both driven by the update() tick (launcher entries have
-- no tick of their own):
--
-- 1. Clipboard guard. The launcher entry schedules a clipboard
--    clear through noctalia.state whenever it copies a picked value
--    (see common.insert); this service executes it when the
--    deadline passes. The clear fires only when the clipboard still
--    holds exactly the value AF put there — if the user has copied
--    something else in the meantime, that newer content is left
--    untouched.
--
-- 2. 1Password cache warmer. The service keeps the shared item
--    metadata cache (connectors/op.luau, carried in noctalia.state)
--    fresh, so the launcher's first search of a session finds the
--    metadata already there instead of making a fresh `op item
--    list` call — each fresh list call is what pops the 1Password
--    auth prompt. Warming is deliberately unhurried:
--      * one attempt on service start, then a refresh only once
--        the cache nears expiry (op.warm gates this itself: at
--        most one list call per cache lifetime);
--      * after a failed attempt (locked vault, op error) the
--        warmer backs off for op.FAILURE_BACKOFF_MS before trying
--        again, so a locked vault never turns it into an
--        auth-prompt generator;
--      * metadata only — the warmer never resolves an item, so it
--        never fetches a secret.

local common = require("./common.luau")
local op = require("./connectors/op.luau")
local KEY = common.KEY

-- ---------------------------------------------------------------------------
-- Clipboard guard
-- ---------------------------------------------------------------------------

local function clear_pending()
  noctalia.state.set(KEY.clip_value, "")
  noctalia.state.set(KEY.clip_clear_at, 0)
end

local function clipboard_tick()
  local deadline = noctalia.state.get(KEY.clip_clear_at)
  if type(deadline) ~= "number" or deadline <= 0 then
    return
  end
  if noctalia.nowMs() < deadline then
    return
  end
  local expected = noctalia.state.get(KEY.clip_value)
  clear_pending()
  if type(expected) ~= "string" or expected == "" then
    return
  end
  if noctalia.clipboardText() ~= expected then
    return -- the user copied something else; leave it alone
  end
  -- Overwrite with an empty string; some clipboard stacks reject
  -- empty content, so fall back to a single space.
  noctalia.copyToClipboard("", "text/plain")
  if noctalia.clipboardText() == expected then
    noctalia.copyToClipboard(" ", "text/plain")
  end
end

-- ---------------------------------------------------------------------------
-- 1Password cache warmer
-- ---------------------------------------------------------------------------

local warm_in_flight = false
local warm_blocked_until = 0

local function warmer_tick()
  if common.cfg("enable_op") ~= true then
    return
  end
  if warm_in_flight then
    return -- one list call at a time, ever
  end
  if noctalia.nowMs() < warm_blocked_until then
    return -- backing off after a failed attempt
  end
  warm_in_flight = true
  op.warm(function(status)
    warm_in_flight = false
    if status == "locked" or status == "error" then
      warm_blocked_until = noctalia.nowMs() + op.FAILURE_BACKOFF_MS
    end
  end)
end

function update()
  clipboard_tick()
  warmer_tick()
end

noctalia.setUpdateInterval(1000)
clear_pending()
warmer_tick() -- warm on start; later attempts ride the update() tick
noctalia.log("autofill: guard service up (clipboard guard + cache warmer)")

function onExit(_signal)
  -- A pending clear is deliberately NOT executed here: if Noctalia
  -- is going away, the clipboard is the user's again. The deadline
  -- dies with the in-memory state channel.
end
