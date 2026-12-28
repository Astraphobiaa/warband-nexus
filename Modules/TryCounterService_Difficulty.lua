--[[
    Warband Nexus - Try Counter difficulty gating (split from TryCounterService.lua, 2026-10-22)
    DifficultyID -> dropDifficulty labels, live / encounter difficulty resolution, drop filtering
    and the difficulty debug lines. Loaded after TryCounterService.lua; uses
    ns.TryCounter.Runtime + TC.Fns.
]]

local _, ns = ...

local TC = ns.TryCounter or {}
local Fns = TC.Fns
local RT = TC.Runtime

assert(Fns and RT and RT.tryCounterInstanceDiffCache, "TryCounterService_Difficulty: load TryCounterService.lua first")

-- Owned by TryCounterService.lua (separate chunk); shared through the Runtime table.
local tryCounterInstanceDiffCache = RT.tryCounterInstanceDiffCache

local GetTime = GetTime
local IsInInstance = IsInInstance
local GetInstanceInfo = GetInstanceInfo
local C_Item = C_Item
local format = string.format
local issecretvalue = issecretvalue  -- nil pre-12.0, function in 12.0+

-- Maps WoW difficultyID (from ENCOUNTER_END / GetRaidDifficultyID / GetDungeonDifficultyID)
-- to our dropDifficulty label strings.  Complete as of Patch 12.0.5 (May 2026).
-- https://warcraft.wiki.gg/wiki/DifficultyID
-- Regression: tests/test_trycounter.lua mirrors this table plus ResolveDifficultyLabel, DoesDifficultyMatch, FilterDropsByDifficulty.
local DIFFICULTY_ID_TO_LABELS = {
    -- Mythic tier
    [16]  = "Mythic",   -- Mythic raid
    [23]  = "Mythic",   -- Mythic dungeon
    [8]   = "Mythic",   -- Mythic Keystone
    [233] = "Mythic",   -- Mythic raid, flexible size (Sporefall, Unbinding of Kith'ix)
    -- Heroic tier
    [15]  = "Heroic",   -- Heroic raid
    [2]   = "Heroic",   -- Heroic dungeon
    [5]   = "Heroic",   -- 10-player Heroic (legacy)
    [6]   = "25H",      -- 25-player Heroic (legacy)
    -- Normal tier
    [14]  = "Normal",   -- Normal raid (flex)
    [1]   = "Normal",   -- Normal dungeon
    [3]   = "10N",      -- 10-player Normal (legacy)
    [4]   = "25N",      -- 25-player Normal (legacy)
    [9]   = "Normal",   -- 40-player raid (MC, BWL, AQ40, Naxx)
    [148] = "Normal",   -- 20-player raid (ZG, AQ20) -- warcraft.wiki.gg DifficultyID, Classic table
    [150] = "Normal",   -- Normal dungeon (alternate)
    [172] = "Normal",   -- World Boss
    [205] = "Normal",   -- Follower dungeon
    [216] = "Normal",   -- Quest (party) — Midnight leveling/quest dungeons
    [208] = "Normal",   -- Delves
    -- LFR tier
    [7]   = "LFR",      -- Looking for Raid (legacy, pre-SoO)
    [17]  = "LFR",      -- Looking for Raid (flex)
    -- Timewalking: loot tables of its own. Many dungeons offer Heroic and Timewalking side by side with
    -- different loot, so a drop of both says so ("Heroic/Timewalking"). JournalItemXDifficulty, 12.1.7.
    [24]  = "Timewalking",   -- dungeon
    [33]  = "Timewalking",   -- raid
    [151] = "Timewalking",   -- Looking for Raid
    [257] = "Timewalking",   -- raid (Difficulty table 12.1.7, no map uses it yet)
    -- No loot at all, see NO_LOOT_DIFFICULTIES
    [220] = "Story",         -- Story raid (solo)
    [236] = "Lorewalking",   -- dungeon
    [241] = "Lorewalking",   -- raid
    -- Event tier (holiday bosses, world events)
    [18]  = "Normal",   -- Event raid
    [19]  = "Normal",   -- Event dungeon
    [232] = "Normal",   -- Event dungeon (alternate)
}
-- Bind onto RT here (not in the early RT.* block ~line 2045) so the satellite files
-- (TryCounterService_Loot.lua difficulty-skip path) get the real table, not nil.
RT.DIFFICULTY_ID_TO_LABELS = DIFFICULTY_ID_TO_LABELS

-- Bosses die here without a drop: Story raids award no loot (warcraft.wiki.gg Story mode), and no journal
-- item lists Story or Lorewalking, which also have no fallback difficulty (client tables 12.1.7).
local NO_LOOT_DIFFICULTIES = { [220] = true, [236] = true, [241] = true }

function Fns.IsTimewalkingDifficulty(difficultyID)
    if type(difficultyID) ~= "number" or (issecretvalue and issecretvalue(difficultyID)) then return false end
    return DIFFICULTY_ID_TO_LABELS[difficultyID] == "Timewalking"
end

function Fns.ResolveDifficultyLabel(difficultyID)
    if not difficultyID or type(difficultyID) ~= "number" then return nil end
    if issecretvalue and issecretvalue(difficultyID) then return nil end
    local mapped = DIFFICULTY_ID_TO_LABELS[difficultyID]
    if mapped then return mapped end
    if _G.GetDifficultyInfo then
        local ok, _, _, isHeroic, isChallengeMode, _, displayMythic, _, isLFR = pcall(_G.GetDifficultyInfo, difficultyID)
        if issecretvalue then
            -- Secret booleans error on a truth test; treat them as unknown (false).
            if issecretvalue(isHeroic) then isHeroic = nil end
            if issecretvalue(isChallengeMode) then isChallengeMode = nil end
            if issecretvalue(displayMythic) then displayMythic = nil end
            if issecretvalue(isLFR) then isLFR = nil end
        end
        if ok and isLFR then
            return "LFR"
        end
        if ok and isChallengeMode then
            return "Mythic"
        end
        if ok and displayMythic then
            return "Mythic"
        end
        if ok and isHeroic then
            return "Heroic"
        end
    end
    return nil
end

function Fns.ResolveLiveInstanceDifficultyID(instanceType, giDifficulty)
    local d = giDifficulty
    if issecretvalue and issecretvalue(d) then d = nil end
    if type(d) == "number" and d > 0 then return d end

    local it = instanceType
    if issecretvalue and issecretvalue(it) then it = nil end

    if it == "party" then
        local CCM = C_ChallengeMode
        if CCM and CCM.GetActiveKeystoneInfo then
            local level = select(1, CCM.GetActiveKeystoneInfo())
            if not (issecretvalue and issecretvalue(level)) and level and type(level) == "number" and level > 0 then
                return 8 -- Mythic Keystone
            end
        end
        local dd = GetDungeonDifficultyID and GetDungeonDifficultyID()
        if not (issecretvalue and issecretvalue(dd)) and dd and type(dd) == "number" and dd > 0 then
            return dd
        end
    elseif it == "raid" then
        local rd = GetRaidDifficultyID and GetRaidDifficultyID()
        if not (issecretvalue and issecretvalue(rd)) and rd and type(rd) == "number" and rd > 0 then
            return rd
        end
    elseif it == "scenario" then
        -- Megadungeons (Mechagon, Dawn of the Infinite) report instanceType "scenario"; use dungeon difficulty.
        local dd = GetDungeonDifficultyID and GetDungeonDifficultyID()
        if not (issecretvalue and issecretvalue(dd)) and dd and type(dd) == "number" and dd > 0 then
            return dd
        end
    end
    return nil
end

local MatchSingleDifficulty
function MatchSingleDifficulty(label, requiredDifficulty, difficultyID)
    if requiredDifficulty == "Timewalking" then
        return label == "Timewalking"
    elseif requiredDifficulty == "Heroic/Timewalking" then
        return label == "Timewalking" or MatchSingleDifficulty(label, "Heroic", difficultyID)
    elseif requiredDifficulty == "Mythic" then
        return label == "Mythic"
    elseif requiredDifficulty == "Heroic" then
        -- Threshold: Heroic+ (Heroic, Mythic, legacy 25H) — matches standard "drops on Heroic or higher" mounts
        -- like Invincible's Reins (25H only, covered by "25H" explicit) or Life-Binder's Handmaiden (Heroic+).
        return label == "Heroic" or label == "Mythic" or label == "25H"
    elseif requiredDifficulty == "25H" then
        return label == "25H"
    elseif requiredDifficulty == "Normal" then
        -- Flex Normal / Heroic / Mythic raid & legacy sizes — excludes LFR/TW-LFR.
        return label == "Normal" or label == "Heroic" or label == "Mythic" or label == "10N" or label == "25N"
    elseif requiredDifficulty == "10N" then
        return label == "10N"
    elseif requiredDifficulty == "25N" then
        return label == "25N"
    elseif requiredDifficulty == "25-man" then
        -- Legacy 25-player (or flex Ulduar Normal); e.g. Ulduar Mimiron's Head.
        return label == "25N" or label == "25H" or label == "Normal"
    elseif requiredDifficulty == "LFR" then
        return label == "LFR"
    end
    return false
end

function Fns.DoesDifficultyMatch(difficultyID, requiredDifficulty)
    if not requiredDifficulty or requiredDifficulty == "All Difficulties" then
        return true
    end
    if not difficultyID then return false end
    if issecretvalue and issecretvalue(difficultyID) then return false end

    local label = Fns.ResolveDifficultyLabel(difficultyID)
    if not label then return false end

    -- Array form: explicit whitelist (OR across entries, no threshold expansion).
    if type(requiredDifficulty) == "table" then
        for i = 1, #requiredDifficulty do
            local req = requiredDifficulty[i]
            if type(req) == "string" then
                if MatchSingleDifficulty(label, req, difficultyID) then
                    return true
                end
            end
        end
        return false
    end

    return MatchSingleDifficulty(label, requiredDifficulty, difficultyID)
end

--- Chat segment for a drop's difficulty requirement ([WN-Drops] lines).
--- Array form lists every accepted difficulty and greens only the one the player is currently in;
--- the others are gray ("drops there too, you are just not in it"). Red is reserved for a single
--- gate the player fails, amber for "current difficulty unknown".
---@param reqDiff string|table|nil
---@param encDiff number|nil
---@return string
function Fns.FormatDropDifficultySegment(reqDiff, encDiff)
    if not reqDiff or reqDiff == "All Difficulties" then return "|cff888888\226\128\148|r" end
    local label = nil
    if not (issecretvalue and issecretvalue(encDiff)) and encDiff then
        label = Fns.ResolveDifficultyLabel(encDiff)
    end
    if type(reqDiff) == "table" then
        local parts = {}
        for i = 1, #reqDiff do
            local d = reqDiff[i]
            if type(d) == "string" then
                -- Exact label compare, not DoesDifficultyMatch: "Heroic" is a threshold that also
                -- matches Mythic, which would green both entries while standing in Mythic.
                local color = "|cffffaa00"
                if label or encDiff then
                    color = (label == d) and "|cff00ff00" or "|cff888888"
                end
                parts[#parts + 1] = color .. d .. "|r"
            end
        end
        if #parts == 0 then return "|cff888888\226\128\148|r" end
        return "(" .. table.concat(parts, "/") .. ")"
    end
    if not label and not encDiff then return "(|cffffaa00" .. reqDiff .. "|r)" end
    local color = Fns.DoesDifficultyMatch(encDiff, reqDiff) and "|cff00ff00" or "|cffff6666"
    return "(" .. color .. reqDiff .. "|r)"
end

function Fns.ResolveEffectiveEncounterDifficultyID(inInstance, recentKillDiff)
    -- Priority 0: ENCOUNTER_START cache (captured at pull, typically non-secret in Midnight 12.0).
    -- This beats GetInstanceInfo because it persists through the brief secret-value window that
    -- can wrap GetInstanceInfo return values during active encounters.
    if RT.currentEncounterCache.difficultyID
        and type(RT.currentEncounterCache.difficultyID) == "number"
        and RT.currentEncounterCache.difficultyID > 0
        and RT.currentEncounterCache.startTime > 0
        and (GetTime() - RT.currentEncounterCache.startTime) <= RT.ENCOUNTER_CACHE_TTL then
        return RT.currentEncounterCache.difficultyID
    end

    if inInstance then
        local _, typ, liveDiff, _, _, _, _, iid = GetInstanceInfo()
        local safeIid = iid
        if issecretvalue and issecretvalue(safeIid) then safeIid = nil end
        local safeLive = liveDiff
        if issecretvalue and issecretvalue(safeLive) then safeLive = nil end
        local resolvedLive = Fns.ResolveLiveInstanceDifficultyID(typ, safeLive)
        if tryCounterInstanceDiffCache.instanceID and safeIid
            and tryCounterInstanceDiffCache.instanceID == safeIid
            and tryCounterInstanceDiffCache.difficultyID
            and tryCounterInstanceDiffCache.difficultyID > 0 then
            return tryCounterInstanceDiffCache.difficultyID
        end
        if resolvedLive then
            return resolvedLive
        end
    end
    if not (issecretvalue and issecretvalue(recentKillDiff)) and recentKillDiff then
        return recentKillDiff
    end
    -- No guess past this point. The old last resort was GetRaidDifficultyID() or GetDungeonDifficultyID(),
    -- but the raid preference is always a number (warcraft.wiki.gg API_GetRaidDifficultyID), so inside a
    -- 5-man it returned e.g. 14 and gated Heroic / Mythic dungeon drops out. Unknown fails closed.
    return nil
end

function Fns.ResolveEncounterDifficultyForLootGating(inInstance, recentKillDiff, liveDifficultyID)
    local d = Fns.ResolveEffectiveEncounterDifficultyID(inInstance, recentKillDiff)
    if issecretvalue and issecretvalue(d) then
        d = nil
    end
    if not d and not (issecretvalue and issecretvalue(liveDifficultyID)) and liveDifficultyID then
        d = liveDifficultyID
    end
    if not d and inInstance then
        local _, _, liveDiff = GetInstanceInfo()
        if not (issecretvalue and issecretvalue(liveDiff)) and liveDiff then
            d = liveDiff
        end
    end
    return d
end

---The two difficulty names of the "requires X (current: Y)" lines. A whitelist can be narrower than its
---label (Mythic, not Mythic Keystone), so it uses the client's own difficulty names for both.
---@return string required
---@return string current
function Fns.DescribeDifficultyGate(drop, encounterDiffID)
    local current = encounterDiffID
    if issecretvalue and issecretvalue(current) then current = nil end
    local ids, gate = drop and drop.difficultyIDs, drop and drop.dropDifficulty
    if ids and #ids > 0 then
        local names, seen = {}, {}
        local function NameOf(id)
            local ok, name = pcall(GetDifficultyInfo, id)
            if ok and not (issecretvalue and issecretvalue(name)) and type(name) == "string" and name ~= "" then return name end
            return DIFFICULTY_ID_TO_LABELS[id] or tostring(id)
        end
        for i = 1, #ids do
            local name = NameOf(ids[i])
            if not seen[name] then seen[name] = true; names[#names + 1] = name end
        end
        return table.concat(names, "/"), current and NameOf(current) or "?"
    end
    if type(gate) == "table" then gate = table.concat(gate, "/") end
    return gate or "?", current and (DIFFICULTY_ID_TO_LABELS[current] or tostring(current)) or "?"
end

---Does the drop's whitelist hold this difficulty? A drop without one takes every difficulty.
local function IsDifficultyListed(drop, difficultyID)
    local ids = drop.difficultyIDs
    if type(ids) ~= "table" or #ids == 0 then return true end
    if not difficultyID or (issecretvalue and issecretvalue(difficultyID)) then return false end
    for i = 1, #ids do
        if ids[i] == difficultyID then return true end
    end
    return false
end

function Fns.FilterDropsByDifficulty(drops, encounterDiffID)
    local trackable = {}
    local diffSkipped = nil
    if not drops then return trackable, diffSkipped end
    if encounterDiffID and not (issecretvalue and issecretvalue(encounterDiffID))
        and NO_LOOT_DIFFICULTIES[encounterDiffID] then
        return trackable, diffSkipped
    end
    for i = 1, #drops do
        local drop = drops[i]
        local reqDiff = drop.dropDifficulty
        local diffID = encounterDiffID
        local diffOk = true
        if reqDiff then
            if encounterDiffID then
                diffOk = Fns.DoesDifficultyMatch(encounterDiffID, reqDiff)
            else
                -- Fail-closed by default when difficulty is unknown (prevents Mythic mount +1 on Normal).
                -- Exception: Mythic-only drops in scenario megadungeons (Mechagon, DotI) — no per-boss
                -- kill statistic and GetInstanceInfo difficulty is often nil; these instances are Mythic-only.
                -- Multi-return trap: `X and X()` truncates to one value, dropping instType (Lua 5.1).
                -- Guard the call separately so both returns survive.
                local inInst, instType
                if Fns.GetTryCounterInstanceType then
                    inInst, instType = Fns.GetTryCounterInstanceType()
                end
                if inInst and instType == "scenario" and reqDiff == "Mythic" then
                    diffOk = true
                    diffID = 23 -- what the whitelist below is asked about
                else
                    diffOk = false
                end
            end
        end
        -- difficultyIDs whitelist: when present, encounter difficultyID MUST be in the list.
        -- Required because the "Mythic" label aliases multiple WoW IDs (16 = Mythic raid,
        -- 8 = Mythic Keystone, 23 = Mythic dungeon). Same npcID can appear in M+ dungeon
        -- AND raid (e.g. Midnight Falls — npcID 214650 in March on Quel'Danas Mythic raid vs the
        -- same npcID appearing in M+ Mythic dungeon contexts); the raid-only
        -- mount must not increment on M+ kills.
        diffOk = diffOk and IsDifficultyListed(drop, diffID)
        if diffOk then
            if Fns.IsDropLootableByPlayer(drop) and not Fns.IsDropSettled(drop) then
                trackable[#trackable + 1] = drop
            end
        elseif not diffSkipped and reqDiff ~= "Timewalking" then
            diffSkipped = { drop = drop }
        end
    end

    -- Per-drop instance MapID exclusions (GetInstanceInfo index 8): same npcID reused across
    -- unrelated instances (e.g. Legion Seat of the Triumvirate vs Midnight raid Midnight Falls).
    if #trackable > 0 then
        local mapInstanceID = select(8, GetInstanceInfo())
        -- issecretvalue first: comparing a secret (`> 0`) throws in tainted code.
        if not (issecretvalue and issecretvalue(mapInstanceID)) and mapInstanceID
            and type(mapInstanceID) == "number" and mapInstanceID > 0 then
            local filtered = {}
            for ti = 1, #trackable do
                local drop = trackable[ti]
                local excl = drop and drop.excludeInstanceIDs
                local skip = false
                if type(excl) == "table" then
                    for ei = 1, #excl do
                        if excl[ei] == mapInstanceID then
                            skip = true
                            break
                        end
                    end
                end
                if not skip then
                    filtered[#filtered + 1] = drop
                end
            end
            trackable = filtered
        end
    end

    return trackable, diffSkipped
end

-- ANY-BOSS DIFFICULTY DROPS (CollectibleSourceDB.anyBossDifficultyDrops)
-- Items that roll on every boss kill at a difficulty (Reins of the Infinite Timereaver: any
-- Timewalking boss). The npc lane only saw the bosses whose npcID happened to be listed AND whose
-- corpse opened a loot window, so most Timewalking kills went uncounted. This lane counts them
-- straight off ENCOUNTER_END's difficulty instead, and owns the miss at that difficulty.

-- [itemID] = rule. Built on first use; the source table is static data.
local anyBossDropByItemID = nil
-- One table instead of several locals (chunk local budget).
--   encounterID / time : last kill this lane counted (ENCOUNTER_END + BOSS_KILL dedup)
--   handledAt / handledDiff : last kill whose difficulty matched a rule, counted or not (held,
--                             collected). Ownership hangs on this, so a kill the lane never saw
--                             (secret `success`) still counts on the corpse-loot lane.
local anyBossState = { encounterID = nil, time = 0, handledAt = 0, handledDiff = nil }
-- How long a handled kill keeps the other lanes off its items. Same window as the lootless mark.
local ANY_BOSS_OWNER_TTL = RT.ENCOUNTER_OBJECT_TTL or 300

local function GetAnyBossDropIndex()
    if anyBossDropByItemID then return anyBossDropByItemID end
    local idx = {}
    local db = ns.CollectibleSourceDB
    local rules = db and db.anyBossDifficultyDrops
    if type(rules) == "table" then
        for i = 1, #rules do
            local r = rules[i]
            if type(r) == "table" and type(r.itemID) == "number" then idx[r.itemID] = r end
        end
    end
    anyBossDropByItemID = idx
    return idx
end

local function AnyBossRuleMatchesDifficulty(rule, diffID)
    if issecretvalue and issecretvalue(diffID) then return false end
    if type(diffID) ~= "number" then return false end
    -- A rule with no difficulty scope would claim every boss in the game: refuse it.
    if not rule.dropDifficulty and not rule.difficultyIDs then return false end
    if rule.dropDifficulty and not Fns.DoesDifficultyMatch(diffID, rule.dropDifficulty) then return false end
    local ids = rule.difficultyIDs
    if type(ids) == "table" and #ids > 0 then
        for i = 1, #ids do
            if ids[i] == diffID then return true end
        end
        return false
    end
    return true
end

-- Encounter-start cache, then the instance-entry snapshot, then live instance difficulty.
local function ResolveCurrentKillDifficulty()
    local inInst = IsInInstance()
    if issecretvalue and issecretvalue(inInst) then inInst = nil end
    local d = Fns.ResolveEncounterDifficultyForLootGating(inInst, nil, nil)
    if issecretvalue and issecretvalue(d) then return nil end
    if type(d) ~= "number" then return nil end
    return d
end

-- ENCOUNTER_START's cache lives 20 min (RT.ENCOUNTER_CACHE_TTL) and the handler / BOSS_KILL promote
-- its difficulty. Written in another instance, it must not stamp that difficulty on this kill.
local function IsEncounterCacheFromOtherInstance()
    local c = RT.currentEncounterCache
    local cachedIid = c and c.instanceID
    if not cachedIid then return false end
    local _, _, _, _, _, _, _, iid = GetInstanceInfo()
    if issecretvalue and issecretvalue(iid) then return false end
    return iid ~= nil and iid ~= cachedIid
end

-- Instance-entry snapshot, then live instance difficulty; skips the encounter cache.
local function ResolveInstanceDifficultyWithoutEncounterCache()
    local _, typ, liveDiff, _, _, _, _, iid = GetInstanceInfo()
    if issecretvalue and issecretvalue(iid) then iid = nil end
    if issecretvalue and issecretvalue(liveDiff) then liveDiff = nil end
    local snap = tryCounterInstanceDiffCache
    if iid and snap.instanceID == iid and type(snap.difficultyID) == "number" and snap.difficultyID > 0 then
        return snap.difficultyID
    end
    return Fns.ResolveLiveInstanceDifficultyID(typ, liveDiff)
end

---True when `drop` is an any-boss item and the lane handled a kill at its difficulty within the
---owner window. That kill's attempt is already taken (or deliberately skipped: held / found), so every
---other lane (corpse loot, chat loot, lootless fallback) must not add a second one. Outside that
---difficulty, or for a kill the lane never saw, the npc rows work as before.
---@param drop table
---@param difficultyID number|nil known kill difficulty; resolved from the caches when nil/secret
---@return boolean
function Fns.IsDropOwnedByAnyBossLane(drop, difficultyID)
    if type(drop) ~= "table" or type(drop.itemID) ~= "number" then return false end
    local rule = GetAnyBossDropIndex()[drop.itemID]
    if not rule then return false end
    local st = anyBossState
    if st.handledAt <= 0 or (GetTime() - st.handledAt) > ANY_BOSS_OWNER_TTL then return false end
    if not AnyBossRuleMatchesDifficulty(rule, st.handledDiff) then return false end
    local d = difficultyID
    if issecretvalue and issecretvalue(d) then d = nil end
    if type(d) ~= "number" then d = ResolveCurrentKillDifficulty() end
    -- Difficulty unreadable now (secret instance info at loot time): the handled kill decides, so a
    -- loot lane that read the kill's difficulty from its recent-kill record cannot count it again.
    if type(d) ~= "number" then return true end
    return AnyBossRuleMatchesDifficulty(rule, d)
end

---One attempt per successful boss kill for every anyBossDifficultyDrops row whose difficulty matches,
---whatever the boss npcID / encounterID. Called from OnTryCounterEncounterEnd (success only).
---Sets the reseed mark on what it counted, so a find on this same kill reports the right attempt
---number (AdjustPreResetForDelayedReseed) and NEW_MOUNT_ADDED can still announce an unlisted boss's drop.
---@param encounterID number|nil cache-promoted by the handler; may be secret or nil
---@param difficultyID number|nil cache-promoted by the handler; may be secret or nil
function Fns.ProcessAnyBossDifficultyMiss(encounterID, difficultyID)
    if not Fns.IsAutoTryCounterEnabled() then return end
    local db = ns.CollectibleSourceDB
    local rules = db and db.anyBossDifficultyDrops
    if type(rules) ~= "table" or #rules == 0 then return end
    -- Instance difficulties only. A world boss routed through BOSS_KILL inherits the cached difficulty
    -- of the last Timewalking boss (20 min cache) and must not take an attempt.
    if not Fns.IsRaidOrDungeonInstance() then return end

    local diff = difficultyID
    if issecretvalue and issecretvalue(diff) then diff = nil end
    if IsEncounterCacheFromOtherInstance() then
        -- The passed value may be that stale cache (we cannot tell a promoted one from the event's).
        diff = ResolveInstanceDifficultyWithoutEncounterCache()
    elseif type(diff) ~= "number" then
        diff = ResolveCurrentKillDifficulty()
    end
    if issecretvalue and issecretvalue(diff) then diff = nil end
    if type(diff) ~= "number" then return end  -- unknown difficulty fails closed, like FilterDropsByDifficulty

    local encID = encounterID
    if issecretvalue and issecretvalue(encID) then encID = nil end
    if type(encID) ~= "number" then encID = nil end

    -- ENCOUNTER_END and BOSS_KILL both reach here for one kill. The handler dedupes them by id/name;
    -- this covers the both-secret case, where it has neither.
    local now = GetTime()
    local st = anyBossState
    if st.time > 0 then
        local age = now - st.time
        if encID and st.encounterID == encID and age < 10 then return end
        if (not encID or not st.encounterID) and age < 3 then return end
    end

    -- Same filters ProcessMissedDrops applies on this lane, run here first so the reseed mark below
    -- lands only on what is actually counted.
    local matched = false
    local missed = {}
    for i = 1, #rules do
        local rule = rules[i]
        if type(rule) == "table" and type(rule.itemID) == "number"
            and AnyBossRuleMatchesDifficulty(rule, diff) then
            matched = true
            if not Fns.IsDropAttemptDone(rule)
                and not Fns.ShouldSkipMissIncrementForDrop(rule, true) then
                missed[#missed + 1] = rule
            end
        end
    end
    if not matched then return end
    st.encounterID = encID
    st.time = now
    st.handledAt = now
    st.handledDiff = diff
    if #missed == 0 then return end

    if Fns.TryCounterLootDebugDropLines then
        Fns.TryCounterLootDebugDropLines(ns.WarbandNexus, "AnyBoss", missed, 1)
    end
    -- anyBossLane: skips the ownership filter (this IS the owner) and the pending-reseed consume, which
    -- would otherwise eat the previous boss's mark and drop this kill's attempt.
    Fns.ProcessMissedDrops(missed, { attemptTimes = 1, anyBossLane = true })
    for i = 1, #missed do
        local tcType, tryKey = Fns.GetTryCountTypeAndKey(missed[i])
        if tryKey then Fns.MarkDropReseeded(tcType, tryKey) end
    end
end

function Fns.DebugLogDifficultyFilterEmpty(WN, context, drops, encounterDiffID, trackable, diffSkipped)
    if not WN or not Fns.IsTryCounterLootDebugEnabled(WN) then return end
    if trackable and #trackable > 0 then return end
    local label = Fns.ResolveDifficultyLabel(encounterDiffID)
    local drop = diffSkipped and diffSkipped.drop
    local req = Fns.DescribeDifficultyGate(drop, encounterDiffID)
    local collected = Fns.IsDropSettled(drop) and "yes" or "no"
    local encStr = (encounterDiffID ~= nil) and tostring(encounterDiffID) or "nil"
    local labelStr = label or "nil"
    local tmpl = (ns.L and ns.L["TRYCOUNTER_DIFF_FILTER_DEBUG"])
        or "Difficulty filter: no trackable drops (encDiff=%s, label=%s, required=%s, collected=%s)."
    WN:Print("|cff9370DB[WN-TC]|r " .. format(tmpl, encStr, labelStr, tostring(req), collected)
        .. " [" .. tostring(context) .. "]")
end

function Fns.TryCounterProbeRequirementText(reqDiff)
    local L = ns.L
    if not reqDiff or reqDiff == "" or reqDiff == "All Difficulties" then
        return (L and L["TRYCOUNTER_PROBE_REQ_ANY"]) or "any difficulty"
    end
    if reqDiff == "Mythic" then return (L and L["TRYCOUNTER_PROBE_REQ_MYTHIC"]) or "Mythic only" end
    if reqDiff == "LFR" then return (L and L["TRYCOUNTER_PROBE_REQ_LFR"]) or "LFR only" end
    if reqDiff == "Normal" then return (L and L["TRYCOUNTER_PROBE_REQ_NORMAL_PLUS"]) or "Normal+ raid (not LFR)" end
    if reqDiff == "Heroic" then return (L and L["TRYCOUNTER_PROBE_REQ_HEROIC"]) or "Heroic+ (includes Mythic & 25H)" end
    if reqDiff == "25H" then return (L and L["TRYCOUNTER_PROBE_REQ_25H"]) or "25-player Heroic only" end
    if reqDiff == "10N" then return (L and L["TRYCOUNTER_PROBE_REQ_10N"]) or "10-player Normal only" end
    if reqDiff == "25N" then return (L and L["TRYCOUNTER_PROBE_REQ_25N"]) or "25-player Normal only" end
    if reqDiff == "25-man" then return (L and L["TRYCOUNTER_PROBE_REQ_25MAN"]) or "25-player Normal or Heroic" end
    if reqDiff == "Timewalking" then return (L and L["TRYCOUNTER_PROBE_REQ_TIMEWALKING"]) or "Timewalking only" end
    return tostring(reqDiff)
end

function Fns.TryCounterDebugEmitMountProbeLine(WN, encName, ann, drop, effDiff)
    if not WN or not ann or not drop then return end
    local L = ns.L
    local reqDiff = drop.dropDifficulty
    local reqText = Fns.TryCounterProbeRequirementText(reqDiff or (drop.difficultyIDs and Fns.DescribeDifficultyGate(drop, effDiff)))
    local diffUnknown = not effDiff or (issecretvalue and issecretvalue(effDiff))
    local diffMatches = not diffUnknown and IsDifficultyListed(drop, effDiff)
        and (not reqDiff or reqDiff == "All Difficulties" or Fns.DoesDifficultyMatch(effDiff, reqDiff))
    local done = Fns.IsDropSettled(drop)
    local statusText
    if done then
        statusText = (L and L["TRYCOUNTER_PROBE_STATUS_COLLECTED"]) or "Already collected"
    elseif diffUnknown then
        statusText = (L and L["TRYCOUNTER_PROBE_STATUS_DIFF_UNKNOWN"]) or "Difficulty unknown"
    elseif not diffMatches then
        statusText = (L and L["TRYCOUNTER_PROBE_STATUS_WRONG_DIFF"]) or "Not available on current difficulty"
    else
        statusText = (L and L["TRYCOUNTER_PROBE_STATUS_OBTAINABLE"]) or "Obtainable on current difficulty"
    end
    local mountDisp = tostring(ann.name or "?")
    local lineFmt = (L and L["TRYCOUNTER_PROBE_MOUNT_LINE"])
        or "%s > %s > %s > %s"
    local line = format(lineFmt,
        tostring(encName or "?"),
        mountDisp,
        reqText,
        statusText)
    Fns.TryCounterLootDebug(WN, "flow", "%s", line)
end
