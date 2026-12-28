#!/usr/bin/env lua5.1
--[[
    Try Counter lanes that used to lose or double an attempt, driven through the real shipped files:
    boss kill records, the last-target fallback, several tracked corpses in one window, zone farms,
    the late-window guard, the statistic delta and quick container opens.
    Run from the repo root:  luajit .github/scripts/test_try_counter_lanes.lua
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
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end

local seq = 0
local function Guid(npc, kind) seq = seq + 1 return ("%s-0-0-0-0-%d-%012d"):format(kind or "Creature", npc, seq) end
local function Link(itemID) return "|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h" end
local function CountOf(drop) local t, k = Fns.GetTryCountTypeAndKey(drop) return WN:GetTryCount(t, k) or 0 end
local function DropOf(npc, itemID)
    local list = RT.npcDropDB[npc] or RT.objectDropDB[npc]
    for i = 1, #list do if not itemID or list[i].itemID == itemID then return list[i] end end
    error("shipped row " .. npc .. " lost item " .. tostring(itemID))
end
---Counter growth of `drop` while fn runs.
local function Grow(drop, fn) local b = CountOf(drop) fn() return CountOf(drop) - b end

local function Loot(guids, itemID)
    world.lootSlots, world.lootSources = {}, {}
    for i = 1, math.max(1, #guids) do
        world.lootSlots[i] = { hasItem = true, link = Link(i == 1 and itemID or 2589) }
        world.lootSources[i] = guids[i] and { guids[i], 1 } or nil
    end
    stub.Fire("LOOT_READY", true)
    stub.Fire("LOOT_OPENED", true, false)
    stub.Advance(0.05)
    stub.Fire("LOOT_CLOSED")
end
local function Enter(kind, difficulty, id)
    world.inInstance, world.instanceType = kind ~= nil, kind or "none"
    INSTANCE.difficulty, INSTANCE.id = difficulty or 0, id or 0
    stub.Fire("PLAYER_ENTERING_WORLD")
    stub.Advance(5)
end
local function Pull(id, name, diff, seconds, success)
    stub.Fire("ENCOUNTER_START", id, name, diff, 5)
    stub.Advance(seconds or 20)
    stub.Fire("ENCOUNTER_END", id, name, diff, 5, success or 1)
    if (success or 1) == 1 then stub.Fire("BOSS_KILL", id, name) end
end
local function Target(guid) UNITS.target = guid stub.Fire("PLAYER_TARGET_CHANGED") end
local function ZulGurub() Enter() Enter("party", 2, 859) stub.Advance(60) end

local MANDOKIR, KILNARA = 52151, 52059
local mandokir, kilnara = DropOf(MANDOKIR, 68823), DropOf(KILNARA, 68824)
local function KillMandokir() Pull(1179, "Bloodlord Mandokir", 2) end

print("-- one record per boss kill")
do
    ZulGurub()
    local corpse = Guid(MANDOKIR)
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(11)
        Pull(1180, "High Priestess Kilnara", 2, 30, 0) stub.Advance(2)
        Loot({ corpse }) stub.Advance(20)
    end), 1, "counted without loot, corpse looted after a pull of another boss: one attempt")

    ZulGurub()
    local k = CountOf(kilnara)
    check(Grow(mandokir, function()
        KillMandokir()
        Pull(1180, "High Priestess Kilnara", 2, 3) stub.Advance(20)
    end), 1, "two bosses 3 s apart without loot: the first counts")
    check(CountOf(kilnara) - k, 1, "and the second counts")

    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(1)
        world.isFishingLoot, world.mapID = true, 895
        Loot({ Guid(35591, "GameObject") })
        world.isFishingLoot, world.mapID = false, 1
        stub.Advance(20)
    end), 1, "a fishing catch right after the kill does not cancel the boss")

    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(11)
        KillMandokir() stub.Advance(11)
    end), 2, "a second kill of the same boss counts again")

    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(11)
        Enter() Enter("party", 2, 859)
        KillMandokir() stub.Advance(1)
        Loot({ Guid(MANDOKIR) }) stub.Advance(20)
    end), 2, "the same boss in the next run counts again")

    -- Release to a graveyard outside and run back: same instance, same corpse.
    for _, away in ipairs({ 5, 30, 60, 120, 400 }) do
        ZulGurub()
        check(Grow(mandokir, function()
            KillMandokir() stub.Advance(11)
            Enter() stub.Advance(away) Enter("party", 2, 859)
            Loot({ Guid(MANDOKIR) }) stub.Advance(20)
        end), 1, ("counted, %d s outside, corpse looted: one attempt"):format(away))
    end
    ZulGurub()
    check(Grow(mandokir, function() KillMandokir() stub.Advance(11 + 320) Loot({ Guid(MANDOKIR) }) stub.Advance(20) end), 1,
        "corpse looted 5 minutes after the lootless count: one attempt")
    ZulGurub()
    check(Grow(mandokir, function() KillMandokir() stub.Advance(2) Enter() stub.Advance(20) end), 1,
        "left 2 s after the kill: the attempt counts")
    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(2) Enter("party", 23, 2097) stub.Advance(20)
    end), 1, "into another instance 2 s after the kill: the attempt counts")
    check(next(RT.bossKillByNpc) == nil, true, "and no record follows there")
    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(2)
        Enter() stub.Advance(20) Enter("party", 2, 859)
        Loot({ Guid(MANDOKIR) }) stub.Advance(20)
    end), 1, "left at 2 s, back, corpse looted: one attempt")
    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(1) Loot({ Guid(MANDOKIR) }) Enter() stub.Advance(20)
    end), 1, "looted and left at once: one attempt")
    local function FindMount(leave)
        ZulGurub()
        WN:SetTryCount("mount", select(2, Fns.GetTryCountTypeAndKey(mandokir)), 7)
        KillMandokir() stub.Advance(1) Loot({ Guid(MANDOKIR) }, mandokir.itemID)
        if leave then Enter() end
        stub.Advance(20)
        local count = CountOf(mandokir)
        Fns.ClearTryCounterTransientKillMarks()
        WN.db.global.tryCounts.obtained[mandokir.itemID] = nil
        stub.Advance(60)
        return count
    end
    check(FindMount(true), FindMount(false), "found and left at once: no extra miss for the mount just found")

    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir()
        for _, wait in ipairs({ 3.9, 5.7 }) do -- a trash window is open at the 4 s and the 10 s look
            stub.Advance(wait)
            world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, { { Guid(999), 1 } }
            stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, false)
            stub.Advance(0.3)
            stub.Fire("LOOT_CLOSED")
        end
        stub.Advance(60)
    end), 1, "trash loot windows during both looks only postpone the count")

    -- A boss the player added: ENCOUNTER_START names no NPC, so only the corpse tells two kills apart.
    local OWN = 990077
    WN.db.global.trackDB.custom = { npcs = { [OWN] = { { type = "item", itemID = 990078, name = "Own", repeatable = true } } } }
    WN:RebuildTrackDB()
    local own = DropOf(OWN)
    local function KillOwn(corpse) Target(corpse) Pull(99771, "Own Boss", 2) end
    ZulGurub()
    check(Grow(own, function()
        KillOwn(Guid(OWN)) stub.Advance(20)
        local second = Guid(OWN)
        KillOwn(second) stub.Advance(1) Loot({ second }) stub.Advance(20)
    end), 2, "an unmapped boss killed twice: two attempts")
    ZulGurub()
    local once = Guid(OWN)
    check(Grow(own, function() KillOwn(once) stub.Advance(20) Loot({ once }) stub.Advance(20) end), 1,
        "an unmapped boss counted, then looted: one attempt")
    UNITS.target = nil
    WN.db.global.trackDB.custom = {}
    WN:RebuildTrackDB()

    -- Secret id and name: ENCOUNTER_START names no boss, only the corpse tells two runs apart.
    local secretID, secretName = stub.MarkSecret({}), stub.MarkSecret({})
    local function Run(secret, loot)
        ZulGurub()
        local corpse = Guid(MANDOKIR)
        Target(corpse)
        if secret then Pull(secretID, secretName, 2) else KillMandokir() end
        stub.Advance(loot and 1 or 11)
        if loot then Loot({ corpse }) end
        stub.Advance(20)
        return corpse
    end
    for _, loot in ipairs({ false, true }) do
        local how = loot and "looted" or "not looted"
        check(Grow(mandokir, function() Run(false, loot) Run(true, loot) end), 2, "a readable run, then a secret one, " .. how)
        check(Grow(mandokir, function() for _ = 1, 3 do Run(true, loot) end end), 3, "three secret runs, " .. how)
    end
    check(Grow(mandokir, function()
        ZulGurub()
        local corpse = Guid(MANDOKIR)
        UNITS.target, RT.lastLootSourceGUID = nil, nil
        KillMandokir() stub.Advance(1) Loot({ corpse }) stub.Advance(20)
        for _ = 1, 3 do Run(true, true) end
    end), 4, "no target in the first run, then three secret runs: the looted corpse tells them apart")
    check(Grow(mandokir, function()
        local corpse = Run(true, false)
        Loot({ corpse }) stub.Advance(20)
    end), 1, "a secret run counted without loot, then looted: one attempt")
    check(Grow(mandokir, function()
        local corpse = Run(false, false)
        Pull(secretID, secretName, 2, 20, 0) stub.Advance(2) -- a wipe on the next boss
        Loot({ corpse }) stub.Advance(20)
    end), 1, "a secret pull of another boss does not free the corpse of the first")
    ZulGurub()
    Target(Guid(MANDOKIR))
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(20)
        Loot({ Guid(MANDOKIR) }) stub.Advance(20)
    end), 1, "readable run, another unit of the boss was targeted: one attempt")
    for _, npc in ipairs({ 150190, 155157 }) do
        Enter() Enter("party", 23, 2097) stub.Advance(60)
        check(Grow(DropOf(150190, 168826), function()
            Target(Guid(150190))
            Pull(secretID, secretName, 23) stub.Advance(20)
            Loot({ Guid(npc) }) stub.Advance(20)
        end), 1, "secret council kill counted without loot, corpse " .. npc .. " looted: one attempt")
    end
    UNITS.target = nil
    stub.ClearSecrets()

    -- /reload after the kill was counted without loot: only the saved data is left.
    ZulGurub()
    check(Grow(mandokir, function()
        local corpse = Run(false, false)
        for _, name in ipairs({ "recentKills", "recentKillByNpcID", "processedGUIDs", "bossKillByNpc" }) do wipe(RT[name]) end
        RT.vars.lastTryCountSourceKey, RT.vars.lastTryCountSourceTime, RT.vars.lastHandledBossKill = nil, 0, nil
        RT.currentEncounterCache.encounterID, RT.currentEncounterCache.encounterName = nil, nil
        RT.currentEncounterCache.startTime = 0
        stub.Fire("PLAYER_ENTERING_WORLD", false, true) stub.Advance(5)
        Loot({ corpse }) stub.Advance(20)
    end), 1, "counted without loot, /reload, corpse looted: one attempt")
    UNITS.target = nil

    local council = DropOf(150190, 168826)
    local function HK8(wait, npcs)
        Enter() Enter("party", 23, 2097) stub.Advance(60)
        return Grow(council, function()
            Pull(2291, "HK-8 Aerial Oppression Unit", 23)
            stub.Advance(wait)
            for i = 1, #npcs do Loot({ Guid(npcs[i]) }) stub.Advance(20) end
        end)
    end
    check(HK8(22, { 150190 }), 1, "council, corpse looted after the lootless count: one attempt")
    check(HK8(2, { 150190 }), 1, "council, corpse looted at once: one attempt")
    check(HK8(2, { 150190, 155157 }), 1, "council, both corpses looted 20 s apart: one attempt")

    local pet = DropOf(150190, 169385)
    for _, npc in ipairs({ 150190, 155157 }) do
        local before = CountOf(pet)
        HK8(2, { npc })
        check(CountOf(pet) - before, 1, "council, corpse " .. npc .. ": every drop of the encounter counts")
    end
    -- A player's own drop on one NPC of the encounter counts whichever corpse is looted.
    WN.db.global.trackDB.custom = { npcs = { [150190] = { { type = "item", itemID = 990079, name = "Own", repeatable = true } } } }
    WN:RebuildTrackDB()
    local before = CountOf(DropOf(150190, 990079))
    HK8(2, { 155157 })
    check(CountOf(DropOf(150190, 990079)) - before, 1, "an own drop on the other NPC counts too")
    WN.db.global.trackDB.custom = {}
    WN:RebuildTrackDB()

    ZulGurub()
    check(Grow(mandokir, function()
        stub.Fire("ENCOUNTER_START", 1179, "Bloodlord Mandokir", 2, 5) stub.Advance(10)
        Loot({ Guid(999999, "GameObject") }) stub.Advance(10)
        stub.Fire("ENCOUNTER_END", 1179, "Bloodlord Mandokir", 2, 5, 0) stub.Advance(20)
    end), 0, "an object looted during a pull that wipes is no attempt")
    ZulGurub()
    check(Grow(mandokir, function()
        stub.Fire("ENCOUNTER_START", 1179, "Bloodlord Mandokir", 2, 5) stub.Advance(10)
        Loot({ Guid(999999, "GameObject") }) stub.Advance(0.2)
        stub.Fire("ENCOUNTER_END", 1179, "Bloodlord Mandokir", 2, 5, 1) stub.Advance(20)
    end), 1, "a chest opened just before the kill is reported still counts once")

    -- An object looted long before the kill must not use the kill up: the boss window names no source.
    local function FindAfter(before)
        ZulGurub()
        local seen = CountOf(mandokir)
        before()
        KillMandokir() stub.Advance(2)
        Loot({}, mandokir.itemID) stub.Advance(10)
        local latched, grown = Fns.IsItemMarkedObtained(mandokir.itemID), CountOf(mandokir) - seen
        WN.db.global.tryCounts.obtained[mandokir.itemID] = nil
        Fns.ClearTryCounterTransientKillMarks()
        stub.Advance(60)
        return latched, grown
    end
    local plain, plainGrown = FindAfter(function() end)
    check(plain, true, "control: a find in a window without sources is latched")
    for name, before in pairs({
        ["before the pull"] = function() Loot({ Guid(999111, "GameObject") }) stub.Advance(3) end,
        ["in a pull that wiped"] = function()
            stub.Fire("ENCOUNTER_START", 1179, "Bloodlord Mandokir", 2, 5) stub.Advance(5)
            Loot({ Guid(999111, "GameObject") }) stub.Advance(1)
            stub.Fire("ENCOUNTER_END", 1179, "Bloodlord Mandokir", 2, 5, 0) stub.Advance(1)
        end,
    }) do
        local latched, grown = FindAfter(before)
        check(latched, true, "object looted " .. name .. ": the find is latched")
        check(grown, plainGrown, "and the count is the one without the object")
    end
    ZulGurub()
    stub.Fire("ENCOUNTER_START", 1179, "Bloodlord Mandokir", 2, 5) stub.Advance(5)
    Loot({ Guid(999111, "GameObject") }) stub.Advance(50)
    stub.Fire("ENCOUNTER_END", 1179, "Bloodlord Mandokir", 2, 5, 1) stub.Advance(2)
    Loot({}, mandokir.itemID) stub.Advance(10)
    check(Fns.IsItemMarkedObtained(mandokir.itemID), true, "object looted 50 s before the kill: the find is latched")
    WN.db.global.tryCounts.obtained[mandokir.itemID] = nil
    Fns.ClearTryCounterTransientKillMarks()
    stub.Advance(60)
