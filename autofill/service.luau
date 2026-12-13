--!nonstrict
-- Autofill (AF): clipboard guard service.
--
-- The launcher entry schedules a clipboard clear through
-- noctalia.state whenever it copies a picked value (see
-- common.insert); this service owns the timer. Launcher entries
-- have no update() tick, services do.
--
-- The clear fires only when the clipboard still holds exactly the
-- value AF put there — if the user has copied something else in the
-- meantime, that newer content is left untouched.

local common = require("./common.luau")
local KEY = common.KEY

local function clear_pending()
  noctalia.state.set(KEY.clip_value, "")
  noctalia.state.set(KEY.clip_clear_at, 0)
end

function update()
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

noctalia.setUpdateInterval(1000)
clear_pending()
noctalia.log("autofill: clipboard guard up")

function onExit(_signal)
  -- A pending clear is deliberately NOT executed here: if Noctalia
  -- is going away, the clipboard is the user's again. The deadline
  -- dies with the in-memory state channel.
end
