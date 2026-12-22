--[[
    Warband Nexus - Data Service Module
    Character orchestration, cross-character aggregation, and legacy cache wrappers.
    Domain caches: PvECacheService, ItemsCacheService, CurrencyCacheService, ReputationCacheService.
]]

local ADDON_NAME, ns = ...

-- 12.1.5 removed the global item/coin fallbacks; bind the namespaced APIs.
-- Global GetSpecialization/GetSpecializationInfo are deprecated aliases of these (11.2.0).
local GetSpecialization = C_SpecializationInfo and C_SpecializationInfo.GetSpecialization
local GetSpecializationInfo = C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo
local GetDetailedItemLevelInfo = C_Item.GetDetailedItemLevelInfo
local WarbandNexus = ns.WarbandNexus
local Constants = ns.Constants
local E = Constants.EVENTS

-- Midnight 12.0+: currency list link / names may be secret in some contexts.
local issecretvalue = issecretvalue
local Utilities = ns.Utilities
local function CmpCharName(a, b)
    return (Utilities and Utilities.SafeLower and Utilities:SafeLower(a.name) or "") < (Utilities and Utilities.SafeLower and Utilities:SafeLower(b.name) or "")
end

-- Unique AceEvent handler identity for DataService
-- Prevents overwriting other modules' handlers for the same message.
local DataServiceEvents = {}

-- Zone debounce (flushable on PLAYER_LOGOUT). Timer handles come from C_Timer.NewTimer:
-- C_Timer.After returns nothing (warcraft.wiki.gg/wiki/API_C_Timer.After, verified 2026-10-21),
-- so `= C_Timer.After(...)` left these nil and the coalesce / cancel / logout flush never ran.
local zoneUpdateTimer = nil

-- Full character save coalescing (combat defer + debounce)
local characterSaveDebounceTimer = nil
local pendingFullCharacterSave = false
local CHARACTER_SAVE_DEBOUNCE_SEC = 0.75
local STARTUP_QUIET_SEC = 15

local function GetCharacterSaveDebounceSec()
    local quietUntil = ns._wnStartupQuietUntil
    if quietUntil and GetTime() < quietUntil then
        local remain = quietUntil - GetTime()
        if remain > CHARACTER_SAVE_DEBOUNCE_SEC then
            return remain
        end
    end
    return CHARACTER_SAVE_DEBOUNCE_SEC
end

local function IsPlayerInCombat()
    return InCombatLockdown and InCombatLockdown()
end

local function CancelCharacterSaveDebounce()
    if characterSaveDebounceTimer and characterSaveDebounceTimer.Cancel then
        characterSaveDebounceTimer:Cancel()
    end
    characterSaveDebounceTimer = nil
end

-- Roster helpers: DataService_RosterHelpers.lua (ns.DataServiceRoster)
local Roster = ns.DataServiceRoster
local _allCharsRosterCache = Roster and Roster.cache or { sig = nil, list = nil }
local ComputeCharactersRosterSig = Roster and Roster.ComputeCharactersRosterSig
local InvalidateGetAllCharactersCache = Roster and Roster.InvalidateGetAllCharactersCache
local SafeGetMoneyCopperFromEntry = Roster and Roster.SafeGetMoneyCopperFromEntry
local BuildMergedCharacterRosterView = Roster and Roster.BuildMergedCharacterRosterView
local RelocateLegacyCharacterSlot = Roster and Roster.RelocateLegacyCharacterSlot
local tableToItemArrayForStorage = Roster and Roster.tableToItemArrayForStorage

-- Debug print helper
-- Rested XP accumulation constants (Blizzard behavior in resting areas).
-- Pandaren "Inner Peace" racial doubles both the cap and accumulation rate.
local RESTED_XP_GAIN_PER_8H = 0.05
local SECONDS_PER_8H = 8 * 60 * 60
local CollectRestedData
local CollectPlayerStats  -- forward: UpdateCharacterCache("stats") is defined above it

--- Value signature of a stats snapshot (primary / secondary / Forever sheet), for change detection.
local function StatsSignature(st)
    if type(st) ~= "table" then return "" end
    local parts = { tostring(st.mainStatCode) }
    for id = 1, 4 do parts[#parts + 1] = tostring(st.primary and st.primary[id]) end
    for i = 1, #(st.secondary or {}) do
        local s = st.secondary[i]
        parts[#parts + 1] = tostring(s.rating) .. "/" .. string.format("%.2f", tonumber(s.pct) or 0)
    end
    for i = 1, #(st.extended or {}) do
        local e = st.extended[i]
        parts[#parts + 1] = tostring(e.key) .. "=" .. string.format("%.2f", tonumber(e.value) or 0)
    end
    return table.concat(parts, ";")
end

local function GetRestedCapMultiplier(raceFile)
    return (raceFile == "Pandaren") and 3.0 or 1.5
end

local function GetRestedAccumulationMultiplier(raceFile)
    return (raceFile == "Pandaren") and 2 or 1
end

-- PLAYED TIME TRACKING
--[[
    Track cumulative /played time per character using RequestTimePlayed() API.
    TIME_PLAYED_MSG fires asynchronously with (totalTimePlayed, timePlayedThisLevel).
    Chat lines: ChatFrameUtil.DisplayTimePlayed wrap (Mainline), legacy globals,
    CHAT_MSG_SYSTEM backup, and Chattynator.API.FilterTimePlayed when Chattynator
    is loaded (its Messages frame has its own TIME_PLAYED_MSG listener).
    See notifications.hidePlayedTimeInChat (default: hide).
]]

--- Request played time from server (for internal DB; chat lines controlled by profile filter).
function WarbandNexus:RequestPlayedTime()
    RequestTimePlayed()
end

--- Handle TIME_PLAYED_MSG event.
function WarbandNexus:OnTimePlayedReceived(event, totalTimePlayed, timePlayedThisLevel)
    if issecretvalue and issecretvalue(totalTimePlayed) then return end
    if totalTimePlayed == nil then return end
    local played = tonumber(totalTimePlayed)
    if not played or played <= 0 then return end
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then return end
    if not self.db or not self.db.global or not self.db.global.characters then return end

    local tableKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if not tableKey and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        tableKey = ns.Utilities:GetCharacterStorageKey(self)
    end
    if not tableKey then return end

    local charData = self.db.global.characters[tableKey]
    if not charData then return end

    charData.timePlayed = played

    local msgKey = tableKey
    if ns.Utilities and ns.Utilities.GetCanonicalCharacterKey then
        msgKey = ns.Utilities:GetCanonicalCharacterKey(tableKey) or tableKey
    end
    -- Fire event so UI refreshes
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
        charKey = msgKey,
    })
end

-- PVE LOADING STATE MANAGEMENT
--[[
    PvE Loading State System
    Tracks data collection progress and provides visual feedback
    
    Purpose:
    - Track loading progress (0-100%)
    - Prevent multiple simultaneous collections
    - Provide cancellation mechanism
    - Update UI automatically during collection
]]

-- Global loading state (accessible from UI modules)
ns.PvELoadingState = {
    isLoading = false,           -- Currently collecting data
    loadingProgress = 0,         -- 0-100 progress percentage
    lastAttempt = 0,            -- Timestamp of last collection attempt
    attempts = 0,               -- Current retry attempt (1-3)
    error = nil,                -- Error message if failed
    currentStage = nil,         -- Current stage name (e.g., "Great Vault")
    cancelled = false,          -- User cancelled collection
}



-- CHARACTER DATA CACHE (Session-based, Event-driven)
--[[
    Character Data Cache System
    
    Purpose:
    - Cache frequently accessed character data (gold, level, class, etc.)
    - Event-driven updates (PLAYER_MONEY, PLAYER_LEVEL_UP, etc.)
    - Reduce redundant API calls
    - Provide fast O(1) lookups for UI modules
    
    Cached Data:
    - Gold (copper)
    - Level, MaxLevel
    - Class (localized + English)
    - Race (localized + English)
    - Faction (Horde/Alliance)
    - Gender (localized)
    - Specialization (name + icon)
    - Item Level (average)
    - Resting XP state
    - Zone location
]]

--- Invalidate cached roster array from GetAllCharacters (character DB changed).
function WarbandNexus:InvalidateGetAllCharactersCache()
    InvalidateGetAllCharactersCache()
end

--- Stamp a roster row's lastSeen with the current time (View delegate: Characters tab open / reorder used
--- to write it inline, 2026-10-22). No message: the roster signature reads lastSeen on the next GetAllCharacters.
---@param tableKey string db.global.characters key
---@return boolean true when the row exists and was stamped
function WarbandNexus:TouchCharacterLastSeen(tableKey)
    local chars = tableKey and self.db and self.db.global and self.db.global.characters
    local row = chars and chars[tableKey]
    if type(row) ~= "table" then return false end
    row.lastSeen = time()
    return true
end

-- specID -> { name, icon, role }: static game data, the same for every character on that spec.
local specDisplayCache = {}

--- Spec name, icon and role ("TANK" / "HEALER" / "DAMAGER") for a roster row, offline included.
--- The role is not persisted: it follows from the stored specID, so rows saved before it existed
--- answer too. nil when the row has no spec yet (never logged in since, or below spec level).
---@param char table db.global.characters row
---@return string|nil name, number|string|nil icon, string|nil role
function WarbandNexus:GetCharacterSpecDisplay(char)
    if type(char) ~= "table" then return nil end
    local specID = tonumber(char.specID)
    -- Legacy rows stored the spec index (1-4); no spec ID is that small, so it resolves nothing.
    if not specID or specID <= 4 then return nil end
    local info = specDisplayCache[specID]
    if info == nil then
        info = false
        if GetSpecializationInfoByID then
            local ok, id, name, _, icon, role = pcall(GetSpecializationInfoByID, specID)
            if ok and id and not (issecretvalue and (issecretvalue(name) or issecretvalue(role))) then
                info = { name = name, icon = icon, role = role }
            end
        end
        specDisplayCache[specID] = info
    end
    if not info then
        return char.specName, char.specIcon, nil
    end
    return char.specName or info.name, char.specIcon or info.icon, info.role
end

--- Trustworthy age since last roster row update; nil when lastSeen is missing or invalid (never treat as infinitely stale).
function WarbandNexus:GetCharacterLastSeenAge(char, currentTime)
    if type(char) ~= "table" then return nil end
    local lastSeen = char.lastSeen
    if type(lastSeen) ~= "number" or lastSeen <= 0 then
        return nil
    end
    local age = (currentTime or time()) - lastSeen
    if age < 0 then return nil end
    return age
end

--- Auto-prune only explicit untracked roster rows (`isTracked == false`) with valid lastSeen past threshold.
--- Tracked rows (`isTracked` nil/true) and unknown-age rows are never removed here.
function WarbandNexus:IsCharacterEligibleForStaleRemoval(char, thresholdSeconds, currentTime)
    if type(char) ~= "table" then return false end
    if not thresholdSeconds or thresholdSeconds <= 0 then return false end
    if char.isTracked ~= false then return false end
    local age = self:GetCharacterLastSeenAge(char, currentTime)
    if not age then return false end
    return age > thresholdSeconds
end

--- Repair missing name/realm/class display fields from legacy Name-Realm storage keys.
function WarbandNexus:RepairCharacterRowFromKey(charKey, charData)
    if type(charData) ~= "table" then return false end
    local repaired = false
    local U = ns.Utilities
    if U and U.SplitCharacterKey and charKey and type(charKey) == "string" then
        if not (issecretvalue and issecretvalue(charKey)) then
            if (not charData.name or charData.name == "") or (not charData.realm or charData.realm == "") then
                local n, r = U:SplitCharacterKey(charKey)
                if n and n ~= "" and (not charData.name or charData.name == "") then
                    charData.name = n
                    repaired = true
                end
                if r and r ~= "" and (not charData.realm or charData.realm == "") then
                    charData.realm = r
                    repaired = true
                end
            end
        end
    end
    if (not charData.class or charData.class == "") and not (issecretvalue and issecretvalue(charData.classFile))
        and charData.classFile and charData.classFile ~= "" then
        charData.class = charData.classFile
        repaired = true
    end
    return repaired
end

--- Row lacks minimum identity for roster display after optional repair.
function WarbandNexus:IsCharacterRowStructurallyInvalid(charKey, charData)
    if type(charData) ~= "table" then return true end
    self:RepairCharacterRowFromKey(charKey, charData)
    local name, realm = charData.name, charData.realm
    if issecretvalue then
        if name and issecretvalue(name) then name = nil end
        if realm and issecretvalue(realm) then realm = nil end
    end
    local hasNameRealm = name and name ~= "" and realm and realm ~= ""
    local g = charData.guid
    local hasGuid = type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= ""
    if not hasNameRealm and not hasGuid then return true end
    local cls, clsFile = charData.class, charData.classFile
    if issecretvalue then
        if cls and issecretvalue(cls) then cls = nil end
        if clsFile and issecretvalue(clsFile) then clsFile = nil end
    end
    if (not cls or cls == "") and (not clsFile or clsFile == "") then
        return not hasGuid
    end
    return false
end

---Get comprehensive character data from DB
---DIRECT DB READ - No sessionCache (API > DB > UI pattern)
---@param forceRefresh boolean|nil Deprecated (kept for compatibility)
---@return table Character data from db.global.characters
function WarbandNexus:GetCharacterData(forceRefresh)
    local tableKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if not tableKey and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        tableKey = ns.Utilities:GetCharacterStorageKey(self)
    end
    if not tableKey or not self.db.global.characters or not self.db.global.characters[tableKey] then
        return {}
    end
    return self.db.global.characters[tableKey]
end

local function CollectPlayerLocation()
    if not C_Map or not C_Map.GetBestMapForUnit then return nil end
    local okMap, uiMapID = pcall(C_Map.GetBestMapForUnit, "player")
    if not okMap or not uiMapID or (issecretvalue and issecretvalue(uiMapID)) then return nil end
    local mapInfo = C_Map.GetMapInfo and C_Map.GetMapInfo(uiMapID)
    local mapX, mapY = nil, nil
    if C_Map.GetPlayerMapPosition then
        local okPos, pos = pcall(C_Map.GetPlayerMapPosition, uiMapID, "player")
        if okPos and pos and pos.GetXY then
            local x, y = pos:GetXY()
            if not (issecretvalue and (issecretvalue(x) or issecretvalue(y))) and x and y then
                mapX = math.floor(x * 10000) / 10000
                mapY = math.floor(y * 10000) / 10000
            end
        end
    end
    local zoneName = (mapInfo and mapInfo.name) or (GetZoneText and GetZoneText()) or nil
    -- nil (not "") when unknown, so callers keep the stored zone instead of writing an empty name.
    if issecretvalue and issecretvalue(zoneName) then zoneName = nil end
    if zoneName == "" then zoneName = nil end
    local isResting = (IsResting and IsResting()) and true or false
    return {
        uiMapID = uiMapID,
        zoneName = zoneName,
        mapX = mapX,
        mapY = mapY,
        isResting = isResting,
        savedAt = time(),
    }
end

-- Fields of a CollectRestedData() snapshot that the UI actually reads (updatedAt excluded).
-- currentXP is not displayed: comparing it sent CHARACTER_UPDATED{rested} on every kill / quest
-- XP tick while leveling (2026-10-22). It is still stored, silently, in the unchanged path.
local RESTED_COMPARE_FIELDS = {
    "exhaustionID", "restStateName", "restStateFactor", "isRestingArea",
    "currentRestedXP", "maxXP", "restedCapXP",
}

---True when the new rested snapshot differs from the stored one (secret values count as changed).
---PLAYER_XP_UPDATE / UPDATE_EXHAUSTION / PLAYER_UPDATE_RESTING fire far more often than the values move.
local function RestedSnapshotChanged(oldRested, newRested)
    if type(oldRested) ~= "table" or type(newRested) ~= "table" then
        return oldRested ~= newRested
    end
    for i = 1, #RESTED_COMPARE_FIELDS do
        local field = RESTED_COMPARE_FIELDS[i]
        local a, b = oldRested[field], newRested[field]
        if issecretvalue and (issecretvalue(a) or issecretvalue(b)) then
            return true
        end
        if a ~= b then
            return true
        end
    end
    return false
end

