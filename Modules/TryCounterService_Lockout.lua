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

assert(Fns and RT and V and RT.lockoutAttempted and Fns.LockoutQuestsOf,
    "TryCounterService_Lockout: load TryCounterService.lua and _LockoutTargets.lua first")

-- [questID] = true : this period's attempt is used up. Owned by TryCounterService.lua (separate chunk).
local lockoutAttempted = RT.lockoutAttempted

local GetTime = GetTime
local GetServerTime = GetServerTime
local math = math
local pairs = pairs
local pcall = pcall
local type = type
local wipe = wipe
local C_Timer = C_Timer
local C_QuestLog = C_QuestLog
local issecretvalue = issecretvalue
local QuestsOf = Fns.LockoutQuestsOf

local lockoutQuestSnapshot = {} -- [questID] = true : completed at the last look (QUEST_LOG_UPDATE diff)
local lockoutPreCompletedAtLogin = {} -- [questID] = true : already complete at the last SyncLockoutState (skip chat only)
local lockoutQuestFallbackTimers = {} -- [questID] = C_Timer handle : deferred count when ground loot is delayed (phase rares)
local lockoutLootTouched = {} -- [questID] = GetTime() : loot of this quest's NPC was seen (quest fallback must not count)
local lockoutCountedUnflagged = {} -- [questID] = GetTime() : attempt recorded before the server flagged the quest
local lockoutFlaggedAt = {} -- [questID] = GetTime() : last look that found the quest completed
local lockoutLostAt = {} -- [questID] = GetTime() : last look that cleared a used quest
local lockoutOpenAt = {} -- [questID] = GetTime() : last look that found it open and unused
local fallbackKill = {} -- [questID] = { npcID, guid } : seen kill whose fallback is waiting
local lockoutUsedAt = {} -- [questID] = GetTime() : kill that used up the period (flag seen to come, or attempt recorded)
RT.lockoutUsedAt = lockoutUsedAt
RT.lockoutCountedUnflagged = lockoutCountedUnflagged
RT.lockoutLootTouched = lockoutLootTouched

local DAY_SEC = 86400
local LOCKOUT_QUEST_LOOT_DEFER_SEC = 60 -- long glide / parachute before quest-only fallback when corpse loot never opens
-- How long an attempt recorded before its flag may claim that flag. It must not outlive the kill: when the
-- flag never comes, the next period's first kill would read as a repeat.
local COUNTED_BEFORE_FLAG_TTL = 180
local RESET_SWEEP_DELAY_SEC = 30 -- the server clears the quests around the reset, not exactly on it
-- Looks after a reset: a rare killed in its first seconds flags the quest again, and nobody saw it open.
local RESET_LOOKS_SEC = { 2, 5, 9, 14, 20, RESET_SWEEP_DELAY_SEC }
local RESET_LAG_SEC = 600 -- a quest can still read as completed this long after its reset

local resetSweepTimer
local lastResetAt = -math.huge -- GetTime() of the last daily reset, also one before the login
local nextResetAt -- GetTime() of the next daily / weekly reset; nil = unreadable
local lastWeeklyResetAt = -math.huge
local adoptUntil = 0 -- GetTime() until which a flag without a seen rare is one that loaded late
local adoptedAt = {} -- [questID] = GetTime() : flag that came so soon after the login without a seen rare
local LATE_FLAG_SEC = 60
local FALLBACK_RETRY_SEC = 10
local LOST_FLAG_SEC = 60 -- a flag that returns this fast without a seen rare had most likely dropped out

---@return boolean|nil flagged nil = unreadable
local function QuestFlag(questID)
    if not C_QuestLog or not C_QuestLog.IsQuestFlaggedCompleted then return nil end
    local ok, flagged = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
    if not ok or (issecretvalue and issecretvalue(flagged)) then return nil end
    return flagged == true
end

local function QuestCount(list, single)
    return list and #list or (single and 1 or 0)
end

