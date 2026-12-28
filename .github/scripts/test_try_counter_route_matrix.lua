#!/usr/bin/env lua5.1
--[[
    Scenario matrix: every loot route against every rule of the Try Counter, through the real shipped files.

    Routes: loot window, fast auto-loot (LOOT_CLOSED only), chat line only, object, fishing, zone farm,
            container (window / chat / silent), boss without loot, kill statistic, lockout quest without loot.
    Rules:  a miss counts exactly once and nothing later adds to it; every farmable kill counts; a find, a
            held item that is not learned and a collected drop stop the counter; a repeat kill inside a
            lockout does not count; the first kill after the reset counts again.
    Run from the repo root:  luajit .github/scripts/test_try_counter_route_matrix.lua
]]

local UNITS, INSTANCE = {}, { difficulty = 0, id = 0 }
local realDofile = dofile
dofile = function(p)
    local r = realDofile(p)
    if p:match("wow_stub%.lua$") then
        local orig = _G.UnitGUID
        _G.UnitGUID = function(u) return UNITS[u] or orig(u) end
        _G.UnitIsDead = function(u) return UNITS[u] ~= nil end
        _G.GetInstanceInfo = function()
            return "Test", r.world.instanceType, INSTANCE.difficulty, "", 5, 0, false, INSTANCE.id, 5, 0
        end
    end
    return r
end
local H = dofile(".github/scripts/wow_addon_harness.lua")
dofile = realDofile
local stub, WN, Fns, RT = H.stub, H.WN, H.Fns, H.RT
local world = stub.world

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(("  FAIL %s (got %s, want %s)"):format(msg, tostring(got), tostring(want)))
    end
end

local BASE = 10
local JUNK = 2589
local seq = 0
local function Guid(kind, id) seq = seq + 1 return ("%s-0-0-0-0-%d-%012d"):format(kind, id, seq) end
local function Link(itemID) return ("|cffffffff|Hitem:%d::::::::::::::::|h[Loot]|h|r"):format(itemID) end
local function ChatLine(itemID) stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(itemID) .. ".", world.playerName) end

local function Window(guid, itemID, closedOnly, fromItem)
    world.lootSlots = { { hasItem = true, link = Link(itemID or JUNK) } }
    world.lootSources = guid and { { guid, 1 } } or {}
    stub.Fire("LOOT_READY", true)
    if not closedOnly then
        stub.Fire("LOOT_OPENED", true, fromItem or false)
        stub.Advance(0.05)
    end
    stub.Fire("LOOT_CLOSED")
    stub.Advance(0.1)
    ChatLine(itemID or JUNK) -- the chat line of the same loot trails the window
    stub.Advance(0.1)
end

local function EnterInstance(kind, difficulty, id)
    world.inInstance, world.instanceType = kind ~= nil, kind or "none"
    INSTANCE.difficulty, INSTANCE.id = difficulty or 0, id or 0
    stub.Fire("PLAYER_ENTERING_WORLD")
    stub.Advance(1)
end

local function Boss(encounterID, name, difficulty, onDeath)
    stub.Fire("ENCOUNTER_START", encounterID, name, difficulty, 5)
    stub.Advance(20)
    if onDeath then onDeath() end
    stub.Fire("ENCOUNTER_END", encounterID, name, difficulty, 5, 1)
    stub.Fire("BOSS_KILL", encounterID, name)
    stub.Advance(1)
end

local function RowDrop(list, itemID)
    for i = 1, #list do if list[i].itemID == itemID then return list[i] end end
    error("shipped row lost item " .. itemID)
end

local RARE, RARE_ITEM = 137202, 163573
local LOCKED, LOCKED_ITEM, LOCKED_QUEST = 200600, 192772, 73117
local PAIR, PAIR_FOUND, PAIR_MISSED = 34797, 142083, 142084 -- one NPC, two pets
local OBJECT, OBJECT_ITEM = 376587, 192764
local FISH_MAP, FISH_ITEM = 895, 163131
local FARM_MAP = 25
local CACHE, CACHE_ITEM = 152106, 147805
local BOSS, BOSS_ENC, BOSS_ITEM = 52151, 1179, 68823
local STAT_BOSS, STAT_ENC, STAT_ID = 77325, 1704, 9365

