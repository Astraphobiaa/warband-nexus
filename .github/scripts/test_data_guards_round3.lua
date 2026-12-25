#!/usr/bin/env lua
--[[
    Regression test: smaller data-safety fixes from the 2026-10-22 audit round.

    1. Cache backups stored a REFERENCE to the live cache (SavedVariables wrote it twice; restore put
       back the same, already-reset table). Now only version / lastScan are kept, and restore reverts
       an invalidation. MigrateSlimCacheBackupsV2 strips old `data` copies.
    2. EnforceCharacterLimit removed rows without a roster message or cache invalidation.
    3. CheckWeeklyReset reset EVERY vault plan when any one was stale (wiping this week's progress and
       manual slot overrides on the others).
    4. The mail snapshot was rescanned with forceInbox after MAIL_CLOSED, when the inbox API is not a
       reliable source; a pending forced scan now runs at the close event instead.
    5. UpdateProfessionData kept a dropped profession forever (slot merge on every read); it is now
       dropped after two reads 60s apart (outside the login burst) both miss it.
    6. The money-log and PvP-statistics reset buttons now confirm first (static check: UI buttons).

    Loads the shipped modules under wow_stub.lua.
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

local KEY = "Player-1-00000001"
local WEEK = 7 * 86400
local RESET = 1791950400
local now = RESET + 2 * 86400
GetServerTime = function() return now end
time = function() return now end
C_DateAndTime = { GetSecondsUntilWeeklyReset = function() return (RESET + WEEK) - now end,
    GetSecondsUntilDailyReset = function() return 3600 end }
GetNormalizedRealmName = function() return "TestRealm" end
UnitName = function() return "Tester" end

local ns = {}
local handlers = {}
local messages = {}
local WarbandNexus = {
    db = { global = { characters = {}, plans = {}, customPlans = {} }, profile = { characterOrder = {} }, char = {} },
    SendMessage = function(_, msg, payload) messages[#messages + 1] = { msg = msg, payload = payload } end,
    RegisterMessage = function() end,
    RegisterEvent = function(_, ev, fn) handlers[ev] = fn end,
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
    ResolveSubsidiaryCharacterKey = function() return KEY end,
    ResolveCharactersTableKey = function() return KEY end,
    BuildFavoriteKeySet = function() return {} end,
    IsFavoriteFromKeySet = function() return false end,
}

local function ReadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    return (src:gsub("^\239\187\191", ""))
end
local function LoadFile(rel)
    local chunk, err = loadstring(ReadFile(rel), "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

LoadFile("Locales/enUS.lua")
ns.L = ns.LOCALES and ns.LOCALES.enUS
LoadFile("Modules/Constants.lua")
LoadFile("Modules/ResetService.lua")
LoadFile("Modules/Utilities.lua")
ns.Utilities.GetCharacterStorageKey = function() return KEY end
LoadFile("Modules/MigrationService.lua")
LoadFile("Modules/DatabaseOptimizer.lua")
LoadFile("Modules/DataService_RosterHelpers.lua")
LoadFile("Modules/DataService.lua")
LoadFile("Modules/PlansManager.lua")
LoadFile("Modules/PlansManager_Vault.lua")
LoadFile("Modules/MailSnapshotService.lua")
LoadFile("Modules/ProfessionService.lua")
LoadFile("Modules/ProfessionService_Readings.lua") -- PS.PurgeDroppedProfession
LoadFile("Modules/ProfessionService_Cooldowns.lua")
ns.Utilities.IsModuleEnabled = function() return true end
local G = WarbandNexus.db.global

print("Phase 1: Cache backups keep only what invalidation changes, and restore reverts it")
do
    G.reputationData = { version = 7, lastScan = 1234, characters = { [KEY] = { [1] = {} } } }
    WarbandNexus:InvalidateCache("reputation", "test")
    assert_eq(G.reputationData.version, nil, "invalidation reset the version")
    assert_eq(G.cacheBackups.reputation.data, nil, "backup holds no copy of the live table")
    assert_eq(G.cacheBackups.reputation.version, 7, "backup keeps the previous version")
    assert_eq(WarbandNexus:RestoreCacheBackup("reputation"), true, "restore succeeds")
    assert_eq(G.reputationData.version, 7, "restore reverts the invalidation")
    assert_eq(G.reputationData.lastScan, 1234, "restore reverts lastScan")
    G.cacheBackups.pve = { savedAt = 1, data = { version = 3, lastScan = 55, big = { 1, 2, 3 } } }
    assert_eq(type(ns.MigrationService.MigrateSlimCacheBackupsV2), "function", "backup slimming migration exists")
    if ns.MigrationService.MigrateSlimCacheBackupsV2 then ns.MigrationService:MigrateSlimCacheBackupsV2(WarbandNexus.db) end
    assert_eq(G.cacheBackups.pve.data, nil, "migration strips the old data copy")
    assert_eq(G.cacheBackups.pve.lastScan, 55, "migration keeps the restorable lastScan")
    assert_eq(G.cacheBackups.pve.version, 3, "migration keeps the restorable version")
end

print("Phase 2: The character-limit prune tells listeners")
do
    G.characters = {}
    for i = 1, 4 do
        G.characters["Player-1-" .. i] = { name = "Alt" .. i, isTracked = false, lastSeen = 100 + i }
    end
    messages = {}
    local removed = WarbandNexus:EnforceCharacterLimit(2)
    assert_eq(removed, 2, "two oldest untracked rows removed")
    local told = false
    for i = 1, #messages do
        if messages[i].msg == "WN_CHARACTER_UPDATED" and messages[i].payload and messages[i].payload.dataType == "rosterPrune" then told = true end
    end
    assert_eq(told, true, "WN_CHARACTER_UPDATED rosterPrune sent")
end

print("Phase 3: The weekly check resets only the stale vault plan")
do
    local function vaultPlan(id, lastReset)
        return { id = id, type = "weekly_vault", lastReset = lastReset, completed = true,
            slots = { dungeon = { { completed = true, manualOverride = true } }, raid = {}, world = {} },
            progress = { dungeonCount = 4, raidBossCount = 0, worldActivityCount = 0 } }
    end
    local stale, fresh = vaultPlan(1, RESET - 3 * 86400), vaultPlan(2, RESET + 3600)
    G.plans = { stale, fresh }
    WarbandNexus._weeklyVaultPlansList = nil
    WarbandNexus:CheckWeeklyReset()
    assert_eq(stale.progress.dungeonCount, 0, "stale plan reset")
    assert_eq(fresh.progress.dungeonCount, 4, "this week's plan keeps its progress")
    assert_eq(fresh.slots.dungeon[1].manualOverride, true, "this week's manual override kept")
end

print("Phase 4: The mail snapshot is not rescanned from the inbox after the mailbox closed")
do
    G.characters[KEY] = { name = "Tester", isTracked = true, hasMail = true,
        mailSnapshot = { count = 3, messages = { { sender = "A" }, { sender = "B" }, { sender = "C" } } } }
    WarbandNexus:InitializeMailSnapshotService()
    local inboxItems = 0
    GetInboxNumItems = function() return inboxItems, inboxItems end
    HasNewMail = function() return true end
    handlers.MAIL_CLOSED()                         -- closed with nothing pending
    stub.Advance(1)
    local snap = G.characters[KEY].mailSnapshot
    assert_eq(snap and snap.count, 3, "snapshot kept after MAIL_CLOSED (no inbox re-read)")

    -- Opened, an inbox update queued a forced scan, then closed before it ran with an empty read.
    handlers.MAIL_SHOW()
    handlers.MAIL_INBOX_UPDATE()
    handlers.MAIL_CLOSED()
    stub.Advance(1)
    snap = G.characters[KEY].mailSnapshot
    assert_eq(snap and snap.count, 3, "empty read at the close does not wipe the snapshot")
end

print("Phase 5: A profession is dropped only after two reads 60s apart report it missing")
do
    local function seedRow()
        G.characters[KEY] = { name = "Tester", isTracked = true,
            professions = { [1] = { name = "Tailoring", skillLine = 197 }, [2] = { name = "Mining", skillLine = 186 } },
            professionExpansions = { Tailoring = { {} }, Mining = { {} } },
            discoveredSkillLines = { Tailoring = { { id = 2918 } }, Mining = { { id = 2916 } } },
            knowledgeData = { Mining = {} }, concentration = {} }
        return G.characters[KEY]
    end
    WarbandNexus._wnSessionStartedAt = now - 600       -- well into the session
    local onlyTailoring = function() return { [1] = { name = "Tailoring", skillLine = 197 } } end
    local both = function() return { [1] = { name = "Tailoring", skillLine = 197 }, [2] = { name = "Mining", skillLine = 186 } } end

    local row = seedRow()
    WarbandNexus.CollectProfessionData = onlyTailoring
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[2] and row.professions[2].name, "Mining", "one partial read keeps the profession")

    now = now + 30
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[2] and row.professions[2].name, "Mining", "a second read under 60s later still keeps it")

    now = now + 40                                      -- 70s after the first missing read
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[2], nil, "confirmed missing: dropped profession removed")
    assert_eq(row.professionExpansions.Mining, nil, "its stores purged, so Heal cannot rebuild it")
    assert_eq(row.professions[1] and row.professions[1].name, "Tailoring", "kept profession stays")

    row = seedRow()
    WarbandNexus.CollectProfessionData = onlyTailoring
    WarbandNexus:UpdateProfessionData()                 -- candidate
    WarbandNexus.CollectProfessionData = both
    WarbandNexus:UpdateProfessionData()                 -- reappears
    now = now + 120
    WarbandNexus.CollectProfessionData = onlyTailoring
    WarbandNexus:UpdateProfessionData()                 -- new candidate, not a confirmation
    assert_eq(row.professions[2] and row.professions[2].name, "Mining", "a profession that reappeared is not dropped")

    -- WoW Forever lists the one primary that is left in slot 1, whichever slot it had.
    local onlyMining = function() return { [1] = { name = "Mining", skillLine = 186 } } end
    row = seedRow()
    WarbandNexus.CollectProfessionData = onlyMining
    WarbandNexus:UpdateProfessionData()
    local names = {}
    for i = 1, 2 do names[row.professions[i] and row.professions[i].name or "none"] = true end
    assert_eq(names.Mining and names.Tailoring, true, "moved survivor: both professions stay after one read")
    now = now + 70
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[1].name, "Mining", "moved survivor: it stays")
    assert_eq(row.professions[2], nil, "moved survivor: the dropped one goes after the second read")
    assert_eq(row.professionDropPending, nil, "moved survivor: nothing is left pending")
    assert_eq(row.professionExpansions.Tailoring, nil, "moved survivor: its stores are purged")

    row = seedRow()
    row.professions = { [1] = { name = "Mining", skillLine = 186 }, [2] = { name = "Mining", skillLine = 186 } }
    row.professionExpansions.Tailoring, row.discoveredSkillLines.Tailoring = nil, nil
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[2], nil, "a profession stored in both slots is cleaned up")

    row = seedRow()
    WarbandNexus:UpdateProfessionData()
    WarbandNexus.CollectProfessionData = function()
        return { [1] = { name = "Enchanting", skillLine = 333 }, [2] = { name = "Mining", skillLine = 186 } }
    end
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professionDropPending, nil, "a profession replaced by another one is not pending")

    row = seedRow()
    local secretName = setmetatable({}, {})
    issecretvalue = function(v) return v == secretName end
    WarbandNexus.CollectProfessionData = function() return { [1] = { name = secretName }, [2] = { name = "Mining", skillLine = 186 } } end
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professionDropPending, nil, "an unreadable name proves no drop")
    issecretvalue = nil
    WarbandNexus.CollectProfessionData = onlyTailoring

    row = seedRow()
    WarbandNexus._wnSessionStartedAt = now - 5          -- login burst: partial reads do not count
    WarbandNexus:UpdateProfessionData()
    now = now + 90
    WarbandNexus._wnSessionStartedAt = now - 10
    WarbandNexus:UpdateProfessionData()
    assert_eq(row.professions[2] and row.professions[2].name, "Mining", "reads in the first 30s of a session never drop")