local function CancelFallback(questID)
    local handle = lockoutQuestFallbackTimers[questID]
    if handle and handle.Cancel then handle:Cancel() end
    lockoutQuestFallbackTimers[questID] = nil
    fallbackKill[questID] = nil
end

---Take over the attempts recorded before a /reload. Only the last daily reset proves the same period.
local function RestoreUsed()
    local store = Fns.GetLockoutUsedStore()
    if not store then return end
    local toSession = GetTime() - GetServerTime()
    for questID, saved in pairs(store) do
        local at = saved.at + toSession
        if at < lastWeeklyResetAt or GetTime() - at > 8 * DAY_SEC then
            store[questID] = nil
        elseif lastResetAt > -math.huge and at >= lastResetAt + (saved.sure and 0 or RESET_SWEEP_DELAY_SEC) then
            lockoutUsedAt[questID] = at
            lockoutOpenAt[questID] = saved.sure and at or nil
            if saved.flagged then
                lockoutAttempted[questID] = true
                lockoutPreCompletedAtLogin[questID] = true
            elseif not lockoutAttempted[questID] then
                lockoutCountedUnflagged[questID] = at
            end
        end
    end
end

---Can a flag that loads late belong to a kill from before the login? Every attempt of the week is saved,
---so without a record it cannot, once the records cover the whole week.
local function MayBeOldKill(questID)
    local store = Fns.GetLockoutUsedStore()
    if not store or store[questID] or lastWeeklyResetAt == -math.huge then return true end
    local since = WarbandNexus.db.char.tryCounterLockoutSince + GetTime() - GetServerTime()
    return since > lastWeeklyResetAt
end

local function IsCountedBeforeFlag(questID)
    local at = lockoutCountedUnflagged[questID]
    return at ~= nil and at >= lastResetAt and (GetTime() - at) < COUNTED_BEFORE_FLAG_TTL
end

---A new period: nothing recorded for this quest applies any more.
local function ClearLockoutQuest(questID)
    -- A kill from just before the reset still waits for its count: it belongs to the old period.
    local kill = fallbackKill[questID]
    if kill then
        CancelFallback(questID)
        Fns.ProcessLockoutQuestTryCount(kill.npcID, questID, kill.guid, kill.guid ~= nil)
        lockoutCountedUnflagged[questID], lockoutLootTouched[questID] = nil, nil
    end
    if lockoutAttempted[questID] then
        lockoutLostAt[questID] = GetTime()
    end
    Fns.ForgetLockoutSightings(questID)
    lockoutOpenAt[questID] = GetTime()
    lockoutQuestSnapshot[questID] = nil
    lockoutAttempted[questID] = nil
    lockoutPreCompletedAtLogin[questID] = nil
    lockoutFlaggedAt[questID] = nil
    lockoutUsedAt[questID] = nil
    adoptedAt[questID] = nil
end

---Was the running period used up for certain by a kill of its own? In the first seconds after a reset only
---a quest that was seen open proves it.
local function IsUsedSinceReset(questID)
    local used = lockoutUsedAt[questID] or -math.huge
    return used >= lastResetAt + RESET_SWEEP_DELAY_SEC
        or (used >= lastResetAt and (lockoutOpenAt[questID] or -math.huge) >= lastResetAt)
end

---Can a completed quest that now reads as open be a new period? The client also drops flags for a moment
---(seen on a zone change, 2026-12-27: rares of three continents counted in one second), and those must
---stay used up. An unreadable reset time keeps the old behavior: believe the flag.
local function CanBeNewPeriod(questID)
    if not nextResetAt then return true end
    local now = GetTime()
    if now >= nextResetAt and lastResetAt < nextResetAt then lastResetAt = nextResetAt end
    -- A kill after the reset used up the running period.
    if IsUsedSinceReset(questID) then return false end
    local at = lockoutFlaggedAt[questID]
    return not at or at < lastResetAt + RESET_LAG_SEC
end

