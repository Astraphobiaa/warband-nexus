#!/usr/bin/env lua5.1
--[[
    When does a drop stop counting? Driven through the real shipped files.

    Player report: a mount dropped, was not learned, and the counter ran on until it was. A find in any
    lane now ends the hunt, "learned" stays a separate answer, and the latch opens again only when the
    looter provably no longer has the item.
    Run from the repo root:  luajit .github/scripts/test_try_counter_obtained.lua
]]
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
local ROOT = os.getenv("WN_ROOT") or "."

local checks, failures = 0, 0
local function check(got, want, msg)
    checks = checks + 1
    local good = got == want
    if not good then failures = failures + 1 end
    print((good and "  ok   " or "  FAIL ") .. msg .. (good and "" or ("  (got %s, want %s)"):format(tostring(got), tostring(want))))
end
---Old code has not every function: a missing one is a failed check, not a crash.
local function Ask(fn, ...)
    if not fn then return "missing" end
    return fn(...)
end

-- The journal resolves every mount item, as in the game.
local function MountOf(itemID) return itemID + 5000000 end
C_MountJournal.GetMountFromItem = MountOf

local seq = 0
local function Corpse(npc) seq = seq + 1 return ("Creature-0-0-0-0-%d-%012d"):format(npc, seq) end
local function Row(npc, itemID)
    for _, d in ipairs(RT.npcDropDB[npc]) do if d.itemID == itemID then return d end end
end
local function CountOf(drop)
    local tcType, key = Fns.GetTryCountTypeAndKey(drop)
    return WN:GetTryCount(tcType, key) or 0
end
local function Link(itemID) return "|Hitem:" .. itemID .. "::::::::::::::::|h[Loot]|h" end
local JUNK = 2589

local function ReleaseLockout(npc)
    local quest = RT.lockoutQuestsDB[npc]
    if type(quest) == "number" then stub.SetQuestCompleted(quest, false) end
    Fns.SyncLockoutState()
end
---@param route string "opened" | "closed" (fast auto-loot, item already in the bags) | "chat" (no window)
local function Kill(npc, itemID, route, inBags)
    stub.Advance(200)
    ReleaseLockout(npc)
    if route == "chat" then
        UNITS.target, DEAD.target = Corpse(npc), true
        if inBags then stub.world.bagCounts[itemID] = 1 end
        stub.Fire("CHAT_MSG_LOOT", "You receive loot: " .. Link(itemID), UnitName("player"))
        UNITS.target, DEAD.target = nil, nil
        stub.Advance(10)
        return
    end
    stub.world.lootSlots = { { hasItem = true, link = Link(itemID or JUNK) } }
    stub.world.lootSources = { { Corpse(npc), 1 } }
    stub.Fire("LOOT_READY", true)
    if route ~= "closed" then stub.Fire("LOOT_OPENED", true, false) stub.Advance(0.05) end
    if inBags then stub.world.bagCounts[itemID] = 1 end
    stub.Fire("LOOT_CLOSED")
    stub.Advance(10)
end
local function Delta(drop, npc, ...)
    local before = CountOf(drop)
    Kill(npc, ...)
    return CountOf(drop) - before
end
local function Forget(itemID)
    local tc = WN.db.global.tryCounts
    tc.obtained[itemID] = nil
    if tc.obtainedBy then tc.obtainedBy[itemID] = nil end
    stub.world.bagCounts[itemID] = nil
    stub.Advance(400)
end
local function ChatHas(text)
    for _, line in ipairs(stub.chat) do if line:find(text, 1, true) then return true end end
    return false
end

local TOPAZ, RUBY, RARE = 276549, 276803, 255087
local topaz, ruby = Row(RARE, TOPAZ), Row(RARE, RUBY)

print("[1] a mount that dropped and is not learned (tc-obtained-1)")
for _, route in ipairs({ "opened", "closed", "chat" }) do
    Forget(TOPAZ)
    -- chat resolves only an item with one owner; the Coiled Isle pool is shared
    if route == "chat" then RT.chatLootItemToNpc[TOPAZ], RT.chatLootTrackedItems[TOPAZ] = RARE, true end
    check(Delta(topaz, RARE), 1, route .. ": control, a miss counts")
    stub.chat = {}
    Kill(RARE, TOPAZ, route, true)
    check(ChatHas("You got"), true, route .. ": the find is announced although the bags already hold it")
    check(Delta(topaz, RARE), 0, route .. ": the next kill does not count")
    check(Delta(ruby, RARE), 1, route .. ": the other mount of the pool goes on")
    check(Fns.IsCollectibleCollected(topaz), false, route .. ": and the UI does not call it learned")