---Update character data in DB (called by event handlers)
---DIRECT DB WRITE - No sessionCache (API > DB > UI pattern)
---@param dataType string Specific data type to update ("gold", "level", "spec", "itemLevel", etc.)
---@param value any|nil Optional event payload for dataType (e.g. new level from PLAYER_LEVEL_UP)
function WarbandNexus:UpdateCharacterCache(dataType, value)

    local tableKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if not tableKey and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        tableKey = ns.Utilities:GetCharacterStorageKey(self)
    end
    if not tableKey or not self.db.global.characters or not self.db.global.characters[tableKey] then
        return
    end
    -- GUARD: Only tracked characters get full updates (gold, level, spec, etc.)
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return
    end
    local charData = self.db.global.characters[tableKey]
    
    -- Update specific data type in DB
    if dataType == "gold" then
        local totalCopper = SafeGetMoneyCopperFromEntry(charData)
        local gold = math.floor(totalCopper / 10000)
        local silver = math.floor((totalCopper % 10000) / 100)
        local copper = math.floor(totalCopper % 100)
        
        charData.gold = gold
        charData.silver = silver
        charData.copper = copper
        
    elseif dataType == "level" then
        -- Prefer the event payload: while PLAYER_LEVEL_UP is in flight UnitLevel("player")
        -- can still report the previous level (stale ding — e.g. 90 shown as 89).
        local lv = value
        if issecretvalue and issecretvalue(lv) then lv = nil end
        lv = tonumber(lv)
        if not lv or lv <= 0 then
            local unitLv = UnitLevel("player")
            if issecretvalue and issecretvalue(unitLv) then return end
            lv = tonumber(unitLv)
            if not lv or lv <= 0 then return end
        end
        charData.level = lv
        
    elseif dataType == "spec" then
        local specIndex = GetSpecialization and GetSpecialization()
        if specIndex and GetSpecializationInfo then
            local specID, specName, _, specIcon = GetSpecializationInfo(specIndex)
            charData.specID = specID
            charData.specName = specName
            charData.specIcon = specIcon
        end
        
    elseif dataType == "itemLevel" then
        -- Utilities answers from GetAverageItemLevel where that describes the gear, and averages
        -- the equipped pieces itself where it does not (WoW Forever reports a constant 1.75).
        local avgItemLevelEquipped = ns.Utilities:GetEquippedItemLevel()
        if issecretvalue and issecretvalue(avgItemLevelEquipped) then return end
        -- Raw fractional value (same convention as SaveCurrentCharacterData / OnItemLevelChanged);
        -- integer displays floor at render time.
        local newItemLevel = tonumber(avgItemLevelEquipped)
        -- 0/nil = gear not streamed in yet; keep the stored value (same rule as the save path).
        if newItemLevel and newItemLevel > 0 then
            charData.itemLevel = newItemLevel
        end
        
    elseif dataType == "guild" then
        local newGn, ambiguous = nil, false
        if self.GetSafePlayerGuildName then
            newGn, ambiguous = self:GetSafePlayerGuildName()
        elseif IsInGuild() then
            local gn = GetGuildInfo("player")
            if not (issecretvalue and issecretvalue(gn)) and gn then
                newGn = gn
            else
                ambiguous = true
            end
        end
        if not ambiguous then
            charData.guildName = newGn
        end

    elseif dataType == "zone" then
        local newZone = GetZoneText()
        local newSubZone = GetSubZoneText()
        if issecretvalue and issecretvalue(newZone) then newZone = nil end
        if issecretvalue and issecretvalue(newSubZone) then newSubZone = nil end
        -- An empty / unread zone text keeps the stored zone (2026-10-22).
        if newZone and newZone ~= "" then
            charData.zoneName = newZone
            charData.subZoneName = newSubZone
        end

        local loc = CollectPlayerLocation()
        if loc then
            charData.uiMapID = loc.uiMapID
            charData.mapX = loc.mapX
            charData.mapY = loc.mapY
            charData.isResting = loc.isResting
            charData.locationSavedAt = loc.savedAt
        end
    elseif dataType == "stats" then
        -- Character sheet (Gear tab stats card, offline included). Buff ticks fire the stat events
        -- far more often than the sheet moves, so an unchanged sheet writes nothing and sends nothing.
        local newStats = CollectPlayerStats()
        if not newStats then return end
        if StatsSignature(newStats) == StatsSignature(charData.stats) then return end
        charData.stats = newStats
    elseif dataType == "rested" then

        local newRested = CollectRestedData()
        local existingRested = charData.rested
        -- Preserve maxXP when API returned nil so we don't overwrite good DB value
        if newRested and (newRested.maxXP == nil or newRested.maxXP == 0) and type(existingRested) == "table" and type(existingRested.maxXP) == "number" and existingRested.maxXP > 0 then
            newRested.maxXP = existingRested.maxXP
            local capMul = GetRestedCapMultiplier(charData.raceFile)
            newRested.restedCapXP = math.floor(existingRested.maxXP * capMul)
        end
        -- Unchanged snapshot: refresh timestamps in place, skip the WN_CHARACTER_UPDATED
        -- emit (it drives a full Characters-tab PopulateContent on every XP tick).
        if not RestedSnapshotChanged(existingRested, newRested) then
            if type(existingRested) == "table" and newRested then
                existingRested.updatedAt = newRested.updatedAt
                existingRested.currentXP = newRested.currentXP
            end
            charData.lastSeen = time()
            return
        end
        charData.rested = newRested
    end
    
    -- Update lastSeen timestamp
    charData.lastSeen = time()
    
    local msgKey = (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self)) or tableKey
    if ns.Utilities and ns.Utilities.GetCanonicalCharacterKey then
        msgKey = ns.Utilities:GetCanonicalCharacterKey(msgKey) or msgKey
    end
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
        charKey = msgKey,
        dataType = dataType
    })
end

---Register character data cache events
function WarbandNexus:RegisterCharacterCacheEvents()
    -- EventManager is self (WarbandNexus) with AceEvent mixed in
    if not self.RegisterEvent then
        return
    end
    
    -- PLAYER_MONEY: owned by Core.lua → EventManager (OnMoneyChanged), which calls UpdateCharacterGold
    -- (writes gold + CHARACTER_UPDATED{gold}) before WN_MONEY_UPDATED. The old MONEY_UPDATED ->
    -- UpdateCharacterCache("gold") listener rewrote the same values and sent CHARACTER_UPDATED a
    -- second time on every money change (2026-10-22).

    -- Level changes. PLAYER_LEVEL_UP payload arg1 is the new level (wiki-verified);
    -- UnitLevel("player") may still return the old level inside this handler, so the
    -- payload is threaded through to UpdateCharacterCache.
    self:RegisterEvent("PLAYER_LEVEL_UP", function(event, newLevel)
        self:UpdateCharacterCache("level", newLevel)
        self:UpdateCharacterCache("rested")
    end)

    -- PLAYER_LEVEL_CHANGED: oldLevel, newLevel, real (wiki-verified). Fires after the unit
    -- level is committed and covers level changes PLAYER_LEVEL_UP misses. Only persist real
    -- level changes — never timerunning/party-sync scaling (real == false).
    self:RegisterEvent("PLAYER_LEVEL_CHANGED", function(event, oldLevel, newLevel, real)
        if issecretvalue and (issecretvalue(real) or issecretvalue(newLevel)) then return end
        if real ~= true then return end
        self:UpdateCharacterCache("level", newLevel)
    end)
    
    --[[
        Character sheet -> db (Gear tab stats, offline characters included). Gear, buffs, level and
        talents move the sheet; these events coalesce into one write a second after the last one.
        UNIT_STATS / UNIT_RESISTANCES carry the unit (player only); COMBAT_RATING_UPDATE and
        MASTERY_UPDATE carry nothing (warcraft.wiki.gg). Registered on this frame, not WarbandNexus,
        so AceEvent handlers owned by other modules for these events stay untouched.
    ]]
    if not self._statsEventFrame then
        local statsPending = false
        local function queueStats()
            if statsPending then return end
            statsPending = true
            C_Timer.After(1.0, function()
                statsPending = false
                if InCombatLockdown and InCombatLockdown() then
                    -- Combat buffs: sheet settles after combat; PLAYER_REGEN_ENABLED re-queues.
                    return
                end
                self:UpdateCharacterCache("stats")
            end)
        end
        -- Intentionally raw: event host only, no visuals.
        local fr = CreateFrame("Frame")
        self._statsEventFrame = fr
        pcall(fr.RegisterUnitEvent, fr, "UNIT_STATS", "player")
        pcall(fr.RegisterUnitEvent, fr, "UNIT_RESISTANCES", "player")
        pcall(fr.RegisterEvent, fr, "COMBAT_RATING_UPDATE")
        pcall(fr.RegisterEvent, fr, "MASTERY_UPDATE")
        pcall(fr.RegisterEvent, fr, "PLAYER_EQUIPMENT_CHANGED")
        pcall(fr.RegisterEvent, fr, "PLAYER_REGEN_ENABLED")
        pcall(fr.RegisterEvent, fr, "PLAYER_ENTERING_WORLD")
        fr:SetScript("OnEvent", queueStats)
    end

    -- Specialization changes
    self:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED", function(event)
        self:UpdateCharacterCache("spec")
    end)
    
    -- PLAYER_EQUIPMENT_CHANGED: owned by EventManager (OnItemLevelChanged, throttled)
    -- NOTE: WN_CHARACTER_UPDATED empty handler REMOVED — it was a no-op that overwrote
    -- real handlers in other modules (AceEvent allows only one handler per event per self).
    
    -- NOTE: PLAYER_ENTERING_WORLD is NOT registered here.
    -- It fires at T+0s but RegisterCharacterCacheEvents runs at T+2s (too late).
    -- Also, AceEvent allows only one handler per event per self — registering here
    -- would overwrite Core.lua's OnPlayerEnteringWorld handler.
    -- Character save on login is handled by Core.lua raw frame handler (SaveCharacter)
    -- and Core.lua OnEnable (SaveMinimalCharacterData for untracked characters).

    -- Guild membership/name changed (join/leave/switch) — PLAYER_GUILD_UPDATE: unitTarget (wiki)
    self:RegisterEvent("PLAYER_GUILD_UPDATE", function(event, unit)
        if unit and unit ~= "player" then return end
        if WarbandNexus.SyncPlayerGuildMembership then
            WarbandNexus:SyncPlayerGuildMembership()
        else
            self:UpdateCharacterCache("guild")
        end
    end)
    
    -- Zone changes (debounced 2s — ZONE_CHANGED fires frequently during flight paths)
    local function DebouncedZoneUpdate()
        if zoneUpdateTimer then return end
        zoneUpdateTimer = C_Timer.NewTimer(2, function()
            zoneUpdateTimer = nil
            self:UpdateCharacterCache("zone")
        end)
    end
    
    self:RegisterEvent("ZONE_CHANGED", function(event)
        DebouncedZoneUpdate()
    end)
    
    self:RegisterEvent("ZONE_CHANGED_NEW_AREA", function(event)
        DebouncedZoneUpdate()
    end)

    -- Rested state updates are event-driven from game APIs.
    self:RegisterEvent("PLAYER_UPDATE_RESTING", function(event)
        self:UpdateCharacterCache("rested")
    end)
    self:RegisterEvent("UPDATE_EXHAUSTION", function(event)
        self:UpdateCharacterCache("rested")
    end)
    self:RegisterEvent("PLAYER_XP_UPDATE", function(event, unit)
        if unit and unit ~= "player" then return end
        self:UpdateCharacterCache("rested")
    end)
    
    -- SKILL_LINES_CHANGED: owned by EventManager (OnSkillLinesChanged, throttled)

    -- Item summary invalidation: owned by ItemsCacheService (SaveItemsCompressed sets
    -- itemSummaryIndex.pending). WN_ITEMS_UPDATED / WN_BAGS_UPDATED listeners here were
    -- redundant double-invalidates on every bag write.

    -- Field-only payloads cannot add, drop, re-key or rename a roster row; the cached roster holds the live
    -- rows and its signature already covers lastSeen / level. They kept dropping the roster and the
    -- Utilities key index on every gold / zone / XP tick (2026-10-22). Anything else (no dataType, isNew,
    -- isDeleted, isTracked, rosterPrune, professions, unknown) still invalidates.
    local ROSTER_NEUTRAL_UPDATES = {
        gold = true, zone = true, rested = true, level = true, itemLevel = true, spec = true,
        mail = true, guild = true, favorite = true, customSection = true, customSections = true,
        vaultClaim = true, mythicKey = true, bagLayout = true,
    }
    WarbandNexus.RegisterMessage(DataServiceEvents, E.CHARACTER_UPDATED, function(_, payload)
        if type(payload) == "table" and payload.dataType and ROSTER_NEUTRAL_UPDATES[payload.dataType]
            and payload.isNew == nil and payload.isDeleted == nil and payload.isTracked == nil then
            return
        end
        InvalidateGetAllCharactersCache()
    end)
    WarbandNexus.RegisterMessage(DataServiceEvents, E.CHARACTER_TRACKING_CHANGED, function()
        InvalidateGetAllCharactersCache()
    end)
    
    -- Character cache event handlers registered (verbose logging removed)
end


-- Collection compression helpers: DataService_Compression.lua


-- CHARACTER DATA COLLECTION

-- Vanilla secondary skill lines, used to classify GetProfessions returns on WoW Forever where
-- their order is not stable. Verified against /wn charprobe: First Aid 129, Cooking 185 (Mining
-- came back as 186, a primary). Fishing 356 is the vanilla id and is still unconfirmed in game.
local SECONDARY_SKILL_LINES = {
    [129] = "firstAid",
    [185] = "cooking",
    [356] = "fishing",
}

--- Collect basic profession data.
function WarbandNexus:CollectProfessionData()
    -- GUARD: Only collect if character is tracked
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return nil
    end
    
    local success, result = pcall(function()
        local professions = {}
        
        -- GetProfessions returns tab indices, and on WoW Forever its RETURN POSITIONS move: one
        -- /wn charprobe read First Aid back in the third slot, while the character row saved
        -- minutes later had it in prof2. So on Forever the returns are classified by the skill
        -- line each one reports (First Aid 129, Cooking 185, Fishing 356 -- the vanilla ids)
        -- instead of by where they landed. Retail keeps the documented positional read, because
        -- there the third return is Archaeology and nothing else collides.
        local r1, r2, r3, r4, r5 = GetProfessions()
        
        local function getProfData(index)
            if not index then return nil end
            -- name, icon, rank, maxRank, numSpells, spellOffset, skillLine, rankModifier, specializationIndex, specializationOffset
            local name, icon, rank, maxRank, _, _, skillLine = GetProfessionInfo(index)
            
            if not name then return nil end
            
            return {
                name = name,
                icon = icon,
                rank = rank,
                maxRank = maxRank,
                skill = rank,
                maxSkill = maxRank,
                skillLine = skillLine,
                index = index
            }
        end

        if self.SupportsFeature and self:SupportsFeature("firstAidProfession") then
            -- Forever: sort by skill line, not by slot. Anything that is not one of the three
            -- vanilla secondaries is a primary and fills slot 1 then slot 2.
            -- Walked by index, NOT with ipairs: GetProfessions leaves holes (prof2 is nil with
            -- one primary learned) and ipairs stops at the first one -- which is how First Aid in
            -- slot three went missing while Mining in slot one came through.
            local nextPrimary = 1
            local returns = { r1, r2, r3, r4, r5 }
            for i = 1, 5 do
                local data = getProfData(returns[i])
                if data then
                    local secondaryKey = SECONDARY_SKILL_LINES[data.skillLine]
                    if secondaryKey then
                        professions[secondaryKey] = data
                    elseif nextPrimary <= 2 then
                        professions[nextPrimary] = data
                        nextPrimary = nextPrimary + 1
                    end
                end
            end
        else
            -- Retail: documented order (prof1, prof2, archaeology, fishing, cooking).
            -- Archaeology is deprecated since Dragonflight and deliberately dropped.
            if r1 then professions[1] = getProfData(r1) end
            if r2 then professions[2] = getProfData(r2) end
            if r5 then professions.cooking = getProfData(r5) end
            if r4 then professions.fishing = getProfData(r4) end
        end
        
        if not next(professions) then
            return nil
        end
        return professions
    end)
    
    if not success or not result or not next(result) then
        return nil
    end
    
    return result
end

--- Collect current player stats for persistence (Gear tab offline display).
CollectPlayerStats = function()
    local function safeFloor(val)
        if issecretvalue and issecretvalue(val) then return nil end
        if val == nil then return nil end
        if type(val) ~= "number" then return nil end
        return math.floor(val)
    end
    local primary = {}
    for id = 1, 4 do
        local ok, _, total = pcall(UnitStat, "player", id)
        local floored = ok and safeFloor(total) or nil
        if floored then primary[id] = floored end
    end
    if not next(primary) then primary = nil end
    -- Snapshot main stat code for Gear tab offline — matches live panel (hero specs / Midnight IDs).
    local mainStatCode = nil
    if WarbandNexus and WarbandNexus.GetCurrentCharacterMainStat then
        mainStatCode = WarbandNexus:GetCurrentCharacterMainStat()
    end
    local L = ns.L
    local secondary = {}
    local secondFns = {
        { label = (L and L["STAT_CRITICAL_STRIKE"]) or "Critical Strike", rating = 9,  pctFn = function() return GetCritChance and GetCritChance() or 0 end },
        { label = (L and L["STAT_HASTE"]) or "Haste",                     rating = 18, pctFn = function() return GetHaste and GetHaste() or 0 end },
        { label = (L and L["STAT_MASTERY"]) or "Mastery",                 rating = 26, pctFn = function() return GetMasteryEffect and select(1, GetMasteryEffect()) or 0 end },
        { label = (L and L["STAT_VERSATILITY"]) or "Versatility",         rating = 29, pctFn = function() return GetCombatRatingBonus and GetCombatRatingBonus(29) or 0 end },
    }
    for i = 1, #secondFns do
        local s = secondFns[i]
        local okR, rating = pcall(GetCombatRating, s.rating)
        local okP, pct = pcall(s.pctFn)
        local rVal = (okR and safeFloor(rating)) or 0
        local pVal = (okP and pct and type(pct) == "number" and not (issecretvalue and issecretvalue(pct))) and pct or 0
        secondary[#secondary + 1] = {
            label = s.label,
            rating = rVal,
            pct = pVal,
        }
    end
    -- primary is already nil when no stat was readable (set above); never next(nil).
    -- Inside M+ / restricted content UnitStat and the ratings come back as secret values, so primary is nil
    -- and every secondary falls to 0. A live character always has primary stats, so nil means "sheet
    -- unreadable right now": keep the stored snapshot instead of overwriting it with zeros (2026-11-20).
    if not primary then return nil end
    -- WoW Forever's sheet carries resistances / defense / melee / spell stats; persisted for offline view.
    local extended = WarbandNexus and WarbandNexus.CollectForeverExtendedStats
        and WarbandNexus:CollectForeverExtendedStats() or nil
    return { primary = primary, secondary = secondary, mainStatCode = mainStatCode, extended = extended }
end

