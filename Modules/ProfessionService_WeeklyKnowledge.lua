--[[
    Warband Nexus - Profession weekly knowledge (split from ProfessionService.lua, 2026-10-22)
    Midnight weekly knowledge sources (quests, treatise, gathering, catch-up currency), weekly reset
    sanitising and the per-skill-line progress collectors. Loaded after ProfessionService.lua; uses
    ns.ProfessionServiceShared (PS) and publishes its tables / collectors back on PS.
]]

local ADDON_NAME, ns = ...

local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local issecretvalue = issecretvalue
local PS = ns.ProfessionServiceShared

assert(PS and PS.NotifyCollectorUpdate and PS.SafeNumber,
    "ProfessionService_WeeklyKnowledge.lua loaded before ProfessionService.lua / ProfessionService_Readings.lua - check the TOC")

local ResolveTrackedCharactersTableKey = PS.ResolveTrackedCharactersTableKey
local SafeAPIString = PS.SafeAPIString
local EnsureSkillLineBucket = PS.EnsureSkillLineBucket
local NotifyCollectorUpdate = PS.NotifyCollectorUpdate
local MIDNIGHT_SKILLLINE_TO_PARENT = PS.MIDNIGHT_SKILLLINE_TO_PARENT

-- Midnight weekly profession knowledge (MIDNIGHT_WEEKLY_SOURCES)
-- Detection: IsQuestFlaggedCompleted only. The knowledge comes with the turn-in, so a quest that is
--   ready to turn in is still open.
-- Lists are append-only: a stored count that is full for the old list says the old IDs are done
--   (NormalizeProgressTotals). The last unique of every line is the Coiled Isle renown book (12.1).
-- Item and points of every quest: ns.ProfessionMidnightData.sourceItem / sourcePoints.
-- Uniques / treasure: quest IDs match wow-professions.com "Treasure Check Macro" per profession
--   (891xx), plus extra one-time/patch IDs where listed (e.g. 93794 Alchemy).
-- Treatise (95127–95138): hidden weekly "consumed treatise" quests. Verified via WeeklyKnowledge addon.
--   Engineering intentionally uses 95138 (not sequential); 95132 unused.
-- Weekly trainer: 93690 Alch, 93691 BS, 93692 Eng, 93693 Insc, 93694 JC, 93695 LW, 93696 Tailor.
--   Enchanting and the gathering professions rotate through several variants, one per week (limit 1).
-- Gathering (weekly drop caps): Enchanting (95048–95053), Herbalism (81425–81430),
--   Mining (88673–88678), Skinning (88534/88549/88537/88536/88530/88529). Verified via WeeklyKnowledge addon.
-- Source model: hardcoded quest IDs + catch-up currency (API).
local MIDNIGHT_WEEKLY_SOURCES = {
    [2906] = {
        catchUpCurrencyID = 3189,
        uniques = {89115, 89117, 89114, 89116, 89113, 89112, 89111, 89118, 93794, 96459},
        treatise = {95127},
        weeklyQuest = {93690}, weeklyQuestLimit = 1,
        treasure = {93528, 93529},
    },
    [2907] = {
        catchUpCurrencyID = 3199,
        uniques = {89177, 89178, 89179, 89180, 89181, 89182, 89183, 89184, 93795, 96511},
        treatise = {95128},
        weeklyQuest = {93691}, weeklyQuestLimit = 1,
        treasure = {93530, 93531},
    },
    -- Enchanting weekly: three variants, e.g. 93697 "Shimmering Melodies" (turn-in to Dolothos).
    -- Unlike other crafting professions, Enchanting has NO "Services Requested" crafting-order weekly.
    -- Gathering: 5x Swirling Arcane Essence (95048-95052, 1 KP each) + 1x Brimming Mana Shard (95053, 4 KP).
    [2909] = {
        catchUpCurrencyID = 3198,
        uniques = {89100, 89101, 89102, 89103, 89104, 89105, 89106, 89107, 92374, 92186, 96512},
        treatise = {95129},
        weeklyQuest = {93697, 93698, 93699}, weeklyQuestLimit = 1,
        treasure = {93532, 93533},
        gathering = {95048, 95049, 95050, 95051, 95052, 95053},
    },
    [2910] = {
        catchUpCurrencyID = 3197,
        uniques = {89133, 89134, 89135, 89136, 89137, 89138, 89139, 89140, 93796, 96513},
        treatise = {95138},
        weeklyQuest = {93692}, weeklyQuestLimit = 1,
        treasure = {93534, 93535},
    },
    -- Herbalism gathering: 5x Thalassian Phoenix Plume (81425-81429, 1 KP each) + 1x Thalassian Phoenix Tail (81430, 4 KP).
    [2912] = {
        catchUpCurrencyID = 3196,
        uniques = {89162, 89161, 89160, 89159, 89158, 89157, 89156, 89155, 93411, 92174, 96514},
        treatise = {95130},
        weeklyQuest = {93700, 93701, 93702, 93703, 93704}, weeklyQuestLimit = 1,
        gathering = {81425, 81426, 81427, 81428, 81429, 81430},
    },
    [2913] = {
        catchUpCurrencyID = 3195,
        uniques = {89067, 89068, 89069, 89070, 89071, 89072, 89073, 89074, 93412, 96515},
        treatise = {95131},
        weeklyQuest = {93693}, weeklyQuestLimit = 1,
        treasure = {93536, 93537},
    },
    [2914] = {
        catchUpCurrencyID = 3194,
        uniques = {89122, 89123, 89124, 89125, 89126, 89127, 89128, 89129, 93222, 96516},
        treatise = {95133},
        weeklyQuest = {93694}, weeklyQuestLimit = 1,
        treasure = {93539, 93538},
    },
    [2915] = {
        catchUpCurrencyID = 3193,
        uniques = {89089, 89090, 89091, 89092, 89093, 89094, 89095, 89096, 92371, 96517},
        treatise = {95134},
        weeklyQuest = {93695}, weeklyQuestLimit = 1,
        treasure = {93540, 93541},
    },
    -- Mining gathering: 5x Igneous Rock Specimen (88673-88677, 1 KP each) + 1x Septarian Nodule (88678, 3 KP).
    [2916] = {
        catchUpCurrencyID = 3192,
        uniques = {89144, 89145, 89146, 89147, 89148, 89149, 89150, 89151, 92372, 92187, 96518},
        treatise = {95135},
        weeklyQuest = {93705, 93706, 93707, 93708, 93709}, weeklyQuestLimit = 1,
        gathering = {88673, 88674, 88675, 88676, 88677, 88678},
    },
    -- Skinning gathering: 5x Fine Void-Tempered Hide (88534/88549/88537/88536/88530, 1 KP each) + 1x Mana-Infused Bone (88529, 3 KP).
    [2917] = {
        catchUpCurrencyID = 3191,
        uniques = {89166, 89167, 89168, 89169, 89170, 89171, 89172, 89173, 92373, 92188, 96519},
        treatise = {95136},
        weeklyQuest = {93710, 93711, 93712, 93713, 93714}, weeklyQuestLimit = 1,
        gathering = {88534, 88549, 88537, 88536, 88530, 88529},
    },
    [2918] = {
        catchUpCurrencyID = 3190,
        uniques = {89078, 89079, 89080, 89081, 89082, 89083, 89084, 89085, 93201, 96520},
        treatise = {95137},
        weeklyQuest = {93696}, weeklyQuestLimit = 1,
        treasure = {93542, 93543},
    },
}

