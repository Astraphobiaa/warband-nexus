--[[
    Timewalking is a difficulty of its own, not a kind of Heroic, and Story / Lorewalking bosses drop nothing.
    Expected values: Encounter Journal tables, client 12.1.7.71586.

    Run from the repo root:  luajit .github/scripts/test_try_counter_difficulty_types.lua
]]
local H = dofile(".github/scripts/wow_addon_harness.lua")
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT

local failures, total = 0, 0
local function check(got, want, msg)
    total = total + 1
    if got ~= want then
        failures = failures + 1
        print(("  FAIL %s  (got %s, want %s)"):format(msg, tostring(got), tostring(want)))
    end
end

-- [1] labels and gates
for _, id in ipairs({ 24, 33, 151, 257 }) do
    check(Fns.IsTimewalkingDifficulty(id), true, id .. " is Timewalking")
    check(Fns.DoesDifficultyMatch(id, "Timewalking"), true, id .. " passes a Timewalking gate")
    check(Fns.DoesDifficultyMatch(id, "Heroic/Timewalking"), true, id .. " passes the shared gate")
    for _, gate in ipairs({ "Heroic", "Normal", "Mythic", "LFR" }) do
        check(Fns.DoesDifficultyMatch(id, gate), false, id .. " is not " .. gate)
    end
end
check(Fns.DoesDifficultyMatch(2, "Heroic/Timewalking"), true, "Heroic passes the shared gate")
check(Fns.DoesDifficultyMatch(1, "Heroic/Timewalking"), false, "Normal does not pass the shared gate")
check(Fns.DoesDifficultyMatch(2, "Timewalking"), false, "Heroic is not Timewalking")
check(select(2, Fns.DescribeDifficultyGate({ dropDifficulty = "Mythic" }, 24)), "Timewalking", "chat names the real difficulty")
check(WN:GetDropDifficulty("item", 1), nil, "an unknown drop has no difficulty")

-- [2] dungeons and raids that exist in both forms: { npc, item, { difficulty = drops } }
local function Tracks(npcID, itemID, diff)
    for _, d in ipairs((Fns.FilterDropsByDifficulty(RT.npcDropDB[npcID], diff))) do
        if d.itemID == itemID then return true end
    end
    return false
end
for _, c in ipairs({
    { 24664, 35513, { [1] = false, [2] = true, [24] = true } },     -- Swift White Hawkstrider
    { 26693, 44151, { [1] = false, [2] = true, [24] = true } },     -- Blue Proto-Drake
    { 174062, 44151, { [1] = false, [2] = true, [24] = true } },    -- the same boss, Timewalking npc
    { 43214, 63043, { [1] = true, [2] = true, [24] = true } },      -- Vitreous Stone Drake
    { 43873, 63040, { [1] = true, [2] = true, [24] = true } },      -- Drake of the North Wind
    { 126983, 159842, { [1] = false, [2] = false, [23] = true, [8] = true, [24] = false } },  -- Freehold
    { 136160, 159921, { [2] = false, [23] = true, [24] = false } }, -- Kings' Rest
    { 52530, 71665, { [14] = true, [15] = true, [33] = true } },    -- Firelands
    { 23035, 32768, { [1] = false, [2] = true } },                  -- Raven Lord, no Timewalking version
}) do
    for diff, want in pairs(c[3]) do check(Tracks(c[1], c[2], diff), want, ("npc %d item %d @%d"):format(c[1], c[2], diff)) end
end

for _, c in ipairs({ { 218370, 224147, 14, 220 }, { 33288, 45693, 14, 241 }, { 233824, 246565, 17, 241 } }) do
    check(Tracks(c[1], c[2], c[3]), true, ("npc %d item %d drops @%d"):format(c[1], c[2], c[3]))
    check(Tracks(c[1], c[2], c[4]), false, ("npc %d drops nothing @%d (Story / Lorewalking)"):format(c[1], c[4]))
end

-- [3] whole kills
local function Count(npcID, itemID)
    for _, d in ipairs(RT.npcDropDB[npcID]) do
        if d.itemID == itemID then
            local t, k = Fns.GetTryCountTypeAndKey(d)
            return WN:GetTryCount(t, k) or 0
        end
    end
end
local function Kill(encounterID, name, diff, size, instanceType)
    stub.Reset() stub.ClearSecrets()
    stub.world.inInstance, stub.world.instanceType = true, instanceType
    stub.world.difficultyID = diff
    stub.world.lootSlots, stub.world.lootSources = {}, {}
    stub.Advance(60)
    stub.Fire("ENCOUNTER_START", encounterID, name, diff, size)
    stub.Advance(30)
    stub.Fire("ENCOUNTER_END", encounterID, name, diff, size, 1)
    stub.Advance(60)
end
local function Rises(npcID, itemID, ...)
    local before = Count(npcID, itemID)
    Kill(...)
    return Count(npcID, itemID) - before
end
check(Rises(24664, 35513, 1894, "Kael'thas", 2, 5, "party"), 1, "Kael'thas Heroic counts once")
check(Rises(24664, 35513, 1894, "Kael'thas", 24, 5, "party"), 1, "Kael'thas Timewalking counts once")
check(Rises(24664, 35513, 1894, "Kael'thas", 1, 5, "party"), 0, "Kael'thas Normal does not count")
check(Rises(218370, 224147, 2922, "Queen Ansurek", 220, 1, "raid"), 0, "Queen Ansurek Story does not count")
check(Rises(33288, 45693, 1143, "Yogg-Saron", 241, 1, "raid"), 0, "Yogg-Saron Lorewalking does not count")

print(("%d checks, %d failed"):format(total, failures))
os.exit(failures == 0 and 0 or 1)
