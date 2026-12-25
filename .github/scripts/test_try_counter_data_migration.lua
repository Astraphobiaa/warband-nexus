#!/usr/bin/env lua5.1
--[[
    MigrateTryCounterDataV2: saved counts follow the corrected item ids and types of the source DB.
    Runs the real migration against the real DB; no valid count may be lost.
    Run from the repo root:  luajit .github/scripts/test_try_counter_data_migration.lua
]]
local H = dofile(".github/scripts/wow_addon_harness.lua")
local ns = H.ns
local ROOT = os.getenv("WN_ROOT") or "."
ns.MigrationService = {}
local chunk = assert(loadfile(ROOT .. "/Modules/MigrationService_TryCounter.lua"))
chunk("WarbandNexus", ns)
local Record = function(db) return ns.MigrationService:MigrateTryCounterDataV2(db) end
local Resolve = ns.MigrationService.ResolveWrongTryCounterSeeds
    and function(db) return ns.MigrationService:ResolveWrongTryCounterSeeds(db) end or function() end
-- A client that has loaded its journals and quest flags; Cold() is the state migrations run in.
local ready = { mount = C_MountJournal, pet = C_PetJournal, quest = C_QuestLog }
H.stub.world.collectedMounts[1] = true
ready.mount.GetMountIDs = function() return { 1, 781 } end
ready.pet.GetNumPets = function() return 5, 5 end
ready.quest.GetAllCompletedQuestIDs = function() return { 1 } end
local function Ready() C_MountJournal, C_PetJournal, C_QuestLog = ready.mount, ready.pet, ready.quest end
local function Cold()
    C_MountJournal = { GetMountInfoByID = function() return nil end, GetMountIDs = function() return { 1, 781 } end }
    C_PetJournal = { GetNumCollectedInfo = function() return 0, 3 end, GetNumPets = function() return 0, 0 end }
    C_QuestLog = { IsQuestFlaggedCompleted = function() return false end, GetAllCompletedQuestIDs = function() return {} end }
end
---Migration before login, then the look after login.
local Migrate = function(db) Record(db) Resolve(db) end

local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1 end
    print((cond and "  ok   " or "  FAIL ") .. msg)
end

-- A toy that was shipped as "item", taken from the rows so the test cannot drift from them.
local TOY = 143544

local function Saved()
    return { global = {
        tryCounts = {
            mount = { [21219] = 9, [21220] = 4, [21324] = 6, [180583] = 12, [1391] = 5, [187282] = 7, [187283] = 8,
                [208216] = 30, [210976] = 3, [235823] = 3, [256424] = 2, [2749] = 2, [201790] = 77, [444] = 20, [6] = 11 },
            pet = { [257178] = 14, [141349] = 3, [39] = 1 },
            toy = { [129149] = 5, [TOY] = 2 },
            item = { [TOY] = 25, [86547] = 40, [184104] = 6, [187181] = 7, [160832] = 8, [166525] = 9, [94295] = 50 },
            illusion = {},
            obtained = { [TOY] = true, [94295] = true, [153190] = true, [184159] = false, [50818] = true },
        },
        statisticSnapshots = { A = { [201790] = 70, [444] = 20, [6] = 11 }, B = { [201790] = 7 } },
        tryCounterStatSeedAt = { A = 123 },
        trackDB = {
            custom = { npcs = { [5] = { { type = "item", itemID = TOY }, { type = "mount", itemID = 1 }, statisticIds = { 9 } } },
                objects = {} },
            repeatableOverrides = { ["item:" .. TOY] = true, ["mount:6"] = false },
            disabled = { ["npc:198933:208216"] = true, ["npc:1:2"] = true,
                ["npc:15246:21219"] = true, ["npc:15246:21220"] = true },
        },
        discoveredLockoutQuests = { [137202] = 90795 },
    } }
end

local db = Saved()
Migrate(db)
local g = db.global
local tc = g.tryCounts
print("counts follow their row, larger value wins")
check(tc.toy[TOY] == 25 and tc.item[TOY] == nil, "item count of a toy moved to the toy key by max")
check(tc.mount[21323] == 9 and tc.mount[21324] == 6 and not tc.mount[21219] and not tc.mount[21220], "Qiraji crystals")
check(tc.mount[1391] == 12 and tc.mount[1493] == 7 and tc.mount[803] == 8, "quest-started mounts, mountID form")
check(not tc.mount[180583] and not tc.mount[187282] and not tc.mount[187283], "their quest item keys are gone")
check(tc.item[208216] == 30 and not tc.mount[208216], "Quantum Courser is an item")
check(tc.pet[4983] == 14 and tc.pet[1937] == 3 and not tc.pet[257178] and not tc.pet[141349], "Kai and the humming crystal pet")
check(tc.mount[517] == 40 and tc.mount[1407] == 6 and tc.mount[1449] == 7, "single-result eggs count toward their mount")
check(tc.pet[2186] == 8 and tc.pet[2563] == 9, "single-result eggs count toward their pet")
check(tc.item[94295] == 50 and tc.mount[6] == 11 and tc.pet[39] == 1, "unrelated counts are untouched")

