#!/usr/bin/env lua5.1
--[[
    Cost of the Try Counter hot paths, counted in API calls and table reads through the real shipped files.

    QUEST_LOG_UPDATE fires in streams and the lockout table has about 500 rows: one sweep per window, each
    quest read once, and the flag flip still found. A loot window must not walk the whole drop table.
    Run from the repo root:  luajit .github/scripts/test_try_counter_scan_cost.lua
]]

local H = dofile(".github/scripts/wow_addon_harness.lua")
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
local world = stub.world

local checks, failures = 0, 0
local function check(good, msg, got)
    checks = checks + 1
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg .. ("  [%s]"):format(tostring(got)))
end

local reads = 0
local realFlag = C_QuestLog.IsQuestFlaggedCompleted
C_QuestLog.IsQuestFlaggedCompleted = function(id) reads = reads + 1 return realFlag(id) end

local refs, unique, seen = 0, 0, {}
for _, q in pairs(RT.lockoutQuestsDB) do
    for _, id in ipairs(type(q) == "table" and q or { q }) do
        refs = refs + 1
        if not seen[id] then seen[id] = true unique = unique + 1 end
    end
end
check(unique > 400, "control: the shipped lockout table is loaded", refs .. " refs, " .. unique .. " quests")

print("-- QUEST_LOG_UPDATE")
stub.Advance(300)
reads = 0
stub.Fire("QUEST_LOG_UPDATE")
check(reads == 0, "the event itself reads nothing", reads)
stub.Advance(10)
check(reads == unique, "one sweep reads each quest once", reads)

stub.Advance(300)
reads = 0
for _ = 1, 600 do stub.Fire("QUEST_LOG_UPDATE") stub.Advance(0.1) end -- 60 s stream, ten a second
check(reads > 0, "a stream without a pause does not postpone the sweep for ever", reads)
check(reads <= 13 * unique, "and costs at most one sweep per 5 s", reads)

stub.Advance(300)
reads = 0
for _ = 1, 30 do stub.Fire("QUEST_LOG_UPDATE") stub.Advance(2) end -- one event every 2 s for 60 s
check(reads <= 13 * unique, "events 2 s apart share sweeps too", reads)

local NPC, QUEST = 200600, 73117
local tcType, key = Fns.GetTryCountTypeAndKey(RT.npcDropDB[NPC][1])
local before = WN:GetTryCount(tcType, key) or 0
stub.Advance(300)
Fns.NoteLockoutTarget(("Creature-0-0-0-0-%d-%012d"):format(NPC, 1)) -- the player was at the rare
stub.SetQuestCompleted(QUEST, true)
for _ = 1, 100 do stub.Fire("QUEST_LOG_UPDATE") stub.Advance(1) end
check((WN:GetTryCount(tcType, key) or 0) - before == 1, "a flag that flips inside a stream still counts the kill",
    (WN:GetTryCount(tcType, key) or 0) - before)

print("-- loot window")
local walks = 0
local realBuild = Fns.BuildNpcIdsEligibleForDropItemSet
Fns.BuildNpcIdsEligibleForDropItemSet = function(...) walks = walks + 1 return realBuild(...) end
local seq = 0
local function Loot(npc)
    seq = seq + 1
    world.lootSlots = { { hasItem = true, link = "|Hitem:2589::::::::::::::::|h[Loot]|h" } }
    world.lootSources = { { ("Creature-0-0-0-0-%d-%012d"):format(npc, seq), 1 } }
    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, false)
    stub.Advance(0.05)
    stub.Fire("LOOT_CLOSED")
    stub.Advance(20)
end
for _ = 1, 10 do Loot(137202) end
check(walks == 0, "10 single-corpse windows never walk the whole drop table", walks)
reads = 0
for _ = 1, 10 do Loot(999999) end
check(reads == 0 and walks == 0, "10 windows of untracked mobs read no quest flag", reads)

check(#stub.errors == 0, "no runtime errors", #stub.errors)
print(("\ntest_try_counter_scan_cost: %d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
