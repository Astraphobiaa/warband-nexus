--[[
    PastExpansionsReaders: game API reads for the Retail Legacy tab. Nothing here stores or sends anything.

    Every reader returns plain values for the logged-in character, or nil when the client cannot answer
    (API missing, error, secret value, data not loaded). nil always means "unknown", never "none".

    Signatures: Blizzard_APIDocumentationGenerated 12.1.7 (71586). The C_Garrison mission and work order
    calls have no generated docs; their use follows Blizzard_GarrisonLandingPage.lua of the same build.
]]
local _, ns = ...
local issecretvalue = issecretvalue
local type, pcall = type, pcall

local R = {}
ns.PastExpansionsReaders = R

-- Enum.GarrisonType and Enum.GarrisonFollowerType values.
R.GARRISON_FOLLOWERS = {
    [2] = { 1, 2 },     -- Warlords of Draenor garrison: followers, ships
    [3] = { 4 },        -- Legion order hall
    [9] = { 22 },       -- Battle for Azeroth war table
    [111] = { 123 },    -- Shadowlands covenant adventures
}
R.GARRISON_TYPES = { 2, 3, 9, 111 }

local TALENT_ALREADY_HAVE = 7 -- Enum.GarrisonTalentAvailability.UnavailableAlreadyHave
local EMPTY = {}

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

local function Num(v)
    if IsSecret(v) or type(v) ~= "number" then return nil end
    return v
end

local function Str(v)
    if IsSecret(v) or type(v) ~= "string" or v == "" then return nil end
    return v
end

local function Tbl(v)
    if IsSecret(v) or type(v) ~= "table" then return nil end
    return v
end

local function IsTrue(v)
    return not IsSecret(v) and v == true
end

local function Unwrap(ok, ...)
    if ok then return ... end
end

--- All return values of namespace[fn](...); nothing when the call is missing or raises.
local function Call(namespace, fn, ...)
    if type(namespace) ~= "table" or type(namespace[fn]) ~= "function" then return end
    return Unwrap(pcall(namespace[fn], ...))
end

-- Static names (any character, client language)

function R.CovenantName(covenantID)
    local data = Tbl(Call(C_Covenants, "GetCovenantData", covenantID))
    return data and Str(data.name)
end

function R.SoulbindName(soulbindID)
    local data = Tbl(Call(C_Soulbinds, "GetSoulbindData", soulbindID))
    return data and Str(data.name)
end

--- Name and icon file ID of a currency.
function R.CurrencyInfo(currencyID)
    local info = Tbl(Call(C_CurrencyInfo, "GetCurrencyInfo", currencyID))
    if not info then return nil end
    return Str(info.name), Num(info.iconFileID)
end

-- Talent trees (Sanctum upgrades, class order hall)