end

print("-- pickpocket / gathering casts that fail")
do
    Enter()
    local rare = DropOf(205490, 246264)
    local function Cast(spellID, castGUID, failedGUID)
        stub.Fire("UNIT_SPELLCAST_SENT", "player", "", castGUID, spellID)
        stub.Fire("UNIT_SPELLCAST_FAILED", "player", failedGUID, spellID)
        stub.Advance(1)
    end
    for name, spellID in pairs({ pickpocket = 921, skinning = 8613 }) do
        stub.Advance(60)
        check(Grow(rare, function() Cast(spellID, "Cast-1", "Cast-1") Loot({ Guid(205490) }) stub.Advance(20) end), 1,
            "a failed " .. name .. " does not hide the next corpse")
        stub.Advance(60)
        check(Grow(rare, function() Cast(spellID, "Cast-1", "Cast-2") Loot({ Guid(205490) }) stub.Advance(20) end), 0,
            "a second key press during " .. name .. " does not end the first")
    end
end

print("-- last-target fallback")
do
    ZulGurub()
    local corpse = Guid(MANDOKIR)
    check(Grow(mandokir, function()
        Target(corpse)
        KillMandokir() stub.Advance(1)
        Loot({ corpse }) stub.Advance(20)
        Target(Guid(52148))
        stub.Advance(20)
        Pull(1182, "Jin'do the Godbreaker", 2) stub.Advance(30)
    end), 1, "an unmapped boss does not count for the boss killed before it")
    UNITS.target = nil
