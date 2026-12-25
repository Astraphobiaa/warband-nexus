#!/usr/bin/env lua
--[[
    Regression test: a PvP reading that is still true at logout carries the logout's time.

    The companion calls a reading outdated when it is more than 60 s older than the last play (the
    logout). Ratings were stamped at login and after matches, Conquest at login and on change, so
    every normal session ended with "outdated" numbers although nothing had changed. At logout a
    reading gets the logout's time only while it is known to be true; every doubt keeps its own time.

    Loads the shipped PvPService*.lua and ExportService.lua under wow_stub.lua and runs Core.lua's own
    OnPlayerLogout, so the order "confirm, then export" is tested too.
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

local SCRIPT_DIR = ".github/scripts"
local ROOT = os.getenv("WN_ROOT") or "."
local stub = dofile(SCRIPT_DIR .. "/wow_stub.lua")

local KEY = "Player-01"
local WEEK = 7 * 86400
local RESET = 1791950400            -- 2026-10-14 04:00:00 UTC
local SECRET = {}
local now
local gone = false                  -- true during logout: the game must not be asked any more
local asked = {}
local function Live(name, fn)
    return function(...)
        if gone then asked[#asked + 1] = name end
        return fn(...)
    end
end

time = function() return math.floor(now) end   -- whole seconds, as in the game
GetServerTime = time
issecretvalue = function(v) return v == SECRET end

local rated, season, conquest, honorLevel, requests, tracked, moduleOn, resetKnown
C_DateAndTime = { GetSecondsUntilWeeklyReset = Live("GetSecondsUntilWeeklyReset", function()
    if not resetKnown then return nil end
    return WEEK - (now - RESET) % WEEK
end) }
GetPersonalRatedInfo = Live("GetPersonalRatedInfo", function(index) return unpack(rated[index] or { 0, 0, 0, 0, 0, 0, 0 }) end)
GetCurrentArenaSeason = Live("GetCurrentArenaSeason", function() return season end)
RequestRatedInfo = Live("RequestRatedInfo", function() requests = requests + 1 end)
C_CurrencyInfo = { GetCurrencyInfo = Live("GetCurrencyInfo", function(id)
    if id == 1602 then return { quantity = conquest, totalEarned = conquest, maxQuantity = 2200, useTotalEarnedForMaxQty = true } end
end) }
UnitHonorLevel = Live("UnitHonorLevel", function() return honorLevel end)
UnitHonor = Live("UnitHonor", function() return 100 end)
UnitHonorMax = Live("UnitHonorMax", function() return 8800 end)
UnitGUID = function() return KEY end   -- the export asks for it itself
IsInInstance = Live("IsInInstance", function() return stub.world.inInstance, stub.world.instanceType end)

local ns, WarbandNexus, Fire

local function ReadFile(rel)
    local fh = io.open(ROOT .. "/" .. rel, "rb")
    if not fh then return nil end
    local src = fh:read("*a")
    fh:close()
    return (src:gsub("^\239\187\191", ""))
end

local function LoadFile(rel, optional)
    local src = ReadFile(rel)
    if not src and optional then return end
    local chunk = assert(loadstring(assert(src, "missing file: " .. rel), "@" .. rel))
    chunk("WarbandNexus", ns)
end

-- A login or /reload: the addon starts from its files, only the saved table and the game stay.
local function StartSession(global)
    global.companionExportEnabled = true
    stub.Advance(60)                -- timers of the session before are over
    gone = false
    local handlers = {}             -- [event] = { [listener] = fn }
    local function Register(self, event, fn)
        handlers[event] = handlers[event] or {}
        handlers[event][self] = fn
    end
    local function Unregister(self, event) if handlers[event] then handlers[event][self] = nil end end
    WarbandNexus = {
        db = { global = global, profile = {}, char = {} },
        RegisterEvent = Register, RegisterMessage = Register,
        UnregisterEvent = Unregister, UnregisterMessage = Unregister,
        SendMessage = function() end, Print = function() end, ResetStorageTreeExpandState = function() end,
    }
    ns = {
        WarbandNexus = WarbandNexus,
        DebugPrint = function() end,
        CharacterService = { IsCharacterTracked = function() return tracked end },
        Utilities = {
            IsModuleEnabled = function() return moduleOn end,
            GetCharacterStorageKey = function() return KEY end,
        },
    }
    Fire = function(event, ...)
        local called = {}
        for _, fn in pairs(handlers[event] or {}) do called[#called + 1] = fn end
        for i = 1, #called do called[i](event, ...) end
    end
    LoadFile("Modules/Constants.lua")
    LoadFile("Modules/PvPService.lua")
    LoadFile("Modules/PvPService_Conquest.lua")
    LoadFile("Modules/PvPService_SessionReadings.lua", true)
    LoadFile("Modules/ExportService.lua")
    LoadFile("Modules/ExportService_Readings.lua")
    local body = ReadFile("Core.lua"):match("(function WarbandNexus:OnPlayerLogout%(.-\nend)\n")
    assert(loadstring("local WarbandNexus, ns = ...\n" .. assert(body, "OnPlayerLogout not found"), "@Core.lua"))(WarbandNexus, ns)
    Fire("PLAYER_LOGIN")
    Fire("PLAYER_ENTERING_WORLD", true, false)
end

-- Two steps: a timer that is due soon runs soon, not at the end of the whole time.
local function Pass(seconds)
    local first = math.min(seconds, 10)
    now = now + first
    stub.Advance(first)
    now = now + (seconds - first)
    stub.Advance(seconds - first)
end

local function Reply() Fire("PVP_RATED_STATS_UPDATE") end

-- A normal login: rated 3v3 and Conquest known, the server has replied, the seed reads are done.
local function Login(global)
    now = RESET + 2 * 86400
    rated = { [2] = { 1850, 1900, 1850, 120, 70, 6, 4 } }
    season, conquest, honorLevel, requests = 41, 350, 50, 0
    tracked, moduleOn, resetKnown = true, true, true
    stub.world.inInstance, stub.world.instanceType = false, "none"
    StartSession(global or { characters = { [KEY] = { isTracked = true, lastSeen = now } }, pvpProgress = {}, pvpMatches = {} })
    Pass(2)
    Reply()
    Pass(600)
end

local function Enter(kind)
    stub.world.inInstance, stub.world.instanceType = kind ~= "none", kind
    Fire("PLAYER_ENTERING_WORLD", false, false)
end

-- Logs out and returns what the export file says: 3v3 row, Conquest and honor, time of the part.
local function Logout()
    WarbandNexusCompanionDB = nil
    gone, asked = true, {}
    WarbandNexus:OnPlayerLogout()
    gone = false
    local part = WarbandNexusCompanionDB and WarbandNexusCompanionDB.parts[KEY .. "|pvp"]
    assert(part, "no pvp part exported")
    local rating = part.json:match('{[^{}]*"bracket":"3v3"[^{}]*}') or ""
    return tonumber(rating:match('"updated_at":(%d+)')), tonumber(part.json:match('"conquest_at":(%d+)')), part
end

local function Check(what, ratingTrue, conquestTrue)
    local ratingAt, conquestAt = Logout()
    if ratingTrue ~= nil then
        assert_eq(ratingAt == time(), ratingTrue, what .. (ratingTrue and ": the rating has the logout's time" or ": the rating keeps its time"))
    end
    if conquestTrue ~= nil then
        assert_eq(conquestAt == time(), conquestTrue, what .. (conquestTrue and ": Conquest has the logout's time" or ": Conquest keeps its time"))
    end
end

print("Phase 1: a session in which nothing changed")
do
    Login()
    Pass(3600)
    local ratingAt, conquestAt, part = Logout()
    assert_eq(ratingAt, now, "the exported rating has the logout's time")
    assert_eq(conquestAt, now, "the exported Conquest has the logout's time")
    assert_eq(part.data_at, now, "the part is dated by it")
    assert_eq(table.concat(asked, ","), "", "logout asks the game nothing about PvP")
    local progress = WarbandNexus.db.global.pvpProgress[KEY]
    assert_eq(progress.brackets["3v3"].rating, 1850, "the saved rating is untouched")
    assert_eq(progress.conquest.amount, 350, "the saved Conquest is untouched")

    -- /reload: the same logout handler, then a new session that must earn its own knowledge.
    local global, reloadAt = WarbandNexus.db.global, now
    rated = {}
    now = now + 100
    StartSession(global)
    Pass(1)
    local again = Logout()
    assert_eq(again, reloadAt, "after /reload a saved rating is not confirmed without a new reply")
end

print("Phase 2: ratings, only the server's reply counts")
do
    Login()
    local global = WarbandNexus.db.global
    rated = { [2] = { 1850, 1900, 1850, 120, 70, 6, 4 } }
    StartSession(global)
    Pass(3600)                      -- the fallback read values, no reply came
    Check("no reply in this session", false, true)

    Login()
    rated = { [2] = { SECRET, SECRET, SECRET, SECRET, SECRET, SECRET, SECRET } }
    Pass(600)
    Reply()
    Pass(600)
    Check("the last reply was unreadable", false, true)

    Login()
    season = SECRET
    Reply()
    Pass(600)
    Check("the season is unknown", false)
end

print("Phase 3: ratings and matches")
do
    Login()
    Enter("arena")
    Fire("PVP_MATCH_ACTIVE")
    Pass(300)
    Fire("PVP_MATCH_COMPLETE", 0, 300)
    local endedAt = now
    Pass(600)                       -- only the fallback reads, with the old rating
    local ratingAt = Logout()
    assert_eq(ratingAt < endedAt, true, "a finished match without a reply: the old rating gets no newer time")

    Login()
    Enter("arena")
    Fire("PVP_MATCH_ACTIVE")
    Pass(300)
    Fire("PVP_MATCH_COMPLETE", 0, 300)
    rated[2] = { 1870, 1900, 1870, 121, 71, 7, 5 }
    Pass(1)
    Reply()
    Enter("none")
    Pass(600)
    Check("a finished match with a newer reply", true)

    Login()
    Enter("pvp")
    Pass(60)
    Reply()                         -- the group finder was opened during the match
    Pass(600)
    Check("logout during a match", false)

    Login()
    Enter("arena")
    Pass(60)
    Reply()
    Pass(60)
    requests = 0
    Enter("none")
    assert_eq(requests, 1, "a left match asks for the new ratings")
    Pass(600)
    Check("a left match without a reply", false)

    Login()
    Enter("arena")
    Pass(60)
    Enter("none")
    Pass(1)
    Reply()
    Pass(600)
    Check("a left match with a newer reply", true)

    -- A read during the match and a logout soon after it: a time from the match is so close to the
    -- logout that the companion would call the old rating current.
    local function LeaveSoon(what, enteredAt)
        Pass(30)
        Enter("none")
        Pass(5)
        local at = Logout()
        assert_eq(at ~= nil and at < enteredAt, true, what .. ": the old rating gets no time from the match")
        assert_eq(WarbandNexus.db.global.pvpProgress[KEY].brackets["3v3"].rating, 1850, what .. ": its value is kept")
    end

    Login()
    local enteredAt = now
    Enter("arena")
    Fire("PVP_MATCH_ACTIVE")
    LeaveSoon("the read at the start of a match", enteredAt)

    Login()
    enteredAt = now
    Enter("arena")
    Reply()
    LeaveSoon("a server reply during a match", enteredAt)

    Login()
    enteredAt = now
    stub.world.inInstance, stub.world.instanceType = true, "arena"
    StartSession(WarbandNexus.db.global)
    LeaveSoon("a login during a match", enteredAt)

    Login()
    enteredAt = now
    Enter("arena")
    ns.PvPService:OnModuleToggled(false)
    ns.PvPService:OnModuleToggled(true)
    LeaveSoon("the module switched on during a match", enteredAt)

    Login()
    Enter(SECRET)
    Pass(1)
    Reply()
    Pass(600)
    Check("unknown whether in a match", false)

    Login()
    Enter("party")
    Pass(600)
    Check("a dungeon is no match", true)
end

print("Phase 4: Conquest")
do
    Login()
    conquest = 400
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 400, 50)
    Check("a change that was not read yet", true, false)

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 400, 50)
    conquest = 400
    Pass(600)
    local _, conquestAt = Logout()
    assert_eq(conquestAt, now, "a change that was read: the logout's time")
    assert_eq(WarbandNexus.db.global.pvpProgress[KEY].conquest.amount, 400, "with the new amount, though no other service reported it")

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 400, 50)
    Fire("HONOR_XP_UPDATE")         -- reads in the same moment, the amount may still be the old one
    Check("a read in the moment of the change", nil, false)

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 400, 50)
    Pass(0.9)
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 450, 50)
    Pass(0.2)                       -- the read of the first event, too early for the second
    now = now + 600
    Check("a second change during the read delay", nil, false)

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 400, 50)
    Pass(0.9)
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 450, 50)
    Pass(0.2)
    conquest = 450                  -- the client catches up after the first read
    Pass(600)
    Check("a second change that got its own read", nil, true)
    assert_eq(WarbandNexus.db.global.pvpProgress[KEY].conquest.amount, 450, "with the amount of the second change")

    Login()
    Enter("arena")
    Fire("PVP_MATCH_ACTIVE")
    Pass(300)
    Fire("PVP_MATCH_COMPLETE", 0, 300)
    Check("a finished match whose reward was not read yet", false, false)

    Login()
    Enter("arena")
    Pass(300)
    Enter("none")
    Check("a left match whose reward was not read yet", false, false)

    Login()
    Enter("pvp")
    Fire("PVP_MATCH_ACTIVE")
    Pass(300)
    Fire("PVP_MATCH_COMPLETE", 0, 300)
    Pass(600)                       -- no currency event: the match gave no Conquest
    Check("a finished match without a reward", nil, true)

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", nil)
    Check("an event that names no currency", true, false)

    Login()
    Fire("CURRENCY_DISPLAY_UPDATE", 1792, 5, 5)
    Check("another currency", true, true)

    Login()
    conquest = SECRET
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, SECRET, SECRET)
    Pass(600)
    Check("an unreadable amount", true, false)

    Login()
    honorLevel = SECRET
    Fire("HONOR_LEVEL_UPDATE")
    Pass(600)
    Check("an unreadable honor level, which is dated by Conquest", true, false)