end

print("[2] found before the addon could see it: the bags decide")
Forget(TOPAZ)
stub.world.bagCounts[TOPAZ] = 1
check(Delta(topaz, RARE), 0, "a mount in the bags stops the count")
Forget(TOPAZ)
stub.MarkSecret(77)
stub.world.bagCounts[TOPAZ] = 77
check(Delta(topaz, RARE), 1, "a secret count is not an answer, so the kill counts")
stub.ClearSecrets()

print("[3] when the latch opens again")
local function Looted()
    Forget(TOPAZ)
    Kill(RARE, TOPAZ, "opened", true)
end
Looted()
stub.world.bagCounts[TOPAZ] = nil
check(Delta(topaz, RARE), 1, "sold: counting resumes for the looter")
Looted()
stub.world.bagCounts[TOPAZ] = nil
stub.world.accountBankLocked = 1
check(Delta(topaz, RARE), 0, "warband bank not readable: it may be there, still stopped")
stub.world.accountBankLocked = nil
local realCount = C_Item.GetItemCount
C_Item.GetItemCount = function() return nil end
check(Delta(topaz, RARE), 0, "item count not readable: still stopped")
C_Item.GetItemCount = realCount
local realInfo, SECRET = C_MountJournal.GetMountInfoByID, {}
C_MountJournal.GetMountInfoByID = function() return "x", nil, nil, nil, nil, nil, nil, nil, nil, nil, stub.MarkSecret(SECRET) end
check(Delta(topaz, RARE), 0, "journal answer secret: still stopped")
C_MountJournal.GetMountInfoByID = realInfo
stub.ClearSecrets()
local realKey = ns.Utilities.GetCharacterStorageKey
ns.Utilities.GetCharacterStorageKey = function() return "Alt-TestRealm" end
check(Delta(topaz, RARE), 0, "another character respects the find")
ns.Utilities.GetCharacterStorageKey = realKey
check(Delta(topaz, RARE), 1, "control: the looter releases it")

Forget(TOPAZ)
Kill(RARE, TOPAZ, "opened", false) -- the item goes to the mailbox: never seen in the bags
check(Delta(topaz, RARE), 0, "an item that never reached the bags is not 'gone'")
Looted()
WN:ClearItemObtained(TOPAZ)
check(Delta(topaz, RARE), 1, "the player's own un-mark wins over the bags")

print("[4] learned")
Looted()
stub.world.collectedMounts[topaz.mountID] = true
stub.world.bagCounts[TOPAZ] = nil
check(Delta(topaz, RARE), 0, "a learned mount does not count")
check(Fns.IsCollectibleCollected(topaz), true, "and reads as learned")
stub.world.collectedMounts[topaz.mountID] = nil
Forget(TOPAZ)

print("[5] both mounts of a pool move together on every lane (user: 97 against 127)")
for _, route in ipairs({ "opened", "closed" }) do
    local a, b = CountOf(topaz), CountOf(ruby)
    for _ = 1, 3 do Kill(RARE, nil, route) end
    check((CountOf(topaz) - a) .. "/" .. (CountOf(ruby) - b), "3/3", route .. " loot")
end
ReleaseLockout(RARE)
stub.Advance(400)
local a, b = CountOf(topaz), CountOf(ruby)
UNITS.target = Corpse(RARE)
stub.Fire("PLAYER_TARGET_CHANGED")
UNITS.target = nil
stub.SetQuestCompleted(RT.lockoutQuestsDB[RARE], true)
stub.Fire("QUEST_LOG_UPDATE")
stub.Advance(70)
check((CountOf(topaz) - a) .. "/" .. (CountOf(ruby) - b), "1/1", "kill known only from its quest")

-- Merektha: the egg is the item chat names, the Timereaver is the other drop of the same boss.
-- The Timewalking gate is not the subject and the stub has no instance difficulty, so it is lifted.
local timereaver = Row(133384, 133543)
local gate, gateIDs = timereaver.dropDifficulty, timereaver.difficultyIDs
timereaver.dropDifficulty, timereaver.difficultyIDs = nil, nil
a = CountOf(timereaver)
Kill(133384, 160832, "chat")
check(CountOf(timereaver) - a, 1, "chat names a repeatable drop: the boss's other drop still takes its miss")
timereaver.dropDifficulty, timereaver.difficultyIDs = gate, gateIDs

