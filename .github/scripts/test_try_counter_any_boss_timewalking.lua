#!/usr/bin/env lua5.1
--[[
    Try Counter "drops from any boss at difficulty X" lane, driven through the REAL shipped files.

    Regression: Reins of the Infinite Timereaver (itemID 133543) is a random drop from every boss
    in Timewalking dungeons and raids (warcraft.wiki.gg/wiki/Reins_of_the_Infinite_Timereaver),
    but the counter only moved for some of them. Its sources were per-npc rows (Rarity import),
    and ENCOUNTER_END returned early for every boss without an encounterDB row, so a kill counted
    only when the player looted that exact boss corpse AND its npcID happened to be listed.
    No loot window, a multi-NPC encounter, or a dungeon added after the import: no attempt.

    What this pins down:
      * an unlisted Timewalking boss counts once on ENCOUNTER_END (difficulty 24 / 33)
      * each boss of a run counts, the previous boss's reseed mark does not swallow the next one
      * a non-Timewalking difficulty does not count
      * corpse loot + ENCOUNTER_END for one listed boss counts once, not twice
      * secret ENCOUNTER_END args fall back to the ENCOUNTER_START cache; BOSS_KILL does not re-count
      * a found mount on a listed boss is still detected and reports the right attempt number
      * a kill with a secret `success` still counts on the corpse-loot lane (old behaviour)
      * Reins looted but not learned (in the bags) stop the count and leave no reseed mark
      * a world boss outside any instance does not inherit the cached Timewalking difficulty

    Run from the repo root:  lua5.1 .github/scripts/test_try_counter_any_boss_timewalking.lua
]]

local H = dofile(".github/scripts/wow_addon_harness.lua")
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT

local failures, totalChecks = 0, 0
local function check(cond, msg)
    totalChecks = totalChecks + 1
    if cond then
        print("  ok   " .. msg)
    else
        failures = failures + 1
        print("  FAIL " .. msg)
    end
end
local function checkEq(got, want, msg)
    check(got == want, msg .. "  (got " .. tostring(got) .. ", want " .. tostring(want) .. ")")
end
local function chatHas(needle)
    for i = 1, #stub.chat do
        if tostring(stub.chat[i]):find(needle, 1, true) then return true end
    end
    return false
end

local TIMEREAVER = 133543
local LISTED_NPC = 639            -- Edwin VanCleef: one of the imported Timewalking rows
local UNLISTED_ENC_A = 990001     -- encounters with no encounterDB row and no listed npc
local UNLISTED_ENC_B = 990002
local UNLISTED_ENC_C = 990003
local LISTED_ENC = 990010         -- fake encounterID too, so only the npc row can match the corpse

local rule = nil
local rules = H.ns.CollectibleSourceDB and H.ns.CollectibleSourceDB.anyBossDifficultyDrops or {}
for i = 1, #rules do
    if rules[i].itemID == TIMEREAVER then rule = rules[i] end
end
local tcType, tryKey = "mount", TIMEREAVER
if rule then tcType, tryKey = Fns.GetTryCountTypeAndKey(rule) end
local function Count() return WN:GetTryCount(tcType, tryKey) or 0 end

local corpseSeq = 5000
local function CorpseGUID(npcID)
    corpseSeq = corpseSeq + 1
    return ("Creature-0-0-0-0-%d-%012d"):format(npcID, corpseSeq)
end

local function EnterInstance(instanceType)
    stub.Reset()
    stub.ClearSecrets()
    stub.world.inInstance = true
    stub.world.instanceType = instanceType or "party"
    stub.world.lootSlots = {}
    stub.world.lootSources = {}
    stub.world.isFishingLoot = false
end

--- Pull + kill. Moves the clock past every per-kill dedup window first.
local function Kill(encID, name, difficultyID, size)
    stub.Advance(30)
    stub.Fire("ENCOUNTER_START", encID, name, difficultyID, size or 5)
    stub.Advance(20)
    stub.Fire("ENCOUNTER_END", encID, name, difficultyID, size or 5, 1)
    stub.Advance(1)
end

