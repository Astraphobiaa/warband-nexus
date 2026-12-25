--[[
    PastExpansionsViewModel: turns stored pastExpansions rows into what the Retail Legacy tab draws.

    Reads SavedVariables only: pastExpansions (PastExpansionsService) and the stored currencies, which most
    characters already have from before this tab existed. The reader table is used for static names and icons.
    No frames and no colors here: ink is a role name ("Bright", "Dim", "good", "warn") the view resolves.

        row = { char, key, scanned, ready = n, nextAt = time|nil,
                cells = { [columnKey] = { main = text|nil, currency = { icon, quantity }|nil, role } },
                details = { { group = text|nil, label, value, role }, ... } }

    Unknown is never shown as zero: "?" = not recorded yet, "-" = this character does not have it.
]]
local _, ns = ...
local R = assert(ns.PastExpansionsReaders, "PastExpansionsViewModel: load Modules/PastExpansionsReaders.lua first")
local format, floor = string.format, math.floor
local type, pairs = type, pairs

local VM = {}
ns.PastExpansionsViewModel = VM

VM.COVENANT_IDS = { 1, 2, 3, 4 } -- Enum.CovenantType: Kyrian, Venthyr, Night Fae, Necrolord
VM.COLUMNS = { "warlords", "legion", "bfa", "shadowlands", "ready" }

-- Currencies by expansion, as grouped by the game's own currency list. The first one is the column's
-- currency: it gives the header its icon and is on every row.
VM.CURRENCIES = {
    warlords = { 824, 823, 1101 },
    legion = { 1220, 1155, 1508, 1533, 1342, 1226, 1275 },
    bfa = { 1560, 1710, 1721, 1718, 1719, 1755, 1803 },
    shadowlands = { 1813, 1767, 1828, 1906, 1931, 1885, 1820, 1904, 1979, 2009, 1816, 1977, 1819 },
}
local UNKNOWN, NONE = "?", "-"
local EMPTY = {}
local SANCTUM_FEATURES = {  -- Enum.GarrTalentFeatureType, in Sanctum order
    { 1, "PASTEXP_SANCTUM_ANIMA", "Anima Conductor" },
    { 2, "PASTEXP_SANCTUM_TRAVEL", "Travel Network" },
    { 3, "PASTEXP_SANCTUM_ADVENTURES", "Adventures" },
    { 4, "PASTEXP_SANCTUM_RESERVOIR", "Reservoir" },
    { 5, "PASTEXP_SANCTUM_UNIQUE", "Covenant feature" },
}

