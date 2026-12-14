-- geosense/world.lua
-- The world knowledge engine: what is known about every block, in absolute
-- coordinates. Glues the store (where sections live), the interval model
-- (how a reading updates a block) and the palette (block names), and adds
-- what a service needs on top: queries, area searches, change events and
-- requests for knowledge that is not there yet. See docs/PLANO.md, 5.1-5.2
-- and 6.3.
--
-- The world never scans: sensors (or a scheduler driving them) call observe
-- with what a geolyzer saw. A service that needs to know a block asks the
-- world; if what is stored cannot answer yet, it opens a request and is
-- called back when scans have resolved it.
--
-- Answers. Services rarely need the hardness itself: they need a decision
-- ("is it ore?", "can I pass?"). A question is a function q(b) -> answer,
-- where b describes the block (see World:get) and answer is one of:
--   "yes" / "no"  what is stored decides it
--   "maybe"       not yet: more readings would decide it
--   "never"       readings cannot decide it (two candidates with the same
--                 hardness, like deepslate and ore, 3.0): only a name from
--                 geolyzer.analyze can
-- Unknown blocks, and blocks older than maxAge, are always "maybe": the
-- question is not even asked. World.hardness builds the common questions.
--
-- Times are the world clock (opts.clock, integer seconds): the geoserver's
-- own clock, not os.time.

local keys = require("geosense.store.keys")
local section = require("geosense.section")
local interval = require("geosense.interval")
local Palette = require("geosense.palette")

local World = {}
World.__index = World

local ANSWERS = { yes = true, no = true, maybe = true, never = true }
local EVENTS = { change = true, observe = true }
local MAX_REQUEST_SECTIONS = 32768 -- 128^3 blocks
local U32 = 0xFFFFFFFF
local EPS = 1e-6

local function defaultClock()
  local ok, computer = pcall(require, "computer")
  if ok and type(computer) == "table" and computer.uptime then
    return function() return math.floor(computer.uptime()) end
  end
  return os.time
end

--- opts:
---   store    (required) a MemoryStore or DiskStore with section.codec()
---   model    interval model (default interval.model())
---   palette  Palette (default: in memory only)
---   clock    function() -> integer seconds (default: computer.uptime)
---   log      function(level, fmt, ...)
function World.new(opts)
  assert(opts and opts.store, "world needs a store")
  return setmetatable({
    store = opts.store,
    model = opts.model or interval.model(),
    palette = opts.palette or Palette.new(),
    clock = opts.clock or defaultClock(),
    log = opts.log or function() end,
    handlers = { change = {}, observe = {} },
    reqs = {},     -- id -> request
    reqBySec = {}, -- skey -> {[id] = request}
    nextId = 1,
    scratch = {},  -- block table reused by find and request checks
    counters = { observations = 0, readings = 0, changes = 0 },
  }, World)
end

--- Current world time (integer, 0..2^32-1).
function World:now()
  local t = self.clock()
  local i = math.tointeger(t) or math.floor(t)
  assert(i >= 0 and i <= U32, "clock out of range: " .. tostring(t))
  return i
end

-- Events ------------------------------------------------------------------------
--
--   "change"   fn(x, y, z, oldState, newState)  a block is not what was
--                                               stored (mined, placed, flowed)
--   "observe"  fn(skey, result)                 a section received readings

