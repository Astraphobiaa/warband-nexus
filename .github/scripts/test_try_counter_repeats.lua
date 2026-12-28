#!/usr/bin/env lua5.1
--[[
    The same thing again: many boxes of one kind in a row, a rare around its reset, a raid boss killed twice
    in one week, a character that changed realm. Driven through the real shipped files.
    Run from the repo root:  luajit .github/scripts/test_try_counter_repeats.lua
]]
local UNITS = {}
local instance = { "World", "none", 0, "", 0, 0, false, 0, 0, 0 }
local realDofile = dofile
dofile = function(p)
    local r = realDofile(p)
    if p:match("wow_stub%.lua$") then
        local orig = _G.UnitGUID
        _G.UnitGUID = function(u) return UNITS[u] or orig(u) end
        _G.UnitIsDead = function() return false end
        _G.GetInstanceInfo = function() return unpack(instance) end
    end
    return r
end
local H = dofile(".github/scripts/wow_addon_harness.lua")
dofile = realDofile
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
local world, db = stub.world, WN.db.global

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg
        .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end
local seq = 0
local function Guid(id, kind)
    seq = seq + 1
    return ("%s-0-0-0-0-%d-%012d"):format(kind or "Creature", id, seq)
end
local function CountOf(drop)
    local t, k = Fns.GetTryCountTypeAndKey(drop)
    return WN:GetTryCount(t, k) or 0
end
local function Raised(drop, fn)
    local before = CountOf(drop)
    fn()
    return CountOf(drop) - before
end
local function Link(itemID) return "|cffffffff|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h|r" end
local function Loot(guids, mode, fromItem)
    world.lootSlots, world.lootSources = {}, {}
    for i = 1, #guids do
        world.lootSlots[i] = { hasItem = true, link = Link(2589) }
        world.lootSources[i] = { guids[i], 1 }
    end
    stub.Fire("LOOT_READY", true)
    if mode ~= "closed" then stub.Fire("LOOT_OPENED", true, fromItem or false) stub.Advance(0.05) end
    stub.Fire("LOOT_CLOSED")
    world.lootSlots, world.lootSources = {}, {}
end
local function Quiet(n) stub.Advance(n or 400) end

print("[1] many boxes of one kind")
local BOX = 39883
local boxDrop = (RT.containerDropDB[BOX].drops or RT.containerDropDB[BOX])[1]
local locked = false
local held, stackGuid = 0, "Item-1-0-0000000000000001"
C_Container.GetContainerItemID = function(_, s) return s == 1 and held > 0 and BOX or nil end
C_Container.GetContainerItemInfo = function(_, s) return s == 1 and held > 0 and { itemID = BOX, isLocked = locked } or nil end
C_Item.GetItemLocation = function(guid) return guid == stackGuid and held > 0 and { guid = guid } or nil end
C_Item.GetStackCount = function() return held end
local function Hold(n) held = n world.bagCounts[BOX] = n end
local function Chat(itemID, n)
    stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(itemID) .. (n and "x" .. n or "") .. ".", "Tester")
end
local function Open(mode, answer)
    locked = true
    stub.Fire("ITEM_LOCK_CHANGED", 0, 1)
    stub.Advance(answer)
    if mode == "window" then Loot({ stackGuid }, nil, true) elseif mode == "fast" then Loot({ stackGuid }, "closed") end
    Hold(held - 1)
    Chat(6303)
    locked = false
    stub.Fire("ITEM_LOCK_CHANGED", 0, 1)
end
for _, mode in ipairs({ "window", "fast", "silent" }) do
    for _, gap in ipairs({ 0.4, 1.1, 3, 8 }) do
        for _, answer in ipairs({ 0.1, 0.35 }) do
            Quiet() Hold(20)
            check(Raised(boxDrop, function()
                for _ = 1, 20 do Open(mode, answer) stub.Advance(gap) end
                stub.Advance(10)
            end), 20, ("20 boxes, %s, one every %.1f s, answer after %.2f s"):format(mode, gap, answer))
        end
    end
