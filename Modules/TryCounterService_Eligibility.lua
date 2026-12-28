--[[ Per-drop predicates: which drops make an NPC countable, and which lane counts a miss
     (TryCounterService satellite). Gates and statistic ids live on the drop, never on the array.
     Also the one place that decides whether a drop still counts, and when a found drop is released. ]]
local _, ns = ...

local WarbandNexus = ns.WarbandNexus

local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime
local V = RT and RT.vars

assert(Fns and RT, 'TryCounterService_Eligibility: load TryCounterService.lua first')

local issecretvalue = issecretvalue
local GetTime = GetTime
local pcall = pcall
local next = next
local wipe = wipe
local UnitFactionGroup = UnitFactionGroup
local UnitClass = UnitClass

---@param drop table|nil
---@return boolean
function Fns.DropHasStatisticIds(drop)
    return type(drop) == "table" and type(drop.statisticIds) == "table" and #drop.statisticIds > 0
end

---Any drop of this source is backed by a kill statistic.
function Fns.NpcEntryHasStatisticIds(drops)
    if type(drops) ~= "table" then return false end
    for i = 1, #drops do
        if Fns.DropHasStatisticIds(drops[i]) then return true end
    end
    return false
end

---Some raids got difficulties their kill statistics never learned (Ulduar): a kill there does not move them.
---@param difficultyID number|nil nil = none in particular: is there any difficulty the statistics miss
function Fns.IsStatisticBlind(drop, difficultyID)
    local blind = ns.CollectibleSourceDB_StatisticBlindDifficulties
    if not blind or not Fns.DropHasStatisticIds(drop) then return false end
    for i = 1, #drop.statisticIds do
        local missing = blind[drop.statisticIds[i]]
        if not missing or (difficultyID and not missing[difficultyID]) then return false end
    end
    return true
end

---Does a kill on this difficulty (nil = the current one) leave the drop's miss to its statistic?
function Fns.StatisticCountsKill(drop, difficultyID)
    if not Fns.DropHasStatisticIds(drop) then return false end
    if not Fns.IsStatisticBlind(drop) then return true end
    difficultyID = difficultyID or Fns.ResolveEncounterDifficultyForLootGating(true, nil, nil)
    return not (difficultyID and Fns.IsStatisticBlind(drop, difficultyID))
end

---Any countable drop of this source has no statistic for this kill, so its miss must come from the loot lanes.
---@param difficultyID number|nil nil = the current one
function Fns.NpcEntryHasStatlessDrop(drops, difficultyID)
    if type(drops) ~= "table" then return false end
    for i = 1, #drops do
        local d = drops[i]
        if type(d) == "table" and not d.guaranteed and not Fns.StatisticCountsKill(d, difficultyID) then return true end
    end
    return false
end

---New kill on a difficulty the statistics miss: a mark left by an earlier kill, which the statistic counted
---and no chest consumed, must not swallow this kill's live count.
function Fns.DropStaleReseedMarks(drops, difficultyID)
    for i = 1, #drops do
        local d = drops[i]
        if Fns.DropHasStatisticIds(d) and not Fns.StatisticCountsKill(d, difficultyID) then
            Fns.ConsumePendingStatReseed(Fns.GetTryCountTypeAndKey(d))
        end
    end
end

---Raid / dungeon: a statistic-backed miss is counted by the statistic sync, never by loot.
---Asked per drop, so a plain drop on the same boss still gets its own miss.
function Fns.IsMissOwnedByStatistics(drop)
    return Fns.DropHasStatisticIds(drop) and Fns.IsRaidOrDungeonInstance() and Fns.StatisticCountsKill(drop)
end

