#!/usr/bin/env lua5.1
--[[
    Daily / weekly / once-only lockouts, driven through the real shipped files.

    One kill per period counts, whatever the order of loot, chat and quest flag, and whichever NPC of a
    shared quest was looted. A new period counts again without a relog.
    Run from the repo root:  luajit .github/scripts/test_try_counter_lockout.lua
]]

-- The stub only answers UnitGUID("player"); give the tests a corpse to target.
local UNITS, DEAD = {}, {}
local realDofile = dofile
dofile = function(p)
    local r = realDofile(p)
    if p:match("wow_stub%.lua$") then
        local orig = _G.UnitGUID
        _G.UnitGUID = function(u) return UNITS[u] or orig(u) end
        _G.UnitIsDead = function(u) return DEAD[u] == true end
    end
    return r
end
local H = dofile(".github/scripts/wow_addon_harness.lua")
dofile = realDofile
local stub, WN, Fns, RT, ns = H.stub, H.WN, H.Fns, H.RT, H.ns

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end

local seq = 0
local function Corpse(npc) seq = seq + 1 return ("Creature-0-0-0-0-%d-%012d"):format(npc, seq) end
local function Count(npc, index)
    local tcType, key = Fns.GetTryCountTypeAndKey(RT.npcDropDB[npc][index or 1])
    return WN:GetTryCount(tcType, key) or 0
end
local function Quest(questID, done) stub.SetQuestCompleted(questID, done) stub.Fire("QUEST_LOG_UPDATE") end
local function Link(itemID) return "|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h" end

---Loot one corpse of `npc`. flag: "before" = quest flips at the kill, "after" = after LOOT_CLOSED.
---route: "opened", or "closed" for fast auto-loot that never sends LOOT_OPENED.
local function Kill(npc, questID, flag, route, itemID, wait)
    stub.Advance(wait or 200)
    if flag == "before" then Quest(questID, true) stub.Advance(1) end
    stub.world.lootSlots = { { hasItem = true, link = Link(itemID or 2589) } }
    stub.world.lootSources = { { Corpse(npc), 1 } }
    local before = Count(npc)
    stub.Fire("LOOT_READY", true)
    if route ~= "closed" then stub.Fire("LOOT_OPENED", true, false) stub.Advance(0.05) end
    stub.Fire("LOOT_CLOSED")
    stub.Advance(1)
    if flag == "after" then Quest(questID, true) end
    stub.Advance(5)
    return Count(npc) - before
end
---The player targets a living `npc`.
local function Target(npc)
    UNITS.target = Corpse(npc)
    stub.Fire("PLAYER_TARGET_CHANGED")
end
---A clean period, as after a relog.
local function NewPeriod(...)
    for i = 1, select("#", ...) do stub.SetQuestCompleted((select(i, ...)), false) end
    wipe(Fns.GetLockoutUsedStore()) -- the attempts saved for a /reload in the same day
    Fns.SyncLockoutState()
    stub.Advance(400)
end

local RUSTFEATHER, RUST_QUEST = 152182, 55811
print("[1] four kills in one period count once, in every order (LOCK-1, DL-4, tc-lanes-03)")
for _, npcQuest in ipairs({ { RUSTFEATHER, RUST_QUEST }, { 162147, 58696 }, { 157466, 57363 } }) do
    local npc, quest = npcQuest[1], npcQuest[2]
    check(RT.lockoutQuestsDB[npc], quest, "control: NPC " .. npc .. " has its lockout quest")
    for _, route in ipairs({ "opened", "closed" }) do
        for _, flag in ipairs({ "before", "after" }) do
            NewPeriod(quest)
            local got = {}
            for i = 1, 4 do got[i] = Kill(npc, quest, i == 1 and flag or nil, route) end
            check(table.concat(got, " "), "1 0 0 0", ("NPC %d, %s, flag %s loot"):format(npc, route, flag))
        end
    end
end

