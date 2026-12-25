#!/usr/bin/env lua5.1
--[[
    Statistic ids and difficulty gates belong to a drop, not to its boss. Driven through the real files.
    A boss with one statistic-backed mount used to give its other drops no miss at all, and a gate on
    one drop applied to all of them.
    Run from the repo root:  luajit .github/scripts/test_try_counter_per_drop_gates.lua
]]
local H = dofile(".github/scripts/wow_addon_harness.lua")
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT

local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1 end
    print((cond and "  ok   " or "  FAIL ") .. msg)
end
local function DropOf(npcID, itemID)
    for _, d in ipairs(RT.npcDropDB[npcID] or {}) do if d.itemID == itemID then return d end end
end
local function Count(npcID, itemID)
    local d = DropOf(npcID, itemID)
    if not d then return -1 end
    local t, k = Fns.GetTryCountTypeAndKey(d)
    return WN:GetTryCount(t, k) or 0
end
local function Trackable(npcID, diff)
    local out = {}
    for _, d in ipairs((Fns.FilterDropsByDifficulty(RT.npcDropDB[npcID], diff))) do out[d.itemID] = true end
    return out
end

print("phase 1: a gate on one drop does not hide its neighbours")
local t = Trackable(36597, 3)
check(t[142098] and not t[142099] and not t[50818], "Lich King 10N: the Normal pet, not the Heroic pet or the 25H mount")
t = Trackable(36597, 6)
check(t[142099] and t[50818] and not t[142098], "Lich King 25H: the Heroic pet and the mount, not the Normal pet")
t = Trackable(241526, 15)
check(t[236960] and not t[235626], "Gallywix Heroic: A.S.M.R. counts, the Mythic mount does not")
t = Trackable(241526, 16)
check(t[236960] and t[235626], "Gallywix Mythic: both count")
t = Trackable(43873, 2)
check(t[63040] and not t[133543], "Altairus Heroic: the drake counts, the timewalking mount does not")

print("phase 1b: a drop closed to this character is no attempt")
local world = stub.world
local function Mammoths() local m = Trackable(31125, 3) return tostring(m[43959]) .. "/" .. tostring(m[44083]) end
local function MammothSeeds()
    Fns.RebuildMergedStatisticSeedIndex()
    local out = {}
    for _, bucket in ipairs(RT.mergedStatSeedGroupList) do
        for _, d in ipairs(bucket.drops) do if d.itemID == 43959 or d.itemID == 44083 then out[d.itemID] = true end end
    end
    return tostring(out[43959]) .. "/" .. tostring(out[44083])
end
world.playerFaction = "Alliance"
check(Mammoths() == "true/nil" and MammothSeeds() == "true/nil", "Alliance: only its own mammoth counts and is seeded")
world.playerFaction = "Horde"
check(Mammoths() == "nil/true" and MammothSeeds() == "nil/true", "Horde: only its own mammoth counts and is seeded")
world.playerFaction = nil
check(Mammoths() == "true/true", "an unreadable faction counts normally")
world.playerFaction = "Alliance"
Fns.RebuildMergedStatisticSeedIndex()
check(not Trackable(52571, 15)[122304] and not Trackable(105503, 14)[143544], "a warrior gets neither class toy")
world.playerClass = { "Druid", "DRUID", 11 }
check(Trackable(52571, 15)[122304] and not Trackable(105503, 14)[143544], "a druid gets the druid toy only")
world.playerClass = { "Demon Hunter", "DEMONHUNTER", 12 }
check(Trackable(105503, 14)[143544] and not Trackable(52571, 15)[122304], "a demon hunter gets the demon hunter toy only")

print("phase 1c: a whitelist narrower than its label")
t = Trackable(150190, 8)
check(not t[168826] and not t[169385], "HK-8 in Mythic+: nothing to count")
t = Trackable(150190, 23)
check(t[168826] and t[169385], "HK-8 in Mythic: mount and pet")
do
    local inInstance, instanceType = world.inInstance, world.instanceType
    world.inInstance, world.instanceType = true, "scenario"
    t = Trackable(150190, nil)
    check(t[168826] and t[169385], "a megadungeon that reports no difficulty still counts")
    check(not Trackable(268956, nil)[275658], "a raid-only whitelist does not pass there")
    world.inInstance, world.instanceType = inInstance, instanceType
end
do
    local original = GetDifficultyInfo
    GetDifficultyInfo = function(id) return ({ [8] = "Mythic Keystone", [23] = "Mythic", [7] = "Looking For Raid" })[id] end
    local function Text(npcID, diff)
        local _, skipped = Fns.FilterDropsByDifficulty(RT.npcDropDB[npcID], diff)
        return skipped and table.concat({ Fns.DescribeDifficultyGate(skipped.drop, diff) }, " | ")
    end
    check(Text(150190, 8) == "Mythic | Mythic Keystone", "skip line names both difficulties: " .. tostring(Text(150190, 8)))
    check(type(Text(60410, 7)) == "string" and Text(60410, 7):find("Looking For Raid", 1, true), "a gate without a label has a text too")
    check(Fns.DescribeDifficultyGate({ dropDifficulty = { "10N", "25N" } }, 5) == "10N/25N", "a list of labels is written out")
    GetDifficultyInfo = original