local MIDNIGHT_CATCHUP_CURRENCY = {
    [3189] = true, [3199] = true, [3198] = true, [3197] = true, [3196] = true, [3195] = true,
    [3194] = true, [3193] = true, [3192] = true, [3191] = true, [3190] = true,
}

local catchUpCurrencyToSkillLine = {}
for slID, source in pairs(MIDNIGHT_WEEKLY_SOURCES) do
    local cid = source and source.catchUpCurrencyID
    if cid and cid > 0 then
        catchUpCurrencyToSkillLine[cid] = slID
    end
end

-- 2026-10-22: the knowledge refresh (every <= 3 s while questing) reads only the skill lines of
-- professions the character has: the stored profession list plus the live primaries. Stale buckets,
-- recipes or concentration of a dropped profession used to count as owned (its ~20 quest flags were
-- re-read each time), and every unowned line called GetProfessions() again.
local ownedParentSkillLines = {}

local function CollectOwnedParentSkillLines(charData)
    local owned = ownedParentSkillLines
    wipe(owned)
    if charData.professions then
        for _, prof in pairs(charData.professions) do
            if type(prof) == "table" and type(prof.skillLine) == "number" then
                owned[prof.skillLine] = true
            end
        end
    end
    if GetProfessions and GetProfessionInfo then
        local p1, p2 = GetProfessions()
        local primaries = { p1, p2 }
        for i = 1, 2 do
            local idx = primaries[i]
            if idx then
                local ok, _, _, _, _, _, _, sl = pcall(GetProfessionInfo, idx)
                if ok and not (issecretvalue and issecretvalue(sl)) and type(sl) == "number" then
                    owned[sl] = true
                end
            end
        end
    end
    return owned