print("[2] a new period while the player stays online")
NewPeriod(RUST_QUEST)
Kill(RUSTFEATHER, RUST_QUEST, "before")
Quest(RUST_QUEST, false)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "first kill after the reset counts (LOCK-3, DL-3)")
Quest(RUST_QUEST, false)
stub.Advance(400)
local before = Count(RUSTFEATHER)
Target(RUSTFEATHER)
Quest(RUST_QUEST, true)
stub.Advance(70)
UNITS.target = nil
check(Count(RUSTFEATHER) - before, 1, "a kill known only from its quest counts after the reset too")

stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = 1000, 90000
NewPeriod(RUST_QUEST)
Kill(RUSTFEATHER, RUST_QUEST, "before")
stub.world.secondsUntilDailyReset = 86400
stub.SetQuestCompleted(RUST_QUEST, false) -- no event tells the client
stub.Advance(1200)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "the reset is noticed without any quest event")

stub.world.secondsUntilDailyReset = 500
NewPeriod(RUST_QUEST)          -- 400 s pass here
check(Kill(RUSTFEATHER, RUST_QUEST, nil, nil, nil, 60), 1, "a kill whose flag never comes counts")
stub.world.secondsUntilDailyReset = 86400
check(Kill(RUSTFEATHER, RUST_QUEST, "before", nil, nil, 70), 1, "and does not swallow the first kill after the reset")
stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = nil, nil
NewPeriod(RUST_QUEST)
Kill(RUSTFEATHER)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "an old mark without flag expires (MISSED 4)")

print("[3] asking is free (LOCK-6)")
NewPeriod(RUST_QUEST)
stub.SetQuestCompleted(RUST_QUEST, true)
check(Fns.IsLockoutDuplicate(RUSTFEATHER), false, "first question: not a repeat")
check(Fns.IsLockoutDuplicate(RUSTFEATHER), false, "second question: still not")

print("[4] a find alone uses up the period")
WN.db.global.trackDB.repeatableOverrides = { ["mount:" .. RT.npcDropDB[RUSTFEATHER][1].itemID] = true }
WN:RebuildTrackDB()
NewPeriod(RUST_QUEST)
Kill(RUSTFEATHER, RUST_QUEST, "after", nil, RT.npcDropDB[RUSTFEATHER][1].itemID)
check(Count(RUSTFEATHER), 0, "control: the find reset the repeatable count")
check(Kill(RUSTFEATHER), 0, "the next kill in the same period does not count")
WN.db.global.trackDB.repeatableOverrides = nil
WN:RebuildTrackDB()

print("[5] chat lane and quest fallback are one attempt (LOCK-4)")
local BIG_MON, MON_QUEST = 256631, 93829
local drops = RT.npcDropDB[BIG_MON]
local own, other
for i = 1, #drops do
    if RT.chatLootItemToNpc[drops[i].itemID] == BIG_MON then own = i else other = other or i end
end
check(own ~= nil and other ~= nil, true, "control: Big Mon has an own drop and a shared one")
NewPeriod(MON_QUEST)
UNITS.target, DEAD.target = Corpse(BIG_MON), true
before = Count(BIG_MON, other)
Quest(MON_QUEST, true)
stub.Advance(2)
stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(drops[own].itemID), UnitName("player"))
stub.Advance(5)
check(Count(BIG_MON, other) - before, 1, "the other drop takes one miss from chat")
stub.Advance(90)
check(Count(BIG_MON, other) - before, 1, "and no second one from the quest fallback")
UNITS.target, DEAD.target = nil, nil

print("[6] NPCs that share a quest (MISSED 1)")
local HARVESTER, SIBLING, SHARED = 151934, 154342, 55512
for _, npc in ipairs({ HARVESTER, SIBLING }) do
    NewPeriod(SHARED)
    before = Count(npc)
    Kill(npc, SHARED, "after")
    stub.Advance(90)
    check(Count(npc) - before, 1, "looting " .. npc .. " stays one attempt after the fallback delay")
    check(Kill(npc == HARVESTER and SIBLING or HARVESTER), 0, "the sibling is locked as well")
