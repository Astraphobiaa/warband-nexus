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
check(t[142099] and t[142098] and not t[50818], "Lich King 10N: both pets, not the 25H mount")
t = Trackable(241526, 15)
check(t[236960] and not t[235626], "Gallywix Heroic: A.S.M.R. counts, the Mythic mount does not")
t = Trackable(241526, 16)
check(t[236960] and t[235626], "Gallywix Mythic: both count")
t = Trackable(43873, 2)
check(t[63040] and not t[133543], "Altairus Heroic: the drake counts, the timewalking mount does not")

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

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("all passed")