local function LootCorpse(npcID, slots)
    stub.Advance(2)
    stub.world.lootSlots = slots or { { hasItem = true, link = "|Hitem:2000::::::::::::::::|h[Gear]|h" } }
    stub.world.lootSources = { { CorpseGUID(npcID), 1 } }
    stub.Fire("LOOT_READY", true)
    stub.Fire("LOOT_OPENED", true, false)
    stub.Advance(1)
    stub.Fire("LOOT_CLOSED")
    stub.Advance(15)   -- lootless fallback timers (4s / 10s) + announce flush
    stub.world.lootSlots = {}
    stub.world.lootSources = {}
end

-- ── [1] data + wiring ───────────────────────────────────────────────────────
print("\n[1] data and wiring")
check(rule ~= nil, "Timereaver is an anyBossDifficultyDrops row")
check(rule and rule.dropDifficulty == "Timewalking", "the row is scoped to Timewalking")
check(type(Fns.ProcessAnyBossDifficultyMiss) == "function", "the ENCOUNTER_END lane is bound")
check(RT.encounterDB[UNLISTED_ENC_A] == nil and RT.encounterDB[LISTED_ENC] == nil,
    "test encounters have no encounterDB row (the npc lane cannot resolve them)")
local npcRow = RT.npcDropDB[LISTED_NPC]
check(npcRow ~= nil and RT.tryCounterNpcEligible[LISTED_NPC], "the imported npc row is still loaded")
local twTrackable = npcRow and Fns.FilterDropsByDifficulty(npcRow, 24) or {}
local rowHasReins = false
for i = 1, #twTrackable do if twTrackable[i].itemID == TIMEREAVER then rowHasReins = true end end
check(rowHasReins, "the npc row still offers the mount at difficulty 24 (loot lane is live)")

-- ── [2] unlisted Timewalking bosses ─────────────────────────────────────────
print("\n[2] unlisted Timewalking dungeon bosses, no loot window")
EnterInstance("party")
local c0 = Count()
Kill(UNLISTED_ENC_A, "New Timewalking Boss A", 24)
checkEq(Count(), c0 + 1, "an unlisted boss counts once on ENCOUNTER_END in difficulty 24")
stub.Advance(30)
checkEq(Count(), c0 + 1, "no delayed fallback adds a second attempt")
Kill(UNLISTED_ENC_B, "New Timewalking Boss B", 24)
checkEq(Count(), c0 + 2, "the next boss of the run counts too (previous mark does not eat it)")

EnterInstance("raid")
local cRaid = Count()
Kill(UNLISTED_ENC_C, "New Timewalking Raid Boss", 33, 20)
checkEq(Count(), cRaid + 1, "a Timewalking raid boss (difficulty 33) counts once")

-- ── [3] non-Timewalking difficulties ────────────────────────────────────────
print("\n[3] non-Timewalking difficulties")
EnterInstance("party")
local cNon = Count()
Kill(UNLISTED_ENC_A, "Heroic Boss", 2)
checkEq(Count(), cNon, "a Heroic dungeon kill (difficulty 2) does not count")
Kill(UNLISTED_ENC_B, "Mythic Boss", 23)
checkEq(Count(), cNon, "a Mythic dungeon kill (difficulty 23) does not count")
EnterInstance("raid")
Kill(UNLISTED_ENC_C, "Normal Raid Boss", 14, 20)
checkEq(Count(), cNon, "a Normal raid kill (difficulty 14) does not count")

-- ── [4] listed boss: corpse loot + ENCOUNTER_END ────────────────────────────
print("\n[4] listed boss: ENCOUNTER_END + corpse loot is one attempt")
EnterInstance("party")
local cLoot = Count()
Kill(LISTED_ENC, "Edwin VanCleef", 24)
checkEq(Count(), cLoot + 1, "ENCOUNTER_END counted the kill")
LootCorpse(LISTED_NPC)
checkEq(Count(), cLoot + 1, "looting the same boss's corpse adds nothing")

-- ── [5] secret ENCOUNTER_END args, then BOSS_KILL for the same kill ─────────
print("\n[5] secret ENCOUNTER_END args")
EnterInstance("party")
local cSecret = Count()
stub.Advance(30)
stub.Fire("ENCOUNTER_START", UNLISTED_ENC_A, "Secret Boss", 24, 5)
stub.Advance(20)
stub.Fire("ENCOUNTER_END", stub.MarkSecret(987654), stub.MarkSecret("Secret Boss name"),
    stub.MarkSecret(987024), 5, 1)
