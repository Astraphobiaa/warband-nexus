--[[
    PastExpansionsViewModel_Details: the lines of an open row on the Retail Legacy tab.

    Every feature has its line on every character, so a missing one reads "None", "Not found" or "Not recorded"
    instead of not being mentioned. Reads the stored row only; no frames.
]]
local _, ns = ...
local VM = assert(ns.PastExpansionsViewModel, "PastExpansionsViewModel_Details: load Modules/PastExpansionsViewModel.lua first")
local R = ns.PastExpansionsReaders
local L, Text = VM.L, VM.Text
local format = string.format
local EMPTY = {}

local SANCTUM_FEATURES = {  -- Enum.GarrTalentFeatureType, in Sanctum order
    { 1, "PASTEXP_SANCTUM_ANIMA", "Anima Conductor" },
    { 2, "PASTEXP_SANCTUM_TRAVEL", "Travel Network" },
    { 3, "PASTEXP_SANCTUM_ADVENTURES", "Adventures" },
    { 4, "PASTEXP_SANCTUM_RESERVOIR", "Reservoir" },
    { 5, "PASTEXP_SANCTUM_UNIQUE", "Covenant feature" },
}

--- `value` nil = missing; `confirmed` = the client said so, which reads "None" instead of "Not found".
local function Add(out, label, value, role, confirmed)
    -- The expansion name is written once, on its first line.
    out[#out + 1] = { group = out.group, label = label, value = value or Text.Missing(out.scanned, confirmed),
        role = value and role or (not value and "Dim" or nil) }
    out.group = nil
end

local function AddResearch(out, t, now)
    local text = Text.Timer(t.researchReady, t.researchActive, t.researchNext, now)
    if text then Add(out, L("PASTEXP_RESEARCH", "Research"), text, t.researchReady > 0 and "good" or nil) end
end

--- Missions, followers and work orders; research only while there is any.
local function AddGarrison(out, g, now, missionLabel, followerLabel, hasOrders)
    local t = VM.GarrisonTimers(g or EMPTY, now)
    Add(out, missionLabel, Text.Timer(t.missionsReady, t.missionsActive, t.missionsNext, now),
        t.missionsReady > 0 and "good" or nil, not g or g.missions ~= nil)
    if followerLabel then
        Add(out, followerLabel, g and g.followers and Text.OfMax(g.followers, g.followerCap), nil, not g)
    end
    if t.ordersTotal > 0 then
        local text = format("%d / %d", t.ordersReady, t.ordersTotal)
        if t.ordersNext then
            text = text .. ", " .. format(L("PASTEXP_NEXT_FMT", "next in %s"), Text.TimeLeft(t.ordersNext, now))
        end
        Add(out, L("PASTEXP_WORK_ORDERS", "Work orders"), text, t.ordersReady > 0 and "good" or nil)
    elseif hasOrders then
        Add(out, L("PASTEXP_WORK_ORDERS", "Work orders"), nil, nil, not g or g.orders ~= nil)
    end
    AddResearch(out, t, now)
end