end
NewPeriod(SHARED)
before = Count(HARVESTER)
Target(HARVESTER)
Quest(SHARED, true)
stub.Advance(70)
UNITS.target = nil
check(Count(HARVESTER) - before, 1, "control: a kill without any loot still counts once by its quest")

print("[7] switching the counter off and on (LOCK-5)")
for _, switch in ipairs({
    { "module", function(on) WN.db.profile.modulesEnabled.tryCounter = on end },
    { "automatic counting", function(on) WN.db.profile.notifications.autoTryCounter = on end },
}) do
    local name, set = switch[1], switch[2]
    NewPeriod(RUST_QUEST)
    set(false)
    stub.Fire("PLAYER_TARGET_CHANGED")
    Quest(RUST_QUEST, true)
    stub.Advance(300)
    set(true)
    before = Count(RUSTFEATHER)
    stub.Fire("QUEST_LOG_UPDATE")
    stub.Advance(90)
    check(Count(RUSTFEATHER) - before, 0, name .. " off: that kill is not counted after switching on")

    NewPeriod(RUST_QUEST)
    before = Count(RUSTFEATHER)
    Target(RUSTFEATHER)
    Quest(RUST_QUEST, true)
    stub.Advance(10)              -- the fallback is waiting
    set(false)
    stub.Fire("PLAYER_TARGET_CHANGED")
    stub.Advance(5)
    set(true)
    stub.Fire("PLAYER_TARGET_CHANGED")
    stub.Advance(90)
    check(Count(RUSTFEATHER) - before, 0, name .. " off cancels a waiting fallback")
    UNITS.target = nil
end

print("[8] once-only sources")
local onceNpc
for npc in pairs(ns.CollectibleSourceDB.lockoutOnce) do
    if RT.npcDropDB[npc] and RT.tryCounterNpcEligible[npc] and type(RT.lockoutQuestsDB[npc]) == "number"
        and (not onceNpc or npc < onceNpc) then onceNpc = npc end
end
local onceQuest = RT.lockoutQuestsDB[onceNpc]
NewPeriod(onceQuest)
check(Kill(onceNpc, onceQuest, "after"), 1, "the first kill of NPC " .. onceNpc .. " counts")
check(Kill(onceNpc), 0, "the second does not")
Fns.SyncLockoutState() -- relog
stub.chat = {}
check(Kill(onceNpc), 0, "nor after a relog")
check(#stub.chat, 0, "no chat line promises a daily or weekly reset")

print("[9] world boss with a kill statistic: repeat kills of the week do not count (MISSED 2)")
---@param first string statistic before the first kill
local function WorldBoss(npc, quest, first)
    local stat = RT.npcDropDB[npc][1].statisticIds[1]
    NewPeriod(quest)
    stub.SetStatistic(stat, first)
    stub.SetStatistic(6989 == stat and 1 or 6989, "3") -- some other statistic is readable
    WN:ForceTryCounterStatisticsSync()
    stub.Advance(20)
    local seeded = Count(npc)
    local got = {}
    for i = 1, 3 do
        stub.SetStatistic(stat, tostring((tonumber(first) or 0) + i))
        got[i] = Kill(npc, quest, i == 1 and "before" or nil)
        stub.Fire("CRITERIA_UPDATE")
        stub.Advance(120)
    end
    local live = Count(npc) - seeded
    WN:ForceTryCounterStatisticsSync()
    stub.Advance(20)
    return seeded, live, Count(npc) - seeded
end
local seeded, live, relog = WorldBoss(60491, 32099, "10")
check(seeded, 10, "Sha of Anger: the first seed takes the statistic")
check(live, 1, "three kills in a week are one attempt")
check(relog, 1, "and stay one after the next login")
seeded, live, relog = WorldBoss(69099, 32518, "--")
check(seeded, 0, "Nalak, never killed: nothing to seed")
check(live, 1, "three kills in a week are one attempt")
check(relog, 1, "and stay one after the next login")

print("[10] a quest flag alone is no kill (Maw report, 2026-12-27)")
-- One player got a line for three continents in the same second: the client had dropped the flags of
-- quests completed days ago and reported them again.
local SOULEATER, WILL, NALAK = 174861, 154495, 69099
local PHANTOM = { [SOULEATER] = 63433, [WILL] = 56303, [NALAK] = 32518 }
local function Sum() return Count(SOULEATER) + Count(WILL) + Count(NALAK) end
local function Flags(done)
    for _, quest in pairs(PHANTOM) do stub.SetQuestCompleted(quest, done) end
    stub.Fire("QUEST_LOG_UPDATE")
end
for npc, quest in pairs(PHANTOM) do check(RT.lockoutQuestsDB[npc], quest, "control: lockout quest of " .. npc) end
NewPeriod(63433, 56303, 32518)
stub.Fire("PLAYER_TARGET_CHANGED")
stub.Advance(400)
before, stub.chat = Sum(), {}
Flags(true)
stub.Advance(90)
check(Sum() - before, 0, "flags that arrive late count nothing")
for _ = 1, 3 do Flags(false) stub.Advance(10) Flags(true) stub.Advance(90) end
check(Sum() - before, 0, "nor do flags that drop out and come back")
check(#stub.chat, 0, "and nothing is written to chat")

stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = 50000, 90000
NewPeriod(RUST_QUEST)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "control: the kill counts")
stub.Advance(900)
before = Count(RUSTFEATHER)
Quest(RUST_QUEST, false)
stub.Advance(10)
Quest(RUST_QUEST, true)
stub.Advance(10)
Target(RUSTFEATHER)
Kill(RUSTFEATHER)
UNITS.target = nil
check(Count(RUSTFEATHER) - before, 0, "a dropout before the reset does not reopen the period")
stub.world.secondsUntilDailyReset = 86400
stub.Advance(50000)
Quest(RUST_QUEST, false)
stub.Advance(10)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "the real reset does")
stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = nil, nil