stub.Advance(1)
checkEq(Count(), cSecret + 1, "secret encounterID/difficultyID fall back to the ENCOUNTER_START cache")
stub.Fire("BOSS_KILL", stub.MarkSecret(987655), stub.MarkSecret("Secret Boss name 2"))
stub.Advance(1)
checkEq(Count(), cSecret + 1, "BOSS_KILL for the same kill does not count it again")
stub.ClearSecrets()

-- ── [6] secret `success`: the lane never sees the kill, corpse loot still counts ─
print("\n[6] secret ENCOUNTER_END success, listed boss looted")
-- Past the owner window of the earlier kills, and a fresh run: no reseed mark left by an earlier
-- boss (a pending mark is the instance backstop that stops a late corpse loot re-counting a kill).
stub.Advance(400)
Fns.ConsumePendingStatReseed(tcType, tryKey)
EnterInstance("party")
local cSecretWin = Count()
stub.Fire("ENCOUNTER_START", LISTED_ENC, "Edwin VanCleef", 24, 5)
stub.Advance(20)
stub.Fire("ENCOUNTER_END", LISTED_ENC, "Edwin VanCleef", 24, 5, stub.MarkSecret({}))
stub.Advance(1)
checkEq(Count(), cSecretWin, "a secret success is not counted on ENCOUNTER_END (could be a wipe)")
LootCorpse(LISTED_NPC)
checkEq(Count(), cSecretWin + 1, "the corpse loot lane still counts that kill, as before the fix")
stub.ClearSecrets()

-- ── [7] the mount drops from a listed boss ──────────────────────────────────
print("\n[7] found on a listed boss")
EnterInstance("party")
Kill(LISTED_ENC, "Edwin VanCleef", 24)
local attempts = Count()
LootCorpse(LISTED_NPC, {
    { hasItem = true, link = "|Hitem:" .. TIMEREAVER .. "::::::::::::::::|h[Reins of the Infinite Timereaver]|h" },
})
check(chatHas("after " .. attempts .. " attempts"),
    "the find is announced with this kill as attempt " .. attempts .. " (not " .. (attempts + 1) .. ")")
checkEq(Count(), attempts, "the found kill is not also counted as a miss")
check(not Fns.IsDropAlreadyCounted(tcType, tryKey), "the find consumed this kill's reseed mark")

-- ── [8] Reins held in the bags, not learned yet ─────────────────────────────
print("\n[8] looted but not learned: later bosses do not count")
stub.world.bagCounts[TIMEREAVER] = 1
stub.Advance(60)   -- past the 45s same-kill latch, so only the bag check can stop it
EnterInstance("party")
local cHeld = Count()
Kill(UNLISTED_ENC_A, "New Timewalking Boss A", 24)
checkEq(Count(), cHeld, "an unlisted boss does not count while the Reins sit in the bags")
check(not Fns.IsDropAlreadyCounted(tcType, tryKey),
    "no reseed mark is set, so learning the mount later cannot announce the find twice")
Kill(LISTED_ENC, "Edwin VanCleef", 24)
LootCorpse(LISTED_NPC)
checkEq(Count(), cHeld, "a listed boss's corpse loot does not count either")
stub.world.bagCounts[TIMEREAVER] = nil
-- The find is latched while it was in the bags; the player un-marks it, so the lane counts again.
H.WN:ClearItemObtained(TIMEREAVER)

-- ── [9] world boss after a Timewalking kill, outside any instance ───────────
print("\n[9] world boss after a Timewalking kill")
EnterInstance("party")
local cWorld = Count()
Kill(UNLISTED_ENC_B, "New Timewalking Boss B", 24)
checkEq(Count(), cWorld + 1, "control: the Timewalking boss counts")
stub.world.inInstance = false
stub.world.instanceType = "none"
stub.Advance(60)   -- inside the 20 min ENCOUNTER_START cache, which still says difficulty 24
stub.Fire("BOSS_KILL", 990099, "Some World Boss")
stub.Advance(15)
checkEq(Count(), cWorld + 1, "a world boss routed through BOSS_KILL does not take a Timewalking attempt")

-- ── [10] errors ─────────────────────────────────────────────────────────────
print("\n[10] no errors raised")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
checkEq(#stub.errors, 0, "no errors from timers or event handlers")

print(string.format("\n%d checks, %d failed", totalChecks, failures))
os.exit(failures == 0 and 0 or 1)