end
for _, lineFirst in ipairs({ true, false }) do
    for _, n in ipairs({ 1, 3 }) do
        Quiet() Hold(2)
        check(Raised(boxDrop, function()
            locked = true stub.Fire("ITEM_LOCK_CHANGED", 0, 1) stub.Advance(0.7) locked = false
            Hold(held - 1)
            if lineFirst then Chat(BOX, n > 1 and n) stub.Advance(0.1) Hold(held + n)
            else Hold(held + n) stub.Advance(0.1) Chat(BOX, n > 1 and n) end
            stub.Advance(10)
        end), 1, ("%d more come in while one is opened, line %s the bags"):format(n, lineFirst and "before" or "after"))
    end
end
for _, gainAt in ipairs({ 0.02, 0.2 }) do
    Quiet() Hold(2)
    check(Raised(boxDrop, function()
        locked = true stub.Fire("ITEM_LOCK_CHANGED", 0, 1) locked = false
        stub.Advance(gainAt) Hold(held + 1) Chat(BOX)
        stub.Advance(0.25) Hold(held - 1) stub.Advance(10)
    end), 1, ("another box comes in %.2f s after the use, before the server answers it"):format(gainAt))
end
Quiet() Hold(2)
check(Raised(boxDrop, function()
    locked = true stub.Fire("ITEM_LOCK_CHANGED", 0, 1) locked = false stub.Fire("ITEM_LOCK_CHANGED", 0, 1)
    stub.Advance(0.6) Chat(BOX) stub.Advance(0.1) Hold(3) stub.Advance(10)
end), 0, "one moved, another comes in and its line is first")
do -- the first box of a kind this session goes away unopened, the second is opened on a slow server
    local OTHER = 44751
    local otherDrop = (RT.containerDropDB[OTHER].drops or RT.containerDropDB[OTHER])[1]
    local realID = C_Container.GetContainerItemID
    C_Container.GetContainerItemID = function() return OTHER end
    local function Touch() stub.Fire("ITEM_LOCK_CHANGED", 0, 1) end
    Hold(0) world.bagCounts[OTHER] = 3
    Touch() stub.Advance(5) world.bagCounts[OTHER] = 2 stub.Advance(5)
    check(Raised(otherDrop, function()
        Touch() stub.Advance(1.7) world.bagCounts[OTHER] = 1 stub.Advance(10)
    end), 1, "a slow open after another box of the kind was given away")
    C_Container.GetContainerItemID = realID
end
Quiet() Hold(1)
check(Raised(boxDrop, function() Chat(BOX) stub.Advance(0.1) Hold(2) stub.Advance(10) end), 0, "a box only gained")

print("[2] a rare around its reset")
world.mapID = 1527
local RARE, QUEST = 152182, 55811
local rareDrop = RT.npcDropDB[RARE][1]
C_QuestLog.GetAllCompletedQuestIDs = function() return { 1 } end
local function Flag(v) stub.SetQuestCompleted(QUEST, v) stub.Fire("QUEST_LOG_UPDATE") stub.Advance(6) end
local function Target(guid) UNITS.target = guid stub.Fire("PLAYER_TARGET_CHANGED") end
local function Login(untilDaily, untilWeekly)
    Target(nil)
    world.secondsUntilDailyReset, world.secondsUntilWeeklyReset = untilDaily, untilWeekly
    for _, name in ipairs({ "lockoutAttempted", "lockoutUsedAt", "lockoutCountedUnflagged", "lockoutLootTouched" }) do wipe(RT[name]) end
    wipe(Fns.GetLockoutUsedStore())
    stub.SetQuestCompleted(QUEST, false) Fns.SyncLockoutState() Quiet()