--[[
    WoW Forever paperdoll stats (classic-style sheet). Numbers only; labels resolve at render.
    Signatures from warcraft.wiki.gg (each page lists the forever game type):
      UnitArmor(unit) -> base, effectiveArmor, ...      UnitResistance(unit, i) -> base, total, ...
      UnitAttackPower / UnitRangedAttackPower -> base, posBuff, negBuff
      GetSpellBonusDamage(school 2..7) / GetSpellCritChance(school 2..7); resistance index 1..6 = Holy..Arcane
      GetManaRegen() -> base, casting (per second; x5 = the sheet's per-5)
    UnitDefense is not listed for Forever, so defense skill is not read.
    @return table|nil ordered { { key, value, kind = "int"|"pct" } }
]]
function WarbandNexus:CollectForeverExtendedStats()
    local caps = ns.Capabilities
    if not (caps and caps.IsForeverClient and caps.IsForeverClient()) then return nil end
    local function num(ok, v)
        if not ok then return nil end
        if (issecretvalue and issecretvalue(v)) then return nil end
        if v == nil then return 0 end
        if type(v) ~= "number" then return nil end
        return v
    end
    local out = {}
    local function add(key, v, kind)
        if v then out[#out + 1] = { key = key, value = v, kind = kind } end
    end
    local function bestOverSchools(fn)
        local best
        for school = 2, 7 do
            local ok, v = pcall(fn, school)
            v = num(ok, v)
            if v and (not best or v > best) then best = v end
        end
        return best
    end
    local function attackPower(fn)
        local ok, base, pos, neg = pcall(fn, "player")
        base = num(ok, base)
        if not base then return nil end
        return base + (num(true, pos) or 0) + (num(true, neg) or 0)
    end

    local ok, _, effArmor = pcall(UnitArmor, "player")
    add("ARMOR", num(ok, effArmor), "int")
    -- Bar share for armor: physical damage reduction vs. an equal-level attacker. FrameXML global
    -- PaperDollFrame_GetArmorReduction(armor, attackerLevel) -> percent (present in /wn api on Forever).
    local armorRow = out[#out]
    if armorRow and armorRow.key == "ARMOR" and armorRow.value > 0 and PaperDollFrame_GetArmorReduction then
        local okRed, red = pcall(PaperDollFrame_GetArmorReduction, armorRow.value, UnitLevel("player"))
        red = num(okRed, red)
        if red and red > 0 then armorRow.frac = math.min(1, red / 100) end
    end
    local okV, v = pcall(GetDodgeChance); add("DODGE", num(okV, v), "pct")
    okV, v = pcall(GetParryChance); add("PARRY", num(okV, v), "pct")
    okV, v = pcall(GetBlockChance); add("BLOCK", num(okV, v), "pct")
    add("ATTACK_POWER", attackPower(UnitAttackPower), "int")
    add("RANGED_ATTACK_POWER", attackPower(UnitRangedAttackPower), "int")
    okV, v = pcall(GetHitModifier); add("MELEE_HIT", num(okV, v), "pct")
    okV, v = pcall(GetRangedCritChance); add("RANGED_CRIT", num(okV, v), "pct")
    okV, v = pcall(GetExpertise); add("EXPERTISE", num(okV, v), "pct")
    add("SPELL_POWER", bestOverSchools(GetSpellBonusDamage), "int")
    okV, v = pcall(GetSpellBonusHealing); add("HEALING", num(okV, v), "int")
    okV, v = pcall(GetSpellHitModifier); add("SPELL_HIT", num(okV, v), "pct")
    add("SPELL_CRIT", bestOverSchools(GetSpellCritChance), "pct")
    okV, v = pcall(GetSpellPenetration); add("SPELL_PENETRATION", num(okV, v), "int")
    okV, v = pcall(GetManaRegen); v = num(okV, v)
    add("MANA_REGEN", v and v * 5 or nil, "int")
    local RESIST_KEYS = { "RESIST_HOLY", "RESIST_FIRE", "RESIST_NATURE", "RESIST_FROST", "RESIST_SHADOW", "RESIST_ARCANE" }
    for i = 1, #RESIST_KEYS do
        local okR, _, total = pcall(UnitResistance, "player", i)
        add(RESIST_KEYS[i], num(okR, total), "int")
    end
    return (#out > 0) and out or nil
end

--- Collect rested XP snapshot from API for DB persistence (API > DB > UI).
CollectRestedData = function()
    local exhaustionID, restStateName, restStateFactor = nil, nil, nil
    if GetRestState then
        exhaustionID, restStateName, restStateFactor = GetRestState()
        if issecretvalue and issecretvalue(exhaustionID) then exhaustionID = nil end
        if issecretvalue and issecretvalue(restStateFactor) then restStateFactor = nil end
    end

    local rawRestedXP = (GetXPExhaustion and GetXPExhaustion()) or 0
    if issecretvalue and issecretvalue(rawRestedXP) then rawRestedXP = 0 end
    local currentRestedXP = rawRestedXP
    local currentXP = UnitXP("player") or 0
    if issecretvalue and issecretvalue(currentXP) then currentXP = 0 end
    if type(currentXP) ~= "number" then currentXP = 0 end
    local maxXPApi = UnitXPMax("player")
    if issecretvalue and issecretvalue(maxXPApi) then maxXPApi = nil end
    local maxXP = (type(maxXPApi) == "number") and maxXPApi or nil
    local _, playerRaceFile = UnitRace("player")
    local capMultiplier = GetRestedCapMultiplier(playerRaceFile)
    local restedCapXP = (maxXP and maxXP > 0) and math.floor(maxXP * capMultiplier) or 0

    return {
        exhaustionID = exhaustionID,
        restStateName = restStateName,
        restStateFactor = restStateFactor,
        isRestingArea = IsResting() and true or false,
        currentRestedXP = math.floor(currentRestedXP),
        currentXP = math.floor(currentXP),
        maxXP = maxXP,
        restedCapXP = restedCapXP,
        updatedAt = time(),
    }
end

--- Save minimal character data for untracked characters (identity + gold/level only).
function WarbandNexus:SaveMinimalCharacterData()
    local name = UnitName("player")
    local realm = GetNormalizedRealmName()
    -- WoW Forever: nameless realms answer "" (true value, kept); see Utilities:GetLiveRealmName.
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD and ns.Utilities and ns.Utilities.GetLiveRealmName then
        realm = ns.Utilities:GetLiveRealmName()
    end
    if issecretvalue and issecretvalue(name) then return false end
    if issecretvalue and issecretvalue(realm) then return false end
    
    if not name or name == "" or not realm or (realm == "" and not (ns.Constants and ns.Constants.IS_FOREVER_BUILD)) then
        return false
    end
    
    local legacyKey = ns.Utilities and ns.Utilities.GetCharacterKey and ns.Utilities:GetCharacterKey(nil, realm)
    local key = ns.Utilities and ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self)
        or legacyKey
    if not key then return false end
    local Constants = ns.Constants

    -- Initialize characters table (needed for SafeGetMoneyCopperFromEntry fallback)
    if not self.db.global.characters then
        self.db.global.characters = {}
    end
    local chars = self.db.global.characters
    -- Reuse the row this player already owns (guid scan included). Without this a login
    -- where UnitGUID is not yet resolvable writes a SECOND row under Name-Realm with
    -- isTracked = false, which then wins deduplication and untracks the character.
    local resolvedKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if resolvedKey and resolvedKey ~= "" and resolvedKey ~= legacyKey and chars[resolvedKey] then
        key = resolvedKey
    end
    local existingEntry = (chars[key] or (legacyKey and chars[legacyKey])) or nil
    if ns.Utilities and ns.Utilities.ResolvePersistedRealm then
        realm = ns.Utilities:ResolvePersistedRealm(realm, key, existingEntry)
    end
    
    -- Get basic character info
    local className, classFile, classID = UnitClass("player")
    local level = UnitLevel("player")
    if issecretvalue and issecretvalue(level) then return false end
    local totalCopper = SafeGetMoneyCopperFromEntry(existingEntry)
    local faction = UnitFactionGroup("player")
    local race, raceFile = UnitRace("player")
    local guildName, guildAmbiguous = nil, false
    if self.GetSafePlayerGuildName then
        guildName, guildAmbiguous = self:GetSafePlayerGuildName()
    end
    -- Name not loaded yet while still in a guild: keep the stored guild.
    if guildAmbiguous and existingEntry then guildName = existingEntry.guildName end
    -- Get gender
    local gender = UnitSex("player")
    if not gender or gender == 0 or gender == 1 then
        gender = 2
    end
    
    -- Validate critical data
    if not classFile or not level or level == 0 then
        return false
    end
    
    -- Convert totalCopper to gold/silver/copper (for compatibility)
    local gold = math.floor(totalCopper / 10000)
    local remainingCopper = totalCopper % 10000
    local silver = math.floor(remainingCopper / 100)
    local copper = remainingCopper % 100
    
    -- Preserve existing tracking flags from the character entry.
    -- SaveMinimalCharacterData can run BEFORE the tracking confirmation popup
    -- is shown (race condition: SaveCharacter at 2s vs popup at 2.5s).
    -- If we overwrite trackingConfirmed here, the popup will never appear.
    local preserveTracked = existingEntry and existingEntry.isTracked
    -- Never coerce nil → false: false is treated like "unconfirmed" by old popups and breaks (not false)==true.
    local preserveConfirmed = existingEntry and existingEntry.trackingConfirmed

    -- Store MINIMAL data (untracked or fallback: preserve existing values if present)
    chars[key] = {
        name = name,
        realm = realm,
        class = className,
        classFile = classFile,
        classID = classID,
        level = level,
        gold = gold,
        silver = silver,
        copper = copper,
        faction = faction,
        guildName = guildName,
        race = race,
        raceFile = raceFile,
        gender = gender,
        itemLevel = (existingEntry and existingEntry.itemLevel) or 0,
        isTracked = preserveTracked or false,
        trackingConfirmed = preserveConfirmed,
        lastSeen = time(),
        mythicKey = existingEntry and existingEntry.mythicKey,
        timePlayed = existingEntry and existingEntry.timePlayed,
        professions = existingEntry and existingEntry.professions,
        concentration = existingEntry and existingEntry.concentration,
        recipes = existingEntry and existingEntry.recipes,
        professionExpansions = existingEntry and existingEntry.professionExpansions,
        discoveredSkillLines = existingEntry and existingEntry.discoveredSkillLines,
        knowledgeData = existingEntry and existingEntry.knowledgeData,
        professionCooldowns = existingEntry and existingEntry.professionCooldowns,
        professionEquipment = existingEntry and existingEntry.professionEquipment,
        cooldownRecipeIDs = existingEntry and existingEntry.cooldownRecipeIDs,
        craftingOrders = existingEntry and existingEntry.craftingOrders,
        professionData = existingEntry and existingEntry.professionData,
        rested = existingEntry and existingEntry.rested,
        stats = existingEntry and existingEntry.stats,
        specID = existingEntry and existingEntry.specID,
        specName = existingEntry and existingEntry.specName,
        specIcon = existingEntry and existingEntry.specIcon,
        -- GUID: never call UnitGUID here (untracked / minimal row). Preserve existing SV guid only;
        -- fresh capture happens when the user enables tracking (CharacterService:ConfirmCharacterTracking).
        guid = (function()
            local g = existingEntry and existingEntry.guid
            if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
                return g
            end
            return nil
        end)(),
    }
    RelocateLegacyCharacterSlot(self.db, key, legacyKey)
    -- Fire event for UI refresh
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
        charKey = key,
        isTracked = false
    })
    
    return true
end

--- Coalesce full character saves; defer while in combat (flush on PLAYER_REGEN_ENABLED / logout).
---@param wantFull boolean|nil
function WarbandNexus:ScheduleDeferredCharacterSave(wantFull)
    if wantFull ~= false then
        pendingFullCharacterSave = true
    end
    if IsPlayerInCombat() then
        return
    end
    if characterSaveDebounceTimer then
        return
    end
    if pendingFullCharacterSave and WarbandNexus and WarbandNexus.IsCharacterRowPersistedWarm
        and WarbandNexus:IsCharacterRowPersistedWarm() then
        pendingFullCharacterSave = false
        WarbandNexus._characterFullSavePending = nil
        return
    end
    characterSaveDebounceTimer = C_Timer.NewTimer(GetCharacterSaveDebounceSec(), function()
        characterSaveDebounceTimer = nil
        if not WarbandNexus or not pendingFullCharacterSave then return end
        if IsPlayerInCombat() then
            return
        end
        local P = ns.Profiler
        if P and P.enabled and P.StartAsync then
            P:StartAsync("SaveCurrentCharacterData [defer]")
        end
        local ok, err = pcall(function()
            WarbandNexus:SaveCurrentCharacterData({ bypassCombatDefer = true })
        end)
        if P and P.enabled and P.StopAsync then
            P:StopAsync("SaveCurrentCharacterData [defer]")
        end
        if ok then
            pendingFullCharacterSave = false
            WarbandNexus._characterFullSavePending = nil
        elseif WarbandNexus and WarbandNexus.Print then
            WarbandNexus:Print(string.format((ns.L and ns.L["CHARACTER_SAVE_ERROR_FORMAT"]) or "Error saving character: %s", tostring(err)))
        end
    end)
end

--- Run a pending deferred full save (post-combat or logout).
---@param atLogout boolean|nil PLAYER_LOGOUT: light save only (no keystone / stats / PvE / gear re-scan
---       during client teardown, where those APIs can read empty and would overwrite stored data).
function WarbandNexus:FlushDeferredCharacterSave(atLogout)
    CancelCharacterSaveDebounce()
    if not pendingFullCharacterSave then
        return
    end
    pendingFullCharacterSave = false
    local ok, err = pcall(function()
        self:SaveCurrentCharacterData({ bypassCombatDefer = true, lightOnly = atLogout and true or nil })
    end)
    if ok then
        self._characterFullSavePending = nil
    elseif self.Print then
        self:Print(string.format((ns.L and ns.L["CHARACTER_SAVE_ERROR_FORMAT"]) or "Error saving character: %s", tostring(err)))
    end
end

--- Keys the full SaveCurrentCharacterData rebuilds on every run (nil there means "clear it").
--- Anything else on the row belongs to another writer and survives a full save.
local FULL_SAVE_OWNED_KEYS = {}
for _, k in ipairs({
    "name", "realm", "class", "classFile", "classID", "level", "gold", "silver", "copper",
    "faction", "guildName", "race", "raceFile", "gender", "itemLevel", "mythicKey", "uiMapID",
    "zoneName", "mapX", "mapY", "isResting", "locationSavedAt", "isTracked", "trackingConfirmed",
    "lastSeen", "professions", "timePlayed", "concentration", "recipes", "professionExpansions",
    "discoveredSkillLines", "knowledgeData", "professionCooldowns", "professionEquipment",
    "cooldownRecipeIDs", "craftingOrders", "professionData", "rested", "guid", "stats", "specID",
    "specName", "specIcon", "hasMail", "mailSnapshot",
    "lastFullSaveAt",
}) do
    FULL_SAVE_OWNED_KEYS[k] = true
end

--- Save complete character data (login/reload and significant changes).
---@param options table|nil lightOnly, bypassCombatDefer, profilerSliceName
function WarbandNexus:SaveCurrentCharacterData(options)
    options = options or {}
    local lightOnly = options.lightOnly == true
    local bypassCombatDefer = options.bypassCombatDefer == true
    local profSliceName = options.profilerSliceName or (lightOnly and "SaveCurrentCharacterData [light]" or "SaveCurrentCharacterData")

    -- Check tracking status
    local isTracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
    
    -- If NOT tracked, save minimal data only
    if not isTracked then
        return self:SaveMinimalCharacterData()
    end

    if not lightOnly and not bypassCombatDefer and IsPlayerInCombat() then
        pendingFullCharacterSave = true
        self:ScheduleDeferredCharacterSave(true)
        return self:SaveCurrentCharacterData({
            lightOnly = true,
            bypassCombatDefer = true,
            profilerSliceName = "SaveCurrentCharacterData [combat-light]",
        })
    end

    local P = ns.Profiler
    local _saveProfActive = P and P.enabled and P.StartSlice
    if _saveProfActive then P:StartSlice(P.CAT.DB, profSliceName) end
    local function _saveProfEnd(ret)
        if _saveProfActive and P and P.StopSlice then
            P:StopSlice(P.CAT.DB, profSliceName)
            _saveProfActive = false
        end
        return ret
    end
    
    local name, nameSecond = UnitName("player")
    -- WoW Forever characters have a surname and UnitName returns it as the second value;
    -- retail puts the realm there, so only read it as a surname where surnames exist.
    local surname
    if ns.Capabilities and ns.Capabilities.IsForeverClient and ns.Capabilities.IsForeverClient()
        and not (issecretvalue and issecretvalue(nameSecond))
        and type(nameSecond) == "string" and nameSecond ~= "" then
        surname = nameSecond
    end
    local realm = GetNormalizedRealmName()  -- Get realm name
    -- WoW Forever: nameless realms answer "" (true value, kept); see Utilities:GetLiveRealmName.
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD and ns.Utilities and ns.Utilities.GetLiveRealmName then
        realm = ns.Utilities:GetLiveRealmName()
    end
    if issecretvalue and issecretvalue(name) then return _saveProfEnd(false) end
    if issecretvalue and issecretvalue(realm) then return _saveProfEnd(false) end
    
    -- Safety check
    if not name or name == "" or name == "Unknown" then
        return _saveProfEnd(false)
    end
    if not realm or (realm == "" and not (ns.Constants and ns.Constants.IS_FOREVER_BUILD)) then
        return _saveProfEnd(false)
    end
    
    local legacyKey = ns.Utilities and ns.Utilities.GetCharacterKey and ns.Utilities:GetCharacterKey(nil, realm)
    local key = ns.Utilities and ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self)
        or legacyKey
    if not key then return _saveProfEnd(false) end

    -- Prefer the row this player already owns (guid scan included) over a fresh key —
    -- a login where UnitGUID is not resolvable yet would otherwise fork a duplicate row.
    do
        local resolvedKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
            and ns.CharacterService:ResolveCharactersTableKey(self)
        local existingChars = self.db.global.characters
        -- resolvedKey == legacyKey is left alone on purpose: RelocateLegacyCharacterSlot
        -- below still migrates that row to the guid slot.
        if resolvedKey and resolvedKey ~= "" and resolvedKey ~= legacyKey
            and existingChars and existingChars[resolvedKey] then
            key = resolvedKey
        end
    end

    -- Get character info
    local className, classFile, classID = UnitClass("player")
    local level = UnitLevel("player")
    if issecretvalue and issecretvalue(level) then return _saveProfEnd(false) end
    -- ambiguous = in a guild but the name is not loaded yet (or secret); resolved below
    -- against the stored row so a login race does not erase the guild.
    local guildName, guildAmbiguous = nil, false
    if self.GetSafePlayerGuildName then
        guildName, guildAmbiguous = self:GetSafePlayerGuildName()
    elseif IsInGuild() then
        guildName = GetGuildInfo("player")
        if not guildName or (issecretvalue and issecretvalue(guildName)) then
            guildName, guildAmbiguous = nil, true
        end
    end
    
    -- Store as single totalCopper (Lua number = 64-bit)
    -- GetMoney() may be a secret value in some contexts — use SafeGetMoneyCopperFromEntry
    local chars = self.db.global.characters
    local existingSnapshot = (chars[key] or (legacyKey and chars[legacyKey])) or nil
    local totalCopper = SafeGetMoneyCopperFromEntry(existingSnapshot)
    if ns.Utilities and ns.Utilities.ResolvePersistedRealm then
        realm = ns.Utilities:ResolvePersistedRealm(realm, key, existingSnapshot)
    end

    local faction = UnitFactionGroup("player")
    local race, raceFile = UnitRace("player")  -- race = localized name, raceFile = English ID
    -- Get gender with C_PlayerInfo fallback (more reliable in TWW)
    local gender = UnitSex("player")  -- 2 = male, 3 = female, 1 = neutral/unknown
    
    -- Fallback to male if still unknown
    if not gender or gender == 0 or gender == 1 then
        gender = 2  -- Default to male
    end
    
    -- Validate we have critical info
    if not classFile or not level or level == 0 then
        self:Print(string.format("|cffff0000[SaveChar] FAILED: Missing critical data (class=%s, level=%s)|r", 
            tostring(classFile or "nil"), 
            tostring(level or "0")))
        return _saveProfEnd(false)
    end
    
    -- Initialize characters table if needed
    if not self.db.global.characters then
        self.db.global.characters = {}
    end
    
    -- Check if new character
    local isNew = (existingSnapshot == nil)

    local existingEntry = existingSnapshot
    if guildAmbiguous and existingEntry then
        guildName = existingEntry.guildName
    end
    local preserveConfirmed = existingEntry and existingEntry.trackingConfirmed
    local preserveTimePlayed = existingEntry and existingEntry.timePlayed
    local preserveConcentration       = existingEntry and existingEntry.concentration
    local preserveRecipes             = existingEntry and existingEntry.recipes
    local preserveProfExpansions      = existingEntry and existingEntry.professionExpansions
    local preserveDiscoveredSkillLines = existingEntry and existingEntry.discoveredSkillLines
    local preserveKnowledgeData       = existingEntry and existingEntry.knowledgeData
    local preserveProfessionCooldowns = existingEntry and existingEntry.professionCooldowns
    local preserveProfessionEquipment = existingEntry and existingEntry.professionEquipment
    local preserveCooldownRecipeIDs   = existingEntry and existingEntry.cooldownRecipeIDs
    local preserveCraftingOrders      = existingEntry and existingEntry.craftingOrders
    local preserveProfessionData      = existingEntry and existingEntry.professionData
    local preserveRested              = existingEntry and existingEntry.rested
    local preserveMailSnapshot        = existingEntry and existingEntry.mailSnapshot
    local preserveHasMail             = existingEntry and existingEntry.hasMail
    local preserveStats               = existingEntry and existingEntry.stats
    local preserveMythicKey           = existingEntry and existingEntry.mythicKey
    
    -- Collect PvE data (Great Vault, Lockouts, M+)
    -- With PvECacheService loaded, UpdatePvEDataV2(key, nil) below refreshes pveCache from the API.
    -- CollectPvEData here ran that refresh, read it back via GetPvEData and re-imported the copy:
    -- a write / read / write round trip each full save (2026-10-22).
    local pveData = nil
    if not lightOnly and not (self.UpdatePvEData and self.ImportLegacyPvEData) then
        pveData = self:CollectPvEData()
    end
    
    -- Collect Profession data (only if new character or professions don't exist)
    local professionData = nil
    if lightOnly then
        professionData = existingEntry and existingEntry.professions
        -- If existingEntry had no primary professions (or missing slots), attempt live collection!
        if not professionData or not (professionData[1] and professionData[2]) then
            local liveProf = self:CollectProfessionData()
            if liveProf and next(liveProf) then
                if not professionData then
                    professionData = liveProf
                else
                    if not professionData[1] and liveProf[1] then professionData[1] = liveProf[1] end
                    if not professionData[2] and liveProf[2] then professionData[2] = liveProf[2] end
                    if not professionData.cooking and liveProf.cooking then professionData.cooking = liveProf.cooking end
                    if not professionData.fishing and liveProf.fishing then professionData.fishing = liveProf.fishing end
                end
                ns._professionDataReady = true
            end
        end
    elseif isNew or not existingSnapshot or not existingSnapshot.professions or not next(existingSnapshot.professions) then
        professionData = self:CollectProfessionData()
        if professionData and next(professionData) then
            ns._professionDataReady = true
        elseif existingSnapshot and existingSnapshot.professions and next(existingSnapshot.professions) then
            professionData = existingSnapshot.professions
        end
    else
        -- Preserve existing profession data (will be updated by SKILL_LINES_CHANGED event if needed)
        professionData = existingSnapshot.professions
        -- A snapshot missing a secondary this client HAS is refreshed too, not just one missing
        -- a primary: First Aid arrived after these rows were first written, and without this the
        -- stale set would survive until the character happened to learn a new profession.
        local missingSecondary = (self.SupportsFeature and self:SupportsFeature("firstAidProfession")
            and not professionData.firstAid) or false
        if missingSecondary or not (professionData[1] and professionData[2]) then
            local liveProf = self:CollectProfessionData()
            if liveProf and next(liveProf) then
                if not professionData[1] and liveProf[1] then professionData[1] = liveProf[1] end
                if not professionData[2] and liveProf[2] then professionData[2] = liveProf[2] end
                if not professionData.cooking and liveProf.cooking then professionData.cooking = liveProf.cooking end
                if not professionData.fishing and liveProf.fishing then professionData.fishing = liveProf.fishing end
                -- First Aid exists only where the capability says so, and it is filled in the
                -- same way as the other secondaries rather than needing its own save path.
                if not professionData.firstAid and liveProf.firstAid then
                    professionData.firstAid = liveProf.firstAid
                end
                ns._professionDataReady = true
            end
        end
    end
    
    -- Average item level: ALWAYS fresh from the API, light path included.
    -- Warm rows skip the full save on every login (IsCharacterRowPersistedWarm), so the
    -- light path is the only save many characters ever run. Preserving the stored value
    -- here froze ilvl permanently whenever OnItemLevelChanged never landed on the row.
    -- Zero/secret readings (gear not streamed in yet at T+2s) keep the previous value.
    local itemLevel = (existingEntry and existingEntry.itemLevel) or 0
    local avgItemLevelEquipped = ns.Utilities:GetEquippedItemLevel()
    if issecretvalue and issecretvalue(avgItemLevelEquipped) then
        avgItemLevelEquipped = nil
    end
    avgItemLevelEquipped = tonumber(avgItemLevelEquipped)
    if avgItemLevelEquipped and avgItemLevelEquipped > 0 then
        itemLevel = avgItemLevelEquipped
    end
    
    -- Spec (for offline main stat in Gear tab)
    local specID, specName, specIcon = nil, nil, nil
    if GetSpecialization and GetSpecializationInfo then
        local idx = GetSpecialization()
        if idx then
            local _
            specID, specName, _, specIcon = GetSpecializationInfo(idx)
        end
    end
    -- Spec index is nil while talents load; a spec is never un-chosen, so keep the stored one.
    if not specID and existingEntry then
        specID, specName, specIcon = existingEntry.specID, existingEntry.specName, existingEntry.specIcon
    end
    
    -- Scan for Mythic Keystone (always scan on login to check if key exists)
    local keystoneData = preserveMythicKey
    if not lightOnly and self.ScanMythicKeystone then
        keystoneData = self:ScanMythicKeystone()
        -- A keystone never disappears mid-week (a run replaces it, it is never destroyed), so a "no key"
        -- read while a key stored THIS week exists is an unready API (login burst), not a lost key.
        if keystoneData == nil and type(preserveMythicKey) == "table" then
            local stamp = tonumber(preserveMythicKey.scanTime)
            local RS = ns.ResetService
            if stamp and RS and RS.HasWeeklyResetOccurred and not RS.HasWeeklyResetOccurred(stamp) then
                keystoneData = preserveMythicKey
            end
        end
    end
    
    if not lightOnly and self.SaveItemsCompressed and key then
        local bagsArray = (self.db.char.bags and self.db.char.bags.items) and tableToItemArrayForStorage(self.db.char.bags.items) or nil
        local bankArray = (self.db.char.personalBank and self.db.char.personalBank.items) and tableToItemArrayForStorage(self.db.char.personalBank.items) or nil
        if bagsArray then self:SaveItemsCompressed(key, "bags", bagsArray) end
        if bankArray then self:SaveItemsCompressed(key, "bank", bankArray) end
        if self.db.char then
            if self.db.char.bags and self.db.char.bags.items then
                self.db.char.bags.items = nil
            end
            if self.db.char.personalBank and self.db.char.personalBank.items then
                self.db.char.personalBank.items = nil
            end
        end
    end

    -- WoW SavedVariables uses 32-bit integers (max: 2,147,483,647)
    -- totalCopper can exceed this for high-gold characters (>214k gold)
    -- Solution: Store as gold/silver/copper breakdown (smaller numbers)
    local gold = math.floor(totalCopper / 10000)
    local silver = math.floor((totalCopper % 10000) / 100)
    local copper = math.floor(totalCopper % 100)
    
    local restedData = preserveRested
    if not lightOnly then
        restedData = CollectRestedData() or preserveRested
        -- Preserve maxXP when API returned nil so we don't overwrite good DB value with nil/0
        if restedData and (restedData.maxXP == nil or restedData.maxXP == 0) and preserveRested and type(preserveRested.maxXP) == "number" and preserveRested.maxXP > 0 then
            restedData.maxXP = preserveRested.maxXP
            if not restedData.restedCapXP or restedData.restedCapXP == 0 then
                local capMul = GetRestedCapMultiplier(raceFile)
                restedData.restedCapXP = math.floor(preserveRested.maxXP * capMul)
            end
        end
    end

    local statsData = preserveStats
    if not lightOnly then
        -- nil = sheet unreadable (secret values in M+); keep the stored snapshot (2026-11-20).
        statsData = CollectPlayerStats() or preserveStats
    end

    -- Login-light: patch existing row in place — avoids full table alloc + PopulateContent storm.
    if lightOnly and existingEntry then
        existingEntry.name = name
        existingEntry.surname = surname
        existingEntry.realm = realm
        existingEntry.class = className
        existingEntry.classFile = classFile
        existingEntry.classID = classID
        existingEntry.level = level
        existingEntry.gold = gold
        existingEntry.silver = silver
        existingEntry.copper = copper
        existingEntry.faction = faction
        existingEntry.guildName = guildName
        existingEntry.race = race
        existingEntry.raceFile = raceFile
        existingEntry.gender = gender
        existingEntry.itemLevel = itemLevel
        existingEntry.isTracked = true
        existingEntry.trackingConfirmed = preserveConfirmed == nil and true or preserveConfirmed
        existingEntry.lastSeen = time()
        existingEntry.specID = specID
        existingEntry.specName = specName
        existingEntry.specIcon = specIcon
        existingEntry.hasMail = (function()
            if HasNewMail and HasNewMail() then return true end
            if preserveHasMail then return true end
            local snap = preserveMailSnapshot
            if snap and ((snap.count or 0) > 0 or (snap.messages and #snap.messages > 0)) then
                return true
            end
            return false
        end)()
        local lightLoc = CollectPlayerLocation()
        if lightLoc then
            existingEntry.uiMapID = lightLoc.uiMapID
            if lightLoc.zoneName then existingEntry.zoneName = lightLoc.zoneName end
            existingEntry.mapX = lightLoc.mapX
            existingEntry.mapY = lightLoc.mapY
            existingEntry.isResting = lightLoc.isResting
            existingEntry.locationSavedAt = lightLoc.savedAt
        end
        if (issecretvalue and issecretvalue(existingEntry.guid))
            or not existingEntry.guid or existingEntry.guid == "" then
            if ns.Utilities and ns.Utilities.SafeGuid then
                local g = ns.Utilities:SafeGuid("player")
                if not (issecretvalue and issecretvalue(g)) and g then
                    existingEntry.guid = g
                end
            end
        end
        if professionData and next(professionData) then
            existingEntry.professions = professionData
        end
        if self.HealCharacterProfessions then
            self:HealCharacterProfessions(existingEntry)
        end
        self.db.global.characters[key] = existingEntry
        if ns.CharacterService and ns.CharacterService.CaptureGameRules then
            ns.CharacterService:CaptureGameRules(existingEntry)
        end
        RelocateLegacyCharacterSlot(self.db, key, legacyKey)
        -- The light path is the save many characters ever run, and it returns here -- so the
        -- systems scan has to happen on this branch too. Leaving it only on the full path meant
        -- db.global.characters[key].systems kept whatever the first scan wrote, which is exactly
        -- how a fixed talent-tree grouping kept rendering with the old one.
        -- Skipped only in combat with a full save queued: OnCombatEnd flushes it and that save
        -- scans the systems, so walking the whole tree and spellbook mid-fight only made garbage.
        -- A direct light save (no row yet) has nothing queued and still scans.
        if self.ScanCharacterSystems and not (pendingFullCharacterSave and IsPlayerInCombat()) then
            pcall(self.ScanCharacterSystems, self)
        end
        return _saveProfEnd(true)
    end

    local fullLoc = CollectPlayerLocation()
    -- A fresh read decides isResting, including false; `fullLoc.isResting or existing` kept a stale
    -- true forever once set (2026-10-22).
    local isRestingNow
    if fullLoc then
        isRestingNow = fullLoc.isResting
    else
        isRestingNow = existingEntry and existingEntry.isResting
    end

    local newRow = {
        name = name,
        surname = surname,
        realm = realm,
        class = className,
        classFile = classFile,
        classID = classID,
        level = level,
        gold = gold,          -- Stored separately to avoid 32-bit overflow
        silver = silver,
        copper = copper,
        faction = faction,
        guildName = guildName,
        race = race,
        raceFile = raceFile,
        gender = gender,
        itemLevel = itemLevel,
        mythicKey = keystoneData,
        uiMapID = (fullLoc and fullLoc.uiMapID) or (existingEntry and existingEntry.uiMapID),
        zoneName = (fullLoc and fullLoc.zoneName) or (existingEntry and existingEntry.zoneName),
        mapX = (fullLoc and fullLoc.mapX) or (existingEntry and existingEntry.mapX),
        mapY = (fullLoc and fullLoc.mapY) or (existingEntry and existingEntry.mapY),
        isResting = isRestingNow,
        locationSavedAt = (fullLoc and fullLoc.savedAt) or (existingEntry and existingEntry.locationSavedAt),
        isTracked = true,     -- Track this character (API calls, data updates enabled)
        -- Preserve the user's explicit choice (false must survive a save or the
        -- tracking popup gets skipped); default true only when no choice exists yet.
        trackingConfirmed = preserveConfirmed == nil and true or preserveConfirmed,
        lastSeen = time(),
        professions = professionData,
        timePlayed = preserveTimePlayed,  -- Preserve played time (updated separately by TIME_PLAYED_MSG)
        -- Preserve profession service data
        concentration        = preserveConcentration,

        recipes              = preserveRecipes,
        professionExpansions = preserveProfExpansions,
        discoveredSkillLines = preserveDiscoveredSkillLines,
        knowledgeData        = preserveKnowledgeData,
        professionCooldowns  = preserveProfessionCooldowns,
        professionEquipment  = preserveProfessionEquipment,
        cooldownRecipeIDs    = preserveCooldownRecipeIDs,
        craftingOrders       = preserveCraftingOrders,
        professionData       = preserveProfessionData,
        rested               = restedData,
        -- GUID: persist stable value; only call SafeGuid when row has no usable guid yet (post-tracking first save).
        guid                 = (function()
            local g = existingEntry and existingEntry.guid
            if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
                return g
            end
            if ns.Utilities and ns.Utilities.SafeGuid then
                return ns.Utilities:SafeGuid("player")
            end
            return nil
        end)(),
        stats                = statsData,  -- For Gear tab offline Character Stats
        specID               = specID,
        specName             = specName,
        specIcon             = specIcon,
        hasMail              = (function()
            if HasNewMail and HasNewMail() then return true end
            if preserveHasMail then return true end
            local snap = preserveMailSnapshot
            if snap and ((snap.count or 0) > 0 or (snap.messages and #snap.messages > 0)) then
                return true
            end
            return false
        end)(),
        mailSnapshot         = preserveMailSnapshot,
        lastFullSaveAt       = (not lightOnly) and time() or (existingEntry and existingEntry.lastFullSaveAt),
    }

    -- The literal above rebuilds only the keys this save owns. Other writers keep their own
    -- fields on the same row (achievement points, sub-zone, weekly profession knowledge, ...);
    -- carry those over instead of dropping them on every full save.
    if existingEntry then
        for k, v in pairs(existingEntry) do
            if newRow[k] == nil and not FULL_SAVE_OWNED_KEYS[k] then
                newRow[k] = v
            end
        end
    end
    self.db.global.characters[key] = newRow
    if ns.CharacterService and ns.CharacterService.CaptureGameRules then
        ns.CharacterService:CaptureGameRules(newRow)
    end

    if self.HealCharacterProfessions then
        self:HealCharacterProfessions(self.db.global.characters[key])
    end

    RelocateLegacyCharacterSlot(self.db, key, legacyKey)

    if not lightOnly then
        -- Store PvE data globally (v2 path)
        self:UpdatePvEDataV2(key, pveData)
        
        -- Bags/bank stored via SaveItemsCompressed above (itemStorage); no duplicate in character record or personalBanks from this path
        -- Update currencies to global storage (v2)
        self:UpdateCurrencyData()

        -- Keep equipped-gear cache fresh for Gear tab.
        if self.ScanEquippedGear and ns.Utilities and ns.Utilities:IsModuleEnabled("gear") then
            self:ScanEquippedGear()
        end
    end
    
    -- Talent tree + spellbook for the Skill / Talent columns. Runs after the row exists, because
    -- the scan writes onto it. Nothing to do on retail: ScanTalentTree returns nil without the
    -- classicTalentTree capability and the spellbook scan is cheap (one pass over known spells).
    if self.ScanCharacterSystems then
        pcall(self.ScanCharacterSystems, self)
    end

    -- Fire event for UI refresh (DB-First pattern)
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
        charKey = key,
        isNew = isNew
    })

    return _saveProfEnd(true)
end

--- True when SV already holds a full character snapshot; login should not re-collect PvE/prof/stats.
function WarbandNexus:IsCharacterRowPersistedWarm()
    if not self.db or not self.db.global then return false end
    local key = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if not key and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        key = ns.Utilities:GetCharacterStorageKey(self)
    end
    if not key then return false end
    local charData = self.db.global.characters and self.db.global.characters[key]
    local DF = ns.DataFreshness
    return DF and DF.IsCharacterRowWarm and DF.IsCharacterRowWarm(charData) == true
end

-- Standard primary profession icons and parent skill line mappings for self-healing
local KNOWN_PROFESSION_ICONS = {
    ["Alchemy"]        = "Interface\\Icons\\Trade_Alchemy",
    ["Blacksmithing"]  = "Interface\\Icons\\Trade_BlackSmithing",
    ["Enchanting"]     = "Interface\\Icons\\Trade_Engraving",
    ["Engineering"]    = "Interface\\Icons\\Trade_Engineering",
    ["Herbalism"]      = "Interface\\Icons\\Trade_Herbalism",
    ["Inscription"]    = "Interface\\Icons\\INV_Inscription_Tradeskill01",
    ["Jewelcrafting"]  = "Interface\\Icons\\INV_Misc_Gem_01",
    ["Leatherworking"] = "Interface\\Icons\\Trade_LeatherWorking",
    ["Mining"]         = "Interface\\Icons\\Trade_Mining",
    ["Skinning"]       = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01",
    ["Tailoring"]      = "Interface\\Icons\\Trade_Tailoring",
    ["Cooking"]        = "Interface\\Icons\\INV_Misc_Food_15",
    ["Fishing"]        = "Interface\\Icons\\Trade_Fishing",
}
ns.KNOWN_PROFESSION_ICONS = KNOWN_PROFESSION_ICONS

local PRIMARY_NAME_TO_PARENT_SKILL_LINE = {
    ["Alchemy"]        = 171,
    ["Blacksmithing"]  = 164,
    ["Enchanting"]     = 333,
    ["Engineering"]    = 202,
    ["Herbalism"]      = 182,
    ["Inscription"]    = 773,
    ["Jewelcrafting"]  = 755,
    ["Leatherworking"] = 165,
    ["Mining"]         = 186,
    ["Skinning"]       = 393,
    ["Tailoring"]      = 197,
}
ns.PRIMARY_NAME_TO_PARENT_SKILL_LINE = PRIMARY_NAME_TO_PARENT_SKILL_LINE

local function BuildRecoveredProfEntry(charData, profName)
    local parentSL = PRIMARY_NAME_TO_PARENT_SKILL_LINE[profName]
    local icon = KNOWN_PROFESSION_ICONS[profName]
    local skill, maxSkill = 0, 100
    local skillLine = parentSL

    if charData.professionExpansions and charData.professionExpansions[profName] then
        local list = charData.professionExpansions[profName]
        if type(list) == "table" and #list > 0 then
            local exp = list[#list]
            if exp then
                skill = exp.skillLevel or skill
                maxSkill = exp.maxSkillLevel or maxSkill
                if exp.skillLineID then skillLine = exp.skillLineID end
            end
        end
    end

    if not skillLine and charData.discoveredSkillLines and charData.discoveredSkillLines[profName] then
        local dsl = charData.discoveredSkillLines[profName]
        if type(dsl) == "table" and dsl[1] then
            skillLine = dsl[1].id or dsl[1].skillLineID or dsl[1]
        end
    end

    return {
        name = profName,
        icon = icon or "Interface\\Icons\\Trade_Engineering",
        skill = skill,
        maxSkill = maxSkill,
        rank = skill,
        maxRank = maxSkill,
        skillLine = skillLine or parentSL or 0,
    }
end

--- Reconstruct missing profession slots in charData.professions from preserved
--- expansion, discoveredSkillLines, equipment, concentration, knowledge, and recipe stores.
---@param charData table character data table
---@return boolean true if any slot was healed
--- Secondary slots as they are keyed on a character row. A profession sitting in one of these
--- is never a primary, whatever else on the row happens to mention it by name.
local SECONDARY_PROFESSION_SLOTS = { "firstAid", "fishing", "cooking" }

--- True when `name` belongs to a secondary this character actually has.
---
--- The literal list below covers retail, where Cooking / Fishing / Archaeology are the only
--- secondaries. It did NOT cover First Aid, which exists on WoW Forever -- so the heal found
--- "First Aid" in professionExpansions and promoted it into the second PRIMARY slot, where the
--- roster then drew it beside Mining. Rather than add another hardcoded name, the character's own
--- secondary entries are consulted: a profession already filed as one cannot be a primary.
local function IsSecondaryProfessionName(charData, name)
    local professions = charData.professions
    if type(professions) ~= "table" then return false end
    for i = 1, #SECONDARY_PROFESSION_SLOTS do
        local entry = professions[SECONDARY_PROFESSION_SLOTS[i]]
        if type(entry) == "table" and entry.name == name then return true end
    end
    return false
end

function WarbandNexus:HealCharacterProfessions(charData)
    if not charData or type(charData) ~= "table" then return false end
    if not charData.professions then charData.professions = {} end

    -- Undo an earlier promotion: a numeric slot holding a profession that is also filed as a
    -- secondary is the bug's own output, and it would otherwise survive forever because the
    -- early return below sees both primaries as filled.
    for _, slot in ipairs({ 1, 2 }) do
        local entry = charData.professions[slot]
        if type(entry) == "table" and entry.name
            and IsSecondaryProfessionName(charData, entry.name) then
            charData.professions[slot] = nil
        end
        -- Same for an earlier bad recovery: a slot named after a scalar bookkeeping key of the
        -- equipment store (e.g. "lastUpdate") never was a profession.
        local eq = charData.professionEquipment
        entry = charData.professions[slot]
        if type(entry) == "table" and type(entry.name) == "string" and type(eq) == "table"
            and not (issecretvalue and issecretvalue(entry.name))
            and eq[entry.name] ~= nil and type(eq[entry.name]) ~= "table" then
            charData.professions[slot] = nil
        end
    end

    local p1 = charData.professions[1]
    local p2 = charData.professions[2]
    local has1 = p1 and p1.name and p1.name ~= ""
    local has2 = p2 and p2.name and p2.name ~= ""
    if has1 and has2 then return false end

    local foundNames = {}
    local nameOrder = {}
    local function addCandidate(name)
        if issecretvalue and issecretvalue(name) then return end
        if not name or type(name) ~= "string" or name == "" then return end
        if name == "Cooking" or name == "Fishing" or name == "Archaeology" or name == "_legacy" then return end
        if IsSecondaryProfessionName(charData, name) then return end
        if (has1 and p1.name == name) or (has2 and p2.name == name) then return end
        if not foundNames[name] then
            foundNames[name] = true
            nameOrder[#nameOrder + 1] = name
        end
    end

    if charData.professionExpansions then
        for name in pairs(charData.professionExpansions) do addCandidate(name) end
    end
    if charData.discoveredSkillLines then
        for name in pairs(charData.discoveredSkillLines) do addCandidate(name) end
    end
    -- These stores keep one TABLE per profession beside scalar bookkeeping ("lastUpdate" = number,
    -- "_last" / "_legacy" meta rows); only a table under a plain name is a profession. Reading every
    -- key promoted "lastUpdate" into a primary slot, whose hover then indexed the number.
    local tableStores = { charData.professionEquipment, charData.concentration, charData.knowledgeData }
    for s = 1, 3 do
        local store = tableStores[s]
        if type(store) == "table" then
            for k, v in pairs(store) do
                if type(k) == "string" and type(v) == "table" and k:sub(1, 1) ~= "_" then addCandidate(k) end
            end
        end
    end
    if type(charData.recipes) == "table" then
        for _, rec in pairs(charData.recipes) do
            if type(rec) == "table" and rec.professionName then
                addCandidate(rec.professionName)
            end
        end
    end

    if #nameOrder == 0 then return false end

    local modified = false
    local cIdx = 1
    if not has1 and nameOrder[cIdx] then
        charData.professions[1] = BuildRecoveredProfEntry(charData, nameOrder[cIdx])
        has1 = true
        cIdx = cIdx + 1
        modified = true
    end
    if not has2 and nameOrder[cIdx] then
        charData.professions[2] = BuildRecoveredProfEntry(charData, nameOrder[cIdx])
        has2 = true
        cIdx = cIdx + 1
        modified = true
    end
    return modified
end

--[[
    Update only profession data (lightweight — names, icons, skill levels)
]]
-- Session start (addon load = login / reload): profession reads in the first seconds can be partial.
WarbandNexus._wnSessionStartedAt = WarbandNexus._wnSessionStartedAt or time()

function WarbandNexus:UpdateProfessionData()
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then return end
    local success, err = pcall(function()
        local key = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(self)
        if not key and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
            key = ns.Utilities:GetCharacterStorageKey(self)
        end
        if not key or not self.db.global.characters or not self.db.global.characters[key] then return end

        local newData = self:CollectProfessionData()

        -- Guard: NEVER overwrite saved DB data with empty results.
        -- GetProfessions() can return nil/empty on login, logout, or zone transitions
        -- before the profession system is loaded or during teardown, which destroys saved data.
        if not newData or not next(newData) then return end

        local row = self.db.global.characters[key]
        local existingData = row.professions
        -- Dropped-profession detection. GetProfessions() can return 1 of 2 primaries while the
        -- profession system loads, so one read missing a profession proves nothing, and the slot
        -- merge below keeps it. A primary is only treated as unlearned when two reads at least
        -- 60s apart, both taken 30s+ into the session, report it missing; then its slot is not
        -- merged back and its stores are purged (HealCharacterProfessions rebuilds from those).
        local confirmedDrop = {}
        do
            local now = time()
            local sessionAge = now - (WarbandNexus._wnSessionStartedAt or now)
            local rawPrimary = {}
            for si = 1, 2 do
                local p = newData[si]
                if p and type(p.name) == "string" and not (issecretvalue and issecretvalue(p.name)) then
                    rawPrimary[p.name] = true
                end
            end
            local pending = row.professionDropPending
            if type(pending) == "table" then
                for name in pairs(pending) do
                    if rawPrimary[name] then pending[name] = nil end   -- reappeared: not dropped
                end
            end
            if next(rawPrimary) and sessionAge >= 30 and type(existingData) == "table" then
                for si = 1, 2 do
                    local old = existingData[si]
                    local name = old and old.name
                    if not (issecretvalue and issecretvalue(name))
                        and type(name) == "string" and name ~= "" and not rawPrimary[name] then
                        pending = row.professionDropPending or {}
                        row.professionDropPending = pending
                        local firstSeen = tonumber(pending[name])
                        if not firstSeen then
                            pending[name] = now
                        elseif now - firstSeen >= 60 then
                            confirmedDrop[name] = true
                            pending[name] = nil
                        end
                    end
                end
            end
            if type(row.professionDropPending) == "table" and not next(row.professionDropPending) then
                row.professionDropPending = nil
            end
        end

        -- Slot-level merge: preserve existing slots if newData is missing one of them
        if existingData and type(existingData) == "table" then
            if existingData[1] and not newData[1] and not confirmedDrop[existingData[1].name or ""] then
                newData[1] = existingData[1]
            end
            if existingData[2] and not newData[2] and not confirmedDrop[existingData[2].name or ""] then
                newData[2] = existingData[2]
            end
            if existingData.cooking and not newData.cooking then
                newData.cooking = existingData.cooking
            end
            if existingData.fishing and not newData.fishing then
                newData.fishing = existingData.fishing
            end
            if (existingData[1] or existingData[2]) and not (newData[1] or newData[2]) then
                return
            end
        end

        local changed = false
        if not existingData or type(existingData) ~= "table" then
            changed = true
        else
            local checkKeys = { 1, 2, "cooking", "fishing" }
            for i = 1, #checkKeys do
                local sKey = checkKeys[i]
                local oldSlot = existingData[sKey]
                local newSlot = newData[sKey]
                if (oldSlot == nil) ~= (newSlot == nil) then
                    changed = true
                    break
                elseif oldSlot and newSlot then
                    if oldSlot.name ~= newSlot.name
                        or oldSlot.rank ~= newSlot.rank
                        or oldSlot.maxRank ~= newSlot.maxRank
                        or oldSlot.skill ~= newSlot.skill
                        or oldSlot.skillLine ~= newSlot.skillLine then
                        changed = true
                        break
                    end
                end
            end
        end

        if next(confirmedDrop) then
            -- Purge every store HealCharacterProfessions recovers a slot from, or it puts it back.
            for name in pairs(confirmedDrop) do
                if type(row.professionExpansions) == "table" then row.professionExpansions[name] = nil end
                if type(row.discoveredSkillLines) == "table" then row.discoveredSkillLines[name] = nil end
                if type(row.professionEquipment) == "table" then row.professionEquipment[name] = nil end
                if type(row.concentration) == "table" then row.concentration[name] = nil end
                if type(row.knowledgeData) == "table" then row.knowledgeData[name] = nil end
                if type(row.recipes) == "table" then
                    for slID, rec in pairs(row.recipes) do
                        if type(rec) == "table" and rec.professionName == name then row.recipes[slID] = nil end
                    end
                end
            end
            changed = true
        end

        ns._professionDataReady = true
        self.db.global.characters[key].professions = newData
        if self.HealCharacterProfessions then
            self:HealCharacterProfessions(self.db.global.characters[key])
        end
        self.db.global.characters[key].lastSeen = time()

        local suppressCharUpdated = self.IsProfessionTradeWindowUiCoalesce
            and self:IsProfessionTradeWindowUiCoalesce()
        if changed and not suppressCharUpdated then
            self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
                charKey = key,
                dataType = "professions"
            })
        end
    end)
end

function WarbandNexus:UpdateMailStatus()
    local tableKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
        and ns.CharacterService:ResolveCharactersTableKey(self)
    if not tableKey and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        tableKey = ns.Utilities:GetCharacterStorageKey(self)
    end
    if not tableKey then return end
    local row = self.db.global.characters and self.db.global.characters[tableKey]
    if not row then return end

    local hadMail = row.hasMail == true
    local hasPending = (HasNewMail and HasNewMail()) and true or false
    if hasPending then
        row.hasMail = true
    elseif row.mailSnapshot then
        if ns.MailSnapshot and ns.MailSnapshot.NormalizeMailSnapshot then
            ns.MailSnapshot.NormalizeMailSnapshot(row.mailSnapshot)
        end
        local snap = row.mailSnapshot
        row.hasMail = ((snap.count or 0) > 0) or (snap.messages and #snap.messages > 0) or false
    else
        row.hasMail = false
    end
    -- UPDATE_PENDING_MAIL repeats with nothing new; only a flip of hasMail is news (2026-10-22).
    if (row.hasMail == true) == hadMail then return end

    local msgKey = tableKey
    if ns.Utilities and ns.Utilities.GetCanonicalCharacterKey then
        msgKey = ns.Utilities:GetCanonicalCharacterKey(tableKey) or tableKey
    end
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, { charKey = msgKey, dataType = "mail" })
end

--- Update only gold for current character (PLAYER_MONEY, logout flush; tracked and untracked).
function WarbandNexus:UpdateCharacterGold()
    local U = ns.Utilities
    if not U then return false end

    local name = UnitName("player")
    local realm = GetNormalizedRealmName()
    -- WoW Forever: nameless realms answer "" (true value, kept); see Utilities:GetLiveRealmName.
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD and U.GetLiveRealmName then
        realm = U:GetLiveRealmName()
    end
    -- Secret check first: no `not` / `==` on a value that may be secret.
    if (issecretvalue and issecretvalue(name)) or (issecretvalue and issecretvalue(realm)) then return false end
    if not name or name == "" or not realm or (realm == "" and not (ns.Constants and ns.Constants.IS_FOREVER_BUILD)) then return false end

    local legacyKey = U.GetCharacterKey and U:GetCharacterKey(nil, realm)  -- live: Forever adds the surname
    local storageKey = U.GetCharacterStorageKey and U:GetCharacterStorageKey(self)
    local writeKey = storageKey or legacyKey
    if not writeKey then return false end

    if not self.db.global.characters then
        self.db.global.characters = {}
    end
    local chars = self.db.global.characters

    local existingEntry = chars[writeKey]
        or (legacyKey and legacyKey ~= writeKey and chars[legacyKey])
        or nil
    if not existingEntry and ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey then
        local resolved = ns.CharacterService:ResolveCharactersTableKey(self)
        if resolved and chars[resolved] then
            existingEntry = chars[resolved]
        end
    end

    local fallbackCopper = existingEntry and U.GetCharTotalCopper and U:GetCharTotalCopper(existingEntry) or 0
    local totalCopper = U.GetLiveCharacterMoneyCopper and U:GetLiveCharacterMoneyCopper(fallbackCopper)
        or SafeGetMoneyCopperFromEntry(existingEntry)
    local gold = math.floor(totalCopper / 10000)
    local silver = math.floor((totalCopper % 10000) / 100)
    local copper = math.floor(totalCopper % 100)

    if not chars[writeKey] then
        if existingEntry and type(existingEntry) == "table" then
            chars[writeKey] = existingEntry
            chars[writeKey].gold = gold
            chars[writeKey].silver = silver
            chars[writeKey].copper = copper
            chars[writeKey].lastSeen = time()
        elseif self.SaveMinimalCharacterData then
            self:SaveMinimalCharacterData()
            if chars[writeKey] then
                chars[writeKey].gold = gold
                chars[writeKey].silver = silver
                chars[writeKey].copper = copper
                chars[writeKey].lastSeen = time()
            end
        else
            return false
        end
    else
        chars[writeKey].gold = gold
        chars[writeKey].silver = silver
        chars[writeKey].copper = copper
        chars[writeKey].lastSeen = time()
        if not chars[writeKey].name or chars[writeKey].name == "" then
            chars[writeKey].name = name
            chars[writeKey].realm = realm
        end
    end

    if legacyKey and legacyKey ~= writeKey and RelocateLegacyCharacterSlot then
        RelocateLegacyCharacterSlot(self.db, writeKey, legacyKey)
    end

    if InvalidateGetAllCharactersCache then
        InvalidateGetAllCharactersCache()
    end

    local msgKey = writeKey
    if U.GetCanonicalCharacterKey then
        msgKey = U:GetCanonicalCharacterKey(writeKey) or writeKey
    end
    self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
        charKey = msgKey,
        dataType = "gold"
    })
    return true