print("obsolete values")
check(not tc.mount[210976] and not tc.mount[235823] and not tc.mount[256424] and not tc.mount[2749] and not tc.toy[129149],
    "counts of removed rows are dropped")
check(not tc.mount[201790] and not g.statisticSnapshots.A[201790] and not g.statisticSnapshots.B[201790],
    "Raszageth count and snapshots from the wrong statistics are cleared")
check(tc.mount[444] == 20 and not g.statisticSnapshots.A[444], "Handmaiden: snapshot cleared, count kept")
check(g.statisticSnapshots.A[6] == 11, "other snapshots stay")
check(g.tryCounterStatSeedAt == nil, "statistics are read again on the next login")
check(g.discoveredLockoutQuests == nil, "guessed lockout quests are gone")
check(tc.obtained[94295] == nil and tc.obtained[153190] == nil, "latches of rows that repeat now are released")
check(tc.obtained[184159] == false and tc.obtained[50818] == true, "a manual un-mark and other latches stay")
check(tc.obtained[TOY] == true, "a found toy stays found: it may lie unlearned on another character")

-- The wrong statistics may only take back what they gave.
local function Raszageth(count, snapshots, obtained)
    local one = { global = { tryCounts = { mount = { [201790] = count }, obtained = { [201790] = obtained } },
        statisticSnapshots = snapshots } }
    Migrate(one)
    return one.global.tryCounts.mount[201790]
end
check(Raszageth(77, { A = { [201790] = 70 }, B = { [201790] = 7 } }) == nil, "Raszageth: a count equal to the wrong statistics goes")
check(Raszageth(37, { A = {}, B = {} }) == 37, "Raszageth: an imported count without a statistic stays")
check(Raszageth(37, { A = { [201790] = 30 } }) == 37, "Raszageth: a count above the wrong statistics stays")
check(Raszageth(37, nil) == 37, "Raszageth: no snapshots at all, the count stays")
check(Raszageth(37, { A = { [201790] = 40 } }, true) == 37, "Raszageth: a hunt marked as found keeps its frozen count")
H.stub.SetQuestCompleted(72367, true)
check(Raszageth(37, { A = { [201790] = 40 } }) == 37, "Raszageth: a learned manuscript keeps its frozen count")
H.stub.SetQuestCompleted(72367, false)

print("other counts seeded from the wrong statistics")
do
    -- { bucket, itemID, journal ID }: values sit under either key.
    for _, c in ipairs({ { "mount", 133543, 781, "Infinite Timereaver" }, { "pet", 142098, 1967, "Drudge Remains" },
        { "mount", 43986, 253, "Black Drake" }, { "mount", 43954, 250, "Twilight Drake" }, { "pet", 94125, 1177, "Living Sandling" } }) do
        local bucket, itemID, id, name = c[1], c[2], c[3], c[4]
        local function Run(count, a, b, latch)
            local one = { global = { tryCounts = { [bucket] = { [id] = count }, obtained = { [itemID] = latch } },
                statisticSnapshots = { A = { [id] = a, [6] = 1 }, B = { [itemID] = b } } } }
            Migrate(one)
            local snaps = one.global.statisticSnapshots
            check(snaps.A[id] == nil and snaps.B[itemID] == nil and snaps.A[6] == 1, name .. ": wrong snapshots of every character go")
            return one.global.tryCounts[bucket][id]
        end
        check(Run(50, 30, 20) == nil, name .. ": a count the statistics explain goes")
        check(Run(51, 30, 20) == 51, name .. ": a larger count stays")
        check(Run(50, 30, 20, true) == 50, name .. ": a found one keeps its number")
    end
    local mounts, pets = C_MountJournal, C_PetJournal
    C_MountJournal = { GetMountInfoByID = function(id) return "", 0, 0, false, false, 0, false, false, 0, false, id == 781 end }
    C_PetJournal = { GetNumCollectedInfo = function(id) return id == 1967 and 1 or 0, 3 end }
    local one = { global = { tryCounts = { mount = { [781] = 5 }, pet = { [1967] = 5 } }, statisticSnapshots = { A = { [781] = 9, [1967] = 9 } } } }
    Migrate(one)
    check(one.global.tryCounts.mount[781] == 5 and one.global.tryCounts.pet[1967] == 5, "collected ones keep their number")
    C_MountJournal, C_PetJournal = mounts, pets