end
Login(1000, 300000)
check(Raised(rareDrop, function()
    Target(Guid(RARE)) Flag(true) stub.Advance(90)
    world.secondsUntilDailyReset = 86400 stub.Advance(600)
    Flag(false) Flag(true) stub.Advance(120)
end), 1, "a weekly flag that drops out after a daily reset, corpse still targeted")
Login(1000, 300000)
check(Raised(rareDrop, function()
    local corpse = Guid(RARE)
    Target(corpse) Flag(true) Loot({ corpse }) Target(nil) stub.Advance(90)
    world.secondsUntilDailyReset = 86400 stub.Advance(600)
    Flag(false) Flag(true) stub.Advance(120)
end), 1, "the same, already looted and no target")
Login(1000, 300000)
check(Raised(rareDrop, function()
    Target(Guid(RARE)) Flag(true) stub.Advance(90) Target(nil)
    world.secondsUntilDailyReset = 86400 stub.Advance(600)
    Flag(false) Flag(true)
    local again = Guid(RARE)
    Target(again) stub.Advance(20) Loot({ again }) stub.Advance(5)
end), 1, "the same, then the locked rare is killed and looted again")
Login(405, 300000)
check(Raised(rareDrop, function()
    stub.Advance(6) world.secondsUntilDailyReset = 86400 stub.Advance(6)
    Target(Guid(RARE)) Flag(true) stub.Advance(90) Target(nil)
    Flag(false) Target(Guid(RARE)) Flag(true) stub.Advance(120)
end), 1, "killed seconds after a reset, then the flag drops out beside a second one")
Login(1000, 300000)
local first, second = Guid(RARE), Guid(RARE)
check(Raised(rareDrop, function()
    stub.Advance(575) Target(first) Flag(true)
    world.secondsUntilDailyReset = 86400 stub.Advance(20)
    stub.SetQuestCompleted(QUEST, false) stub.Advance(40)
    stub.Fire("QUEST_LOG_UPDATE") stub.Advance(6)
    Target(second) Flag(true) stub.Advance(120)
end), 2, "killed just before and just after the reset, neither looted")
check(Raised(rareDrop, function() Loot({ first }) stub.Advance(5) Loot({ second }) stub.Advance(5) end), 0,
    "and looting both later adds nothing")
Login(40000, 300000)
WN.db.char.tryCounterLockoutSince = GetServerTime() - 700000
check(Raised(rareDrop, function()
    stub.SetQuestCompleted(QUEST, false) Fns.SyncLockoutState() stub.Advance(20)
    Flag(true) stub.Advance(300) Loot({ Guid(RARE) }) stub.Advance(5)
end), 1, "an untargeted kill right after the login, looted five minutes later")

print("[3] a raid boss killed again in one week")
C_MountJournal.GetMountFromItem = function() return nil end
C_MountJournal.GetMountInfoByID = function() return nil end
world.inInstance, world.instanceType = true, "raid"
local ENC, ONY = 1084, 10184
local ony
for _, d in ipairs(RT.npcDropDB[ONY]) do if d.itemID == 49636 then ony = d end end
instance = { "Raid", "raid", 4, "", 25, 0, false, 249, 25, 0 }
local looted, asked = false, nil
C_RaidLocks = { IsEncounterComplete = function(map, enc, diff) asked = map .. "/" .. enc .. "/" .. diff return looted end }
local stat = Fns.ResolveMergedStatisticIdsForDrop(ony)[1]
local kills = 5
local function Seed()
    Fns.InvalidateMergedStatisticSeedIndex() Fns.EnsureMergedStatisticSeedIndex()
    Fns.SeedFromStatistics({}) stub.Advance(40)
end
stub.SetStatistic(stat, kills) Seed()
local function Kill()
    stub.Fire("ENCOUNTER_START", ENC, "Onyxia", 4, 25) stub.Advance(30)
    kills = kills + 1 stub.SetStatistic(stat, kills)
    stub.Fire("ENCOUNTER_END", ENC, "Onyxia", 4, 25, 1) stub.Advance(20)
    stub.Fire("CRITERIA_UPDATE") stub.Advance(60)
