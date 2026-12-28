#!/usr/bin/env lua5.1
--[[
    Retail Legacy tab: what PastExpansionsService stores and what PastExpansionsViewModel shows.
    Loads the shipped files over a stub client.
]]
local passed, failed = 0, 0
local function check(cond, msg, detail)
    if cond then passed = passed + 1 print("  ok   " .. msg)
    else failed = failed + 1 print("  FAIL " .. msg .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load
local function ReadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", ""):gsub("\r\n", "\n")
    fh:close()
    return src
end

-- Client stub
local SECRET = {}
issecretvalue = function(v) return v == SECRET end
local now = 100000
time = function() return now end
GetServerTime = time
local timers = {}
C_Timer = { After = function(d, fn) timers[#timers + 1] = { at = now + d, fn = fn } end }
local function Advance(seconds)
    local stop = now + seconds
    while true do
        local best
        for i = 1, #timers do
            if timers[i].at <= stop and (not best or timers[i].at < timers[best].at) then best = i end
        end
        if not best then break end
        local t = table.remove(timers, best)
        now = math.max(now, t.at)
        t.fn()
    end
    now = stop
end
UnitClass = function() return "Mage", "MAGE", 8 end
Enum = { PlayerInteractionType = { CovenantSanctum = 51 } }

local S -- client state
local function Reset()
    S = { covenant = 0, renown = 0, soulbind = 0, unlocked = {}, inSanctum = false, garrisons = {},
        missions = {}, complete = {}, orders = {}, treeDone = 0, essences = {}, requests = 0 }
end
Reset()
local COVENANTS = { [1] = { "Kyrian", { 7, 13 } }, [3] = { "Night Fae", { 1, 2 } } }
C_Covenants = {
    GetActiveCovenantID = function() return S.covenant end,
    GetCovenantData = function(id) local c = COVENANTS[id] return c and { ID = id, name = c[1], soulbindIDs = c[2] } end,
}
C_CovenantSanctumUI = {
    GetRenownLevel = function() return S.renown end,
    GetRenownLevels = function() return { { level = 1 }, { level = 80 }, { level = 40 } } end,
    CanAccessReservoir = function() return S.inSanctum end,
    GetFeatures = function() return { { garrTalentTreeID = 300, featureType = 1 } } end,
}
C_Soulbinds = {
    GetActiveSoulbindID = function() return S.soulbind end,
    GetSoulbindData = function(id)
        return { ID = id, covenantID = (id == 1 or id == 2) and 3 or 1, name = "Bind" .. id, unlocked = S.unlocked[id] == true }
    end,
    GetConduitCollectionCount = function() return 0 end,
}
local function Tree()
    local talents = {}
    for tier = 0, 2 do
        -- two choices per tier: a tier counts once
        talents[#talents + 1] = { tier = tier, researched = tier < S.treeDone, talentAvailability = 0 }
        talents[#talents + 1] = { tier = tier, researched = false, talentAvailability = 0 }
    end
    if S.researching then
        talents[5].isBeingResearched, talents[5].startTime, talents[5].researchDuration = true, now, 3600
        talents[5].name = "Tier 3"
    end
    return { treeID = 1, talents = talents }
end
C_Garrison = {
    HasGarrison = function(t) return S.garrisons[t] == true end,
    GetGarrisonInfo = function(t) if t == 2 then return 3, "tex", 1, 2 end end,
    GetInProgressMissions = function(ft) return S.missions[ft] end,
    GetCompleteMissions = function(ft) return S.complete[ft] or {} end,
    GetBuildings = function() return { { buildingID = 10, plotID = 1 }, { plotID = 2 } } end,
    GetFollowerShipments = function() return {} end,
    GetLooseShipments = function() return {} end,
    GetLandingPageShipmentInfo = function()
        local o = S.orders[1]
        if o then return o.name, "tex", 7, o.ready, o.total, o.startAt, o.duration, "1 hr" end
    end,
    RequestLandingPageShipmentInfo = function() S.requests = S.requests + 1 end,
    GetTalentTreeInfo = Tree,
    GetTalentTreeIDsByClassID = function(t) if t == 3 then return { 100 } end end,
    GetLandingPageItems = function() return S.landing end,
    GetNumFollowers = function() return 30 end,
    GetNumActiveFollowers = function() return 20 end,
    GetFollowerSoftCap = function() return 25 end,
    GetCurrentCypherEquipmentLevel = function() return 0 end,
}
C_AzeriteItem = {
    FindActiveAzeriteItem = function() if S.heart then return { bagID = 1 } end end,
    GetPowerLevel = function() if S.heart == "error" then error("bank") end return S.heart end,
}
C_AzeriteEssence = { GetEssences = function() return S.essences end }
C_ArtifactUI = { GetEquippedArtifactInfo = function()
    if S.artifact then return S.artifact, nil, "Aluneth", 555, 0, 42, 6 end
end }

local events, messages, sent = {}, {}, {}
local row, tracked, enabled = {}, true, true
local characters = { K = row }
local WN = { db = { global = { characters = characters }, profile = {} } }
function WN.RegisterEvent(_, ev, fn) events[ev] = fn end
function WN.RegisterMessage(_, ev, fn) messages[ev] = messages[ev] or fn end
function WN:SendMessage(ev, p) sent[#sent + 1] = { ev, p } end
function WN:SupportsFeature() return true end
local ns = {
    WarbandNexus = WN, L = {},
    Constants = { EVENTS = { CHARACTER_UPDATED = "CU", CHARACTER_TRACKING_CHANGED = "CT", MODULE_TOGGLED = "MT", UI_MAIN_REFRESH_REQUESTED = "UR",
        CURRENCY_UPDATED = "CC", CURRENCY_CACHE_READY = "CR" } },
    Utilities = { IsModuleEnabled = function() return enabled end,
        GetCharacterDisplayName = function(_, c) return c.name end, FormatRealmName = function(_, realm) return realm end },
    UI_LAYOUT = { PAGE_STACK = { FLUSH = 0 } },
    CharacterService = {
        ResolveCharactersTableKey = function() return "K" end,
        IsCharacterTracked = function() return tracked end,
        EnsureCustomCharacterSectionsProfile = function() end,
        GetTabSortKey = function() return "default" end,
        BuildOrderedCustomCharacterGroups = function() return S.groups or {} end,
        GetCustomGroupListKey = function(_, id) return "group_" .. id end,
        GetCharacterCustomSectionId = function(_, _, key) return S.assigned and S.assigned[key] end,
        IsFavoriteCharacter = function(_, _, key) return S.favorites ~= nil and S.favorites[key] == true end,
        IsLoggedInCharacterRow = function(_, _, key) return key == "K" end,
        IsProfileCustomSectionHighlighted = function() return false end,
        PartitionFavoritesFirst = function(_, _, list) return list end,
        SortCharacterRosterList = function(_, list) table.sort(list, function(x, y) return x.key < y.key end) end,
    },
    UI_GetCharKey = function(c) return c.key end,
}
local function Load(rel) assert(loadstring(ReadFile(rel), "@" .. rel))("WarbandNexus", ns) end
Load("Modules/PastExpansionsReaders.lua")
Load("Modules/PastExpansionsService.lua")
Load("Modules/PastExpansionsViewModel.lua")
Load("Modules/PastExpansionsViewModel_Details.lua")
Load("Modules/PastExpansionsViewModel_Roster.lua")
local VM = ns.PastExpansionsViewModel
local function P() return row.pastExpansions end
local function Cov() return P() and P().covenant end

print("Login")
WN:InitializePastExpansionsService()
check(P() == nil and #sent == 0, "a login that answers nothing stores nothing")
Advance(30)
check(P() and P().scannedAt ~= nil and Cov() == nil and P().noCovenant == true, "after the login reads the row is marked as scanned, without a covenant")
check(#sent == 1 and sent[1][2].dataType == "pastExpansions", "one message for it", #sent)

print("Covenant")
S.covenant, S.renown, S.soulbind, S.unlocked = 3, 80, 1, { [1] = true }
events.SOULBIND_ACTIVATED(nil, 1)
Advance(2)
check(P().noCovenant == nil and Cov().active == 3 and Cov().renown[3] == 80 and Cov().renownMax[3] == 80 and Cov().soulbind == 1, "covenant, Renown, maximum, soulbind")
check(Cov().soulbinds[3][1] == true and Cov().soulbinds[3][2] == false, "unlocked and locked soulbinds")
check(Cov().sanctum[3] == nil, "Sanctum is not read away from it")
S.inSanctum, S.treeDone = true, 2
events.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(nil, 51)
Advance(2)
check(Cov().sanctum[3][1].done == 2 and Cov().sanctum[3][1].max == 3, "Sanctum tiers count each tier once")
S.researching = true
events.GARRISON_TALENT_COMPLETE(nil, 111, false)
Advance(2)
do
    local at = Cov().sanctum[3][1].research[1].endAt
    local r = VM.BuildRow({ key = "K", pastExpansions = P() }, "K", at - 60, true)
    check(r.nextAt == at and r.ready == 0, "Sanctum research running", r.nextAt)
    r = VM.BuildRow({ key = "K", pastExpansions = P() }, "K", at + 1, true)
    check(r.ready == 1, "Sanctum research done counts as ready", r.ready)
end
S.researching = false
events.GARRISON_TALENT_UPDATE(nil, 111)
Advance(2)
check(#Cov().sanctum[3][1].research == 0, "collected Sanctum research is gone")
S.inSanctum = false
local n = #sent
events.SOULBIND_ACTIVATED(nil, 1)
Advance(2)
check(#sent == n, "an identical scan sends no message")
S.covenant, S.renown, S.soulbind = 0, 0, 0
events.SOULBIND_ACTIVATED(nil, 0)
Advance(2)
check(Cov().active == 3 and Cov().soulbind == 1 and Cov().renown[3] == 80, "a 0 never replaces the stored covenant")
S.covenant, S.renown = SECRET, SECRET
events.SOULBIND_ACTIVATED(nil, 0)
Advance(2)
check(Cov().active == 3, "secret values change nothing")

-- Switch: GetRenownLevel still answers for the old covenant for a moment
S.covenant, S.renown, S.soulbind = 1, 80, 0
events.COVENANT_CHOSEN(nil, 1)
events.SOULBIND_ACTIVATED(nil, 7)
Advance(2)
check(Cov().renown[1] == nil and Cov().active == 3, "the old level is not written to the new covenant")
S.renown, S.soulbind = 42, 7
Advance(5)
check(Cov().active == 1 and Cov().renown[1] == 42 and Cov().renown[3] == 80, "both covenants keep their own Renown")

-- Renown of the covenants the character is not in comes from their currencies
local levels = { [1829] = 41, [1830] = 12, [1831] = 80, [1832] = 0 }
C_CurrencyInfo = { GetCurrencyInfo = function(id) return { name = "R", iconFileID = id, quantity = levels[id] } end }
events.SOULBIND_ACTIVATED(nil, 7)
Advance(2)
check(Cov().renown[2] == nil, "currencies that disagree with the active Renown are not used", Cov().renown[2])
levels[1829] = 42
events.SOULBIND_ACTIVATED(nil, 7)
Advance(2)
check(Cov().renown[2] == 12 and Cov().renownMax[2] == 80 and Cov().renown[4] == nil and Cov().renown[1] == 42, "Renown of the other covenants; 0 stays unknown", Cov().renown[2])
Cov().renown[2] = nil
C_CurrencyInfo = nil

print("Garrison")
S.garrisons = { [2] = true, [3] = true }
S.missions = { [1] = { { missionID = 5, name = "Five", missionEndTime = now + 600 }, { missionID = 6, isZoneSupport = true, missionEndTime = 1 } },
    [2] = {}, [4] = {} }
S.complete = { [1] = { { missionID = 9, name = "Nine" } } }
S.orders = { { name = "Mill", ready = 1, total = 5, startAt = now, duration = 100 } }
S.treeDone, S.researching = 1, true
events.GARRISON_UPDATE()
Advance(2)
local g = P().garrison[2]
check(g.level == 3 and #g.missions == 2 and g.missions[1].id == 5 and g.missions[2].endAt == 0, "level, running and finished missions; combat allies skipped")
check(g.orders == nil, "work orders wait for the server's answer")
events.GARRISON_LANDINGPAGE_SHIPMENTS()
Advance(2)
g = P().garrison[2]
check(g.orders and g.orders[1].total == 5 and g.orders[1].name == "Mill", "work orders stored")
check(P().garrison[3].tree.done == 1 and P().garrison[3].tree.max == 3 and #P().garrison[3].research == 1, "order hall tiers and research")
S.missions, S.complete, S.orders = { [1] = {}, [2] = {}, [4] = {} }, {}, {}
events.GARRISON_LANDINGPAGE_SHIPMENTS()
Advance(2)
g = P().garrison[2]
check(#g.missions == 2, "an unconfirmed empty mission list keeps the stored one")
check(#g.orders == 0, "the server's work order answer replaces the stored list, also when empty")
check(g.followers == 20 and g.followerCap == 25, "inactive followers do not count", g.followers)
S.landing = { { missionID = 5 } }
events.GARRISON_UPDATE()
Advance(2)
check(#P().garrison[2].missions == 2, "missions on the landing page keep the stored list")
S.landing = {}
events.GARRISON_UPDATE()
Advance(2)
check(#P().garrison[2].missions == 0, "missions collected on another PC disappear without a mission table visit")
S.treeDone, S.researching = 0, true
events.GARRISON_TALENT_UPDATE(nil, 3)
Advance(2)
check(P().garrison[3].tree.done == 0 and #P().garrison[3].research == 1, "replacing an advancement stores its new timer")
S.researching = false
events.GARRISON_TALENT_UPDATE(nil, 3)
S.treeDone = 1
Advance(2)
S.treeDone = 0
events.GARRISON_TALENT_UPDATE(nil, 3)
Advance(2)
check(P().garrison[3].tree.done == 1, "a lower count without research is not stored")
S.treeDone, S.landing = 1, nil
S.missions[1] = { { missionID = 5, name = "Five", missionEndTime = now + 600 } }
S.complete = { [1] = { { missionID = 9, name = "Nine" } } }
S.orders = { { name = "Mill", ready = 1, total = 5, startAt = now, duration = 100 } }
events.GARRISON_UPDATE()
Advance(2)
g = P().garrison[2]
S.missions[1], S.complete, S.orders = {}, {}, {}

print("What an offline character shows")
local function Offline() return VM.BuildRow({ key = "K", pastExpansions = P() }, "K", now, true) end
local t = VM.GarrisonTimers(g, now)
check(t.missionsReady == 1 and t.missionsActive == 1, "one mission ready, one running", t.missionsReady)
now = now + 1000
t = VM.GarrisonTimers(g, now)
check(t.missionsReady == 2 and t.ordersReady == 5 and t.nextAt == nil, "time alone finishes missions and orders", t.ordersReady)
local ready, nextAt = VM.OrderProgress({ ready = 1, total = 5, startAt = 0 + 1000, duration = 100 }, 1250)
check(ready == 3 and nextAt == 1300, "orders progress one by one", ready)
events.GARRISON_MISSION_FINISHED(nil, 1, 5)
events.GARRISON_SHIPMENT_RECEIVED()
events.GARRISON_LANDINGPAGE_SHIPMENTS()
Advance(2)
check(#P().garrison[2].missions == 0 and #P().garrison[2].orders == 0, "a confirmed empty list replaces the stored one")

print("Azerite and artifacts")
S.heart, S.artifact = 78, 127857
S.essences = { { ID = 1, unlocked = true }, { ID = 2, unlocked = false } }
events.AZERITE_ESSENCE_CHANGED()
events.PLAYER_EQUIPMENT_CHANGED(nil, 5)
Advance(2)
check(P().heart == 78 and P().essences == 1 and P().essencesMax == 2, "Heart level and essences")
check(P().artifacts == nil, "other equipment slots do not read the artifact")
events.PLAYER_EQUIPMENT_CHANGED(nil, 16)
Advance(2)
check(P().artifacts[127857].rank == 42 and P().artifacts[127857].name == "Aluneth", "equipped artifact")
S.heart, S.artifact, S.essences = "error", nil, {}
events.AZERITE_ESSENCE_CHANGED()
events.ARTIFACT_UPDATE()
Advance(2)
check(P().heart == 78 and P().essences == 1 and P().artifacts[127857] ~= nil, "errors and empty answers keep the stored values")

print("View model")
local saved = { C_Covenants, C_Soulbinds, C_Garrison, C_AzeriteItem, C_AzeriteEssence, C_ArtifactUI, C_CovenantSanctumUI }
C_Covenants, C_Soulbinds, C_Garrison, C_AzeriteItem, C_AzeriteEssence, C_ArtifactUI, C_CovenantSanctumUI = nil, nil, nil, nil, nil, nil, nil
local m = Offline()
check(m.cells.covenant.main == "Covenant 1" and m.cells.renown.main == "42 / 80" and m.cells.renown.sub == "Soulbind 7", "covenant, Renown and soulbind; with no game API only names fall back to ids", m.cells.covenant.main)
check(m.cells.orderHall.main == "1 / 3" and m.cells.garrison.main == "Level 3", "order hall and garrison cells", m.cells.orderHall.main)
check(m.cells.heart.main == "Level 78", "Heart of Azeroth cell")
local function Line(details, label) for _, d in ipairs(details) do if d.label == label then return d.value end end end
check(Line(m.details, "Renown") == "Covenant 1 42 / 80  |  Covenant 2 ?  |  Covenant 3 80 / 80  |  Covenant 4 ?", "unread covenants show ?", Line(m.details, "Renown"))
C_Covenants, C_Soulbinds, C_Garrison, C_AzeriteItem, C_AzeriteEssence, C_ArtifactUI, C_CovenantSanctumUI = unpack(saved)
local gaps = VM.CovenantGaps({ active = 1, renown = {}, renownMax = { [1] = 80 }, soulbinds = {}, sanctum = {} })
check(#gaps == 0, "unknown values are never listed as missing", #gaps)
local gapText = table.concat(VM.CovenantGaps({ active = 3, renown = { [3] = 80 }, renownMax = { [3] = 80 },
    soulbinds = { [3] = { [1] = true, [2] = false } }, sanctum = { [3] = { [1] = { done = 2, max = 3 }, [2] = { done = 3, max = 3 } } } }), ";")
check(gapText == "1 soulbinds locked;1 Sanctum upgrades unfinished", "confirmed gaps are listed", gapText)
gapText = table.concat(VM.CovenantGaps({ active = 1, renown = { [1] = 42 }, renownMax = { [1] = 80 },
    soulbinds = { [3] = { [1] = false }, [1] = { [7] = true } }, sanctum = {} }), ";")
check(gapText == "Renown 42 / 80", "soulbinds of another covenant are not this covenant's gap", gapText)
m = VM.BuildRow({}, "X", now, true)
check(m.cells.covenant.main == "Not recorded" and m.cells.renown.main == "Not recorded" and m.details[1].value:find("Log in", 1, true), "never recorded says so")
check(Line(m.details, "Covenant") == "Not recorded" and Line(m.details, "Garrison") == "Not recorded" and Line(m.details, "Heart of Azeroth") == "Not recorded",
    "every feature has its line on a character that was never recorded")
m = VM.BuildRow({ pastExpansions = { scannedAt = 1 } }, "X", now, false)
check(m.cells.covenant.main == "Not found" and m.cells.heart.main == "Not found" and m.cells.garrison.main == "None" and m.details == nil,
    "an unanswered read is never called None")
m = VM.BuildRow({ pastExpansions = { scannedAt = 1, garrison = { [2] = {}, [3] = {} } } }, "X", now, true)
check(m.cells.garrison.main == "?" and Line(m.details, "Garrison") == "Not found" and Line(m.details, "Order Hall") == "Not found"
    and Line(m.details, "Missions") == "Not found" and Line(m.details, "Conduits") == "Not found", "an owned garrison with unread parts is not None either")
m = VM.BuildRow({ pastExpansions = { scannedAt = 1, noCovenant = true, cypher = 1, cypherMax = 6,
    garrison = { [111] = { level = 1, missions = {}, orders = {} } } } }, "X", now, true)
check(m.cells.renown.main == "None" and Line(m.details, "Adventures") == "None" and Line(m.details, "Cypher level") == "1 / 6", "a character without a covenant")
check(Line(m.details, "Covenant") == "None" and Line(m.details, "Renown") == "None" and Line(m.details, "Order Hall") == "None", "and lists every feature")

print("Stored currencies")
C_CurrencyInfo = { GetCurrencyInfo = function(id) return { name = "Currency " .. id, iconFileID = id } end }
local stored = { [1813] = 250, [1767] = 0, [1828] = 12, [1220] = 0 }
m = VM.BuildRow({}, "X", now, true, function(id) return stored[id] end)
check(m.cells.covenant.currency.quantity == 250 and m.cells.covenant.currency.icon == 1813 and m.cells.covenant.main == "Not recorded",
    "a character that never logged in with this version shows its stored currency")
check(m.cells.orderHall.currency.quantity == 0, "a stored 0 is shown as 0")
check(m.cells.heart.currency == nil and m.cells.heart.main == "Not recorded", "a currency that was never read is not shown as 0")
check(m.cells.ready.main == "Not recorded", "the Ready column says the character is not recorded")
check(m.details[1].label == "Not recorded" and m.details[1].value:find("Log in", 1, true), "the open row says how to record it")
local held = Line(m.details, "Currencies")
check(held and held:find("Currency 1813 250", 1, true) and held:find("Currency 1828 12", 1, true) and not held:find("1767", 1, true),
    "the open row lists the currencies the character holds", held)

function WN:GetAllCharacters()
    return { { key = "B", name = "B", pastExpansions = { scannedAt = 1, noCovenant = true } }, { key = "A", name = "A", pastExpansions = P() },
        { key = "C", name = "C" }, { key = "D", name = "D", isTracked = false } }
end
function WN:GetCurrencyData(id, key) return key == "C" and id == 1813 and { quantity = 77 } or nil end
local model = VM.Build(function(key) return key == "A" end, now)
check(#model.rows == 3 and model.rows[1].key == "A" and model.rows[1].details and not model.rows[2].details, "tracked characters only; details for open rows only")
check(model.summary.perCovenant[1] == 1 and model.summary.noCovenant == 1 and model.summary.unread == 1 and model.summary.atMax[3], "summary")
check(#model.sections == 1 and model.sections[1].id == "regular", "empty sections are left out", #model.sections)
check(VM.SubtitleText(model.summary):find("2 of 3", 1, true), "the subtitle counts recorded characters", VM.SubtitleText(model.summary))
check(model.rows[3].key == "C" and model.rows[3].cells.covenant.currency.quantity == 77, "amounts come from the stored currencies")
S.groups, S.assigned, S.favorites = { { id = "g1", name = "Raid" } }, { B = "g1" }, { A = true, B = true }
local grouped = VM.Build(function() return false end, now).sections
check(#grouped == 3 and grouped[1].id == "favorites" and grouped[2].name == "Raid" and grouped[3].id == "regular"
    and grouped[1].rows[1].key == "A" and grouped[2].rows[1].key == "B", "Favorites, custom section, Characters; a section wins over Favorites")
WN.db.profile.pastExpansionsSectionFilter = { sectionKey = "group_g1" }
grouped = VM.Build(function() return false end, now).sections
check(#grouped == 1 and grouped[1].rows[1].key == "B", "the filter shows one section")
WN.db.profile.pastExpansionsSectionFilter = nil
S.groups, S.assigned, S.favorites = nil, nil, nil
check(VM.SummaryText(model.summary):find("Kyrian 1", 1, true), "summary text")

print("Drawing")
local created = 0
local Frame = {}
Frame.__index = function(_, k)
    local m = rawget(Frame, k)
    if m ~= nil then return m end
    -- Widget methods are CamelCase; fields read as nil like on a real frame.
    if type(k) == "string" and k:match("^%u") then return function() end end
end
local function NewFrame(parent) created = created + 1 return setmetatable({ shown = true, scripts = {}, parent = parent }, Frame) end
function Frame:GetParent() return self.parent end
function Frame:CreateTexture() return NewFrame() end
function Frame:Show() self.shown = true end
function Frame:Hide() self.shown = false end
function Frame:SetShown(v) self.shown = v end
function Frame:IsShown() return self.shown end
function Frame:GetWidth() return 900 end
function Frame:SetText(t) self.text = t end
function Frame:GetText() return self.text end
function Frame:SetHeight(h) self.height = h end
function Frame:SetScript(ev, fn) self.scripts[ev] = fn end
function Frame:SetColumns(cols) self.columns = #cols end
function Frame:IsTruncated() return true end
local function One() return 1, 1, 1 end
ns.FontManager = { CreateFontString = function() return NewFrame() end, GetFontRole = function() return "title" end }
ns.UI = { Factory = {
    CreateContainer = function(_, p) return NewFrame(p) end, CreateButton = function(_, p) return NewFrame(p) end,
    ApplyHighlight = function() end, ApplyRowBackground = function() end } }
ns.UI_TableKit = {
    ResolveWidths = function(cols, _, w, o) for i = 1, #cols do w[i], o[i] = 100, 200 + i * 100 end end,
    BuildDividerXs = function() end,
    CreateHeaderStrip = function() return NewFrame() end }
for _, fn in ipairs({ "UI_SetTextColorRole", "UI_SetIcon", "UI_ApplyClassIconTexture", "UI_HideTooltip", "UI_HideEmptyStateCard",
    "UI_CollapseExpandSetState", "UI_SyncGridColumnDividers", "UI_LayoutTitleCardTextStack", "UI_AnchorTitleToolbarControlRight", "UI_GetIconFile" }) do
    ns[fn] = function() end
end
ns.UI_GetSemanticGreenColor, ns.UI_GetSemanticGoldColor, ns.UI_GetTooltipBodyColor = One, One, One
ns.UI_FormatClassColoredName = function(name) return name end
ns.UI_CreateCard, ns.UI_CreateCollapseExpandControl = NewFrame, NewFrame
local subtitle, titleCards = NewFrame(), 0
ns.UI_CreateStandardTabTitleCard = function()
    titleCards = titleCards + 1
    return NewFrame(), nil, { _wnSubtitleFs = subtitle }
end
ns.UI_GetAccentHexColor = function() return "ffffff" end
ns.UI_ComputeTitleToolbarReserve = function() return 100 end
ns.UI_GetTitleCardToolbarMetrics = function() return { filterW = 96 } end
ns.UI_BuildCharacterSortOptions = function() return {} end
ns.UI_CreateCharacterTabAdvancedFilterButton = NewFrame
ns.UI_MeasureCharacterIdentityWidth = function() return 80 end
ns.PvE_ResolveNameColumnWidth = function(w) return w end
ns.PvE_ComputeInlineColumnsStartPx = function() return 300 end
ns.PvEUI_ApplyCharacterListRowChrome = function(_, head, char) head.name = char.name end
ns.UI_SectionPool = { BeginPass = function() end, HeaderOpts = function(_, _, o) return o end, Remember = function() end }
ns.UI_CreateCollapsibleHeader = function(_, text, _, open, onToggle)
    local h = NewFrame()
    h.title, h.open, h.toggle = text, open, onToggle
    return h, NewFrame(), NewFrame(), NewFrame()
end
local committed, emptyCard, tooltip
ns.UI_BeginTabChromeLayout = function() return { headerParent = NewFrame() } end
ns.UI_PageStack_Place = function() return 72 end
ns.UI_CommitTabFixedHeader = function(_, y) committed = y end
ns.UI_GetMainTabLayoutMetrics = function() return { sideMargin = 12, bodyWidth = 1000 } end
ns.UI_GetTabScrollContentStartY = function() return 8 end
ns.UI_CreateEmptyStateCard = function(_, key) emptyCard = key return nil, 90 end
ns.UI_ShowTooltip = function(_, d) tooltip = d end
local visible, headers = {}, {}
ns.VirtualListModule = { SetupVirtualList = function(_, host, _, flat, opts)
    for i = #visible, 1, -1 do opts.releaseRowFn(visible[i]) visible[i] = nil end
    headers = {}
    for i = 1, #flat do
        if flat[i].type == "header" then
            headers[#headers + 1] = opts.createHeaderFn(host, flat[i], i)
        else
            local r = opts.createRowFn(host, flat[i], i)
            visible[#visible + 1] = r
            opts.populateRowFn(r, flat[i], i)
        end
    end
end }
Load("Modules/UI/PastExpansionsUI.lua")
local mainFrame = NewFrame()
mainFrame.currentTab = "pastExpansions"
WN.UI = { mainFrame = mainFrame }
local height = WN:DrawPastExpansionsTab(NewFrame())
check(#visible == 3 and #headers == 1 and committed == 72, "three rows in one section under the title", #visible)
check(mainFrame._pastExpansionsStrip.columns == #VM.COLUMNS and mainFrame._pastExpansionsMinScrollWidth > 300, "column header and scroll width")
check(subtitle.text:find("2 of 3", 1, true), "subtitle", subtitle.text)
check(visible[1].cells[1].top.text == "Kyrian" and visible[1].cells[2].top.text == "42 / 80" and visible[1].head.name == "A", "cells are painted", visible[1].cells[1].top.text)
check(visible[3].cells[1].bottom.text:find("77", 1, true) and not visible[3].cells[3].bottom.shown, "the currency is the second line")
check(#visible[1].lines == 0, "rows start closed")
n = #sent
visible[1].head.scripts.OnClick(visible[1].head)
Advance(1)
check(#sent == n + 1 and sent[#sent][2].tab == "pastExpansions", "a click requests one repaint")
local opened = WN:DrawPastExpansionsTab(NewFrame())
local open
for i = 1, 3 do if visible[i]._wnCharKey == "A" then open = visible[i] end end
check(opened > height and #open.lines > 5 and open.lines[1].group.text == "Shadowlands", "the open row is taller and lists its details", #open.lines)
open.lines[1].scripts.OnEnter(open.lines[1])
check(tooltip and tooltip.title == "Covenant", "a cut-off line shows its full text in a tooltip")
local before = created
for _ = 1, 5 do WN:DrawPastExpansionsTab(NewFrame()) end
check(titleCards == 1, "the title card is kept across repaints", titleCards)
check(created - before <= 5 * 7, "repaints reuse the rows", created - before)
open.head.scripts.OnClick(open.head)
check(WN:DrawPastExpansionsTab(NewFrame()) == height, "a second click closes it")
for i = 1, 3 do
    if visible[i]._wnCharKey ~= "A" then
        for _, line in ipairs(visible[i].lines) do check(not line.shown, "a reused row hides the other character's lines") end
    end
end
local realKey = ns.CharacterService.IsLoggedInCharacterRow
ns.CharacterService.IsLoggedInCharacterRow = function(_, _, key) return key == "B" end
check(WN:DrawPastExpansionsTab(NewFrame()) > height, "the logged-in character starts open")
for i = 1, 3 do if visible[i]._wnCharKey == "B" then open = visible[i] end end
open.head.scripts.OnClick(open.head)
check(WN:DrawPastExpansionsTab(NewFrame()) == height, "and one click closes it")
ns.CharacterService.IsLoggedInCharacterRow = realKey
Advance(1)
headers[1].toggle(false)
WN:DrawPastExpansionsTab(NewFrame())
check(#visible == 0 and WN.db.profile.ui.pastExpCharactersExpanded == false, "a closed section hides its rows and is remembered")
headers[1].toggle(true)
Advance(1)
local function Repaints(event, arg)
    local from = #sent
    messages[event](event, arg)
    Advance(1)
    return #sent - from
end
check(Repaints("CC", 1813) == 1 and Repaints("CC", nil) == 1 and Repaints("CR") == 1, "a shown currency, a batch and a finished scan repaint the open tab")
check(Repaints("CC", 3465) == 0, "another currency does not")
mainFrame.currentTab = "chars"
check(Repaints("CC", 1813) == 0 and Repaints("CR") == 0, "currency changes do not repaint another tab")
n = #sent
ns.PastExpansionsUI.RequestRepaint()
Advance(1)
check(#sent == n, "no repaint while another tab is open")
local all = WN.GetAllCharacters
function WN:GetAllCharacters() return {} end
check(WN:DrawPastExpansionsTab(NewFrame()) == 98 and emptyCard == "pastExpansions", "empty state without tracked characters")
WN.GetAllCharacters = all

print("Merge, module toggle, tracking")
local a = { pastExpansions = { scannedAt = 10, heart = 50, covenant = { active = 1, renown = { [1] = 5 }, renownMax = {}, soulbinds = {}, sanctum = {} } } }
local b = { pastExpansions = { scannedAt = 20, covenant = { active = 3, renown = { [3] = 9 }, renownMax = {}, soulbinds = {}, sanctum = {} } } }
ns.PastExpansionsService.MergeRows(a, b)
check(a.pastExpansions.covenant.active == 3 and a.pastExpansions.heart == 50 and a.pastExpansions.covenant.renown[1] == 5, "newer scan wins, older-only values survive")
enabled = false
S.covenant, S.renown = 1, 60
events.SOULBIND_ACTIVATED(nil, 7)
Advance(2)
check(Cov().renown[1] == 42, "a disabled module reads nothing")
enabled = true
messages.MT("MT", "pastExpansions", true)
check(Cov().renown[1] == 60, "enabling it reads at once")
characters.Z = { pastExpansions = {} }
messages.CT("CT", { charKey = "Z", isTracked = false })
check(characters.Z.pastExpansions == nil and P() ~= nil, "untracking an offline character drops its data only")
tracked = false
events.SOULBIND_ACTIVATED(nil, 7)
Advance(2)
check(P() == nil, "an untracked logged-in character keeps no data")

-- Hidden while it is work in progress (Capabilities.lua): every entry point asks this one flag.
local capNs = {}
assert(loadfile("Modules/Capabilities.lua"))("WarbandNexus", capNs)
check(capNs.Capabilities:Supports("pastExpansions") == false, "the tab is hidden on Retail")
check(capNs.Capabilities:Supports("pveTab") == true, "the other tabs are not")

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