print("[6] repeatable drops end with what they lead to (tc-obtained-2, DROPS-01, tc-obtained-6)")
local MECHANICA, MECH_NPC = 234741, 230746
local mechanica = Row(MECH_NPC, MECHANICA)
local function OwnYields(drop, owned)
    for _, y in ipairs(drop.yields) do
        if y.type == "mount" then stub.world.collectedMounts[y.mountID or MountOf(y.itemID)] = owned or nil end
        if y.type == "toy" then stub.world.ownedToys[y.itemID] = owned or nil end
    end
end
local realPets = C_PetJournal.GetNumCollectedInfo
local realPetInfo = C_PetJournal.GetPetInfoByItemID
C_PetJournal.GetPetInfoByItemID = function(id) return "Pet", nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, id end
check(Delta(mechanica, MECH_NPC), 1, "Mechanica counts while a yield is missing")
stub.world.bagCounts[MECHANICA] = 5
check(Delta(mechanica, MECH_NPC), 1, "also with some in the bags: one is not enough")
OwnYields(mechanica, true)
C_PetJournal.GetNumCollectedInfo = function() return 1, 3 end
check(Delta(mechanica, MECH_NPC), 0, "all yields owned: stops")
OwnYields(mechanica, false)
C_PetJournal.GetNumCollectedInfo = realPets
local EGG, EGG_NPC = 94295, 70021
local egg = Row(EGG_NPC, EGG)
Kill(EGG_NPC)
check(CountOf(egg) > 0, true, "control: the egg has attempts")
Kill(EGG_NPC, EGG)
check(CountOf(egg), 0, "each egg starts a new count")
check(Delta(egg, EGG_NPC), 1, "and the next kill counts")
C_PetJournal.GetPetInfoByItemID = realPetInfo

print("[7] the Repeatable override decides everywhere (tc-obtained-3)")
Forget(TOPAZ)
WN.db.global.trackDB.repeatableOverrides = {}
WN:SetBuiltinRepeatable("mount", TOPAZ, true)
topaz = Row(RARE, TOPAZ)
stub.world.collectedMounts[topaz.mountID] = true
check(Delta(topaz, RARE), 1, "override on: a learned mount counts on")
Kill(RARE, TOPAZ, "opened")
check(CountOf(topaz), 0, "override on: a find resets the count")
check(Delta(topaz, RARE), 1, "and the hunt continues")
stub.world.collectedMounts[topaz.mountID] = nil
WN:SetBuiltinRepeatable("mount", TOPAZ, nil)
WN:SetBuiltinRepeatable("item", EGG, false)
Forget(EGG)
egg = Row(EGG_NPC, EGG)
Kill(EGG_NPC)
local kept = CountOf(egg)
Kill(EGG_NPC, EGG)
check(CountOf(egg) >= kept, true, "override off: a find does not reset the count")
check(Delta(egg, EGG_NPC), 0, "override off: the find ends the hunt")
check(RT.repeatableItemDrops[EGG], nil, "override off: the chat lane does not treat it as repeatable")
WN:SetBuiltinRepeatable("item", EGG, nil)
Forget(EGG)

print("[8] quest-learned drops and quest starters (tc-obtained-5, tc-obtained-7)")
local MANUSCRIPT, MANUSCRIPT_NPC = 201790, 189492
local manuscript = Row(MANUSCRIPT_NPC, MANUSCRIPT)
check(Ask(Fns.IsDropAttemptDone, manuscript), false, "the manuscript is open")
stub.world.accountQuests[manuscript.collectedQuestID] = true
check(Ask(Fns.IsDropAttemptDone, manuscript), true, "its quest is done on the account: finished")
stub.world.accountQuests[manuscript.collectedQuestID] = nil
stub.SetQuestCompleted(manuscript.collectedQuestID, true)
check(Fns.IsCollectibleCollected(manuscript), true, "done on this character: learned")
Ask(Fns.IsDropSettled, manuscript)
stub.SetQuestCompleted(manuscript.collectedQuestID, false)
check(Ask(Fns.IsDropAttemptDone, manuscript), true, "the next character, without the quest, knows it too")
local VIAL, VIAL_NPC = 225952, 216046
local vial = Row(VIAL_NPC, VIAL)
check(Delta(vial, VIAL_NPC), 1, "control: the vial counts")
stub.world.bagCounts[VIAL] = 1
check(Delta(vial, VIAL_NPC), 0, "the vial in the bags stops the count")
stub.world.bagCounts[VIAL] = nil
check(Delta(vial, VIAL_NPC), 0, "used up by its quest: still stopped")
Forget(VIAL)
local mechsuit = Row(213119, 226683) -- Mythic only, so asked directly
check(Ask(Fns.IsDropAttemptDone, mechsuit), false, "the mechsuit is open")
stub.world.bagCounts[226683] = 1
stub.Advance(1)
check(Ask(Fns.IsDropAttemptDone, mechsuit), true, "a quest-starter mechsuit in the bags is found")
Forget(226683)

