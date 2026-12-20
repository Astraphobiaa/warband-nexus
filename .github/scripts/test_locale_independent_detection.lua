#!/usr/bin/env lua
--[[
    Regression test: coffer currencies, Prey hunts and Special Assignments are recognized on
    non-English clients.

    All three were found by English names only ("coffer"/"shard"/"restored", "Prey:",
    "Special Assignment"), so a German client showed the wrong currency in the PvE coffer
    columns, dropped Prey hunts from the quest list and filed Special Assignments under the
    wrong category. Detection now uses data first:
      - Coffer Key Shards / Restored Coffer Key: known currency IDs (3310 / 3028).
      - Prey: C_QuestLog.GetActivePreyQuest or a Prey quest tag (Enum.QuestTagType.Prey).
      - Special Assignment: capstone world quest tag (tagID 286 or Enum.QuestTagType.Capstone).
    English names stay as a fallback, so English clients behave as before.

    Loads the shipped Modules/Utilities.lua and Modules/DailyQuestManager.lua under wow_stub.lua.
    The quest titles below are German on purpose: none of them contains an English keyword.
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

local function LoadFile(rel, ns)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk, err = loadstring(src, "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

-- ======================================================================
print("Phase 1: coffer currencies are matched by ID, whatever the client language")
-- ======================================================================
do
    local ns = {}
    local WarbandNexus = {
        db = { global = { characters = {} }, profile = {}, char = {} },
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
    ns.CharacterService = {
        IsCharacterTracked = function() return true end,
        ResolveSubsidiaryCharacterKey = function() return "Player-01" end,
        ResolveCharactersTableKey = function() return "Player-01" end,
    }
    LoadFile("Modules/Constants.lua", ns)
    LoadFile("Modules/Utilities.lua", ns)
    local U = assert(ns.Utilities, "Utilities did not register on ns")

    assert_eq(U.COFFER_KEY_SHARD_CURRENCY_ID, 3310, "shard currency ID exposed")
    assert_eq(U.RESTORED_COFFER_KEY_CURRENCY_ID, 3028, "restored key currency ID exposed")

    assert_eq(U:IsCofferKeyShardCurrency(3310, "Kastenschlüsselsplitter"), true,
        "German shard name with the known ID is a shard currency")
    assert_eq(U:IsCofferKeyShardCurrency(4242, "Kastenschlüsselsplitter"), false,
        "German name with an unknown ID is not guessed")
    assert_eq(U:IsCofferKeyShardCurrency(4242, "Coffer Key Shards"), true,
        "English name still works as the fallback for a new ID")
    assert_eq(U:IsRestoredCofferKeyCurrency(3028, "Restaurierter Kastenschlüssel"), true,
        "German restored key name with the known ID is the restored key")
    assert_eq(U:IsRestoredCofferKeyCurrency(3089, "Kastenschlüssel"), false,
        "currency 3089 is not taken for the restored key")
    assert_eq(U:IsCofferKeyShardCurrency(3028, "Restaurierter Kastenschlüssel"), false,
        "the restored key is not a shard currency")

    local secretName = "secret-currency-name"
    stub.secrets[secretName] = true
    assert_eq(U:IsCofferKeyShardCurrency(3310, secretName), true, "known ID wins even when the name is secret")
    assert_eq(U:IsCofferKeyShardCurrency(4242, secretName), false, "secret name with an unknown ID is ignored")
    stub.secrets[secretName] = nil
end

-- ======================================================================
print("Phase 2: Prey hunts and Special Assignments are found by quest data, not English titles")
-- ======================================================================
local EVERSONG, SILVERMOON, OUTSIDE = 2395, 2393, 2339   -- 2339 = Dornogal (not a Midnight zone)
local MAP_NAMES = { [EVERSONG] = "Immersangwald", [SILVERMOON] = "Silbermond", [OUTSIDE] = "Dornogal" }

local PREY_ACTIVE, SA_BY_TAGID, SA_BY_TYPE, DAILY_IN_ZONE = 95001, 95002, 95003, 95004
local PREY_BY_TYPE, PREY_ENGLISH, DAILY_OUTSIDE, LOOKALIKE = 95005, 95006, 95007, 95008

local LOG = {
    { isHeader = true, title = "Immersangwald" },
    { questID = PREY_ACTIVE,   title = "Beute: Der Schattenfürst" },
    { questID = SA_BY_TAGID,   title = "Sonderauftrag: Schatten und Klaue" },
    { questID = SA_BY_TYPE,    title = "Sonderauftrag: Licht zurückdrängen" },
    { questID = DAILY_IN_ZONE, title = "Botengang im Immersangwald", isDaily = true },
    { questID = LOOKALIKE,     title = "Sonderauftrag ohne Etikett", isDaily = true },
    { isHeader = true, title = "Dornogal" },
    { questID = PREY_BY_TYPE,  title = "Beutejagd: Die Zweite" },
    { questID = PREY_ENGLISH,  title = "Prey: English Hunt" },
    { questID = DAILY_OUTSIDE, title = "Botengang in Dornogal", isDaily = true },
}

Enum.QuestFrequency = { Default = 0, Daily = 1, Weekly = 2 }
Enum.QuestTagType = { Capstone = 17, Prey = 19 }
local TAGS = {
    [SA_BY_TAGID]  = { tagID = 286, tagName = "Capstone World Quest" },
    [SA_BY_TYPE]   = { tagID = 1, tagName = "x", worldQuestType = Enum.QuestTagType.Capstone },
    [PREY_BY_TYPE] = { tagID = 1, tagName = "x", worldQuestType = Enum.QuestTagType.Prey },
}

C_Map = C_Map or {}
C_Map.GetMapInfo = function(mapID)
    return { mapID = mapID, name = MAP_NAMES[mapID] or ("Map " .. mapID), parentMapID = 2537 }
end
C_QuestLog = {
    GetNumQuestLogEntries = function() return #LOG end,
    GetInfo = function(i) return LOG[i] end,
    GetTitleForQuestID = function(id)
        for i = 1, #LOG do if LOG[i].questID == id then return LOG[i].title end end
    end,
    GetLogIndexForQuestID = function(id)
        for i = 1, #LOG do if LOG[i].questID == id then return i end end
    end,
    IsQuestFlaggedCompleted = function() return false end,
    IsWorldQuest = function() return false end,
    GetQuestObjectives = function() return {} end,
    GetQuestTagInfo = function(id) return TAGS[id] end,
    GetActivePreyQuest = function() return PREY_ACTIVE end,
}
C_TaskQuest = { GetQuestZoneID = function() return nil end }

local nsQ = {}
local WarbandNexusQ = {
    db = { global = { resets = {}, characters = {} }, profile = {}, char = {} },
    SendMessage = function() end,
    RegisterMessage = function() end,
    RegisterEvent = function() end,
    Print = function() end,
}
nsQ.WarbandNexus = WarbandNexusQ
nsQ.DebugPrint = function() end
nsQ.DebugVerbosePrint = function() end
nsQ.IsDebugModeEnabled = function() return false end
nsQ.Utilities = {
    GetCharacterKey = function() return "Player-01" end,
    GetCharacterStorageKey = function() return "Player-01" end,
    GetCanonicalCharacterKey = function(_, k) return k end,
}

LoadFile("Locales/enUS.lua", nsQ)
nsQ.L = nsQ.LOCALES and nsQ.LOCALES.enUS
LoadFile("Modules/Constants.lua", nsQ)
LoadFile("Modules/DailyQuestManager.lua", nsQ)

--- Category key the scan filed a quest under, or nil when it was not listed.
local function CategoryOf(quests, id)
    for category, list in pairs(quests) do
        for i = 1, #list do
            if list[i].questID == id then return category end
        end
    end
    return nil
end

do
    local quests = WarbandNexusQ:ScanMidnightQuests()
    assert_eq(CategoryOf(quests, PREY_ACTIVE), "weeklyQuests", "active Prey quest (German title) is a weekly")
    assert_eq(CategoryOf(quests, PREY_BY_TYPE), "weeklyQuests",
        "Prey-tagged quest outside Midnight zones is still listed as a weekly")
    assert_eq(CategoryOf(quests, PREY_ENGLISH), "weeklyQuests", "English 'Prey:' title still works without a tag")
    assert_eq(CategoryOf(quests, SA_BY_TAGID), "assignments", "Special Assignment found by tagID 286")
    assert_eq(CategoryOf(quests, SA_BY_TYPE), "assignments", "Special Assignment found by Capstone tag type")
    assert_eq(CategoryOf(quests, DAILY_IN_ZONE), "dailyQuests", "plain Midnight daily keeps its category")
    assert_eq(CategoryOf(quests, LOOKALIKE), "dailyQuests", "a German title alone does not make an assignment")
    assert_eq(CategoryOf(quests, DAILY_OUTSIDE), nil, "untagged quest outside Midnight zones is not listed")
end

-- No active Prey quest and no tags: nothing German is promoted.
do
    C_QuestLog.GetActivePreyQuest = function() return nil end
    TAGS[SA_BY_TAGID], TAGS[SA_BY_TYPE], TAGS[PREY_BY_TYPE] = nil, nil, nil
    local quests = WarbandNexusQ:ScanMidnightQuests()
    assert_eq(CategoryOf(quests, PREY_BY_TYPE), nil, "without a Prey tag the outside quest is not listed")
    assert_eq(CategoryOf(quests, SA_BY_TAGID) ~= "assignments", true, "without a tag the German SA is not an assignment")
    assert_eq(CategoryOf(quests, PREY_ENGLISH), "weeklyQuests", "English Prey fallback is unaffected")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("Locale-independent detection suite failed with " .. failed .. " failure(s).")
end
print("Locale-independent detection suite: ALL TESTS PASSED.")