--- Tiers done, tiers in the tree, and the research in progress as { name, endAt }.
function R.TalentTree(treeID)
    treeID = Num(treeID)
    if not treeID or treeID <= 0 then return nil end
    local info = Tbl(Call(C_Garrison, "GetTalentTreeInfo", treeID))
    local talents = info and Tbl(info.talents)
    if not talents or #talents == 0 then return nil end
    local seen, done, total, finished, research = {}, {}, 0, 0, {}
    for i = 1, #talents do
        local t = talents[i]
        local tier = Num(t.tier)
        if tier then
            if not seen[tier] then
                seen[tier] = true
                total = total + 1
            end
            local busy = IsTrue(t.isBeingResearched)
            if busy then
                local startAt, duration = Num(t.startTime), Num(t.researchDuration)
                if startAt and duration and not IsTrue(t.hasInstantResearch) then
                    research[#research + 1] = { name = Str(t.name), endAt = startAt + duration }
                end
            elseif (IsTrue(t.researched) or Num(t.talentAvailability) == TALENT_ALREADY_HAVE) and not done[tier] then
                done[tier] = true
                finished = finished + 1
            end
        end
    end
    if total == 0 then return nil end
    return finished, total, research
end

-- Shadowlands

local function ReadSoulbinds(covenantID, out)
    local data = Tbl(Call(C_Covenants, "GetCovenantData", covenantID))
    local ids = data and Tbl(data.soulbindIDs)
    for i = 1, #(ids or EMPTY) do
        local id = Num(ids[i])
        local bind = id and Tbl(Call(C_Soulbinds, "GetSoulbindData", id))
        if bind and not IsSecret(bind.unlocked) and type(bind.unlocked) == "boolean" then
            out.soulbinds[id] = bind.unlocked
        end
    end
    local active = Num(Call(C_Soulbinds, "GetActiveSoulbindID"))
    if active and active > 0 then
        local bind = Tbl(Call(C_Soulbinds, "GetSoulbindData", active))
        if bind and Num(bind.covenantID) == covenantID then out.soulbind = active end
    end
end

--- Upgrade tiers by feature type. Only read inside the Sanctum: elsewhere the answer is unproven.
local function ReadSanctum()
    if not IsTrue(Call(C_CovenantSanctumUI, "CanAccessReservoir")) then return nil end
    local features = Tbl(Call(C_CovenantSanctumUI, "GetFeatures"))
    local out
    for i = 1, #(features or EMPTY) do
        local featureType = Num(features[i].featureType)
        local done, max, research = R.TalentTree(features[i].garrTalentTreeID)
        if featureType and done then
            out = out or {}
            out[featureType] = { done = done, max = max, research = research }
        end
    end
    return out
end

-- Constants.CurrencyConsts.CURRENCY_ID_RENOWN_KYRIAN .. _NECROLORD by covenant ID.
local RENOWN_CURRENCY = { [1] = 1829, [2] = 1830, [3] = 1831, [4] = 1832 }

local function MaxRenown(covenantID)
    local levels = Tbl(Call(C_CovenantSanctumUI, "GetRenownLevels", covenantID))
    local max
    for i = 1, #(levels or EMPTY) do
        local level = Num(levels[i].level)
        if level and level > (max or 0) then max = level end
    end
    return max
end

local function RenownCurrency(covenantID)
    local info = Tbl(Call(C_CurrencyInfo, "GetCurrencyInfo", RENOWN_CURRENCY[covenantID]))
    local quantity = info and Num(info.quantity)
    return quantity and quantity > 0 and quantity or nil
end

--- Renown of the covenants the character is not in, as { [covenantID] = { level, max } }. GetRenownLevel only answers for the
--- active one. The currencies are trusted only while the active covenant's one equals its Renown level.
local function OtherRenown(activeID, renown)
    local out = {}
    if not renown or RenownCurrency(activeID) ~= renown then return out end
    for id in pairs(RENOWN_CURRENCY) do
        local level = id ~= activeID and RenownCurrency(id)
        if level then out[id] = { level = level, max = MaxRenown(id) } end
    end
    return out
end

--- Active covenant with everything that belongs to it. GetActiveCovenantID answers 0 for "none" and also
--- for a moment at login, so 0 is "unknown" here.
function R.Covenant()
    local id = Num(Call(C_Covenants, "GetActiveCovenantID"))
    if not id or id <= 0 then return nil end
    local out = { id = id, soulbinds = {} }
    local renown = Num(Call(C_CovenantSanctumUI, "GetRenownLevel"))
    if renown and renown > 0 then out.renown = renown end
    out.otherRenown = OtherRenown(id, out.renown)
    out.renownMax = MaxRenown(id)
    ReadSoulbinds(id, out)
    out.sanctum = ReadSanctum()
    -- The covenant changed between the reads: the values above may belong to either one.
    if Num(Call(C_Covenants, "GetActiveCovenantID")) ~= id then return nil end
    return out
end

--- True when the client answers "no covenant". Only meaningful once the login reads are over.
function R.HasNoCovenant()
    return Num(Call(C_Covenants, "GetActiveCovenantID")) == 0
end

--- Zereth Mortis Cypher equipment level and its maximum.
function R.Cypher()
    local level = Num(Call(C_Garrison, "GetCurrentCypherEquipmentLevel"))
    if not level or level <= 0 then return nil end
    return level, Num(Call(C_Garrison, "GetMaxCypherEquipmentLevel"))
end

function R.ConduitCount()
    local count = Num(Call(C_Soulbinds, "GetConduitCollectionCount"))
    return count and count > 0 and count or nil
end

-- Garrison, order hall, war table, adventures

function R.HasGarrison(garrisonType)
    return IsTrue(Call(C_Garrison, "HasGarrison", garrisonType))
end

function R.GarrisonLevel(garrisonType)
    local level = Num((Call(C_Garrison, "GetGarrisonInfo", garrisonType)))
    return level and level > 0 and level or nil
end

local function AddMission(out, seen, m, complete)
    local id = Num(m.missionID)
    -- Zone support "missions" (combat allies) never finish: Blizzard's landing page drops them too.
    if not id or IsTrue(m.isZoneSupport) then return end
    if complete or IsTrue(m.completed) then
        if seen[id] then
            seen[id].endAt = 0
            return
        end
        seen[id] = { id = id, name = Str(m.name), endAt = 0 }
    else
        local endAt, left = Num(m.missionEndTime), Num(m.timeLeftSeconds)
        -- Rounded to the minute, so two reads of one running mission store the same value.
        if not endAt and left then endAt = math.ceil((GetServerTime() + left) / 60) * 60 end
        if seen[id] or not endAt then return end
        seen[id] = { id = id, name = Str(m.name), endAt = endAt }
    end
    out[#out + 1] = seen[id]
end

--- Missions under way or waiting to be collected (endAt 0 = finished). nil = no answer.
function R.Missions(garrisonType)
    local types = R.GARRISON_FOLLOWERS[garrisonType] or EMPTY
    local out, seen, answered = {}, {}, false
    for i = 1, #types do
        local active = Tbl(Call(C_Garrison, "GetInProgressMissions", types[i]))
        local complete = Tbl(Call(C_Garrison, "GetCompleteMissions", types[i]))
        answered = answered or active ~= nil or complete ~= nil
        for k = 1, #(active or EMPTY) do AddMission(out, seen, active[k], false) end
        for k = 1, #(complete or EMPTY) do AddMission(out, seen, complete[k], true) end
    end
    if not answered then return nil end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

--- True when the landing page list, which Blizzard shows anywhere in the world, holds no mission either.
function R.HasNoMissions(garrisonType)
    local items = Tbl(Call(C_Garrison, "GetLandingPageItems", garrisonType))
    if not items then return false end
    for i = 1, #items do
        if not IsTrue(items[i].isZoneSupport) and items[i].missionID ~= nil then return false end
    end
    return true
end

local function AddOrder(out, ...)
    local name, _, capacity, ready, total, startAt, duration = ...
    name, capacity, total = Str(name), Num(capacity), Num(total)
    if not name or not capacity or capacity <= 0 or not total or total <= 0 then return end
    out[#out + 1] = { name = name, ready = Num(ready) or 0, total = total,
        startAt = Num(startAt), duration = Num(duration) }
end

--- Work orders. Valid once GARRISON_LANDINGPAGE_SHIPMENTS has answered RequestWorkOrders.
function R.WorkOrders(garrisonType)
    local buildings = Tbl(Call(C_Garrison, "GetBuildings", garrisonType))
    local followers = Tbl(Call(C_Garrison, "GetFollowerShipments", garrisonType))
    local loose = Tbl(Call(C_Garrison, "GetLooseShipments", garrisonType))
    if not buildings and not followers and not loose then return nil end
    local out = {}
    for i = 1, #(buildings or EMPTY) do
        local buildingID = Num(buildings[i].buildingID)
        if buildingID then AddOrder(out, Call(C_Garrison, "GetLandingPageShipmentInfo", buildingID)) end
    end
    for i = 1, #(followers or EMPTY) do
        AddOrder(out, Call(C_Garrison, "GetLandingPageShipmentInfoByContainerID", followers[i]))
    end
    for i = 1, #(loose or EMPTY) do
        AddOrder(out, Call(C_Garrison, "GetLandingPageShipmentInfoByContainerID", loose[i]))
    end
    return out
end

function R.RequestWorkOrders()
    Call(C_Garrison, "RequestLandingPageShipmentInfo")
end

--- Class talent trees of a garrison type (order hall advancements), summed.
function R.ClassTree(garrisonType)
    local _, _, classID = UnitClass("player")
    classID = Num(classID)
    if not classID then return nil end
    local ids = Tbl(Call(C_Garrison, "GetTalentTreeIDsByClassID", garrisonType, classID))
    local done, max, research
    for i = 1, #(ids or EMPTY) do
        local d, m, r = R.TalentTree(ids[i])
        if d then
            done, max, research = (done or 0) + d, (max or 0) + m, research or {}
            for k = 1, #r do research[#research + 1] = r[k] end
        end
    end
    return done, max, research
end

--- Active followers and the active follower limit of the main follower type.
function R.Followers(garrisonType)
    local types = R.GARRISON_FOLLOWERS[garrisonType]
    if not types then return nil end
    local count = Num(Call(C_Garrison, "GetNumActiveFollowers", types[1]))
    if not count or count <= 0 then return nil end
    return count, Num(Call(C_Garrison, "GetFollowerSoftCap", types[1]))
end

-- Battle for Azeroth and Legion

function R.HeartLevel()
    local location = Tbl(Call(C_AzeriteItem, "FindActiveAzeriteItem"))
    if not location then return nil end
    local level = Num(Call(C_AzeriteItem, "GetPowerLevel", location))
    return level and level > 0 and level or nil
end

--- Essences unlocked, essences listed.
function R.Essences()
    local list = Tbl(Call(C_AzeriteEssence, "GetEssences"))
    if not list or #list == 0 then return nil end
    local unlocked = 0
    for i = 1, #list do
        if IsTrue(list[i].unlocked) then unlocked = unlocked + 1 end
    end
    return unlocked, #list
end

--- The equipped artifact weapon only: the client has no list of the others.
function R.EquippedArtifact()
    local itemID, _, name, icon, _, rank = Call(C_ArtifactUI, "GetEquippedArtifactInfo")
    itemID, rank = Num(itemID), Num(rank)
    if not itemID or not rank then return nil end
    return { itemID = itemID, name = Str(name), icon = Num(icon), rank = rank }
end