function World:on(event, fn)
  assert(EVENTS[event], "unknown event: " .. tostring(event))
  local list = self.handlers[event]
  list[#list + 1] = fn
  return fn
end

function World:off(event, fn)
  local list = self.handlers[event] or {}
  for k = #list, 1, -1 do
    if list[k] == fn then table.remove(list, k) end
  end
end

local function emit(self, event, ...)
  local list = self.handlers[event]
  if #list == 0 then return end
  for _, fn in ipairs({ table.unpack(list) }) do
    local ok, err = pcall(fn, ...)
    if not ok then self.log("error", "%s handler failed: %s", event, tostring(err)) end
  end
end

-- Blocks ------------------------------------------------------------------------

local function stateOf(known, air, fluid, bedrock, b)
  if known & b == 0 then return "unknown" end
  if air & b ~= 0 then return "air" end
  if fluid & b ~= 0 then return "fluid" end
  if bedrock & b ~= 0 then return "bedrock" end
  return "solid"
end

--- Fills b with what is known about block i of sec (sec may be nil).
--- t: section.ivUnpack(sec), or nil to read the interval directly.
local function fill(self, b, sec, t, i, x, y, z)
  b.x, b.y, b.z = x, y, z
  if not sec then
    b.state, b.lo, b.hi, b.exact, b.name = "unknown", nil, nil, false, nil
    b.seen, b.watched, b.changedAt = 0, 0, 0
    return b
  end
  local st = section.state(sec, i)
  b.state = st
  b.exact = section.isExact(sec, i)
  if st == "solid" then
    if t then
      b.lo, b.hi = section.dq(t[2 * i + 1]), section.dq(t[2 * i + 2])
    else
      b.lo, b.hi = section.interval(sec, i)
    end
  elseif st == "air" then b.lo, b.hi = 0.0, 0.0
  elseif st == "fluid" then b.lo, b.hi = 100.0, 100.0
  elseif st == "bedrock" then b.lo, b.hi = -1.0, -1.0
  else b.lo, b.hi = nil, nil end
  local id = section.name(sec, i)
  b.name = id and self.palette:name(id)
  b.seen, b.watched, b.changedAt = sec.seen, sec.watched, sec.changedAt
  return b
end

--- What is known about block (x, y, z): a new table
---   { x, y, z,
---     state   "unknown" | "air" | "fluid" | "bedrock" | "solid"
---     lo, hi  hardness interval (solid); 0 air, 100 fluid, -1 bedrock;
---             nil unknown
---     exact   true when it came from detect/analyze, not from noise
---     name    block name from analyze, or nil
---     seen, watched, changedAt   times of its section (0 = never) }
function World:get(x, y, z)
  local skey, i = keys.fromBlock(x, y, z)
  return fill(self, {}, self.store:get(skey), nil, i, x, y, z)
end

local function answerOf(question, b, since)
  if b.state == "unknown" then return "maybe" end
  if since and b.watched < since then return "maybe" end
  local a = question(b)
  if not ANSWERS[a] then error("a question must answer yes, no, maybe or never; got " .. tostring(a), 3) end
  return a
end

local function sinceOf(self, opts)
  local maxAge = opts and opts.maxAge
  if maxAge == nil then return nil end
  return self:now() - maxAge
end

--- Answer of question for block (x, y, z) from what is stored. Never scans.
--- opts.maxAge: a block whose section was last watched more than maxAge
--- seconds ago is "maybe" (it may have changed).
--- Returns answer, block (as World:get).
function World:query(x, y, z, question, opts)
  local b = self:get(x, y, z)
  return answerOf(question, b, sinceOf(self, opts)), b
end

-- Areas ---------------------------------------------------------------------------

--- {x1, y1, z1, x2, y2, z2} (inclusive, any corner order) -> sorted bounds.
local function bounds(area)
  local x1, y1, z1, x2, y2, z2 = area[1], area[2], area[3], area[4], area[5], area[6]
  for k = 1, 6 do
    assert(math.tointeger(area[k]), "area must be 6 integers {x1, y1, z1, x2, y2, z2}")
  end
  if x1 > x2 then x1, x2 = x2, x1 end
  if y1 > y2 then y1, y2 = y2, y1 end
  if z1 > z2 then z1, z2 = z2, z1 end
  return x1, y1, z1, x2, y2, z2
end

--- Local ranges of a section (corner cx, cy, cz) inside the bounds.
local function clip(cx, cy, cz, x1, y1, z1, x2, y2, z2)
  return math.max(x1 - cx, 0), math.min(x2 - cx, 3),
         math.max(y1 - cy, 0), math.min(y2 - cy, 3),
         math.max(z1 - cz, 0), math.min(z2 - cz, 3)
end

--- Calls fn(b, answer) for the stored blocks of the area whose answer is in
--- opts.answers (a set, default {yes = true}). b is reused between calls:
--- copy what you keep. Only sections that were ever observed are visited,
--- so an unobserved area yields nothing: use request to get it scanned.
--- opts.maxAge as in query.
function World:find(area, question, fn, opts)
  opts = opts or {}
  local want = opts.answers or { yes = true }
  local since = sinceOf(self, opts)
  local x1, y1, z1, x2, y2, z2 = bounds(area)
  local b = {}
  self.store:each({ x1, y1, z1, x2, y2, z2 }, function(skey, sec)
    local cx, cy, cz = keys.sectionOrigin(skey)
    local t = sec.iv and section.ivUnpack(sec)
    local lx1, lx2, ly1, ly2, lz1, lz2 = clip(cx, cy, cz, x1, y1, z1, x2, y2, z2)
    for ly = ly1, ly2 do
      for lz = lz1, lz2 do
        for lx = lx1, lx2 do
          local i = lx + 4 * lz + 16 * ly
          fill(self, b, sec, t, i, cx + lx, cy + ly, cz + lz)
          local a = answerOf(question, b, since)
          if want[a] then fn(b, a) end
        end
      end
    end
  end)
end

-- Requests ------------------------------------------------------------------------
--
-- A request is an area plus a question: "tell me when every block of this
-- area is yes, no or never". It stays open while some block is "maybe";
-- the scheduler reads the open requests (World:requests) to decide where to
-- scan. Every observation of one of its sections re-checks that section.
--
-- request fields (read-only for callers):
--   id, area, question, priority, created, deadline, status
--   pending   {[skey] = number of "maybe" blocks}   sections still to scan
--   maybe     total "maybe" blocks     never   total "never" blocks
--   status    "open" | "done" | "timeout" | "cancelled"

local function eachSectionOf(req, fn)
  local a = req.area
  for sy = a[2] // 4, a[5] // 4 do
    for sz = a[3] // 4, a[6] // 4 do
      for sx = a[1] // 4, a[4] // 4 do
        fn(keys.pack(sx, sy, sz))
      end
    end
  end
end

--- Re-counts the "maybe" and "never" blocks of one section of a request.
local function check(self, req, skey)
  local a = req.area
  local cx, cy, cz = keys.sectionOrigin(skey)
  local lx1, lx2, ly1, ly2, lz1, lz2 = clip(cx, cy, cz, a[1], a[2], a[3], a[4], a[5], a[6])
  local maybe, never = 0, 0
  local sec = self.store:get(skey)
  if not sec then
    maybe = (lx2 - lx1 + 1) * (ly2 - ly1 + 1) * (lz2 - lz1 + 1)
  else
    local t = sec.iv and section.ivUnpack(sec)
    local b = self.scratch
    for ly = ly1, ly2 do
      for lz = lz1, lz2 do
        for lx = lx1, lx2 do
          local i = lx + 4 * lz + 16 * ly
          fill(self, b, sec, t, i, cx + lx, cy + ly, cz + lz)
          local ans = answerOf(req.question, b, req.since)
          if ans == "maybe" then maybe = maybe + 1
          elseif ans == "never" then never = never + 1 end
        end
      end
    end
  end
  local oldMaybe = req.pending[skey] or 0
  local oldNever = req.neverIn[skey] or 0
  req.maybe = req.maybe - oldMaybe + maybe
  req.never = req.never - oldNever + never
  if maybe > 0 then
    if oldMaybe == 0 then req.npending = req.npending + 1 end
    req.pending[skey] = maybe
  elseif oldMaybe > 0 then
    req.npending = req.npending - 1
    req.pending[skey] = nil
  end
  req.neverIn[skey] = never > 0 and never or nil
end

local function finish(self, req, status, notify)
  if req.status ~= "open" then return end
  req.status = status
  self.reqs[req.id] = nil
  eachSectionOf(req, function(skey)
    local rs = self.reqBySec[skey]
    if rs then
      rs[req.id] = nil
      if next(rs) == nil then self.reqBySec[skey] = nil end
    end
  end)
  if notify and req.callback then
    local ok, err = pcall(req.callback, req, status)
    if not ok then self.log("error", "request %d callback failed: %s", req.id, tostring(err)) end
  end
end

--- Re-checks the open requests that cover section skey.
local function recheck(self, skey)
  local rs = self.reqBySec[skey]
  if not rs then return end
  local list = {}
  for _, req in pairs(rs) do list[#list + 1] = req end
  table.sort(list, function(a, b) return a.id < b.id end)
  for _, req in ipairs(list) do
    if req.status == "open" then
      check(self, req, skey)
      if req.npending == 0 then finish(self, req, "done", true) end
    end
  end
end

--- Asks for an area to be resolved for question.
---   area      {x1, y1, z1, x2, y2, z2}
---   opts      priority (default 1, higher first), maxAge (as in query),
---             timeout (seconds; checked by World:tick)
---   callback  function(request, status), status "done" or "timeout"
--- Returns the request. If the area is already resolved, the callback runs
--- before request returns and the status is "done".
function World:request(area, question, opts, callback)
  assert(type(question) == "function", "request needs a question function")
  opts = opts or {}
  local x1, y1, z1, x2, y2, z2 = bounds(area)
  local nsec = (x2 // 4 - x1 // 4 + 1) * (y2 // 4 - y1 // 4 + 1) * (z2 // 4 - z1 // 4 + 1)
  assert(nsec <= MAX_REQUEST_SECTIONS, "request area too large: " .. nsec .. " sections")
  local now = self:now()
  local req = {
    id = self.nextId,
    area = { x1, y1, z1, x2, y2, z2 },
    question = question,
    priority = opts.priority or 1,
    since = opts.maxAge and (now - opts.maxAge) or nil,
    created = now,
    deadline = opts.timeout and (now + opts.timeout) or nil,
    callback = callback,
    status = "open",
    pending = {}, neverIn = {}, npending = 0, maybe = 0, never = 0,
  }
  self.nextId = self.nextId + 1
  self.reqs[req.id] = req
  eachSectionOf(req, function(skey)
    local rs = self.reqBySec[skey]
    if not rs then rs = {}; self.reqBySec[skey] = rs end
    rs[req.id] = req
    check(self, req, skey)
  end)
  if req.npending == 0 then finish(self, req, "done", true) end
  return req
end

--- Closes a request without calling its callback.
function World:cancel(req)
  if type(req) ~= "table" then req = self.reqs[req] end
  if req then finish(self, req, "cancelled", false) end
end

--- Expires requests past their deadline (callback with "timeout").
--- Returns how many expired.
function World:tick()
  local now, list = self:now(), {}
  for _, req in pairs(self.reqs) do
    if req.deadline and now >= req.deadline then list[#list + 1] = req end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  for _, req in ipairs(list) do finish(self, req, "timeout", true) end
  return #list
end

--- Open requests, highest priority first (then oldest).
function World:requests()
  local list = {}
  for _, req in pairs(self.reqs) do list[#list + 1] = req end
  table.sort(list, function(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    return a.id < b.id
  end)
  return list
end

-- Observations ------------------------------------------------------------------

local function addResult(total, res)
  for _, k in ipairs({ "new", "refined", "same", "changed", "skipped" }) do
    total[k] = total[k] + res[k]
  end
end

local function emitChanges(self, skey, mask, old, sec)
  if mask == 0 or #self.handlers.change == 0 then return end
  local cx, cy, cz = keys.sectionOrigin(skey)
  for i = 0, 63 do
    local b = 1 << i
    if mask & b ~= 0 then
      local lx, ly, lz = keys.local3(i)
      emit(self, "change", cx + lx, cy + ly, cz + lz,
        stateOf(old.known, old.air, old.fluid, old.bedrock, b), section.state(sec, i))
    end
  end
end

--- Applies the readings of one geolyzer scan.
---   box       {x =, y =, z =, sx =, sy =, sz =}: lowest corner (absolute)
---             and size along x, y and z
---   data      readings in geolyzer order: x fastest, then z, then y
---             (data[1 + dx + sx * (dz + sz * dy)]); nil or NaN = skipped
---   ox,oy,oz  absolute position of the geolyzer (its block is skipped)
---   opts      precise = true for a precision scan (updates `seen`)
--- A section's `watched`/`seen` times only move when the box covers the
--- whole section: a partial look does not tell that the rest is unchanged.
--- Returns totals { new, refined, same, changed, skipped, sections }.
function World:observe(box, data, ox, oy, oz, opts)
  local bx, by, bz, sx, sy, sz = box.x, box.y, box.z, box.sx, box.sy, box.sz
  local vals = { bx, by, bz, sx, sy, sz, ox, oy, oz }
  for k = 1, 9 do
    assert(math.tointeger(vals[k]), "box {x, y, z, sx, sy, sz} and observer ox, oy, oz must be integers")
  end
  assert(sx >= 1 and sy >= 1 and sz >= 1, "box size must be at least 1")
  local now = self:now()

  local per, order, n = {}, {}, 0
  for dy = 0, sy - 1 do
    for dz = 0, sz - 1 do
      for dx = 0, sx - 1 do
        n = n + 1
        local skey, i = keys.fromBlock(bx + dx, by + dy, bz + dz)
        local p = per[skey]
        if not p then
          p = { data = {}, count = 0 }
          per[skey] = p
          order[#order + 1] = skey
        end
        p.data[i + 1] = data[n]
        p.count = p.count + 1
      end
    end
  end

  local total = { new = 0, refined = 0, same = 0, changed = 0, skipped = 0, sections = #order }
  for _, skey in ipairs(order) do
    local p = per[skey]
    local sec = self.store:get(skey) or section.new()
    local old = { known = sec.known, air = sec.air, fluid = sec.fluid, bedrock = sec.bedrock }
    local seen, watched = sec.seen, sec.watched
    local cx, cy, cz = keys.sectionOrigin(skey)
    local res = self.model:observeSection(sec, p.data, ox - cx, oy - cy, oz - cz, now, opts)
    if p.count < 64 then sec.seen, sec.watched = seen, watched end
    self.store:put(skey, sec)
    res.skipped = res.skipped - (64 - p.count) -- blocks outside the box are not "skipped"
    addResult(total, res)
    emitChanges(self, skey, res.changedMask, old, sec)
    emit(self, "observe", skey, res)
    recheck(self, skey)
  end
  local c = self.counters
  c.observations = c.observations + 1
  c.readings = c.readings + total.new + total.refined + total.same + total.changed
  c.changes = c.changes + total.changed
  return total
end

--- Applies an exact observation of block (x, y, z), e.g. from
--- geolyzer.detect/analyze or a block the robot just broke.
---   kind  "air" | "solid" | "fluid"
---   info  optional { hardness = h, name = "minecraft:iron_ore" }
--- Returns "new", "refined", "same" or "changed".
function World:observeExact(x, y, z, kind, info)
  local skey, i = keys.fromBlock(x, y, z)
  local now = self:now()
  local sec = self.store:get(skey) or section.new()
  local oldState = section.state(sec, i)
  local exact
  if info then
    exact = { hardness = info.hardness, name = info.name and self.palette:id(info.name) }
  end
  local outcome = self.model:observeExact(sec, i, kind, exact, now)
  self.store:put(skey, sec)
  if outcome == "changed" then
    self.counters.changes = self.counters.changes + 1
    emit(self, "change", x, y, z, oldState, section.state(sec, i))
  end
  recheck(self, skey)
  return outcome
end

-- Persistence -------------------------------------------------------------------

--- Writes what is pending (palette first, then the store's dirty regions).
--- Returns the number of regions written.
function World:flush()
  local ok, err = self.palette:flush()
  if not ok then self.log("error", "cannot save palette: %s", tostring(err)) end
  return self.store:flush()
end

--- Flushes and releases the store. The world must not be used afterwards.
function World:close()
  self.palette:flush()
  return self.store:close()
end

function World:stats()
  local s = self.store:stats()
  local c = self.counters
  local open = 0
  for _ in pairs(self.reqs) do open = open + 1 end
  s.observations, s.readings, s.changes = c.observations, c.readings, c.changes
  s.requests, s.names = open, self.palette:size()
  return s
end

-- Questions ---------------------------------------------------------------------

--- Solid (or bedrock) -> "yes"; air or fluid -> "no".
function World.solid(b)
  if b.state == "solid" or b.state == "bedrock" then return "yes" end
  return "no"
end

--- Question from hardness values:
---   yes     hardness of the blocks wanted, e.g. {3.0, 4.5}
---   no      hardness of the other blocks that can be there, e.g.
---           {1.5, 3.0} (stone, deepslate): a value missing here is
---           assumed never to occur
---   names   optional {[name] = true}: a block with a name (analyze)
---           is "yes" when names[name], "no" otherwise
---   minGap  values closer than this cannot be told apart by readings
---           (default 0.3: the narrowest stored interval is ~0.2)
---   air, fluid, bedrock   answers for those states (default "no")
--- Answer: "no" if no wanted value fits the interval; "yes" if only wanted
--- values fit; "never" if both fit but are closer than minGap; else "maybe".
function World.hardness(spec)
  local yes, no = spec.yes or {}, spec.no or {}
  assert(#yes > 0, "a hardness question needs at least one 'yes' value")
  local gap = spec.minGap or 0.3
  local names = spec.names
  local byState = { air = spec.air or "no", fluid = spec.fluid or "no", bedrock = spec.bedrock or "no" }
  for st, a in pairs(byState) do assert(ANSWERS[a], "bad answer for " .. st .. ": " .. tostring(a)) end
  return function(b)
    local a = byState[b.state]
    if a then return a end
    if names and b.name then return names[b.name] and "yes" or "no" end
    local lo, hi = b.lo - EPS, b.hi + EPS
    local nyes, nno, vmin, vmax = 0, 0, math.huge, -math.huge
    for _, v in ipairs(yes) do
      if v >= lo and v <= hi then
        nyes = nyes + 1
        if v < vmin then vmin = v end
        if v > vmax then vmax = v end
      end
    end
    if nyes == 0 then return "no" end
    for _, v in ipairs(no) do
      if v >= lo and v <= hi then
        nno = nno + 1
        if v < vmin then vmin = v end
        if v > vmax then vmax = v end
      end
    end
    if nno == 0 then return "yes" end
    if vmax - vmin < gap then return "never" end
    return "maybe"
  end
end

return World