end

print("-- several tracked corpses in one window")
local RARE_A, RARE_B = 137202, 205490
local dropA, dropB = DropOf(RARE_A, 163573), DropOf(RARE_B, 246264)
do
    Enter()
    stub.Advance(60)
    local b = CountOf(dropB)
    check(Grow(dropA, function() Loot({ Guid(RARE_A), Guid(RARE_B) }) stub.Advance(20) end), 1, "rare A counts")
    check(CountOf(dropB) - b, 1, "rare B beside it counts")

    b = CountOf(dropB)
    local g1, g2, g3 = Guid(RARE_A), Guid(RARE_A), Guid(RARE_B)
    check(Grow(dropA, function() Loot({ g1, g2, g3 }) stub.Advance(20) end), 2, "two corpses of A count twice")
    check(CountOf(dropB) - b, 1, "and B once")
    b = CountOf(dropB)
    check(Grow(dropA, function() Loot({ g1, g2, g3 }) stub.Advance(20) end), 0, "reopening the window adds nothing to A")
    check(CountOf(dropB) - b, 0, "nor to B")

    -- Two rares on different daily quests with a shared drop. Lowest ids, so the pick is stable.
    local ids = {}
    for npc, quest in pairs(RT.lockoutQuestsDB) do
        local d = RT.npcDropDB[npc]
        if type(quest) == "number" and RT.tryCounterNpcEligible[npc] and d and not RT.npcIDToEncounterID[npc]
            and not Fns.NpcEntryHasStatisticIds(d) and not d.dropDifficulty then ids[#ids + 1] = npc end
    end
    table.sort(ids)
    local n1, n2, shared
    for i = 1, #ids do
        for j = i + 1, #ids do
            if not shared and RT.lockoutQuestsDB[ids[i]] ~= RT.lockoutQuestsDB[ids[j]] then
                for _, x in ipairs(RT.npcDropDB[ids[i]]) do
                    for _, y in ipairs(RT.npcDropDB[ids[j]]) do
                        if not shared and x.itemID == y.itemID and x.type == "mount" and not x.dropDifficulty then
                            n1, n2, shared = ids[i], ids[j], x
                        end
                    end
                end
            end
        end
    end
    check(shared ~= nil, true, "control: two lockout rares share a mount")
    local q1, q2 = RT.lockoutQuestsDB[n1], RT.lockoutQuestsDB[n2]
    -- The kills just looted flip their quests, then both periods end.
    local function Reset()
        stub.SetQuestCompleted(q1, true) stub.SetQuestCompleted(q2, true) Fns.SyncLockoutState()
        stub.SetQuestCompleted(q1, false) stub.SetQuestCompleted(q2, false) Fns.SyncLockoutState() stub.Advance(200)
    end
    Reset()
    stub.chat = {}
    check(Grow(shared, function() Loot({ Guid(n1), Guid(n2) }) stub.Advance(20) end), 2,
        "a drop both rares can yield: one attempt per corpse")
    local lines = 0
    for i = 1, #stub.chat do if stub.chat[i]:find("item:" .. shared.itemID, 1, true) or stub.chat[i]:find(shared.name, 1, true) then lines = lines + 1 end end
    check(lines, 1, "and one chat line for it")
    Reset()
    stub.SetQuestCompleted(q1, true)
    Fns.SyncLockoutState() -- n1 was killed before this session
    check(Grow(shared, function()
        stub.SetQuestCompleted(q2, true)
        Loot({ Guid(n1), Guid(n2) }) stub.Advance(20)
    end), 1, "a locked rare beside a fresh one: only the fresh one counts")
    Reset()

    WN:SetTryCount("mount", select(2, Fns.GetTryCountTypeAndKey(dropA)), 7)
    b = CountOf(dropB)
    Loot({ Guid(RARE_A), Guid(RARE_B) }, 163573)
    stub.Advance(20)
    check(CountOf(dropB) - b, 1, "A yields its mount: B still counts its miss")
    check(CountOf(dropA) <= 8, true, "and A takes at most the attempt of this corpse")
end

print("-- zone farm")
do
    world.mapID = 25
    local drop = (RT.zoneDropDB[25].drops or RT.zoneDropDB[25])[1]
    stub.Advance(60)
    local g = { Guid(990001), Guid(990001), Guid(990002) }
    check(Grow(drop, function() Loot(g) stub.Advance(20) end), 3, "three corpses in one window: three attempts")
    check(Grow(drop, function() Loot(g) stub.Advance(20) end), 0, "reopened: none")
    check(Grow(drop, function() for _ = 1, 3 do Loot({ Guid(990001) }) stub.Advance(3) end end), 3, "three windows: three")
    local a = CountOf(dropB)
    check(Grow(drop, function() Loot({ Guid(990001), Guid(RARE_B) }) stub.Advance(20) end), 1,
        "a corpse with its own row is not a zone corpse")
    check(CountOf(dropB) - a, 1, "it counts for its own row")
    world.mapID = 1
end

print("-- late window guard")
do
    ZulGurub()
    KillMandokir() stub.Advance(1) Loot({ Guid(MANDOKIR) }) stub.Advance(1)
    Enter()
    check(Grow(DropOf(RARE_B, 246264), function() Loot({ Guid(RARE_B) }) stub.Advance(20) end), 1,
        "a rare looted within 10 s after a boss counts")
    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(1) Loot({ Guid(MANDOKIR) }) stub.Advance(1)
        Loot({ Guid(999999, "GameObject") }) stub.Advance(20)
    end), 1, "the chest of the same boss is still skipped")
    ZulGurub()
    check(Grow(mandokir, function()
        KillMandokir() stub.Advance(1) Loot({ Guid(MANDOKIR) }) stub.Advance(1)
        Loot({ stub.MarkSecret(Guid(KILNARA)) }) stub.Advance(20)
    end), 1, "a secret source is still skipped")
    stub.ClearSecrets()
