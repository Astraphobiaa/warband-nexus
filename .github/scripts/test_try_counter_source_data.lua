#!/usr/bin/env lua5.1
--[[
    Invariants of the shipped collectible source DB (sources + Backfill + Lockouts, as merged at load).
    Every one of these was broken by a shipped row at some point.
    Run from the repo root:  luajit .github/scripts/test_try_counter_source_data.lua
]]
local H = dofile(".github/scripts/wow_addon_harness.lua")
local db = H.ns.CollectibleSourceDB

local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1 end
    print((cond and "  ok   " or "  FAIL ") .. msg)
end
local function List(t) table.sort(t); return #t == 0 and "" or (": " .. table.concat(t, ", ", 1, math.min(#t, 12))) end

local function EachArray(fn)
    for id, drops in pairs(db.npcs) do fn("npc", id, drops) end
    for id, drops in pairs(db.rares) do fn("rare", id, drops) end
    for id, drops in pairs(db.objects) do fn("object", id, drops) end
    for id, drops in pairs(db.fishing) do fn("fishing", id, drops) end
    for id, entry in pairs(db.containers) do fn("container", id, entry.drops) end
    for id, entry in pairs(db.zones) do fn("zone", id, entry.drops) end
end

-- 1. one item, one type; one item once per source; no gate on the array
local types, twoTypes, twice, arrayGate = {}, {}, {}, {}
EachArray(function(kind, id, drops)
    local seen = {}
    for i = 1, #drops do
        local d = drops[i]
        if types[d.itemID] and types[d.itemID] ~= d.type then twoTypes[#twoTypes + 1] = d.itemID end
        types[d.itemID] = types[d.itemID] or d.type
        if seen[d.itemID] then twice[#twice + 1] = kind .. ":" .. id .. ":" .. d.itemID end
        seen[d.itemID] = true
    end
    if drops.statisticIds or drops.dropDifficulty or drops.difficultyIDs then arrayGate[#arrayGate + 1] = kind .. ":" .. id end
end)
check(#twoTypes == 0, "no itemID is listed under two types" .. List(twoTypes))
check(#twice == 0, "no source lists the same item twice" .. List(twice))
check(#arrayGate == 0, "gates and statistic ids sit on the drop, never on the source array" .. List(arrayGate))

-- 2. stamping works on clones: a raw row drop never carries its own row's gate table
local mutated = {}
for _, s in ipairs(db.sources) do
    for _, d in ipairs(s.drops or {}) do
        if s.statisticIds and d.statisticIds == s.statisticIds then mutated[#mutated + 1] = tostring(s.npcID) end
    end
end
check(#mutated == 0, "row gates are never written into the (possibly shared) row drop" .. List(mutated))

-- 3. drops whose neighbours used to leak their gate onto them
local function DropOf(npcID, itemID)
    for _, d in ipairs((db.npcs[npcID] or db.rares[npcID]) or {}) do if d.itemID == itemID then return d end end
end
for _, case in ipairs({
    { 43873, 63040, "Altairus" }, { 43214, 63043, "Slabhide" }, { 218370, 224151, "Queen Ansurek (Mythic)", "Mythic" },
    { 218370, 224147, "Queen Ansurek" }, { 241526, 235626, "Gallywix (Mythic)", "Mythic" }, { 241526, 236960, "Gallywix" },
    { 36597, 50818, "Lich King (25H)", "25H" }, { 36597, 142099, "Lich King pet (Heroic)", "Heroic" },
}) do
    local d = DropOf(case[1], case[2])
    check(d and d.dropDifficulty == case[4],
        ("%s %d: gate %s"):format(case[3], case[2], tostring(d and d.dropDifficulty)))
end
check(DropOf(43873, 133543) and DropOf(43873, 133543).dropDifficulty == "Timewalking", "the timewalking mount keeps its gate")

-- 4. a chest that shares its drop with a boss is gated like the boss
local function Gate(d)
    local g = d.dropDifficulty
    return (type(g) == "table" and table.concat(g, "/") or tostring(g)) .. ":" .. table.concat(d.difficultyIDs or {}, "/")
end
local boss = {}
for _, npcIDs in pairs(db.encounters) do for _, n in ipairs(npcIDs) do boss[n] = true end end
local looser = {}
for objectID, drops in pairs(db.objects) do
    for _, d in ipairs(drops) do
        for npcID in pairs(boss) do
            local b = DropOf(npcID, d.itemID)
            if b and Gate(b) ~= Gate(d) then looser[#looser + 1] = objectID .. "/" .. npcID .. ":" .. d.itemID end
        end
    end
end
check(#looser == 0, "object drops carry the gate of the boss that drops them" .. List(looser))

-- 5. lockout rows
local LOCKOUT_WITHOUT_DROP = {}  -- weekly gear / world boss lockouts, no collectible of their own
for _, n in ipairs({ 164107, 239864, 244424, 244762, 248068, 248459, 248700, 248791, 248823, 248864, 249776, 252465 }) do
    LOCKOUT_WITHOUT_DROP[n] = true
end
local function Quests(s) return s.questID and tostring(s.questID) or table.concat(s.questIDs or {}, "/") end
local quests, conflicting, orphan, count = {}, {}, {}, 0
for _, s in ipairs(db.sources) do
    if s.sourceType == "lockout_quest" then
        count = count + 1
        local q = Quests(s)
        if quests[s.npcID] or q == "" then conflicting[#conflicting + 1] = s.npcID end
        quests[s.npcID] = q
        if not db.npcs[s.npcID] and not db.rares[s.npcID] and not LOCKOUT_WITHOUT_DROP[s.npcID] then
            orphan[#orphan + 1] = s.npcID
        end
    end
end
check(count > 400, "lockout satellite is folded in (" .. count .. " rows)")
check(#conflicting == 0, "one lockout row per npc" .. List(conflicting))
check(#orphan == 0, "every lockout row has a tracked npc" .. List(orphan))
for npcID, questID in pairs({ [231310] = 90492, [200681] = 73150, [200717] = 73152, [200956] = 73366 }) do
    check(db.lockoutQuests[npcID] == questID, ("npc %d resets with quest %d"):format(npcID, questID))
end
local once = 0
for npcID in pairs(db.lockoutOnce or {}) do
    once = once + 1
    if not db.lockoutQuests[npcID] then once = -99 end
end
check(once == 13, "13 once-per-character npcs are reachable by npcID (got " .. once .. ")")

-- 6. rows that never drop, or were recorded under a wrong id
for _, bad in ipairs({ 21219, 21220, 129149, 210976, 235823, 256424, 257178 }) do
    check(types[bad] == nil and not db.dropRates[bad], "wrong id " .. bad .. " is gone from rows and rates")
end
for _, id in ipairs({ 21218, 21321, 21323, 21324, 265030 }) do check(types[id] ~= nil, "correct id " .. id .. " is listed") end
check(not db.npcs[242086] and not db.encounterNames["Aln'sharan"], "Aln'sharan (npc 242086) has no row: its mount never drops there")
check(not db.lockoutQuests[258928], "Ral'kala has no lockout row (a weekly limit is not confirmed)")

-- 7. containers of other collectibles say what they give and keep counting
local yields = {}
EachArray(function(_, _, drops) for _, d in ipairs(drops) do if d.yields then yields[d.itemID] = d end end end)
for itemID, n in pairs({ [94295] = 3, [153190] = 6, [184159] = 3, [208216] = 16, [86547] = 1, [184104] = 1, [187181] = 1,
    [160832] = 1, [166525] = 1 }) do
    local d = yields[itemID]
    check(d and #d.yields == n and d.repeatable == true and d.type == "item", ("item %d yields %d and repeats"):format(itemID, n))
end
for _, itemID in ipairs({ 163573, 163574, 163575, 163576, 163131 }) do
    local rep = false
    EachArray(function(_, _, drops) for _, d in ipairs(drops) do if d.itemID == itemID and d.repeatable then rep = true end end end)
    check(types[itemID] == "mount" and not rep, "one-time mount " .. itemID .. " is not repeatable")
end
for itemID, questID in pairs({ [201790] = 72367, [205876] = 75967, [206955] = 75967 }) do
    local got
    EachArray(function(_, _, drops) for _, d in ipairs(drops) do if d.itemID == itemID then got = d.collectedQuestID end end end)
    check(got == questID, "manuscript " .. itemID .. " completes with quest " .. questID)
end

-- 8. two copies of one drop: nothing either copy knows is lost, and neither is modified
local shared = { type = "mount", itemID = 5 }
local target = {}
if db.MergeDropArray then
    db.MergeDropArray(target, { shared }, { statisticIds = { 1, 2 } })
    db.MergeDropArray(target, { shared, { type = "pet", itemID = 6 } }, { statisticIds = { 2, 3 } })
end
local ids = target[1] and target[1].statisticIds and table.concat(target[1].statisticIds, ",")
check(#target == 2 and ids == "1,2,3", "statistic ids of two copies are united (" .. tostring(ids) .. ")")
check(shared.statisticIds == nil, "the shared drop table is not written to")

-- 9. every NPC of an encounter lists the same drops: whichever corpse is looted, one attempt covers them all
local uneven = {}
for encounterID, npcIDs in pairs(db.encounters or {}) do
    local all = {}
    for _, npcID in ipairs(npcIDs) do for _, d in ipairs(db.npcs[npcID] or {}) do all[d.itemID] = true end end
    for _, npcID in ipairs(npcIDs) do
        local own = {}
        for _, d in ipairs(db.npcs[npcID] or {}) do own[d.itemID] = true end
        for itemID in pairs(all) do
            if next(own) and not own[itemID] then uneven[#uneven + 1] = encounterID .. "/" .. npcID .. "/" .. itemID end
        end
    end
end
check(next(db.encounters or {}) ~= nil and #uneven == 0, "the NPCs of an encounter share their drops" .. List(uneven))

-- 10. difficulties, from the client's JournalEncounterItem / JournalItemXDifficulty (12.1.7.71586). The gates
-- are asked, not compared: { npcID, itemID, difficulties of the instance, difficulties that drop it }.
local Fns = H.Fns
local function Drops(d, difficultyID)
    local plain = {}
    for k, v in pairs(d) do plain[k] = v end
    plain.faction, plain.classID, plain.covenantID, plain.collectedQuestID = nil, nil, nil, nil
    return #Fns.FilterDropsByDifficulty({ plain }, difficultyID) > 0
end
local LEGACY, FLEX, DUNGEON = { 3, 4, 5, 6, 7 }, { 14, 15, 16, 17 }, { 1, 2, 8, 23, 24 }
local wrongGate = {}
local function CheckGate(label, d, all, expected)
    local want = {}
    for _, id in ipairs(expected) do want[id] = true end
    for _, id in ipairs(all) do
        if not d or Drops(d, id) ~= (want[id] == true) then wrongGate[#wrongGate + 1] = label .. "@" .. id end
    end
end
for _, c in ipairs({
    { 28860, 43986, { 3, 4 }, { 3 } }, { 28860, 43954, { 3, 4 }, { 4 } },
    { 36597, 142098, LEGACY, { 3, 4 } }, { 36597, 142099, LEGACY, { 5, 6 } }, { 36597, 50818, LEGACY, { 6 } },
    { 55294, 78919, LEGACY, { 3, 4, 5, 6 } }, { 56173, 77067, LEGACY, { 3, 4, 5, 6 } }, { 56173, 77069, LEGACY, { 5, 6 } },
    { 60410, 87777, LEGACY, { 3, 4, 5, 6 } }, { 68476, 93666, LEGACY, { 3, 4, 5, 6 } }, { 69712, 95059, LEGACY, { 3, 4, 5, 6 } },
    { 105503, 137574, FLEX, { 14, 15, 16 } }, { 104154, 137574, FLEX, { 14, 15, 16 } }, { 111022, 137574, FLEX, { 14, 15, 16 } },
    { 105503, 137575, FLEX, { 16 } }, { 201791, 205876, FLEX, { 16 } }, { 201791, 206955, FLEX, { 14, 15, 17 } },
    { 43214, 63043, DUNGEON, { 1, 2, 24 } }, { 24664, 35513, DUNGEON, { 2, 8, 23, 24 } }, { 24664, 35275, { 1, 2, 24 }, { 2, 24 } },
    { 231636, 262914, DUNGEON, { 8, 23 } }, { 231865, 260231, DUNGEON, { 8, 23 } }, { 114262, 142236, DUNGEON, { 23 } },
    { 155157, 168826, DUNGEON, { 23 } }, { 155157, 169385, DUNGEON, { 23 } }, { 199000, 208216, DUNGEON, { 23 } },
    { 162102, 180591, DUNGEON, { 23 } }, { 133384, 160832, DUNGEON, { 23 } }, { 136160, 159921, DUNGEON, { 8, 23 } },
    { 150397, 169378, DUNGEON, { 8, 23 } },
}) do CheckGate(c[1] .. ":" .. c[2], DropOf(c[1], c[2]), c[3], c[4]) end
for objectID, itemID in pairs({ [214383] = 87777, [214387] = 87777, [210217] = 77067, [210220] = 77067 }) do
    for _, d in ipairs(db.objects[objectID]) do
        if d.itemID == itemID then CheckGate("object " .. objectID, d, LEGACY, { 3, 4, 5, 6 }) end
    end
end
check(#wrongGate == 0, "drops count on the difficulties the client lists (Encounter Journal, Challenger's Cache)" .. List(wrongGate))

-- 11. drops closed to a faction, class (ItemSparse AllowableRace / AllowableClass) or covenant
local open = {}
local LIMITS = { [43959] = "Alliance", [44083] = "Horde", [163579] = "Alliance",
    [163578] = "Horde", [122304] = 11, [143544] = 12, [180581] = "c2", [182075] = "c4", [184397] = "c1" }
local limited = {}
EachArray(function(kind, id, drops)
    for _, d in ipairs(drops) do
        local want = LIMITS[d.itemID]
        if want then
            limited[d.itemID] = true
            local got = d.faction or d.classID or (d.covenantID and "c" .. d.covenantID)
            if got ~= want then open[#open + 1] = kind .. ":" .. id .. ":" .. d.itemID end
        end
    end
end)
for itemID in pairs(LIMITS) do if not limited[itemID] then open[#open + 1] = "no row:" .. itemID end end
check(#open == 0, "faction, class and covenant items are limited on every source" .. List(open))

-- 12. statistics: each drop is seeded by the kills that can drop it (Achievement.db2 names)
for _, c in ipairs({ { 28860, 43986, "1392" }, { 28860, 43954, "1393" }, { 201791, 205876, "18227" },
    { 201791, 206955, "18187,18198,18218" }, { 69944, 94125, "" }, { 180863, 186638, "" } }) do
    local d = DropOf(c[1], c[2])
    check(d and table.concat(d.statisticIds or {}, ",") == c[3], ("item %d is seeded from [%s]"):format(c[2], c[3]))
end
do
    local type1, key1 = Fns.GetTryCountTypeAndKey(DropOf(201791, 205876))
    local type2, key2 = Fns.GetTryCountTypeAndKey(DropOf(201791, 206955))
    check(type1 == type2 and key1 == key2, "both copies of Sarkareth's manuscript share one count")
end

-- 13. creature ids of one boss: each is in the encounter and has the same gated drops
local unlinked = {}
for encounterID, npcIDs in pairs({ [2429] = { 178738, 175726, 177094, 177095 }, [2685] = { 201791, 201754 },
    [2788] = { 210798, 210797, 208747 }, [3016] = { 241526, 231075 }, [3470] = { 253563, 259927 }, [2281] = { 165396, 146409 },
    [2074] = { 126915, 126916, 122135, 122477 }, [2092] = { 130352, 124828 }, [2442] = { 180863, 177269 },
    [2260] = { 150397, 144249, 150396 } }) do
    local listed = {}
    for _, id in ipairs(db.encounters[encounterID] or {}) do listed[id] = true end
    for _, id in ipairs(npcIDs) do
        if not listed[id] then unlinked[#unlinked + 1] = encounterID .. "/" .. id end
        for _, d in ipairs(db.npcs[npcIDs[1]] or {}) do
            local own = DropOf(id, d.itemID)
            if not own or Gate(own) ~= Gate(d) or table.concat(own.statisticIds or {}, ",") ~= table.concat(d.statisticIds or {}, ",") then
                unlinked[#unlinked + 1] = encounterID .. "/" .. id .. "/" .. d.itemID
            end
        end
    end
end
check(#unlinked == 0, "every creature id of a boss leads to its encounter and drops" .. List(unlinked))

-- 14. localized encounter names (DungeonEncounter.db2 of each locale)
local unnamed = {}
for npcID, names in pairs({
    [208747] = { "The Darkness", "Die Finsternis", "La Oscuridad", "Les Ténèbres", "L'Oscurità", "A Escuridão", "어둠의 존재", "Тьма", "黑暗之主", "無邊黑暗" },
    [175732] = { "Sylvanas Windläufer", "Sylvana Correventos", "Sylvanas Ventolesto", "希瓦娜斯\226\128\167風行者" },
    [146409] = { "Lady Jaina Valiente", "Grã-senhora Jaina Proudmore", "Dama Jaina Marefiero", "吉安娜·普罗德摩尔", "珍娜\226\128\167普勞德摩爾女士" },
}) do
    for _, name in ipairs(names) do
        local hit = false
        for _, id in ipairs(H.RT.encounterNameToNpcs[name] or {}) do hit = hit or id == npcID end
        if not hit then unnamed[#unnamed + 1] = name end
    end
end
check(#unnamed == 0, "an encounter is found by its name in every client language" .. List(unnamed))

-- 15. item names (ItemSparse.db2) that once were a mount's or an old name
local NAMES = { [182650] = "Arboreal Gulper", [260916] = "Nether-Swept Drake", [50250] = "X-45 Heartbreaker", [248761] = "Brewfest Bomber",
    [239563] = "Shadowbound Leash", [229949] = "Personalized Goblin S.C.R.A.P.per", [33818] = "Muckbreath's Bucket",
    [172223] = "Crashin' Thrashin' Battleship", [180601] = "Stoneskin Dredwing Pup", [104291] = "Swarmling of Gu'chi",
    [200148] = "A Collection of Me", [90655] = "Reins of the Thundering Ruby Cloud Serpent", [94291] = "Reins of the Red Primal Raptor",
    [94292] = "Reins of the Black Primal Raptor", [94293] = "Reins of the Green Primal Raptor", [181818] = "Chewed Reins of the Callow Flayedwing" }
local misnamed = {}
local function CheckNames(drops)
    for _, d in ipairs(drops or {}) do
        if NAMES[d.itemID] and NAMES[d.itemID] ~= d.name then misnamed[#misnamed + 1] = d.itemID .. " " .. tostring(d.name) end
        CheckNames(d.yields)
        CheckNames(d.tryCountReflectsTo and { d.tryCountReflectsTo })
    end
end
EachArray(function(_, _, drops) CheckNames(drops) end)
check(#misnamed == 0, "rows use the item's name" .. List(misnamed))

-- 16. places
for _, itemID in ipairs({ 138201, 140261 }) do
    check(DropOf(111573, itemID).guaranteed and not db.dropRates[itemID], "Kosumoth's quest reward " .. itemID .. " has no tries and no rate")
end
local function HasZoneDrop(mapID, itemID)
    for _, d in ipairs(db.zones[mapID] and db.zones[mapID].drops or {}) do if d.itemID == itemID then return true end end
    return false
end
check(HasZoneDrop(2395, 257156) and not HasZoneDrop(2424, 257156), "Eversong rares do not count on the Isle of Quel'Danas")
check(HasZoneDrop(2405, 260635) and not HasZoneDrop(2541, 260635), "Voidstorm rares do not count in Arcantina")
check(db.fishing[125] and db.fishing[126] and db.fishing[126][1].itemID == 43698, "the sewer rat is fished in the sewers too")
check(db.dropRates[268730] == db.dropRates[260916] and db.dropRates[268730] < 0.001, "the egg and the drake inside it have one rate")
local missing = {}
for _, c in ipairs({ { "npc", 167749, 186469, 60214 }, { "npc", 167749, 208572 }, { "npc", 167749, 43959 }, { "npc", 167749, 44083 },
    { "npc", 227257, 43959, 84256 }, { "npc", 227257, 44083 }, { "npc", 226646, 87771, 84282 }, { "npc", 165152, 180585, 59580 },
    { "npc", 72045, 86584 }, { "npc", 73161, 86584 }, { "npc", 72875, 86565 }, { "npc", 193225, 200160, 73887 }, { "npc", 201664, 200148 },
    { "npc", 149651, 166428, 54890 }, { "npc", 149658, 166435, 54892 }, { "npc", 149656, 166525, 54891 },
    { "npc", 149661, 166437, 54886 }, { "npc", 149664, 166525, 54889 }, { "npc", 193251, nil, 74001 },
    { "object", 375363, 190766 }, { "container", 116762, 287092 }, { "container", 210218, 210059 }, { "container", 210219, 210059 },
    { "container", 117392, 37012 }, { "container", 93626, 34425 }, { "container", 93626, 37710 }, { "container", 73792, 37710 } }) do
    local kind, id, itemID, questID = c[1], c[2], c[3], c[4]
    local found = itemID == nil
    local drops = kind == "object" and db.objects[id] or kind == "container" and (db.containers[id] or {}).drops or db.npcs[id] or db.rares[id]
    for _, d in ipairs(drops or {}) do found = found or d.itemID == itemID end
    if not found or (questID and db.lockoutQuests[id] ~= questID) then missing[#missing + 1] = kind .. ":" .. id .. ":" .. tostring(itemID) end
end
check(#missing == 0, "verified sources and their lockout quests are listed" .. List(missing))
for _, d in ipairs(db.containers[54516].drops) do check(d.itemID ~= 247721, "the old pumpkin does not hold the 11.2.5 mount") end

-- 17. AQ40 crystals: exactly the ten creatures of Rarity's list (15310 and 15317 are no creatures there)
local aq = { [15246] = true, [15247] = true, [15249] = true, [15250] = true, [15252] = true, [15262] = true, [15264] = true,
    [15277] = true, [15311] = true, [15312] = true }
local wrongAQ = {}
for _, itemID in ipairs({ 21218, 21321, 21323, 21324 }) do
    local holders = {}
    for npcID, drops in pairs(db.npcs) do for _, d in ipairs(drops) do if d.itemID == itemID then holders[npcID] = true end end end
    for npcID in pairs(aq) do if not holders[npcID] then wrongAQ[#wrongAQ + 1] = "no " .. npcID .. ":" .. itemID end end
    for npcID in pairs(holders) do if not aq[npcID] then wrongAQ[#wrongAQ + 1] = "extra " .. npcID .. ":" .. itemID end end
end
check(#wrongAQ == 0, "AQ40 crystals sit on the ten creatures that drop them" .. List(wrongAQ))
local sentinel = db.npcNameIndex["Anubisath Sentinel"]
check(sentinel and #sentinel == 1 and sentinel[1] == 15264, "the Anubisath Sentinel name leads to its own id")

-- 18. boss pets, toys, chests and boxes of the 2026-12-25 source check. Statistics: Achievement.db2; gates: Encounter Journal
local lost = {}
for _, c in ipairs({
    -- npc, item, first statistic, gate
    { 68476, 94574, 8148 }, { 69712, 94835, 8168 }, { 69427, 94152, 8183 }, { 69017, 97959, 8178, "7" }, { 69017, 97960, 8179, "3,4,5,6" },
    { 71734, 104162, 8567 }, { 71734, 104163, 8567, "14,17" }, { 71161, 104165, 8626 }, { 71504, 104158, 8620 }, { 90316, 127749, 10225 },
    { 32927, 142088, 2860 }, { 42180, 152966, 5557 }, { 41378, 152967, 5559 }, { 41376, 152968, 5565 }, { 45993, 152969, 5567 },
    { 43735, 152970, 5569 }, { 43324, 152972, 5571 }, { 46753, 152973, 5576 }, { 45872, 152974, 5574 }, { 55312, 152979, 6157 },
    { 53879, 152980, 6165 }, { 56173, 152981, 6167 }, { 60410, 167049, 6797 }, { 62442, 167051, 6815 }, { 62983, 167052, 6817 },
    { 144963, 165846, 13364, "14,15,16" }, { 144963, 165847, 13364, "14,15,16" }, { 144963, 165848, 13366, "16" },
    { 150653, 169360, 13591 }, { 152236, 169358, 13600 }, { 150859, 169362, 13612 }, { 152910, 169348, 13616 }, { 156523, 174446, 14089 },
    { 156866, 174447, 14127 }, { 157254, 174448, 14107 }, { 157254, 174449, 14107 }, { 158041, 174452, 14135 },
    { 164267, 181271, 14398, "23" }, { 164517, 183623, 14395, "8,23" }, { 167406, 183395, 14455 }, { 175559, 186550, 15169 },
    { 175725, 186554, 15140 }, { 175725, 186555, 15143, "16" }, { 175727, 186558, 15152 }, { 102679, 136903, 10928 }, { 104154, 119211, 10977 },
    { 208445, 209035, 19355 }, { 230322, 236687, 41311 }, { 233824, 246565, 41661 }, { 240432, 264672, 61284 }, { 238693, 264313, 63233 },
    { 238693, 264367, 63233 }, { 267861, 281615, 63839 }, { 267861, 284159, 63842, "233" }, { 247676, 268728, 61661, "8,23" },
}) do
    local d = DropOf(c[1], c[2])
    local ids = d and d.difficultyIDs and { unpack(d.difficultyIDs) }
    if ids then table.sort(ids) end
    if not d or not d.statisticIds or d.statisticIds[1] ~= c[3] or (ids and table.concat(ids, ",")) ~= c[4] or d.dropDifficulty then
        lost[#lost + 1] = c[1] .. ":" .. c[2]
    end
end
check(#lost == 0, "boss pets and toys sit on their boss with its statistics and difficulties" .. List(lost))

lost = {}
local function Holds(drops, itemID)
    for _, d in ipairs(drops or {}) do if d.itemID == itemID then return true end end
    return false
end
for _, c in ipairs({
    { "npcs", 9736, 12264 }, { "npcs", 10596, 68673 }, { "npcs", 59369, 88566 }, { "npcs", 87352, 119180 }, { "npcs", 259971, 269999 },
    { "npcs", 71824, 104160 }, { "npcs", 71001, 97821 }, { "npcs", 170418, 183117 }, { "npcs", 179832, 187174 }, { "npcs", 136303, 163575 },
    { "npcs", 140528, 163573 }, { "npcs", 69925, 94295 }, { "npcs", 174455, 184104 }, { "npcs", 164829, 184104 },
    { "objects", 193905, 43953 }, { "objects", 193967, 43952 }, { "objects", 214387, 167049 }, { "objects", 266483, 119211 },
    { "objects", 268532, 146953 }, { "objects", 268572, 147867 }, { "objects", 465241, 223269 }, { "objects", 464729, 222971 },
    { "objects", 503870, 245256 }, { "objects", 413590, 221820 }, { "objects", 584515, 262396 }, { "objects", 581922, 262343 },
    { "fishing", 619, 142528 }, { "fishing", 619, 143662 }, { "fishing", 1527, 174456 }, { "fishing", 1530, 174456 }, { "fishing", 2395, 260942 },
    { "containers", 39883, 44721 }, { "containers", 39883, 44707 }, { "containers", 113258, 123851 }, { "containers", 52676, 43953 },
    { "npcs", 161139, 174462 }, { "npcs", 161112, 174462 }, { "containers", 208006, 206680 }, { "containers", 208006, 208138 },
    { "containers", 208091, 32458 }, { "containers", 208094, 50818 }, { "containers", 208095, 78919 }, { "containers", 270932, 270988 },
}) do
    local entry = db[c[1]][c[2]]
    if not Holds(c[1] == "containers" and entry and entry.drops or entry, c[3]) then lost[#lost + 1] = c[1] .. ":" .. c[2] .. ":" .. c[3] end
end
check(#lost == 0, "creatures, chests, waters and boxes hold their collectible" .. List(lost))
for _, npcID in ipairs({ 123437, 131155, 131156, 131157 }) do
    check(not Holds(db.npcs[npcID], 163575), "undead and credit npc " .. npcID .. " is no blood troll and holds no Bloodfeaster")
end
check(Holds(db.npcs[122240], 163575), "the Bloodhunter Cursecarver holds the Bloodfeaster")
for _, d in ipairs(db.npcs[24664]) do
    if d.itemID == 35513 then
        local gate = d.dropDifficulty or db.npcs[24664].dropDifficulty
        check(gate == "Heroic/Timewalking" and not d.statisticIds and not db.npcs[24664].statisticIds,
            "Swift White Hawkstrider counts Heroic and Timewalking kills only, not the statistic of every difficulty")
    end
end
check(db.containers[207583] == nil, "the Box of Collapsed Reality holds no mount or pet (none in 81303 openings)")
for _, npcID in ipairs({ 248068, 248459, 248700, 248791, 248823 }) do
    local drops = db.rares[npcID] or db.npcs[npcID]
    check(Holds(drops, 257085) and Holds(drops, 260635) and db.lockoutQuests[npcID], "Stormarion Assault boss " .. npcID .. " drops the Voidstorm mounts once a day")
end
check(db.dropRates[276549] == 0.001 and db.dropRates[260635] == 0.0015, "open-world Midnight mounts have their measured rate")
check(not db.objects[193081] and not db.objects[214424], "a chair and a poster are not raid chests")
check(not Holds(db.npcs[129995], 163574) and not Holds(db.npcs[130016], 163574), "Emily Mayville does not drop the pack mule")
check(Holds(db.npcs[131859], 163574), "the Hexthralled still do")
check(DropOf(28132, 134019).dropDifficulty == "Heroic", "Don Carlos drops his hat on Heroic only")
check(H.RT.DIFFICULTY_ID_TO_LABELS[233] == "Mythic", "the flexible Mythic raid size is Mythic")
check(db.dropRates[94835] == 0.005 and db.dropRates[222971] == 0.006 and db.dropRates[30480] == 0.007, "verified rates join the rate table")
do  -- the encounter list is what names the boss when the corpse is not looted
    local loose = {}
    for encounterID, npcID in pairs({ [1576] = 69427, [1601] = 71504, [2407] = 167406, [2333] = 157254, [3159] = 238693, [3513] = 267861, [1866] = 104154 }) do
        local hit = false
        for _, id in ipairs(db.encounters[encounterID] or {}) do hit = hit or id == npcID end
        if not hit then loose[#loose + 1] = tostring(encounterID) end
    end
    check(#loose == 0, "the new bosses are found by encounter" .. List(loose))
end

-- 19. a delve trunk is one attempt for each of its pets, once per trunk
do
    local stub, WN = H.stub, H.WN
    for _, guid in ipairs({ "GameObject-0-0-0-0-584515-00000000A1", "GameObject-0-0-0-0-584508-00000000A2", "GameObject-0-0-0-0-584508-00000000A2" }) do
        stub.Reset()
        stub.world.inInstance, stub.world.instanceType, stub.world.isFishingLoot = true, "scenario", false
        stub.world.lootSlots = { { hasItem = true, link = "|Hitem:6303::::::::::::::::|h[Junk]|h" } }
        stub.world.lootSources = { { guid, 1 } }
        stub.Fire("LOOT_READY", true)
        stub.Fire("LOOT_OPENED", true, false)
        stub.Advance(0.05)
        stub.Fire("LOOT_CLOSED")
        stub.Advance(5)
    end
    local off = {}
    for _, speciesID in ipairs({ 4953, 4954, 4956, 4957, 4959, 4961 }) do
        if WN:GetTryCount("pet", speciesID) ~= 2 then off[#off + 1] = tostring(speciesID) end
    end
    check(#off == 0, "two delve trunks are two attempts, a reopened one is none" .. List(off))
end

do
    -- Two pets of one raid share a summon spell in the client, so the ids are easy to swap.
    local function Species(npcID, itemID)
        for _, d in ipairs(db.npcs[npcID] or {}) do if d.itemID == itemID then return d.speciesID end end
    end
    check(Species(62442, 167051) == 2583 and Species(62983, 167052) == 2584, "Tsulong and Lei Shi each have their own pet")
end

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("all passed")