end

print("Phase 5b: A partial read after a swap, and slots rebuilt from the expansion list")
do
    local LINES = { Alchemy = { 171, 2906 }, Tailoring = { 197, 2918 }, Enchanting = { 333, 2909 } }
    local function Live(...)
        local list = {}
        for i = 1, 2 do
            local name = select(i, ...)
            if name then list[i] = { name = name, skillLine = LINES[name][1], skill = 1, rank = 1, maxRank = 100 } end
        end
        WarbandNexus.CollectProfessionData = function()
            local copy = {}
            for k, v in pairs(list) do copy[k] = v end
            return copy
        end
        WarbandNexus:OnProfessionChanged()
    end
    local function Seed(names, healed)
        local row = { name = "Tester", isTracked = true, professions = {}, professionExpansions = {}, discoveredSkillLines = {},
            concentration = {}, knowledgeData = {}, recipes = {}, professionEquipment = {} }
        for i, name in ipairs(names) do
            local base, child = LINES[name][1], LINES[name][2]
            if not healed then row.professions[i] = { name = name, skillLine = base } end
            row.professionExpansions[name] = { { skillLineID = child, skillLevel = 5, maxSkillLevel = 100 } }
            row.discoveredSkillLines[name] = { { id = child } }
            row.recipes[child] = { professionName = name }
            row.concentration[child] = { professionName = name, currencyID = child, current = 1, max = 1000 }
            row.professionEquipment[name] = { tool = {} }
        end
        if healed then WarbandNexus:HealCharacterProfessions(row) end
        G.characters[KEY] = row
        return row
    end
    local function Kept(row, name)
        local child = LINES[name][2]
        return row.recipes[child] ~= nil and row.concentration[child] ~= nil and row.professionEquipment[name] ~= nil
    end
    local function Slots(row)
        local a, b = row.professions[1], row.professions[2]
        return (a and a.name or "-") .. "," .. (b and b.name or "-")
    end
    C_TradeSkillUI = nil

    for _, forever in ipairs({ false, true }) do
        local mode = forever and " (Forever)" or " (Retail)"
        WarbandNexus.SupportsFeature = function(_, f) return forever and f == "firstAidProfession" end
        -- Forever packs the list, so either stored profession can be the one that was replaced.
        for _, still in ipairs({ "Tailoring", "Alchemy" }) do
            local gone = still == "Tailoring" and "Alchemy" or "Tailoring"
            for reads = 1, 3 do
                WarbandNexus._wnSessionStartedAt = now - 4
                local row = Seed({ "Alchemy", "Tailoring" })
                for _ = 1, reads do Live("Enchanting") now = now + 5 end
                assert_eq(Kept(row, still), true, ("%s replaced, %d partial read(s): %s keeps its data%s"):format(gone, reads, still, mode))
                Live("Enchanting", still)
                assert_eq(Slots(row), "Enchanting," .. still, "the full read lists both")
                assert_eq(Kept(row, still), true, "and " .. still .. " still has its data")
                assert_eq(row.recipes[LINES[gone][2]], nil, "the replaced profession is purged then")
            end
        end

        WarbandNexus._wnSessionStartedAt = now - 1000
        local row = Seed({ "Tailoring" }, true)
        assert_eq(row.professions[1].skillLine, 197, "a rebuilt slot holds the base line")
        row.professions[1].skillLine = 2918 -- as older versions stored it
        for _ = 1, 3 do Live("Tailoring") now = now + 120 end
        assert_eq(Slots(row), "Tailoring,-", "rebuilt single profession: listed once" .. mode)
        assert_eq(row.professionDropPending, nil, "nothing is pending")
        assert_eq(Kept(row, "Tailoring"), true, "and its data stays")

        WarbandNexus._wnSessionStartedAt = now - 4
        row = Seed({ "Alchemy", "Tailoring" }, true)
        for i = 1, 2 do row.professions[i].skillLine = LINES[row.professions[i].name][2] end
        Live("Alchemy")
        local both = Slots(row)
        assert_eq(both == "Alchemy,Tailoring" or both == "Tailoring,Alchemy", true, "rebuilt pair, one missing: both stay" .. mode)
        assert_eq(Kept(row, "Tailoring") and Kept(row, "Alchemy"), true, "with their data")

        -- One profession left for good: confirmed by two reads, then its rows go.
        WarbandNexus._wnSessionStartedAt = now - 1000
        row = Seed({ "Alchemy", "Tailoring" })
        Live("Alchemy") now = now + 70 Live("Alchemy")
        assert_eq(Slots(row), "Alchemy,-", "a real drop is still confirmed" .. mode)
        assert_eq(row.recipes[2918], nil, "and purged")

        -- The client language changed on a character with one profession.
        LINES.Alchemie = LINES.Alchemy
        row = Seed({ "Alchemy" })
        for _ = 1, 3 do Live("Alchemie") now = now + 120 end
        assert_eq(Slots(row), "Alchemie,-", "one profession under a new name: listed once" .. mode)
        assert_eq(Kept(row, "Alchemie") and row.recipes[2906].professionName, "Alchemie", "its data moved to the new name")
        assert_eq(row.professionExpansions.Alchemy or row.professionEquipment.Alchemy, nil, "nothing is left under the old one")

        -- The only profession is unlearned: the reads list secondaries only.
        row = Seed({ "Alchemy" })
        local function LiveCookingOnly()
            WarbandNexus.CollectProfessionData = function() return { cooking = { name = "Cooking", skillLine = 185 } } end
            WarbandNexus:OnProfessionChanged()
        end
        LiveCookingOnly() now = now + 120 LiveCookingOnly()
        assert_eq(Kept(row, "Alchemy") and Slots(row), "Alchemy,-", "no primary listed for two minutes: nothing is lost" .. mode)
        now = now + 500 LiveCookingOnly()
        assert_eq(Slots(row), "-,-", "still none after ten minutes: it is gone")
        assert_eq(row.recipes[2906] or row.professionEquipment.Alchemy, nil, "with its data")
    end

    -- First Aid is a secondary: a read without it must not turn it into a primary.
    local row = Seed({ "Alchemy" })
    row.professions.firstAid = { name = "First Aid", skillLine = 129 }
    row.professionExpansions["First Aid"] = { {} }
    Live("Alchemy")
    assert_eq(Slots(row), "Alchemy,-", "a read without First Aid leaves the free primary slot free")
    assert_eq(row.professions.firstAid and row.professions.firstAid.name, "First Aid", "and keeps First Aid")
    WarbandNexus.SupportsFeature = nil
end

print("Phase 6: Irreversible reset buttons confirm first")
do
    local money = ReadFile("Modules/UI/CharacterBankMoneyLogPopup.lua")
    local pvp = ReadFile("Modules/UI/PvPUI_Draw.lua")
    assert_eq(money:find("UI_ShowConfirmDialog", 1, true) ~= nil, true, "money-log reset goes through the confirm dialog")
    assert_eq(pvp:find("UI_ShowConfirmDialog", 1, true) ~= nil, true, "PvP statistics reset goes through the confirm dialog")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("Data guards round 3 suite failed with " .. failed .. " failure(s).")
end
print("Data guards round 3 suite: ALL TESTS PASSED.")
