--!nonstrict
-- Displays: engine service.
--
-- The only entry that runs displays-helper. It starts with the shell
-- (no panel needs to be opened), resolves the helper, reads the live
-- outputs, and publishes them as JSON through shared state for the
-- panel and the bar widget.
--
-- The panel asks for changes through the shared "request" state key;
-- requests run one at a time through a serial queue (an apply is a
-- live niri IPC call plus a config rewrite, and two at once could
-- interleave). After every apply the outputs are re-read, so what the
-- panel shows is always niri's ground truth, never a guess.
--
-- The service also runs the helper's `ensure` housekeeping at
-- startup, before every refresh, and once a minute: Niello's
-- niello-init syncs the stock config.kdl over the user's at every
-- login and on a nightly timer, deleting the displays.kdl include
-- line (the blocks themselves live in displays.kdl, which is not
-- synced). Ensure re-adds the include, so a stomped config heals
-- itself within a minute instead of losing the layout until the
-- next manual fix.

local common = require("./common.luau")
local KEY = common.KEY

local queue = {}
local busy = false
local last_seq = 0
local identify_deadline = nil -- nowMs() at which the overlay auto-hides

local IDENTIFY_VISIBLE_MS = 4000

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

local function trim(s)
  return common.trim(s)
end

-- ---------------------------------------------------------------------------
-- Refresh: publish the live outputs
-- ---------------------------------------------------------------------------