end

print("-- statistic delta")
do
    local BOSS, ENC, STAT = 77325, 1704, 9365
    local drop = DropOf(BOSS)
    local tcType, key = Fns.GetTryCountTypeAndKey(drop)
    local function Kill(value) stub.SetStatistic(STAT, value) Pull(ENC, "Blackhand", 16) stub.Advance(40) end
    local function Start(value, count)
        Enter() Enter("raid", 16, 1205)
        stub.SetStatistic(STAT, value)
        Fns.SeedFromStatistics({}) stub.Advance(60)
        WN:SetTryCount(tcType, key, count)
    end
    Start(10, 60)
    check(Grow(drop, function() Kill(11) end), 1, "60 stored, statistic 10 to 11: 61")
    check(Grow(drop, function() Kill(12) Kill(13) end), 2, "two more kills: two more")
    check(Grow(drop, function() Fns.SeedFromStatistics({}) stub.Advance(60) end), 0, "a later full seed adds nothing")

    Start(20, 60)
    check(Grow(drop, function()
        stub.SetStatistic(STAT, 25)
        Fns.SeedFromStatistics({}) stub.Advance(60)
    end), 0, "a rise without a kill in this session (login) is not added on top")

    Start(30, 60)
    check(Grow(drop, function()
        stub.SetStatistic(STAT, 31)
        Pull(ENC, "Blackhand", 16)
        Fns.SeedFromStatistics({}) -- a full seed reads the kill before the reseed does
        stub.Advance(60)
    end), 1, "a seed between the kill and the reseed does not swallow it")

    WN.db.profile.notifications.syncTryCountDownToStatistics = true
    Start(40, 60)
    Kill(41)
    check(CountOf(drop), 41, "sync down keeps the counter equal to the statistic")
    WN.db.profile.notifications.syncTryCountDownToStatistics = false

    -- A character that never killed the boss: GetStatistic answers "--" until the first kill.
    Enter() Enter("raid", 16, 1205)
    for _, snap in pairs(WN.db.global.statisticSnapshots) do snap[key] = nil end
    stub.SetStatistic(STAT, "--")
    local other = Fns.ResolveMergedStatisticIdsForDrop(DropOf(69161))
    stub.SetStatistic(other[1], 1) -- proves the statistics are loaded, so "--" means never
    Fns.SeedFromStatistics({}) stub.Advance(60)
    WN:SetTryCount(tcType, key, 60)
    check(Grow(drop, function() Kill(1) end), 1, "the first ever kill of a character counts")

    -- The boss's chest is looted before the client's statistic has risen: chest and statistic are one kill.
    local CHEST = 193905
    local azure = DropOf(CHEST, 43952)
    local malygos, malygosEnc
    for enc, npcs in pairs(RT.encounterDB) do
        for i = 1, #npcs do
            for _, d in ipairs(RT.npcDropDB[npcs[i]] or {}) do
                if d.itemID == 43952 then malygos, malygosEnc = npcs[i], enc end
            end
        end
    end
    check(malygos ~= nil, true, "control: a mapped boss holds the chest's mount")
    local stats = Fns.ResolveMergedStatisticIdsForDrop(DropOf(malygos, 43952))
    Enter() Enter("raid", 4, 616)
    stub.SetStatistic(stats[1], 10)
    Fns.SeedFromStatistics({}) stub.Advance(60)
    local azureType, azureKey = Fns.GetTryCountTypeAndKey(azure)
    WN:SetTryCount(azureType, azureKey, 60)
    check(Grow(azure, function()
        Pull(malygosEnc, "Malygos", 4)
        stub.Advance(0.2)
        Loot({ Guid(CHEST, "GameObject") })
        stub.Advance(1)
        stub.SetStatistic(stats[1], 11)
        stub.Fire("CRITERIA_UPDATE")
        stub.Advance(60)
        Fns.SeedFromStatistics({}) stub.Advance(60)
    end), 1, "chest looted before the statistic rises: one attempt")
