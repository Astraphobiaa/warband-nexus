#!/usr/bin/env lua
--[[
    Regression test: an unread weekly quest is unknown, not "not done".

    World boss and delve flags came from a helper that answered false for a secret, failed or missing
    quest read, so the companion showed "not done" for things nobody had read. Unread is nil now, and
    readAt (exported as world_bosses_at / delves_at) moves only when that kind was read in full.

    Loads the shipped PvECacheService*.lua and ExportService.lua under wow_stub.lua.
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
local now = RESET + 2 * 86400
time = function() return now end
GetServerTime = time
issecretvalue = function(v) return v == SECRET end

local flag, stash, loggingOut, askedAtLogout
C_DateAndTime = { GetSecondsUntilWeeklyReset = function()
    if loggingOut then askedAtLogout = true end
    return WEEK - (now - RESET) % WEEK
end }
C_QuestLog = { IsQuestFlaggedCompleted = function(id)
    if loggingOut then askedAtLogout = true end
    return flag(id)
end }
C_UIWidgetManager = { GetSpellDisplayVisualizationInfo = function()
    return stash and { spellInfo = { tooltip = stash .. " / 4" } } or nil
end }
C_TooltipInfo = nil

local ns, WarbandNexus
local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
end

local function StartSession(cache)
    ns = {
        DebugPrint = function() end, DebugVerbosePrint = function() end, IsDebugModeEnabled = function() return false end,
        Profiler = { enabled = false, CAT = {}, Start = function() end, Stop = function() end, SliceLabel = function() return "" end },
        Utilities = {
            IsModuleEnabled = function() return true end,
            GetCharacterKey = function() return KEY end, GetCharacterStorageKey = function() return KEY end,
            GetCanonicalCharacterKey = function(_, k) return k end,
        },
        CharacterService = { IsCharacterTracked = function() return true end },
    }
    WarbandNexus = {
        db = { profile = {}, char = {}, global = { characters = { [KEY] = {} }, pveCache = cache or {
            delves = { characters = {}, companion = {} }, lockouts = { worldBosses = {}, raids = {}, dungeons = {} },
            mythicPlus = {}, greatVault = { activities = {}, rewards = {} } } } },
        SendMessage = function() end, RegisterMessage = function() end, RegisterEvent = function() end,
        RegisterBucketEvent = function() end, Print = function() end,
    }
    ns.WarbandNexus = WarbandNexus
    LoadFile("Modules/Constants.lua")
    LoadFile("Modules/ResetService.lua")
    LoadFile("Modules/PvECacheService.lua")
    LoadFile("Modules/ExportService.lua")
    LoadFile("Modules/ExportService_Readings.lua")
end

local function Read()
    WarbandNexus:UpdateDelvesData(KEY)
    WarbandNexus:UpdateWorldBossKills(KEY)
end
local function Exported() return (ns.ExportService.BuildWeekly(WarbandNexus.db.global, KEY)) end
local function Always(v) return function() return v end end

local FLAGS = { "bountiful_done", "cracked_keystone_done", "nightmare_done", "purging_done", "nemesis_done" }
local function CountKnown(delves)
    local n = 0
    for i = 1, #FLAGS do if delves[FLAGS[i]] ~= nil then n = n + 1 end end
    return n
end

print("Phase 1: unread answers are absent and undated")
for name, unread in pairs({ secret = Always(SECRET), missing = Always(nil), failed = function() error("not ready") end }) do
    StartSession()
    flag, stash = unread, nil
    Read()
    local w = Exported()
    assert_eq(CountKnown(w.delves), 0, name .. ": no delve flag is sent")
    assert_eq(w.delves.gilded_stashes, nil, name .. ": no stash count is sent")
    assert_eq(w.delves_at, nil, name .. ": delves have no time")
    assert_eq(w.world_bosses_at, nil, name .. ": world bosses have no time")
end

print("Phase 2: a full reading is dated, a partial one keeps the time")
do
    StartSession()
    flag, stash = Always(false), 1
    Read()
    local at = now
    local w = Exported()
    assert_eq(CountKnown(w.delves), 5, "five flags sent")
    assert_eq(w.delves.bountiful_done, 0, "not done is an answer")
    assert_eq(w.delves.gilded_stashes, 1, "stash count sent")
    assert_eq(w.delves_at == at and w.world_bosses_at == at, true, "both kinds are dated")

    now = now + 100
    stash = nil
    Read()
    w = Exported()
    assert_eq(w.delves_at, at, "an unread stash keeps the delves' time")
    assert_eq(w.delves.gilded_stashes, 1, "and this week's count")
    assert_eq(w.world_bosses_at, now, "the world boss was read")

    at, now = now, now + 100
    flag, stash = Always(SECRET), 2
    Read()
    w = Exported()
    assert_eq(w.world_bosses_at, at, "a secret quest keeps the world bosses' time")
    assert_eq(CountKnown(w.delves), 5, "this week's flags stay")

    now = RESET + WEEK + 60
    stash = nil
    Read()
    w = Exported()
    assert_eq(CountKnown(w.delves), 0, "last week's flags say nothing about the new week")
    assert_eq(w.delves.gilded_stashes, nil, "nor does last week's stash count")
    assert_eq((w.delves_at or now) < RESET + WEEK and (w.world_bosses_at or now) < RESET + WEEK, true, "the times stay in the old week")
end

print("Phase 3: in-game answers stay true or false")
do
    flag = Always(SECRET)
    assert_eq(WarbandNexus:IsPvEWeeklyQuestDone(93913), false, "IsPvEWeeklyQuestDone")
    assert_eq(WarbandNexus:IsTormentedSoulLootedToday(), false, "IsTormentedSoulLootedToday")
end

local function Logout()
    loggingOut, askedAtLogout = true, false
    WarbandNexus:FlushPvECacheOnLogout()
    loggingOut = false
    return Exported()
end

print("Phase 4: logout confirms only what the week cannot change any more")
do
    now = RESET + 86400
    StartSession()
    flag, stash = Always(true), 4
    Read()
    now = now + 3600
    local w = Logout()
    assert_eq(w.delves_at == now and w.world_bosses_at == now, true, "everything done: the logout's time")
    assert_eq(askedAtLogout, false, "logout asks the game nothing")

    StartSession()
    flag, stash = Always(false), 4
    Read()
    local at = now
    now = now + 3600
    w = Logout()
    assert_eq(w.delves_at == at and w.world_bosses_at == at, true, "not done can have changed: the reading's time")

    StartSession()
    flag, stash = Always(true), 4
    Read()
    at, now = now, RESET + WEEK + 60
    w = Logout()
    assert_eq(w.delves_at == at and w.world_bosses_at == at, true, "a reading from before the reset is not confirmed")

    now = RESET + 86400
    StartSession()
    Read()
    at = now
    local cache = WarbandNexus.db.global.pveCache
    now = now + 3600
    StartSession(cache)
    w = Logout()
    assert_eq(w.delves_at, at, "nothing read in this session: nothing confirmed")
end

print("Phase 5: data saved by an older version")
do
    StartSession()
    local cache = WarbandNexus.db.global.pveCache
    cache.delves.characters[KEY] = { bountifulComplete = true, gildedStashes = -1, gildedStashesMax = 4, lastUpdate = now }
    cache.lockouts.worldBosses[KEY] = { lastUpdate = now, [93913] = true }
    local w = Exported()
    assert_eq(w.delves_at == nil and w.world_bosses_at == nil, true, "no times are made up")
    assert_eq(#w.world_bosses == 1 and w.delves.bountiful_done == 1, true, "the values are still sent")
    assert_eq(w.delves.gilded_stashes, nil, "the unread marker -1 is not sent")
end

print("Phase 6: a weekly finished during the session is stored without a new login")
do
    local W = {
        { 94446, "nightmare_done", "Nightmare Hunt" }, { 95520, "purging_done", "Purging the Vaults" }, { 92887, "nemesis_done", "nemesis" },
        { 92600, "cracked_keystone_done", "cracked keystone" }, { 86371, "bountiful_done", "bountiful bounty" },
    }
    local BOSS = 93913
    -- Logged in with nothing done; `done` holds what the game flags from then on.
    local function Session()
        now = RESET + 86400
        StartSession()
        local events, sent = {}, 0
        WarbandNexus.RegisterEvent = function(_, event, fn) if type(fn) == "function" then events[event] = fn end end
        WarbandNexus.SendMessage = function(_, message) if message == ns.Constants.EVENTS.PVE_UPDATED then sent = sent + 1 end end
        ns.Utilities.IsPvEVaultConsumerEnabled = function() return true end
        LoadFile("Modules/PvECacheService_QuestEvents.lua")
        LoadFile("Modules/EventManager.lua")
        WarbandNexus:InitializeEventManager()
        local s = { done = {}, reads = 0, sent = function() return sent end }
        flag = function(id) s.reads = s.reads + 1; return s.done[id] == true end
        stash = 1
        Read()
        s.reads = 0
        function s.fire(event, ...) events[event](event, ...); stub.Advance(5) end
        return s
    end

    for i = 1, #W do
        local id, field, name = W[i][1], W[i][2], W[i][3]
        for _, event in ipairs({ "QUEST_TURNED_IN", "QUEST_LOG_UPDATE" }) do
            local s = Session()
            now = now + 3600
            s.done[id] = true
            s.fire(event, id)
            local w = Logout()
            assert_eq(w.delves[field] == 1 and w.delves_at == now, true, name .. " after " .. event .. ": done, with the time of that reading")
            assert_eq(s.sent(), 1, name .. " after " .. event .. ": the PvE tab is told once")
        end
    end

    local s = Session()
    s.done[BOSS] = true
    s.fire("QUEST_LOG_UPDATE")
    assert_eq(#Exported().world_bosses, 1, "world boss: done")
    s.reads = 0
    s.fire("QUEST_LOG_UPDATE")
    assert_eq(s.reads, 5, "a finished one is not asked for again")

    s = Session()
    local at = now
    now = now + 3600
    for _ = 1, 20 do WarbandNexus:OnPvEQuestProgressChanged() end
    stub.Advance(5)
    assert_eq(s.reads, 6, "a burst of quest log updates is one look at six flags")
    assert_eq(Exported().delves_at == at and s.sent() == 0, true, "nothing new: nothing written, nobody told")

    s = Session()
    flag = Always(SECRET)
    s.fire("QUEST_LOG_UPDATE")
    assert_eq(CountKnown(Exported().delves), 5, "secret answers change nothing")

    s = Session()
    ns.Utilities.IsPvEVaultConsumerEnabled = function() return false end
    s.fire("QUEST_LOG_UPDATE")
    assert_eq(s.reads, 0, "PvE off: no quest is read")
    ns.Utilities.IsPvEVaultConsumerEnabled = function() return true end
    ns.CharacterService.IsCharacterTracked = function() return false end
    s.fire("QUEST_LOG_UPDATE")
    assert_eq(s.reads, 0, "an untracked character: no quest is read")
end

print("Phase 7: the export says that this version sends reading times")
do
    StartSession()
    local w = Exported()
    assert_eq(w.reading_times == 1 and w.delves_at == nil and w.world_bosses_at == nil, true, "also when nothing was read")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("PvE weekly readings suite failed with " .. failed .. " failure(s).")
end
print("PvE weekly readings suite: ALL TESTS PASSED.")