local function do_refresh(done)
  common.with_helper(function(helper)
    if helper == nil then
      noctalia.state.set(KEY.outputs_json, "")
      set_error("displays-helper not found")
      set_status("displays-helper is not installed.")
      if done then
        done()
      end
      return
    end
    common.run_outputs(helper, function(result)
      if result ~= nil and result.exitCode == 0 then
        noctalia.state.set(KEY.outputs_json, trim(result.stdout))
        set_error("")
      else
        set_error(trim((result and result.stderr) or "") ~= "" and trim(result.stderr)
          or "outputs query failed")
      end
      if done then
        done()
      end
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Apply queue (one job at a time)
-- ---------------------------------------------------------------------------

local pump -- forward declaration

local function run_apply_tail(tail, note, done)
  common.with_helper(function(helper)
    if helper == nil then
      set_error("displays-helper not found")
      set_status("displays-helper is not installed.")
      done()
      return
    end
    common.run_apply(helper, tail, function(result)
      if result ~= nil and result.exitCode == 0 then
        set_error("")
        set_status(note .. ".")
      else
        local err = trim((result and result.stderr) or "")
        if err == "" then
          err = "apply failed (exit " .. tostring(result and result.exitCode) .. ")"
        end
        set_error(err)
        set_status("Apply failed.")
        noctalia.log("displays: apply " .. table.concat(tail, " ") .. " failed: " .. err)
      end
      done()
    end)
  end)
end

-- Persistence housekeeping via the helper's `ensure` (see the file
-- header). Failures are logged, never surfaced as apply errors: the
-- layout still works live, only restart persistence is degraded.
local function run_ensure(done)
  common.with_helper(function(helper)
    if helper == nil then
      if done then
        done()
      end
      return
    end
    common.run_ensure(helper, function(result)
      if result ~= nil and result.exitCode ~= 0 then
        local err = trim((result and result.stderr) or "")
        noctalia.log("displays: ensure failed: " .. err)
      end
      if done then
        done()
      end
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Staged multi-output moves (layout jobs and swaps)
--
-- niri never lets two outputs overlap: a `position set` into an
-- occupied spot makes niri reposition outputs to resolve the
-- overlap, so the caller does not choose the resulting layout.
-- Multi-output changes therefore go in two phases. Phase 1 parks
-- every output that has to move past the right edge of the whole
-- layout (current and target geometry included), in empty space.
-- Phase 2 places each parked output at its target; every target
-- slot is empty by then — its occupant is parked, or the output
-- already sitting there is its owner — so the requested position
-- is the position niri settles on, for every output. The chain
-- stops at the first failed leg (the error state names it) rather
-- than placing the rest around a display that would not move.
-- ---------------------------------------------------------------------------

local function run_moves(moves, note, done)
  local raw = noctalia.state.get(KEY.outputs_json)
  local outputs = nil
  if type(raw) == "string" and raw ~= "" then
    outputs = noctalia.json.decode(raw)
  end
  if outputs == nil then
    set_error("moves need a current outputs reading")
    set_status("Apply failed.")
    done()
    return
  end
  local _, _, conn_of = common.sorted_ids(outputs)

  local legs = {}
  local stage_edge = 0
  for _, m in ipairs(moves) do
    local conn = conn_of[m.id]
    local out = conn ~= nil and outputs[conn] or nil
    if out == nil or out.logical == nil then
      set_error("output " .. tostring(m.id) .. " is not enabled")
      set_status("Apply failed.")
      done()
      return
    end
    table.insert(legs, {
      id = m.id,
      x = m.x,
      y = m.y,
      w = out.logical.width,
      cx = out.logical.x,
      cy = out.logical.y,
    })
    stage_edge = math.max(stage_edge, out.logical.x + out.logical.width, m.x + out.logical.width)
  end
  -- Outputs that stay put bound the staging area too.
  for _, out in pairs(outputs) do
    if out.logical ~= nil then
      stage_edge = math.max(stage_edge, out.logical.x + out.logical.width)
    end
  end

  local todo = {}
  for _, leg in ipairs(legs) do
    if leg.x ~= leg.cx or leg.y ~= leg.cy then
      table.insert(todo, leg)
    end
  end
  if #todo == 0 then
    set_status(note .. ".")
    done()
    return
  end

  local stage_x = stage_edge + 64
  for _, leg in ipairs(todo) do
    leg.sx = stage_x
    stage_x = stage_x + leg.w
  end

  local phase, idx = 1, 1
  local step
  step = function()
    local err = noctalia.state.get(KEY.last_error)
    if type(err) == "string" and err ~= "" then
      done()
      return
    end
    if idx > #todo then
      if phase == 1 then
        phase, idx = 2, 1
        step()
      else
        done()
      end
      return
    end
    local leg = todo[idx]
    idx = idx + 1
    local tx = phase == 1 and leg.sx or leg.x
    run_apply_tail({ leg.id, "position", "set", tostring(tx), tostring(leg.y) }, note, step)
  end
  step()
end

-- A swap exchanges the logical positions of two outputs, as one
-- staged move job (run_moves): setting either output directly onto
-- the other's occupied spot would let niri choose the result.
-- job.a / job.b are stable identities; the outputs JSON is keyed by
-- connector, so resolve through the identity map first. The applies
-- themselves carry the identities — the helper resolves them to
-- current connectors.
local function run_swap(job, done)
  local raw = noctalia.state.get(KEY.outputs_json)
  local outputs = nil
  if type(raw) == "string" and raw ~= "" then
    outputs = noctalia.json.decode(raw)
  end
  local a, b = nil, nil
  if outputs ~= nil then
    local _, _, conn_of = common.sorted_ids(outputs)
    a = conn_of[job.a] ~= nil and outputs[conn_of[job.a]] or nil
    b = conn_of[job.b] ~= nil and outputs[conn_of[job.b]] or nil
  end
  if a == nil or b == nil or a.logical == nil or b.logical == nil then
    set_error("swap needs both outputs enabled with a position")
    set_status("Swap failed.")
    done()
    return
  end
  local ax, ay = a.logical.x, a.logical.y
  local bx, by = b.logical.x, b.logical.y
  run_moves({
    { id = job.a, x = bx, y = by },
    { id = job.b, x = ax, y = ay },
  }, "Swapped " .. job.a .. " and " .. job.b, done)
end

local function run_job(job)
  set_busy(true)
  set_error("")
  if job.kind == "refresh" then
    set_status("Reading outputs…")
  else
    set_status("Applying…")
  end
  local function finish()
    set_busy(false)
    do_refresh(function()
      pump()
    end)
  end
  if job.kind == "refresh" then
    set_busy(false)
    -- Repair persistence first (cheap, file-only): if niello-init
    -- stomped the config since the last check, the include is back
    -- before this refresh reads the outputs niri settled on.
    run_ensure(function()
      do_refresh(function()
        pump()
      end)
    end)
  elseif job.kind == "ensure" then
    set_busy(false)
    run_ensure(function()
      do_refresh(function()
        pump()
      end)
    end)
  elseif job.kind == "apply" then
    run_apply_tail(job.tail, job.note or "Applied", finish)
  elseif job.kind == "swap" then
    run_swap(job, finish)
  elseif job.kind == "layout" then
    run_moves(job.moves, job.note or "Arranged", finish)
  else
    finish()
  end
end

pump = function()
  if busy then
    return
  end
  local job = table.remove(queue, 1)
  if job == nil then
    return
  end
  run_job(job)
end

local function enqueue(job)
  table.insert(queue, job)
  pump()
end

-- ---------------------------------------------------------------------------
-- Requests from the panel
-- ---------------------------------------------------------------------------

noctalia.state.watch(KEY.request, function()
  local req = noctalia.state.get(KEY.request)
  if type(req) ~= "table" or type(req.seq) ~= "number" then
    return
  end
  if req.seq <= last_seq then
    return
  end
  last_seq = req.seq
  if req.kind == "refresh" then
    common.reset_helper()
    enqueue({ kind = "refresh" })
  elseif req.kind == "identify" then
    -- Not a helper job: show the overlay now and let update() hide
    -- it again after IDENTIFY_VISIBLE_MS (a click hides it sooner).
    noctalia.layer.show("identify")
    identify_deadline = noctalia.nowMs() + IDENTIFY_VISIBLE_MS
    set_status("Identifying displays…")
  elseif req.kind == "apply" and type(req.tail) == "table" then
    enqueue({ kind = "apply", tail = req.tail, note = req.note })
  elseif req.kind == "swap" and type(req.a) == "string" and type(req.b) == "string" then
    enqueue({ kind = "swap", a = req.a, b = req.b })
  elseif req.kind == "layout" and type(req.moves) == "table" then
    -- Validate the move list here so a malformed request never
    -- reaches the queue.
    local moves, valid = {}, true
    for _, m in ipairs(req.moves) do
      if type(m) == "table" and type(m.id) == "string"
        and type(m.x) == "number" and type(m.y) == "number" then
        table.insert(moves, { id = m.id, x = math.floor(m.x), y = math.floor(m.y) })
      else
        valid = false
        break
      end
    end
    if valid and #moves > 0 then
      enqueue({
        kind = "layout",
        moves = moves,
        note = type(req.note) == "string" and req.note or "Arranged",
      })
    end
  end
end)

function onConfigChanged()
  -- A changed helper_path setting invalidates the cached resolution.
  common.reset_helper()
  enqueue({ kind = "refresh" })
end

-- ---------------------------------------------------------------------------
-- Identify auto-hide
-- ---------------------------------------------------------------------------

noctalia.setUpdateInterval(250)

local ensure_ticks = 0
local ENSURE_EVERY_TICKS = 240 -- 240 x 250 ms = once a minute

function update()
  if identify_deadline ~= nil and noctalia.nowMs() >= identify_deadline then
    identify_deadline = nil
    noctalia.layer.hide("identify")
  end
  -- Periodic persistence repair (see the file header): bounds the
  -- damage from a mid-session niello-init sync to about a minute.
  ensure_ticks = ensure_ticks + 1
  if ensure_ticks >= ENSURE_EVERY_TICKS then
    ensure_ticks = 0
    if not busy and #queue == 0 then
      enqueue({ kind = "ensure" })
    end
  end
end

-- ---------------------------------------------------------------------------
-- Startup: repair persistence, then read the outputs once so the
-- widget and panel have data before anyone asks.
-- ---------------------------------------------------------------------------

run_ensure(function()
  do_refresh(function()
    noctalia.log("displays: engine up")
  end)
end)