end

print("phase 2: Gul'dan (two statistic-backed mounts, one toy without a statistic)")
local GULDAN, ENC, TOY, MOUNT = 105503, 1866, 143544, 137574
local STAT = DropOf(GULDAN, MOUNT).statisticIds and DropOf(GULDAN, MOUNT).statisticIds[1]
    or RT.npcDropDB[GULDAN].statisticIds[1]
local function Kill(kills, loot)
    stub.Reset()
    stub.world.inInstance, stub.world.instanceType, stub.world.difficultyID = true, "raid", 14
    stub.world.lootSlots, stub.world.lootSources = {}, {}
    stub.Advance(60)
    stub.Fire("ENCOUNTER_START", ENC, "Gul'dan", 14, 20)
    stub.Advance(60)
    stub.SetStatistic(STAT, kills)
    stub.Fire("ENCOUNTER_END", ENC, "Gul'dan", 14, 20, 1)
    stub.Advance(1)
    if loot then
        stub.world.lootSlots = { { hasItem = true, link = "|Hitem:2589::::::::::::::::|h[Linen Cloth]|h" } }
        stub.world.lootSources = { { ("Creature-0-0-0-0-%d-%012d"):format(GULDAN, kills), 1 } }
        stub.Fire("LOOT_READY", true)
        stub.Fire("LOOT_OPENED", true, false)
        stub.Advance(1)
        stub.Fire("LOOT_CLOSED")
    end
    stub.Advance(40)
end
stub.SetStatistic(STAT, 4)
Fns.SeedFromStatistics({ pruneOrphans = false })
stub.Advance(40)
local toy0, mount0 = Count(GULDAN, TOY), Count(GULDAN, MOUNT)
Kill(5, false)
check(Count(GULDAN, TOY) == toy0 + 1, ("kill without a loot window: toy +1 (%d -> %d)"):format(toy0, Count(GULDAN, TOY)))
check(Count(GULDAN, MOUNT) == mount0 + 1, ("the mount follows the statistic (%d -> %d)"):format(mount0, Count(GULDAN, MOUNT)))
Kill(6, true)
check(Count(GULDAN, TOY) == toy0 + 2, ("kill with a loot window: toy +1, once (got %d)"):format(Count(GULDAN, TOY)))
check(Count(GULDAN, MOUNT) == mount0 + 2, ("the mount is not also counted by loot (got %d)"):format(Count(GULDAN, MOUNT)))

print("phase 3: which npcs may be counted")
local E = RT.tryCounterNpcEligible
check(E[69983], "an egg with known contents makes its npc countable")
check(E[121818] or RT.npcDropDB[121818] == nil, "toy npcs are countable")
check(not E[15246] and not E[15310], "AQ40 trash stays off the npc lane")
check(not E[26550] and not E[45174], "pickpocket-only toys do not turn kills into attempts")
check(not E[157156], "a plain material row does not make its npc countable")
local toyNpc = 0
for npcID, drops in pairs(RT.npcDropDB) do
    if #drops == 1 and drops[1].type == "toy" and E[npcID] then toyNpc = toyNpc + 1 end
end
check(toyNpc > 200, "npcs that only drop a toy are countable (" .. toyNpc .. ")")

print("phase 4: covenant-limited drops")
local egg = DropOf(180042, 187181)
local active, readable = 1, true
C_Covenants = { GetActiveCovenantID = function() if not readable then error("no data") end return active end }
local function EggTracked() return #(Fns.FilterDropsByDifficulty({ egg }, nil)) == 1 end
check(egg and egg.covenantID == 4 and not EggTracked(), "a Kyrian cannot loot the Necrolord egg: no attempt")
active = 4
check(EggTracked(), "a Necrolord can")
active = stub.MarkSecret(1)
check(EggTracked(), "a secret covenant is unknown, not a mismatch")
stub.ClearSecrets(); readable = false
check(EggTracked(), "an unreadable covenant counts normally")
C_Covenants = nil

print("phase 5: player-added drops")
local BOSS = 52151  -- Bloodlord Mandokir: one built-in mount, no statistic
WN.db.global.trackDB = { custom = { npcs = {}, objects = {} } }
check(WN:AddCustomDrop("npc", BOSS, { type = "item", itemID = 999001, name = "Mine" }, { 7777 }), "custom drop accepted")
check(Fns.DropHasStatisticIds and Fns.DropHasStatisticIds(DropOf(BOSS, 999001)), "it carries its own statistic")
check(DropOf(BOSS, 68823) and not DropOf(BOSS, 68823).statisticIds and not RT.npcDropDB[BOSS].statisticIds,
    "the built-in mount of that boss stays loot-counted")
stub.world.instanceType = "party"
if Fns.IsMissOwnedByStatistics then
    check(Fns.IsMissOwnedByStatistics(DropOf(BOSS, 999001)) and not Fns.IsMissOwnedByStatistics(DropOf(BOSS, 68823)),
        "miss lane is chosen per drop")