print("[9] an attempt line queued before the find is stale")
Forget(TOPAZ)
Forget(RUBY)
WN:SetTryCount("mount", topaz.mountID, 293)
stub.Advance(200)
ReleaseLockout(RARE)
stub.world.lootSlots = { { hasItem = true, link = Link(JUNK) } }
stub.world.lootSources = { { Corpse(RARE), 1 } }
stub.chat = {}
stub.Fire("LOOT_READY", true)
stub.Fire("LOOT_OPENED", true, false)
stub.Advance(0.05)
stub.Fire("LOOT_CLOSED")
WN:OnTryCounterCollectibleObtained("x", { type = "mount", id = topaz.mountID, name = "Topaz Skyfang" })
stub.Advance(5)
local foundAt, staleAt, otherLine
for i, line in ipairs(stub.chat) do
    if line:find("You got", 1, true) then foundAt = i end
    if line:find("294 attempts for", 1, true) then staleAt = i end
    if line:find("attempts for", 1, true) and not line:find("294", 1, true) then otherLine = true end
end
check(foundAt ~= nil, true, "control: the find is announced")
check(staleAt, nil, "no '294 attempts' line after it")
check(otherLine, true, "the other mount of the pool still gets its line")

print("[10] learning a looted repeatable later keeps the attempts since (MISSED 3)")
Forget(TOPAZ)
WN:SetBuiltinRepeatable("mount", TOPAZ, true)
topaz = Row(RARE, TOPAZ)
Kill(RARE, TOPAZ, "opened", true)
check(CountOf(topaz), 0, "control: the loot reset the count")
for _ = 1, 4 do Kill(RARE) end
WN:OnTryCounterCollectibleObtained("x", { type = "mount", id = topaz.mountID, name = "Topaz Skyfang" })
check(CountOf(topaz), 4, "the journal event does not wipe the four misses")
WN:SetBuiltinRepeatable("mount", RUBY, true)
Kill(RARE)
WN:OnTryCounterCollectibleObtained("x", { type = "mount", id = ruby.mountID, name = "Ruby Writhe" })
check(CountOf(ruby), 0, "a copy no loot lane saw still resets")

print("[11] Rarity: a reset hunt stays reset (tc-obtained-8)")
local realMount = C_MountJournal.GetMountFromItem
C_MountJournal.GetMountFromItem = function(id) return id == TOPAZ and topaz.mountID or MountOf(id) end
WN:ResetTryCount("mount", topaz.mountID)
local entry = { itemId = TOPAZ, attempts = 500, lastAttempts = 500, enabled = true }
_G.Rarity = { db = { profile = { groups = { mounts = { topaz = entry } } } } }
WN.db.global.tryCounts.rarityImportBackup = { [TOPAZ] = 500 }
WN:SyncRarityMountAttemptsMax()
check(CountOf(topaz), 0, "Rarity's lifetime total does not come back")
WN:RestoreRarityImportBackup()
check(CountOf(topaz), 0, "nor from the backup")
entry.attempts = 507
WN:SyncRarityMountAttemptsMax()
check(CountOf(topaz), 7, "attempts since Rarity's last find do")
WN:ResetTryCount("mount", topaz.mountID)
check(WN.db.global.tryCounts.rarityImportBackup[TOPAZ], nil, "a reset clears the backup row")
WN:SetBuiltinRepeatable("mount", TOPAZ, nil)
topaz = Row(RARE, TOPAZ)
Forget(TOPAZ)
WN:SyncRarityMountAttemptsMax()
check(CountOf(topaz), 507, "a one-time mount keeps the full total")
_G.Rarity = nil
C_MountJournal.GetMountFromItem = realMount