end

---Flush pending zone debounce and lightweight gold snapshot on PLAYER_LOGOUT.
function WarbandNexus:FlushDataServiceOnLogout()
    if zoneUpdateTimer then
        zoneUpdateTimer:Cancel()
        zoneUpdateTimer = nil
        if ns.CharacterService and ns.CharacterService:IsCharacterTracked(self) then
            self:UpdateCharacterCache("zone")
        end
    end
    if self.FlushDeferredCharacterSave then
        self:FlushDeferredCharacterSave(true)
    end
    if self.UpdateCharacterGold then
        self:UpdateCharacterGold()
    end
end

--- Collapse duplicate roster rows (GUID row + legacy Name-Realm row of one character) in the DB now.
--- Same pass as the login cleanup, which only runs hourly. Returns how many rows were folded.
---@return number duplicates
function WarbandNexus:CollapseCharacterRosterDuplicates()
    local MS = ns.MigrationService
    if not (self.db and MS and MS.DeduplicateCharacterRoster) then return 0 end
    local n = MS:DeduplicateCharacterRoster(self.db) or 0
    if n > 0 and ns.Utilities and ns.Utilities.InvalidateCharacterKeyIndex then
        ns.Utilities:InvalidateCharacterKeyIndex()
    end
    return n
end

--- Run CollapseCharacterRosterDuplicates on the next frame (never inside a roster build), once.
function WarbandNexus:ScheduleCharacterRosterDedup()
    if self._wnRosterDedupPending or not (C_Timer and C_Timer.After) then return end
    self._wnRosterDedupPending = true
    C_Timer.After(0, function()
        self._wnRosterDedupPending = nil
        local removed = self:CollapseCharacterRosterDuplicates()
        if removed > 0 and ns.Constants and ns.Constants.EVENTS then
            self:SendMessage(ns.Constants.EVENTS.CHARACTER_UPDATED, { dataType = "rosterPrune", removed = removed })
        end
    end)