---Does this drop let its NPC be matched for try counting? A plain "item" row does not: it is a
---vendor / combine material with no known collectible behind it. One with yields or a quest-started
---collectible does. Shared trash is excluded by the caller (TRY_COUNTER_SHARED_TRASH_NPC).
function Fns.DropMakesNpcEligible(drop)
    if type(drop) ~= "table" or drop.pickpocket then return false end
    if drop.type == "mount" or drop.type == "pet" or drop.type == "toy" then return true end
    if drop.repeatable or drop.dropDifficulty or Fns.DropHasStatisticIds(drop) then return true end
    return (drop.yields and #drop.yields > 0) or (drop.questStarters and #drop.questStarters > 0) or false
end

---Is the drop closed to this character's faction or class? Then its kills are not attempts and its kill
---statistic is not a try count. An unreadable (or still neutral) character counts normally.
function Fns.IsDropForThisCharacter(drop)
    if drop.faction then
        local faction = UnitFactionGroup("player")
        if not (issecretvalue and issecretvalue(faction)) and (faction == "Alliance" or faction == "Horde")
            and faction ~= drop.faction then
            return false
        end
    end
    if drop.classID then
        local _, _, classID = UnitClass("player")
        if not (issecretvalue and issecretvalue(classID)) and classID and classID ~= drop.classID then return false end
    end
    return true
end

---Can looting a kill give this character the drop at all? Pickpocket-only toys never come from a
---corpse, and a covenant-limited drop not for another covenant. An unreadable covenant counts normally.
function Fns.IsDropLootableByPlayer(drop)
    if drop.pickpocket or not Fns.IsDropForThisCharacter(drop) then return false end
    local required = drop.covenantID
    if not required then return true end
    if not (C_Covenants and C_Covenants.GetActiveCovenantID) then return true end
    local ok, active = pcall(C_Covenants.GetActiveCovenantID)
    if not ok or (issecretvalue and issecretvalue(active)) or type(active) ~= "number" then return true end
    return active == required
end

---Overlay the player's own drops on a built-in source. Their statistic ids stay on the drop they were
---entered for, so the built-in drops of that NPC keep their own miss.
---@param target table runtime drop array (own copy, its drops may be shared)
---@param custom table saved custom drop array
function Fns.MergeCustomDrops(target, custom)
    local atByItemID = {}
    for i = 1, #target do
        local ex = target[i]
        if ex and ex.itemID then atByItemID[ex.itemID] = i end
    end
    for i = 1, #custom do
        local drop = custom[i]
        if drop and drop.itemID then
            local at = atByItemID[drop.itemID] or (#target + 1)
            local kept = target[at] or drop
            if Fns.DropHasStatisticIds(drop) and not Fns.DropHasStatisticIds(kept) then
                local clone = {}
                for k, v in pairs(kept) do clone[k] = v end
                clone.statisticIds = drop.statisticIds
                kept = clone
            end
            target[at] = kept
            atByItemID[drop.itemID] = at
        end
    end
end

-- IS THERE ANYTHING LEFT TO FARM? ----------------------------------------------------------------
-- IsCollectibleCollected answers "learned" and is what the UI browsers show. The predicates below answer
-- "does another kill still count": a mount in the bags is not learned, yet its hunt is over.

---The player's own override wins over the row, everywhere a row is asked.
---@param drop table
---@return boolean
function Fns.IsDropRepeatable(drop)
    local db = WarbandNexus.db and WarbandNexus.db.global
    local overrides = db and db.trackDB and db.trackDB.repeatableOverrides
    if overrides and next(overrides) and drop.itemID then
        local override = overrides[(drop.type or "") .. ":" .. drop.itemID]
        if override ~= nil then return override == true end
    end
    return drop.repeatable == true
end

local function AllCollected(list)
    for i = 1, #list do
        if not Fns.IsCollectibleCollected(list[i]) then return false end
    end
    return true
end

local function IsQuestDone(questID)
    if not C_QuestLog then return false end
    for i = 1, 2 do
        local read = i == 1 and C_QuestLog.IsQuestFlaggedCompleted or C_QuestLog.IsQuestFlaggedCompletedOnAccount
        if read then
            local ok, done = pcall(read, questID)
            if ok and not (issecretvalue and issecretvalue(done)) and done == true then return true end
        end
    end
    return false
end

---Everything this drop can lead to is learned. Holds for repeatable drops too: nobody needs another
---Crackling Shard once Alunira is collected.
function Fns.IsDropEndGoalCollected(drop)
    if drop.collectedQuestID and IsQuestDone(drop.collectedQuestID) then return true end
    if drop.yields and #drop.yields > 0 then return AllCollected(drop.yields) end
    local target = drop.tryCountReflectsTo
    if target and target.itemID ~= drop.itemID then
        return not Fns.IsDropRepeatable(target) and Fns.IsCollectibleCollected(target)
    end
    if drop.questStarters and #drop.questStarters > 0 then return AllCollected(drop.questStarters) end
    return false
end

-- Bags, bank, reagent bank and warband bank. Several lanes ask about the same drops in one loot event,
-- so an answer lives for one frame.
local heldStamp, heldCounts = -1, {}
---@return number|nil count nil = unreadable
local function CountHeld(itemID)
    local GetCount = C_Item and C_Item.GetItemCount
    if not GetCount or not itemID then return nil end
    local now = GetTime()
    if now ~= heldStamp then
        wipe(heldCounts)
        heldStamp = now
    end
    local count = heldCounts[itemID]
    if count == nil then
        local ok, n = pcall(GetCount, itemID, true, false, true, true)
        count = ok and not (issecretvalue and issecretvalue(n)) and tonumber(n) or false
        heldCounts[itemID] = count
    end
    return count or nil
end

---Can a zero count be trusted to include the warband bank? Unknown means no.
local function IsWarbandBankReadable()
    local bankType = Enum and Enum.BankType and Enum.BankType.Account
    if not (bankType and C_Bank and C_Bank.FetchBankLockedReason) then return false end
    local ok, reason = pcall(C_Bank.FetchBankLockedReason, bankType)
    if not ok or (issecretvalue and issecretvalue(reason)) then return false end
    return reason == nil or reason == (Enum.BankLockedReason and Enum.BankLockedReason.None)
end

---Is the journal's "not learned" a real answer, not an unresolved or secret one?
local function IsReadablyUnlearned(drop)
    local id = Fns.ResolveCollectibleID(drop)
    if not id then return false end
    local ok, state
    if drop.type == "mount" then
        ok, state = pcall(function() return (select(11, C_MountJournal.GetMountInfoByID(id))) end)
    elseif drop.type == "pet" then
        ok, state = pcall(C_PetJournal.GetNumCollectedInfo, id)
        if ok and not (issecretvalue and issecretvalue(state)) and state == 0 then state = false end
    elseif drop.type == "toy" then
        ok, state = pcall(PlayerHasToy, id)
    end
    return ok == true and not (issecretvalue and issecretvalue(state)) and state == false
end

---Latch a one-time drop as found: the hunt is over although the item may stay unlearned for weeks.
---The looter is remembered, because only that character can later tell that the item is gone.
function Fns.LatchDropObtained(drop)
    if not drop or not drop.itemID or Fns.IsDropRepeatable(drop) or not Fns.EnsureDB() then return end
    local itemID = drop.itemID
    Fns.MarkItemObtained(itemID)
    local record = { by = Fns.StatisticSnapshotStorageKey() }
    WarbandNexus.db.global.tryCounts.obtainedBy[itemID] = record
    -- "It is gone" needs "it was here" first. A slow delivery (mailbox, full bags) never gets that far.
    C_Timer.After(5, function()
        if (CountHeld(itemID) or 0) > 0 then record.held = true end
    end)
end

local BAGS_LOAD_SEC = 30 -- after a login or a loading screen the bags can still read as empty

---The looter no longer has the item anywhere and it is not learned: sold, mailed or traded away.
---Item-type drops are consumed on the way to their collectible, so they never release.
local function TryReleaseLatch(drop, tryCounts)
    local record = tryCounts.obtainedBy[drop.itemID]
    if type(record) ~= "table" or drop.type == "item" then return false end
    if not record.by or record.by ~= Fns.StatisticSnapshotStorageKey() then return false end
    local count = CountHeld(drop.itemID)
    if not count then return false end
    if count > 0 then
        record.held = true
        return false
    end
    if V.worldEnteredAt and (GetTime() - V.worldEnteredAt) < BAGS_LOAD_SEC then return false end
    if not record.held or not IsReadablyUnlearned(drop) or not IsWarbandBankReadable() then return false end
    tryCounts.obtained[drop.itemID] = nil
    tryCounts.obtainedBy[drop.itemID] = nil
    return true
end

---Learned, or already found once. Used where a list is searched for finds: an item that reached the
---bags a moment ago must still be announced there.
---@param drop table
---@return boolean
function Fns.IsDropSettled(drop)
    if not drop then return false end
    if Fns.IsDropRepeatable(drop) then return Fns.IsDropEndGoalCollected(drop) end
    if Fns.IsCollectibleCollected(drop) then
        -- A character-bound quest answers only here; the latch tells the other characters.
        if drop.collectedQuestID and Fns.EnsureDB()
            and WarbandNexus.db.global.tryCounts.obtained[drop.itemID] == nil then
            Fns.MarkItemObtained(drop.itemID)
        end
        return true
    end
    if not Fns.IsItemMarkedObtained(drop.itemID) or not Fns.EnsureDB() then return false end
    return not TryReleaseLatch(drop, WarbandNexus.db.global.tryCounts)
end

---Must this drop stop counting? Every place that raises a count asks this.
---@param drop table
---@return boolean
function Fns.IsDropAttemptDone(drop)
    if not drop then return false end
    if Fns.IsDropSettled(drop) then return true end
    if Fns.IsDropRepeatable(drop) or not Fns.EnsureDB() then return false end
    -- false = the player un-marked it by hand; the bags do not overrule that.
    if WarbandNexus.db.global.tryCounts.obtained[drop.itemID] == false then return false end
    if (CountHeld(drop.itemID) or 0) <= 0 then return false end
    Fns.LatchDropObtained(drop)
    return true
end

-- RESET ON OBTAIN --------------------------------------------------------------------------------

---Loot lanes only. The journal may report the same copy as "new" much later, when it is learned from the
---bags; the record tells that event the reset already happened (OnTryCounterCollectibleObtained).
function Fns.ResetTryCountOnObtain(collectibleType, tryKey)
    if not Fns.EnsureDB() then return end
    WarbandNexus.db.global.tryCounts.lootResets[collectibleType .. ":" .. tostring(tryKey)] = true
    WarbandNexus:ResetTryCount(collectibleType, tryKey)
end

function Fns.WasResetByLoot(collectibleType, id)
    local resets = WarbandNexus.db.global.tryCounts.lootResets
    if resets[collectibleType .. ":" .. tostring(id)] then return true end
    local itemID = WarbandNexus:GetItemIDForCollectible(collectibleType, id)
    return itemID ~= nil and resets[collectibleType .. ":" .. tostring(itemID)] == true
end