--- Every currency of the expansion the character holds.
local function AddCurrencies(out, expansion, quantityFn)
    if not quantityFn then return end
    local parts = {}
    for _, id in ipairs(VM.CURRENCIES[expansion]) do
        local quantity = quantityFn(id)
        if quantity and quantity > 0 then
            local name, icon = R.CurrencyInfo(id)
            if name then
                local mark = icon and format("|T%d:14:14:0:0:64:64:5:59:5:59|t ", icon) or ""
                parts[#parts + 1] = format("%s%s %s", mark, name, (ns.UI_FormatNumber or tostring)(quantity))
            end
        end
    end
    if #parts > 0 then Add(out, L("TAB_CURRENCIES", "Currencies"), table.concat(parts, "   ")) end
end

local function SanctumText(sanctum)
    local parts = {}
    for _, def in ipairs(SANCTUM_FEATURES) do
        local f = sanctum[def[1]]
        if f then parts[#parts + 1] = format("%s %d/%d", L(def[2], def[3]), f.done, f.max) end
    end
    return table.concat(parts, ", ")
end

local function AddShadowlands(out, data, now)
    local c = data.covenant and data.covenant.active and data.covenant
    local none = data.noCovenant
    Add(out, L("PASTEXP_COVENANT", "Covenant"), c and VM.CovenantName(c.active), nil, none)
    local parts = {}
    for _, id in ipairs(c and VM.COVENANT_IDS or EMPTY) do
        parts[#parts + 1] = format("%s %s", VM.CovenantName(id), Text.OfMax(c.renown[id], c.renownMax[id]))
    end
    Add(out, L("PASTEXP_RENOWN", "Renown"), c and table.concat(parts, "  |  "), nil, none)
    parts = {}
    local binds = c and c.soulbinds[c.active]
    for _, id in ipairs(Text.SortedKeys(binds)) do
        if binds[id] then
            parts[#parts + 1] = Text.SoulbindName(id) .. (id == c.soulbind and " (" .. L("PASTEXP_ACTIVE", "active") .. ")" or "")
        end
    end
    Add(out, L("PASTEXP_SOULBINDS", "Soulbinds"), #parts > 0 and table.concat(parts, ", ") or nil, nil, none)
    local sanctum = c and c.sanctum[c.active]
    if c and not sanctum then
        Add(out, L("PASTEXP_SANCTUM", "Sanctum"),
            L("PASTEXP_SANCTUM_VISIT", "Visit your Sanctum on this character to record its upgrades"), "Dim")
    else
        Add(out, L("PASTEXP_SANCTUM", "Sanctum"), sanctum and SanctumText(sanctum), nil, none)
    end
    AddResearch(out, VM.GarrisonTimers(Text.SanctumResearch(c), now), now)
    local gaps = VM.CovenantGaps(c)
    if #gaps > 0 then Add(out, L("PASTEXP_MISSING", "Missing"), table.concat(gaps, ", "), "warn") end
    Add(out, L("PASTEXP_CONDUITS", "Conduits"), data.conduits and tostring(data.conduits))
    Add(out, L("PASTEXP_CYPHER", "Cypher level"), data.cypher and Text.OfMax(data.cypher, data.cypherMax))
end

--- Detail lines, newest expansion first. Built only for open rows.
function VM.BuildDetails(data, now, quantityFn)
    local out = { scanned = data.scannedAt ~= nil }
    local garrison = data.garrison or EMPTY
    local missions, followers = L("PASTEXP_MISSIONS", "Missions"), L("PASTEXP_FOLLOWERS", "Active followers")

    if not out.scanned then
        Add(out, L("PASTEXP_UNREAD", "Not recorded"), L("PASTEXP_LOGIN", "Log in to this character to record its progress"), "warn")
    end
    out.group = _G.EXPANSION_NAME8 or "Shadowlands"
    AddShadowlands(out, data, now)
    AddGarrison(out, garrison[111], now, L("PASTEXP_ADVENTURES", "Adventures"), L("PASTEXP_COMPANIONS", "Companions"))
    AddCurrencies(out, "shadowlands", quantityFn)

    out.group = _G.EXPANSION_NAME7 or "Battle for Azeroth"
    Add(out, L("PASTEXP_HEART_LONG", "Heart of Azeroth"), data.heart and Text.Level(data.heart))
    Add(out, L("PASTEXP_ESSENCES", "Essences"), data.essences and Text.OfMax(data.essences, data.essencesMax))
    AddGarrison(out, garrison[9], now, L("PASTEXP_WAR_TABLE", "War Table"), followers)
    AddCurrencies(out, "bfa", quantityFn)

    out.group = _G.EXPANSION_NAME6 or "Legion"
    local names = {}
    for _, itemID in ipairs(Text.SortedKeys(data.artifacts)) do
        local a = data.artifacts[itemID]
        names[#names + 1] = format("%s %d", a.name or L("PASTEXP_ARTIFACT", "Artifact"), a.rank)
    end
    Add(out, L("PASTEXP_ARTIFACTS", "Artifacts"), #names > 0 and table.concat(names, ", ")
        or out.scanned and L("PASTEXP_ARTIFACT_EQUIP", "Equip an artifact weapon on this character to record it") or nil,
        #names == 0 and "Dim" or nil)
    local tree = garrison[3] and garrison[3].tree
    Add(out, L("PASTEXP_ORDER_HALL", "Order Hall"), tree and Text.OfMax(tree.done, tree.max), nil, not garrison[3])
    AddGarrison(out, garrison[3], now, missions, followers, true)
    AddCurrencies(out, "legion", quantityFn)

    out.group = _G.EXPANSION_NAME5 or "Warlords of Draenor"
    local level = garrison[2] and garrison[2].level
    Add(out, L("PASTEXP_GARRISON", "Garrison"), level and Text.Level(level), nil, not garrison[2])
    AddGarrison(out, garrison[2], now, missions, followers, true)
    AddCurrencies(out, "warlords", quantityFn)
    return out
end