---The client sometimes answers that no quest at all is completed; AllTheThings ignores that answer too
---(src/Classes/Quests.lua, checked 2026-12-27). Asked only when a completed quest reads as open: the call
---lists every quest.
local function AreQuestFlagsLoaded()
    if not C_QuestLog.GetAllCompletedQuestIDs then return true end
    local ok, ids = pcall(C_QuestLog.GetAllCompletedQuestIDs)
    if not ok or type(ids) ~= "table" or (issecretvalue and issecretvalue(ids)) then return true end
    return ids[1] ~= nil
end

---Reopen the used quests that read as open.
---@param sameSession boolean|nil a flag that is only missing keeps its period used
local function ReopenUnflagged(sameSession)
    if sameSession and not AreQuestFlagsLoaded() then return end
    local open = {} -- clearing one can commit another quest of the same rare
    for _, used in ipairs({ lockoutAttempted, adoptedAt }) do
        for questID in pairs(used) do
            if QuestFlag(questID) == false and (not sameSession or CanBeNewPeriod(questID)) then
                open[#open + 1] = questID
            end
        end
    end
    for i = 1, #open do ClearLockoutQuest(open[i]) end
end

-- LOCKOUT QUEST CHECK (daily/weekly rare kill gating)

---Was this period's attempt already recorded? Pure query: ask as often as needed.
function Fns.IsLockoutDuplicate(npcID)
    local list, single = QuestsOf(npcID)
    for i = 1, QuestCount(list, single) do
        local qid = list and list[i] or single
        if (lockoutAttempted[qid] or IsCountedBeforeFlag(qid)) and QuestFlag(qid) then return true end
        -- The flag dropped out before a reset: still the same period.
        if lockoutAttempted[qid] and not CanBeNewPeriod(qid) then return true end
        -- Most likely a kill from before the login. Loot right after the flag is an untargeted fresh kill.
        if adoptedAt[qid] and (GetTime() - adoptedAt[qid]) >= COUNTED_BEFORE_FLAG_TTL
            and (QuestFlag(qid) or not CanBeNewPeriod(qid)) then return true end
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
        lockoutUsedAt[qid] = lockoutUsedAt[qid] or now
        local flagged = QuestFlag(qid) == true
        Fns.SaveLockoutUse(qid, lockoutUsedAt[qid], flagged, Fns.LockoutCorpseOf(npcID), IsUsedSinceReset(qid))
        if flagged then
            lockoutAttempted[qid] = true
            lockoutFlaggedAt[qid] = now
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
    resetSweepTimer, nextResetAt = nil, nil
    if not (C_DateAndTime and C_Timer and C_Timer.NewTimer) then return end
    local wait
    for i = 1, 2 do
        local read = i == 1 and C_DateAndTime.GetSecondsUntilDailyReset or C_DateAndTime.GetSecondsUntilWeeklyReset
        local ok, seconds = false, nil
        if read then ok, seconds = pcall(read) end
        if ok and not (issecretvalue and issecretvalue(seconds)) and type(seconds) == "number"
            and seconds > 0 then
            if i == 1 then
                lastResetAt = math.max(lastResetAt, GetTime() + seconds - DAY_SEC)
            else
                lastWeeklyResetAt = GetTime() + seconds - 7 * DAY_SEC
            end
            if not wait or seconds < wait then wait = seconds end
        end
    end
    if not wait then return end
    local resetAt = GetTime() + wait
    nextResetAt = resetAt
    local function LookAt(step)
        resetSweepTimer = C_Timer.NewTimer(resetAt + RESET_LOOKS_SEC[step] - GetTime(), function()
            resetSweepTimer = nil
            lastResetAt = resetAt
            ReopenUnflagged(true)
            if RESET_LOOKS_SEC[step + 1] then LookAt(step + 1) else ScheduleResetSweep() end
        end)
    end
    LookAt(1)
end

---The player stands at a lockout rare: is its quest open again? The last look before the kill.
function Fns.LookAtLockoutQuests(npcID)
    local list, single = QuestsOf(npcID)
    for i = 1, QuestCount(list, single) do
        local qid = list and list[i] or single
        local flagged = QuestFlag(qid)
        if flagged and lockoutLostAt[qid] and adoptedAt[qid] and not Fns.SafeGetLootedUnitGUID("target") then
            lockoutAttempted[qid] = true -- it lives, and the flag had only dropped out: this kill is a repeat
        elseif flagged == false then
            if not lockoutAttempted[qid] then
                lockoutOpenAt[qid] = GetTime()
            elseif CanBeNewPeriod(qid) and AreQuestFlagsLoaded() then
                ClearLockoutQuest(qid)
            end
        end
    end
end

---Adopt the current quest flags as already used. Only at login and when counting is switched on:
---mid-session it would swallow a kill that was flagged a moment ago.
---@param sameSession boolean|nil the session goes on: a flag that is only missing keeps its period used
function Fns.SyncLockoutState(sameSession)
    if not C_QuestLog or not C_QuestLog.IsQuestFlaggedCompleted then return end

    ReopenUnflagged(sameSession)
    adoptUntil = GetTime() + LATE_FLAG_SEC
    wipe(lockoutQuestSnapshot)
    for npcID in pairs(RT.lockoutQuestsDB) do
        local list, single = QuestsOf(npcID)
        for i = 1, QuestCount(list, single) do
            local qid = list and list[i] or single
            if QuestFlag(qid) then
                lockoutAttempted[qid] = true
                lockoutPreCompletedAtLogin[qid] = true
                lockoutQuestSnapshot[qid] = true
                lockoutFlaggedAt[qid] = GetTime()
            end
        end
    end
    Fns.NoteLockoutTarget(Fns.SafeGetTargetGUID()) -- a target kept through a /reload raises no event
    ScheduleResetSweep()
    if not sameSession then RestoreUsed() end
end

---Automatic counting was switched on or off (module or setting).
function Fns.OnAutoTryCounterSwitched(enabled)
    if enabled then
        Fns.SyncLockoutState(true)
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

---Weekly/daily rare fallback: when the hidden lockout quest flips and the player was at the rare (see
---Fns.SeenLockoutNpc), count the attempt even if LOOT_OPENED could not resolve a corpse GUID (phase rares, secret GUIDs, parachute delay).
---@param guid string|nil the corpse, when it is known: its loot must not count again
---@param lastChance boolean|nil do not wait for an open loot window
---@return boolean busy a loot window is in progress: ask again later
function Fns.ProcessLockoutQuestTryCount(npcID, questID, guid, lastChance)
    if not npcID or not questID then return false end
    if not RT.tryCounterNpcEligible[npcID] or not RT.npcDropDB[npcID] then return false end

    local tryCountSourceKey = "lockout_quest_" .. tostring(questID)
    local now = GetTime()
    if V.lastTryCountSourceKey == tryCountSourceKey and (now - V.lastTryCountSourceTime) < 15 then
        return false
    end

    local trackable = Fns.FilterDropsByDifficulty(RT.npcDropDB[npcID], nil)
    local dropsToIncrement = {}
    for i = 1, #trackable do
        local d = trackable[i]
        if not Fns.ShouldSkipMissIncrementForDrop(d) and not Fns.IsDropAttemptDone(d) then
            dropsToIncrement[#dropsToIncrement + 1] = d
        end
    end
    if #dropsToIncrement == 0 then return false end

    if WasLockoutLootTouchedRecently(questID) then return false end
    if not lastChance
        and (V.pendingLootSessionFinalize or Fns.IsLootSessionPendingOrRecent(RT.LOOT_SESSION_RECENT_TTL)) then
        return true
    end

    Fns.CommitLockoutAttempt(npcID)
    if guid then Fns.MarkLootAttemptCountedForGuids(guid) end
    V.lastTryCountSourceKey = tryCountSourceKey
    V.lastTryCountSourceTime = now
    Fns.TryCounterLootDebugDropLines(WarbandNexus, "LockoutQuest " .. tostring(questID) .. " npc:" .. tostring(npcID), dropsToIncrement, 1)
    Fns.ProcessMissedDrops(dropsToIncrement, { attemptTimes = 1 })
    return false
end

---@param seenNpcID number|nil the rare the player was at when the flag came
---@param delay number|nil
---@param seenGuid string|nil its corpse
function Fns.ScheduleLockoutQuestFallback(npcID, questID, seenNpcID, delay, seenGuid)
    if not npcID or not questID or lockoutAttempted[questID] then return end
    CancelFallback(questID)
    if seenNpcID then fallbackKill[questID] = { npcID = seenNpcID, guid = seenGuid } end
    -- NewTimer: C_Timer.After returns no handle, so the timer could never be cancelled (2026-10-22).
    lockoutQuestFallbackTimers[questID] = C_Timer.NewTimer(delay or LOCKOUT_QUEST_LOOT_DEFER_SEC, function()
        lockoutQuestFallbackTimers[questID] = nil
        fallbackKill[questID] = nil
        if not Fns.IsAutoTryCounterEnabled() then return end
        if lockoutAttempted[questID] then return end
        local seen, guid = seenNpcID, seenGuid
        if not seen then seen, guid = Fns.SeenLockoutNpc(questID, npcID) end
        if not QuestFlag(questID) then
            if seen and CanBeNewPeriod(questID) then
                fallbackKill[questID] = { npcID = seen, guid = guid }
                ClearLockoutQuest(questID) -- killed before the reset: counts there
            elseif seen then
                -- Dropped out just now: the kill still waits for its count.
                Fns.ScheduleLockoutQuestFallback(npcID, questID, seen, FALLBACK_RETRY_SEC, guid)
            end
            return
        end
        -- No kill seen: nothing counts now, but loot that still comes (a long walk to the corpse) may.
        if not seen then return end
        if Fns.ProcessLockoutQuestTryCount(seen, questID, guid) then
            Fns.ScheduleLockoutQuestFallback(npcID, questID, seen, FALLBACK_RETRY_SEC, guid)
        end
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
    local now = GetTime()
    local loaded
    for i = 1, #sweepQuests do
        local qid = sweepQuests[i]
        local flagged = QuestFlag(qid)
        if flagged == false then
            if (lockoutQuestSnapshot[qid] or lockoutAttempted[qid]) and CanBeNewPeriod(qid) then
                if loaded == nil then loaded = AreQuestFlagsLoaded() end
                if not loaded then return end
                ClearLockoutQuest(qid)
            elseif not lockoutQuestSnapshot[qid] and not lockoutAttempted[qid] then
                lockoutOpenAt[qid] = now
            end
        elseif flagged and lockoutQuestSnapshot[qid] then
            lockoutFlaggedAt[qid] = now
        elseif flagged then
            lockoutQuestSnapshot[qid] = true
            lockoutFlaggedAt[qid] = now
            if IsCountedBeforeFlag(qid) then
                lockoutAttempted[qid] = true
                lockoutCountedUnflagged[qid] = nil
                Fns.SaveLockoutUse(qid, lockoutUsedAt[qid] or now, true,
                    Fns.LockoutCorpseOf(sweepNpcs[i]), IsUsedSinceReset(qid))
            elseif not lockoutAttempted[qid] then
                -- Defer so ground-corpse LOOT_OPENED runs first (same as other weekly rares).
                -- Phase rares (Sthaarbs/Shartabb) flag the quest on kill but loot lands seconds later.
                local seen, guid = Fns.SeenLockoutNpc(qid, sweepNpcs[i])
                local known = Fns.IsCorpseOfLockoutUse(qid, guid)
                local cameBack = now - (lockoutLostAt[qid] or -math.huge) < LOST_FLAG_SEC
                -- Known: the player only stands at a counted corpse, so the flag had dropped out.
                if known or (not seen and (cameBack or (now < adoptUntil and MayBeOldKill(qid)))) then
                    adoptedAt[qid] = now -- no fallback count; see IsLockoutDuplicate for its loot
                else
                    lockoutUsedAt[qid] = now
                    Fns.ScheduleLockoutQuestFallback(sweepNpcs[i], qid, seen, nil, guid)
                end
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
