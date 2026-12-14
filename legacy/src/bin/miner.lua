-- /usr/bin/miner.lua — minerador com geolyzer para OpenComputers: Rebooted
-- Use `miner help` para ver os comandos.

local app = require("geominer.app")

local args, opts = app.parse(...)
local ok, err = app.run(args, opts)
if not ok then
  io.stderr:write("miner: " .. tostring(err) .. "\n")
  return 1
end
