#!/usr/bin/env lua5.1
--[[
    Full review of the Try Counter lanes, 2026-12-27: one check per defect it found, driven through the
    real shipped files. Lines marked "control", and the counts beside a defect, held before it too.
    Run from the repo root:  luajit .github/scripts/test_try_counter_audit_2026_12.lua
]]
local UNITS, DEAD, HOOKS = {}, {}, {}
local realDofile = dofile
dofile = function(p)
    local r = realDofile(p)
    if p:match("wow_stub%.lua$") then
        local orig = _G.UnitGUID
        _G.UnitGUID = function(u) return UNITS[u] or orig(u) end
        _G.UnitIsDead = function(u) return DEAD[u] == true end
        _G.hooksecurefunc = function(a, b, c) if c then HOOKS[b] = c else HOOKS[a] = b end end
        _G.DeleteCursorItem = function() end
        C_Item.DeleteItem = function() end
        C_Item.GetItemIDByGUID = function(guid) return tonumber(guid:match("%d+$")) end
    end
    return r
end
local H = dofile(".github/scripts/wow_addon_harness.lua")
dofile = realDofile
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
local world, V = stub.world, RT.vars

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
local function Link(itemID) return "|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h" end
---mode "closed" = fast auto-loot, LOOT_OPENED never fires.
local function Loot(guids, mode, fromItem, itemID)
    world.lootSlots, world.lootSources = {}, {}
    for i = 1, math.max(1, #guids) do
        world.lootSlots[i] = { hasItem = true, link = Link(itemID or 2589) }
        if guids[i] then world.lootSources[i] = { guids[i], 1 } end
    end
    stub.Fire("LOOT_READY", true)
    if mode ~= "closed" then stub.Fire("LOOT_OPENED", true, fromItem or false) stub.Advance(0.05) end
    stub.Fire("LOOT_CLOSED")
    stub.Advance(1)
    world.lootSlots, world.lootSources = {}, {}
end
local function Raised(drop, fn)
    local before = CountOf(drop)
    fn()
    return CountOf(drop) - before
end
local function Quiet() stub.Advance(400) end

print("[1] corpses")
world.mapID = 1527
local RARE = 137202
local rareDrop = RT.npcDropDB[RARE][1]
local living = Guid(RARE)
UNITS.target, DEAD.target = living, false
stub.Fire("PLAYER_TARGET_CHANGED") stub.Advance(1)
check(Raised(rareDrop, function() Loot({ "Item-0-0-9" }) end), 0, "a bag item opened beside a living rare")
Quiet()
stub.Fire("PLAYER_TARGET_CHANGED") stub.Advance(1)
check(Raised(rareDrop, function() Loot({}) end), 0, "a window without a source beside a living rare")
DEAD.target = true
Quiet()
check(Raised(rareDrop, function() Loot({ living }) end), 1, "the real kill of that rare counts")
UNITS.target, DEAD.target = nil, nil
for _, mode in ipairs({ "opened", "closed" }) do
    Quiet()
    local a, b = Guid(RARE), Guid(RARE)
    check(Raised(rareDrop, function() Loot({ a }, mode) end), 1, mode .. ": first corpse")
    check(Raised(rareDrop, function() Loot({ a, b }, mode) end), 1, mode .. ": its leftovers beside a fresh corpse")
end
Quiet()
do
    local a, b = Guid(RARE), Guid(RARE)
    Loot({ a })
    for guid in pairs(RT.processedGUIDs) do RT.processedGUIDs[guid] = nil end -- /reload: only the ledger is left
    stub.Advance(20)
    check(Raised(rareDrop, function() Loot({ a, b }) end), 1, "after a /reload the old corpse is not paid twice")
end

print("[2] zone drops need a corpse")
Quiet()
world.mapID = 25
local zone = RT.zoneDropDB[25]
local zoneDrop = (zone.drops or zone)[1]
check(Raised(zoneDrop, function() Loot({ Guid(990001) }) end), 1, "control: a corpse")
Quiet()
check(Raised(zoneDrop, function() for _ = 1, 3 do Loot({}) stub.Advance(3) end end), 0, "windows without a source")
check(Raised(zoneDrop, function() Loot({ "Item-0-0-1" }) end), 0, "an item from the bags")
UNITS.target, DEAD.target = Guid(990001), true
check(Raised(zoneDrop, function() Loot({}) stub.Advance(3) Loot({}) end), 1,
    "no source but a dead target: one attempt, also when reopened")
UNITS.target, DEAD.target = nil, nil

print("[3] lockout quests")
world.mapID = 1527
local MAW, MAWQ = 174861, 63433
local mawDrop = RT.npcDropDB[MAW][1]
stub.SetQuestCompleted(MAWQ, false) Fns.SyncLockoutState() Quiet()
check(Raised(mawDrop, function()
    UNITS.target = Guid(MAW) stub.Fire("PLAYER_TARGET_CHANGED")
    stub.SetQuestCompleted(MAWQ, true) stub.Fire("QUEST_LOG_UPDATE") stub.Advance(55)
    world.lootSlots = { { hasItem = true, link = Link(2589) } }
    world.lootSources = { { Guid(990001), 1 } }
    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", false, false) stub.Advance(12)
    stub.Fire("LOOT_CLOSED") world.lootSlots, world.lootSources = {}, {}
    UNITS.target = nil stub.Fire("PLAYER_TARGET_CHANGED")
    for _ = 1, 4 do stub.Advance(60) end
end), 1, "a trash window open when the fallback asks only delays it")

local DUNE, DUNEQ = 152182, 55811
local duneDrop = RT.npcDropDB[DUNE][1]
local function Flag(v) stub.SetQuestCompleted(DUNEQ, v) stub.Fire("QUEST_LOG_UPDATE") stub.Advance(2) end
world.secondsUntilDailyReset, world.secondsUntilWeeklyReset = 50000, 90000
stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState() Quiet()
Flag(true)
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) end), 1, "control: first kill of the day")
Quiet() Flag(false)
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) end), 0, "a second corpse while the flag is dropped")
stub.SetQuestCompleted(DUNEQ, false)
Fns.OnAutoTryCounterSwitched(false) Fns.OnAutoTryCounterSwitched(true)
check(RT.lockoutAttempted[DUNEQ], true, "switching the counter off and on keeps the day used")
RT.lockoutAttempted[DUNEQ] = nil
stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState() stub.Advance(20)
Flag(true) Quiet()
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) end), 0, "a flag that loads late after the login is an old kill")