end

---@return boolean|nil done nil when the call is missing, failed or secret: that is unread, not "not done"
local function QuestDone(questID)
    local isFlagged = C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted
    if not isFlagged then return nil end
    local ok, done = pcall(isFlagged, questID)
    if not ok or (issecretvalue and issecretvalue(done)) or type(done) ~= "boolean" then return nil end
    return done
end

local function AnyQuestDone(questIDs)
    for i = 1, #questIDs do
        if QuestDone(questIDs[i]) then return true end
    end
    return false
end

---How many completions of a source list count (a rotating weekly quest counts once).
local function SourceTotal(source, key)
    local list = source[key]
    if not list then return 0 end
    return key == "weeklyQuest" and source.weeklyQuestLimit or #list
end

local function BuildProgressEntry(current, total, source)
    if not total or total <= 0 then
        return { current = 0, total = 0, source = source }
    end
    if not current or current < 0 then current = 0 end
    if current > total then current = total end
    return { current = current, total = total, source = source }
end

-- Sources made of quests, in display order.
local QUEST_SOURCE_KEYS = { "uniques", "treatise", "weeklyQuest", "treasure", "gathering" }

local WEEKLY_PROGRESS_KEYS = {
    "firstCraft", "uniques", "treatise", "weeklyQuest", "treasure", "gathering", "catchUp",
}

local RECURRING_WEEKLY_PROGRESS_KEYS = {
    "weeklyQuest", "treatise", "treasure", "gathering",
}

local WEEK_SECONDS = 7 * 86400

local function HasWeeklyResetOccurredForTimestamp(timestamp)
    if ns.ResetService and ns.ResetService.HasWeeklyResetOccurred then
        return ns.ResetService.HasWeeklyResetOccurred(timestamp)
    end
    if not timestamp or timestamp == 0 then return true end
    if C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset then
        local ok, secs = pcall(C_DateAndTime.GetSecondsUntilWeeklyReset)
        if ok and type(secs) == "number" and secs > 0 and secs <= WEEK_SECONDS then
            local now = (GetServerTime and GetServerTime()) or time()
            return timestamp < (now + secs - WEEK_SECONDS)
        end
    end
    if WarbandNexus and WarbandNexus.HasWeeklyResetOccurredSince then
        return WarbandNexus:HasWeeklyResetOccurredSince(timestamp)
    end
    return (time() - timestamp) >= WEEK_SECONDS
end

---Weekly counters of an earlier week are 0 now; the catch-up pair keeps its values but is marked old.
---@return boolean changed
local function AgeProgress(progress)
    local changed = false
    local lastUpdate = progress.lastUpdate or 0
    if HasWeeklyResetOccurredForTimestamp(lastUpdate) then
        for i = 1, #RECURRING_WEEKLY_PROGRESS_KEYS do
            local entry = progress[RECURRING_WEEKLY_PROGRESS_KEYS[i]]
            if type(entry) == "table" and (entry.current or 0) > 0 then
                entry.current = 0
                changed = true
            end
        end
    end
    local catchUp = progress.catchUp
    if type(catchUp) == "table" and (tonumber(catchUp.total) or 0) <= 0 then
        progress.catchUp = nil -- saved by older versions; see ReadCatchUp
        changed = true
    elseif type(catchUp) == "table" then
        -- The cap is shared by all characters and grows; nobody can tell the new one from here.
        local stale = HasWeeklyResetOccurredForTimestamp(catchUp.readAt or lastUpdate) or nil
        if catchUp.stale ~= stale then
            catchUp.stale = stale
            changed = true
        end
    end
    return changed
