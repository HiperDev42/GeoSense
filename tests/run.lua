-- Test runner (plain Lua 5.3, outside the game).
--   lua5.3 tests/run.lua            all tests
--   lua5.3 tests/run.lua disk       only tests whose name contains "disk"
package.path = "./src/lib/?.lua;./src/lib/?/init.lua;./tests/?.lua;" .. package.path

local T = require("t")

local FILES = { "test_keys", "test_lru", "test_regionfile", "test_store", "test_section", "test_interval", "test_world", "test_package" }
for _, f in ipairs(FILES) do require(f) end

os.exit(T.run(arg[1]) and 0 or 1)
