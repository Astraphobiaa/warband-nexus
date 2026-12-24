#!/usr/bin/env lua
--[[
    Regression test: PvE / PvP snapshots never replace stored progress with an unready read.

    - UpdateMythicPlusRunHistory wrote {} over this week's runs when GetRunHistory read nil / empty
      (before CHALLENGE_MODE_MAPS_UPDATE at login).
    - SyncVaultDataFromScanner kept dungeonRunCounts / worldTierProgress from last week on a reused
      vault entry, so tooltips showed last week's Heroic/Mythic runs and delve tiers.
    - PvPService:SnapshotRatedInfo's login / pre-match fallbacks wrote the all-zero pre-reply read
      of GetPersonalRatedInfo over stored ratings.
    - Saved-instance boss rows stored a raw (possibly secret) isKilled.
    - Rated brackets shared one time and survived a season change; Conquest was never saved, so the
      companion export could not tell which numbers were current.
    Loads the shipped PvECacheService.lua, PvPService*.lua and ExportService.lua under wow_stub.lua.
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

local WEEK = 7 * 86400
local RESET = 1791950400            -- 2026-10-14 04:00:00 UTC
local now = RESET + 2 * 86400
GetServerTime = function() return now end
time = function() return now end
C_DateAndTime = { GetSecondsUntilWeeklyReset = function() return (RESET + WEEK) - now end }

local ns = {}
local WarbandNexus = {
    db = {
        global = {
            characters = {},
            pveCache = {
                delves = { characters = {}, companion = {} },
                lockouts = { worldBosses = {}, raids = {}, dungeons = {} },
                mythicPlus = {}, greatVault = { activities = {}, rewards = {} },
            },
        },
        profile = {}, char = {},
    },
    SendMessage = function() end,
    RegisterMessage = function() end,
    RegisterEvent = function() end,
    RegisterBucketEvent = function() end,
    Print = function() end,
}
ns.WarbandNexus = WarbandNexus
ns.DebugPrint = function() end
ns.DebugVerbosePrint = function() end
ns.IsDebugModeEnabled = function() return false end
ns.Profiler = { enabled = false, CAT = {}, Start = function() end, Stop = function() end, SliceLabel = function() return "" end }
ns.Utilities = {
    IsModuleEnabled = function() return true end,
    GetCharacterKey = function() return "Player-01" end,
    GetCharacterStorageKey = function() return "Player-01" end,
    GetCanonicalCharacterKey = function(_, k) return k end,
}

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk, err = loadstring(src, "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

LoadFile("Modules/Constants.lua")
LoadFile("Modules/ResetService.lua")
LoadFile("Modules/PvECacheService.lua")
LoadFile("Modules/PvECacheService_MythicPlus.lua")
LoadFile("Modules/PvECacheService_Vault.lua")
LoadFile("Modules/PvPService.lua")
LoadFile("Modules/PvPService_Conquest.lua")
LoadFile("Modules/PvPService_SessionReadings.lua")
LoadFile("Modules/ExportService.lua")
LoadFile("Modules/ExportService_Readings.lua")

local KEY = "Player-01"
local mp = WarbandNexus.db.global.pveCache.mythicPlus
ns.CharacterService = ns.CharacterService or {}
ns.CharacterService.IsCharacterTracked = function() return true end

print("Phase 1: An unready run history read keeps this week's runs")
do
    local history = { { mapChallengeModeID = 500, level = 12, completed = true } }
    C_MythicPlus = { GetRunHistory = function() return history end }
    C_ChallengeMode = { GetMapUIInfo = function() return "Halls" end }
    WarbandNexus:UpdateMythicPlusRunHistory(KEY)
    assert_eq(#(mp.runHistory[KEY] or {}), 1, "this week's run stored")
    history = nil
    WarbandNexus:UpdateMythicPlusRunHistory(KEY)
    assert_eq(#(mp.runHistory[KEY] or {}), 1, "nil read keeps this week's runs")
    history = {}
    WarbandNexus:UpdateMythicPlusRunHistory(KEY)
    assert_eq(#(mp.runHistory[KEY] or {}), 1, "empty read keeps this week's runs")
end

print("Phase 2: A reused vault entry drops last week's run counts and delve tiers")
do
    local gv = WarbandNexus.db.global.pveCache.greatVault
    gv.activities[KEY] = {
        raids = {}, mythicPlus = {}, pvp = {}, world = {}, lastUpdate = RESET - 3600,
        weeklyResetTime = RESET,                       -- next reset as of last week's snapshot
        dungeonRunCounts = { heroic = 4, mythic = 8, mythicPlus = 8 },
        worldTierProgress = { { activityTierID = 1, difficulty = 8, numPoints = 3 } },
    }
    Enum = Enum or {}
    Enum.WeeklyRewardChestThresholdType = Enum.WeeklyRewardChestThresholdType or { Raid = 3, Activities = 1, RankedPvP = 2, World = 6 }
    WarbandNexus:SyncVaultDataFromScanner({ { type = 1, index = 1, progress = 0, threshold = 1, level = 0 } })
    local act = gv.activities[KEY]
    assert_eq(act.dungeonRunCounts, nil, "last week's dungeon run counts dropped")
    assert_eq(act.worldTierProgress, nil, "last week's delve tier progress dropped")
end

print("Phase 3: PvP fallbacks do not overwrite stored ratings with an all-zero read")
do
    local live = { 0, 0, 0, 0, 0, 0, 0 }
    GetPersonalRatedInfo = function() return unpack(live) end
    GetCurrentArenaSeason = function() return 0 end
    local store = { brackets = { ["3v3"] = { rating = 1850, seasonBest = 1900, seasonPlayed = 120 } }, honor = {} }
    WarbandNexus.db.global.pvpProgress = { [KEY] = store }
    store.ratedUpdated = RESET - 3600                  -- last week's snapshot
    GetCurrentArenaSeason = function() return 41 end
    ns.PvPService:SnapshotRatedInfo(true)              -- T+5 login / pre-match fallback
    assert_eq(store.brackets["3v3"].rating, 1850, "fallback keeps the stored rating")
    assert_eq(store.ratedUpdated, RESET - 3600, "a pass with every bracket skipped does not refresh the weekly stamp")
    ns.PvPService:SnapshotRatedInfo(nil, true)         -- authoritative server reply
    assert_eq(store.brackets["3v3"].rating, 0, "the server reply may still reset it")
end

-- Live values per bracket index: rating, seasonBest, weeklyBest, seasonPlayed, seasonWon, weeklyPlayed, weeklyWon.
local EMPTY = { 0, 0, 0, 0, 0, 0, 0 }
local liveRated = {}
local liveSeason = 41
local ratedRequests = 0
GetPersonalRatedInfo = function(index) return unpack(liveRated[index] or EMPTY) end
GetCurrentArenaSeason = function() return liveSeason end
RequestRatedInfo = function() ratedRequests = ratedRequests + 1 end
local SECRET = {}
issecretvalue = function(v) return v == SECRET end

local function NewStore(store)
    WarbandNexus.db.global.pvpProgress = { [KEY] = store }
    return store
end

local function ExportPvP()
    local data = ns.ExportService.BuildPvP(WarbandNexus.db.global, KEY)
    local byName = {}
    for i = 1, #data.brackets do byName[data.brackets[i].bracket] = data.brackets[i] end
    return data.pvp, byName
end

print("Phase 4: Every bracket carries the time it was really read")
do
    local old = RESET - 3600
    local store = NewStore({ honor = {}, seasonNumber = 41, ratedUpdated = old, brackets = {
        ["2v2"] = { rating = 1500, seasonPlayed = 10, updatedAt = old },
        ["3v3"] = { rating = 1850, seasonPlayed = 120, updatedAt = old },
    } })
    liveRated = { [1] = { 1520, 1520, 1520, 12, 7, 2, 1 } }
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(store.brackets["2v2"].updatedAt, now, "a bracket that was read gets the time of the read")
    assert_eq(store.brackets["3v3"].updatedAt, old, "a skipped all-zero read keeps the old time")
    assert_eq(store.brackets.rbg.updatedAt, nil, "an all-zero read before the reply proves no time")
    local _, rows = ExportPvP()
    assert_eq(rows["2v2"].updated_at, now, "export: time of the bracket that was read")
    assert_eq(rows["3v3"].updated_at, old, "export: old time of the skipped bracket")

    now = now + 60
    liveRated = { [2] = { SECRET, SECRET, SECRET, SECRET, SECRET, SECRET, SECRET } }
    ns.PvPService:SnapshotRatedInfo(true, true)
    assert_eq(store.brackets["3v3"].rating, 1850, "an unreadable rating keeps the stored one")
    assert_eq(store.brackets["3v3"].updatedAt, old, "an unreadable rating keeps the old time")
    assert_eq(store.brackets.rbg.updatedAt, now, "the server reply dates an empty bracket")
end

print("Phase 5: A new season drops the old brackets, an unknown season drops nothing")
do
    local function Fresh()
        return NewStore({ honor = {}, seasonNumber = 41, brackets = { ["3v3"] = { rating = 1850, seasonPlayed = 120 } } })
    end
    liveRated = {}
    local store = Fresh()
    liveSeason = 0
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(store.brackets["3v3"].rating, 1850, "season 0 keeps the brackets")
    assert_eq(store.seasonNumber, 41, "season 0 keeps the season number")
    liveSeason = SECRET
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(store.brackets["3v3"].rating, 1850, "an unreadable season keeps the brackets")
    liveSeason = 41
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(store.brackets["3v3"].rating, 1850, "the same season keeps the brackets")

    liveSeason = 42
    ratedRequests = 0
    liveRated = { [2] = { 1850, 1900, 0, 120, 70, 0, 0 } }   -- the client still holds season 41
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(next(store.brackets), nil, "a new season drops the old brackets, cached numbers included")
    assert_eq(ratedRequests, 1, "the new season's numbers are requested")
    liveRated = { [2] = { 1400, 1400, 1400, 3, 2, 3, 2 } }
    ns.PvPService:SnapshotRatedInfo(true, true)
    assert_eq(store.brackets["3v3"].rating, 1400, "the server reply fills the new season")
    assert_eq(store.brackets["3v3"].updatedAt, now, "the new rating carries its own time")

    store = NewStore({ honor = {}, brackets = { ["3v3"] = { rating = 1850, seasonPlayed = 120 } } })
    liveRated = {}
    ns.PvPService:SnapshotRatedInfo(true)
    assert_eq(store.brackets["3v3"].rating, 1850, "saved data without a season number drops nothing")
end

print("Phase 6: Conquest is saved with its time; an unknown number is absent, never 0")
do
    UnitHonorLevel = function() return 50 end
    UnitHonor = function() return 100 end
    UnitHonorMax = function() return 8800 end
    local info = { quantity = 350, totalEarned = 1200, maxQuantity = 2200, useTotalEarnedForMaxQty = true }
    C_CurrencyInfo = { GetCurrencyInfo = function(id) if id == 1602 then return info end end }
    local store = NewStore({ honor = {}, brackets = {} })
    ns.PvPService:SnapshotHonor(true)
    local pvp = ExportPvP()
    assert_eq(pvp.conquest, 350, "amount exported")
    assert_eq(pvp.conquest_earned, 1200, "earned this season exported")
    assert_eq(pvp.conquest_cap, 2200, "cap exported")
    assert_eq(pvp.conquest_at, now, "time of the reading exported")

    local readAt = now
    now = now + 60
    info = { quantity = SECRET, totalEarned = SECRET, maxQuantity = SECRET }
    ns.PvPService:SnapshotHonor(true)
    pvp = ExportPvP()
    assert_eq(pvp.conquest, 350, "an unreadable amount keeps the saved reading")
    assert_eq(pvp.conquest_at, readAt, "an unreadable amount keeps the saved time")

    info = { quantity = 0, totalEarned = 0, maxQuantity = 0, useTotalEarnedForMaxQty = false }
    ns.PvPService:SnapshotHonor(true)
    pvp = ExportPvP()
    assert_eq(pvp.conquest, 0, "a real 0 amount is exported")
    assert_eq(pvp.conquest_cap, nil, "no cap from the game: absent")
    assert_eq(pvp.conquest_earned, nil, "no seasonal count from the game: absent")

    WarbandNexus.SupportsFeature = function(_, key) return key ~= "conquest" end
    NewStore({ honor = {}, brackets = {} })
    ns.PvPService:SnapshotHonor(true)
    assert_eq(ExportPvP().conquest, nil, "a client without Conquest exports none")
    WarbandNexus.SupportsFeature = nil
end

print("Phase 7: A Conquest change is saved when the currency service reports it")
do
    local E = ns.Constants.EVENTS
    local handlers, sent = {}, 0
    WarbandNexus.RegisterMessage = function(_, msg, fn) handlers[msg] = fn end
    WarbandNexus.UnregisterMessage = function(_, msg) handlers[msg] = nil end
    WarbandNexus.UnregisterEvent = function() end
    WarbandNexus.SendMessage = function(_, msg) if msg == E.PVP_UPDATED then sent = sent + 1 end end
    local quantity, reads = 100, 0
    C_CurrencyInfo = { GetCurrencyInfo = function()
        reads = reads + 1
        return { quantity = quantity, totalEarned = quantity, maxQuantity = 2200, useTotalEarnedForMaxQty = true }
    end }
    local store = NewStore({ honor = {}, brackets = {} })
    ns.PvPService:SetEventsRegistered(true)
    local notify = handlers[E.CURRENCY_UPDATED] or function() end
    notify(E.CURRENCY_UPDATED, 1792)
    stub.Advance(2)
    assert_eq(reads, 0, "another currency reads nothing")
    notify(E.CURRENCY_UPDATED, 1602)
    quantity = 175                                       -- the client value lands after the event
    notify(E.CURRENCY_UPDATED)
    stub.Advance(2)
    assert_eq(store.conquest and store.conquest.amount, 175, "the settled amount is saved")
    assert_eq(reads, 1, "a burst reads once")
    assert_eq(sent, 1, "a changed amount announces itself")
    now = now + 60
    notify(E.CURRENCY_UPDATED)
    stub.Advance(2)
    assert_eq(store.conquest and store.conquest.at, now, "a batch without a change renews the time")
    assert_eq(sent, 1, "a batch without a change stays silent")
    ns.PvPService:SetEventsRegistered(false)
    assert_eq(handlers[E.CURRENCY_UPDATED], nil, "module off: no longer listening")
end

print("Phase 8: Saved data of an older version loads and exports without the new fields")
do
    NewStore({ honor = { level = 12 }, ratedUpdated = RESET, brackets = { ["3v3"] = { rating = 1850 } } })
    local pvp, rows = ExportPvP()
    assert_eq(rows["3v3"].rating, 1850, "the old bracket is exported")
    assert_eq(rows["3v3"].updated_at, nil, "without a time of its own")
    assert_eq(pvp.conquest_at, nil, "without a Conquest reading")
    assert_eq(ns.PvPService:GetSummary(KEY).honor.level, 12, "the old row is still readable")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("PvE / PvP snapshot suite failed with " .. failed .. " failure(s).")
end
print("PvE / PvP snapshot suite: ALL TESTS PASSED.")