world.secondsUntilDailyReset = 86400
stub.Advance(50000) stub.SetQuestCompleted(DUNEQ, false) stub.Advance(86400)
stub.SetQuestCompleted(DUNEQ, true)
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) end), 1, "and the next day is a new period without any quest event")
stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState() stub.Advance(20)
Flag(true)
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) end), 1, "an untargeted kill right after the login counts")

-- A weekly quest after a daily reset: only "no quest at all" tells the dropout from a new period.
world.secondsUntilDailyReset, world.secondsUntilWeeklyReset = 3000, 300000
stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState() stub.Advance(100)
Flag(true) Loot({ Guid(DUNE) })
world.secondsUntilDailyReset = 86400 stub.Advance(3200)
local realAll = C_QuestLog.GetAllCompletedQuestIDs
C_QuestLog.GetAllCompletedQuestIDs = function() return {} end
check(Raised(duneDrop, function()
    Flag(false)
    UNITS.target = Guid(DUNE) stub.Fire("PLAYER_TARGET_CHANGED")
    C_QuestLog.GetAllCompletedQuestIDs = function() return { 1 } end -- all flags come back together
    Flag(true) stub.Advance(120)
    UNITS.target = nil stub.Fire("PLAYER_TARGET_CHANGED")
end), 0, "every quest gone for a moment is no new week")
Flag(false)
check(Raised(duneDrop, function() Flag(true) Loot({ Guid(DUNE) }) end), 1, "one quest gone is")
C_QuestLog.GetAllCompletedQuestIDs = realAll

-- A /reload with the corpse still targeted: the flag loads seconds later and is no second kill.
---Forget the session the way a /reload does; the saved attempts stay.
local function Reload(late)
    for _, name in ipairs({ "lockoutAttempted", "lockoutUsedAt", "lockoutCountedUnflagged", "lockoutLootTouched" }) do
        wipe(RT[name])
    end
    V.lastTryCountSourceKey, V.lastTryCountLootSourceGUID = nil, nil
    stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState()
    stub.Advance(late) Flag(true) stub.Advance(120)
