--[[
    Warband Nexus - Try Counter: drops that come out of a gathering window.
    Every other lane skips mining, herb and skinning loot, so a tracked node or a skinned corpse is never taken
    for a kill, a chest or a catch. A drop marked `gather` in CollectibleSourceDB is the exception:
      "node"      the loot source is that ore vein or herb
      "vat"       the loot source is a world object that is fished in
      "skinning"  any corpse skinned in that zone
    Satellite of TryCounterService_LootSession.
]]
local _, ns = ...
local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime
local V = RT and RT.vars

assert(Fns and RT and V and Fns.CollectFishingDropsForZone,
    "TryCounterService_Gathering: load TryCounterService_LootSession.lua first")

local issecretvalue = issecretvalue

local GATHERED_TTL = 600
local gathered = {} -- [source GUID (vat: with its cast)] = time it was counted

local function ReadableGuid(guid)
    return type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) and guid or nil
end

---@return table|nil drops, string|nil guid the tracked node or vat among the sources of the window
local function FindGatherObject(sourceGUIDs)
    for i = 1, #(sourceGUIDs or {}) do
        local guid = ReadableGuid(sourceGUIDs[i])
        local objectID = guid and Fns.GetObjectIDFromGUID(guid)
        local drops = objectID and RT.objectDropDB[objectID]
        if drops and drops[1] and drops[1].gather then return drops, guid end
    end
end

---@return string|nil guid the corpse that was just skinned
local function FindSkinnedCorpse(sourceGUIDs)
    if not V.isProfessionLooting or TC.PROFESSION_LOOT_SPELLS[V.professionLootSpellID] ~= "skinning" then return nil end
    for i = 1, #(sourceGUIDs or {}) do
        local guid = ReadableGuid(sourceGUIDs[i])
        if guid and Fns.UnitGuidLooksLikeMobCorpse(guid) then return guid end
    end
end

---@return table drops, string|nil guid
local function ResolveGatherWindow(sourceGUIDs)
    local drops, guid = FindGatherObject(sourceGUIDs)
    if drops then return drops, guid end
    guid = FindSkinnedCorpse(sourceGUIDs)
    return guid and Fns.CollectFishingDropsForZone("skinning") or {}, guid
end

function Fns.IsTrackedGatherWindow(sourceGUIDs)
    return #ResolveGatherWindow(sourceGUIDs) > 0
end

---Full bags leave the rest in the node or corpse: opening it again is the same attempt. A vat keeps its GUID
---over many catches, so there the cast is part of the key.
local function AlreadyGathered(drops, guid)
    local key = drops[1].gather == "vat" and (guid .. "#" .. tostring(V.fishingCastSerial)) or guid
    local now = GetTime()
    for other, at in pairs(gathered) do
        if now - at > GATHERED_TTL then gathered[other] = nil end
    end
    if gathered[key] then return true end
    gathered[key] = now
    return false
end

function WarbandNexus:ProcessGatherLoot(lootRouteSource)
    local drops, guid = ResolveGatherWindow(RT.lootSession.sourceGUIDs)
    if #drops == 0 or AlreadyGathered(drops, guid) then return end

    local trackable = {}
    for i = 1, #drops do
        if Fns.IsDropLootableByPlayer(drops[i]) and not Fns.IsDropSettled(drops[i]) then
            trackable[#trackable + 1] = drops[i]
        end
    end
    if #trackable == 0 then return end

    if Fns.ShouldDeferLootOutcomeUntilClose(lootRouteSource or "opened") then
        Fns.StageDeferredLootSession({ kind = "fishing", trackable = trackable })
        return
    end
    Fns.ApplyFishingLootOutcomes(self, {
        trackable = trackable,
        found = Fns.BuildNpcLootFoundMap(trackable, RT.lootSession.numLoot, RT.lootSession.slotData),
        baselineTryCounts = Fns.CaptureTryCountBaselines(trackable),
    })
end