print("[12] a statistic does not raise a finished hunt (tc-obtained-1)")
local statRow, statNpc
for npc, drops in pairs(RT.npcDropDB) do
    local d = drops[1]
    if #drops == 1 and d.type == "mount" and not d.repeatable and d.statisticIds and #d.statisticIds == 1
        and not RT.lockoutQuestsDB[npc] and (not statNpc or npc < statNpc) then statRow, statNpc = d, npc end
end
WN:ResetTryCount("mount", select(2, Fns.GetTryCountTypeAndKey(statRow)))
stub.SetStatistic(statRow.statisticIds[1], "20")
WN:ForceTryCounterStatisticsSync()
stub.Advance(20)
local seeded = CountOf(statRow)
check(seeded >= 20, true, "control: the statistic seeds an open hunt")
stub.world.bagCounts[statRow.itemID] = 1
stub.SetStatistic(statRow.statisticIds[1], "60")
WN:ForceTryCounterStatisticsSync()
stub.Advance(20)
check(CountOf(statRow), seeded, "in the bags: the total is frozen")
stub.world.bagCounts[statRow.itemID] = nil

print("[13] tooltip")
local fh = assert(io.open(ROOT .. "/Modules/TooltipService_GameTooltip.lua", "rb"))
local src = fh:read("*a"):gsub("^\239\187\191", "")
fh:close()
ns.UI_GetIconMarkup = function() return "<done>" end
ns.UI_RemapGameTooltipLineColor = function(r, g, b) return r, g, b end
assert(loadstring(src .. "\nns.TestInject = InjectCollectibleDropLines", "@tooltip"))("WarbandNexus", ns)
local function Tooltip(npc, drop)
    local lines = {}
    local tip = {
        AddLine = function(_, text) lines[#lines + 1] = tostring(text) end,
        AddDoubleLine = function(_, l, r) lines[#lines + 1] = tostring(l) .. " || " .. tostring(r) end,
    }
    ns.TestInject(tip, { drop }, npc)
    return table.concat(lines, "\n")
end
OwnYields(mechanica, true)
C_PetJournal.GetPetInfoByItemID = function(id) return "Pet", nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, id end
C_PetJournal.GetNumCollectedInfo = function() return 1, 3 end
local text = Tooltip(MECH_NPC, mechanica)
local first = text:match("([^\n]*||[^\n]*)")
check(first:find("<done>", 1, true) ~= nil and not first:find("attempts", 1, true), true, "all yields owned: shown as done, no counter")
OwnYields(mechanica, false)
C_PetJournal.GetNumCollectedInfo = realPets
C_PetJournal.GetPetInfoByItemID = realPetInfo
first = Tooltip(MECH_NPC, mechanica):match("([^\n]*||[^\n]*)")
check(first:find("attempts", 1, true) ~= nil, true, "control: open yields show the counter")
local reset = ns.L["TOOLTIP_NO_LOOT_UNTIL_RESET"]
local once
for npc in pairs(ns.CollectibleSourceDB.lockoutOnce) do if not once or npc < once then once = npc end end
stub.SetQuestCompleted(RT.lockoutQuestsDB[once], true)
check(Tooltip(once, topaz):find(reset, 1, true), nil, "a once-only rare promises no reset")
stub.SetQuestCompleted(RT.lockoutQuestsDB[RARE], true)
check(Tooltip(RARE, topaz):find(reset, 1, true) ~= nil, true, "control: a daily rare does")

print("[14] settings: the Repeatable checkbox")
fh = assert(io.open(ROOT .. "/Modules/UI/SettingsUI_Advanced.lua", "rb"))
src = fh:read("*a")
fh:close()
local from = src:find("local override = WarbandNexus:GetRepeatableOverride", 1, true)
local to = src:find("repeatableCheckbox:SetChecked", from, true)
local Checked = assert(loadstring("local WarbandNexus, info = ...\n" .. src:sub(from, to - 1) .. "\nreturn isRepeatable"))
local builtin = { type = "item", itemID = EGG, repeatable = true }
check(Checked(WN, builtin), true, "no override: the shipped value")
WN:SetBuiltinRepeatable("item", EGG, false)
check(Checked(WN, builtin), false, "switched off by the player: shown as off")
WN:SetBuiltinRepeatable("item", EGG, nil)

print("[15] no errors")
for i = 1, #stub.errors do print("  error: " .. tostring(stub.errors[i])) end
check(#stub.errors, 0, "no runtime errors")

print(("\n%d checks, %d failed"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