end
local function NewDay()
    UNITS.target = nil stub.Fire("PLAYER_TARGET_CHANGED")
    world.secondsUntilDailyReset, world.secondsUntilWeeklyReset = 50000, 90000
    wipe(Fns.GetLockoutUsedStore()) wipe(RT.lockoutUsedAt)
    stub.SetQuestCompleted(DUNEQ, false) Fns.SyncLockoutState() Quiet()
    UNITS.target = Guid(DUNE) stub.Fire("PLAYER_TARGET_CHANGED")
end
NewDay()
check(Raised(duneDrop, function() Flag(true) Loot({ Guid(DUNE) }) Reload(9) end), 1, "looted, /reload, late flag: one attempt")
NewDay()
check(Raised(duneDrop, function() Flag(true) stub.Advance(90) Reload(9) Reload(9) end), 1, "counted without loot, two reloads: one attempt")
NewDay()
check(Raised(duneDrop, function() Loot({ Guid(DUNE) }) Reload(5) end), 1, "/reload before the flag came: one attempt")
NewDay()
Fns.GetLockoutUsedStore()[DUNEQ] = { at = GetServerTime() - 86400, flagged = true }
check(Raised(duneDrop, function() Reload(9) end), 1, "an attempt saved yesterday does not block today")

-- The flag is gone at the moment the fallback asks.
NewDay()
check(Raised(duneDrop, function()
    Flag(true) stub.Advance(54) stub.SetQuestCompleted(DUNEQ, false) stub.Advance(10)
    Flag(true) stub.Advance(60)
end), 1, "a dropout while the kill waits for its count only delays it")

-- Minutes after a reset the used period is already the new one.
NewDay()
world.secondsUntilDailyReset = 86300 Fns.SyncLockoutState() Quiet(70)
check(Raised(duneDrop, function()
    Flag(true) stub.Advance(90) Flag(false) Flag(true) stub.Advance(90)
end), 1, "a dropout minutes after the reset does not reopen the new day")
UNITS.target = nil stub.Fire("PLAYER_TARGET_CHANGED")

print("[4] boxes")
local BOX = 39883
local boxDrop = (RT.containerDropDB[BOX].drops or RT.containerDropDB[BOX])[1]
local slots = {}
C_Container.GetContainerItemID = function(_, s) return slots[s] end
C_Container.GetContainerItemInfo = function(_, s) return slots[s] and { itemID = slots[s], isLocked = true } or nil end
local function Hold(n) world.bagCounts[BOX] = n slots[1] = n > 0 and BOX or nil end
local function Touch(slot) stub.Fire("ITEM_LOCK_CHANGED", 0, slot or 1) end
local function Chat(itemID) stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(itemID), "Tester") end
local function Money() stub.Fire("CHAT_MSG_MONEY", "You loot 5 Copper") end
local function Box(msg, want, fn)
    Quiet() Hold(1)
    check(Raised(boxDrop, function() fn() stub.Advance(6) end), want, msg)
end
Box("full bags: the same box opened three times", 1, function()
    for _ = 1, 3 do Touch() Loot({ "Item-1-0-0000000000000001" }, nil, true) Touch() stub.Advance(5) end
end)
Box("a second box of the kind counts", 1, function()
    Touch() Loot({ "Item-1-0-0000000000000002" }, nil, true) Hold(0)
end)
Box("slow server, no window", 1, function() Touch() stub.Advance(1) Hold(0) Chat(6303) end)
Box("slow server, fast auto-loot", 1, function()
    Touch() stub.Advance(1) Loot({ "Item-1-0-0000000000000003" }, "closed") Hold(0) Chat(6303)
end)
Box("moved, then an unrelated gold line", 0, function() Touch() stub.Advance(0.3) Money() end)
Box("moved, then an unrelated loot line", 0, function() Touch() stub.Advance(0.3) Chat(6303) end)
Box("deleted", 0, function() Touch() stub.Advance(0.3) HOOKS.DeleteCursorItem() Hold(0) end)
Box("deleted by item GUID", 0, function() Touch() stub.Advance(0.3) HOOKS.DeleteItem("Item-1-0-" .. BOX) Hold(0) end)
Box("moved, then banked", 0, function()
    Touch() stub.Advance(0.3)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 5) Touch() Hold(0) stub.Advance(1)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 5)
end)
Box("opened, then a merchant right after", 1, function()
    Touch() stub.Advance(0.2) Hold(0) stub.Advance(0.1)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 5) stub.Advance(1)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 5)