end

print("a mammoth count keeps the kills of its own faction")
do
    local function Run(itemID, mountID, count, latch)
        local one = { global = { tryCounts = { mount = { [mountID] = count }, obtained = { [itemID] = latch } },
            characters = { A = { faction = "Alliance" }, H = { faction = "Horde" }, N = { faction = "Neutral" } },
            statisticSnapshots = { A = { [mountID] = 30 }, H = { [mountID] = 20 }, N = { [mountID] = 1 }, X = { [mountID] = 2 } } } }
        Migrate(one)
        local s = one.global.statisticSnapshots
        local function T(v) return tostring(v[mountID]) end
        return ("%s %s/%s/%s/%s"):format(tostring(one.global.tryCounts.mount[mountID]), T(s.A), T(s.H), T(s.N), T(s.X))
    end
    local got = Run(43959, 286, 53)
    check(got == "33 30/nil/1/2", "Alliance mammoth: the Horde kills go, got " .. got)
    got = Run(44083, 287, 53)
    check(got == "23 nil/20/1/2", "Horde mammoth: the Alliance kills go, got " .. got)
    got = Run(44083, 287, 60)
    check(got == "60 nil/20/1/2", "a count above the statistics stays, got " .. got)
    got = Run(44083, 287, 53, true)
    check(got == "53 nil/20/1/2", "a found mammoth keeps its number, got " .. got)
end

print("a quest reward has no tries")
do
    local one = { global = { tryCounts = { mount = { [138201] = 3, [838] = 4 }, pet = { [140261] = 5, [1926] = 6 } } } }
    Migrate(one)
    check(not next(one.global.tryCounts.mount) and not next(one.global.tryCounts.pet), "Kosumoth's counts are dropped")
end

print("the migration runs before the client has loaded its journals")
do
    local function Row(statistics)
        return { global = { tryCounts = { mount = { [781] = 72, [201790] = 6 }, pet = { [1967] = 5 }, obtained = {} },
            statisticSnapshots = statistics or { A = { [781] = 74, [1967] = 5, [201790] = 6 } } } }
    end
    local function Show(one)
        local c = one.global.tryCounts
        return ("%s %s %s"):format(tostring(c.mount[781]), tostring(c.pet[1967]), tostring(c.mount[201790]))
    end
    Cold()
    local kept, dropped, live, reset, corrected = Row(), Row(), Row(), Row(), Row()
    for _, one in ipairs({ kept, dropped, live, reset, corrected }) do Record(one) Resolve(one) end
    check(Show(kept) == "72 5 6", "unready journals decide nothing: " .. Show(kept))
    check(kept.global.statisticSnapshots.A[781] == nil, "the wrong snapshots are gone at once")
    live.global.tryCounts.mount[781] = 73
    reset.global.tryCounts.mount[781] = 1
    corrected.global.statisticSnapshots.A[1967] = 2 -- the corrected statistic was read meanwhile

    Ready()
    Resolve(dropped)
    check(Show(dropped) == "nil nil nil", "ready and not collected: the wrong counts go, got " .. Show(dropped))
    check(dropped.global.tryCounterWrongSeedPending == nil, "and nothing stays noted")
    Resolve(live)
    check(live.global.tryCounts.mount[781] == 1, "an attempt counted in between stays")
    Resolve(reset)
    check(reset.global.tryCounts.mount[781] == 1, "a count reset in between is left alone")
    Resolve(corrected)
    check(corrected.global.tryCounts.pet[1967] == 2, "kills of the corrected statistic stay")

    H.stub.world.collectedMounts[781] = true
    H.stub.SetQuestCompleted(72367, true)
    ready.pet.GetNumCollectedInfo = function() return 1, 3 end
    Resolve(kept)
    check(Show(kept) == "72 5 6", "ready and collected: the frozen counts stay, got " .. Show(kept))
    kept.global.tryCounts.mount[781] = 80
    H.stub.world.collectedMounts[781] = nil
    H.stub.SetQuestCompleted(72367, false)
    ready.pet.GetNumCollectedInfo = function() return 0, 3 end
    Resolve(kept)
    check(kept.global.tryCounts.mount[781] == 80, "a settled count is never looked at again")
end

