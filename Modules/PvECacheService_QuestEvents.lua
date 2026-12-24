--[[
    Warband Nexus - PvE Cache Service: weekly quests finished during the session

    The PvE pass runs on Mythic+, vault, instance and delve events. None of them has to come when a
    weekly is turned in or its hidden quest is flagged, so it stayed "not done" until the next login.

    QUEST_TURNED_IN and QUEST_LOG_UPDATE are dispatched from EventManager.lua (AceEvent keeps one
    handler per event). QUEST_LOG_UPDATE comes in bursts: at most one look every MIN_INTERVAL, only at
    the quests still stored as not done, and a new reading only when one of them is done now.

    Retail only (scripts/build_flavor_tocs.py). Shared locals come from ns.PvECacheService._bind.
]]

local _, ns = ...

local B = assert(ns.PvECacheService and ns.PvECacheService._bind, "PvECacheService_QuestEvents: load Modules/PvECacheService.lua first")
local WarbandNexus = ns.WarbandNexus
local Constants = B.Constants
local ReadQuestFlag = B.ReadQuestFlag
local GetSessionCanonicalPvEKey = B.GetSessionCanonicalPvEKey
local BuildPvESignature = B.BuildPvESignature

-- The quest flag may trail the event a little (same wait as the PvE pass).
local SETTLE, MIN_INTERVAL = 1.0, 3.0

-- Field of the stored delve row -> quest. The bounty has a list of quests: IsBountifulDelveWeeklyDone.
local DELVE_QUESTS = {
    crackedKeystoneComplete = Constants.PVE_CRACKED_KEYSTONE_WEEKLY_QUEST_ID,
    nightmareTaskComplete = Constants.PVE_NIGHTMARE_TASK_WEEKLY_QUEST_ID,
    purgingVaultsComplete = Constants.PVE_PURGING_VAULTS_WEEKLY_QUEST_ID,
    delveNemesisComplete = Constants.PVE_DELVE_NEMESIS_WEEKLY_QUEST_ID,
}

local timer, lastRunAt = nil, nil

local function IsActive()
    return ns.Utilities and ns.Utilities:IsPvEVaultConsumerEnabled()
        and ns.CharacterService and ns.CharacterService:IsCharacterTracked(WarbandNexus)
end

local function HasNewDelveTask(row)
    if row.bountifulComplete ~= true and WarbandNexus:IsBountifulDelveWeeklyDone() then return true end
    for field, questID in pairs(DELVE_QUESTS) do
        if row[field] ~= true and ReadQuestFlag(questID) then return true end
    end
    return false
end

local function HasNewWorldBoss(row)
    local ids = Constants.PVE_WORLD_BOSS_WEEKLY_QUEST_IDS
    for i = 1, #ids do
        if row[ids[i]] ~= true and ReadQuestFlag(ids[i]) then return true end
    end
    return false
end

local function Run()
    timer = nil
    lastRunAt = GetTime()
    if not IsActive() then return end
    local cache = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.pveCache
    local charKey = GetSessionCanonicalPvEKey()
    if not charKey or not cache or not cache.delves or not cache.lockouts then return end

    local newTask = HasNewDelveTask(cache.delves.characters and cache.delves.characters[charKey] or {})
    local newBoss = HasNewWorldBoss(cache.lockouts.worldBosses and cache.lockouts.worldBosses[charKey] or {})
    if not newTask and not newBoss then return end

    local before = BuildPvESignature(cache, charKey)
    if newTask then WarbandNexus:UpdateDelvesData(charKey) end
    if newBoss then WarbandNexus:UpdateWorldBossKills(charKey) end
    WarbandNexus:SavePvECache()
    if BuildPvESignature(cache, charKey) ~= before then
        WarbandNexus:SendMessage(Constants.EVENTS.PVE_UPDATED)
    end
end

---A quest was turned in or the quest log changed (EventManager.lua).
function WarbandNexus:OnPvEQuestProgressChanged()
    -- A look is already owed; it reads live state when it runs.
    if timer or not IsActive() then return end
    local wait = lastRunAt and lastRunAt + MIN_INTERVAL - GetTime() or 0
    timer = C_Timer.NewTimer(math.max(SETTLE, wait), Run)
end