end)
Box("opened, merchant window before the server answers", 1, function()
    Touch() stub.Advance(0.1)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 5) stub.Advance(0.1) Hold(0) stub.Advance(1)
    stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 5)
end)
Box("opened, then junk deleted", 1, function()
    Touch() stub.Advance(0.1) slots[3] = 2589 Touch(3) HOOKS.DeleteCursorItem() slots[3] = nil
    stub.Advance(0.1) Hold(0)
end)
Box("full bags: two boxes opened in turns", 2, function()
    Hold(2)
    for _ = 1, 2 do
        for i = 4, 5 do Touch() Loot({ "Item-1-0-000000000000000" .. i }, nil, true) Touch() stub.Advance(5) end
    end
end)
Box("a stack filled up again holds a new box", 2, function()
    Hold(3) Touch() Loot({ "Item-1-0-0000000000000006" }, nil, true) Hold(2) stub.Advance(6)
    Hold(3) Touch() Loot({ "Item-1-0-0000000000000006" }, nil, true) Hold(2)
end)
Box("one of a stack opened, the rest deleted at once", 1, function()
    Hold(4) Touch() stub.Advance(0.2) Hold(3) Touch() stub.Advance(0.1)
    Touch() HOOKS.DeleteCursorItem() stub.Advance(0.2) Hold(0) Touch()
end)
Box("deleted, then a gold line", 0, function()
    Touch() stub.Advance(2.7) HOOKS.DeleteCursorItem() stub.Advance(0.25) Hold(0) Touch() stub.Advance(9) Money()
end)
Box("full bags, then reopened with fast auto-loot", 1, function()
    Touch() stub.Advance(0.4) Loot({ "Item-1-0-0000000000000007" }, nil, true) Touch() stub.Advance(7)
    Touch() stub.Advance(0.6) Loot({ "Item-1-0-0000000000000007" }, "closed") Hold(0) Touch() Chat(6303)
end)
Box("a stack deleted, another box opened right after", 1, function()
    Hold(3) Touch() stub.Advance(2.4) HOOKS.DeleteCursorItem() stub.Advance(0.2) Hold(1) Touch(2) stub.Advance(0.1)
    Touch() stub.Advance(0.3) Hold(0) Touch()
end)
Quiet()
world.mapID = 1527
Hold(1)
local boxBefore = CountOf(boxDrop)
check(Raised(rareDrop, function() Touch() stub.Advance(0.3) Loot({ Guid(RARE) }) end), 1, "a rare looted right after a box was moved")
stub.Advance(6)
check(CountOf(boxDrop) - boxBefore, 0, "and the box has no attempt")

local BOX2 = 44751
local box2Drop = (RT.containerDropDB[BOX2].drops or RT.containerDropDB[BOX2])[1]
Quiet() Hold(1) world.bagCounts[BOX2] = 1 slots[2] = BOX2
local firstBefore = CountOf(boxDrop)
check(Raised(box2Drop, function()
    Touch(1) stub.Advance(0.1) Touch(2) stub.Advance(0.1)
    Hold(0) Chat(boxDrop.itemID)
    world.bagCounts[BOX2] = 0 slots[2] = nil stub.Advance(6)
end), 1, "two kinds opened at once: the second has its attempt")
check(Fns.IsItemMarkedObtained(boxDrop.itemID), true, "and the find belongs to the first")
check(CountOf(boxDrop), firstBefore, "without a miss for it")

print("[5] fishing and world objects")
world.mapID = 895
local fish = RT.fishingDropDB[895][1]
local function Cast(target) stub.Fire("UNIT_SPELLCAST_SENT", "player", target, Guid(131474, "Cast"), 131474) stub.Advance(6) end
local function Catch(guid) world.isFishingLoot = true Loot({ guid }) world.isFishingLoot = false stub.Advance(2) end
local POOL = Guid(35591, "GameObject")
Quiet()
check(Raised(fish, function() Cast() Catch(POOL) Catch(POOL) end), 1, "full bags: one catch opened twice")
check(Raised(fish, function() Cast() Catch(POOL) end), 1, "the next cast at the same source counts")
Quiet()
check(Raised(fish, function()
    stub.Fire("UNIT_SPELLCAST_SENT", "player", "Tester", "Cast-1", 1459) stub.Advance(1)
    Cast("") Catch(Guid(35591, "GameObject"))
end), 1, "a buff cast on somebody before the catch")
local OBJ = 469857
local objDrop = RT.objectDropDB[OBJ][1]
Quiet()
check(Raised(objDrop, function()
    UNITS.mouseover = Guid(OBJ, "GameObject")
    stub.Fire("UNIT_SPELLCAST_SENT", "player", nil, "Cast-2", 6478)
    stub.Fire("UNIT_SPELLCAST_INTERRUPTED", "player", "Cast-2", 6478)
    UNITS.mouseover = nil stub.Advance(5) Money() stub.Advance(3)
end), 0, "an interrupted open, then unrelated gold")