local farm = RT.zoneDropDB[FARM_MAP]
local farmDrop = (farm.drops or farm)[1]
local statDrop = RT.npcDropDB[STAT_BOSS][1]
local cache = RT.containerDropDB[CACHE]
check(RT.npcDropDB[RARE] and RT.lockoutQuestsDB[RARE], nil, "control: the farmable rare has no lockout")
check(RT.lockoutQuestsDB[LOCKED], LOCKED_QUEST, "control: the locked rare has its quest")
check(Fns.DropHasStatisticIds(statDrop), true, "control: the statistic boss is statistic-backed")

local function OpenCache(itemID, lane)
    world.bagCounts[CACHE] = 5
    Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil)
    stub.Advance(0.1)
    world.bagCounts[CACHE] = 4
    if lane == "window" then Window(nil, itemID, false, true)
    elseif lane == "chat" then ChatLine(itemID or JUNK) end
end

local statTotal
local function QuestFlag(done) stub.SetQuestCompleted(LOCKED_QUEST, done) stub.Fire("QUEST_LOG_UPDATE") end

-- run(itemID): one kill / open / catch; itemID = it yields that item, nil = a miss.
-- lock(done): set or clear the quest of the period. lateFind: this lane never sees loot, so the find is
-- the chat line after it.
local ROUTES = {
    { name = "loot window", drop = RowDrop(RT.npcDropDB[RARE], RARE_ITEM),
        run = function(item) Window(Guid("Creature", RARE), item) end },
    { name = "fast auto-loot", drop = RowDrop(RT.npcDropDB[RARE], RARE_ITEM),
        run = function(item) Window(Guid("Creature", RARE), item, true) end },
    { name = "loot window, lockout rare", drop = RowDrop(RT.npcDropDB[LOCKED], LOCKED_ITEM), lock = QuestFlag,
        run = function(item) Window(Guid("Creature", LOCKED), item) QuestFlag(true) end },
    { name = "fast auto-loot, lockout rare", drop = RowDrop(RT.npcDropDB[LOCKED], LOCKED_ITEM), lock = QuestFlag,
        run = function(item) QuestFlag(true) stub.Advance(0.5) Window(Guid("Creature", LOCKED), item, true) end },
    { name = "chat line only", drop = RowDrop(RT.npcDropDB[PAIR], PAIR_MISSED),
        run = function(item)
            UNITS.target = Guid("Creature", PAIR)
            ChatLine(item or PAIR_FOUND)
        end },
    { name = "object", drop = RowDrop(RT.objectDropDB[OBJECT], OBJECT_ITEM),
        run = function(item) Window(Guid("GameObject", OBJECT), item) end },
    { name = "fishing", drop = RowDrop(RT.fishingDropDB[FISH_MAP], FISH_ITEM), mapID = FISH_MAP,
        run = function(item)
            world.isFishingLoot = true
            Window(Guid("GameObject", 35591), item)
            world.isFishingLoot = false
        end },
    { name = "zone farm", drop = farmDrop, mapID = FARM_MAP,
        run = function(item) Window(Guid("Creature", 990001), item) end },
    { name = "container, loot window", drop = RowDrop(cache.drops or cache, CACHE_ITEM),
        run = function(item) OpenCache(item, "window") end },
    { name = "container, chat line", drop = RowDrop(cache.drops or cache, CACHE_ITEM),
        run = function(item) OpenCache(item, "chat") end },
    { name = "container, silent", drop = RowDrop(cache.drops or cache, CACHE_ITEM), noFind = true,
        run = function() OpenCache(nil, "silent") end },
    { name = "boss without loot", drop = RowDrop(RT.npcDropDB[BOSS], BOSS_ITEM), instance = { "party", 2, 859 }, lateFind = true,
        run = function() Boss(BOSS_ENC, "Bloodlord Mandokir", 2) end },
    { name = "boss looted", drop = RowDrop(RT.npcDropDB[BOSS], BOSS_ITEM), instance = { "party", 2, 859 },
        run = function(item)
            Boss(BOSS_ENC, "Bloodlord Mandokir", 2)
            Window(Guid("Creature", BOSS), item)
        end },
    { name = "kill statistic", drop = statDrop, instance = { "raid", 16, 1205 }, lateFind = true,
        run = function()
            Boss(STAT_ENC, "Blackhand", 16, function()
                statTotal = statTotal + 1
                stub.SetStatistic(STAT_ID, statTotal)
            end)
        end },
    { name = "lockout quest without loot", drop = RowDrop(RT.npcDropDB[LOCKED], LOCKED_ITEM), lock = QuestFlag, lateFind = true,
        run = function()
            UNITS.target = Guid("Creature", LOCKED)
            stub.Fire("PLAYER_TARGET_CHANGED")
            QuestFlag(true)
        end },
}