end

--- Get all characters (tracked and untracked), sorted by level then name.
function WarbandNexus:GetAllCharacters()
    local characters = {}
    
    if not self.db.global.characters then
        return characters
    end

    local charsTbl = self.db.global.characters
    local rosterSig = ComputeCharactersRosterSig(charsTbl)
    if _allCharsRosterCache.sig == rosterSig and _allCharsRosterCache.list then
        local cached = _allCharsRosterCache.list
        local n = #cached
        if n == 0 then
            return cached
        end
        -- Fresh array so callers cannot mutate sort order of the cached roster (e.g. table.sort).
        local out = {}
        for i = 1, n do
            out[i] = cached[i]
        end
        return out
    end
    
    -- Deduplicate characters for display (shared merge helper).
    local seen, duplicates = {}, 0
    if BuildMergedCharacterRosterView then
        seen, duplicates = BuildMergedCharacterRosterView(charsTbl)
    end
    -- The display merge is not stored: anything reading raw rows (minimap / vault gold totals,
    -- profession lists, the character limit) still sees both copies, and a per-row action (delete,
    -- untrack) touched one while the other stayed. Persist the merge as soon as one is seen.
    if (duplicates or 0) > 0 then
        self:ScheduleCharacterRosterDedup()
    end

    -- Convert seen map to array
    for _, data in pairs(seen) do
        table.insert(characters, data)
    end
    
    -- Sort by level (highest first), then by name
    table.sort(characters, function(a, b)
        if (a.level or 0) ~= (b.level or 0) then
            return (a.level or 0) > (b.level or 0)
        end
        return CmpCharName(a, b)
    end)
    
    _allCharsRosterCache.sig = rosterSig
    _allCharsRosterCache.list = characters
    local n = #characters
    if n == 0 then
        return characters
    end
    local out = {}
    for i = 1, n do
        out[i] = characters[i]
    end
    return out