end

---Totals follow the shipped lists, so a character that was full before a source was added shows it as
---open without a login. Only the total moves: the new source itself is unread (doneQuests nil).
---@return boolean changed
local function NormalizeProgressTotals(progress, skillLineID)
    local source = MIDNIGHT_WEEKLY_SOURCES[skillLineID]
    if not source then return false end
    local changed = false
    for i = 1, #QUEST_SOURCE_KEYS do
        local key = QUEST_SOURCE_KEYS[i]
        local entry, total = progress[key], SourceTotal(source, key)
        if type(entry) == "table" and total > 0 and entry.total ~= total then
            local current, oldTotal = tonumber(entry.current) or 0, tonumber(entry.total) or 0
            if key == "uniques" and oldTotal > 0 and oldTotal < total
                and (current == 0 or current == oldTotal) then
                local done = progress.doneQuests or {}
                progress.doneQuests = done
                for q = 1, oldTotal do
                    if done[source.uniques[q]] == nil then done[source.uniques[q]] = current > 0 end
                end
            end
            entry.total = total
            entry.current = math.min(current, total)
            changed = true
        end
    end
    local data = ns.ProfessionMidnightData
    local firstCraft, craftTotal = progress.firstCraft, data and data.firstCraftTotal[skillLineID]
    if type(firstCraft) == "table" and craftTotal and firstCraft.total ~= craftTotal then
        firstCraft.total = craftTotal
        firstCraft.current = math.min(tonumber(firstCraft.current) or 0, craftTotal)
        changed = true
    end
    return changed
end

---Bring one stored progress table up to date with the calendar and the shipped lists.
---@return boolean changed
function PS.RefreshStoredProgress(progress, skillLineID)
    local normalized = NormalizeProgressTotals(progress, skillLineID)
    return AgeProgress(progress) or normalized
end

function WarbandNexus:HasWeeklyResetOccurredForTimestamp(timestamp)
    return HasWeeklyResetOccurredForTimestamp(timestamp)
end

---Stored knowledge progress of any character, online or not. Entries (firstCraft, uniques, treatise,
---weeklyQuest, treasure, gathering, catchUp) are { current, total }; a missing entry was never read.
---catchUp also has readAt, and stale = true once a weekly reset passed since: never show it as complete.
function WarbandNexus:GetCharacterWeeklyKnowledge(charData, skillLineID)
    if not charData or not skillLineID then return nil end
    local progressData = nil
    if charData.professionData and charData.professionData.bySkillLine and charData.professionData.bySkillLine[skillLineID] then
        progressData = charData.professionData.bySkillLine[skillLineID].weeklyKnowledge
    end
    if not progressData and charData.professionWeeklyKnowledge then
        progressData = charData.professionWeeklyKnowledge[skillLineID]
    end
    if type(progressData) ~= "table" then return nil end
    PS.RefreshStoredProgress(progressData, skillLineID)
    return progressData
end

ns.GetCharacterWeeklyKnowledge = function(charData, skillLineID)
    return WarbandNexus:GetCharacterWeeklyKnowledge(charData, skillLineID)
end

local function ProgressEntryEqual(a, b)
    if not a and not b then return true end
    if not a or not b then return false end
    return (tonumber(a.current) or 0) == (tonumber(b.current) or 0)
        and (tonumber(a.total) or 0) == (tonumber(b.total) or 0)
end

local function WeeklyKnowledgeProgressEqual(prev, next)
    if not prev and not next then return true end
    if not prev or not next then return false end
    for i = 1, #WEEKLY_PROGRESS_KEYS do
        if not ProgressEntryEqual(prev[WEEKLY_PROGRESS_KEYS[i]], next[WEEKLY_PROGRESS_KEYS[i]]) then
            return false
        end
    end
    return true