local SETTLE = 100 -- longer than every fallback (boss 10 s, quest 60 s)

---Count of the route's drop after `n` runs, as growth over the start value.
local function Grow(route, n, itemID)
    local tcType, key = Fns.GetTryCountTypeAndKey(route.drop)
    local before = WN:GetTryCount(tcType, key) or 0
    for _ = 1, n do
        route.run(itemID)
        if itemID and route.lateFind then ChatLine(itemID) end
        stub.Advance(SETTLE)
    end
    return (WN:GetTryCount(tcType, key) or 0) - before
end

---A character that has 10 attempts and none of the drops, with nothing left from the scenario before.
local function Fresh(route)
    UNITS.target = nil
    for id in pairs(world.collectedMounts) do world.collectedMounts[id] = nil end
    for id in pairs(world.bagCounts) do world.bagCounts[id] = nil end
    if route.lock then route.lock(false) end
    stub.Advance(400)
    local tc = WN.db.global.tryCounts
    for _, latch in ipairs({ "obtained", "obtainedBy", "lootResets" }) do
        for k in pairs(tc[latch] or {}) do tc[latch][k] = nil end
    end
    Fns.ClearTryCounterSelfTestDedupState()
    Fns.ClearTryCounterTransientKillMarks()
    world.mapID = route.mapID or 1
    EnterInstance()
    if route.instance then EnterInstance(route.instance[1], route.instance[2], route.instance[3]) end
    -- The stored count is above the statistic (alts, import), so only a real delta can move it.
    statTotal = 3
    stub.SetStatistic(STAT_ID, statTotal)
    Fns.SeedFromStatistics({})
    stub.Advance(60)
    local tcType, key = Fns.GetTryCountTypeAndKey(route.drop)
    WN:SetTryCount(tcType, key, BASE)
end

for r = 1, #ROUTES do
    local route = ROUTES[r]
    local item = route.drop.itemID
    local label = route.name .. ": "
    local before = failures

    Fresh(route)
    check(Grow(route, 1), 1, label .. "a miss counts once")
    if route.lock then
        check(Grow(route, 2), 0, label .. "repeat kills in the same lockout do not count")
        route.lock(false)
        stub.Advance(10)
        check(Grow(route, 1), 1, label .. "the first kill after the reset counts")
        check(Grow(route, 1), 0, label .. "and the next one does not")
    else
        check(Grow(route, 3), 3, label .. "every farmable kill counts")
    end

    if not route.noFind then
        Fresh(route)
        local found = Grow(route, 1, item)
        check(found >= 0 and found <= 1, true, label .. "the find itself is at most one attempt (got " .. found .. ")")
        if route.lock then route.lock(false) stub.Advance(10) end
        check(Grow(route, 2), 0, label .. "nothing counts after the find")
    end

    Fresh(route)
    world.bagCounts[item] = 1
    stub.Advance(1)
    check(Grow(route, 2), 0, label .. "an item in the bags that is not learned stops the counter")

    Fresh(route)
    local ownedID = Fns.ResolveCollectibleID(route.drop)
    if route.drop.type == "mount" and ownedID then
        world.collectedMounts[ownedID] = true
        stub.Advance(1)
        check(Grow(route, 2), 0, label .. "a collected mount stops the counter")
    end
    print((failures == before and "  ok   " or "  FAIL ") .. route.name)
end

check(#stub.errors, 0, "no runtime errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
print(("\ntest_try_counter_route_matrix: %d routes, %d checks, %d failed"):format(#ROUTES, checks, failures))
os.exit(failures == 0 and 0 or 1)