local function L(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" and v ~= key then return v end
    return fallback
end
VM.L = L

function VM.ColumnLabel(key)
    if key == "warlords" then return _G.EXPANSION_NAME5 or "Warlords of Draenor" end
    if key == "legion" then return _G.EXPANSION_NAME6 or "Legion" end
    if key == "bfa" then return _G.EXPANSION_NAME7 or "Battle for Azeroth" end
    if key == "shadowlands" then return _G.EXPANSION_NAME8 or "Shadowlands" end
    return L("PASTEXP_READY", "Ready")
end

local shownCurrencies = {}
for _, list in pairs(VM.CURRENCIES) do
    for i = 1, #list do shownCurrencies[list[i]] = true end
end

--- True when the tab shows this currency; a message without an ID is a batch and may hold any of them.
function VM.ShowsCurrency(currencyID)
    return type(currencyID) ~= "number" or shownCurrencies[currencyID] == true
end

--- Icon file ID of a column's currency; nil for the Ready column.
function VM.ColumnIcon(key)
    local list = VM.CURRENCIES[key]
    return list and select(2, R.CurrencyInfo(list[1]))
end

function VM.CovenantName(id)
    return R.CovenantName(id) or format("%s %d", L("PASTEXP_COVENANT", "Covenant"), id)
end

local function SoulbindName(id)
    return R.SoulbindName(id) or format("%s %d", L("PASTEXP_SOULBIND", "Soulbind"), id)
end

local function OfMax(value, max)
    if not value then return UNKNOWN end
    return max and format("%d / %d", value, max) or tostring(value)
end

local function SortedKeys(map)
    local keys = {}
    for k in pairs(map or EMPTY) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

-- Timers: everything that finishes while the character is offline is worked out from stored times

--- Finished orders at `now`, and when the next one finishes.
function VM.OrderProgress(order, now)
    local ready, total = order.ready or 0, order.total or 0
    local startAt, duration = order.startAt, order.duration
    if ready >= total or not startAt or not duration or startAt <= 0 or duration <= 0 then return ready, nil end
    local finished = math.max(0, floor((now - startAt) / duration))
    ready = math.min(total, ready + finished)
    return ready, ready < total and startAt + (finished + 1) * duration or nil
end

local function Earlier(a, b)
    if not a then return b end
    return b and math.min(a, b) or a
end

--- Missions, work orders and research of one garrison at `now`.
function VM.GarrisonTimers(g, now)
    local t = { missionsReady = 0, missionsActive = 0, ordersReady = 0, ordersTotal = 0, researchReady = 0, researchActive = 0 }
    for _, m in ipairs(g.missions or EMPTY) do
        if (m.endAt or 0) <= now then
            t.missionsReady = t.missionsReady + 1
        else
            t.missionsActive = t.missionsActive + 1
            t.missionsNext = Earlier(t.missionsNext, m.endAt)
        end
    end
    for _, o in ipairs(g.orders or EMPTY) do
        local ready, nextAt = VM.OrderProgress(o, now)
        t.ordersReady = t.ordersReady + ready
        t.ordersTotal = t.ordersTotal + (o.total or 0)
        t.ordersNext = Earlier(t.ordersNext, nextAt)
    end
    for _, r in ipairs(g.research or EMPTY) do
        if (r.endAt or 0) <= now then
            t.researchReady = t.researchReady + 1
        else
            t.researchActive = t.researchActive + 1
            t.researchNext = Earlier(t.researchNext, r.endAt)
        end
    end
    t.ready = t.missionsReady + t.ordersReady + t.researchReady
    t.nextAt = Earlier(Earlier(t.missionsNext, t.ordersNext), t.researchNext)
    return t
end

--- Research in the active covenant's Sanctum, in the shape GarrisonTimers takes.
local function SanctumResearch(c)
    local list = {}
    for _, f in pairs(c and c.active and c.sanctum and c.sanctum[c.active] or EMPTY) do
        for _, r in ipairs(f.research or EMPTY) do list[#list + 1] = r end
    end
    return { research = list }
end

local function TimeLeft(at, now)
    local RS = ns.ResetService
    return RS and RS.FormatTimeRemaining and RS.FormatTimeRemaining(at - now) or tostring(at - now)
end

--- "2 ready, 1 in progress, next in 3 hr", or nil when there is nothing.
local function TimerText(ready, active, nextAt, now)
    local parts = {}
    if ready > 0 then parts[#parts + 1] = format(L("PASTEXP_READY_FMT", "%d ready"), ready) end
    if active > 0 then parts[#parts + 1] = format(L("PASTEXP_ACTIVE_FMT", "%d in progress"), active) end
    if nextAt then parts[#parts + 1] = format(L("PASTEXP_NEXT_FMT", "next in %s"), TimeLeft(nextAt, now)) end
    return #parts > 0 and table.concat(parts, ", ") or nil
end

-- Confirmed gaps of the active covenant (unknown values never count)

function VM.CovenantGaps(c)
    local gaps = {}
    local id = c and c.active
    if not id then return gaps end
    local renown, max = c.renown and c.renown[id], c.renownMax and c.renownMax[id]
    if renown and max and renown < max then
        gaps[#gaps + 1] = format("%s %d / %d", L("PASTEXP_RENOWN", "Renown"), renown, max)
    end
    local locked = 0
    for _, unlocked in pairs(c.soulbinds and c.soulbinds[id] or EMPTY) do
        if unlocked == false then locked = locked + 1 end
    end
    if locked > 0 then gaps[#gaps + 1] = format(L("PASTEXP_LOCKED_SOULBINDS_FMT", "%d soulbinds locked"), locked) end
    local open = 0
    for _, f in pairs(c.sanctum and c.sanctum[id] or EMPTY) do
        if f.done < f.max then open = open + 1 end
    end
    if open > 0 then gaps[#gaps + 1] = format(L("PASTEXP_OPEN_UPGRADES_FMT", "%d Sanctum upgrades unfinished"), open) end
    return gaps
end

-- Row cells

--- Column currency of a character; nil = never read.
local function ColumnCurrency(column, quantityFn)
    local id = VM.CURRENCIES[column][1]
    local quantity = quantityFn and quantityFn(id)
    return quantity and { icon = VM.ColumnIcon(column), quantity = quantity }
end

local function BestArtifact(data)
    local best
    for _, a in pairs(data.artifacts or EMPTY) do
        if not best or a.rank > best.rank or (a.rank == best.rank and a.itemID < best.itemID) then best = a end
    end
    return best
end

local function ArtifactText(a)
    return format("%s %d", a.name or L("PASTEXP_ARTIFACT", "Artifact"), a.rank)
end

local CELLS = {}

function CELLS.warlords(data)
    local g = data.garrison and data.garrison[2]
    if not g then return end
    local label = L("PASTEXP_GARRISON", "Garrison")
    return { main = g.level and format("%s %d", label, g.level) or label }
end

function CELLS.legion(data)
    local g, artifact = data.garrison and data.garrison[3], BestArtifact(data)
    if not g and not artifact then return end
    if not g then return artifact and { main = ArtifactText(artifact) } end
    local main = L("PASTEXP_ORDER_HALL", "Order Hall")
    if g.tree then main = format("%s %d / %d", main, g.tree.done, g.tree.max) end
    return { main = main }
end

function CELLS.bfa(data)
    local g = data.garrison and data.garrison[9]
    if not (data.heart or data.essences or g) then return end
    return { main = data.heart and format("%s %d", L("PASTEXP_HEART", "Heart"), data.heart)
        or L("PASTEXP_WAR_TABLE", "War Table") }
end

function CELLS.shadowlands(data)
    local c = data.covenant
    if not (c and c.active) then return end
    local id = c.active
    local main = format("%s %s", VM.CovenantName(id), OfMax(c.renown[id], c.renownMax[id]))
    return { main = main,
        role = #VM.CovenantGaps(c) == 0 and c.renown[id] and c.renownMax[id] and "good" or nil }
end

-- Expanded row

local function AddDetail(out, group, label, value, role)
    if not value then return end
    -- The expansion name is written once, on its first line.
    local shown = group ~= out.group and group or nil
    out.group = group
    out[#out + 1] = { group = shown, label = label, value = value, role = role }
end

local function AddResearchDetail(out, group, t, now)
    AddDetail(out, group, L("PASTEXP_RESEARCH", "Research"), TimerText(t.researchReady, t.researchActive, t.researchNext, now),
        t.researchReady > 0 and "good" or nil)
end

local function AddGarrisonDetails(out, group, g, now, missionLabel, followerLabel)
    if not g then return end
    local t = VM.GarrisonTimers(g, now)
    AddDetail(out, group, missionLabel, TimerText(t.missionsReady, t.missionsActive, t.missionsNext, now),
        t.missionsReady > 0 and "good" or nil)
    if t.ordersTotal > 0 then
        local text = format("%d / %d", t.ordersReady, t.ordersTotal)
        if t.ordersNext then
            text = text .. ", " .. format(L("PASTEXP_NEXT_FMT", "next in %s"), TimeLeft(t.ordersNext, now))
        end
        AddDetail(out, group, L("PASTEXP_WORK_ORDERS", "Work orders"), text, t.ordersReady > 0 and "good" or nil)
    end
    AddResearchDetail(out, group, t, now)
    if g.followers then AddDetail(out, group, followerLabel, OfMax(g.followers, g.followerCap)) end
end

--- Every currency of the expansion the character holds.
local function AddCurrencyDetails(out, group, column, quantityFn)
    if not quantityFn then return end
    local parts = {}
    for _, id in ipairs(VM.CURRENCIES[column]) do
        local quantity = quantityFn(id)
        if quantity and quantity > 0 then
            local name, icon = R.CurrencyInfo(id)
            if name then
                local mark = icon and format("|T%d:14:14:0:0:64:64:5:59:5:59|t ", icon) or ""
                parts[#parts + 1] = format("%s%s %s", mark, name, (ns.UI_FormatNumber or tostring)(quantity))
            end
        end
    end
    if #parts > 0 then AddDetail(out, group, L("TAB_CURRENCIES", "Currencies"), table.concat(parts, "   ")) end
end

local function AddCovenantDetails(out, group, data, now)
    local c = data.covenant
    if c and c.active then
        local parts = {}
        for _, id in ipairs(VM.COVENANT_IDS) do
            parts[#parts + 1] = format("%s %s", VM.CovenantName(id), OfMax(c.renown[id], c.renownMax[id]))
        end
        AddDetail(out, group, L("PASTEXP_RENOWN", "Renown"), table.concat(parts, "  |  "))
        parts = {}
        local binds = c.soulbinds[c.active]
        for _, id in ipairs(SortedKeys(binds)) do
            if binds[id] then parts[#parts + 1] = SoulbindName(id) end
        end
        if #parts > 0 then AddDetail(out, group, L("PASTEXP_SOULBINDS", "Soulbinds"), table.concat(parts, ", ")) end
        local sanctum = c.sanctum[c.active]
        if sanctum then
            parts = {}
            for _, def in ipairs(SANCTUM_FEATURES) do
                local f = sanctum[def[1]]
                if f then parts[#parts + 1] = format("%s %d/%d", L(def[2], def[3]), f.done, f.max) end
            end
            AddDetail(out, group, L("PASTEXP_SANCTUM", "Sanctum"), table.concat(parts, ", "))
            AddResearchDetail(out, group, VM.GarrisonTimers(SanctumResearch(c), now), now)
        else
            AddDetail(out, group, L("PASTEXP_SANCTUM", "Sanctum"),
                L("PASTEXP_SANCTUM_VISIT", "Visit your Sanctum on this character to record its upgrades"), "Dim")
        end
        local gaps = VM.CovenantGaps(c)
        if #gaps > 0 then AddDetail(out, group, L("PASTEXP_MISSING", "Missing"), table.concat(gaps, ", "), "warn") end
    end
    if data.conduits then AddDetail(out, group, L("PASTEXP_CONDUITS", "Conduits"), tostring(data.conduits)) end
    if data.cypher then AddDetail(out, group, L("PASTEXP_CYPHER", "Cypher level"), OfMax(data.cypher, data.cypherMax)) end
    AddGarrisonDetails(out, group, data.garrison and data.garrison[111], now,
        L("PASTEXP_ADVENTURES", "Adventures"), L("PASTEXP_COMPANIONS", "Companions"))
end

--- Detail lines, newest expansion first. Built only for expanded rows.
function VM.BuildDetails(data, now, quantityFn)
    local out = {}
    local garrison = data.garrison or EMPTY
    local missions, followers = L("PASTEXP_MISSIONS", "Missions"), L("PASTEXP_FOLLOWERS", "Active followers")

    if not data.scannedAt then
        out[1] = { label = L("PASTEXP_UNREAD", "Not recorded"), role = "warn",
            value = L("PASTEXP_LOGIN", "Log in to this character to record its progress") }
    end
    local sl = VM.ColumnLabel("shadowlands")
    AddCovenantDetails(out, sl, data, now)
    AddCurrencyDetails(out, sl, "shadowlands", quantityFn)

    local bfa = VM.ColumnLabel("bfa")
    if data.heart then
        AddDetail(out, bfa, L("PASTEXP_HEART_LONG", "Heart of Azeroth"), format(L("PASTEXP_LEVEL_FMT", "Level %d"), data.heart))
    end
    if data.essences then
        AddDetail(out, bfa, L("PASTEXP_ESSENCES", "Essences"), OfMax(data.essences, data.essencesMax))
    end
    AddGarrisonDetails(out, bfa, garrison[9], now, missions, followers)
    AddCurrencyDetails(out, bfa, "bfa", quantityFn)

    local legion = VM.ColumnLabel("legion")
    local names = {}
    for _, itemID in ipairs(SortedKeys(data.artifacts)) do names[#names + 1] = ArtifactText(data.artifacts[itemID]) end
    if #names > 0 then AddDetail(out, legion, L("PASTEXP_ARTIFACTS", "Artifacts"), table.concat(names, ", ")) end
    local tree = garrison[3] and garrison[3].tree
    if tree then AddDetail(out, legion, L("PASTEXP_ORDER_HALL", "Order Hall"), OfMax(tree.done, tree.max)) end
    AddGarrisonDetails(out, legion, garrison[3], now, missions, followers)
    AddCurrencyDetails(out, legion, "legion", quantityFn)

    local wod = VM.ColumnLabel("warlords")
    if garrison[2] and garrison[2].level then
        AddDetail(out, wod, L("PASTEXP_GARRISON", "Garrison"), format(L("PASTEXP_LEVEL_FMT", "Level %d"), garrison[2].level))
    end
    AddGarrisonDetails(out, wod, garrison[2], now, missions, followers)
    AddCurrencyDetails(out, wod, "warlords", quantityFn)

    out.group = nil
    if #out == 0 then
        out[1] = { label = "", role = "Dim", value = L("PASTEXP_NOTHING", "No past expansion progress on this character") }
    end
    return out
end

--- One character. `expanded` also builds the detail lines. `quantityFn(currencyID)` = stored amount or nil.
function VM.BuildRow(char, key, now, expanded, quantityFn)
    local data = type(char.pastExpansions) == "table" and char.pastExpansions or EMPTY
    local scanned = data.scannedAt ~= nil
    local row = { char = char, key = key, scanned = scanned, ready = 0, cells = {}, expanded = expanded or false }
    local function AddTimers(g)
        local t = VM.GarrisonTimers(g, now)
        row.ready = row.ready + t.ready
        row.nextAt = Earlier(row.nextAt, t.nextAt)
    end
    for _, g in pairs(data.garrison or EMPTY) do AddTimers(g) end
    AddTimers(SanctumResearch(data.covenant))
    for i = 1, #VM.COLUMNS do
        local column = VM.COLUMNS[i]
        if CELLS[column] then
            local cell = CELLS[column](data) or {}
            cell.currency = ColumnCurrency(column, quantityFn)
            if not cell.main and not cell.currency then
                cell.main, cell.role = scanned and NONE or UNKNOWN, "Dim"
            end
            row.cells[column] = cell
        end
    end
    if row.ready > 0 then
        row.cells.ready = { main = format(L("PASTEXP_READY_FMT", "%d ready"), row.ready), role = "good" }
    elseif row.nextAt then
        row.cells.ready = { main = TimeLeft(row.nextAt, now) }
    else
        row.cells.ready = { main = scanned and NONE or L("PASTEXP_UNREAD", "Not recorded"), role = "Dim" }
    end
    if expanded then row.details = VM.BuildDetails(data, now, quantityFn) end
    return row
end