end

print("-- quick container opens")
do
    Enter()
    local CACHE = 152106
    local cache = RT.containerDropDB[CACHE]
    local drop = (cache.drops or cache)[1]
    local function Open(times, gap, lane)
        world.bagCounts[CACHE] = 20
        stub.Advance(30)
        return Grow(drop, function()
            for _ = 1, times do
                Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil)
                stub.Advance(0.1)
                world.bagCounts[CACHE] = world.bagCounts[CACHE] - 1
                if lane == "window" then
                    world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
                    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true)
                    stub.Advance(0.05) stub.Fire("LOOT_CLOSED")
                end
                stub.Advance(gap)
            end
            stub.Advance(10)
        end)
    end
    check(Open(5, 1.0), 5, "5 silent opens 1.1 s apart")
    check(Open(5, 0.4), 5, "5 silent opens 0.5 s apart")
    check(Open(5, 1.0, "window"), 5, "5 opens with a loot window, 1.1 s apart")
    check(Open(5, 0.4, "window"), 5, "5 opens with a loot window, 0.5 s apart")
    world.bagCounts[CACHE] = 5
    stub.Advance(30)
    check(Grow(drop, function()
        Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil) stub.Advance(0.2)
        Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil) stub.Advance(10)
    end), 0, "moving a cache is not an open")

    -- One open is several events (use hook, lock, unlock), and the item stays in the bags until its loot
    -- window closes. Chat lines follow the window.
    local slotItem
    C_Container.GetContainerItemID = function(bag, slot) return bag == 0 and slot == 1 and slotItem or nil end
    local function OpenByHand(windowSec, unlock, chatAfter)
        world.bagCounts[CACHE], slotItem = 2, CACHE
        stub.Fire("ITEM_LOCK_CHANGED", 0, 1) stub.Fire("ITEM_LOCK_CHANGED", 0, 1)
        stub.Advance(0.2)
        world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
        stub.Fire("LOOT_READY", false) stub.Fire("LOOT_OPENED", false, true)
        stub.Advance(windowSec - 0.2)
        if unlock == "before" then stub.Fire("ITEM_LOCK_CHANGED", 0, 1) end
        if unlock ~= "late" then world.bagCounts[CACHE] = 1 end
        stub.Fire("LOOT_CLOSED")
        if unlock == "after" then stub.Fire("ITEM_LOCK_CHANGED", 0, 1) end
        if unlock == "late" then
            stub.Advance(0.08) stub.Fire("ITEM_LOCK_CHANGED", 0, 1)
            stub.Advance(0.02) world.bagCounts[CACHE] = 1
        end
        stub.Advance(chatAfter)
        stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(2589) .. ".", "", "", "", "Tester")
        stub.Advance(10)
    end
    for _, windowSec in ipairs({ 0.5, 0.7, 0.8, 1.0, 1.4, 1.6, 3.0, 20 }) do
        for _, unlock in ipairs({ "none", "before", "after", "late" }) do
            for _, chatAfter in ipairs({ 0.05, 5 }) do
                stub.Advance(60)
                check(Grow(drop, function() OpenByHand(windowSec, unlock, chatAfter) end), 1,
                    ("window open %.1f s, unlock %s, chat after %.2f s: one attempt"):format(windowSec, unlock, chatAfter))
            end
        end
    end
    stub.Advance(60)
    check(Grow(drop, function()
        OpenByHand(1.0, "after", 0.05)
        Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil) stub.Advance(0.1)
        world.bagCounts[CACHE] = 0 stub.Advance(10)
    end), 2, "a silent open after a slow one still counts")

    -- Lag: the loot window opens after the bag check gave up on the use.
    local slotLocked
    C_Container.GetContainerItemInfo = function(bag, slot)
        return bag == 0 and slot == 1 and slotItem and { itemID = slotItem, isLocked = slotLocked } or nil
    end
    local function LateWindow(delay, hold, bag, slot)
        world.bagCounts[CACHE], slotItem = 5, CACHE
        Fns.ScheduleContainerOpenAttempt(CACHE, bag, slot) stub.Advance(delay)
        world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
        stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true)
        stub.Advance(hold)
        return function() world.bagCounts[CACHE] = 4 end
    end
    for _, delay in ipairs({ 0.5, 0.8, 1.0, 1.6, 2.5, 8 }) do
        for _, hold in ipairs({ 0.05, 3 }) do
            for _, bySlot in ipairs({ true, false }) do
                stub.Advance(60)
                slotLocked = true
                check(Grow(drop, function()
                    LateWindow(delay, hold, bySlot and 0 or nil, bySlot and 1 or nil)()
                    stub.Fire("LOOT_CLOSED") stub.Advance(30)
                end), 1, ("window %.1f s after the use, open %.2f s, slot %s: one attempt"):format(delay, hold, tostring(bySlot)))
            end
        end
    end
    stub.Advance(60)
    slotLocked = false
    check(Grow(drop, function()
        LateWindow(3, 0.1, 0, 1) stub.Fire("LOOT_CLOSED") stub.Advance(30)
    end), 0, "a moved cache does not take the window of another item")

    -- Any own loot, money or currency line can fall between the use and its window.
    local ORDERS = { { "line", "ready", "opened", "closed" }, { "ready", "line", "opened", "closed" },
        { "ready", "opened", "line", "closed" }, { "ready", "line", "closed", "opened" } }
    slotLocked = true
    for _, line in ipairs({ "LOOT", "MONEY", "CURRENCY" }) do
        for _, wait in ipairs({ 0.05, 0.3, 3 }) do
            for _, order in ipairs(ORDERS) do
                for _, bySlot in ipairs({ true, false }) do
                    stub.Advance(60)
                    world.bagCounts[CACHE], slotItem = 5, CACHE
                    local step = {
                        line = function()
                            stub.Fire("CHAT_MSG_" .. line, line == "LOOT" and "You receive loot: " .. Link(2589) .. "." or "You loot 3 Copper", "Tester")
                        end,
                        ready = function() stub.Fire("LOOT_READY", true) end,
                        opened = function() stub.Fire("LOOT_OPENED", true, true) end,
                        closed = function() world.bagCounts[CACHE] = 4 stub.Fire("LOOT_CLOSED") end,
                    }
                    check(Grow(drop, function()
                        Fns.ScheduleContainerOpenAttempt(CACHE, bySlot and 0 or nil, bySlot and 1 or nil)
                        world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
                        for i = 1, #order do stub.Advance(wait) step[order[i]]() end
                        stub.Advance(30)
                    end), 1, ("%s line, %s, %.2f s apart, slot %s: one attempt"):format(line, table.concat(order, "-"), wait, tostring(bySlot)))
                end
            end
        end
    end
    -- The line of one open must not swallow the next one.
    stub.Advance(60)
    world.bagCounts[CACHE], slotItem = 5, CACHE
    check(Grow(drop, function()
        for i = 1, 2 do
            Fns.ScheduleContainerOpenAttempt(CACHE, 0, 1) stub.Advance(0.1)
            if i == 1 then stub.Fire("CHAT_MSG_MONEY", "You loot 3 Copper") end
            world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
            stub.Advance(0.2) stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true)
            stub.Advance(0.3) world.bagCounts[CACHE] = 5 - i stub.Fire("LOOT_CLOSED") stub.Advance(1)
        end
        stub.Advance(20)
    end), 2, "a line in the first of two opens: two attempts")
    stub.Advance(60)
    check(Grow(drop, function()
        world.bagCounts[CACHE], slotItem = 5, CACHE
        Fns.ScheduleContainerOpenAttempt(CACHE, 0, 1) stub.Advance(0.1)
        stub.Fire("CHAT_MSG_MONEY", "You loot 3 Copper") stub.Advance(0.1)
        world.bagCounts[CACHE] = 4 stub.Advance(3)
        Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil) stub.Advance(1.5)
        world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
        stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true) stub.Advance(0.3)
        world.bagCounts[CACHE] = 3 stub.Fire("LOOT_CLOSED") stub.Advance(20)
    end), 2, "a silent open with a line, then a slow one used by name: two attempts")

    for _, kind in ipairs({ 67, 68 }) do
        stub.Advance(60)
        world.bagCounts[CACHE] = 5
        check(Grow(drop, function()
            stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", kind)
            Fns.ScheduleContainerOpenAttempt(CACHE, nil, nil) stub.Advance(0.2)
            world.bagCounts[CACHE] = 4 stub.Advance(20)
            stub.Fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", kind)
        end), 0, "depositing a cache at bank type " .. kind .. " is no open")
    end
