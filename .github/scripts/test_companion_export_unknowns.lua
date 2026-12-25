#!/usr/bin/env lua
--[[
    Regression test: the companion export never sends an unknown value as a real one.

    - A character whose money was never read has no money_copper (it was 0).
    - A warband bank 0 read before the bank data is there does not replace the last good amount;
      a 0 after ACCOUNT_MONEY or an opened bank does.
    - A failed export leaves a mark beside the old snapshot; the next good one removes it.
    - Gear rows carry item name and icon on Forever only; the link itself is never sent.

    Loads the shipped Utilities.lua and ExportService.lua and runs the logout export.
]]

local passed, failed = 0, 0
local function assert_eq(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

local ROOT = os.getenv("WN_ROOT") or "."
local KEY = "Player-1-00000001"
local SECRET = {}
local now, deposited = 1000, 0
local events, ns, addon
local loadstring = loadstring or load

time = function() return now end
GetServerTime = time
issecretvalue = function(v) return v == SECRET end
UnitGUID = function() return KEY end
Enum = { BankType = { Account = 2 }, BagIndex = {} }
C_Bank = { FetchDepositedMoney = function() return deposited end }
C_Item = {
    GetItemIconByID = function(id)
        if id == 13 then error("no such item") end
        return ({ [10] = 135005, [11] = 134400, [12] = SECRET })[id]
    end,
}

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
end

-- A login or /reload: only the saved tables stay.
local function StartSession(global, forever)
    global.companionExportEnabled = true
    events = {}
    addon = {
        db = { global = global, profile = {}, char = {} },
        RegisterEvent = function(_, event, fn) events[event] = fn end,
    }
    ns = { WarbandNexus = addon, Constants = { IS_FOREVER_BUILD = forever or false } }
    LoadFile("Modules/Utilities.lua")
    LoadFile("Modules/ExportService.lua")
    LoadFile("Modules/ExportService_Readings.lua")
end
local function Fire(event) if events[event] then events[event](event) end end
local function Logout() now = now + 100; addon:ExportCompanionSnapshotOnLogout() end
local function Part(key) return WarbandNexusCompanionDB.parts[key].json end
local function Row(json, field, value) return json:match('{[^{}]*"' .. field .. '":' .. value .. '[^{}]*}') or "" end

print("Money of a character")
do
    StartSession({ characters = {
        ["Player-1-00000001"] = { name = "Never", realm = "R", lastSeen = 1 },
        ["Player-1-00000002"] = { name = "Zero", realm = "R", lastSeen = 1, gold = 0, silver = 0, copper = 0 },
        ["Player-1-00000003"] = { name = "Some", realm = "R", lastSeen = 1, gold = 2, silver = 3, copper = 4 },
        ["Player-1-00000004"] = { name = "Legacy", realm = "R", lastSeen = 1, totalCopper = 77 },
    } })
    Logout()
    local roster = Part("_account|roster")
    local function money(name) return Row(roster, "name", '"' .. name .. '"'):match('"money_copper":(%d+)') end
    assert_eq(money("Never"), nil, "never read: no amount")
    assert_eq(money("Zero"), "0", "a stored 0 stays 0")
    assert_eq(money("Some"), "20304", "a stored amount")
    assert_eq(money("Legacy"), "77", "the old total")
    assert_eq(ns.Utilities:GetCharTotalCopper({}), 0, "sums still count an unread character as 0")
    assert_eq(ns.Utilities:GetCharTotalCopper(nil), 0, "sums still accept a missing row")
end

print("Warband bank money")
do
    local function Session(known, read, event)
        local g = { characters = {}, warbandBank = { money = known, moneyAt = known and 500 or nil } }
        deposited = read
        StartSession(g)
        if event then Fire(event) end
        Logout()
        local json = Part("_account|state")
        assert_eq(tonumber(json:match('"warband_money_at":(%d+)')), g.warbandBank.moneyAt, "the time of the read is exported")
        return json:match('"warband_money_copper":(%d+)'), g.warbandBank.moneyAt
    end
    local amount, at = Session(900, 0)
    assert_eq(amount, "900", "an unconfirmed 0 keeps the last amount")
    assert_eq(at, 500, "and its time")
    assert_eq(Session(nil, 0), nil, "an unconfirmed 0 is not a first amount")
    amount, at = Session(900, 0, "ACCOUNT_MONEY")
    assert_eq(amount, "0", "spent down to 0: the 0 arrives")
    assert_eq(at, now, "with its own time")
    assert_eq(Session(900, 0, "BANKFRAME_OPENED"), "0", "an opened bank confirms the 0")
    assert_eq(Session(900, 300), "300", "any other amount needs no event")
    amount, at = Session(900, 900)
    assert_eq(at, now, "the same amount read again is a newer reading")
    assert_eq(Session(900, SECRET, "ACCOUNT_MONEY"), "900", "a secret read keeps the last amount")
    deposited = 0
end

print("A failed export")
do
    local g = { characters = {} }
    StartSession(g)
    Logout()
    local old = WarbandNexusCompanionDB
    local oldAt, build = old.exported_at, ns.ExportService.BuildRoster
    ns.ExportService.BuildRoster = function() return ("x")() end
    Logout()
    assert_eq(WarbandNexusCompanionDB.exportErrorAt, now, "the time of the failure is saved")
    assert_eq((WarbandNexusCompanionDB.exportError or ""):match("^test_companion_export_unknowns%.lua:%d+$") ~= nil, true,
        "the reason is file and line")
    assert_eq(WarbandNexusCompanionDB.exported_at, oldAt, "the old snapshot keeps its time")
    assert_eq(WarbandNexusCompanionDB.parts, old.parts, "the old parts stay")
    ns.ExportService.BuildRoster = function() error("Somename-Realm", 0) end
    Logout()
    assert_eq(WarbandNexusCompanionDB.exportError, "unknown", "the text of an error is never saved")
    ns.ExportService.BuildRoster = build
    Logout()
    assert_eq(WarbandNexusCompanionDB.exportErrorAt, nil, "a good export removes the time")
    assert_eq(WarbandNexusCompanionDB.exportError, nil, "and the reason")
    assert_eq(WarbandNexusCompanionDB.exported_at, now, "and is the new snapshot")

    WarbandNexusCompanionDB = nil
    ns.ExportService.BuildRoster = function() error("x") end
    Logout()
    assert_eq(WarbandNexusCompanionDB and WarbandNexusCompanionDB.exportErrorAt, now, "a first export that fails leaves the mark too")
    WarbandNexusCompanionDB = nil
end

print("Gear: item name and icon")
do
    local function Gear(forever)
        WarbandNexusCompanionDB = nil
        StartSession({
            characters = { [KEY] = { name = "A", realm = "R", isTracked = true, lastSeen = 1 } },
            gearData = { [KEY] = { lastScan = 5, slots = {
                [1] = { itemID = 10, itemLink = "|cnIQ2:|Hitem:10::::::::16:1489::::::::Player-1-0000000F:|h[Colorful Kilt |A:Professions-ChatIcon-Quality-Tier2:17:15::1|a]|h|r" },
                [2] = { itemID = 11, itemLink = "|cnIQ2:|Hitem:11::|h[]|h|r" },
                [3] = { itemID = 12, itemLink = SECRET },
                [5] = { itemID = 13 },
            } } },
        }, forever)
        Logout()
        return Part(KEY .. "|gear")
    end
    local json = Gear(true)
    local kilt = Row(json, "slot_id", 1)
    assert_eq(kilt:match('"item_name":"([^"]*)"'), "Colorful Kilt", "Forever: the name without the quality mark")
    assert_eq(kilt:match('"icon_id":(%d+)'), "135005", "Forever: the icon")
    for _, slot in ipairs({ 2, 3, 5 }) do
        local row = Row(json, "slot_id", slot)
        assert_eq(row ~= "" and not row:find("item_name") and not row:find("icon_id"), true, "Forever: slot " .. slot .. " is unknown, both absent")
    end
    assert_eq(json:find("Hitem", 1, true) or json:find("Player-", 1, true), nil, "no link and no crafter")

    json = Gear(false)
    assert_eq(json:find("item_name", 1, true) or json:find("icon_id", 1, true), nil, "Retail: neither field")
    assert_eq(Row(json, "slot_id", 1),
        '{"is_crafted":0,"item_id":10,"missing_enchant":0,"missing_gem":0,"slot_id":1}', "Retail: the row is unchanged")
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
