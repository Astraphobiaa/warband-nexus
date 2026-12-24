--[[
    Warband Nexus - PvP readings that are still true at logout.

    The companion compares the time of a reading with the last play, which is the logout. A rating
    read at login would look outdated after every session, so at logout (and /reload) a reading that
    nothing can have changed since gets the logout's time. Everything else keeps its own time.

    A reading is kept here only while it is known to be true:
    - ratings: from the server's reply in this session, in a known season, not during a match;
    - Conquest: read at least a second after the last match end or currency event that could concern it;
    - both: only until the weekly reset (week games, Conquest cap).

    Logout reads no game API (teardown reads are unreliable); it only confirms the saved values.

    Events (Blizzard_APIDocumentationGenerated, live, 2026-12-23): PVP_MATCH_ACTIVE,
    PVP_MATCH_COMPLETE, ARENA_SEASON_WORLD_STATE (no payload: the season state may have changed).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local PvPService = ns.PvPService
local B = assert(PvPService and PvPService._bind, "PvPService_SessionReadings: load PvPService.lua first")

local SafeNum = B.SafeNum
local CanCollect = B.CanCollect
local GetWeekStart = B.GetWeekStart

local WEEK_SECONDS = 7 * 24 * 60 * 60

local SessionEvents = {} -- AceEvent listener object

-- charKey, season, honor = true, conquest = <valid until>, ratings = { [bracketKey] = <valid until> }
local known = { ratings = {} }
local inMatch = false   -- in a PvP instance whose match is not over
local replyDue = false  -- a match ended or was left and the server has not sent ratings since

local function KnownFor(charKey)
    if known.charKey ~= charKey then known = { charKey = charKey, ratings = {} } end
    return known
end

-- nil when the reset is unknown: the reading then cannot be confirmed later.
local function GetWeekEnd()
    local weekStart = GetWeekStart()
    return weekStart and (weekStart + WEEK_SECONDS) or nil
end

function PvPService:ForgetReadings()
    known = { ratings = {} }
end

function PvPService:ForgetConquestReading()
    known.conquest = nil
end

-- RATINGS

---True during a match, whose end can change every rating, and after it until the server's next reply:
---the client may hold the old ratings. Their values may be saved, but not with a new time.
function PvPService:IsRatingUnsettled()
    return inMatch or replyDue
end

---The server replied (PVP_RATED_STATS_UPDATE): only what this reply gives counts from here on.
---@param season number|nil current season, nil when unknown
function PvPService:BeginRatedReply(charKey, season)
    local k = KnownFor(charKey)
    k.ratings = {}
    k.season = season
    if not inMatch then replyDue = false end
end

---A bracket the server's reply gave readable numbers for.
function PvPService:NoteRatingReply(charKey, bracketKey)
    local k = KnownFor(charKey)
    if inMatch or not k.season then return end
    k.ratings[bracketKey] = GetWeekEnd()
end

-- A finished or left match can change every rating; only a newer reply is true again.
-- Its Conquest reward may come later than this, so Conquest is read again as after a currency event.
local function OnMatchOver()
    inMatch = false
    replyDue = true
    known.ratings = {}
    PvPService:OnCurrencyEvent()
end

local function OnMatchEntered()
    inMatch = true
    known.ratings = {}
end

local function OnEnteringWorld()
    local ok, _, instanceType = pcall(IsInInstance)
    if not ok or type(instanceType) ~= "string" or (issecretvalue and issecretvalue(instanceType))
        or instanceType == "pvp" or instanceType == "arena" then
        OnMatchEntered()
    elseif inMatch or replyDue then
        -- Left before PVP_MATCH_COMPLETE, or its reply never came: nothing else asks for the new ratings.
        OnMatchOver()
        PvPService:RequestRatedRefresh()
    end
end

local function OnSeasonState()
    local ok, season = pcall(GetCurrentArenaSeason)
    season = ok and SafeNum(season) or nil
    if not season or season ~= known.season then PvPService:ForgetReadings() end
end

-- HONOR / CONQUEST

---Honor was read (or not). The companion dates honor by the Conquest reading, so Conquest is
---confirmed only together with a true honor level.
function PvPService:NoteHonorRead(charKey, readable)
    KnownFor(charKey).honor = readable and true or nil
end

function PvPService:NoteConquestRead(charKey, readable)
    KnownFor(charKey).conquest = readable and GetWeekEnd() or nil
end

-- EVENTS / LOGOUT

local SESSION_EVENT_HANDLERS = {
    PLAYER_ENTERING_WORLD = OnEnteringWorld,
    PVP_MATCH_ACTIVE = OnMatchEntered,
    PVP_MATCH_COMPLETE = OnMatchOver,
    -- CurrencyCacheService owns the processing, but it drops events in the first seconds after
    -- login. This listener only notes that Conquest may have moved and has it read again.
    CURRENCY_DISPLAY_UPDATE = function(_, currencyID)
        PvPService:OnCurrencyEvent(currencyID)
    end,
}

---Follows PvPService:SetEventsRegistered. With the module off nothing is watched, so nothing stays known.
function PvPService:WatchSessionReadings(on)
    self:ForgetReadings()
    inMatch, replyDue = false, false
    for event, handler in pairs(SESSION_EVENT_HANDLERS) do
        if on then
            WarbandNexus.RegisterEvent(SessionEvents, event, handler)
        else
            WarbandNexus.UnregisterEvent(SessionEvents, event)
        end
    end
    if PvPService.SupportsRatedPvP() then
        if on then
            WarbandNexus.RegisterEvent(SessionEvents, "ARENA_SEASON_WORLD_STATE", OnSeasonState)
        else
            WarbandNexus.UnregisterEvent(SessionEvents, "ARENA_SEASON_WORLD_STATE")
        end
    end
    -- Switched on in the middle of a match: PLAYER_ENTERING_WORLD has already passed.
    if on then OnEnteringWorld() end
end

---Core.lua OnPlayerLogout, before the companion export: give what is still true the logout's time.
function WarbandNexus:FlushPvPOnLogout()
    if not CanCollect() then return end
    local progress = self.db.global.pvpProgress
    local store = known.charKey and progress and progress[known.charKey]
    if not store then return end
    local now = time()
    local confirmed = false
    for bracketKey, validUntil in pairs(known.ratings) do
        local row = store.brackets and store.brackets[bracketKey]
        if row and row.updatedAt and now < validUntil then
            row.updatedAt = now
            confirmed = true
        end
    end
    if store.conquest and known.honor and known.conquest and now < known.conquest then
        store.conquest.at = now
        confirmed = true
    end
    if confirmed then store.lastUpdated = now end
end