end

--- Get rested state from DB for UI rendering.
--- Offline estimate applies only when character logged out in resting area.
---@param charData table
---@param nowTs number|nil
---@return table|nil
function WarbandNexus:GetCharacterRestedState(charData, nowTs)
    if type(charData) ~= "table" then return nil end
    local rested = charData.rested
    local capMultiplier = GetRestedCapMultiplier(charData.raceFile)
    -- Support flat format (restedXP, xpMax, restedUpdatedAt, isResting) when char.rested is missing (e.g. from CaptureLogoutCharacterState)
    if type(rested) ~= "table" then
        local flatRested = tonumber(charData.restedXP)
        local flatMax = tonumber(charData.xpMax)
        if flatRested == nil and flatMax == nil then return nil end
        rested = {
            currentRestedXP = flatRested or 0,
            maxXP = flatMax or 0,
            restedCapXP = (flatMax and flatMax > 0) and math.floor(flatMax * capMultiplier) or 0,
            updatedAt = tonumber(charData.restedUpdatedAt) or tonumber(charData.lastSeen) or 0,
            isRestingArea = charData.isResting == true,
        }
    end

    local baseRestedXP = tonumber(rested.currentRestedXP) or 0
    local maxXP = tonumber(rested.maxXP) or 0
    local restedCapXP = tonumber(rested.restedCapXP) or ((maxXP > 0) and (maxXP * capMultiplier) or 0)
    local updatedAt = tonumber(rested.updatedAt) or tonumber(charData.lastSeen) or 0

    local estimatedRestedXP = baseRestedXP
    if rested.isRestingArea and maxXP > 0 and updatedAt > 0 then
        local currentTime = nowTs or time()
        if currentTime > updatedAt then
            local elapsed = currentTime - updatedAt
            local accelMultiplier = GetRestedAccumulationMultiplier(charData.raceFile)
            local gainPerSecond = (maxXP * RESTED_XP_GAIN_PER_8H * accelMultiplier) / SECONDS_PER_8H
            estimatedRestedXP = estimatedRestedXP + (elapsed * gainPerSecond)
        end
    end

    if restedCapXP > 0 then
        estimatedRestedXP = math.min(estimatedRestedXP, restedCapXP)
    end
    estimatedRestedXP = math.max(0, estimatedRestedXP)

    local restedPercentOfLevel = 0
    if maxXP > 0 then
        restedPercentOfLevel = (estimatedRestedXP / maxXP) * 100
    end

    local restedPercentOfCap = 0
    if restedCapXP > 0 then
        restedPercentOfCap = (estimatedRestedXP / restedCapXP) * 100
    end

    return {
        hasRestedXP = estimatedRestedXP > 0,
        isRestingArea = rested.isRestingArea == true,
        restedXP = math.floor(estimatedRestedXP),
        restedCapXP = math.floor(restedCapXP),
        currentXP = tonumber(rested.currentXP) or 0,
        maxXP = maxXP,
        exhaustionID = rested.exhaustionID,
        restStateName = rested.restStateName,
        restStateFactor = rested.restStateFactor,
        updatedAt = updatedAt,
        restedPercentOfLevel = restedPercentOfLevel,
        restedPercentOfCap = restedPercentOfCap,
    }
end

-- REMOVED: GetCachedCharacters (DB-First pattern - no cache, use GetAllCharacters directly)
-- REMOVED: InvalidateCharacterCache (DB-First pattern - no cache to invalidate)

-- PVE LOADING STATE HELPERS

--- Update PvE loading state and refresh UI.
function WarbandNexus:UpdatePvELoadingState(state)
    if not state then return end
    
    -- Update state fields
    for k, v in pairs(state) do
        ns.PvELoadingState[k] = v
    end
    
    -- Fire event for UI update (keystone + loading overlay; listeners use WN_PVE_UPDATED)
    if self.SendMessage then
        local charKey = (ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey)
            and ns.CharacterService:ResolveSubsidiaryCharacterKey(self, nil)
        self:SendMessage(Constants.EVENTS.PVE_UPDATED, charKey)
    end
end

-- PVE DATA COLLECTION

--- Collect PvE data (deprecated; routes to PvECacheService).
function WarbandNexus:CollectPvEData()
    -- GUARD: Only collect if character is tracked
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return nil
    end
    
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("pve") then
        return nil
    end
    
    -- Phase 2: Route to PvECacheService (preferred)
    if self.UpdatePvEData and self.GetPvEData then
        self:UpdatePvEData()
        local charKey = (ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey)
            and ns.CharacterService:ResolveSubsidiaryCharacterKey(self, nil)
        return self:GetPvEData(charKey)
    end
    
    -- Legacy fallback (Phase 3: will be removed)
    local success, result = pcall(function()
    local pve = {
        greatVault = {},
        lockouts = {},
        mythicPlus = {},
    }
    
    -- ===== GREAT VAULT PROGRESS =====
    if C_WeeklyRewards and C_WeeklyRewards.GetActivities then
        local activities = C_WeeklyRewards.GetActivities()
        if activities then
            for i = 1, #activities do
                local activity = activities[i]
                local activityData = {
                    type = activity.type,
                    index = activity.index,
                    progress = activity.progress,
                    threshold = activity.threshold,
                    level = activity.level,
                }
                
                -- Method 1: Check activity.rewards array (most direct)
                if activity.rewards and #activity.rewards > 0 then
                    local reward = activity.rewards[1]
                    if reward then
                        -- Check for itemDBID to get hyperlink
                        if not activityData.rewardItemLevel and reward.itemDBID and C_WeeklyRewards.GetItemHyperlink then
                            local hyperlink = C_WeeklyRewards.GetItemHyperlink(reward.itemDBID)
                            if hyperlink and GetDetailedItemLevelInfo then
                                local ilvl = GetDetailedItemLevelInfo(hyperlink)
                                if ilvl and ilvl > 0 then
                                    activityData.rewardItemLevel = ilvl
                                end
                            end
                        end
                    end
                end
                
                -- Method 2: Use GetExampleRewardItemHyperlinks(id) - id is activity.id
                if activity.id and C_WeeklyRewards.GetExampleRewardItemHyperlinks then
                    local hyperlink, upgradeHyperlink = C_WeeklyRewards.GetExampleRewardItemHyperlinks(activity.id)
                    
                    -- Get current reward item level from hyperlink
                    if hyperlink and not activityData.rewardItemLevel then
                        if GetDetailedItemLevelInfo then
                            local ilvl = GetDetailedItemLevelInfo(hyperlink)
                            if ilvl and ilvl > 0 then
                                activityData.rewardItemLevel = ilvl
                            end
                        end
                    end
                    
                    -- Get UPGRADE reward item level from upgradeHyperlink
                    if upgradeHyperlink then
                        if GetDetailedItemLevelInfo then
                            local upgradeIlvl = GetDetailedItemLevelInfo(upgradeHyperlink)
                            if upgradeIlvl and upgradeIlvl > 0 then
                                activityData.upgradeItemLevel = upgradeIlvl
                            end
                        end
                    end
                end
                
                -- Determine activity type name
                local activityTypeName = nil
                if Enum and Enum.WeeklyRewardChestThresholdType then
                    if activity.type == Enum.WeeklyRewardChestThresholdType.Activities then
                        activityTypeName = "M+"
                    elseif activity.type == Enum.WeeklyRewardChestThresholdType.World then
                        activityTypeName = "World"
                    elseif activity.type == Enum.WeeklyRewardChestThresholdType.Raid then
                        activityTypeName = "Raid"
                    end
                else
                    if activity.type == 1 then activityTypeName = "M+"
                    elseif activity.type == 6 then activityTypeName = "World"
                    elseif activity.type == 3 then activityTypeName = "Raid"
                    end
                end
                
                local currentLevel = activity.level or 0
                
                -- M+: Use GetNextMythicPlusIncrease
                if activityTypeName == "M+" and C_WeeklyRewards.GetNextMythicPlusIncrease then
                    local hasData, nextLevel, nextIlvl = C_WeeklyRewards.GetNextMythicPlusIncrease(currentLevel)
                    if hasData and nextLevel then
                        activityData.nextLevel = nextLevel
                        activityData.nextLevelIlvl = nextIlvl
                    end
                    -- Get max M+ info (level 10)
                    local hasMax, maxLevel, maxIlvl = C_WeeklyRewards.GetNextMythicPlusIncrease(9)
                    if hasMax then
                        activityData.maxLevel = 10
                        activityData.maxIlvl = maxIlvl
                    end
                end
                
                -- World/Delves: Use GetNextActivitiesIncrease with activity.id as activityTierID
                if activityTypeName == "World" then
                    -- Set next level (current + 1)
                    activityData.nextLevel = currentLevel + 1
                    activityData.maxLevel = 8 -- Tier 8 is max
                    
                    -- Fallback for rewardItemLevel if not obtained from API
                    -- TWW Season 1: Tier 1 = ~584, each tier adds ~3 iLvL
                    if not activityData.rewardItemLevel and currentLevel > 0 then
                        local baseIlvl = 584  -- Tier 1 base item level
                        activityData.rewardItemLevel = baseIlvl + ((currentLevel - 1) * 3)
                    end
                    
                    -- Try API first
                    if C_WeeklyRewards.GetNextActivitiesIncrease and activity.id then
                        local hasData, nextTierID, nextLevel, nextIlvl = C_WeeklyRewards.GetNextActivitiesIncrease(activity.id, currentLevel)
                        if hasData and nextIlvl then
                            activityData.nextLevelIlvl = nextIlvl
                        end
                        -- Get max World info (Tier 8)
                        local hasMax, maxTierID, maxLevel, maxIlvl = C_WeeklyRewards.GetNextActivitiesIncrease(activity.id, 7)
                        if hasMax and maxIlvl then
                            activityData.maxIlvl = maxIlvl
                        end
                    end
                    
                    -- Fallback for next tier: Use upgradeItemLevel from hyperlink
                    if not activityData.nextLevelIlvl and activityData.upgradeItemLevel then
                        activityData.nextLevelIlvl = activityData.upgradeItemLevel
                    end
                    
                    -- Fallback: Calculate nextLevelIlvl from current + 3
                    if not activityData.nextLevelIlvl and activityData.rewardItemLevel then
                        activityData.nextLevelIlvl = activityData.rewardItemLevel + 3
                    end
                    
                    -- Fallback for max tier: Calculate from current + tier difference
                    -- Each Delve tier adds approximately 3 item levels
                    if not activityData.maxIlvl and activityData.rewardItemLevel then
                        local tierDiff = 8 - currentLevel
                        activityData.maxIlvl = activityData.rewardItemLevel + (tierDiff * 3)
                    end
                end
                
                -- Raid: Difficulty progression
                if activityTypeName == "Raid" then
                    local difficultyOrder = { 17, 14, 15, 16 } -- LFR → Normal → Heroic → Mythic
                    for ii = 1, #difficultyOrder do
                        local diff = difficultyOrder[ii]
                        if diff == currentLevel and ii < #difficultyOrder then
                            activityData.nextLevel = difficultyOrder[ii + 1]
                            break
                        end
                    end
                    activityData.maxLevel = 16 -- Mythic
                    
                    -- Get item levels from hyperlinks or use available data
                    if not activityData.nextLevelIlvl and activityData.upgradeItemLevel then
                        activityData.nextLevelIlvl = activityData.upgradeItemLevel
                    end
                    if not activityData.maxIlvl then
                        activityData.maxIlvl = activityData.upgradeItemLevel or activityData.rewardItemLevel
                    end
                end
                
                table.insert(pve.greatVault, activityData)
            end
        end
    end
    
    -- ===== CHECK FOR UNCLAIMED VAULT REWARDS =====
    if ns.WeeklyVaultHasPendingRewards then
        pve.hasUnclaimedRewards = ns.WeeklyVaultHasPendingRewards()
    elseif C_WeeklyRewards and C_WeeklyRewards.HasAvailableRewards then
        -- No AreRewardsForCurrentRewardPeriod gate: loot earned in an earlier reward period is
        -- still in the chest and still claimable, so it must keep counting as unclaimed.
        pve.hasUnclaimedRewards = C_WeeklyRewards.HasAvailableRewards() and true or false
    else
        pve.hasUnclaimedRewards = false
    end
    
    -- ===== RAID/INSTANCE LOCKOUTS =====
    if GetNumSavedInstances then
        local numSaved = GetNumSavedInstances()
        for i = 1, numSaved do
            local instanceName, lockoutID, resetTime, difficultyID, locked, extended, 
                  instanceIDMostSig, isRaid, maxPlayers, difficultyName, numEncounters, 
                  encounterProgress, extendDisabled, instanceID = GetSavedInstanceInfo(i)
            if issecretvalue and issecretvalue(instanceName) then instanceName = nil end
            if issecretvalue and issecretvalue(difficultyName) then difficultyName = nil end
            -- Secret booleans error on a truth test and secret numbers are dropped on save: scrub first.
            lockoutID, resetTime = Utilities:SafeNumber(lockoutID), Utilities:SafeNumber(resetTime)
            difficultyID, maxPlayers = Utilities:SafeNumber(difficultyID), Utilities:SafeNumber(maxPlayers)
            numEncounters, encounterProgress = Utilities:SafeNumber(numEncounters), Utilities:SafeNumber(encounterProgress)
            locked, extended, isRaid = Utilities:SafeBool(locked), Utilities:SafeBool(extended), Utilities:SafeBool(isRaid)
            
            if locked or extended then
                table.insert(pve.lockouts, {
                    name = instanceName,
                    id = lockoutID,
                    reset = resetTime,
                    difficultyID = difficultyID,
                    difficultyName = difficultyName,
                    isRaid = isRaid,
                    maxPlayers = maxPlayers,
                    progress = encounterProgress,
                    total = numEncounters,
                    extended = extended,
                })
            end
        end
    end
    
    -- ===== MYTHIC+ DATA =====
    if C_MythicPlus then
        -- Current keystone: C_MythicPlus (challenge map ID) — NOT bag itemID (legacy bug broke PvE cache).
        if self.ScanMythicKeystone then
            local ks = self:ScanMythicKeystone()
            if ks and ks.level and ks.level > 0 and ks.mapID then
                pve.mythicPlus.keystone = {
                    mapID = ks.mapID,
                    name = ks.dungeonName or "Unknown Dungeon",
                    level = ks.level,
                    lastUpdate = ks.scanTime or time(),
                }
            end
        end
        
        -- Run history this week (include untimed/over-time runs for Great Vault parity)
        if C_MythicPlus.GetRunHistory then
            local includePreviousWeeks = false
            local includeIncomplete = true
            local runs = C_MythicPlus.GetRunHistory(includePreviousWeeks, includeIncomplete)
            if runs then
                pve.mythicPlus.runsThisWeek = #runs
                -- Get highest run level for weekly best
                local bestLevel = 0
                for i = 1, #runs do
                    local run = runs[i]
                    if run.level and run.level > bestLevel then
                        bestLevel = run.level
                    end
                end
                if bestLevel > 0 then
                    pve.mythicPlus.weeklyBest = bestLevel
                end
            else
                pve.mythicPlus.runsThisWeek = 0
            end
        end
        
        -- ===== MYTHIC+ DUNGEON PROGRESS =====
        if C_ChallengeMode then
            pve.mythicPlus.dungeons = {}
            local overallScore = C_ChallengeMode.GetOverallDungeonScore() or 0
            pve.mythicPlus.overallScore = overallScore
            
            -- Get all map scores (returns indexed table with mapChallengeModeID keys)
            local allScores = C_ChallengeMode.GetMapScoreInfo() or {}
            
            -- Create lookup table by mapChallengeModeID
            local scoresByMapID = {}
            for i = 1, #allScores do
                local scoreData = allScores[i]
                if scoreData.mapChallengeModeID then
                    scoresByMapID[scoreData.mapChallengeModeID] = scoreData
                end
            end
            
            local mapTable = C_ChallengeMode.GetMapTable()
            if mapTable then
                for i = 1, #mapTable do
                    local mapID = mapTable[i]
                    local name, id, timeLimit, texture = C_ChallengeMode.GetMapUIInfo(mapID)
                    if name then
                        local bestLevel = 0
                        local bestScore = 0
                        local isCompleted = false
                        
                        -- Lookup score data for this mapID
                        local scoreData = scoresByMapID[mapID]
                        if scoreData then
                            bestLevel = scoreData.level or 0
                            bestScore = scoreData.dungeonScore or 0
                            isCompleted = (scoreData.completedInTime == 1) or false
                        end
                        
                        -- Insert dungeon regardless of completion status
                        table.insert(pve.mythicPlus.dungeons, {
                            mapID = mapID,
                            name = name,
                            texture = texture,
                            bestLevel = bestLevel,
                            score = bestScore,
                            completed = isCompleted,
                        })
                    end
                end
            end
        end
    end
    
    return pve
    end)
    
    if not success then
        return {
            greatVault = {},
            lockouts = {},
            mythicPlus = {},
        }
    end
    
    return result