end

---Read one source list into `done` ([questID] = true / false, nil = unread).
---@param oldEntry table|nil stored entry that is still valid (this week, or a one-time source)
---@param oldDone table|nil stored answers that are still valid
---@return table|nil entry nil when nothing is known
---@return boolean read false when an unread quest could change the count
---@return boolean sawDone a quest was read as completed: the client's quest data is there
local function ReadQuestSource(source, key, oldEntry, oldDone, done)
    local list, total = source[key], SourceTotal(source, key)
    if not list then return BuildProgressEntry(0, 0, "hardcoded_quest"), true, false end
    local oldCurrent = oldEntry and tonumber(oldEntry.current) or 0
    if key == "uniques" and oldCurrent >= total then
        -- One-time sources cannot be undone: no need to read them again.
        for i = 1, #list do done[list[i]] = true end
        return BuildProgressEntry(total, total, "hardcoded_quest"), true, false
    end
    local completed, read, sawDone = 0, true, false
    for i = 1, #list do
        local questID = list[i]
        local answer = QuestDone(questID)
        if answer then sawDone = true end
        if answer == nil then
            read = false
            answer = oldDone and oldDone[questID]
        end
        done[questID] = answer
        if answer then completed = completed + 1 end
    end
    if completed >= total then read = true end
    if not read then
        if not oldEntry then return nil, false, sawDone end
        completed = math.max(completed, oldCurrent)
    end
    return BuildProgressEntry(completed, total, "hardcoded_quest"), read, sawDone
end

---First craft / first gather bonuses used. Lines whose bonuses all have a quest are read here; the
---others come from the recipe scan. nil when neither has answered yet.
local function ReadFirstCraft(charData, skillLineID, oldEntry, trusted)
    local data = ns.ProfessionMidnightData
    local total = data and data.firstCraftTotal[skillLineID]
    if not total then return oldEntry end
    if total == 0 then return BuildProgressEntry(0, 0, "api_recipe") end
    local row = charData.recipes and charData.recipes[skillLineID]
    if not data.firstCraftByQuestOnly[skillLineID] then
        if row and row.firstCraftDoneCount and row.firstCraftTotalCount == total then
            return BuildProgressEntry(row.firstCraftDoneCount, total, "api_recipe")
        end
        return oldEntry
    end
    local current, read = oldEntry and tonumber(oldEntry.current) or 0, true
    if current < total then
        local completed = 0
        for _, questID in pairs(data.firstCraft[skillLineID]) do
            local answer = QuestDone(questID)
            if answer then completed = completed + 1 elseif answer == nil then read = false end
        end
        -- A used bonus never comes back, so a lower answer is a client without quest data.
        current = math.max(current, completed)
    end
    if not oldEntry and not (read and trusted) then return nil end
    if row then row.firstCraftDoneCount, row.firstCraftTotalCount = current, total end
    return BuildProgressEntry(current, total, "hardcoded_quest")
end

---Every profession has catch-up knowledge, so a maximum of 0 is no value: the client has none (yet).
---@return table|nil entry the live pair with its time, else the stored one; nil: unknown
---@return boolean read false when an older pair had to stay, or the client did not answer
local function ReadCatchUp(source, prev)
    local ok, info
    if not PS.loggingOut and C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
        ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, source.catchUpCurrencyID)
    end
    local quantity = ok and info and PS.SafeNumber(info.quantity)
    local cap = ok and info and PS.SafeNumber(info.maxQuantity)
    if quantity and cap and cap > 0 then
        local entry = BuildProgressEntry(quantity, cap, "api_currency")
        entry.readAt = time()
        return entry, true
    end
    local old = prev and prev.catchUp
    if type(old) ~= "table" or (tonumber(old.total) or 0) <= 0 then
        return nil, quantity ~= nil and cap ~= nil
    end
    local entry = BuildProgressEntry(tonumber(old.current), tonumber(old.total), "api_currency")
    entry.readAt = old.readAt or prev.lastUpdate
    return entry, false