end
check(CountOf(ony), 5, "control: the count is the statistic")
check(Raised(ony, Kill), 1, "control: the first kill of the week")
check(asked, "249/1084/4", "the lock is asked with map, encounter and difficulty")
looted = true
check(Raised(ony, Kill), 0, "the second kill has no loot and is no attempt")
check(Raised(ony, Kill), 0, "nor the third")
check(Raised(ony, function() Seed() end), 0, "nor at the next login")
local HIDDEN = {} stub.MarkSecret(HIDDEN)
for _, order in ipairs({ "alone", "before", "after" }) do
    check(Raised(ony, function()
        stub.Fire("ENCOUNTER_START", ENC, "Onyxia", 4, 25) stub.Advance(30)
        kills = kills + 1 stub.SetStatistic(stat, kills)
        if order == "before" then stub.Fire("BOSS_KILL", ENC, "Onyxia") end
        stub.Fire("ENCOUNTER_END", ENC, "Onyxia", 4, 25, HIDDEN)
        if order == "after" then stub.Fire("BOSS_KILL", ENC, "Onyxia") end
        stub.Advance(20) stub.Fire("CRITERIA_UPDATE") stub.Advance(60)
    end), 0, "nor one with a hidden result, BOSS_KILL " .. order)
end
looted = false
check(Raised(ony, Kill), 1, "the first kill of the next week counts again")
check(Raised(ony, function() Seed() end), 0, "once")

print("[4] a character that changed realm")
local _, CLASS = UnitClass("player")
local ME, OLD = "Player-2000-0000AAAA", "Player-1000-0000BBBB"
Fns.StatisticSnapshotStorageKey = function() return ME end
local buckets = {}
for _, b in ipairs(RT.mergedStatSeedGroupList) do
    if not RT.lootOwnedStatItems[b.drops[1].itemID] and #buckets < 4 and b.tryKey ~= ony.itemID then
        buckets[#buckets + 1] = b
    end
end
local onyType, onyKey = Fns.GetTryCountTypeAndKey(ony)
local function Transfer(name, class, key, values)
    stub.ClearStatistics()
    WN.db.char.tryCounterRepeatKills = nil
    local old = { [onyKey] = 40 }
    stub.SetStatistic(stat, values and values[1] or 40)
    for i = 1, 3 do old[buckets[i].tryKey] = 10 + i stub.SetStatistic(buckets[i].statIds[1], values and values[2] or 10 + i) end
    db.statisticSnapshots = { [key] = old }
    db.characters[key] = { name = name, classFile = class }
    WN:SetTryCount(onyType, onyKey, 0)
    Seed()
    db.characters[key] = nil
    return CountOf(ony)
end
local NAME = UnitName("player")
check(Transfer(NAME, CLASS, OLD), 40, "same name on a new realm: the kills are its own")
check(Transfer("Renamed", CLASS, OLD), 40, "renamed as well")
check(Transfer(NAME, CLASS, OLD, { 41 }), 41, "one kill made since")
check(Transfer(NAME, "OTHER", OLD), 80, "another class is another character")
check(Transfer(NAME, CLASS, "Player-2000-0000BBBB"), 80, "so is one of the same realm")
check(Transfer(NAME, CLASS, OLD, { 45, 90 }), 85, "and one with other kills")
check(Transfer(NAME, CLASS, OLD, { 30 }), 70, "and one with fewer")

db.statisticSnapshots = { [ME] = { [onyKey] = 41 }, [OLD] = { [onyKey] = 41 } }
db.characters[OLD] = { name = NAME, classFile = CLASS }
Seed()
check(db.statisticSnapshots[OLD] ~= nil, true, "one boss with the same kills proves nothing: the namesake keeps its row")
db.statisticSnapshots = { [ME] = { [onyKey] = 41 }, [OLD] = { [onyKey] = 40 } }
for i = 1, 3 do db.statisticSnapshots[ME][buckets[i].tryKey], db.statisticSnapshots[OLD][buckets[i].tryKey] = 12, 12 end
db.characters[OLD] = { name = NAME, classFile = CLASS }
Seed()
check(db.statisticSnapshots[OLD], nil, "a pair that was stored before this check existed is cleaned up")
db.characters[OLD] = nil

print("[5] no errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
check(#stub.errors, 0, "no runtime errors")
print(("%d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