NewPeriod(63433)
before = Count(SOULEATER)
Target(SOULEATER)
Quest(63433, true)
stub.Advance(90)
check(Count(SOULEATER) - before, 1, "a rare that was targeted still counts by its quest")
NewPeriod(63433)
before = Count(SOULEATER)
Target(SOULEATER)
stub.Advance(1000)                -- a long fight, then the target is dropped
UNITS.target = nil
stub.Fire("PLAYER_TARGET_CHANGED")
Quest(63433, true)
stub.Advance(90)
check(Count(SOULEATER) - before, 1, "also after a long fight")

-- Midnight can hide the GUID of a target: one hidden target outdoors explains one kill, not three.
NewPeriod(63433, 56303, 32518)
UNITS.target = nil
stub.Fire("PLAYER_TARGET_CHANGED")
stub.Advance(400)
before = Sum()
UNITS.target = stub.MarkSecret("secret-guid")
stub.Fire("PLAYER_TARGET_CHANGED")
UNITS.target = nil
stub.Fire("PLAYER_TARGET_CHANGED")
Flags(true)
stub.Advance(90)
stub.ClearSecrets()
check(Sum() - before, 1, "a hidden target covers a single kill")

NewPeriod(63433)
before = Count(SOULEATER)
Quest(63433, true)
stub.Advance(90)
check(Count(SOULEATER) - before, 0, "control: never targeted, nothing yet")
Kill(SOULEATER)
check(Count(SOULEATER) - before, 1, "its loot, minutes after the flag, counts")
check(Kill(SOULEATER), 0, "once")

-- Login seconds after the reset: the server still reports the old flag.
stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = 86390, 90000
stub.SetQuestCompleted(RUST_QUEST, true)
Fns.SyncLockoutState()
stub.Advance(20)
Quest(RUST_QUEST, false)
stub.Advance(10)
check(Kill(RUSTFEATHER, RUST_QUEST, "before"), 1, "an old flag read right after the reset does not eat the new period")
stub.world.secondsUntilDailyReset, stub.world.secondsUntilWeeklyReset = nil, nil

print("[11] no errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
check(#stub.errors, 0, "no runtime errors")

print(("\n%d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