else
    check(false, "miss lane is chosen per drop")
end

print("phase 6: a statistic that does not know the difficulty")
local YOGG, YOGG_ENC, HEAD, HEAD_STAT = 33288, 1143, 45693, 2869
local RAG, RAG_ENC, EGG, EGG_STAT = 52409, 1203, 69224, 5976
local pull = 100
local function Pull(npc, enc, stat, diff, total, loot)
    pull = pull + 1
    stub.Reset()
    stub.world.inInstance, stub.world.instanceType, stub.world.difficultyID = true, "raid", diff
    stub.world.lootSlots, stub.world.lootSources = {}, {}
    stub.Advance(60)
    stub.Fire("ENCOUNTER_START", enc, "Boss", diff, 20)
    stub.Advance(60)
    stub.SetStatistic(stat, total)
    stub.Fire("ENCOUNTER_END", enc, "Boss", diff, 20, 1)
    stub.Advance(1)
    if loot then
        stub.world.lootSlots = { { hasItem = true, link = "|Hitem:2589::::::::::::::::|h[Linen Cloth]|h" } }
        stub.world.lootSources = { { ("Creature-0-0-0-0-%d-%012d"):format(npc, pull), 1 } }
        stub.Fire("LOOT_READY", true)
        stub.Fire("LOOT_OPENED", true, false)
        stub.Advance(1)
        stub.Fire("LOOT_CLOSED")
    end
    stub.Advance(40)
end
stub.SetStatistic(HEAD_STAT, 3); stub.SetStatistic(EGG_STAT, 3)
Fns.SeedFromStatistics({ pruneOrphans = false })
stub.Advance(40)
for _, c in ipairs({
    { 14, 3, true, 1, "Ulduar Normal, looted, statistic silent" }, { 14, 3, false, 1, "Ulduar Normal, no loot window" },
    { 33, 3, true, 1, "Ulduar Timewalking" }, { 14, 4, true, 1, "the statistic rises after all: still once" },
    { 14, 5, false, 1, "the same without a loot window" },
}) do
    local before = Count(YOGG, HEAD)
    Pull(YOGG, YOGG_ENC, HEAD_STAT, c[1], c[2], c[3])
    check(Count(YOGG, HEAD) == before + c[4], ("%s: +%d (%d -> %d)"):format(c[5], c[4], before, Count(YOGG, HEAD)))
end
for _, c in ipairs({
    { 33, 3, true, 1, "Firelands Timewalking, statistic silent" }, { 14, 3, true, 0, "Firelands Normal stays with its statistic" },
    { 14, 4, true, 1, "and follows it" },
}) do
    local before = Count(RAG, EGG)
    Pull(RAG, RAG_ENC, EGG_STAT, c[1], c[2], c[3])
    check(Count(RAG, EGG) == before + c[4], ("%s: +%d (%d -> %d)"):format(c[5], c[4], before, Count(RAG, EGG)))
end
-- One session: the statistic counts a 25-player kill, then a kill it cannot see must still count.
for _, loot in ipairs({ true, false }) do
    local base = 20 + (loot and 1 or 2)
    Pull(YOGG, YOGG_ENC, HEAD_STAT, 4, base, false)
    local before = Count(YOGG, HEAD)
    Pull(YOGG, YOGG_ENC, HEAD_STAT, 14, base, loot)
    check(Count(YOGG, HEAD) == before + 1, ("Normal right after 25 player, loot %s: +1 (%d -> %d)"):format(
        tostring(loot), before, Count(YOGG, HEAD)))
end
do
    local options = WN.db.profile.notifications
    options.syncTryCountDownToStatistics = true
    local before = Count(YOGG, HEAD)
    Fns.SeedFromStatistics({ pruneOrphans = false })
    stub.Advance(40)
    check(Count(YOGG, HEAD) == before, "following the statistic down does not erase the kills it cannot see")
    -- Invincible: 40 kills in the statistics and one Timewarped cache, which no statistic counts.
    local LICH, INVINCIBLE = 36597, 50818
    local drop = DropOf(LICH, INVINCIBLE)
    local tcType, tryKey = Fns.GetTryCountTypeAndKey(drop)
    WN:SetTryCount(tcType, tryKey, 41)
    Fns.ApplyTryCountFromStatisticTotals(tcType, tryKey, 40, true, drop)
    check(WN:GetTryCount(tcType, tryKey) == 41, "nor the attempts of a container")
    local onyxian = DropOf(10184, 49636)
    tcType, tryKey = Fns.GetTryCountTypeAndKey(onyxian)
    WN:SetTryCount(tcType, tryKey, 41)
    Fns.ApplyTryCountFromStatisticTotals(tcType, tryKey, 40, true, onyxian)
    check(WN:GetTryCount(tcType, tryKey) == 40, "a drop with statistics only still follows them down")
    options.syncTryCountDownToStatistics = nil
end

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("all passed")