end

--- Collect PvE data in three staggered stages (vault, M+, lockouts).
function WarbandNexus:CollectPvEDataStaggered(charKey)
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("pve") then
        return
    end
    -- GUARD: untracked characters are Characters-tab only. Without this, re-enabling the PvE
    -- module while logged into an untracked character ran the full staged scan and persisted
    -- vault activities / M+ keystones / lockouts through ImportLegacyPvEData, which has no gate
    -- of its own -- bypassing the tracked-gate on UpdatePvEData and SyncVaultDataFromScanner.
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return
    end

    -- Reset cancelled flag
    ns.PvELoadingState.cancelled = false
    
    -- Initialize partial data structure
    local pve = {
        greatVault = {},
        lockouts = {},
        mythicPlus = {},
        hasUnclaimedRewards = false,
    }
    
    -- Update loading state
    self:UpdatePvELoadingState({
        isLoading = true,
        attempts = 1,
        loadingProgress = 0,
        lastAttempt = time(),
        currentStage = (ns.L and ns.L["PVE_PREPARING"]) or "Preparing",
    })
    
    -- Stage 1: Great Vault (most important, show first)
    C_Timer.After(3, function()
        if ns.PvELoadingState.cancelled then return end
        
        self:UpdatePvELoadingState({
            currentStage = (ns.L and ns.L["PVE_GREAT_VAULT"]) or "Great Vault",
            loadingProgress = 10,
        })
        
        -- Collect Great Vault data
        if C_WeeklyRewards and C_WeeklyRewards.GetActivities then
            local activities = C_WeeklyRewards.GetActivities()
            if activities then
                for i = 1, #activities do
                    local activity = activities[i]
                    local activityData = {
                        type = activity.type,
                        index = activity.index,
                        progress = activity.progress,
                        threshold = activity.threshold,
                        level = activity.level,
                    }
                    
                    table.insert(pve.greatVault, activityData)
                end
            end
        end
        
        if ns.WeeklyVaultHasPendingRewards then
            pve.hasUnclaimedRewards = ns.WeeklyVaultHasPendingRewards()
        elseif C_WeeklyRewards and C_WeeklyRewards.HasAvailableRewards then
            -- No AreRewardsForCurrentRewardPeriod gate: loot earned in an earlier reward period is
            -- still in the chest and still claimable, so it must keep counting as unclaimed.
            pve.hasUnclaimedRewards = C_WeeklyRewards.HasAvailableRewards() and true or false
        end
        
        -- Update progress
        self:UpdatePvELoadingState({loadingProgress = 33})
        self:UpdatePvEDataV2(charKey, pve) -- Partial update
    end)
    
    -- Stage 2: M+ Scores (medium priority)
    C_Timer.After(5, function()
        if ns.PvELoadingState.cancelled then return end
        
        self:UpdatePvELoadingState({
            currentStage = (ns.L and ns.L["PVE_MYTHIC_SCORES"]) or "Mythic+ Scores",
            loadingProgress = 40,
        })
        
        -- Collect M+ data
        if C_ChallengeMode then
            pve.mythicPlus.dungeons = {}
            local overallScore = C_ChallengeMode.GetOverallDungeonScore() or 0
            pve.mythicPlus.overallScore = overallScore
            
            -- Get map scores
            local allScores = C_ChallengeMode.GetMapScoreInfo() or {}
            local scoresByMapID = {}
            for i = 1, #allScores do
                local scoreData = allScores[i]
                if scoreData.mapChallengeModeID then
                    scoresByMapID[scoreData.mapChallengeModeID] = scoreData
                end
            end
            
            -- Get dungeon details
            local mapTable = C_ChallengeMode.GetMapTable()
            if mapTable then
                for i = 1, #mapTable do
                    local mapID = mapTable[i]
                    local name, id, timeLimit, texture = C_ChallengeMode.GetMapUIInfo(mapID)
                    if name then
                        local scoreData = scoresByMapID[mapID]
                        table.insert(pve.mythicPlus.dungeons, {
                            mapID = mapID,
                            name = name,
                            texture = texture,
                            bestLevel = scoreData and scoreData.level or 0,
                            score = scoreData and scoreData.dungeonScore or 0,
                        })
                    end
                end
            end
        end
        
        -- Update progress
        self:UpdatePvELoadingState({loadingProgress = 66})
        self:UpdatePvEDataV2(charKey, pve) -- Partial update
    end)
    
    -- Stage 3: Lockouts (low priority)
    C_Timer.After(7, function()
        if ns.PvELoadingState.cancelled then return end
        
        self:UpdatePvELoadingState({
            currentStage = (ns.L and ns.L["PVE_RAID_LOCKOUTS"]) or "Raid Lockouts",
            loadingProgress = 80,
        })
        
        -- Collect lockouts (raids + dungeons; matches PvECacheService.UpdateRaidLockouts)
        if GetNumSavedInstances then
            local numSaved = GetNumSavedInstances()
            for i = 1, numSaved do
                local name, id, reset, difficulty, locked, extended, instanceIDMostSig, isRaid, maxPlayers, difficultyName, numEncounters, encounterProgress = GetSavedInstanceInfo(i)
                if issecretvalue and issecretvalue(name) then name = nil end
                if issecretvalue and issecretvalue(difficultyName) then difficultyName = nil end
                id, reset, difficulty = Utilities:SafeNumber(id), Utilities:SafeNumber(reset), Utilities:SafeNumber(difficulty)
                numEncounters, encounterProgress = Utilities:SafeNumber(numEncounters), Utilities:SafeNumber(encounterProgress)
                locked, extended, isRaid = Utilities:SafeBool(locked), Utilities:SafeBool(extended), Utilities:SafeBool(isRaid)
                if name and locked then
                    table.insert(pve.lockouts, {
                        name = name,
                        id = id,
                        reset = reset,
                        difficulty = difficulty,
                        difficultyName = difficultyName,
                        progress = encounterProgress or 0,
                        total = numEncounters or 0,
                        extended = extended,
                        isRaid = (isRaid == true),
                    })
                end
            end
        end
        
        -- Final update - complete!
        self:UpdatePvELoadingState({
            loadingProgress = 100,
            isLoading = false,
            attempts = 0,
            currentStage = nil,
        })
        self:UpdatePvEDataV2(charKey, pve) -- Final update
    end)
end


-- CURRENCY DATA

--[[
    Update currency data for current character
    DEPRECATED: Now handled by CurrencyCacheService (Direct DB architecture)
    This function is kept for backward compatibility but redirects to new system
]]
function WarbandNexus:UpdateCurrencyData()
    -- GUARD: Only update currency if character is tracked
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return
    end
    
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("currencies") then
        return
    end
    
    -- DEPRECATED: Redirect to new CurrencyCacheService
    -- Currency data is now managed by CurrencyCacheService via Direct DB
    -- No need to collect or write data here anymore
    
    if self.ScanCurrencies then
        -- Trigger scan via new system
        self:ScanCurrencies()
    end
    
    return
end


-- V2: PVE DATA STORAGE (Global with Metadata Separation)

--- Update PvE data (deprecated; routes to PvECacheService).
function WarbandNexus:UpdatePvEDataV2(charKey, pveData)
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("pve") then
        return
    end
    
    -- Phase 2: Route to PvECacheService
    if self.ImportLegacyPvEData then
        -- When called with explicit charKey + pveData (migration, event handler),
        -- import data for THAT specific character — do NOT collect fresh API data
        -- for the current character (which would ignore the passed charKey).
        if charKey and pveData then
            self:ImportLegacyPvEData(charKey, pveData)
        elseif self.UpdatePvEData then
            -- No data passed: collect fresh from WoW API for current character
            self:UpdatePvEData()
        end
        return
    end
    
    -- PvECacheService not loaded yet (should not happen after full init)
    if ns.DebugPrint then
        ns.DebugPrint("|cffff8000[DataService]|r UpdatePvEDataV2: ImportLegacyPvEData unavailable")
    end
end

--- Get PvE data for a character (deprecated; routes to PvECacheService).
function WarbandNexus:GetPvEDataV2(charKey)
    if self.GetPvEData then
        return self:GetPvEData(charKey)
    end
    return nil
end

-- V2: PERSONAL BANK STORAGE (Global with Compression)

--- Update personal bank (deprecated; prefer ItemsCacheService:SaveItemsCompressed).
function WarbandNexus:UpdatePersonalBankV2(charKey, bankData)
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("items") then
        return
    end
    
    if not charKey then return end
    
    -- Initialize global structure
    self.db.global.personalBanks = self.db.global.personalBanks or {}
    
    if not bankData or not next(bankData) then
        -- No bank data, clear any existing
        self.db.global.personalBanks[charKey] = nil
        return
    end
    
    -- Try to compress the bank data
    local compressed = self:CompressTable(bankData)
    
    if compressed and type(compressed) == "string" then
        -- Store compressed data
        self.db.global.personalBanks[charKey] = {
            compressed = true,
            data = compressed,
            lastUpdate = time(),
        }
    else
        -- Fallback: store uncompressed
        self.db.global.personalBanks[charKey] = {
            compressed = false,
            data = bankData,
            lastUpdate = time(),
        }
    end
    
    self.db.global.personalBanksLastUpdate = time()
    
end

-- NOTE: the GetPersonalBankV2 / UpdateWarbandBankV2 / GetWarbandBankV2 redirect
-- wrappers were removed (zero callers). ItemsCacheService owns item storage;
-- warbandBankV2 is deprecated and purged by DatabaseCleanup.

-- DATA VALIDATION & CLEANUP

--- Remove explicit untracked roster rows past daysThreshold (default 90); returns count removed.
function WarbandNexus:CleanupStaleCharacters(daysThreshold)
    daysThreshold = daysThreshold or 90
    local currentTime = time()
    local threshold = daysThreshold * 24 * 60 * 60 -- Convert to seconds
    local removed = 0
    
    if not self.db.global.characters then
        return 0
    end
    
    -- One row per character first: judging a GUID row and its Name-Realm copy apart pruned one and
    -- left the other to resurface (now with no lastSeen, so never stale again).
    if self.CollapseCharacterRosterDuplicates then self:CollapseCharacterRosterDuplicates() end

    -- Collect first: PurgeCharacterRow walks the roster for aliases while removing a row.
    local stale = {}
    for key, char in pairs(self.db.global.characters) do
        if self:IsCharacterEligibleForStaleRemoval(char, threshold, currentTime) then
            stale[#stale + 1] = key
        end
    end
    local CS = ns.CharacterService
    for i = 1, #stale do
        -- Full purge (subsidiary tables, aliases, plans, guild bank); dropping only the row left
        -- its PvP / weekly stamps / plans behind for good (2026-10-22).
        if CS and CS.PurgeCharacterRow then
            CS:PurgeCharacterRow(self, stale[i])
        else
            self.db.global.characters[stale[i]] = nil
        end
        removed = removed + 1
    end

    if removed > 0 then
        self:InvalidateGetAllCharactersCache()
        if self.SendMessage then
            self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, { dataType = "rosterPrune", removed = removed })
        end
    end
    
    return removed
end

-- BANK ITEMS HELPERS FOR ITEMS TAB

-- WarbandNexus:HasWeeklyResetOccurred lives in ResetService.lua (loads earlier in the TOC). This file
-- used to redefine it with its own fallback, overriding the single source (2026-10-22).

--- Query current character's Mythic Keystone via C_MythicPlus API.
function WarbandNexus:ScanMythicKeystone()
    -- No keystones on this client (Forever): GetOwnedKeystoneLevel is always nil.
    if self.SupportsFeature and not self:SupportsFeature("mythicPlus") then return end
    -- GUARD: Only scan if character is tracked
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return nil
    end
    
    -- C_MythicPlus API: server-side cached, zero-cost query
    if not C_MythicPlus then return nil end
    
    local mapID = C_MythicPlus.GetOwnedKeystoneChallengeMapID()
    local keystoneLevel = C_MythicPlus.GetOwnedKeystoneLevel()
    if issecretvalue and issecretvalue(mapID) then mapID = nil end
    if issecretvalue and issecretvalue(keystoneLevel) then keystoneLevel = nil end
    local levelNum = keystoneLevel and tonumber(keystoneLevel) or nil
    local mapNum = mapID and tonumber(mapID) or nil

    if not mapNum or not levelNum or levelNum <= 0 then
        return nil -- No keystone owned
    end
    
    local mapName = C_ChallengeMode and C_ChallengeMode.GetMapUIInfo(mapNum)
    if issecretvalue and issecretvalue(mapName) then
        mapName = nil
    end

    return {
        level = levelNum,
        dungeonID = mapNum,
        dungeonName = mapName or "Unknown Dungeon",
        mapID = mapNum,
        scanTime = time()
    }
end

--- Resolve itemStorage read key (must match ItemsCacheService writes).
local function ResolveItemStorageReadKeyForData(addon)
    if addon.ResolveItemStorageReadKey then
        return addon:ResolveItemStorageReadKey()
    end
    local CS = ns.CharacterService
    if CS and CS.ResolveSubsidiaryCharacterKey then
        local k = CS:ResolveSubsidiaryCharacterKey(addon, nil)
        if k and k ~= "" then return k end
    end
    if CS and CS.ResolveCharactersTableKey then
        return CS:ResolveCharactersTableKey(addon)
    end
    if ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        return ns.Utilities:GetCharacterStorageKey(addon)
    end
    return nil
end

--- Get inventory items only (logged-in character bags 0-5).
function WarbandNexus:GetInventoryItems()
    local items = {}
    
    local charKey = ResolveItemStorageReadKeyForData(self)
    
    -- Use ItemsCacheService (new unified storage)
    if not self.GetItemsData then
        return items  -- ItemsCacheService not loaded yet
    end
    
    local itemsData = self:GetItemsData(charKey)
    if not itemsData then
        return items
    end
    
    -- Add ONLY inventory bags items (bags field)
    if itemsData.bags then
        for i = 1, #itemsData.bags do
            local item = itemsData.bags[i]
            if item.itemID then
                item.bagIndex = item.actualBagID or item.bagID
                item.slotID = item.slotIndex
                item.source = "inventory"
                table.insert(items, item)
            end
        end
    end
    
    return items
end