end

-- An empty answer ("nothing completed") that would lower a counter counts only when it is repeated.
local EMPTY_CONFIRM_SEC = 10
local emptySince = {} -- [skillLineID] = GetTime() of the first such answer

---Without a collected one-time source nothing proves that an empty answer is real: the client may have no
---quest data yet, or last week's flag was cleared late.
---@param prev table|nil stored progress of this week
---@param allRead boolean every quest gave an answer in this pass
---@return boolean stands
local function EmptyReadStands(skillLineID, prev, allRead)
    local atStake = false
    for i = 1, #RECURRING_WEEKLY_PROGRESS_KEYS do
        local entry = prev and prev[RECURRING_WEEKLY_PROGRESS_KEYS[i]]
        if type(entry) == "table" and (tonumber(entry.current) or 0) > 0 then atStake = true end
    end
    local now = GetTime()
    if not atStake or (allRead and emptySince[skillLineID] and now - emptySince[skillLineID] >= EMPTY_CONFIRM_SEC) then
        emptySince[skillLineID] = nil
        return true
    end
    if allRead and not emptySince[skillLineID] then
        emptySince[skillLineID] = now
        -- The game sends no event for a cleared weekly flag.
        C_Timer.After(EMPTY_CONFIRM_SEC + 1, function() WarbandNexus:RefreshCurrentCharacterKnowledgeProgress() end)
    end
    return false
end

