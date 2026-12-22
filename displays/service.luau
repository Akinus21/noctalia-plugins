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

-- A swap exchanges the logical positions of two outputs: two applies,
-- run back to back as one job.
local function run_swap(job, done)
  local raw = noctalia.state.get(KEY.outputs_json)
  local outputs = nil
  if type(raw) == "string" and raw ~= "" then
    outputs = noctalia.json.decode(raw)
  end
  local a = outputs and outputs[job.a]
  local b = outputs and outputs[job.b]
  if a == nil or b == nil or a.logical == nil or b.logical == nil then
    set_error("swap needs both outputs enabled with a position")
    set_status("Swap failed.")
    done()
    return
  end
  local ax, ay = a.logical.x, a.logical.y
  local bx, by = b.logical.x, b.logical.y
  run_apply_tail(
    { job.a, "position", "set", tostring(bx), tostring(by) },
    "Moved " .. job.a,
    function()
      run_apply_tail(
        { job.b, "position", "set", tostring(ax), tostring(ay) },
        "Swapped " .. job.a .. " and " .. job.b,
        done
      )
    end
  )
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
    do_refresh(function()
      pump()
    end)
  elseif job.kind == "apply" then
    run_apply_tail(job.tail, job.note or "Applied", finish)
  elseif job.kind == "swap" then
    run_swap(job, finish)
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

function update()
  if identify_deadline ~= nil and noctalia.nowMs() >= identify_deadline then
    identify_deadline = nil
    noctalia.layer.hide("identify")
  end
end

-- ---------------------------------------------------------------------------
-- Startup: read the outputs once so the widget and panel have data
-- before anyone asks.
-- ---------------------------------------------------------------------------

do_refresh(function()
  noctalia.log("displays: engine up")
end)
