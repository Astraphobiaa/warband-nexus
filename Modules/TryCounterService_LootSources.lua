--[[
    Warband Nexus - Try Counter loot sources (which corpses of one loot window belong together)
    Area loot puts several corpses into one window. This file splits them by the NPC or encounter they
    belong to and says how many attempts one group is worth.
    Loaded after TryCounterService.lua; uses ns.TryCounter.Runtime + TC.Fns.
    DB tables are reassigned by LoadRuntimeSourceTables, so they are read as RT.* at the use site.
]]

local _, ns = ...

local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime

assert(Fns and RT and RT.processedGUIDs, "TryCounterService_LootSources: load TryCounterService.lua first")

local issecretvalue = issecretvalue
local math = math
local pairs = pairs
local table = table
local tonumber = tonumber
local tostring = tostring
local type = type

---Everything the encounter of this NPC can drop, each item once. Its NPCs share one attempt, so a row
---that only one of them lists must count whichever corpse is looted.
---@return table drops the NPC's own array when the others add nothing
function Fns.GetEncounterDrops(npcID)
    local own = RT.npcDropDB[npcID]
    local npcIDs = RT.encounterDB[RT.npcIDToEncounterID[npcID] or 0]
    if not own or not npcIDs or #npcIDs < 2 then return own end
    local seen, union = Fns.BuildItemIdSetFromDropList(own), nil
    for n = 1, #npcIDs do
        local drops = RT.tryCounterNpcEligible[npcIDs[n]] and RT.npcDropDB[npcIDs[n]]
        for i = 1, #(drops or {}) do
            local drop = drops[i]
            if drop.itemID and not seen[drop.itemID] then
                seen[drop.itemID] = true
                if not union then
                    union = {}
                    for j = 1, #own do union[j] = own[j] end
                end
                union[#union + 1] = drop
            end
        end
    end
    return union or own
end

---Corpses that must share one attempt share a key: council members, and rares behind one lockout quest.
local function GroupKeyOf(npcID, objectID)
    if not npcID then return "object" .. objectID end
    local encounterID = RT.npcIDToEncounterID[npcID]
    if encounterID then return "encounter" .. encounterID end
    local quest = RT.lockoutQuestsDB[npcID]
    if type(quest) == "table" then quest = quest[1] end
    return quest and ("quest" .. quest) or npcID
end

---Split the uncounted sources of a window by the tracked NPC they belong to. Each group is a match of its
---own ({ drops, matchedNpcID, lastMatchedObjectID, dedupGUID, guids }) with its own lockout, difficulty
---and dedup, so a locked or already counted rare says nothing about the one beside it.
---@param inInstance boolean|nil
---@return table|nil groups nil when the window holds one tracked source at most (the usual case)
function Fns.GroupTrackedLootSources(sourceGUIDs, inInstance)
    if not sourceGUIDs or #sourceGUIDs < 2 then return nil end
    local groups, byKey, untracked = {}, {}, nil
    for i = 1, #sourceGUIDs do
        local guid = sourceGUIDs[i]
        if type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) and not RT.processedGUIDs[guid] then
            local drops, npcID, objectID = Fns.MatchGuidExact(guid)
            if drops then
                local key = GroupKeyOf(npcID, objectID)
                local group = byKey[key]
                if not group then
                    group = { drops = drops, matchedNpcID = npcID, lastMatchedObjectID = objectID, dedupGUID = guid, guids = {} }
                    byKey[key] = group
                    groups[#groups + 1] = group
                end
                group.guids[#group.guids + 1] = guid
            elseif Fns.UnitGuidLooksLikeMobCorpse(guid) then
                untracked = untracked or {}
                untracked[#untracked + 1] = guid
            end
        end
    end
    if #groups == 0 then return nil end
    -- Ordinary mobs beside a tracked one still farm the zone's own drops.
    if untracked then
        local zone = { dedupGUID = untracked[1], guids = untracked }
        Fns.ResolveFromZone(zone, inInstance)
        if zone.drops then groups[#groups + 1] = zone end
    end
    return #groups > 1 and groups or nil
end

---Uncounted mob corpses without a drop row of their own (those are counted as that NPC).
local function CountZoneCorpses(sourceGUIDs)
    local n, seen = 0, {}
    for i = 1, #sourceGUIDs do
        local guid = sourceGUIDs[i]
        if Fns.UnitGuidLooksLikeMobCorpse(guid) and not seen[guid] and not Fns.IsLootGuidCounted(guid)
            and not Fns.LootEligibleNpcFromGuid(guid) and not Fns.IsFishingBobberNpcId(Fns.GetNPCIDFromGUID(guid)) then
            seen[guid] = true
            n = n + 1
        end
    end
    return n
end

function Fns.LootSourcesHaveUncountedCorpse(sources)
    for i = 1, #(sources or {}) do
        if Fns.UnitGuidLooksLikeMobCorpse(sources[i]) and not RT.processedGUIDs[sources[i]] then return true end
    end
    return false
end

---Does the window hold an uncounted corpse of a tracked NPC that is not part of the committed boss?
---@param committedKey string "encounter_<id>" or "inst_slot_<npcID>"
function Fns.LootSourcesHaveUncountedNpcOutside(sources, committedKey)
    local encounterID = tonumber(committedKey:match("^encounter_(%d+)$"))
    local slotNpcID = tonumber(committedKey:match("^inst_slot_(%d+)$"))
    if not encounterID and not slotNpcID then return false end
    for i = 1, #(sources or {}) do
        local guid = sources[i]
        local npcID = Fns.UnitGuidLooksLikeMobCorpse(guid) and not RT.processedGUIDs[guid] and Fns.LootEligibleNpcFromGuid(guid)
        if npcID and npcID ~= slotNpcID and not (encounterID and RT.npcIDToEncounterID[npcID] == encounterID) then
            return true
        end
    end
    return false
end

function Fns.BuildNpcIdsEligibleForDropItemSet(itemIdSet)
    local out = {}
    if not itemIdSet then return out end
    local any = false
    for _ in pairs(itemIdSet) do any = true; break end
    if not any then return out end
    for npcId, dt in pairs(RT.npcDropDB) do
        if RT.tryCounterNpcEligible[npcId] and type(dt) == "table" and Fns.NpcDropEntryContainsAnyItemSet(dt, itemIdSet) then
            out[#out + 1] = npcId
        end
    end
    return out
end

function Fns.CountCorpsesForMissedDropItems(allSourceGUIDs, itemIdSet)
    if not allSourceGUIDs or #allSourceGUIDs == 0 then return 0 end
    local anyItem = false
    for _ in pairs(itemIdSet or {}) do anyItem = true; break end
    if not anyItem then return 0 end
    local seen = {}
    local n = 0
    local candidateNpcIds
    for i = 1, #allSourceGUIDs do
        local g = allSourceGUIDs[i]
        -- Skip corpses a previous session already charged an attempt for (see
        -- CountCorpsesSharingDropTable): a merged window must only pay for its NEW sources.
        if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and not seen[g]
            and not Fns.IsLootGuidCounted(g) then
            seen[g] = true
            if not g:match("^GameObject") then
                local ok = false
                local nid = Fns.GetNPCIDFromGUID(g)
                if nid and RT.tryCounterNpcEligible[nid] and RT.npcDropDB[nid] then
                    if Fns.NpcDropEntryContainsAnyItemSet(RT.npcDropDB[nid], itemIdSet) then
                        ok = true
                    end
                end
                -- Substring fallback only for GUIDs the parser could not read: on a parsed GUID
                -- "-<npcID>-" can also match the server / instance / zone fields of another creature.
                if not ok and not nid and (g:match("^Creature") or g:match("^Vehicle")) then
                    -- Reads every drop table, so only for the GUID that needs it.
                    candidateNpcIds = candidateNpcIds or Fns.BuildNpcIdsEligibleForDropItemSet(itemIdSet)
                    for c = 1, #candidateNpcIds do
                        local npcId = candidateNpcIds[c]
                        local needle = "-" .. tostring(npcId) .. "-"
                        if g:find(needle, 1, true) and RT.npcDropDB[npcId] and Fns.NpcDropEntryContainsAnyItemSet(RT.npcDropDB[npcId], itemIdSet) then
                            ok = true
                            break
                        end
                    end
                end
                if ok then n = n + 1 end
            end
        end
    end
    return n
end

function Fns.CountCorpsesSharingDropTable(allSourceGUIDs, dropsTable)
    if not dropsTable or not allSourceGUIDs or #allSourceGUIDs == 0 then return 1 end
    local seen = {}
    local n = 0
    for i = 1, #allSourceGUIDs do
        local g = allSourceGUIDs[i]
        if type(g) == "string" and not (issecretvalue and issecretvalue(g)) then
            -- Already-counted corpses must not inflate the multiplier: loot A alone (+1, A marked),
            -- then a window merging A+B scored 2 and charged a second attempt for A.
            if not g:match("^GameObject") and not seen[g] and not Fns.IsLootGuidCounted(g) then
                seen[g] = true
                local d2 = Fns.MatchGuidExact(g)
                if d2 == dropsTable then
                    n = n + 1
                end
            end
        end
    end
    return math.max(1, n)
end

function Fns.CountUniqueLootSourcesForNpcID(allSourceGUIDs, npcID)
    if not npcID or not allSourceGUIDs or #allSourceGUIDs == 0 then return 0 end
    local needle = "-" .. tostring(npcID) .. "-"
    local seen = {}
    local n = 0
    for i = 1, #allSourceGUIDs do
        local g = allSourceGUIDs[i]
        if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and not seen[g]
            and not Fns.IsLootGuidCounted(g) then
            seen[g] = true
            if not g:match("^GameObject") then
                local nid = Fns.GetNPCIDFromGUID(g)
                if nid == npcID then
                    n = n + 1
                elseif not nid and (g:match("^Creature") or g:match("^Vehicle")) and g:find(needle, 1, true) then
                    -- unparsed GUID only: on a parsed one the needle can hit server/instance/zone fields
                    n = n + 1
                end
            end
        end
    end
    return n
end

---Open-world AoE farm: one loot window can merge N corpses of the same drop table, and each corpse
---is one attempt. Encounters, objects, lockout rares and statistic-backed rows always count 1.
---@param isZone boolean|nil the drops belong to the zone: every hostile corpse can hold them
function Fns.ComputeFarmCorpseMultiplier(drops, matchedNpcID, matchedEncounterID, lastMatchedObjectID, allSourceGUIDs, missedDrops, isZone)
    if not allSourceGUIDs or #allSourceGUIDs < 2 then return 1 end
    if isZone then return math.max(1, CountZoneCorpses(allSourceGUIDs)) end
    if not matchedNpcID or matchedEncounterID or lastMatchedObjectID or RT.lockoutQuestsDB[matchedNpcID] then return 1 end
    if drops and Fns.NpcEntryHasStatisticIds(drops) then return 1 end
    local tableMult = Fns.CountCorpsesSharingDropTable(allSourceGUIDs, drops)
    local npcMult = Fns.CountUniqueLootSourcesForNpcID(allSourceGUIDs, matchedNpcID)
    local tryItemSet = Fns.BuildItemIdSetFromDropList(missedDrops)
    local itemMult = Fns.CountCorpsesForMissedDropItems(allSourceGUIDs, tryItemSet)
    return math.max(1, tableMult, npcMult, itemMult)
end

function Fns.BuildSortedSourceFingerprint(guids)
    if not guids or #guids == 0 then return "" end
    local t = {}
    for i = 1, #guids do
        t[i] = guids[i]
    end
    table.sort(t)
    return table.concat(t, "\0")
end

---Identity of an open-world corpse set. Reopening the same set is not a new wave of kills.
---@return string|nil fingerprint nil for encounters, objects and statistic-backed rows
function Fns.BuildMergeFingerprint(ctx)
    local owner = ctx.isZone and "zone" or ctx.matchedNpcID
    if not owner or ctx.matchedEncounterID or ctx.lastMatchedObjectID then return nil end
    if ctx.drops and Fns.NpcEntryHasStatisticIds(ctx.drops) then return nil end
    if not ctx.allSourceGUIDs or #ctx.allSourceGUIDs == 0 then return nil end
    return tostring(owner) .. "\1" .. Fns.BuildSortedSourceFingerprint(ctx.allSourceGUIDs)
end
