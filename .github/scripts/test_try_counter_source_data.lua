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
    { 36597, 50818, "Lich King (25H)", "25H" }, { 36597, 142099, "Lich King pet" }, { 36597, 142098, "Lich King pet" },
}) do
    local d = DropOf(case[1], case[2])
    check(d and d.dropDifficulty == case[4],
        ("%s %d: gate %s"):format(case[3], case[2], tostring(d and d.dropDifficulty)))
end
check(DropOf(43873, 133543) and DropOf(43873, 133543).dropDifficulty == "Timewalking", "the timewalking mount keeps its gate")

-- 4. a chest that shares its drop with a boss is gated like the boss
local function Gate(d)
    local g = d.dropDifficulty
    return type(g) == "table" and table.concat(g, "/") or tostring(g)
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
for itemID, n in pairs({ [94295] = 3, [153190] = 6, [184159] = 3, [208216] = 15, [86547] = 1, [184104] = 1, [187181] = 1,
    [160832] = 1, [166525] = 1 }) do
    local d = yields[itemID]
    check(d and #d.yields == n and d.repeatable == true and d.type == "item", ("item %d yields %d and repeats"):format(itemID, n))
end
for _, itemID in ipairs({ 163573, 163574, 163575, 163576, 163131 }) do
    local rep = false
    EachArray(function(_, _, drops) for _, d in ipairs(drops) do if d.itemID == itemID and d.repeatable then rep = true end end end)
    check(types[itemID] == "mount" and not rep, "one-time mount " .. itemID .. " is not repeatable")
end
for itemID, questID in pairs({ [201790] = 72367, [205876] = 75967 }) do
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

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("all passed")
