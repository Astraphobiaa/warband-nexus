--[[
    Warband Nexus - Try Counter boss kill records (instance bosses with a drop no kill statistic counts)
    One record per encounter kill. It knows every NPC of the encounter, whether the attempt is counted,
    and owns the timer that counts a kill without loot. Loot, chat and the timer all settle the same
    record, so one kill is one attempt whichever corpse is looted, and however late.
    Loaded after TryCounterService.lua; uses ns.TryCounter.Runtime + TC.Fns.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime
local V = RT and RT.vars

assert(Fns and RT and V, "TryCounterService_KillRecord: load TryCounterService.lua first")

local GetTime = GetTime
local IsInInstance = IsInInstance
local GetInstanceInfo = GetInstanceInfo
local C_Timer = C_Timer
local issecretvalue = issecretvalue
local next = next
local pairs = pairs
local tonumber = tonumber

local FIRST_CHECK_SEC = 4
local RETRY_SEC = 6
local LAST_TARGET_TTL = 120

-- [npcID] = record of its last kill in this instance; all NPCs of one encounter share the table:
-- { npcIDs, encounterKey, difficultyID, instanceID, corpseGUID = string|nil, mayBeOld = true|nil,
--   counted = true|nil, closed = true|nil }
-- mayBeOld: no readable ENCOUNTER_START can end this record, so another corpse GUID does.
-- It lasts until the next pull or kill of the encounter or until another instance is entered: a corpse
-- stays lootable for the whole run, also after a release to a graveyard outside.
local bossKillByNpc = {}
RT.bossKillByNpc = bossKillByNpc

local function Forget(rec)
    rec.closed = true
    for i = 1, #rec.npcIDs do
        if bossKillByNpc[rec.npcIDs[i]] == rec then bossKillByNpc[rec.npcIDs[i]] = nil end
    end
end

local function CurrentInstanceID()
    local _, _, _, _, _, _, _, instanceID = GetInstanceInfo()
    if issecretvalue and issecretvalue(instanceID) then return nil end
    return instanceID
end

---The record of the boss a chest belongs to: its table lists one of the chest's items.
local function RecordForObject(objectID)
    local drops = objectID and RT.objectDropDB[objectID]
    if not drops or not next(bossKillByNpc) then return nil end
    local itemSet = Fns.BuildItemIdSetFromDropList(drops)
    for npcID, rec in pairs(bossKillByNpc) do
        if Fns.NpcDropEntryContainsAnyItemSet(RT.npcDropDB[npcID], itemSet) then return rec end
    end
    return nil
end

---The record a source belongs to. Outside its instance a record answers for nothing: an outdoor NPC or
---chest can share an item with the boss.
local function FindRecord(npcID, objectID)
    if not next(bossKillByNpc) then return nil end
    local rec = npcID and bossKillByNpc[npcID] or RecordForObject(objectID)
    if not rec then return nil end
    local here = CurrentInstanceID()
    if here and rec.instanceID and rec.instanceID ~= here then return nil end
    return rec
end

---Did this boss kill already get its attempt, from any NPC of the encounter and any lane?
---@param npcID number|nil
---@param objectID number|nil chest that may belong to the boss
---@param sourceGUID string|nil the looted corpse; tells two kills apart when the record may be old
function Fns.IsBossKillCounted(npcID, objectID, sourceGUID)
    local rec = FindRecord(npcID, objectID)
    if not rec or not rec.counted then return false end
    if rec.mayBeOld and rec.corpseGUID and sourceGUID and sourceGUID ~= rec.corpseGUID
        and Fns.GetNPCIDFromGUID(sourceGUID) == npcID and Fns.GetNPCIDFromGUID(rec.corpseGUID) == npcID then
        return false
    end
    return true
end

---A lane counted this source: the kill has its attempt and its timer stops. Fishing, container and
---zone loot has neither id and leaves every boss alone.
---@param sourceGUID string|nil the looted corpse: the record has none when the boss was not targeted
function Fns.MarkBossKillCounted(npcID, objectID, sourceGUID)
    local rec = FindRecord(npcID, objectID)
    if not rec then return end
    if npcID and sourceGUID and not rec.corpseGUID and Fns.GetNPCIDFromGUID(sourceGUID) == npcID then
        rec.corpseGUID = sourceGUID
    end
    rec.counted = true
    rec.closed = true
end

---A new pull of this encounter starts a new kill. Both arguments nil (secret payload): any record can be
---the previous kill of this boss, so none is forgotten but all may be old.
function Fns.ForgetBossKill(encounterID, encounterName)
    if not encounterID and not encounterName then
        for _, rec in pairs(bossKillByNpc) do rec.mayBeOld = true end
    end
    local npcIDs = encounterID and RT.encounterDB[encounterID] or encounterName and RT.encounterNameToNpcs[encounterName]
    for i = 1, #(npcIDs or {}) do
        local rec = bossKillByNpc[npcIDs[i]]
        if rec then Forget(rec) end
    end
end

---Loot misses of the whole encounter, each item once: council members can hold different drops.
local function CollectMisses(rec, encDiff)
    local missed, seen = {}, {}
    for n = 1, #rec.npcIDs do
        local npcID = rec.npcIDs[n]
        local drops = RT.tryCounterNpcEligible[npcID] and RT.npcDropDB[npcID]
        if drops and not Fns.IsLockoutDuplicate(npcID) then
            local trackable = Fns.FilterDropsByDifficulty(drops, encDiff)
            for i = 1, #trackable do
                local drop = trackable[i]
                -- Records exist for instance kills only, where a statistic owns its miss. The live
                -- instance is not asked: the player may stand outside already.
                if not seen[drop.itemID] and not Fns.StatisticCountsKill(drop, encDiff)
                    and not Fns.ShouldSkipMissIncrementForDrop(drop) and not Fns.IsDropAttemptDone(drop) then
                    seen[drop.itemID] = true
                    missed[#missed + 1] = drop
                end
            end
        end
    end
    return missed
end

---@param leaving boolean|nil the player just left the instance: this is the last chance to count
---@return boolean retry a loot window is still open: ask again later
local function CountWithoutLoot(rec, npcID, leaving)
    if not Fns.IsAutoTryCounterEnabled() or not Fns.EnsureDB() then return false end
    local _, killData = Fns.GetFreshEncounterKillForNpc(npcID)
    if not killData then return false end
    if V.lastTryCountSourceKey == rec.encounterKey and (V.lastTryCountSourceTime or 0) >= killData.time then
        return false
    end
    if not leaving and Fns.IsLootSessionPendingOrRecent(3) then return true end
    local encDiff = rec.resolvedDifficulty
    if not leaving then
        local inInst = IsInInstance()
        if issecretvalue and issecretvalue(inInst) then inInst = nil end
        encDiff = Fns.ResolveEncounterDifficultyForLootGating(inInst, killData.difficultyID or rec.difficultyID, nil)
    end
    local missed = CollectMisses(rec, encDiff)
    if #missed == 0 then return false end

    V.lastTryCountSourceKey = rec.encounterKey
    V.lastTryCountSourceTime = GetTime()
    Fns.TryCounterLootDebugDropLines(WarbandNexus, "EncounterLootless", missed, 1)
    Fns.ProcessMissedDrops(missed, { attemptTimes = 1 })
    rec.counted = true
    rec.closed = true
    -- The record is gone after a /reload; the saved ledger still knows the corpse.
    if rec.corpseGUID then Fns.MarkLootAttemptCountedForGuids(rec.corpseGUID) end
    for i = 1, #rec.npcIDs do
        Fns.CommitLockoutAttempt(rec.npcIDs[i])
        Fns.ClearEncounterRecentKillsForNpcId(rec.npcIDs[i])
    end
    RT.currentEncounterCache.consumed = true
    return false
end

---After a loading screen, before the kill entries are wiped. One inside the same instance (a teleport, a
---cinematic) changes nothing. Leaving counts a kill that still waits for its loot; the record stays, since
---the player may come back to the corpse. Another instance has no corpse of these bosses.
---@param inInstance boolean
function Fns.SettleBossKillsElsewhere(inInstance)
    local here = CurrentInstanceID()
    for npcID, rec in pairs(bossKillByNpc) do
        local elsewhere = inInstance and here and rec.instanceID and rec.instanceID ~= here
        if not inInstance or elsewhere then
            if not rec.closed then
                CountWithoutLoot(rec, rec.checkNpcID, true)
                rec.closed = true
            end
            if elsewhere then bossKillByNpc[npcID] = nil end
        end
    end
end

---Asks until nothing blocks the answer; the record closes with a loot commit, a new pull or on leaving,
---and the kill entry itself expires, so this ends.
local function CheckLater(rec, seconds)
    C_Timer.After(seconds, function()
        if not rec.closed and CountWithoutLoot(rec, rec.checkNpcID) then CheckLater(rec, RETRY_SEC) end
    end)
end

--- Boss drops without statisticIds (e.g. HK-8 Mythic mount): personal loot often skips LOOT_OPENED and
--- CHAT_MSG_LOOT lines are gear, not the mount item — count the kill if nothing else has.
---@param npcIDs table|nil every NPC of the encounter
function Fns.ScheduleEncounterLootlessMissFallback(npcID, difficultyID, encounterKey, npcIDs)
    npcID = tonumber(npcID)
    if not npcID or not encounterKey or not Fns.IsRaidOrDungeonInstance() then return end
    if issecretvalue and issecretvalue(difficultyID) then difficultyID = nil end
    if not Fns.NpcEntryHasStatlessDrop(RT.npcDropDB and RT.npcDropDB[npcID], difficultyID) then return end

    local rec = {
        npcIDs = npcIDs or { npcID },
        encounterKey = encounterKey,
        checkNpcID = npcID,
        difficultyID = difficultyID,
        resolvedDifficulty = Fns.ResolveEncounterDifficultyForLootGating(true, difficultyID, nil),
        instanceID = CurrentInstanceID(),
        -- ENCOUNTER_START cannot forget the record of a boss the tables do not map.
        mayBeOld = not RT.npcIDToEncounterID[npcID] or nil,
    }
    local target = RT.lastLootSourceGUID
    local targetNpcID = target and Fns.GetNPCIDFromGUID(target)
    for i = 1, #rec.npcIDs do
        local old = bossKillByNpc[rec.npcIDs[i]]
        if targetNpcID == rec.npcIDs[i] then rec.corpseGUID = target end
        -- Still the corpse of the kill before: this boss was never targeted.
        if old and old.corpseGUID == target then targetNpcID, rec.corpseGUID = nil, nil end
        if old then Forget(old) end
        bossKillByNpc[rec.npcIDs[i]] = rec
    end
    CheckLater(rec, FIRST_CHECK_SEC)
end

---ENCOUNTER_END for a boss the shipped tables do not map: a tracked NPC targeted a moment ago is the
---boss (custom tracked and new patch bosses).
---@param hasReadableID boolean the event named its encounter, so an NPC mapped to one is another boss
---@return number|nil npcID
function Fns.ResolveEncounterNpcFromLastTarget(hasReadableID)
    local guid = RT.lastLootSourceGUID
    if not guid or not RT.lastLootSourceTime or (GetTime() - RT.lastLootSourceTime) > LAST_TARGET_TTL then return nil end
    local npcID = Fns.GetNPCIDFromGUID(guid)
    if not npcID or not RT.tryCounterNpcEligible[npcID] or not RT.npcDropDB[npcID] then return nil end
    if hasReadableID and RT.npcIDToEncounterID[npcID] then return nil end
    -- Its attempt is already counted: this is the previous boss, not the one that just died.
    if RT.processedGUIDs[guid] or Fns.WasLootAttemptAlreadyCounted(guid) or Fns.IsBossKillCounted(npcID, nil, guid) then return nil end
    return npcID
end