print("[6] statistics")
local NPC, MOUNT = 126916, 152816
local db = WN.db.global
world.inInstance, world.instanceType = true, "raid"
local function Seed()
    Fns.InvalidateMergedStatisticSeedIndex() Fns.EnsureMergedStatisticSeedIndex()
    Fns.SeedFromStatistics({}) stub.Advance(40)
end
local function Reset(count)
    stub.ClearStatistics() stub.ClearSecrets()
    db.statisticSnapshots = {}
    WN:SetTryCount("mount", MOUNT, count) Quiet()
    Fns.ClearTryCounterTransientKillMarks()
    for npcID in pairs(RT.pendingRuntimeStatNpcIds) do RT.pendingRuntimeStatNpcIds[npcID] = nil end
end
local function Kill() Fns.MarkNpcForRuntimeStatReseed(NPC, nil) Fns.ReseedStatisticsForPendingRuntimeNpcs({}) stub.Advance(5) end
local function Count() return WN:GetTryCount("mount", MOUNT) end
for name, lost in pairs({ ["late"] = "--", ["secret"] = "secret" }) do
    Reset(200)
    stub.SetStatistic(11957, 10) stub.SetStatistic(11959, 30) Seed()
    stub.SetStatistic(11959, lost == "secret" and stub.MarkSecret("30") or lost) Seed()
    stub.ClearSecrets() stub.SetStatistic(11959, 30) stub.SetStatistic(11957, 11) Kill()
    check(Count(), 201, "one kill after a " .. name .. " partial answer")
end
Reset(200)
for _, id in ipairs({ 11957, 11958, 11959, 12118 }) do stub.SetStatistic(id, "--") end
for _, b in ipairs(RT.mergedStatSeedGroupList) do
    if b.tryKey ~= MOUNT then stub.SetStatistic(b.statIds[1], "3") break end
end
Seed() stub.SetStatistic(11957, 50) Kill()
check(Count(), 201, "one kill after the lifetime total was not loaded at login")
Reset(0)
WN.db.profile.notifications.syncTryCountDownToStatistics = true
stub.SetStatistic(11957, 10) stub.SetStatistic(11959, 30) Seed()
stub.SetStatistic(11959, "--") Seed()
check(Count(), 40, "sync-down does not trust a partial answer")
WN.db.profile.notifications.syncTryCountDownToStatistics = false
Reset(0)
do
    local real = C_MountJournal.GetMountFromItem
    db.statisticSnapshots = { Alt = { [MOUNT] = 25 } }
    C_MountJournal.GetMountFromItem = function(i) if i == MOUNT then return 975 end return real and real(i) end
    stub.SetStatistic(11957, 10) Seed()
    check(WN:GetTryCount("mount", 975), 35, "an alt stored under the item id still counts")
    C_MountJournal.GetMountFromItem = real
end

local YARN = 142090 -- Ominous Pile of Snow, Hodir: pet added long after the raid
local yarn
for _, d in ipairs(RT.npcDropDB[32845]) do if d.itemID == YARN then yarn = d end end
Reset(0)
stub.SetStatistic(2862, 40) Seed()
check(CountOf(yarn), 0, "kills from before the pet existed are no attempts")
stub.SetStatistic(2862, 41)
Fns.MarkNpcForRuntimeStatReseed(32845, nil) Fns.ReseedStatisticsForPendingRuntimeNpcs({}) stub.Advance(5)
check(CountOf(yarn), 1, "a new kill is one")

