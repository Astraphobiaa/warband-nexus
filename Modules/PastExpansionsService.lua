--[[
    PastExpansionsService: stores each character's progress in past-expansion systems (Retail Legacy tab).

    API (PastExpansionsReaders) -> DB (this file) -> WN_CHARACTER_UPDATED -> PastExpansionsViewModel -> UI.

    Stored on the character row, so offline characters render from SavedVariables:
        pastExpansions = {
            scannedAt = time,      -- login reads are finished; a missing value now means "does not have it"
            covenant = { active = covenantID, renown = { [covenantID] = n }, renownMax = { [covenantID] = n },
                         soulbind = soulbindID, soulbinds = { [covenantID] = { [soulbindID] = unlocked } },
                         sanctum = { [covenantID] = { [featureType] = { done = n, max = n,
                             research = { { name, endAt } } } } } },
            noCovenant = true,     -- the client answered that there is none
            conduits = n, cypher = n, cypherMax = n,
            garrison = { [garrisonType] = { level = n, missions = { { id, name, endAt } }, followers = n,
                         followerCap = n, orders = { { name, ready, total, startAt, duration } },
                         tree = { done = n, max = n }, research = { { name, endAt } } } },
            heart = n, essences = n, essencesMax = n,
            artifacts = { [itemID] = { itemID, name, icon, rank } },
        }

    An unreadable value never replaces a stored one. Right after login the lists read empty
    until the server answers: work orders are read only after that answer, and an empty mission list replaces a
    stored one only after a mission event, or after that answer when the landing page lists no mission either.
    Untracked characters keep no data.
]]
local _, ns = ...
local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local R = assert(ns.PastExpansionsReaders, "PastExpansionsService: load Modules/PastExpansionsReaders.lua first")
local type, pairs = type, pairs

local M = {}
ns.PastExpansionsService = M
local PastExpansionsEvents = {}

local MODULE_KEY = "pastExpansions"
local SCAN_DELAY = 1
local LOGIN_RESCAN_DELAYS = { 6, 20 }   -- after the first scan; the last one marks the row as scanned
local COVENANT_SETTLE = 3               -- GetRenownLevel can still answer for the old covenant after a switch
local MAIN_HAND_SLOT = 16

local pending, timerQueued = {}, false
local confirmedMissions = {}      -- [garrisonType] = a mission event arrived this session
local ordersAnswered = false      -- the server answered a work order request this session
local covenantSettleToken = 0
local covenantHeld = false

local function IsEnabled()
    local U = ns.Utilities
    return not (U and U.IsModuleEnabled) or U:IsModuleEnabled(MODULE_KEY)
end