--- progress.readAt: time() of the last pass that read every source (exported as weekly_measured_at).
--- lastUpdate only says which week the counters belong to; it moves on every pass.
--- progress.doneQuests: [questID] = true / false for every quest that was read; a missing ID is unknown.
---
--- A lower count is news on a normal pass (last week's flag cleared late, an old wrong "done"). It is no
--- reading while the client has no quest data: during PLAYER_LOGOUT teardown (PS.loggingOut) and early
--- after login every quest answers "not completed". Then the stored counters of this week stay
--- (EmptyReadStands decides for a character without any collected one-time source).
local function CollectMidnightKnowledgeProgressForSkillLine(charData, skillLineID, professionName, expansionName)
    local source = MIDNIGHT_WEEKLY_SOURCES[skillLineID]
    if not source then return false end

    local bucket = EnsureSkillLineBucket(charData, skillLineID, professionName, expansionName or "Midnight")
    if not bucket then return false end

    local prev = bucket.weeklyKnowledge
        or (charData.professionWeeklyKnowledge and charData.professionWeeklyKnowledge[skillLineID])
    if type(prev) ~= "table" then prev = nil end
    if prev then NormalizeProgressTotals(prev, skillLineID) end
    local prevSameWeek = prev and not HasWeeklyResetOccurredForTimestamp(prev.lastUpdate or 0) or false

    local progress, done = {}, {}
    local allRead, sawDone = true, false
    for i = 1, #QUEST_SOURCE_KEYS do
        local key = QUEST_SOURCE_KEYS[i]
        local keep = prev and (key == "uniques" or prevSameWeek)
        local entry, read, saw = ReadQuestSource(source, key, keep and prev[key] or nil, keep and prev.doneQuests or nil, done)
        progress[key] = entry
        allRead = allRead and read
        sawDone = sawDone or saw
    end

    local knownUniques = prev and type(prev.uniques) == "table" and tonumber(prev.uniques.current) or 0
    local trusted = false
    if not PS.loggingOut then
        if sawDone then
            trusted = true
            emptySince[skillLineID] = nil
        elseif knownUniques == 0 then
            trusted = EmptyReadStands(skillLineID, prevSameWeek and prev or nil, allRead)
        else
            trusted = AnyQuestDone(source.uniques)
        end
    end
    local contradicted = false
    for i = 1, #QUEST_SOURCE_KEYS do
        local key = QUEST_SOURCE_KEYS[i]
        local old, new = prev and prev[key], progress[key]
        local keep = prev and (key == "uniques" or prevSameWeek)
        local lower = keep and type(old) == "table" and new and (tonumber(old.current) or 0) > new.current
        if lower and (key == "uniques" or not trusted) then
            new.current = tonumber(old.current)
            contradicted = true
        else
            lower = false
            if not trusted and not prev and new and new.current == 0 then progress[key] = nil end
        end
        if source[key] and (lower or not trusted) then
            for q = 1, #source[key] do
                local questID = source[key][q]
                if not done[questID] then
                    done[questID] = nil
                    if keep and prev.doneQuests then done[questID] = prev.doneQuests[questID] end
                end
            end
        end
    end

    local catchUpRead
    progress.firstCraft = ReadFirstCraft(charData, skillLineID, prev and prev.firstCraft, trusted)
    progress.catchUp, catchUpRead = ReadCatchUp(source, prev)
    progress.doneQuests = done
    -- An untrusted pass says nothing about a week that has no reading yet.
    progress.lastUpdate = (trusted or sawDone or prevSameWeek or not prev) and time() or prev.lastUpdate
    progress.readAt = trusted and allRead and catchUpRead and not contradicted and time() or (prev and prev.readAt) or nil

    if WeeklyKnowledgeProgressEqual(bucket.weeklyKnowledge, progress) then
        if bucket.weeklyKnowledge then
            bucket.weeklyKnowledge.lastUpdate = progress.lastUpdate or time()
            bucket.weeklyKnowledge.readAt = progress.readAt
            bucket.weeklyKnowledge.doneQuests = done
            if progress.catchUp then bucket.weeklyKnowledge.catchUp = progress.catchUp end
        end
        return false
    end

    bucket.weeklyKnowledge = progress

    -- 2026-10-22: no legacy mirror. charData.professionWeeklyKnowledge[sl] was the same table as
    -- bucket.weeklyKnowledge, so SavedVariables wrote it twice; readers fall back to the mirror
    -- only for skill lines with no bucket. Drop this line's mirror entry now that the bucket has it.
    local mirror = charData.professionWeeklyKnowledge
    if mirror then
        mirror[skillLineID] = nil
        if next(mirror) == nil then charData.professionWeeklyKnowledge = nil end
    end
    return true
end

local function RefreshAllMidnightKnowledgeProgressForCharacter(charData)
    if not charData then return 0 end
    local owned = CollectOwnedParentSkillLines(charData)
    local refreshed = 0
    for skillLineID in pairs(MIDNIGHT_WEEKLY_SOURCES) do
        if (owned[MIDNIGHT_SKILLLINE_TO_PARENT[skillLineID]] or owned[skillLineID])
            and CollectMidnightKnowledgeProgressForSkillLine(charData, skillLineID, nil, "Midnight") then
            refreshed = refreshed + 1
        end
    end
    return refreshed
end

local function CollectMidnightKnowledgeProgressData()
    if not WarbandNexus or not WarbandNexus.db then return end
    if not C_TradeSkillUI or not C_TradeSkillUI.GetProfessionChildSkillLineID then return end

    local charKey = ResolveTrackedCharactersTableKey()
    if not charKey then return end
    local charData = WarbandNexus.db.global.characters and WarbandNexus.db.global.characters[charKey]
    if not charData then return end

    local slOk, skillLineID = pcall(C_TradeSkillUI.GetProfessionChildSkillLineID)
    if not slOk or not skillLineID or not MIDNIGHT_WEEKLY_SOURCES[skillLineID] then return end

    local professionName, expansionName
    if C_TradeSkillUI.GetProfessionInfoBySkillLineID then
        local piOk, profInfo = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, skillLineID)
        if piOk and profInfo then
            professionName = SafeAPIString(profInfo.parentProfessionName) or SafeAPIString(profInfo.professionName)
            expansionName = SafeAPIString(profInfo.professionName)
        end
    end

    if CollectMidnightKnowledgeProgressForSkillLine(charData, skillLineID, professionName, expansionName) then
        NotifyCollectorUpdate("profession", E.PROFESSION_DATA_UPDATED, charKey)
    end
end

