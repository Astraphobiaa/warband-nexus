--[[
    Warband Nexus - Try Counter lockout rares: which one the player was at, and which kill was counted
    (split from TryCounterService_Lockout). A quest flag alone proves no kill; these records do.
    Loaded before TryCounterService_Lockout.lua; uses ns.TryCounter.Runtime + TC.Fns.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime

assert(Fns and RT, "TryCounterService_LockoutTargets: load TryCounterService.lua first")

local GetServerTime = GetServerTime
local GetTime = GetTime
local IsInInstance = IsInInstance
local UnitGUID = UnitGUID
local issecretvalue = issecretvalue
local pairs = pairs
local type = type

-- The quest fallback asks 60 s after the flag; a rare seen before that was the kill.
local SEEN_TTL = 360

local npcSeenAt = {} -- [npcID] = GetTime() : last time this lockout rare was the target
local npcSeenGuid = {} -- [npcID] = GUID of that target
local oldCorpse = {} -- [questID] = GUID of a rare that lay dead when its quest opened
local targetNpcID -- the current target, when it is a lockout rare
local targetUnreadable = false -- the current target outdoors hides its GUID (Midnight secret value)
local unreadableSeenAt

---Lockout quests of an NPC. A single id is common, so it is returned as a value: no table per kill.
---@return table|nil list
---@return number|nil single
function Fns.LockoutQuestsOf(npcID)
    local questData = npcID and RT.lockoutQuestsDB[npcID]
    if type(questData) == "table" then return questData, nil end
    return nil, questData
end

---The target changed: remember which lockout rare the player was at. A flag without that is no kill.
---@param guid string|nil readable target GUID
function Fns.NoteLockoutTarget(guid)
    local now = GetTime()
    if targetNpcID then npcSeenAt[targetNpcID] = now end
    if targetUnreadable then unreadableSeenAt = now end
    targetNpcID, targetUnreadable = nil, false
    if guid then
        local npcID = Fns.GetNPCIDFromGUID(guid)
        if npcID and RT.lockoutQuestsDB[npcID] then
            targetNpcID = npcID
            npcSeenAt[npcID] = now
            npcSeenGuid[npcID] = guid
            Fns.LookAtLockoutQuests(npcID)
        end
        return
    end
    local raw = UnitGUID("target")
    if not (issecretvalue and issecretvalue(raw)) then return end
    -- Every instance hides GUIDs; only outdoors can the hidden target be a lockout rare.
    local inInstance = IsInInstance()
    if (issecretvalue and issecretvalue(inInstance)) or inInstance then return end
    targetUnreadable = true
    unreadableSeenAt = now
end

---The NPC of this quest the player was at, or nil: then the flag did not come from a kill.
---@return number|nil npcID
---@return string|nil guid nil when the target hid it
function Fns.SeenLockoutNpc(questID, fallbackNpcID)
    local now = GetTime()
    for npcID, at in pairs(npcSeenAt) do
        if npcID == targetNpcID or (now - at) < SEEN_TTL then
            local list, single = Fns.LockoutQuestsOf(npcID)
            for i = 1, list and #list or 1 do
                if (list and list[i] or single) == questID then return npcID, npcSeenGuid[npcID] end
            end
        end
    end
    if unreadableSeenAt and (targetUnreadable or (now - unreadableSeenAt) < SEEN_TTL) then
        -- One hidden target explains one kill.
        unreadableSeenAt, targetUnreadable = nil, false
        return fallbackNpcID
    end
    return nil
end

---The corpse an attempt of this NPC belongs to: the one being looted, else the last one targeted.
---@return string|nil guid
function Fns.LockoutCorpseOf(npcID)
    local sources = RT.lootSession.sourceGUIDs
    for i = 1, #(sources or {}) do
        local guid = sources[i]
        if not (issecretvalue and issecretvalue(guid)) and Fns.GetNPCIDFromGUID(guid) == npcID then return guid end
    end
    return npcSeenGuid[npcID]
end

---The quest opens again: rares seen before are no kill of the new period, and neither is the dead one still
---selected.
function Fns.ForgetLockoutSightings(questID)
    for npcID in pairs(npcSeenAt) do
        local list, single = Fns.LockoutQuestsOf(npcID)
        for i = 1, list and #list or 1 do
            if (list and list[i] or single) == questID then
                if npcID ~= targetNpcID then
                    npcSeenAt[npcID] = nil
                elseif Fns.SafeGetLootedUnitGUID("target") then
                    oldCorpse[questID] = npcSeenGuid[npcID]
                end
                break
            end
        end
    end
end

---Attempts of this character that survive a /reload:
---[questID] = { at = server time, flagged = boolean, guid = corpse|nil, sure = boolean }.
---Quest flags can load seconds after the login, and a corpse kept as target then reads as a new kill.
function Fns.GetLockoutUsedStore()
    local char = WarbandNexus.db and WarbandNexus.db.char
    if not char then return nil end
    char.tryCounterLockoutUsed = char.tryCounterLockoutUsed or {}
    char.tryCounterLockoutSince = char.tryCounterLockoutSince or GetServerTime()
    return char.tryCounterLockoutUsed
end

---@param usedAt number GetTime() of the kill
---@param flagged boolean the quest is completed; without it the record only covers the time until its flag
---@param sure boolean it certainly belongs to the period after the last reset
function Fns.SaveLockoutUse(questID, usedAt, flagged, guid, sure)
    local store = Fns.GetLockoutUsedStore()
    if not store then return end
    store[questID] = { at = GetServerTime() - (GetTime() - usedAt), flagged = flagged, guid = guid, sure = sure }
end

---Has this corpse already paid for this quest? Its flag can drop out and return, also across a /reload.
function Fns.IsCorpseOfLockoutUse(questID, guid)
    if guid and oldCorpse[questID] == guid then return true end
    local store = guid and Fns.GetLockoutUsedStore()
    local saved = store and store[questID]
    return saved and saved.guid == guid or false
end