local function CopyDeep(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, sub in pairs(v) do out[k] = CopyDeep(sub) end
    return out
end

local function SameDeep(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not SameDeep(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- Merging a read into the stored row

local function StoreCovenant(data)
    local read = R.Covenant()
    if read then
        local c = data.covenant or {}
        data.covenant = c
        c.renown, c.renownMax = c.renown or {}, c.renownMax or {}
        c.soulbinds, c.sanctum = c.soulbinds or {}, c.sanctum or {}
        if c.active ~= read.id then c.soulbind = nil end
        c.active = read.id
        c.renown[read.id] = read.renown or c.renown[read.id]
        c.renownMax[read.id] = read.renownMax or c.renownMax[read.id]
        for id, other in pairs(read.otherRenown) do
            c.renown[id], c.renownMax[id] = other.level, other.max or c.renownMax[id]
        end
        c.soulbind = read.soulbind or c.soulbind
        local binds = c.soulbinds[read.id] or {}
        c.soulbinds[read.id] = binds
        for id, unlocked in pairs(read.soulbinds) do
            -- Soulbinds are never lost: a late "locked" is a read before the data arrived.
            binds[id] = unlocked or binds[id] or false
        end
        c.sanctum[read.id] = read.sanctum or c.sanctum[read.id]
    end
    data.conduits = R.ConduitCount() or data.conduits
    local cypher, cypherMax = R.Cypher()
    if cypher then data.cypher, data.cypherMax = cypher, cypherMax or data.cypherMax end
end

--- The new list, unless it is empty and nothing confirms that.
local function PickMissions(stored, garrisonType)
    local read = R.Missions(garrisonType)
    if not read then return stored end
    if #read > 0 or not stored or confirmedMissions[garrisonType] then return read end
    return ordersAnswered and R.HasNoMissions(garrisonType) and read or stored
end

local function StoreGarrison(data)
    for i = 1, #R.GARRISON_TYPES do
        local garrisonType = R.GARRISON_TYPES[i]
        if R.HasGarrison(garrisonType) then
            data.garrison = data.garrison or {}
            local g = data.garrison[garrisonType] or {}
            data.garrison[garrisonType] = g
            g.level = R.GarrisonLevel(garrisonType) or g.level
            g.missions = PickMissions(g.missions, garrisonType)
            if ordersAnswered then g.orders = R.WorkOrders(garrisonType) or g.orders end
            local count, cap = R.Followers(garrisonType)
            if count then g.followers, g.followerCap = count, cap or g.followerCap end
            local done, max, research = R.ClassTree(garrisonType)
            -- A lower count is a read before the data arrived, unless research runs: replacing an
            -- advancement reopens its tier.
            if done and (done >= ((g.tree and g.tree.done) or 0) or #research > 0) then
                g.tree, g.research = { done = done, max = max }, research
            end
        end
    end
end

local function StoreAzerite(data)
    data.heart = R.HeartLevel() or data.heart
    local unlocked, total = R.Essences()
    if unlocked and unlocked >= (data.essences or 0) then data.essences, data.essencesMax = unlocked, total end
end

local function StoreArtifact(data)
    local artifact = R.EquippedArtifact()
    if not artifact then return end
    data.artifacts = data.artifacts or {}
    local old = data.artifacts[artifact.itemID]
    artifact.name = artifact.name or (old and old.name)
    data.artifacts[artifact.itemID] = artifact
end

local PARTS = { covenant = StoreCovenant, garrison = StoreGarrison, azerite = StoreAzerite, artifact = StoreArtifact }

local function ResolveRow()
    local db, CS = WarbandNexus.db, ns.CharacterService
    local characters = db and db.global and db.global.characters
    local key = characters and CS and CS:ResolveCharactersTableKey(WarbandNexus)
    return key and characters[key], key
end

--- Read the given parts ({ [part] = true }) of the logged-in character and store them.
function M.Scan(parts, isFinalLoginScan)
    if not IsEnabled() then return end
    local row, key = ResolveRow()
    if not row then return end
    if not ns.CharacterService:IsCharacterTracked(WarbandNexus) then
        row.pastExpansions = nil
        return
    end
    local old = type(row.pastExpansions) == "table" and row.pastExpansions or nil
    local data = CopyDeep(old) or {}
    for part, store in pairs(PARTS) do
        if parts[part] and not (part == "covenant" and covenantHeld) then store(data) end
    end
    if data.covenant then
        data.noCovenant = nil
    elseif (isFinalLoginScan or data.scannedAt) and R.HasNoCovenant() then
        data.noCovenant = true
    end
    local firstFinish = isFinalLoginScan and not (old and old.scannedAt)
    local oldStamp = old and old.scannedAt
    data.scannedAt = oldStamp
    local changed = firstFinish or not SameDeep(old or {}, data)
    if isFinalLoginScan or (oldStamp and changed) then data.scannedAt = time() end
    if next(data) == nil then return end
    row.pastExpansions = data
    if not changed then return end
    local U = ns.Utilities
    local msgKey = U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(key) or key
    WarbandNexus:SendMessage(E.CHARACTER_UPDATED, { charKey = msgKey, dataType = MODULE_KEY })
end

local function RunPending()
    timerQueued = false
    local parts = pending
    pending = {}
    M.Scan(parts)
end

--- Coalesced scan request: one read per burst of events.
function M.Request(part)
    if not IsEnabled() then return end
    pending[part] = true
    if timerQueued then return end
    timerQueued = true
    C_Timer.After(SCAN_DELAY, RunPending)
end

local function ScanAll(isFinalLoginScan)
    M.Scan({ covenant = true, garrison = true, azerite = true, artifact = true }, isFinalLoginScan)
end

local function StartFullRead()
    if not IsEnabled() then return end
    R.RequestWorkOrders()
    ScanAll(false)
    for i = 1, #LOGIN_RESCAN_DELAYS do
        C_Timer.After(LOGIN_RESCAN_DELAYS[i], function() ScanAll(i == #LOGIN_RESCAN_DELAYS) end)
    end
end

local function FillMissing(into, from)
    if type(into) ~= "table" or type(from) ~= "table" then return end
    for k, v in pairs(from) do
        if into[k] == nil then into[k] = v end
    end
end

--- Two rows of one character are merged (MigrationService): the newer scan wins, and what only the older
--- one knows is kept.
function M.MergeRows(winner, loser)
    local w, l = winner.pastExpansions, loser.pastExpansions
    if type(l) ~= "table" then return end
    if type(w) ~= "table" then
        winner.pastExpansions = l
        return
    end
    if (l.scannedAt or 0) > (w.scannedAt or 0) then w, l = l, w end
    FillMissing(w, l)
    FillMissing(w.garrison, l.garrison)
    FillMissing(w.artifacts, l.artifacts)
    if w.covenant and l.covenant and w.covenant ~= l.covenant then
        for _, field in ipairs({ "renown", "renownMax", "soulbinds", "sanctum" }) do
            FillMissing(w.covenant[field], l.covenant[field])
        end
    end
    if w.covenant then w.noCovenant = nil end
    winner.pastExpansions = w
end

-- Events

local function GarrisonTypeOfFollower(followerType)
    for garrisonType, types in pairs(R.GARRISON_FOLLOWERS) do
        for i = 1, #types do
            if types[i] == followerType then return garrisonType end
        end
    end
end

local function ReleaseCovenantHold(token)
    if token and token ~= covenantSettleToken then return end
    covenantHeld = false
    M.Request("covenant")
end

local function OnMissionEvent(_, followerType)
    local secret = issecretvalue and issecretvalue(followerType)
    local garrisonType = not secret and GarrisonTypeOfFollower(followerType)
    if garrisonType then confirmedMissions[garrisonType] = true end
    M.Request("garrison")
end

local function OnShipmentChanged()
    if not IsEnabled() then return end
    R.RequestWorkOrders()
end

local function RegisterEvents()
    local function On(event, fn) WarbandNexus.RegisterEvent(PastExpansionsEvents, event, fn) end
    local function Covenant() M.Request("covenant") end
    local function Garrison() M.Request("garrison") end
    local function Azerite() M.Request("azerite") end

    On("COVENANT_CHOSEN", function()
        covenantHeld = true
        covenantSettleToken = covenantSettleToken + 1
        local token = covenantSettleToken
        C_Timer.After(COVENANT_SETTLE, function() ReleaseCovenantHold(token) end)
    end)
    On("COVENANT_SANCTUM_RENOWN_LEVEL_CHANGED", function() ReleaseCovenantHold() end)
    On("SOULBIND_ACTIVATED", Covenant)
    On("SOULBIND_NODE_LEARNED", Covenant)
    On("SOULBIND_CONDUIT_COLLECTION_UPDATED", Covenant)
    On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(_, interactionType)
        local types = Enum and Enum.PlayerInteractionType
        if issecretvalue and issecretvalue(interactionType) then return end
        if types and interactionType == types.CovenantSanctum then Covenant() end
    end)
    local function Talent()
        Covenant()
        Garrison()
    end
    On("GARRISON_TALENT_UPDATE", Talent)
    On("GARRISON_TALENT_COMPLETE", Talent)

    On("GARRISON_MISSION_STARTED", OnMissionEvent)
    On("GARRISON_MISSION_FINISHED", OnMissionEvent)
    On("GARRISON_MISSION_LIST_UPDATE", OnMissionEvent)
    On("GARRISON_MISSION_NPC_OPENED", OnMissionEvent)
    On("GARRISON_MISSION_NPC_CLOSED", Garrison)
    On("GARRISON_UPDATE", Garrison)
    On("GARRISON_BUILDING_UPDATE", Garrison)
    On("GARRISON_SHIPMENT_RECEIVED", OnShipmentChanged)
    On("SHIPMENT_CRAFTER_CLOSED", OnShipmentChanged)
    On("GARRISON_LANDINGPAGE_SHIPMENTS", function()
        ordersAnswered = true
        Garrison()
    end)

    On("AZERITE_ITEM_POWER_LEVEL_CHANGED", Azerite)
    On("AZERITE_ESSENCE_CHANGED", Azerite)
    On("ARTIFACT_UPDATE", function() M.Request("artifact") end)
    On("PLAYER_EQUIPMENT_CHANGED", function(_, slot)
        if issecretvalue and issecretvalue(slot) then return end
        if slot == MAIN_HAND_SLOT then M.Request("artifact") end
    end)
end

function WarbandNexus:InitializePastExpansionsService()
    if M.initialized then return end
    if self.SupportsFeature and not self:SupportsFeature(MODULE_KEY) then return end
    M.initialized = true
    RegisterEvents()
    WarbandNexus.RegisterMessage(PastExpansionsEvents, E.CHARACTER_TRACKING_CHANGED, function(_, payload)
        -- An offline alt can be untracked from the roster: drop its data now, not on its next login.
        local characters = WarbandNexus.db.global.characters
        local row = payload and payload.isTracked == false and characters and characters[payload.charKey]
        if row then
            row.pastExpansions = nil
        else
            StartFullRead()
        end
    end)
    WarbandNexus.RegisterMessage(PastExpansionsEvents, E.MODULE_TOGGLED, function(_, moduleName, enabled)
        if moduleName == MODULE_KEY and enabled ~= false then StartFullRead() end
    end)
    StartFullRead()
end