for _ = 1, 3 do Fns.MarkNpcForRuntimeStatReseed(10184, 4, true) end
check(RT.pendingRuntimeStatNpcIds[10184].kills, 1, "pulls with a hidden result are at most one kill")
Fns.MarkNpcForRuntimeStatReseed(10184, 4)
check(RT.pendingRuntimeStatNpcIds[10184].kills, 1, "and the kill after them is not a second one")
RT.pendingRuntimeStatNpcIds[10184] = nil

print("[7] a found mount and empty bags")
Reset(7)
db.tryCounts.obtained, db.tryCounts.obtainedBy = {}, {}
C_Bank.FetchBankLockedReason = function() return nil end
C_MountJournal.GetMountInfoByID = function() return "m", nil, nil, nil, nil, nil, nil, nil, nil, nil, false end
C_MountJournal.GetMountFromItem = function(i) return i end
local found = { type = "mount", itemID = MOUNT }
world.bagCounts[MOUNT] = 1
Fns.IsDropAttemptDone(found) stub.Advance(6)
stub.Fire("PLAYER_ENTERING_WORLD", false, false)
world.bagCounts[MOUNT] = nil
check(Fns.IsDropAttemptDone(found), true, "bags not loaded after a loading screen: still found")
stub.Advance(60)
check(Fns.IsDropAttemptDone(found), false, "still gone a minute later: it was sold")

print("[8] boss kills")
local ENC, ONY = 1084, 10184
local ony
for _, d in ipairs(RT.npcDropDB[ONY]) do if d.itemID == 49636 then ony = d end end
local instance = { 4, 249 }
_G.GetInstanceInfo = function() return "Raid", world.instanceType, instance[1], "", 25, 0, false, instance[2], 25, 0 end
stub.ClearStatistics() stub.ClearSecrets()
C_MountJournal.GetMountFromItem = function() return nil end
C_MountJournal.GetMountInfoByID = function() return nil end
local onyStat = Fns.ResolveMergedStatisticIdsForDrop(ony)[1]
local onyType, onyKey = Fns.GetTryCountTypeAndKey(ony)
stub.SetStatistic(onyStat, 5)
Seed()
WN:SetTryCount(onyType, onyKey, 50)
local function Fight(success)
    stub.Fire("ENCOUNTER_START", ENC, "Onyxia", 4, 25) stub.Advance(30)
    stub.Fire("ENCOUNTER_END", ENC, "Onyxia", 4, 25, success) stub.Advance(20)
    stub.Fire("CRITERIA_UPDATE") stub.Advance(60)
end
local HIDDEN = {}
stub.MarkSecret(HIDDEN)
stub.SetStatistic(onyStat, 6)
Fight(HIDDEN)
check(CountOf(ony), 51, "hidden result, but the statistic rose")
Fight(HIDDEN)
check(CountOf(ony), 51, "hidden result of a wipe")

-- No statistic: the kill counts without loot, and the corpse is looted after a /reload.
local MANDOKIR, MANDENC = 52151, 1179
local raptor
for _, d in ipairs(RT.npcDropDB[MANDOKIR]) do if d.itemID == 68823 then raptor = d end end
stub.ClearSecrets()
instance[1], instance[2], world.instanceType = 2, 859, "party"
stub.Fire("PLAYER_ENTERING_WORLD", false, false) stub.Advance(30)
local before = CountOf(raptor)
stub.Fire("ENCOUNTER_START", MANDENC, "Bloodlord Mandokir", 2, 5) stub.Advance(30)
stub.Fire("ENCOUNTER_END", MANDENC, "Bloodlord Mandokir", 2, 5, 1) stub.Advance(12)
check(CountOf(raptor) - before, 1, "a boss that is not looted counts")
local saved = WN.db
H = realDofile(".github/scripts/wow_addon_harness.lua") -- /reload: only the saved variables stay
local errors = stub.errors
stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
world, WN.db = stub.world, saved
world.inInstance, world.instanceType = true, "party"
_G.GetInstanceInfo = function() return "Dungeon", "party", 2, "", 5, 0, false, 859, 5, 0 end
stub.Fire("PLAYER_ENTERING_WORLD", false, true) stub.Advance(30)
Loot({ Guid(MANDOKIR) })
check(CountOf(raptor) - before, 1, "and its corpse after a /reload is the same attempt")

print("[9] no errors")
for i = 1, #errors do stub.errors[#stub.errors + 1] = errors[i] end
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
check(#stub.errors, 0, "no runtime errors")
print(("%d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