--- Get personal bank items only (logged-in character).
function WarbandNexus:GetBankItems()
    local items = {}
    
    local charKey = ResolveItemStorageReadKeyForData(self)
    
    -- Use ItemsCacheService (new unified storage)
    if not self.GetItemsData then
        return items  -- ItemsCacheService not loaded yet
    end
    
    local itemsData = self:GetItemsData(charKey)
    if not itemsData then
        return items
    end

    local bankRows = itemsData.bank
    if (not bankRows or #bankRows == 0) and self.GetItemStorageOccupiedSlotTally then
        local tallySlots = self:GetItemStorageOccupiedSlotTally(charKey, "bank", false)
        if tallySlots and tallySlots > 0 and self.InvalidateItemsDataCache then
            self:InvalidateItemsDataCache(charKey)
            itemsData = self:GetItemsData(charKey)
            bankRows = itemsData and itemsData.bank
        end
    end
    
    -- Add ONLY bank items (bank field)
    if bankRows then
        for i = 1, #bankRows do
            local item = bankRows[i]
            if item.itemID then
                item.bagIndex = item.actualBagID or item.bagID
                item.slotID = item.slotIndex
                item.source = "personal_bank"
                table.insert(items, item)
            end
        end
    end
    
    return items
end

-- Bag/bank scanning lives in ItemsCacheService; DataService retains personal-bank helpers below.

-- Local references for performance
local wipe = wipe
local pairs = pairs
local tinsert = table.insert
local time = time

-- NOTE: WarbandNexus:ScanWarbandBank() lives in Modules/ItemsCacheService.lua.
-- A legacy implementation previously existed here but was always overridden by
-- the ItemsCacheService version (which loads later per WarbandNexus.toc order).
-- Removed 2026-04 as dead code. See Core.lua delegate table for the canonical reference.

--- Scan personal bank; optional specificBagIDs limits which bags are read.
function WarbandNexus:ScanPersonalBank(specificBagIDs)
    -- GUARD: Only scan if character is tracked
    if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(self) then
        return false
    end
    
    -- Check if module is enabled
    if not ns.Utilities:IsModuleEnabled("items") then
        return false
    end
    
    -- Initialize structure
    if not self.db.char.personalBank then
        self.db.char.personalBank = { items = {}, lastScan = 0 }
    end
    if not self.db.char.personalBank.items then
        self.db.char.personalBank.items = {}
    end
    
    -- Determine which bags to scan
    local bagsToScan
    local isFullScan = (specificBagIDs == nil)
    
    if isFullScan then
        -- Full scan: Verify bank is accessible
        local mainBankSlots = C_Container.GetContainerNumSlots(Enum.BagIndex.Bank or -1) or 0
        if mainBankSlots == 0 and not self.bankIsOpen then
            return false
        end
        
        -- Clear cache on full scan
        wipe(self.db.char.personalBank.items)
        bagsToScan = ns.PERSONAL_BANK_BAGS -- All personal bank bags
    else
        -- Incremental scan: Only specified bags
        bagsToScan = specificBagIDs
    end
    
    local totalItems = 0
    local totalSlots = 0
    local usedSlots = 0
    
    -- Scan specified bags
    for i = 1, #bagsToScan do
        local bagID = bagsToScan[i]
        -- Find bagIndex from bagID
        local bagIndex = nil
        for j = 1, #ns.PERSONAL_BANK_BAGS do
            local pbBagID = ns.PERSONAL_BANK_BAGS[j]
            if pbBagID == bagID then
                bagIndex = j
                break
            end
        end
        
        -- SKIP IGNORED BAGS (Settings UI integration)
        local shouldSkip = false
        if self.db.profile.ignoredPersonalBankBags and self.db.profile.ignoredPersonalBankBags[bagID] then
            shouldSkip = true
        end
        
        if not shouldSkip and bagIndex then
            -- Initialize bag if needed
            if not self.db.char.personalBank.items[bagIndex] then
                self.db.char.personalBank.items[bagIndex] = {}
            else
                -- Clear this bag's data (incremental update)
                wipe(self.db.char.personalBank.items[bagIndex])
            end
            
            local numSlots = C_Container.GetContainerNumSlots(bagID) or 0
            totalSlots = totalSlots + numSlots

            for slotID = 1, numSlots do
                local itemInfo = C_Container.GetContainerItemInfo(bagID, slotID)
                
                if itemInfo and itemInfo.itemID then
                    usedSlots = usedSlots + 1
                    totalItems = totalItems + (itemInfo.stackCount or 1)
                    
                    -- Get extended item info
                    local itemName, _, itemQuality, itemLevel, _, itemType, itemSubType,
                          _, _, itemTexture, _, classID, subclassID = C_Item.GetItemInfo(itemInfo.itemID)
                    
                    -- Special handling for Battle Pets (classID 17)
                    local displayName = itemName
                    local displayIcon = itemInfo.iconFileID or itemTexture
                    
                    if classID == 17 and itemInfo.hyperlink then
                        local hp = itemInfo.hyperlink
                        if type(hp) == "string" and not (issecretvalue and issecretvalue(hp)) then
                            local petName = hp:match("%[(.-)%]")
                            if petName and petName ~= "" and petName ~= "Pet Cage" then
                                displayName = petName
                            end
                            local speciesID = tonumber(hp:match("|Hbattlepet:(%d+):"))
                            if speciesID and C_PetJournal then
                                local _, petIcon = C_PetJournal.GetPetInfoBySpeciesID(speciesID)
                                if petIcon then
                                    displayIcon = petIcon
                                end
                            end
                        end
                    end
                    
                    local slotEntry = {
                        itemID = itemInfo.itemID,
                        itemLink = itemInfo.hyperlink,
                        stackCount = itemInfo.stackCount or 1,
                        quality = itemInfo.quality or itemQuality or 0,
                        iconFileID = displayIcon,
                        name = displayName,
                        itemLevel = itemLevel,
                        itemType = itemType,
                        itemSubType = itemSubType,
                        classID = classID,
                        subclassID = subclassID,
                        actualBagID = bagID, -- Store for item movement tracking
                    }
                    self.db.char.personalBank.items[bagIndex][slotID] = slotEntry
                    -- Cold cache: refill async so nil name/classID doesn't persist until
                    -- the next bank visit (also recovers the skipped battle-pet branch).
                    if not itemName and self.QueuePersonalBankItemRefill then
                        self:QueuePersonalBankItemRefill(slotEntry, itemInfo.itemID)
                    end
                end
            end
        end  -- End shouldSkip check
    end  -- End bag loop
    
    -- Update metadata (only on full scan)
    if isFullScan then
        self.db.char.personalBank.lastScan = time()
        self.db.char.personalBank.totalSlots = totalSlots
        self.db.char.personalBank.usedSlots = usedSlots
        -- Persist to itemStorage only (no full character save from bank scan path).
        -- Resolve the same GUID-preferred key ItemsCacheService writes under; the legacy
        -- Name-Realm derivation parked a second bank blob the UI never read.
        local key = (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(self))
            or (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self))
        if key and self.SaveItemsCompressed then
            local arr = tableToItemArrayForStorage(self.db.char.personalBank and self.db.char.personalBank.items)
            if arr then self:SaveItemsCompressed(key, "bank", arr) end
        end
    end
    
    -- Fire event for UI refresh
    if self.SendMessage then
        self:SendMessage(E.BAGS_UPDATED)
    end

    return true
end

--- Cold item cache during a bank scan stores nil name/classID (and skips the battle-pet
--- branch). Refill the stored slot entry once item data loads, re-persist the compressed
--- itemStorage snapshot the UI reads, and emit one coalesced BAGS_UPDATED.
function WarbandNexus:QueuePersonalBankItemRefill(entry, itemID)
    if not Item or not Item.CreateFromItemID then return end
    local okItem, item = pcall(Item.CreateFromItemID, Item, itemID)
    if not okItem or not item or (item.IsItemEmpty and item:IsItemEmpty()) then return end
    item:ContinueOnItemLoad(function()
        local ok, itemName, _, itemQuality, itemLevel, _, itemType, itemSubType,
            _, _, itemTexture, _, classID, subclassID = pcall(C_Item.GetItemInfo, itemID)
        if not ok or not itemName then return end
        if issecretvalue and issecretvalue(itemName) then return end
        entry.name = itemName
        entry.itemLevel = itemLevel or entry.itemLevel
        entry.itemType = itemType or entry.itemType
        entry.itemSubType = itemSubType or entry.itemSubType
        entry.classID = classID or entry.classID
        entry.subclassID = subclassID or entry.subclassID
        if entry.quality == nil or entry.quality == 0 then
            entry.quality = itemQuality or entry.quality or 0
        end
        if not entry.iconFileID then entry.iconFileID = itemTexture end
        -- Battle pets (classID 17): the scan skipped pet-name/icon extraction while
        -- classID was unknown — recover it from the stored hyperlink.
        if classID == 17 then
            local hp = entry.itemLink
            if type(hp) == "string" and not (issecretvalue and issecretvalue(hp)) then
                local petName = hp:match("%[(.-)%]")
                if petName and petName ~= "" and petName ~= "Pet Cage" then
                    entry.name = petName
                end
                local speciesID = tonumber(hp:match("|Hbattlepet:(%d+):"))
                if speciesID and C_PetJournal and C_PetJournal.GetPetInfoBySpeciesID then
                    local okPet, _, petIcon = pcall(C_PetJournal.GetPetInfoBySpeciesID, speciesID)
                    if okPet and petIcon then entry.iconFileID = petIcon end
                end
            end
        end
        if self._personalBankRefillEmitQueued then return end
        self._personalBankRefillEmitQueued = true
        C_Timer.After(0.35, function()
            self._personalBankRefillEmitQueued = nil
            -- Re-persist the corrected snapshot (UI reads itemStorage, not db.char directly).
            local key = (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
                    and ns.CharacterService:ResolveCharactersTableKey(self))
                or (ns.Utilities and ns.Utilities.GetCharacterStorageKey
                    and ns.Utilities:GetCharacterStorageKey(self))
            if key and self.SaveItemsCompressed and self.db and self.db.char then
                local arr = tableToItemArrayForStorage(self.db.char.personalBank and self.db.char.personalBank.items)
                if arr then self:SaveItemsCompressed(key, "bank", arr) end
            end
            if self.SendMessage then
                self:SendMessage(E.BAGS_UPDATED)
            end
        end)
    end)
end

--- Flat list of Warband Bank items; optional groupByCategory buckets by category.
function WarbandNexus:GetWarbandBankItems(groupByCategory)
    local items = {}
    
    -- Use ItemsCacheService (new unified storage)
    if not self.GetWarbandBankData then
        return items  -- ItemsCacheService not loaded yet
    end
    
    local warbandData = self:GetWarbandBankData()
    if not warbandData or not warbandData.items then
        return items
    end
    
    -- ItemsCacheService returns: { items = {}, lastUpdate = 0 }
    -- Add source metadata for UI
    for i = 1, #warbandData.items do
        local item = warbandData.items[i]
        if item.itemID then
            item.tabIndex = item.tabIndex
            item.slotID = item.slotIndex
            item.source = "warband"
            table.insert(items, item)
        end
    end
    
    -- Sort by quality (highest first), then name. Names resolve once per item, not per comparison
    -- (the hyperlink fallback is a string match).
    local sortName = {}
    for i = 1, #items do
        local it = items[i]
        local nm = it.name
        if not nm and it.link and type(it.link) == "string" and not (issecretvalue and issecretvalue(it.link)) then
            nm = it.link:match("%[(.-)%]")
        end
        sortName[it] = nm or ""
    end
    table.sort(items, function(a, b)
        if (a.quality or 0) ~= (b.quality or 0) then
            return (a.quality or 0) > (b.quality or 0)
        end
        return sortName[a] < sortName[b]
    end)
    
    if groupByCategory then
        return self:GroupItemsByCategory(items)
    end
    
    return items
end

--- Get bank statistics (warband, personal, guild). Always returns initialized numeric fields.
function WarbandNexus:GetBankStatistics()
    -- Initialize with safe defaults (never return nil fields)
    local stats = {
        warband = {
            totalSlots = 0,
            usedSlots = 0,
            freeSlots = 0,
            itemCount = 0,
            gold = 0,
            lastScan = 0,
        },
        personal = {
            totalSlots = 0,
            usedSlots = 0,
            freeSlots = 0,
            itemCount = 0,
            lastScan = 0,
        },
        guild = {
            totalSlots = 0,
            usedSlots = 0,
            freeSlots = 0,
            itemCount = 0,
            lastScan = 0,
        },
    }
    
    -- ===== WARBAND BANK (from new ItemsCacheService compressed storage) =====
    local wbSlots, wbStacks, wbLast = 0, 0, 0
    if self.GetWarbandBankOccupiedSlotTally then
        wbSlots, wbStacks, wbLast = self:GetWarbandBankOccupiedSlotTally()
    else
        local warbandData = self.GetWarbandBankData and self:GetWarbandBankData()
        if warbandData and warbandData.items and #warbandData.items > 0 then
            wbSlots = #warbandData.items
            for i = 1, wbSlots do
                local item = warbandData.items[i]
                wbStacks = wbStacks + (item.stackCount or 1)
            end
            wbLast = warbandData.lastUpdate or 0
        end
    end
    stats.warband.usedSlots = wbSlots
    stats.warband.itemCount = wbStacks
    stats.warband.lastScan = wbLast
    -- Live API for total warband bank slots (works even when bank is closed in TWW)
    local WARBAND_BAGS = ns.WARBAND_BAGS or {13, 14, 15, 16, 17}
    for i = 1, #WARBAND_BAGS do
        local bagID = WARBAND_BAGS[i]
        stats.warband.totalSlots = stats.warband.totalSlots + (C_Container.GetContainerNumSlots(bagID) or 0)
    end
    -- If API returned 0 (no purchased tabs), use stored item count as minimum
    if stats.warband.totalSlots == 0 and stats.warband.usedSlots > 0 then
        stats.warband.totalSlots = stats.warband.usedSlots
    end
    if stats.warband.totalSlots < stats.warband.usedSlots then
        stats.warband.totalSlots = stats.warband.usedSlots
    end
    stats.warband.freeSlots = math.max(0, stats.warband.totalSlots - stats.warband.usedSlots)
    
    -- ===== PERSONAL STORAGE (all tracked characters — matches Items > Warband tree) =====
    if self.SumTrackedPersonalStorageSlotTally then
        local stackTotal, usedSlots, lastScan = self:SumTrackedPersonalStorageSlotTally(false)
        stats.personal.itemCount = stackTotal or 0
        stats.personal.usedSlots = usedSlots or 0
        stats.personal.lastScan = lastScan or 0
    else
        local charKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
            and ns.CharacterService:ResolveCharactersTableKey(self)
        if not charKey and ns.Utilities.GetCharacterStorageKey then
            charKey = ns.Utilities:GetCharacterStorageKey(self)
        end
        local itemsData = self.GetItemsData and charKey and self:GetItemsData(charKey)
        if itemsData then
            local bagSlots = itemsData.bags and #itemsData.bags or 0
            local bankSlots = itemsData.bank and #itemsData.bank or 0
            stats.personal.usedSlots = bagSlots + bankSlots
            
            local _bags = itemsData.bags or {}
            for i = 1, #_bags do
                local item = _bags[i]
                stats.personal.itemCount = stats.personal.itemCount + (item.stackCount or 1)
            end
            local _bank = itemsData.bank or {}
            for i = 1, #_bank do
                local item = _bank[i]
                stats.personal.itemCount = stats.personal.itemCount + (item.stackCount or 1)
            end
            
            stats.personal.lastScan = math.max(itemsData.bagsLastUpdate or 0, itemsData.bankLastUpdate or 0)
        end
    end
    if self.SumTrackedPersonalStorageCapacity then
        stats.personal.totalSlots = self:SumTrackedPersonalStorageCapacity()
    else
        local INVENTORY_BAGS = ns.INVENTORY_BAGS or {0, 1, 2, 3, 4, 5}
        local BANK_BAGS = ns.PERSONAL_BANK_BAGS or {-1, 6, 7, 8, 9, 10, 11}
        for i = 1, #INVENTORY_BAGS do
            local bagID = INVENTORY_BAGS[i]
            stats.personal.totalSlots = stats.personal.totalSlots + (C_Container.GetContainerNumSlots(bagID) or 0)
        end
        for i = 1, #BANK_BAGS do
            local bagID = BANK_BAGS[i]
            stats.personal.totalSlots = stats.personal.totalSlots + (C_Container.GetContainerNumSlots(bagID) or 0)
        end
    end
    if stats.personal.totalSlots == 0 and stats.personal.usedSlots > 0 then
        stats.personal.totalSlots = stats.personal.usedSlots
    end
    if stats.personal.totalSlots < stats.personal.usedSlots then
        stats.personal.totalSlots = stats.personal.usedSlots
    end
    stats.personal.freeSlots = math.max(0, stats.personal.totalSlots - stats.personal.usedSlots)
    
    -- ===== GUILD BANK (legacy format - scanned when guild bank is opened) =====
    local guildName = GetGuildInfo("player")
    if issecretvalue and issecretvalue(guildName) then guildName = nil end
    local guildData = nil
    if guildName and self.db.global.guildBank and self.db.global.guildBank[guildName] then
        guildData = self.db.global.guildBank[guildName]
    elseif self.GetGuildBankCacheAggregateStats then
        local agg = self:GetGuildBankCacheAggregateStats()
        if agg and (agg.lastScan or 0) > 0 then
            stats.guild.totalSlots = agg.totalSlots or 0
            stats.guild.usedSlots = agg.usedSlots or 0
            stats.guild.freeSlots = stats.guild.totalSlots - stats.guild.usedSlots
            stats.guild.lastScan = agg.lastScan or 0
            stats.guild.itemCount = agg.itemCount or 0
            return stats
        end
    end
    if guildData then
        stats.guild.totalSlots = guildData.totalSlots or 0
        stats.guild.usedSlots = guildData.usedSlots or 0
        stats.guild.freeSlots = stats.guild.totalSlots - stats.guild.usedSlots
        stats.guild.lastScan = guildData.lastScan or 0
        
        -- Count items from all tabs
        for _, tabData in pairs(guildData.tabs or {}) do
            for _, itemData in pairs(tabData.items or {}) do
                stats.guild.itemCount = stats.guild.itemCount + (itemData.stackCount or 1)
            end
        end
    end
    
    return stats
end

-- DataService.lua loaded successfully (Refactored 2026-01-27)
if WarbandNexus then
    WarbandNexus._dataServiceLoaded = true
    WarbandNexus._dataServiceVersion = "1.0.0"
end