end

print("Clients without a port")
do
    Login()
    WOW_PROJECT_ID = 1
    Logout()
    assert_eq(WarbandNexusCompanionDB.flavor, "retail", "Retail is exported as Retail")
    for _, project in ipairs({ 2, 5, 19 }) do   -- Classic Era, TBC, MoP
        Login()
        WOW_PROJECT_ID = project
        WarbandNexusCompanionDB = nil
        WarbandNexus:OnPlayerLogout()
        assert_eq(WarbandNexusCompanionDB, nil, "project " .. project .. " exports nothing")
    end
    WOW_PROJECT_ID = nil
end

print("Phase 5: season, week, module and tracking")
do
    Login()
    season = 42
    Fire("ARENA_SEASON_WORLD_STATE")
    Pass(600)
    Check("a season change", false, false)

    Login()
    season = 42
    Reply()
    Pass(600)
    Check("a season change seen with the reply", true, false)

    Login()
    Fire("ARENA_SEASON_WORLD_STATE")
    Pass(600)
    Check("a season event without a change", true, true)

    Login()
    local confirmedAfterReset = RESET + WEEK + 600
    now = confirmedAfterReset
    Check("the weekly reset passed", false, false)

    Login()
    resetKnown = false
    Reply()
    Fire("CURRENCY_DISPLAY_UPDATE", 1602, 350, 0)
    Pass(600)
    Check("the weekly reset is unknown", false, false)

    Login()
    moduleOn = false
    ns.PvPService:OnModuleToggled(false)
    Pass(600)
    Check("the module is off", false, false)

    Login()
    moduleOn = false
    ns.PvPService:OnModuleToggled(false)
    Pass(600)
    moduleOn = true
    ns.PvPService:OnModuleToggled(true)
    Pass(600)
    Check("the module was off for a while, no new reply", false, true)

    Login()
    tracked = false
    Pass(600)
    local progress = WarbandNexus.db.global.pvpProgress[KEY]
    local before = progress.brackets["3v3"].updatedAt
    Logout()
    assert_eq(progress.brackets["3v3"].updatedAt, before, "an untracked character is not touched")

    Login()
    tracked = false
    Fire("HONOR_XP_UPDATE")
    tracked = true
    Pass(600)
    Check("a change came while the character was untracked", nil, false)
end

print("Phase 6: saved data of an older version")
do
    now = RESET + 2 * 86400
    Login({ characters = { [KEY] = { isTracked = true, lastSeen = now } }, pvpMatches = {}, pvpProgress = { [KEY] = {
        honor = { level = 12 }, ratedUpdated = RESET, brackets = { ["2v2"] = { rating = 1500, seasonPlayed = 3 } },
    } } })
    Pass(600)
    Check("a row without times", true, true)
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers" .. (stub.errors[1] and (": " .. stub.errors[1]) or ""))

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("PvP logout readings suite failed with " .. failed .. " failure(s).")
end
print("PvP logout readings suite: ALL TESTS PASSED.")
