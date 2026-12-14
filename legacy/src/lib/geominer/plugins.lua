-- geominer/plugins.lua
-- Extension point for features that live in other libraries (for example an
-- energy manager). Plugins are listed in the `plugins` config key and are
-- loaded with require(). A plugin is a table that may export:
--
--   init(ctx)          called once at startup
--   check(ctx)         called before every step of a trip; return
--                      false, "reason" to make the robot go back to base
--                      (e.g. "low energy"). The trip resumes afterwards.
--   dock(ctx)          called at the base after unloading (e.g. wait for the
--                      charger); return false, "reason" to stop the program.
--
-- ctx = { cfg, caps, state, nav, log, distanceHome = function() ... end }

local plugins = {}

local loaded = {}

function plugins.load(names, ctx)
  loaded = {}
  for _, name in ipairs(names or {}) do
    local ok, mod = pcall(require, name)
    if not ok then
      return false, "cannot load plugin '" .. name .. "': " .. tostring(mod)
    end
    if type(mod) ~= "table" then
      return false, "plugin '" .. name .. "' must return a table"
    end
    if mod.init then mod.init(ctx) end
    loaded[#loaded + 1] = { name = name, mod = mod }
  end
  return true
end

function plugins.count()
  return #loaded
end

--- Runs every plugin check. Returns true, or false and the first reason.
function plugins.check(ctx)
  for _, p in ipairs(loaded) do
    if p.mod.check then
      local ok, why = p.mod.check(ctx)
      if not ok then return false, why or (p.name .. " check failed") end
    end
  end
  return true
end

--- Runs every plugin dock action. Returns true, or false and a reason.
function plugins.dock(ctx)
  for _, p in ipairs(loaded) do
    if p.mod.dock then
      local ok, why = p.mod.dock(ctx)
      if ok == false then return false, why or (p.name .. " dock failed") end
    end
  end
  return true
end

return plugins
