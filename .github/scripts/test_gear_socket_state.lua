-- A gemmed item is not missing a gem; only a socket without one counts. Run: luajit <this file>
-- Loads the real function out of GearService.lua, so the test follows the code.
local source = assert(io.open("Modules/GearService.lua")):read("*a")
local body = assert(source:match("\n(local function ApplySocketState.-\nend)\n"), "ApplySocketState not found")
local sockets
local env = setmetatable({ C_Item = { GetItemNumSockets = function() return sockets end } }, { __index = _G })
local chunk = assert(loadstring(body .. "\nreturn ApplySocketState"))
setfenv(chunk, env)
local apply = chunk()

local failed = 0
local function check(name, link, n, wantCount, wantMissing)
    sockets = n
    local slot = { isMissingGem = true } -- a flag an older scan stored
    apply(slot, link)
    if slot.socketCount ~= wantCount or slot.isMissingGem ~= wantMissing then
        failed = failed + 1
        print("FAIL " .. name, slot.socketCount, slot.isMissingGem)
    end
end
check("all sockets filled", "|Hitem:268265:0:240967:240913::::90|h", 2, 2, nil)
check("one of two filled", "|Hitem:268265:8015:240967:::::90|h", 2, 2, true)
check("empty socket", "|Hitem:198324::::::::60|h", 1, 1, true)
check("no socket", "|Hitem:1:::::::::90|h", 0, nil, nil)
check("item not loaded, gem in link", "|Hitem:268217:6586:240914::::::90|h", 0, 1, nil)
check("no link", nil, 1, nil, nil)
if failed > 0 then os.exit(1) end
print("ok gear socket state")
