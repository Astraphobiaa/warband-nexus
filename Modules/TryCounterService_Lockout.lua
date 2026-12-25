--[[
    Warband Nexus - Try Counter lockout quests (split from TryCounterService.lua, 2026-10-22)
    Daily / weekly / once-only kill gating. Every state is keyed by QUEST, never by NPC: several NPCs
    share one hidden quest, and one loot must cover all of them.
    IsLockoutDuplicate only asks; CommitLockoutAttempt is the single writer and is called by every lane
    that records an attempt or a find. Loaded after TryCounterService.lua. lockoutQuestsDB is reassigned
    by LoadRuntimeSourceTables, so it is read as RT.lockoutQuestsDB at the use site.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime
local V = RT and RT.vars

assert(Fns and RT and V and RT.lockoutAttempted, "TryCounterService_Lockout: load TryCounterService.lua first")

-- [questID] = true : this period's attempt is used up. Owned by TryCounterService.lua (separate chunk).
local lockoutAttempted = RT.lockoutAttempted

local GetTime = GetTime
local math = math
local pairs = pairs
local pcall = pcall
local type = type
local wipe = wipe
local C_Timer = C_Timer
local C_QuestLog = C_QuestLog
local issecretvalue = issecretvalue

local lockoutQuestSnapshot = {} -- [questID] = true : completed at the last look (QUEST_LOG_UPDATE diff)
local lockoutPreCompletedAtLogin = {} -- [questID] = true : already complete at the last SyncLockoutState (skip chat only)
local lockoutQuestFallbackTimers = {} -- [questID] = C_Timer handle : deferred count when ground loot is delayed (phase rares)
local lockoutLootTouched = {} -- [questID] = GetTime() : loot of this quest's NPC was seen (quest fallback must not count)
local lockoutCountedUnflagged = {} -- [questID] = GetTime() : attempt recorded before the server flagged the quest
RT.lockoutCountedUnflagged = lockoutCountedUnflagged
RT.lockoutLootTouched = lockoutLootTouched

local LOCKOUT_QUEST_LOOT_DEFER_SEC = 60 -- long glide / parachute before quest-only fallback when corpse loot never opens
-- How long an attempt recorded before its flag may claim that flag. It must not outlive the kill: when the
-- flag never comes, the next period's first kill would read as a repeat.
local COUNTED_BEFORE_FLAG_TTL = 180
local RESET_SWEEP_DELAY_SEC = 30 -- the server clears the quests around the reset, not exactly on it

local resetSweepTimer
local lastResetAt = 0 -- GetTime() of the last reset seen in this session

---@return boolean|nil flagged nil = unreadable
local function QuestFlag(questID)
    if not C_QuestLog or not C_QuestLog.IsQuestFlaggedCompleted then return nil end
    local ok, flagged = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
    if not ok or (issecretvalue and issecretvalue(flagged)) then return nil end
    return flagged == true
end

---Lockout quests of an NPC. A single id is common, so it is returned as a value: no table per kill.
---@return table|nil list
---@return number|nil single
local function QuestsOf(npcID)
    local questData = npcID and RT.lockoutQuestsDB[npcID]
    if type(questData) == "table" then return questData, nil end
    return nil, questData
end

local function QuestCount(list, single)
    return list and #list or (single and 1 or 0)
end

local function CancelFallback(questID)
    local handle = lockoutQuestFallbackTimers[questID]
    if handle and handle.Cancel then handle:Cancel() end
    lockoutQuestFallbackTimers[questID] = nil
end

local function IsCountedBeforeFlag(questID)
    local at = lockoutCountedUnflagged[questID]
    return at ~= nil and at >= lastResetAt and (GetTime() - at) < COUNTED_BEFORE_FLAG_TTL
end

---A new period: nothing recorded for this quest applies any more.
local function ClearLockoutQuest(questID)
    lockoutQuestSnapshot[questID] = nil
    lockoutAttempted[questID] = nil
    lockoutPreCompletedAtLogin[questID] = nil
end

-- LOCKOUT QUEST CHECK (daily/weekly rare kill gating)

---Was this period's attempt already recorded? Pure query: ask as often as needed.
function Fns.IsLockoutDuplicate(npcID)
    local list, single = QuestsOf(npcID)
    for i = 1, QuestCount(list, single) do
        local qid = list and list[i] or single
        if (lockoutAttempted[qid] or IsCountedBeforeFlag(qid)) and QuestFlag(qid) then return true end
    end
    return false
end

---This kill's attempt (miss or find) is recorded: use up the period of every quest behind the NPC.
function Fns.CommitLockoutAttempt(npcID)
    local list, single = QuestsOf(npcID)
    local now = GetTime()
    for i = 1, QuestCount(list, single) do
        local qid = list and list[i] or single
        lockoutLootTouched[qid] = now
        CancelFallback(qid)
        if QuestFlag(qid) then
            lockoutAttempted[qid] = true
            lockoutCountedUnflagged[qid] = nil
        else
            lockoutCountedUnflagged[qid] = now
        end
    end
end

function Fns.MarkLockoutLootTouched(npcID)
    local list, single = QuestsOf(npcID)
    for i = 1, QuestCount(list, single) do
        local qid = list and list[i] or single
        lockoutLootTouched[qid] = GetTime()
        CancelFallback(qid)
    end
end

function Fns.TryCancelLockoutFallbackFromSourceGUIDs(sourceGUIDs)
    if not sourceGUIDs then return end
    for i = 1, #sourceGUIDs do
        Fns.MarkLockoutLootTouched(Fns.GetNPCIDFromGUID(sourceGUIDs[i]))
    end
end

local function WasLockoutLootTouchedRecently(questID)
    local at = lockoutLootTouched[questID]
    return at ~= nil and (GetTime() - at) < COUNTED_BEFORE_FLAG_TTL
end

---One look right after the next daily / weekly reset. A quest that unflags while the player stays online
---need not raise an event before the first kill of the new period.
local function ScheduleResetSweep()
    if resetSweepTimer then resetSweepTimer:Cancel() end
    resetSweepTimer = nil
    if not (C_DateAndTime and C_Timer and C_Timer.NewTimer) then return end
    local wait
    for i = 1, 2 do
        local read = i == 1 and C_DateAndTime.GetSecondsUntilDailyReset or C_DateAndTime.GetSecondsUntilWeeklyReset
        local ok, seconds = false, nil
        if read then ok, seconds = pcall(read) end
        if ok and not (issecretvalue and issecretvalue(seconds)) and type(seconds) == "number"
            and seconds > 0 and (not wait or seconds < wait) then
            wait = seconds
        end
    end
    if not wait then return end
    local resetAt = GetTime() + wait
    resetSweepTimer = C_Timer.NewTimer(wait + RESET_SWEEP_DELAY_SEC, function()
        resetSweepTimer = nil
        lastResetAt = resetAt
        for questID in pairs(lockoutAttempted) do
            if QuestFlag(questID) == false then ClearLockoutQuest(questID) end
        end
        ScheduleResetSweep()
    end)
end

---Adopt the current quest flags as already used. Only at login and when counting is switched on:
---mid-session it would swallow a kill that was flagged a moment ago.
function Fns.SyncLockoutState()
    if not C_QuestLog or not C_QuestLog.IsQuestFlaggedCompleted then return end

    for questID in pairs(lockoutAttempted) do
        if QuestFlag(questID) == false then ClearLockoutQuest(questID) end
    end
    wipe(lockoutQuestSnapshot)
    for npcID in pairs(RT.lockoutQuestsDB) do
        local list, single = QuestsOf(npcID)
        for i = 1, QuestCount(list, single) do
            local qid = list and list[i] or single
            if QuestFlag(qid) then
                lockoutAttempted[qid] = true
                lockoutPreCompletedAtLogin[qid] = true
                lockoutQuestSnapshot[qid] = true
            end
        end
    end
    ScheduleResetSweep()
end

---Automatic counting was switched on or off (module or setting).
function Fns.OnAutoTryCounterSwitched(enabled)
    if enabled then
        Fns.SyncLockoutState()
        return
    end
    for questID in pairs(lockoutQuestFallbackTimers) do
        CancelFallback(questID)
    end
end

---The skip line promises a daily / weekly reset, which a once-only source never gets.
function Fns.ShouldAnnounceLockoutSkip(npcID)
    local once = ns.CollectibleSourceDB and ns.CollectibleSourceDB.lockoutOnce
    if once and npcID and once[npcID] then return false end
    local list, single = QuestsOf(npcID)
    for i = 1, QuestCount(list, single) do
        if lockoutPreCompletedAtLogin[list and list[i] or single] then return true end
    end
    return false
end

---Weekly/daily rare fallback: when the hidden lockout quest flips, count the attempt even if
---LOOT_OPENED could not resolve a corpse GUID (phase rares, secret GUIDs, parachute delay).
function Fns.ProcessLockoutQuestTryCount(npcID, questID)
    if not npcID or not questID then return end
    if not RT.tryCounterNpcEligible[npcID] or not RT.npcDropDB[npcID] then return end

    local tryCountSourceKey = "lockout_quest_" .. tostring(questID)
    local now = GetTime()
    if V.lastTryCountSourceKey == tryCountSourceKey and (now - V.lastTryCountSourceTime) < 15 then
        return
    end

    local trackable = Fns.FilterDropsByDifficulty(RT.npcDropDB[npcID], nil)
    local dropsToIncrement = {}
    for i = 1, #trackable do
        local d = trackable[i]
        if not Fns.ShouldSkipMissIncrementForDrop(d) and not Fns.IsDropAttemptDone(d) then
            dropsToIncrement[#dropsToIncrement + 1] = d
        end
    end
    if #dropsToIncrement == 0 then return end

    if V.pendingLootSessionFinalize then return end
    if Fns.IsLootSessionPendingOrRecent(RT.LOOT_SESSION_RECENT_TTL) then return end
    if WasLockoutLootTouchedRecently(questID) then return end

    Fns.CommitLockoutAttempt(npcID)
    V.lastTryCountSourceKey = tryCountSourceKey
    V.lastTryCountSourceTime = now
    Fns.TryCounterLootDebugDropLines(WarbandNexus, "LockoutQuest", dropsToIncrement, 1)
    Fns.ProcessMissedDrops(dropsToIncrement, { attemptTimes = 1 })
end

function Fns.ScheduleLockoutQuestFallback(npcID, questID)
    if not npcID or not questID or lockoutAttempted[questID] then return end
    CancelFallback(questID)
    -- NewTimer: C_Timer.After returns no handle, so the timer could never be cancelled (2026-10-22).
    lockoutQuestFallbackTimers[questID] = C_Timer.NewTimer(LOCKOUT_QUEST_LOOT_DEFER_SEC, function()
        lockoutQuestFallbackTimers[questID] = nil
        if not Fns.IsAutoTryCounterEnabled() then return end
        if lockoutAttempted[questID] or not QuestFlag(questID) then return end
        Fns.ProcessLockoutQuestTryCount(npcID, questID)
    end)
end

local sweepQuests, sweepNpcs, sweepSource = {}, {}, nil -- parallel lists: each lockout quest once

local function RefreshSweepList()
    if sweepSource == RT.lockoutQuestsDB then return end
    sweepSource = RT.lockoutQuestsDB -- a new table after every source rebuild
    wipe(sweepQuests)
    wipe(sweepNpcs)
    local seen = {}
    for npcID in pairs(sweepSource) do
        local list, single = QuestsOf(npcID)
        for i = 1, QuestCount(list, single) do
            local qid = list and list[i] or single
            if not seen[qid] then
                seen[qid] = true
                sweepQuests[#sweepQuests + 1] = qid
                sweepNpcs[#sweepQuests] = npcID
            end
        end
    end
end

function Fns.ProcessKnownLockoutQuestCompletions()
    if not Fns.IsAutoTryCounterEnabled() then return end

    RefreshSweepList()
    for i = 1, #sweepQuests do
        local qid = sweepQuests[i]
        local flagged = QuestFlag(qid)
        if flagged == false then
            if lockoutQuestSnapshot[qid] or lockoutAttempted[qid] then ClearLockoutQuest(qid) end
        elseif flagged and not lockoutQuestSnapshot[qid] then
            lockoutQuestSnapshot[qid] = true
            if IsCountedBeforeFlag(qid) then
                lockoutAttempted[qid] = true
                lockoutCountedUnflagged[qid] = nil
            elseif not lockoutAttempted[qid] then
                -- Defer so ground-corpse LOOT_OPENED runs first (same as other weekly rares).
                -- Phase rares (Sthaarbs/Shartabb) flag the quest on kill but loot lands seconds later.
                Fns.ScheduleLockoutQuestFallback(sweepNpcs[i], qid)
            end
        end
    end
end

local SWEEP_DELAY_SEC = 1.5 -- lets one burst of quest events finish
local SWEEP_MIN_INTERVAL_SEC = 5 -- a sweep reads several hundred flags; the fallback it arms waits 60 s
local sweepPending = false
local lastSweepAt = -SWEEP_MIN_INTERVAL_SEC

local function RunSweep()
    sweepPending = false
    lastSweepAt = GetTime()
    Fns.ProcessKnownLockoutQuestCompletions()
end

---QUEST_LOG_UPDATE fires in long streams. One waiting sweep covers them all; it is never re-armed, so a
---stream cannot postpone it, and an event during the wait costs nothing.
function Fns.RequestLockoutQuestSweep()
    if sweepPending then return end
    sweepPending = true
    local sinceLast = GetTime() - lastSweepAt
    C_Timer.After(math.max(SWEEP_DELAY_SEC, SWEEP_MIN_INTERVAL_SEC - sinceLast), RunSweep)
end
