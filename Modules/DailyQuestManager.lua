--[[
    Warband Nexus - Daily Quest Manager
    Tracks daily, weekly, world quests, assignments, and zone events for Midnight
    Uses hardcoded quest IDs for reliable weekly tracking + live quest log scanning
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local Utilities = ns.Utilities
local function CmpQuestTitle(a, b)
    return (Utilities and Utilities.SafeLower and Utilities:SafeLower(a.title) or "") < (Utilities and Utilities.SafeLower and Utilities:SafeLower(b.title) or "")
end

-- AceEvent identity: WN_PLANS_UPDATED → refresh daily-plan presence cache (one handler)
local DailyQuestManagerEvents = {}

--- Rebuild `_hasDailyQuestPlanCache` and `_dailyQuestPlansByCharKey` in one pass over `db.global.plans`
local function SyncDailyQuestPlanIndexes()
    WarbandNexus._hasDailyQuestPlanCache = false
    local idx = WarbandNexus._dailyQuestPlansByCharKey
    if not idx then
        idx = {}
        WarbandNexus._dailyQuestPlansByCharKey = idx
    else
        for k in pairs(idx) do
            idx[k] = nil
        end
    end

    local db = WarbandNexus.db
    if not db or not db.global or not db.global.plans then return end
    local plans = db.global.plans
    local U = ns.Utilities
    if not (U and U.GetCharacterKey) then return end

    for i = 1, #plans do
        local p = plans[i]
        if p and p.type == "daily_quests" then
            WarbandNexus._hasDailyQuestPlanCache = true
            -- Method call: a dot call passed the name as self and raised, aborting the P0 init batch.
            local pk = U:GetCharacterKey(p.characterName, p.characterRealm)
            if pk and pk ~= "" then
                local arr = idx[pk]
                if not arr then
                    arr = {}
                    idx[pk] = arr
                end
                arr[#arr + 1] = p
            end
        end
    end
end

local function GetDailyQuestPlansForCharKey(charKey)
    if not charKey or charKey == "" then return nil end
    local idx = WarbandNexus._dailyQuestPlansByCharKey
    if not idx then return nil end
    return idx[charKey]
end

--- Resolve daily_quests plan for name+realm; index first, linear fallback (same-frame create before debounced rebuild)
local function FindDailyPlanForCharacter(characterName, characterRealm)
    local db = WarbandNexus.db
    if not db or not db.global or not db.global.plans then return nil end
    local plans = db.global.plans
    local U = ns.Utilities
    if not (U and U.GetCharacterKey) then return nil end
    local pk = U:GetCharacterKey(characterName, characterRealm)
    local list = GetDailyQuestPlansForCharKey(pk)
    if list then
        for i = 1, #list do
            local plan = list[i]
            if plan and plan.type == "daily_quests"
                and plan.characterName == characterName
                and plan.characterRealm == characterRealm then
                return plan
            end
        end
    end
    for i = 1, #plans do
        local plan = plans[i]
        if plan and plan.type == "daily_quests"
            and plan.characterName == characterName
            and plan.characterRealm == characterRealm then
            return plan
        end
    end
    return nil
end

-- UpdateDailyPlanProgress fires WN_PLANS_UPDATED per plan; coalesce index rebuild to one pass per frame burst
local dailyQuestIndexRebuildScheduled = false
local function RequestDailyQuestIndexRebuild()
    if dailyQuestIndexRebuildScheduled then return end
    dailyQuestIndexRebuildScheduled = true
    C_Timer.After(0, function()
        dailyQuestIndexRebuildScheduled = false
        SyncDailyQuestPlanIndexes()
    end)
end

-- PEW: coalesce delayed plan rescans when several PLAYER_ENTERING_WORLD bursts arrive close together.
local dailyQuestLoginRescanTimer = nil

-- MIDNIGHT ZONE DATA

local MIDNIGHT_MAPS = {
    [2393] = "Silvermoon",
    [2395] = "Eversong Woods",
    [2424] = "Isle of Quel'Danas",
    [2413] = "Harandar",
    [2437] = "Zul'Aman",
    [2405] = "Voidstorm",
    -- Midnight 12.1 (Curse of Ula'tek). Coiled Isle hangs off Quel'Thalas (2512 -> 2537) and the
    -- Vaults hang off the isle (2509 -> 2512); both carry their own task quests, and
    -- GetQuestsForPlayerByMapID only reports quests pinned to the map it was asked about, so the
    -- sub-zone needs its own entry to be seen at all.
    [2512] = "The Coiled Isle",
    [2509] = "Vaults of Atal'Utek",
}

local MIDNIGHT_MAP_SET = {}
local MIDNIGHT_MAPS_LIST = {}
for mapID in pairs(MIDNIGHT_MAPS) do
    MIDNIGHT_MAP_SET[mapID] = true
    MIDNIGHT_MAPS_LIST[#MIDNIGHT_MAPS_LIST + 1] = mapID
end
ns.MIDNIGHT_MAPS_FOR_SA = MIDNIGHT_MAPS_LIST

-- KNOWN QUESTS (MidnightQuestCatalog — reliable weekly / content-event tracking)

local KNOWN_WEEKLY_QUESTS = (ns.MidnightQuestCatalog and ns.MidnightQuestCatalog.GetEntries and ns.MidnightQuestCatalog.GetEntries()) or {}
local KNOWN_QUEST_LOOKUP = (ns.MidnightQuestCatalog and ns.MidnightQuestCatalog.GetLookup and ns.MidnightQuestCatalog.GetLookup()) or {}

-- QUEST CATEGORIES

local QUEST_CATEGORIES = {
    { key = "weeklyQuests",    order = 1 },
    { key = "worldQuests",     order = 2 },
    { key = "assignments",     order = 3 },
    { key = "dailyQuests",     order = 4 },
    { key = "events",          order = 5 },
}

local CATEGORY_DISPLAY = {
    weeklyQuests = {
        name  = function() return (ns.L and ns.L["QUEST_CAT_WEEKLY"]) or "Weekly Quests" end,
        iconKey = "quest_weekly",  -- ns.UI_ICONS key
        color = { 0.90, 0.70, 0.20 },
    },
    worldQuests = {
        name  = function() return (ns.L and ns.L["QUEST_CAT_WORLD"]) or "World Quests" end,
        atlas = "worldquest-icon",
        color = { 0.30, 0.80, 1.00 },
    },
    assignments = {
        name  = function() return (ns.L and ns.L["VAULT_SLOT_SA"]) or "Assignments" end,
        iconKey = "quest_important",
        color = { 1.00, 0.55, 0.20 },
    },
    dailyQuests = {
        name  = function() return (ns.L and ns.L["QUEST_CAT_DAILY"]) or "Daily Quests" end,
        iconKey = "quest_daily",
        color = { 0.40, 0.90, 0.40 },
    },
    events = {
        name  = function() return (ns.L and ns.L["QUEST_CAT_CONTENT_EVENTS"]) or "Content Events" end,
        atlas = "worldquest-questmarker-epic",
        color = { 0.80, 0.50, 1.00 },
    },
}

ns.QUEST_CATEGORIES = QUEST_CATEGORIES
ns.CATEGORY_DISPLAY = CATEGORY_DISPLAY

local Tracking = ns.DailyQuestManagerTracking
local function NormalizeQuestTypes(questTypes)
    if Tracking and Tracking.NormalizeQuestTypes then
        return Tracking.NormalizeQuestTypes(questTypes)
    end
    return questTypes or {}
end

-- QUEST FLAG HELPERS

local function IsSecretValue(value)
    return issecretvalue and issecretvalue(value)
end

local function CheckSingleQuestDone(questID)
    if not questID or not C_QuestLog then return false end

    if C_QuestLog.IsQuestFlaggedCompleted then
        local ok, result = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
        if ok and result == true then return true end
    end

    if C_QuestLog.IsComplete then
        local ok, result = pcall(C_QuestLog.IsComplete, questID)
        if ok and result == true then return true end
    end

    if C_QuestLog.ReadyForTurnIn then
        local ok, result = pcall(C_QuestLog.ReadyForTurnIn, questID)
        if ok and result == true then return true end
    end

    return false
end

local function IsQuestDone(questID)
    if CheckSingleQuestDone(questID) then return true end

    local known = KNOWN_QUEST_LOOKUP[questID]
    if known and known.alternateIDs then
        local alts = known.alternateIDs
        for ai = 1, #alts do
            if CheckSingleQuestDone(alts[ai]) then return true end
        end
    end

    return false
end

-- Per-character weekly completion (Weekly Progress plans are per alt).
-- Persisted in plan.charWeeklyProgress (resets each weekly reset). Warband/account weeklies
-- rely on QUEST_TURNED_IN + in-log only; character weeklies also seed from IsQuestFlaggedCompleted
-- while that alt is logged in (then persisted so other tabs stay accurate).
local WEEK_SECONDS = 7 * 24 * 60 * 60

local function GetWeekStartEpoch()
    if not (C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset) then return nil end
    local ok, secs = pcall(C_DateAndTime.GetSecondsUntilWeeklyReset)
    secs = ok and tonumber(secs) or nil
    if not secs or secs <= 0 or secs > WEEK_SECONDS then return nil end
    local now = (GetServerTime and GetServerTime()) or time()
    local start = now + secs - WEEK_SECONDS
    if ns.NormalizeResetEpoch then start = ns.NormalizeResetEpoch(start) end
    return start
end

local function ResolvePlanCharKey(plan)
    if not plan or not ns.Utilities or not ns.Utilities.GetCharacterKey then return nil end
    local pk = ns.Utilities:GetCharacterKey(plan.characterName, plan.characterRealm)
    if pk and ns.Utilities.GetCanonicalCharacterKey then
        pk = ns.Utilities:GetCanonicalCharacterKey(pk) or pk
    end
    return pk
end

local function IsPlanForLoggedInCharacter(plan)
    if not plan or not ns.Utilities then return false end
    local planKey = ResolvePlanCharKey(plan)
    local cur = (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(WarbandNexus))
        or (ns.Utilities.GetCharacterKey and ns.Utilities:GetCharacterKey())
    if cur and ns.Utilities.GetCanonicalCharacterKey then
        cur = ns.Utilities:GetCanonicalCharacterKey(cur) or cur
    end
    return planKey and cur and planKey == cur
end

local function EnsurePlanCharWeeklyProgress(plan)
    if not plan then return nil end
    if type(plan.charWeeklyProgress) ~= "table" then
        plan.charWeeklyProgress = { weekStart = 0, questIDs = {} }
    end
    local bucket = plan.charWeeklyProgress
    if type(bucket.questIDs) ~= "table" then
        bucket.questIDs = {}
    end
    -- Wipe only when the stored week is strictly older. The old `~=` test also fired on the
    -- +-1s jitter of `now + secondsUntilReset` (and on rows stored unrounded by older builds),
    -- wiping recorded warband weeklies mid-week; those are only ever re-recorded on turn-in.
    local weekStart = GetWeekStartEpoch()
    if weekStart then
        local stored = tonumber(bucket.weekStart) or 0
        if ns.NormalizeResetEpoch then stored = ns.NormalizeResetEpoch(stored) or 0 end
        if stored < weekStart then
            wipe(bucket.questIDs)
        end
        bucket.weekStart = weekStart
    end
    return bucket
end

local function MarkQuestRecordedForPlan(plan, questID)
    if not plan or not questID then return end
    local bucket = EnsurePlanCharWeeklyProgress(plan)
    bucket.questIDs[questID] = true
    local known = KNOWN_QUEST_LOOKUP[questID]
    if known then
        if known.questID then
            bucket.questIDs[known.questID] = true
        end
        if known.alternateIDs then
            for ai = 1, #known.alternateIDs do
                bucket.questIDs[known.alternateIDs[ai]] = true
            end
        end
    end
end

local function IsQuestRecordedForPlan(plan, questID)
    if not plan or not questID then return false end
    local bucket = EnsurePlanCharWeeklyProgress(plan)
    if bucket.questIDs[questID] then return true end
    local known = KNOWN_QUEST_LOOKUP[questID]
    if known and known.alternateIDs then
        for ai = 1, #known.alternateIDs do
            if bucket.questIDs[known.alternateIDs[ai]] then return true end
        end
    end
    return false
end

-- Per-plan weekly bucket helpers, exposed for .github/scripts regression tests.
ns.DailyQuestManagerPlanWeekly = {
    EnsurePlanCharWeeklyProgress = EnsurePlanCharWeeklyProgress,
    IsQuestRecordedForPlan = IsQuestRecordedForPlan,
}

local function IsQuestLiveCompleteInLog(questID)
    if not questID or not C_QuestLog or not C_QuestLog.GetLogIndexForQuestID then return false end
    local ok, logIndex = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
    if not ok or not logIndex or logIndex <= 0 then return false end
    if C_QuestLog.IsComplete then
        local ok2, done = pcall(C_QuestLog.IsComplete, questID)
        if ok2 and done == true then return true end
    end
    if C_QuestLog.ReadyForTurnIn then
        local ok3, done = pcall(C_QuestLog.ReadyForTurnIn, questID)
        if ok3 and done == true then return true end
    end
    return false
end

--- True when Blizzard marks the quest complete for the **logged-in** character this week.
--- Do not use for account/warband weeklies — IsQuestFlaggedCompleted reflects warband lockout.
local function IsWarbandScopedQuest(questID)
    if not questID or not C_QuestLog or not C_QuestLog.IsAccountQuest then return false end
    local ok, isAccount = pcall(C_QuestLog.IsAccountQuest, questID)
    return ok and isAccount == true
end

local function IsQuestFlaggedCompleteForSession(questID)
    if not questID or not C_QuestLog or not C_QuestLog.IsQuestFlaggedCompleted then return false end
    if IsWarbandScopedQuest(questID) then return false end
    local ok, done = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
    return ok and done == true
end

local function IsQuestLiveCompleteForSession(questID)
    if IsQuestLiveCompleteInLog(questID) then return true end
    if IsQuestFlaggedCompleteForSession(questID) then return true end
    return false
end

--- Seed plan.charWeeklyProgress from this character's completed-quest cache (current week/weeklies).
local function BackfillPlanWeeklyFromCompletedLog(plan)
    if not plan or not IsPlanForLoggedInCharacter(plan) then return end
    if not C_QuestLog or not C_QuestLog.GetAllCompletedQuestIDs then return end
    local ok, completed = pcall(C_QuestLog.GetAllCompletedQuestIDs)
    if not ok or type(completed) ~= "table" then return end
    for i = 1, #completed do
        local qid = completed[i]
        if type(qid) == "number" and qid > 0 and KNOWN_QUEST_LOOKUP[qid] then
            MarkQuestRecordedForPlan(plan, qid)
        end
    end
end

--- Catalog / weekly / event rows: completion for this plan's character only.
local function IsCatalogQuestCompleteForPlan(plan, questID, known)
    if not plan or not questID then return false end
    if IsQuestRecordedForPlan(plan, questID) then return true end
    if known and known.alternateIDs then
        for ai = 1, #known.alternateIDs do
            if IsQuestRecordedForPlan(plan, known.alternateIDs[ai]) then return true end
        end
    end
    if not IsPlanForLoggedInCharacter(plan) then
        return false
    end
    if IsQuestLiveCompleteForSession(questID) then
        MarkQuestRecordedForPlan(plan, questID)
        return true
    end
    if known and known.alternateIDs then
        for ai = 1, #known.alternateIDs do
            local altID = known.alternateIDs[ai]
            if IsQuestLiveCompleteForSession(altID) then
                MarkQuestRecordedForPlan(plan, questID)
                return true
            end
        end
    end
    return false
end

local PLAN_SCOPED_CATEGORIES = {
    weeklyQuests = true,
    events = true,
}

local function ApplyPlanScopedCompletion(plan, quests)
    if not plan or not quests then return end
    for ci = 1, #QUEST_CATEGORIES do
        local catKey = QUEST_CATEGORIES[ci].key
        if PLAN_SCOPED_CATEGORIES[catKey] then
            local list = quests[catKey]
            if list then
                for i = 1, #list do
                    local q = list[i]
                    if q and q.questID then
                        local known = KNOWN_QUEST_LOOKUP[q.questID]
                        q.isComplete = IsCatalogQuestCompleteForPlan(plan, q.questID, known)
                    end
                end
            end
        end
    end
end

local function PostProcessEventGroups(quests)
    local eventList = quests and quests.events
    if not eventList or #eventList == 0 then return end
    local groupSubs = {}
    local groupMains = {}
    for i = 1, #eventList do
        local q = eventList[i]
        local grp = q.eventGroup
        if grp then
            if q.isSubQuest then
                if not groupSubs[grp] then groupSubs[grp] = {} end
                groupSubs[grp][#groupSubs[grp] + 1] = q
            else
                if not groupMains[grp] then groupMains[grp] = {} end
                groupMains[grp][#groupMains[grp] + 1] = q
            end
        end
    end
    for _, mains in pairs(groupMains) do
        local grp = mains[1] and mains[1].eventGroup
        local subs = grp and groupSubs[grp]
        local allSubsDone = false
        if subs and #subs > 0 then
            allSubsDone = true
            for i = 1, #subs do
                if not subs[i].isComplete then
                    allSubsDone = false
                    break
                end
            end
        end
        for i = 1, #mains do
            -- Main event may complete via its own turn-in OR when all sub-objectives are done.
            mains[i].isComplete = mains[i].isComplete or allSubsDone
        end
    end
end

-- When a WQ/daily vanishes from map APIs after turn-in, keep a "ghost" row until this time().
-- timeLeft on quest rows is in MINUTES (C_TaskQuest.GetQuestTimeLeftMinutes).
local function ComputeWQGhostExpiryFromSnapshot(q)
    if not q then return time() + 86400 end
    local tl = type(q.timeLeft) == "number" and q.timeLeft or 0
    if tl > 0 then
        return time() + (tl * 60)
    end
    return time() + 86400
end

local function ShouldDropExpiredWQGhost(q)
    if not q or not q.isComplete then return false end
    if q.wqGhostExpiresAt and type(q.wqGhostExpiresAt) == "number" and q.wqGhostExpiresAt > 0 then
        return time() >= q.wqGhostExpiresAt
    end
    return false
end

--[[
    Merge vanished dynamic quests (WQ/daily/assignment) back into the plan when:
    - API no longer lists them (turned in), but IsQuestFlaggedCompleted says done, OR
    - We already marked isComplete (QUEST_TURNED_IN) and ghost timer not expired.
    Drop ghosts only after wqGhostExpiresAt (remaining WQ window when last seen / at completion).
]]
local function ShouldMergeVanishedDynamic(plan, catKey, oldQ, newIDs)
    if not oldQ or not oldQ.questID or newIDs[oldQ.questID] then
        return false
    end
    if ShouldDropExpiredWQGhost(oldQ) then
        return false
    end
    local done = IsQuestRecordedForPlan(plan, oldQ.questID)
    if not done and IsPlanForLoggedInCharacter(plan) then
        done = CheckSingleQuestDone(oldQ.questID)
    end
    if done then
        if not oldQ.isComplete then
            oldQ.isComplete = true
            oldQ.wqGhostExpiresAt = ComputeWQGhostExpiryFromSnapshot(oldQ)
        elseif not oldQ.wqGhostExpiresAt or oldQ.wqGhostExpiresAt <= 0 then
            oldQ.wqGhostExpiresAt = ComputeWQGhostExpiryFromSnapshot(oldQ)
        end
        return true
    end
    if oldQ.isComplete and not oldQ.isLocked then
        if not oldQ.wqGhostExpiresAt or oldQ.wqGhostExpiresAt <= 0 then
            oldQ.wqGhostExpiresAt = ComputeWQGhostExpiryFromSnapshot(oldQ)
        end
        return true
    end
    return false
end

local function SortDynamicQuestCategoryList(list)
    if not list or #list < 2 then return end
    table.sort(list, function(a, b)
        if a.isComplete ~= b.isComplete then
            return not a.isComplete
        end
        local aTime = (type(a.timeLeft) == "number" and a.timeLeft > 0) and a.timeLeft or math.huge
        local bTime = (type(b.timeLeft) == "number" and b.timeLeft > 0) and b.timeLeft or math.huge
        if aTime ~= bTime then return aTime < bTime end
        return CmpQuestTitle(a, b)
    end)
end

local function GetQuestProgress(questID)
    if not questID or not C_QuestLog or not C_QuestLog.GetQuestObjectives then
        return nil
    end
    local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
    if not ok or type(objectives) ~= "table" or #objectives == 0 then return nil end

    local totalRequired, totalFulfilled, allFinished = 0, 0, true
    for i = 1, #objectives do
        local obj = objectives[i]
        if obj and type(obj) == "table" then
            totalRequired = totalRequired + (obj.numRequired or 1)
            totalFulfilled = totalFulfilled + (obj.numFulfilled or 0)
            if not obj.finished then allFinished = false end
        end
    end
    return {
        numObjectives   = #objectives,
        totalRequired   = totalRequired,
        totalFulfilled  = totalFulfilled,
        allFinished     = allFinished,
        percent         = totalRequired > 0 and (totalFulfilled / totalRequired) or 0,
    }
end

local function IsWorldQuest(questID)
    if not C_QuestLog or not C_QuestLog.IsWorldQuest then return false end
    local ok, result = pcall(C_QuestLog.IsWorldQuest, questID)
    return ok and result == true
end

-- Language-free Prey / Special Assignment checks (2026-12-20). Titles are localized, so the
-- English title matches only work on English clients. Sources: Blizzard API docs 12.1.7
-- (C_QuestLog.GetActivePreyQuest, Enum.QuestTagType.Prey / .Capstone) and warcraft.wiki.gg
-- (Special Assignments are "capstone world quests"; QuestTagInfo tagID 286 "Capstone World Quest").
local QUEST_TAG_ID_CAPSTONE_WORLD_QUEST = 286

local function GetQuestTagInfoSafe(questID)
    if not questID or not C_QuestLog or not C_QuestLog.GetQuestTagInfo then return nil end
    local ok, info = pcall(C_QuestLog.GetQuestTagInfo, questID)
    if ok and type(info) == "table" then return info end
    return nil
end

local function GetActivePreyQuestID()
    if not C_QuestLog or not C_QuestLog.GetActivePreyQuest then return nil end
    local ok, questID = pcall(C_QuestLog.GetActivePreyQuest)
    if not ok or IsSecretValue(questID) or type(questID) ~= "number" or questID <= 0 then return nil end
    return questID
end

---@param activePreyQuestID number|nil from GetActivePreyQuestID (read once per scan)
local function IsPreyQuest(questID, activePreyQuestID)
    if not questID then return false end
    if activePreyQuestID and questID == activePreyQuestID then return true end
    local preyType = Enum and Enum.QuestTagType and Enum.QuestTagType.Prey
    if not preyType then return false end
    local info = GetQuestTagInfoSafe(questID)
    local wqType = info and info.worldQuestType
    return wqType ~= nil and not IsSecretValue(wqType) and wqType == preyType
end

local function IsSpecialAssignmentQuest(questID)
    local info = GetQuestTagInfoSafe(questID)
    if not info then return false end
    local tagID, wqType = info.tagID, info.worldQuestType
    if tagID ~= nil and not IsSecretValue(tagID) and tagID == QUEST_TAG_ID_CAPSTONE_WORLD_QUEST then
        return true
    end
    local capstoneType = Enum and Enum.QuestTagType and Enum.QuestTagType.Capstone
    return capstoneType ~= nil and wqType ~= nil and not IsSecretValue(wqType) and wqType == capstoneType
end

local function IsCalling(questID)
    if not C_QuestLog or not C_QuestLog.IsQuestCalling then return false end
    local ok, result = pcall(C_QuestLog.IsQuestCalling, questID)
    return ok and result == true
end

local function GetTimeLeft(questID)
    if not C_TaskQuest or not C_TaskQuest.GetQuestTimeLeftMinutes then return 0 end
    local ok, value = pcall(C_TaskQuest.GetQuestTimeLeftMinutes, questID)
    return (ok and type(value) == "number") and value or 0
end

-- GetTimeLeft only knows about task quests; an accepted log contract (Prey hunt, Special
-- Assignment) has no C_TaskQuest timer, so "no timer" must not be read as "expired".
local function IsQuestInLog(questID)
    if not questID or not C_QuestLog or not C_QuestLog.GetLogIndexForQuestID then return false end
    local ok, logIndex = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
    return ok and type(logIndex) == "number" and logIndex > 0
end

--- uiMapID for a quest-log entry. QuestInfo (C_QuestLog.GetInfo) has no mapID / zoneName field
--- (12.1.5 API doc): task quests report their zone via C_TaskQuest.GetQuestZoneID, other quests use
--- the Midnight zone of the quest-log header they are listed under (headerMapID).
--- C_QuestLog.GetNextWaypoint is not used: it returns the next hop of the route (a portal room or a
--- zone on the way), not the quest's zone, so quests were filed under the wrong zone (2026-10-22).
--- Log quests with a POI on a Midnight map are already added by the map scan (GetQuestsOnMap).
---@param questID number
---@param headerMapID number|nil
---@return number|nil
local function GetQuestLogEntryMapID(questID, headerMapID)
    if not questID then return nil end
    if C_TaskQuest and C_TaskQuest.GetQuestZoneID then
        local ok, mapID = pcall(C_TaskQuest.GetQuestZoneID, questID)
        if ok and not (issecretvalue and issecretvalue(mapID)) and mapID ~= nil then
            mapID = tonumber(mapID)
            if mapID and mapID > 0 then return mapID end
        end
    end
    return headerMapID
end

--- Localized zone name -> Midnight uiMapID (quest-log headers carry the zone name only).
local function BuildMidnightZoneNameMap()
    local byName = {}
    if not C_Map or not C_Map.GetMapInfo then return byName end
    for mapID in pairs(MIDNIGHT_MAPS) do
        local ok, info = pcall(C_Map.GetMapInfo, mapID)
        local name = ok and type(info) == "table" and info.name or nil
        if type(name) == "string" and not (issecretvalue and issecretvalue(name)) and name ~= "" then
            byName[name] = mapID
        end
    end
    return byName
end

local function GetQuestTitle(questID, fallbackInfo)
    local title
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
        title = C_QuestLog.GetTitleForQuestID(questID)
    end
    if (not title or IsSecretValue(title) or title == "") and type(fallbackInfo) == "table" then
        title = fallbackInfo.title
    end
    if not title or IsSecretValue(title) or title == "" then
        title = (ns.L and ns.L["UNKNOWN_QUEST"]) or "Unknown Quest"
    end
    return title
end

local function GetObjectiveText(questID)
    if not C_QuestLog or not C_QuestLog.GetQuestObjectives then return "" end
    local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
    if not ok or type(objectives) ~= "table" then return "" end
    for i = 1, #objectives do
        local obj = objectives[i]
        if obj and type(obj) == "table" and obj.text and not IsSecretValue(obj.text) and obj.text ~= "" then
            return obj.text
        end
    end
    return ""
end

local function GetAllObjectiveDetails(questID)
    if not questID or not C_QuestLog or not C_QuestLog.GetQuestObjectives then return nil end
    local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
    if not ok or type(objectives) ~= "table" or #objectives == 0 then return nil end

    local result = {}
    for i = 1, #objectives do
        local obj = objectives[i]
        if obj and type(obj) == "table" then
            local text = (obj.text and not IsSecretValue(obj.text) and obj.text ~= "") and obj.text or nil
            result[#result + 1] = {
                text         = text,
                numFulfilled = obj.numFulfilled or 0,
                numRequired  = obj.numRequired or 1,
                finished     = obj.finished or false,
            }
        end
    end
    return #result > 0 and result or nil
end

-- QUEST CATEGORIZATION

local function DetermineQuestCategory(questID, questTitle, flags)
    if KNOWN_QUEST_LOOKUP[questID] then
        return KNOWN_QUEST_LOOKUP[questID].category
    end

    if ns.MidnightQuestCatalog and ns.MidnightQuestCatalog.ResolveByTitlePattern and questTitle then
        local byTitle = ns.MidnightQuestCatalog.ResolveByTitlePattern(questTitle)
        if byTitle and byTitle.category then
            return byTitle.category
        end
    end

    -- Tag-based detection works on every client language; titles below are the English fallback.
    if flags.isSpecialAssignment then
        return "assignments"
    end
    if flags.isPrey then
        return "weeklyQuests"
    end

    local lowerTitle = ""
    if type(questTitle) == "string" and not IsSecretValue(questTitle) and questTitle ~= "" then
        lowerTitle = questTitle:lower()
    end

    -- Title-based detection (before flag checks)
    if lowerTitle ~= "" then
        if lowerTitle:find("special assignment", 1, true) or lowerTitle:find("assignment:", 1, true) then
            return "assignments"
        end
        -- Prey hunts (individual contracts from Astalor Bloodsworn)
        if lowerTitle:find("prey:", 1, true) or lowerTitle:find("prey hunt", 1, true) then
            return "weeklyQuests"
        end
        -- WANTED quests (daily repeatable bounty-style, e.g. "WANTED: Toadshade's Petals")
        if lowerTitle:find("wanted:", 1, true) or lowerTitle:find("wanted ", 1, true) then
            return "dailyQuests"
        end
    end

    -- Weekly quests (flag-based)
    if flags.isWeekly or flags.isCalling then
        return "weeklyQuests"
    end

    -- World quests BEFORE generic bounty flag: map pins are often both WQ + bounty;
    -- if we classify as bounty first, WQs disappear from worldQuests and merge logic breaks.
    if flags.isWorldQuest then
        return "worldQuests"
    end

    -- Non-WQ bounties (e.g. Special Assignment-style pins without WQ flag) -> worldQuests
    if flags.isBounty then
        return "worldQuests"
    end

    -- Daily quests
    if flags.isDaily then
        return "dailyQuests"
    end

    -- Bonus objectives -> events
    if flags.isBonusObjective then
        return "events"
    end

    -- Tasks with time limits -> events
    if flags.isTask and flags.timeLeft > 0 then
        return "events"
    end

    -- Tasks without time (bonus/area quests) -> worldQuests
    if flags.isTask then
        return "worldQuests"
    end

    -- Campaign quests -> worldQuests
    if flags.isCampaign then
        return "worldQuests"
    end

    return nil
end

-- QUEST SCANNING

function WarbandNexus:ScanMidnightQuests()
    local quests = {
        weeklyQuests = {},
        worldQuests  = {},
        assignments  = {},
        dailyQuests  = {},
        events       = {},
    }

    local addedIDs = {}
    local activePreyQuestID = GetActivePreyQuestID()

    local function AddQuest(questID, mapID, zoneName, questInfo, forceCategory)
        if type(questID) ~= "number" or questID <= 0 or addedIDs[questID] then
            return
        end

        local title = GetQuestTitle(questID, questInfo)
        local isComplete = IsQuestDone(questID)
        local isWQ = IsWorldQuest(questID)
        local timeLeft = GetTimeLeft(questID)
        local isCQ = IsCalling(questID)

        local frequency = (type(questInfo) == "table" and questInfo.frequency) or nil
        local isWeekly = (frequency == (Enum and Enum.QuestFrequency and Enum.QuestFrequency.Weekly))
        local isDaily = (type(questInfo) == "table" and questInfo.isDaily == true)
            or (frequency == (Enum and Enum.QuestFrequency and Enum.QuestFrequency.Daily))
        local isTask = (type(questInfo) == "table" and questInfo.isTask == true)
        local isBounty = (type(questInfo) == "table" and questInfo.isBounty == true)
        local isCampaign = (type(questInfo) == "table" and questInfo.campaignID and questInfo.campaignID > 0)
        local isBonusObjective = (type(questInfo) == "table" and questInfo.isBonusObjective == true)
        local isPrey = IsPreyQuest(questID, activePreyQuestID)

        local category = forceCategory or DetermineQuestCategory(questID, title, {
            isPrey          = isPrey,
            isSpecialAssignment = IsSpecialAssignmentQuest(questID),
            isWorldQuest    = isWQ,
            isWeekly        = isWeekly,
            isDaily         = isDaily,
            isTask          = isTask,
            isBounty        = isBounty,
            isCalling       = isCQ,
            isCampaign      = isCampaign,
            isBonusObjective = isBonusObjective,
            timeLeft        = timeLeft,
        })

        if not category or not quests[category] then
            return
        end

        local known = KNOWN_QUEST_LOOKUP[questID]

        -- Dynamic (non-hardcoded) weekly/event quests: skip if expired AND incomplete
        -- Hardcoded quests use IsQuestFlaggedCompleted which auto-resets on weekly server reset
        -- C_TaskQuest.GetQuestTimeLeftMinutes returns 0 for hardcoded quests (not task quests)
        if not known and (category == "weeklyQuests" or category == "events") then
            if not isComplete and (not timeLeft or timeLeft <= 0) and not IsQuestInLog(questID) then
                return
            end
        end
        local progress = GetQuestProgress(questID)

        local questIcon = known and known.icon or nil
        local questDesc = known and known.description or nil
        local displayTitle = (known and known.title) or title

        -- Prey hunt auto-enrichment (tag / active prey quest; English "Prey:" prefix as fallback)
        if not known and (isPrey or title:lower():find("prey:", 1, true)) then
            questIcon = questIcon or "Interface\\Icons\\Ability_Hunter_KillCommand"
            questDesc = questDesc or "Prey hunt contract. Defeat enemies to track and fight your target."
        end

        local catalogKey = known and known.catalogKey or nil
        if not catalogKey and title and ns.MidnightQuestCatalog and ns.MidnightQuestCatalog.ResolveByTitlePattern then
            local byTitle = ns.MidnightQuestCatalog.ResolveByTitlePattern(title)
            if byTitle then
                catalogKey = byTitle.catalogKey
                if not questIcon and byTitle.icon then questIcon = byTitle.icon end
                if not questDesc and byTitle.description then questDesc = byTitle.description end
                if displayTitle == title and byTitle.title then displayTitle = byTitle.title end
            end
        end

        local questData = {
            questID      = questID,
            catalogKey   = catalogKey,
            title        = displayTitle,
            isComplete   = isComplete,
            zone         = (known and known.zone) or zoneName or "",
            mapID        = mapID or 0,
            timeLeft     = timeLeft,
            objective    = GetObjectiveText(questID),
            objectives   = GetAllObjectiveDetails(questID),
            icon         = questIcon,
            description  = questDesc,
            isDaily      = isDaily,
            isWeekly     = isWeekly,
            isWorldQuest = isWQ,
            progress     = progress,
            eventGroup   = known and known.eventGroup or nil,
            isSubQuest   = known and known.isSubQuest or nil,
        }

        quests[category][#quests[category] + 1] = questData
        addedIDs[questID] = true
    end

    -- Phase 1: Hardcoded weekly quests (always check, even if not in quest log)
    local Catalog = ns.MidnightQuestCatalog
    for i = 1, #KNOWN_WEEKLY_QUESTS do
        local kq = KNOWN_WEEKLY_QUESTS[i]
        if kq.questID and (not Catalog or not Catalog.IsEntryAvailable or Catalog.IsEntryAvailable(kq)) then
            AddQuest(kq.questID, 0, kq.zone, nil, kq.category)
        end
    end

    -- Phase 2: Map-based scanning (world quests, task quests, bounties)
    local function IsTaskQuestActive(questID)
        if not C_TaskQuest or not C_TaskQuest.IsActive then return true end
        local ok, active = pcall(C_TaskQuest.IsActive, questID)
        return ok and active == true
    end

    for mapID, zoneName in pairs(MIDNIGHT_MAPS) do
        -- TaskQuest: GetQuestsOnMap entries carry mapID; filtered below to avoid wrong-zone WQs
        local taskPOIs
        if C_TaskQuest and C_TaskQuest.GetQuestsOnMap then
            local ok, result = pcall(C_TaskQuest.GetQuestsOnMap, mapID)
            if ok and type(result) == "table" then taskPOIs = result end
        end
        if taskPOIs then
            for j = 1, #taskPOIs do
                local qi = taskPOIs[j]
                local qid = qi and (qi.questID or qi.questId)
                if qid and IsTaskQuestActive(qid) then
                    local questMapID = qi.mapID or qi.mapId
                    if not questMapID or questMapID == mapID then
                        AddQuest(qid, mapID, zoneName, qi)
                    end
                end
            end
        end

        if C_QuestLog and C_QuestLog.GetQuestsOnMap then
            local ok, mapQuests = pcall(C_QuestLog.GetQuestsOnMap, mapID)
            if ok and type(mapQuests) == "table" then
                for _, qi in pairs(mapQuests) do
                    if qi and qi.questID then
                        AddQuest(qi.questID, mapID, zoneName, qi)
                    end
                end
            end
        end

        if C_QuestLog and C_QuestLog.GetBountiesForMapID then
            local ok, bounties = pcall(C_QuestLog.GetBountiesForMapID, mapID)
            if ok and type(bounties) == "table" then
                for j = 1, #bounties do
                    local bi = bounties[j]
                    if bi and bi.questID then
                        bi.isBounty = true
                        AddQuest(bi.questID, mapID, zoneName, bi)
                    end
                end
            end
        end

        -- Phase 2b: Locked / prerequisite Special Assignment (GetBountySetInfoForMapID)
        -- MUST run even when GetBountiesForMapID returned other bounties (e.g. world-quest
        -- pins).  Previously we gated this on "no bounties on map", which hid every locked
        -- SA in zones like Harandar that already show WQ bounties — exactly the Midnight case.
        -- lockQuestID is the unlock line (e.g. "Complete 1 world quest in Harandar"), not the
        -- turned-in SA; we avoid AddQuest here because IsQuestDone can be stale across weeks.
        if C_QuestLog and C_QuestLog.GetBountySetInfoForMapID then
            local function TryAddLockedSA(checkMapID, saZone)
                local ok, dispLoc, lockQuestID, bountySetID, isActivitySet = pcall(C_QuestLog.GetBountySetInfoForMapID, checkMapID)
                if not ok or type(lockQuestID) ~= "number" or lockQuestID <= 0 then return end
                if addedIDs[lockQuestID] then return end

                local saTitle = GetQuestTitle(lockQuestID)
                if saTitle == ((ns.L and ns.L["UNKNOWN_QUEST"]) or "Unknown Quest") then
                    saTitle = "Special Assignment"
                end

                local progress = GetQuestProgress(lockQuestID)
                local objectiveText = GetObjectiveText(lockQuestID)

                quests.assignments[#quests.assignments + 1] = {
                    questID      = lockQuestID,
                    title        = saTitle,
                    isComplete   = false,
                    zone         = saZone,
                    mapID        = checkMapID,
                    timeLeft     = 0,
                    objective    = objectiveText,
                    objectives   = GetAllObjectiveDetails(lockQuestID),
                    icon         = "Interface\\Icons\\Achievement_General",
                    description  = objectiveText ~= "" and objectiveText or "Complete World Quests to unlock.",
                    isLocked     = true,
                    progress     = progress,
                }
                addedIDs[lockQuestID] = true
            end

            TryAddLockedSA(mapID, zoneName)

            if C_Map and C_Map.GetMapInfo then
                local mapInfo = C_Map.GetMapInfo(mapID)
                if mapInfo and mapInfo.parentMapID and mapInfo.parentMapID > 0 then
                    local parentZone = MIDNIGHT_MAPS[mapInfo.parentMapID] or zoneName
                    TryAddLockedSA(mapInfo.parentMapID, parentZone)
                end
            end
        end
    end

    -- Discover parent/continent maps for Midnight zones (used by Phase 2c + Phase 3)
    local midnightParentMaps = {}
    if C_Map and C_Map.GetMapInfo then
        for mapID in pairs(MIDNIGHT_MAPS) do
            local ok, mapInfo = pcall(C_Map.GetMapInfo, mapID)
            if ok and mapInfo and type(mapInfo) == "table"
                and mapInfo.parentMapID and mapInfo.parentMapID > 0
                and not MIDNIGHT_MAP_SET[mapInfo.parentMapID] then
                midnightParentMaps[mapInfo.parentMapID] = true
            end
        end
    end

    -- Phase 2c: Continent-level bounty scan for Special Assignments
    -- SAs are often registered on the parent/continent map (Quel'Thalas), not
    -- individual zone maps. Include: title mentions assignment, OR non-WQ bounty
    -- pin (WQ+bounty goes to worldQuests after DetermineQuestCategory order).
    if C_QuestLog and C_QuestLog.GetBountiesForMapID then
        for parentID in pairs(midnightParentMaps) do
            local bok, bounties = pcall(C_QuestLog.GetBountiesForMapID, parentID)
            if bok and type(bounties) == "table" then
                for j = 1, #bounties do
                    local bi = bounties[j]
                    if bi and bi.questID and not addedIDs[bi.questID] then
                        bi.isBounty = true
                        local bTitle = GetQuestTitle(bi.questID, bi)
                        local lt = type(bTitle) == "string" and bTitle:lower() or ""
                        local isWQ = IsWorldQuest(bi.questID)
                        if IsSpecialAssignmentQuest(bi.questID) or lt:find("assignment", 1, true) then
                            AddQuest(bi.questID, parentID, "Quel'Thalas", bi, "assignments")
                        elseif not isWQ then
                            AddQuest(bi.questID, parentID, "Quel'Thalas", bi)
                        end
                    end
                end
            end
        end
    end

    -- Phase 3: Quest log scan (Midnight maps + Prey hunts + Midnight SAs)
    -- SAs in the quest log may have continent-level mapID (parent map), not a zone
    -- mapID, so we also accept SA-titled quests from midnightParentMaps.
    if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
        local numEntries = C_QuestLog.GetNumQuestLogEntries()
        local zoneByName = BuildMidnightZoneNameMap()
        local headerMapID = nil
        for i = 1, numEntries do
            local info = C_QuestLog.GetInfo(i)
            if info and info.isHeader then
                local htitle = info.title
                if type(htitle) == "string" and not (issecretvalue and issecretvalue(htitle)) then
                    headerMapID = zoneByName[htitle]
                else
                    headerMapID = nil
                end
            elseif info and info.questID then
                local entryMapID = GetQuestLogEntryMapID(info.questID, headerMapID)
                local inMidnight = entryMapID and MIDNIGHT_MAP_SET[entryMapID]
                local inMidnightParent = entryMapID and midnightParentMaps[entryMapID]
                -- Never use info.title raw (may be secret); GetQuestTitle normalizes + fallback
                local title = GetQuestTitle(info.questID, info)
                local lTitle = title:lower()
                local isPrey = IsPreyQuest(info.questID, activePreyQuestID)
                    or lTitle:find("prey:", 1, true) or lTitle:find("prey hunt", 1, true)
                local isMidnightSA = (inMidnight or inMidnightParent)
                    and (IsSpecialAssignmentQuest(info.questID)
                        or lTitle:find("special assignment", 1, true) or lTitle:find("assignment:", 1, true))

                if inMidnight or isPrey or isMidnightSA then
                    local zoneName = (entryMapID and MIDNIGHT_MAPS[entryMapID]) or ""
                    if (isPrey or isMidnightSA) and zoneName == "" then zoneName = "Quel'Thalas" end
                    AddQuest(info.questID, entryMapID or 0, zoneName, info)
                end
            end
        end
    end

    -- Post-process events: main event isComplete derived from sub-quest completion
    PostProcessEventGroups(quests)

    -- Sort each category
    for ci = 1, #QUEST_CATEGORIES do
        local catInfo = QUEST_CATEGORIES[ci]
        local list = quests[catInfo.key]
        if list then
            if catInfo.key == "events" then
                -- Events: group by eventGroup (main first, subs after), incomplete first, then by title
                local EVENT_ORDER = { soiree = 1, abundance = 2, haranir = 3, stormarion = 4 }
                table.sort(list, function(a, b)
                    local aGroup = EVENT_ORDER[a.eventGroup or ""] or 99
                    local bGroup = EVENT_ORDER[b.eventGroup or ""] or 99
                    if aGroup ~= bGroup then return aGroup < bGroup end
                    local aSub = a.isSubQuest and 1 or 0
                    local bSub = b.isSubQuest and 1 or 0
                    if aSub ~= bSub then return aSub < bSub end
                    if a.isComplete ~= b.isComplete then return not a.isComplete end
                    return CmpQuestTitle(a, b)
                end)
            else
                SortDynamicQuestCategoryList(list)
            end
        end
    end

    if quests.worldQuests then
        if ns.ReminderQuestCatalog and ns.ReminderQuestCatalog.RecordDiscoveredWorldQuests then
            ns.ReminderQuestCatalog.RecordDiscoveredWorldQuests(quests.worldQuests)
        end
        local WQC = ns.ReminderWorldQuestCatalog
        if WQC and WQC.ImportFromScanRows then
            WQC.ImportFromScanRows(quests.worldQuests)
        end
    end

    -- Debug: dump scan results (ns.DebugPrint only emits in verbose mode; skip the per-WQ concat otherwise)
    if ns.DebugPrint and ns.IsDebugVerboseEnabled and ns.IsDebugVerboseEnabled() then
        local a = quests.worldQuests
        ns.DebugPrint("|cff9370DB[DailyQuest]|r ScanMidnightQuests: worldQuests=" .. #a)
        for i = 1, #a do
            ns.DebugPrint("|cff9370DB[DailyQuest]|r   WQ[" .. i .. "] id=" .. a[i].questID
                .. " title=" .. tostring(a[i].title)
                .. " zone=" .. tostring(a[i].zone)
                .. " map=" .. tostring(a[i].mapID)
                .. " done=" .. tostring(a[i].isComplete))
        end
        for parentID in pairs(midnightParentMaps) do
            ns.DebugPrint("|cff9370DB[DailyQuest]|r   midnightParentMap=" .. parentID)
        end
    end

    return quests
end

-- PLAN MANAGEMENT

function WarbandNexus:CreateDailyPlan(characterName, characterRealm, questTypes, trackedCatalogKeys)
    if not characterName or not characterRealm then
        self:Print("|cffff0000Error:|r Character name and realm required")
        return nil
    end

    if self:HasActiveDailyPlan(characterName, characterRealm) then
        self:Print("|cffff0000Error:|r " .. characterName .. "-" .. characterRealm .. " already has an active daily plan")
        return nil
    end

    if not self.db.global.plans then
        self.db.global.plans = {}
    end

    local planID = self.db.global.plansNextID or 1
    self.db.global.plansNextID = planID + 1

    local normalizedTypes = NormalizeQuestTypes(questTypes)
    local trackedKeys = trackedCatalogKeys
    if type(trackedKeys) ~= "table" or not next(trackedKeys) then
        trackedKeys = self:BuildDefaultTrackedCatalogKeys(normalizedTypes)
    end
    local quests = self:ScanMidnightQuests()

    local _, currentClass = UnitClass("player")
    local characterClass
    local currentKey = ns.Utilities:GetCharacterKey()
    local canonCurrent = currentKey
    if currentKey and ns.Utilities.GetCanonicalCharacterKey then
        canonCurrent = ns.Utilities:GetCanonicalCharacterKey(currentKey) or currentKey
    end
    local planKey = ns.Utilities:GetCharacterKey(characterName, characterRealm)
    local canonPlan = planKey
    if planKey and ns.Utilities.GetCanonicalCharacterKey then
        canonPlan = ns.Utilities:GetCanonicalCharacterKey(planKey) or planKey
    end
    if planKey == currentKey or (canonPlan and canonCurrent and canonPlan == canonCurrent) then
        characterClass = currentClass
    end

    local plan = {
        id             = planID,
        type           = "daily_quests",
        characterName  = characterName,
        characterRealm = characterRealm,
        characterClass = characterClass,
        contentType    = "midnight",
        contentName    = "Midnight",
        questTypes          = normalizedTypes,
        trackedCatalogKeys  = trackedKeys,
        name           = ((ns.L and ns.L["DAILY_QUEST_TRACKER"]) or "Daily Quest Tracker") .. " - " .. characterName,
        iconAtlas      = "questlog-questtypeicon-daily",
        iconIsAtlas    = true,
        createdDate    = time(),
        lastUpdate     = time(),
        quests         = quests,
        charWeeklyProgress = { weekStart = GetWeekStartEpoch() or 0, questIDs = {} },
    }

    self.db.global.plans[#self.db.global.plans + 1] = plan
    self:UpdateDailyPlanProgress(plan, true)
    self:SendMessage(E.PLANS_UPDATED, {
        action   = "daily_plan_created",
        planID   = planID,
        planType = "daily_quests",
    })

    self:Print("|cff00ff00Created daily quest plan for:|r " .. characterName .. "-" .. characterRealm)
    return plan
end

function WarbandNexus:HasActiveDailyPlan(characterName, characterRealm)
    return FindDailyPlanForCharacter(characterName, characterRealm) ~= nil
end

function WarbandNexus:GetDailyPlan(characterName, characterRealm)
    return FindDailyPlanForCharacter(characterName, characterRealm)
end

-- QUEST_LOG_UPDATE gate (2026-10-22): every wave (>= ~1s apart) ran a full ScanMidnightQuests (9 maps,
-- ~10 API calls per quest, GetAllCompletedQuestIDs) and sent WN_PLANS_UPDATED with no diff. A cheap
-- quest-log fingerprint (entry IDs + objective progress) now skips the scan while the log is unchanged.
-- Map-only data (world quest spawn / expiry, minute-resolution timeLeft) is not in the log, so a full
-- scan still runs once the last one is QUEST_LOG_RESCAN_MAX_AGE seconds old.
local QUEST_LOG_RESCAN_MAX_AGE = 60
local questLogGate = { parts = {}, sig = nil, scannedAt = nil }

--- Quest log fingerprint: questIDs + objective numFulfilled / finished. nil when a value is secret.
local function BuildQuestLogSignature()
    if not C_QuestLog or not C_QuestLog.GetNumQuestLogEntries or not C_QuestLog.GetInfo then return nil end
    local okN, numEntries = pcall(C_QuestLog.GetNumQuestLogEntries)
    if not okN or type(numEntries) ~= "number" then return nil end
    local parts = questLogGate.parts
    wipe(parts)
    for i = 1, numEntries do
        local info = C_QuestLog.GetInfo(i)
        local qid = info and not info.isHeader and info.questID
        if qid then
            if issecretvalue and issecretvalue(qid) then return nil end
            parts[#parts + 1] = qid
            if C_QuestLog.GetQuestObjectives then
                local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, qid)
                if ok and type(objectives) == "table" then
                    for oi = 1, #objectives do
                        local obj = objectives[oi]
                        if type(obj) == "table" then
                            local nf, fin = obj.numFulfilled, obj.finished
                            if issecretvalue and (issecretvalue(nf) or issecretvalue(fin)) then return nil end
                            parts[#parts + 1] = type(nf) == "number" and nf or -1
                            parts[#parts + 1] = fin and "y" or "n"
                        end
                    end
                end
            end
            -- Objective-less quests turn ready-for-turn-in without any objective changing.
            if C_QuestLog.IsComplete then
                local okC, complete = pcall(C_QuestLog.IsComplete, qid)
                if okC and issecretvalue and issecretvalue(complete) then return nil end
                parts[#parts + 1] = (okC and complete) and "c" or "o"
            end
            parts[#parts + 1] = ";"
        end
    end
    return table.concat(parts, ",")
end

--- True when the QUEST_LOG_UPDATE wave needs a full rescan (log changed, unreadable, or last scan too old).
--- The second return is the fingerprint; the caller stores it with MarkQuestLogScanned once the scan
--- finished, so a scan that errors does not mark the log as seen.
local function QuestLogNeedsRescan()
    local sig = BuildQuestLogSignature()
    if sig and sig == questLogGate.sig and questLogGate.scannedAt
        and (GetTime() - questLogGate.scannedAt) < QUEST_LOG_RESCAN_MAX_AGE then
        return false, sig
    end
    return true, sig
end

local function MarkQuestLogScanned(sig)
    questLogGate.sig = sig
    questLogGate.scannedAt = GetTime()
end

-- Order-independent fingerprint of plan.quests, used to drop no-op daily_plan_updated messages.
local fingerprintKeyBufs = {}
local fingerprintParts = {}
local function CmpFingerprintKey(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta < tb end
    return a < b
end
local function AppendFingerprint(parts, v, depth)
    if issecretvalue and issecretvalue(v) then return false end
    if type(v) ~= "table" then
        parts[#parts + 1] = type(v) == "string" and v or tostring(v)
        return true
    end
    local keys = fingerprintKeyBufs[depth]
    if not keys then
        keys = {}
        fingerprintKeyBufs[depth] = keys
    end
    wipe(keys)
    for k in pairs(v) do
        local tk = type(k)
        if (tk ~= "string" and tk ~= "number") or (issecretvalue and issecretvalue(k)) then return false end
        keys[#keys + 1] = k
    end
    table.sort(keys, CmpFingerprintKey)
    parts[#parts + 1] = "{"
    for i = 1, #keys do
        local k = keys[i]
        parts[#parts + 1] = k
        if not AppendFingerprint(parts, v[k], depth + 1) then return false end
    end
    parts[#parts + 1] = "}"
    return true
end

--- nil when the rows cannot be fingerprinted (secret / odd key) -> caller treats as changed.
local function QuestsFingerprint(quests)
    if type(quests) ~= "table" then return nil end
    wipe(fingerprintParts)
    if not AppendFingerprint(fingerprintParts, quests, 1) then return nil end
    return table.concat(fingerprintParts, "\031")
end

---@param onlyIfChanged boolean|nil skip WN_PLANS_UPDATED when the rescan left plan.quests unchanged
---@return boolean|nil sent false when the message was skipped as a no-op
function WarbandNexus:UpdateDailyPlanProgress(plan, skipNotifications, onlyIfChanged)
    if not plan or plan.type ~= "daily_quests" then return end

    plan.questTypes = NormalizeQuestTypes(plan.questTypes)
    self:NormalizeTrackedCatalogKeys(plan)

    -- Taken before the scan / merge: merged rows are shared with the old lists and mutated below.
    local beforeFingerprint = onlyIfChanged and QuestsFingerprint(plan.quests) or nil
    local oldQuests = plan.quests
    local newQuests = self:ScanMidnightQuests()

    -- Merge completed quests that vanished from API back into the plan
    -- Dynamic quests (WQ, daily, SA) disappear from API on turn-in
    -- Hardcoded quests (weekly, events) are always re-scanned so no merge needed
    if oldQuests then
        local hasReset = (self.HasWeeklyResetOccurredSince and self:HasWeeklyResetOccurredSince(plan.lastUpdate))

        local mergeDynamicCats = { "worldQuests", "assignments", "dailyQuests" }
        for mci = 1, #mergeDynamicCats do
            local catKey = mergeDynamicCats[mci]
            local oldList = oldQuests[catKey]
            local newList = newQuests[catKey] or {}
            if oldList then
                local newIDs = {}
                for i = 1, #newList do
                    local q = newList[i]
                    if q and q.questID then newIDs[q.questID] = true end
                end
                for i = 1, #oldList do
                    local oldQ = oldList[i]
                    if oldQ and oldQ.questID and not newIDs[oldQ.questID] then
                        if ShouldMergeVanishedDynamic(plan, catKey, oldQ, newIDs) then
                            newList[#newList + 1] = oldQ
                            newIDs[oldQ.questID] = true
                        end
                    end
                end
                newQuests[catKey] = newList
            end
            SortDynamicQuestCategoryList(newQuests[catKey])
        end

        -- Weekly/Events: hardcoded quests auto-refresh via Phase 1
        -- Dynamic weekly/events that completed but vanished: preserve until weekly reset
        if not hasReset then
            local mergeWeeklyCats = { "weeklyQuests", "events" }
            for mci = 1, #mergeWeeklyCats do
                local catKey = mergeWeeklyCats[mci]
                local oldList = oldQuests[catKey]
                local newList = newQuests[catKey]
                if oldList and newList then
                    local newIDs = {}
                    for i = 1, #newList do
                        local q = newList[i]
                        if q and q.questID then newIDs[q.questID] = true end
                    end
                    for i = 1, #oldList do
                        local oldQ = oldList[i]
                        if oldQ and oldQ.questID and not newIDs[oldQ.questID] and oldQ.isComplete then
                            newList[#newList + 1] = oldQ
                        end
                    end
                end
            end
        end
    end

    if IsPlanForLoggedInCharacter(plan) then
        BackfillPlanWeeklyFromCompletedLog(plan)
    end
    ApplyPlanScopedCompletion(plan, newQuests)
    PostProcessEventGroups(newQuests)

    plan.quests = newQuests
    plan.lastUpdate = time()

    -- QUEST_LOG_UPDATE path: identical rows -> no message (it repainted Weekly Progress every wave).
    if beforeFingerprint and beforeFingerprint == QuestsFingerprint(newQuests) then
        return false
    end

    self:SendMessage(E.PLANS_UPDATED, {
        action   = "daily_plan_updated",
        planID   = plan.id,
        planType = "daily_quests",
    })
    return true
end

-- EVENT HANDLERS

function WarbandNexus:UpdateDailyPlanTracking(plan, questTypes, trackedCatalogKeys)
    if not plan or plan.type ~= "daily_quests" then return false end
    plan.questTypes = NormalizeQuestTypes(questTypes)
    if type(trackedCatalogKeys) == "table" and next(trackedCatalogKeys) then
        plan.trackedCatalogKeys = trackedCatalogKeys
    else
        plan.trackedCatalogKeys = self:BuildDefaultTrackedCatalogKeys(plan.questTypes)
    end
    self:NormalizeTrackedCatalogKeys(plan)
    self:UpdateDailyPlanProgress(plan, true)
    self:SendMessage(ns.Constants.EVENTS.PLANS_UPDATED, {
        action   = "daily_plan_tracking_updated",
        planID   = plan.id,
        planType = "daily_quests",
    })
    return true
end

function WarbandNexus:InitializeDailyQuestManager()
    if self._dailyQuestManagerInitialized then
        return
    end
    self._dailyQuestManagerInitialized = true

    -- QUEST_TURNED_IN / QUEST_LOG_UPDATE: dispatched by EventManager's consolidated handlers.
    -- Registering QUEST_LOG_UPDATE here replaced EventManager's profession-knowledge handler.
    -- PLAYER_ENTERING_WORLD: Core owns the AceEvent slot on the addon object (one handler
    -- per event per object) — registering here silently replaced Core's OnPlayerEnteringWorld
    -- for every zone/instance transition. Module-local raw frame is collision-free.
    if not self._dailyQuestPEWFrame then
        local pewFrame = CreateFrame("Frame")
        pewFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
        pewFrame:SetScript("OnEvent", function(_, _, isInitialLogin, isReloadingUi)
            if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
            -- Login / reload only: on a plain zone change QUEST_LOG_UPDATE already refreshes the
            -- daily plans, and this pass ran one full ScanMidnightQuests per plan (2026-10-22).
            if not (isInitialLogin or isReloadingUi) then return end
            if WarbandNexus and WarbandNexus.OnDailyQuestLogin then
                WarbandNexus:OnDailyQuestLogin()
            end
        end)
        self._dailyQuestPEWFrame = pewFrame
    end

    SyncDailyQuestPlanIndexes()
    WarbandNexus.RegisterMessage(DailyQuestManagerEvents, E.PLANS_UPDATED, function()
        if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
        RequestDailyQuestIndexRebuild()
    end)

    -- Weekly reset: ResetService arms exact-second timers and emits WN_WEEKLY_RESET_OCCURRED;
    -- EventManager's centralized reset listener calls UpdateDailyQuestWeeklyReset. No idle poll.
    self.dailyQuestWeeklyCheckTime = time()
    if self._dailyQuestWeeklyTicker then
        self._dailyQuestWeeklyTicker:Cancel()
        self._dailyQuestWeeklyTicker = nil
    end
end

-- Categories whose rows are discovered from the map APIs and vanish on turn-in / expiry.
local DYNAMIC_QUEST_CATEGORIES = { "worldQuests", "assignments", "dailyQuests" }

--- Weekly Progress plans of characters that are NOT logged in. Only the logged-in character's plan
--- is ever rescanned, so an alt's plan kept last week's weeklies (and yesterday's dailies) ticked,
--- and could read as fully complete, until that alt logged in. Expire by the plan's own stamp:
--- weekly reset -> nothing is done any more (vanished dynamic rows go, fixed rows reopen, the
--- recorded warband weeklies are wiped); daily reset -> the dailies only. Idempotent: lastUpdate is
--- left alone so the alt's own next scan still sees the reset.
---@return boolean changed
local function ExpireStaleAltPlanCompletion(addon)
    local plans = addon and addon.db and addon.db.global and addon.db.global.plans
    if type(plans) ~= "table" then return false end
    local changed = false
    for _, plan in pairs(plans) do
        if type(plan) == "table" and plan.type == "daily_quests" and type(plan.quests) == "table"
            and not IsPlanForLoggedInCharacter(plan) then
            local since = tonumber(plan.lastUpdate) or 0
            local weekly = addon.HasWeeklyResetOccurredSince and addon:HasWeeklyResetOccurredSince(since)
            local daily = weekly or (addon.HasDailyResetOccurredSince and addon:HasDailyResetOccurredSince(since))
            if daily then
                for ci = 1, #QUEST_CATEGORIES do
                    local catKey = QUEST_CATEGORIES[ci].key
                    local list = plan.quests[catKey]
                    if type(list) == "table" then
                        local dynamic = false
                        for di = 1, #DYNAMIC_QUEST_CATEGORIES do
                            if DYNAMIC_QUEST_CATEGORIES[di] == catKey then dynamic = true break end
                        end
                        for i = #list, 1, -1 do
                            local q = list[i]
                            local expires = type(q) == "table" and q.isComplete
                                and (weekly or q.isDaily or catKey == "dailyQuests")
                            if expires then
                                if dynamic then
                                    table.remove(list, i)
                                else
                                    q.isComplete = false
                                end
                                changed = true
                            end
                        end
                    end
                end
                if weekly then
                    local bucket = plan.charWeeklyProgress
                    local had = type(bucket) == "table" and type(bucket.questIDs) == "table"
                        and next(bucket.questIDs) ~= nil
                    EnsurePlanCharWeeklyProgress(plan)   -- wipes a bucket from an older week
                    if had and next(plan.charWeeklyProgress.questIDs) == nil then changed = true end
                end
            end
        end
    end
    return changed
end
-- Method form: reset handlers call it through self (tests lift those bodies out of the file).
WarbandNexus.ExpireStaleAltPlanCompletion = ExpireStaleAltPlanCompletion

function WarbandNexus:UpdateDailyQuestWeeklyReset()
    self.dailyQuestWeeklyCheckTime = time()
    -- Plans module off: no plan rows / PLANS_UPDATED (2026-10-22); re-enable runs OnDailyQuestLogin.
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
    if self.ExpireStaleAltPlanCompletion then self:ExpireStaleAltPlanCompletion() end
    local currentKey = ns.Utilities and ns.Utilities.GetCharacterKey and ns.Utilities:GetCharacterKey()
    if not currentKey then return end
    local dailyList = GetDailyQuestPlansForCharKey(currentKey)
    if dailyList then
        for i = 1, #dailyList do
            self:UpdateDailyPlanProgress(dailyList[i], true)
        end
    end
    if self.SendMessage and E and E.PLANS_UPDATED then
        self:SendMessage(E.PLANS_UPDATED, { action = "weekly_reset", planType = "daily_quests" })
    end
end

function WarbandNexus:RefreshDailyQuestsOnDailyReset()
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
    if self.ExpireStaleAltPlanCompletion then self:ExpireStaleAltPlanCompletion() end
    local currentKey = ns.Utilities and ns.Utilities.GetCharacterKey and ns.Utilities:GetCharacterKey()
    if not currentKey then return end
    local dailyList = GetDailyQuestPlansForCharKey(currentKey)
    if dailyList then
        for i = 1, #dailyList do
            self:UpdateDailyPlanProgress(dailyList[i], true)
        end
    end
    if self.SendMessage and E and E.PLANS_UPDATED then
        self:SendMessage(E.PLANS_UPDATED, { action = "daily_reset", planType = "daily_quests" })
    end
end

function WarbandNexus:OnDailyQuestLogin()
    local P = ns.Profiler
    local dqLab = (P and P.enabled and P.SliceLabel) and P:SliceLabel(P.CAT.INIT, "DailyQuestPEW") or nil
    if dqLab then P:Start(dqLab) end

    SyncDailyQuestPlanIndexes()
    if not self.db or not self.db.global or not self.db.global.plans then
        if dqLab then P:Stop(dqLab) end
        return
    end
    if dailyQuestLoginRescanTimer then
        dailyQuestLoginRescanTimer:Cancel()
        dailyQuestLoginRescanTimer = nil
    end
    dailyQuestLoginRescanTimer = C_Timer.NewTimer(3, function()
        dailyQuestLoginRescanTimer = nil
        -- A reset that happened while logged out never fired the reset handlers above.
        if self.ExpireStaleAltPlanCompletion and self:ExpireStaleAltPlanCompletion() and self.SendMessage and E and E.PLANS_UPDATED then
            self:SendMessage(E.PLANS_UPDATED, { action = "weekly_reset", planType = "daily_quests" })
        end
        local currentKey = ns.Utilities:GetCharacterKey()
        local dailyList = GetDailyQuestPlansForCharKey(currentKey)
        if dailyList then
            for i = 1, #dailyList do
                self:UpdateDailyPlanProgress(dailyList[i], true)
            end
        end
    end)
    if dqLab then P:Stop(dqLab) end
end

function WarbandNexus:OnDailyQuestCompleted(event, questID)
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
    ns.DebugPrint("|cff9370DB[DailyQuest]|r QUEST_TURNED_IN questID=" .. tostring(questID))
    if not self.db or not self.db.global or not self.db.global.plans then return end

    -- Cancel any pending QUEST_LOG_UPDATE rescan and block new ones briefly.
    -- QUEST_LOG_UPDATE fires almost simultaneously with QUEST_TURNED_IN but the
    -- quest-flag API may not reflect completion yet during that window.
    if self.questUpdateTimer then
        self.questUpdateTimer:Cancel()
        self.questUpdateTimer = nil
    end
    self.questTurnInGuard = GetTime()

    local currentKey = ns.Utilities:GetCharacterKey()
    local dailyList = GetDailyQuestPlansForCharKey(currentKey)

    if dailyList then
        for pi = 1, #dailyList do
            local plan = dailyList[pi]
            local completedCategory, completedTitle

            if questID then
                MarkQuestRecordedForPlan(plan, questID)
            end

            -- Immediately mark the quest complete in current plan data
            -- (WQs/Prey hunts may vanish from the API before the rescan runs)
            if questID and plan.quests and plan.questTypes then
                for category, questList in pairs(plan.quests) do
                    if plan.questTypes[category] and type(questList) == "table" then
                        for i = 1, #questList do
                            if questList[i] and questList[i].questID == questID then
                                local q = questList[i]
                                q.isComplete = true
                                -- Ghost row persists until WQ window expires (timeLeft=min) or 24h fallback
                                q.wqGhostExpiresAt = ComputeWQGhostExpiryFromSnapshot(q)
                                completedCategory = category
                                completedTitle = q.title
                                break
                            end
                        end
                    end
                    if completedCategory then break end
                end
            end

            self:UpdateDailyPlanProgress(plan, true)

            if completedCategory and completedTitle and completedTitle ~= "" then
                self:ShowDailyQuestNotification(plan.characterName, completedCategory, completedTitle)
            end
        end
    end

    if self.SendMessage then
        self:SendMessage(E.QUEST_PROGRESS_UPDATED, {
            questID = questID,
            reason  = "QUEST_TURNED_IN",
        })
    end
end

function WarbandNexus:OnDailyQuestUpdate()
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("plans")) then return end
    ns.DebugPrint("|cff9370DB[DailyQuest]|r QUEST_LOG_UPDATE triggered")
    if not self.db or not self.db.global or not self.db.global.plans then return end

    -- Skip if a quest was just turned in (prevents race where flags aren't set yet)
    if self.questTurnInGuard and (GetTime() - self.questTurnInGuard) < 2 then return end

    if self.questUpdateTimer then return end

    self.questUpdateTimer = C_Timer.NewTimer(1, function()
        self.questUpdateTimer = nil
        local currentKey = ns.Utilities:GetCharacterKey()
        local dailyList = GetDailyQuestPlansForCharKey(currentKey)
        -- Unchanged quest log since the last full scan: take the light path below (2026-10-22).
        local logSig
        if dailyList and #dailyList > 0 then
            local needsScan
            needsScan, logSig = QuestLogNeedsRescan()
            if not needsScan then dailyList = nil end
        end
        if not dailyList or #dailyList == 0 then
            -- No daily-quest plan on this character (or nothing in the log changed). CheckPlansForCompletion (the only listener)
            -- still doubles as a fallback for other plan types, so keep it for incomplete To-Do
            -- plans, but at most every 5s instead of on every ~1s QUEST_LOG_UPDATE wave; with no
            -- incomplete plan there is nothing to check. Turn-ins still send via QUEST_TURNED_IN.
            -- (2026-10-22)
            local inc = self._incompleteTodoPlansList
            local now = GetTime()
            if not inc or #inc == 0 or (now - (self._questLogPlanCheckAt or 0)) < 5 then
                return
            end
            self._questLogPlanCheckAt = now
            if self.SendMessage then
                self:SendMessage(E.QUEST_PROGRESS_UPDATED, { reason = "QUEST_LOG_UPDATE" })
            end
            return
        end
        for i = 1, #dailyList do
            self:UpdateDailyPlanProgress(dailyList[i], true, true)
        end
        MarkQuestLogScanned(logSig)

        if self.SendMessage then
            self:SendMessage(E.QUEST_PROGRESS_UPDATED, {
                reason = "QUEST_LOG_UPDATE",
            })
        end
    end)
end

