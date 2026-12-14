-- geosense/interval.lua
-- The observation rule: turns what a sensor saw (a noisy geolyzer reading or
-- an exact observation) into an update of a section. Stores nothing and
-- touches no disk or network. Specification: docs/PLANO.md, section 6.2.
--
-- Noise model (OpenComputers): a reading is
--     r = hardness + u * noise * d / 33,   u uniform in [-1, 1)
-- where d is the distance between observer and block. So a reading proves
--     hardness in [r - a, r + a],   a(d) = safety * noise * d / 33 + slack
-- and what is known about a block is the intersection of its readings.
-- Air reads exactly 0 (no noise).
--
-- If the noise model is right and a block does not change, the stored
-- interval always contains the true hardness and the block is never
-- reported as changed.

local keys = require("geosense.store.keys")
local section = require("geosense.section")

local interval = {}

interval.DEFAULTS = {
  noise = 2,               -- geolyzer noise factor (OC config; calibrated)
  safety = 1.05,           -- multiplicative margin
  slack = 0.05,            -- absolute margin
  fluid = { 90, 110 },     -- an interval inside this band is a fluid (100)
  anySolid = { -1, 3276.7 }, -- a solid of unknown hardness
}

-- Two intervals that miss each other by at most this much still "touch":
-- one quantization step, so rounding never creates a false change.
local TOL = 1 / section.Q
interval.TOL = TOL

local BEDROCK = -1

local Model = {}
Model.__index = Model

--- Creates a noise model. opts: see interval.DEFAULTS.
function interval.model(opts)
  local m = setmetatable({}, Model)
  for k, v in pairs(interval.DEFAULTS) do m[k] = v end
  for k, v in pairs(opts or {}) do
    assert(interval.DEFAULTS[k] ~= nil, "unknown model option: " .. tostring(k))
    m[k] = v
  end
  assert(type(m.noise) == "number" and m.noise >= 0, "noise must be >= 0")
  assert(m.safety >= 1, "safety must be >= 1")
  assert(m.slack >= 0, "slack must be >= 0")
  assert(m.fluid[1] < m.fluid[2], "fluid band must be {min, max}")
  return m
end

-- Pure functions --------------------------------------------------------------

--- Half width of the interval proven by one reading at distance d.
function Model:halfWidth(d)
  return self.safety * self.noise * d / 33 + self.slack
end

--- "air" for an exact 0, otherwise the interval lo, hi of the reading.
function Model:fromReading(r, d)
  if r == 0 then return "air" end
  local a = self:halfWidth(d)
  return r - a, r + a
end

--- Class of a (non-air) interval: "fluid", "bedrock" or "solid".
function Model:classify(lo, hi)
  if lo >= self.fluid[1] and hi <= self.fluid[2] then return "fluid" end
  if hi < 0 then return "bedrock" end
  return "solid"
end

--- Intersection of [lo1, hi1] (the stored one) and [lo2, hi2].
--- Returns lo, hi; or nil when they are disjoint by more than tol. When they
--- only touch within tol, returns the first interval: never wider than what
--- is stored.
function interval.intersect(lo1, hi1, lo2, hi2, tol)
  local lo = lo1 > lo2 and lo1 or lo2
  local hi = hi1 < hi2 and hi1 or hi2
  if lo <= hi then return lo, hi end
  if lo - hi <= (tol or 0) then return lo1, hi1 end
  return nil
end

-- Applying to sections ----------------------------------------------------------

local function bit(i) return 1 << i end

--- Effective interval of a stored state (t = section.ivUnpack array).
local function effective(self, sec, t, i, state)
  if state == "solid" then
    return section.dq(t[2 * i + 1]), section.dq(t[2 * i + 2])
  elseif state == "fluid" then
    return self.fluid[1], self.fluid[2]
  else -- bedrock
    return BEDROCK, BEDROCK
  end
end

--- Sets block i (masks + interval array t), like section.setState but
--- without repacking. Changing the state removes the name.
local function put(sec, t, i, state, lo, hi, exact)
  local b = bit(i)
  local old = section.state(sec, i)
  sec.known = sec.known | b
  sec.air = sec.air & ~b
  sec.fluid = sec.fluid & ~b
  sec.bedrock = sec.bedrock & ~b
  if state == "air" then sec.air = sec.air | b
  elseif state == "fluid" then sec.fluid = sec.fluid | b
  elseif state == "bedrock" then sec.bedrock = sec.bedrock | b end
  if exact then sec.exact = sec.exact | b else sec.exact = sec.exact & ~b end
  if state == "solid" then
    t[2 * i + 1], t[2 * i + 2] = section.qlo(lo), section.qhi(hi)
  else
    t[2 * i + 1], t[2 * i + 2] = 0, 0
  end
  if state ~= old or state == "air" then section.setName(sec, i, nil) end
end

