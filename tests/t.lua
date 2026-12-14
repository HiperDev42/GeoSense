-- Minimal test framework.
local T = { cases = {} }

function T.test(name, fn)
  T.cases[#T.cases + 1] = { name = name, fn = fn }
end

local function fmt(v)
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end

function T.eq(got, want, msg)
  if got ~= want then
    error(string.format("%sexpected %s, got %s", msg and (msg .. ": ") or "", fmt(want), fmt(got)), 2)
  end
end

function T.ok(cond, msg)
  if not cond then error(msg or "assertion failed", 2) end
end

--- fn must raise an error whose message contains `pattern` (plain text).
function T.raises(fn, pattern)
  local ok, err = pcall(fn)
  if ok then error("expected an error containing '" .. pattern .. "'", 2) end
  if not tostring(err):find(pattern, 1, true) then
    error("error '" .. tostring(err) .. "' does not contain '" .. pattern .. "'", 2)
  end
end

function T.run(filter)
  local pass, fail = 0, 0
  for _, c in ipairs(T.cases) do
    if not filter or c.name:find(filter, 1, true) then
      local ok, err = xpcall(c.fn, debug.traceback)
      if ok then
        pass = pass + 1
        print("ok    " .. c.name)
      else
        fail = fail + 1
        print("FAIL  " .. c.name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
      end
    end
  end
  print(string.format("\n%d passed, %d failed", pass, fail))
  return fail == 0
end

return T