end

print("-- chat lines of a container")
do
    Enter()
    local BOX = 122163
    local list = RT.containerDropDB[BOX].drops or RT.containerDropDB[BOX]
    local found, sibling, late = list[1], list[2], list[3]
    local function Chat(itemID) stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(itemID) .. ".", "", "", "", "Tester") end
    local function Open(...)
        stub.Advance(60)
        world.bagCounts[BOX] = 5
        Fns.ScheduleContainerOpenAttempt(BOX, nil, nil) stub.Advance(0.1)
        world.bagCounts[BOX] = 4
        for _, itemID in ipairs({ ... }) do Chat(itemID) stub.Advance(0.1) end
        stub.Advance(20)
    end
    check(Grow(sibling, function() Open(found.itemID, 2589, 2589) end), 1, "a find gives the other drops one miss")
    local before, siblingBefore = CountOf(late), CountOf(sibling)
    Open(2589, late.itemID, 2589)
    check(Fns.IsDropSettled(late), true, "junk first, then the find: it is found")
    check(CountOf(late), before, "and the miss of the junk line is taken back")
    check(CountOf(sibling) - siblingBefore, 1, "the other drops keep theirs")

    local repBox, rep
    for id, data in pairs(RT.containerDropDB) do
        for _, d in ipairs(data.drops or data) do
            if d.repeatable and (not repBox or id < repBox) then repBox, rep = id, d end
        end
    end
    BOX = repBox
    local t, k = Fns.GetTryCountTypeAndKey(rep)
    for _, order in ipairs({ { 2589, rep.itemID }, { rep.itemID, 2589 } }) do
        WN:SetTryCount(t, k, 10)
        Open(order[1], order[2])
        check(CountOf(rep), 0, "a repeatable find resets the counter, find " .. (order[1] == 2589 and "last" or "first"))
    end

    -- A money line counts the open, the window shows the find long after the line.
    BOX = 122163
    local shown, other = list[4], list[2]
    check(Fns.IsDropSettled(shown) or Fns.IsDropSettled(other), false, "control: both drops are not found yet")
    local shownBefore, otherBefore = CountOf(shown), CountOf(other)
    stub.Advance(60)
    world.bagCounts[BOX] = 5
    Fns.ScheduleContainerOpenAttempt(BOX, nil, nil) stub.Advance(0.1)
    world.bagCounts[BOX] = 4
    stub.Fire("CHAT_MSG_MONEY", "You loot 3 Copper") stub.Advance(4)
    world.lootSlots, world.lootSources = { { hasItem = true, link = Link(shown.itemID) } }, {}
    stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true) stub.Advance(0.3)
    world.bagCounts[BOX] = 4 stub.Fire("LOOT_CLOSED") stub.Advance(0.1)
    Chat(shown.itemID) stub.Advance(20)
    check(Fns.IsDropSettled(shown), true, "counted by a money line, found in the later window: it is found")
    check(CountOf(shown), shownBefore, "its miss is taken back")
    check(CountOf(other) - otherBefore, 1, "the other drops keep one attempt")

    -- The same with the item locked in its slot, an unlock event and a trailing loot line.
    local oldID, oldInfo, locked = C_Container.GetContainerItemID, C_Container.GetContainerItemInfo, true
    C_Container.GetContainerItemID = function(bag, slot) return bag == 0 and slot == 1 and BOX or nil end
    C_Container.GetContainerItemInfo = function(bag, slot)
        return bag == 0 and slot == 1 and { itemID = BOX, isLocked = locked } or nil
    end
    for _, hold in ipairs({ 0.5, 3, 8 }) do
        for _, gone in ipairs({ 0, 0.3 }) do
            stub.Advance(60)
            world.bagCounts[BOX], locked = 5, true
            check(Grow(other, function()
                Fns.ScheduleContainerOpenAttempt(BOX, 0, 1) stub.Fire("ITEM_LOCK_CHANGED", 0, 1) stub.Advance(0.3)
                stub.Fire("CHAT_MSG_MONEY", "You loot 3 Copper") stub.Advance(1)
                world.lootSlots, world.lootSources = { { hasItem = true, link = Link(2589) } }, {}
                stub.Fire("LOOT_READY", true) stub.Fire("LOOT_OPENED", true, true) stub.Advance(hold)
                stub.Fire("LOOT_CLOSED")
                locked = false
                stub.Fire("ITEM_LOCK_CHANGED", 0, 1) stub.Advance(gone)
                world.bagCounts[BOX] = 4 stub.Advance(0.05)
                Chat(2589) stub.Advance(30)
            end), 1, ("line before a window held %.1f s, item gone %.1f s after it: one attempt"):format(hold, gone))
        end
    end
    C_Container.GetContainerItemID, C_Container.GetContainerItemInfo = oldID, oldInfo
end

check(#stub.errors, 0, "no runtime errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
print(("\ntest_try_counter_lanes: %d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