--- Applies one noisy reading r at distance d to block i.
--- Returns "new", "refined", "same" or "changed".
local function applyReading(self, sec, t, i, r, d)
  local state = section.state(sec, i)
  local exact = sec.exact & bit(i) ~= 0

  if r == 0 then
    if state == "air" then
      sec.exact = sec.exact | bit(i)
      return "same"
    end
    put(sec, t, i, "air", nil, nil, true)
    return state == "unknown" and "new" or "changed"
  end

  local a = self:halfWidth(d)
  local nlo, nhi = r - a, r + a

  if state == "unknown" or state == "air" then
    put(sec, t, i, self:classify(nlo, nhi), nlo, nhi, false)
    return state == "unknown" and "new" or "changed"
  end

  local slo, shi = effective(self, sec, t, i, state)
  local lo, hi = interval.intersect(slo, shi, nlo, nhi, TOL)
  local kind = lo and self:classify(lo, hi)
  if not lo or (exact and kind ~= state) then
    section.setName(sec, i, nil)
    put(sec, t, i, self:classify(nlo, nhi), nlo, nhi, false)
    return "changed"
  end

  if kind ~= state then
    put(sec, t, i, kind, lo, hi, exact)
    return "refined"
  end
  if state == "solid" then
    local qlo, qhi = section.qlo(lo), section.qhi(hi)
    if qlo > t[2 * i + 1] or qhi < t[2 * i + 2] then
      t[2 * i + 1], t[2 * i + 2] = qlo, qhi
      return "refined"
    end
  end
  return "same"
end

--- Applies the readings of one scan to a section.
---   data[i + 1]   reading of block i (nil or NaN = skip)
---   ox, oy, oz    observer position relative to the section's lowest corner
---                 (may be outside the section; the observer's own block is
---                 skipped)
---   now           geoserver clock
---   opts.precise  a precision scan (updates sec.seen)
--- Returns { new, refined, same, changed, skipped, newMask, changedMask }.
function Model:observeSection(sec, data, ox, oy, oz, now, opts)
  local t = section.ivUnpack(sec)
  local res = { new = 0, refined = 0, same = 0, changed = 0, skipped = 0, newMask = 0, changedMask = 0 }
  for i = 0, 63 do
    local r = data[i + 1]
    local lx, ly, lz = keys.local3(i)
    local dx, dy, dz = lx - ox, ly - oy, lz - oz
    if type(r) ~= "number" or r ~= r or (dx == 0 and dy == 0 and dz == 0) then
      res.skipped = res.skipped + 1
    else
      local outcome = applyReading(self, sec, t, i, r, math.sqrt(dx * dx + dy * dy + dz * dz))
      res[outcome] = res[outcome] + 1
      if outcome == "new" then res.newMask = res.newMask | bit(i)
      elseif outcome == "changed" then res.changedMask = res.changedMask | bit(i) end
    end
  end
  section.ivPack(sec, t)
  sec.watched = now
  if opts and opts.precise then sec.seen = now end
  if res.changed > 0 then sec.changedAt = now end
  return res
end

--- Applies an exact observation to block i.
---   kind  "air" | "solid" | "fluid"
---   info  optional { hardness = h, name = id } (from geolyzer.analyze)
--- Returns "new", "refined", "same" or "changed".
function Model:observeExact(sec, i, kind, info, now)
  assert(kind == "air" or kind == "solid" or kind == "fluid", "unknown kind: " .. tostring(kind))
  info = info or {}
  local t = section.ivUnpack(sec)
  local state = section.state(sec, i)
  local exact = sec.exact & bit(i) ~= 0
  local outcome

  if kind == "air" or kind == "fluid" then
    if state == kind then
      outcome = exact and "same" or "refined"
      put(sec, t, i, kind, nil, nil, true)
    else
      outcome = state == "unknown" and "new" or "changed"
      put(sec, t, i, kind, nil, nil, true)
    end
  elseif info.hardness ~= nil then
    local h = info.hardness
    local newKind = self:classify(h, h)
    if newKind == "fluid" then newKind = "solid" end -- detect/analyze said solid
    if state == "unknown" then
      outcome = "new"
    elseif state == "solid" or state == "bedrock" then
      local slo, shi = effective(self, sec, t, i, state)
      if interval.intersect(slo, shi, h, h, TOL) then
        local same = exact and state == newKind
          and t[2 * i + 1] == section.qlo(h) and t[2 * i + 2] == section.qhi(h)
        outcome = same and "same" or "refined"
      else
        outcome = "changed"
      end
    else
      outcome = "changed"
    end
    if outcome == "changed" then section.setName(sec, i, nil) end
    put(sec, t, i, newKind, h, h, true)
  else -- solid, hardness unknown
    if state == "solid" or state == "bedrock" then
      outcome = exact and "same" or "refined"
      sec.exact = sec.exact | bit(i)
    else
      outcome = state == "unknown" and "new" or "changed"
      put(sec, t, i, "solid", self.anySolid[1], self.anySolid[2], true)
    end
  end

  if info.name ~= nil and kind ~= "air" then section.setName(sec, i, info.name) end
  section.ivPack(sec, t)
  if outcome == "changed" then sec.changedAt = now end
  return outcome
end

return interval
