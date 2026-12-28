#!/usr/bin/env lua5.1
--[[
    Try count change log (TryCounterService_CountLog): one short line per real change, no trace spam.
    Run from the repo root:  luajit .github/scripts/test_try_count_log.lua
]]
local H = dofile(".github/scripts/wow_addon_harness.lua")
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
_G.GetZoneText = function() return "The Maw" end

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg
        .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end

local lines = {}
WN.Print = function(_, msg) lines[#lines + 1] = tostring(msg) end
local function Printed(fn) lines = {} fn() return #lines end
local function Has(text) return table.concat(lines, "\n"):find(text, 1, true) ~= nil end
local profile = WN.db.profile
profile.debugMode, profile.debugTryCounterLoot, profile.debugVerbose = false, false, false

print("[1] the log records without any debug switch and stays quiet")
check(Printed(function() WN:SetTryCount("item", 900001, 36, "Set by hand") end), 0, "nothing in chat")
WN:SetTryCount("item", 900001, 36)
WN:AddTryCountDelta("item", 900001, 1)
check(Printed(function() WN:PrintTryCountLog() end), 3, "header and two real changes, the unchanged write left out")
check(Has("0 > 36") and Has("Set by hand") and Has("The Maw"), true, "old and new count, reason and zone")

print("[2] a miss carries the lane that counted it")
local drop = { type = "item", itemID = 900002, name = "Probe" }
Fns.TryCounterLootDebugDropLines(WN, "LockoutQuest 1 npc:2", { drop })
Fns.ProcessMissedDrops({ drop })
stub.Advance(0.1)
Fns.ProcessMissedDrops({ drop }, { sync = true })
Printed(function() WN:PrintTryCountLog() end)
check(Has("0 > 1|r | LockoutQuest 1 npc:2"), true, "reason survives the one-frame delay")
check(Has("1 > 2|r | Loot |"), true, "and does not stick to the next miss")

print("[3] loot debug prints one line per change; the trace needs Debug Verbose")
profile.debugMode, profile.debugTryCounterLoot = true, true
check(Printed(function()
    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, false) stub.Fire("LOOT_CLOSED") stub.Advance(1)
end), 0, "looting something untracked prints nothing")
check(Printed(function() WN:AddTryCountDelta("item", 900001, 1) end), 1, "one change, one line")
stub.Advance(1)
check(Printed(function() for i = 1, 40 do WN:SetTryCount("item", 910000 + i, 5, "Statistics") end end), 6,
    "a sync that moves 40 counts prints five lines and a pointer to the log")
check(Printed(function() WN:PrintTryCountLog() end), 16, "the log shows the last 15")
profile.debugVerbose = true
check(Printed(function()
    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, false) stub.Fire("LOOT_CLOSED") stub.Advance(1)
end) > 0, true, "Debug Verbose brings the full trace back")

print("[4] the self test leaves no entries")
profile.debugMode = false
WN:SetTryCount("item", 900003, 7, "Marker")
if WN.RunTryCounterFullTest then WN:RunTryCounterFullTest() end
Printed(function() WN:PrintTryCountLog() end)
check(lines[#lines]:find("Marker", 1, true) ~= nil, true, "last entry is still the one before the test")
check(RT.countLogPaused, nil, "recording resumes")

print(("\nTotal Checks: %d | Failures: %d"):format(checks, failures))
if failures > 0 then os.exit(1) end