print("the live code settles the noted counts after login")
do
    local g = H.WN.db.global
    g.tryCounts.mount[781], g.tryCounterWrongSeedPending = 72, { [133543] = 72 }
    H.stub.Advance(40) -- the look 30 s after the start of the service is still to come
    check(g.tryCounts.mount[781] == nil and g.tryCounterWrongSeedPending == nil, "the service asks on its own")
    g.tryCounts.mount[781], g.tryCounterWrongSeedPending = nil, nil
end

print("player settings")
local custom = g.trackDB.custom.npcs[5]
check(custom[1].type == "toy" and custom[2].type == "mount", "a custom toy drop gets the toy type")
check(custom[1].statisticIds and custom[2].statisticIds and custom[2].statisticIds[1] == 9 and custom.statisticIds == nil,
    "custom statistic ids move onto the drops")
check(g.trackDB.repeatableOverrides["toy:" .. TOY] == true and g.trackDB.repeatableOverrides["mount:6"] == false, "repeat overrides follow")
local off = g.trackDB.disabled
check(off["npc:199000:208216"] and off["npc:209892:208216"] and not off["npc:198933:208216"] and off["npc:1:2"],
    "an untracked Quantum Courser is untracked on both NPC ids of its boss")
do
    local one = { global = { trackDB = { disabled = { ["npc:178738:186656"] = true, ["npc:60491:87771"] = true, ["object:210220:77067"] = true } } } }
    Migrate(one)
    local d = one.global.trackDB.disabled
    check(d["npc:175726:186656"] and d["npc:177095:186656"] and d["npc:226646:87771"] and d["npc:56173:77067"] and d["object:210220:77067"],
        "an untracked item is untracked on the sources added since")
    check(not d["object:210220:77069"] and not d["npc:60410:87777"], "other items stay tracked")
end
check(off["npc:15246:21323"] and off["npc:15246:21324"] and not off["npc:15246:21219"] and not off["npc:15246:21220"],
    "untracked crystals stay untracked under their corrected item ids")

print("the live code honours the migrated choices")
do
    local WN, Fns, RT = H.WN, H.Fns, H.RT
    check(#(RT.npcDropDB[199000] or {}) == 1 and #(RT.npcDropDB[209892] or {}) == 1, "control: the courser sits on both ids")
    WN.db.global.trackDB.disabled = off
    WN:RebuildTrackDB()
    check(RT.npcDropDB[199000] == nil and RT.npcDropDB[209892] == nil, "no NPC of the encounter offers the courser")
    for _, d in ipairs(RT.npcDropDB[15246]) do
        check(d.itemID ~= 21323 and d.itemID ~= 21324, "crystal " .. d.itemID .. " is one the player still tracks")
    end
    WN.db.global.trackDB.disabled = {}
    WN:RebuildTrackDB()

    local toy = RT.npcDropDB[105503][1]
    check(toy.itemID == TOY, "control: the toy row")
    local function DoneWith(latch)
        local one = { global = { tryCounts = { obtained = { [TOY] = latch } } } }
        Migrate(one)
        WN.db.global.tryCounts.obtained[TOY] = one.global.tryCounts.obtained[TOY]
        WN.db.global.tryCounts.obtainedBy[TOY] = nil
        H.stub.Advance(1)
        return Fns.IsDropAttemptDone(toy)
    end
    H.stub.world.bagCounts[TOY] = 1
    check(DoneWith(false) == false, "a toy the player un-marked keeps counting although it is in the bags")
    H.stub.world.bagCounts[TOY] = nil
    check(DoneWith(true) == true, "a toy found by another character does not count again")
end

print("every key the migration writes is the key the live code reads")
for _, npc in ipairs({ { 180042, 187181 }, { 133384, 160832 }, { 149659, 166525 }, { 162258, 184104 }, { 199000, 208216 } }) do
    for _, d in ipairs(H.RT.npcDropDB[npc[1]] or {}) do
        if d.itemID == npc[2] then
            local t, k = H.Fns.GetTryCountTypeAndKey(d)
            check(tc[t] and (tc[t][k] or 0) > 0, ("item %d reads %s:%s"):format(npc[2], t, tostring(k)))
        end
    end
end

print("runs once, tolerates missing tables")
check(g.tryCounterDataV2 == true, "flag is set")
tc.item[TOY] = 99
Migrate(db)
check(tc.item[TOY] == 99 and tc.toy[TOY] == 25, "second run changes nothing")
check(pcall(Migrate, { global = {} }) and pcall(Migrate, {}) and pcall(Migrate, nil), "empty databases are fine")
check(pcall(Migrate, { global = { tryCounts = { mount = 5 }, trackDB = {}, statisticSnapshots = { A = 1 } } }), "damaged tables are fine")

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("all passed")