---Every known knowledge source of one skill line with its state, for any character, online or not.
---Allocates its result: call it on hover or when a window is filled, not per row.
---@param charData table db.global.characters row
---@param skillLineID number Midnight child skill line
---@return table|nil nil when the line has no Midnight sources, else {
---  progress = table|nil,   GetCharacterWeeklyKnowledge (firstCraft and catchUp are read from here)
---  readAt = number|nil,    time() of the last complete reading
---  groups = { {            uniques, treatise, weeklyQuest, treasure, gathering; only those that exist
---    key = string, weekly = boolean,
---    current = number|nil, total = number,          current nil: never read
---    pointsDone = number|nil, pointsTotal = number|nil,   pointsDone nil: a source is unknown
---    sources = { {
---      questID = number|nil,   rotating weekly quest: the finished variant, nil when unknown
---      questIDs = table|nil,   rotating weekly quest only: all variants, one of them counts
---      itemID = number|nil, points = number|nil,
---      done = true|false|nil,  nil: unknown (saved before the source was listed, or never read)
---    } },
---  } },
---}
function WarbandNexus:GetProfessionKnowledgeSources(charData, skillLineID)
    local source = MIDNIGHT_WEEKLY_SOURCES[skillLineID]
    if not source or not charData then return nil end
    local progress = self:GetCharacterWeeklyKnowledge(charData, skillLineID)
    local answers = progress and progress.doneQuests or {}
    local isOldWeek = progress and HasWeeklyResetOccurredForTimestamp(progress.lastUpdate or 0)
    local data = ns.ProfessionMidnightData
    local groups = {}
    for i = 1, #QUEST_SOURCE_KEYS do
        local key = QUEST_SOURCE_KEYS[i]
        local list = source[key]
        if list then
            local entry = progress and progress[key]
            local group = { key = key, weekly = key ~= "uniques", current = entry and entry.current or nil,
                total = SourceTotal(source, key), pointsDone = 0, pointsTotal = 0, sources = {} }
            -- Rows saved without answers: an empty or a full counter still says it for every quest.
            local assumed
            local hasAnswers = false
            for q = 1, #list do hasAnswers = hasAnswers or answers[list[q]] ~= nil end
            if group.weekly and isOldWeek then
                assumed, hasAnswers = false, false
            elseif entry and not hasAnswers then
                if entry.current == 0 then assumed = false elseif entry.current >= #list then assumed = true end
            end
            local function Add(questID, questIDs, isDone)
                local id = questID or questIDs[1]
                local points = data and data.sourcePoints[id]
                group.sources[#group.sources + 1] = { questID = questID, questIDs = questIDs,
                    itemID = data and data.sourceItem[id], points = points, done = isDone }
                group.pointsTotal = group.pointsTotal and points and group.pointsTotal + points
                if isDone == nil or not points then
                    group.pointsDone = nil
                elseif isDone and group.pointsDone then
                    group.pointsDone = group.pointsDone + points
                end
            end
            if group.total < #list then
                local finished
                for q = 1, #list do
                    if hasAnswers and answers[list[q]] then finished = list[q] end
                end
                local isDone = assumed
                if entry and isDone == nil then isDone = entry.current >= group.total end
                Add(finished, list, isDone)
            else
                for q = 1, #list do
                    local isDone = assumed
                    if hasAnswers then isDone = answers[list[q]] end
                    Add(list[q], nil, isDone)
                end
            end
            groups[#groups + 1] = group
        end
    end
    return { progress = progress, readAt = progress and progress.readAt, groups = groups }
end

-- Read by ProfessionService.lua (recipe summary, currency / quest refresh, logout flush) and _Login.
PS.MIDNIGHT_WEEKLY_SOURCES = MIDNIGHT_WEEKLY_SOURCES
PS.QuestDone = QuestDone
PS.MIDNIGHT_CATCHUP_CURRENCY = MIDNIGHT_CATCHUP_CURRENCY
PS.catchUpCurrencyToSkillLine = catchUpCurrencyToSkillLine
PS.CollectMidnightKnowledgeProgressForSkillLine = CollectMidnightKnowledgeProgressForSkillLine
PS.RefreshAllMidnightKnowledgeProgressForCharacter = RefreshAllMidnightKnowledgeProgressForCharacter
