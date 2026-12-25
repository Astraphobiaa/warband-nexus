--[[
    PastExpansionsViewModel: turns stored pastExpansions rows into what the Retail Legacy tab draws.

    Reads SavedVariables only: pastExpansions (PastExpansionsService) and the stored currencies, which most
    characters already have from before this tab existed. The reader table is used for static names and icons.
    No frames and no colors here: ink is a role name ("Bright", "Dim", "good", "warn") the view resolves.

        row = { char, key, scanned, ready = n, nextAt = time|nil,
                cells = { [columnKey] = { main, sub = text|nil, currency = { icon, quantity }|nil, role } },
                details = { { group = text|nil, label, value, role }, ... } }

    Unknown is never shown as zero or "None": a character that was not scanned says "Not recorded".
]]
local _, ns = ...
local R = assert(ns.PastExpansionsReaders, "PastExpansionsViewModel: load Modules/PastExpansionsReaders.lua first")
local format, floor = string.format, math.floor
local type, pairs = type, pairs

local VM = {}
ns.PastExpansionsViewModel = VM

VM.COVENANT_IDS = { 1, 2, 3, 4 } -- Enum.CovenantType: Kyrian, Venthyr, Night Fae, Necrolord
VM.COLUMNS = { "covenant", "renown", "heart", "orderHall", "garrison", "ready" }

-- Currency under a column's progress, and the currency whose icon the header takes.
local COLUMN_CURRENCY = { covenant = 1813, heart = 1560, orderHall = 1220, garrison = 824 }
local COLUMN_ICON = { covenant = 1813, renown = 1822, heart = 1560, orderHall = 1220, garrison = 824 }

-- Currencies by expansion, as grouped by the game's own currency list (open rows).
VM.CURRENCIES = {
    warlords = { 824, 823, 1101 },
    legion = { 1220, 1155, 1508, 1533, 1342, 1226, 1275 },
    bfa = { 1560, 1710, 1721, 1718, 1719, 1755, 1803 },
    shadowlands = { 1813, 1767, 1828, 1906, 1931, 1885, 1820, 1904, 1979, 2009, 1816, 1977, 1819 },
}
local UNKNOWN = "?"
local EMPTY = {}

local function L(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" and v ~= key then return v end
    return fallback
end
VM.L = L

function VM.ColumnLabel(key)
    if key == "covenant" then return L("PASTEXP_COVENANT", "Covenant") end
    if key == "renown" then return L("PASTEXP_RENOWN", "Renown") end
    if key == "heart" then return L("PASTEXP_HEART_LONG", "Heart of Azeroth") end
    if key == "orderHall" then return L("PASTEXP_ORDER_HALL", "Order Hall") end
    if key == "garrison" then return L("PASTEXP_GARRISON", "Garrison") end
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
    local id = COLUMN_ICON[key]
    return id and select(2, R.CurrencyInfo(id))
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

--- Column currency of a character; nil = never read, or a column without one.
local function ColumnCurrency(column, quantityFn)
    local id = COLUMN_CURRENCY[column]
    local quantity = id and quantityFn and quantityFn(id)
    return quantity and { icon = VM.ColumnIcon(column), quantity = quantity }
end

--- What a missing feature is called. "None" only when the client confirmed it, never for a failed read.
local function MissingText(scanned, confirmed)
    if not scanned then return L("PASTEXP_UNREAD", "Not recorded") end
    return confirmed and L("NONE_LABEL", "None") or L("PASTEXP_NOT_FOUND", "Not found")
end

--- Is a feature the character lacks confirmed missing? HasGarrison answers yes or no for the garrison types.
local function IsConfirmed(column, data)
    if column == "covenant" or column == "renown" then return data.noCovenant == true end
    return column == "orderHall" or column == "garrison"
end

local function LevelText(level)
    return format(L("PASTEXP_LEVEL_FMT", "Level %d"), level)
end

local CELLS = {}

function CELLS.covenant(data)
    local c = data.covenant
    if not (c and c.active) then return end
    return { main = VM.CovenantName(c.active) }
end

function CELLS.renown(data)
    local c = data.covenant
    local id = c and c.active
    if not id then return end
    return { main = OfMax(c.renown[id], c.renownMax[id]), sub = c.soulbind and SoulbindName(c.soulbind),
        role = #VM.CovenantGaps(c) == 0 and c.renown[id] and c.renownMax[id] and "good" or nil }
end

function CELLS.heart(data)
    return data.heart and { main = LevelText(data.heart) }
end

function CELLS.orderHall(data)
    local g = data.garrison and data.garrison[3]
    if not g then return end
    return { main = g.tree and OfMax(g.tree.done, g.tree.max) or UNKNOWN }
end

function CELLS.garrison(data)
    local g = data.garrison and data.garrison[2]
    if not g then return end
    return { main = g.level and LevelText(g.level) or UNKNOWN }
end

-- For PastExpansionsViewModel_Details.lua
VM.Text = { OfMax = OfMax, SortedKeys = SortedKeys, TimeLeft = TimeLeft, Timer = TimerText,
    SoulbindName = SoulbindName, SanctumResearch = SanctumResearch, Missing = MissingText, Level = LevelText }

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
            local cell = CELLS[column](data) or { main = MissingText(scanned, IsConfirmed(column, data)), role = "Dim" }
            cell.currency = ColumnCurrency(column, quantityFn)
            row.cells[column] = cell
        end
    end
    if row.ready > 0 then
        row.cells.ready = { main = format(L("PASTEXP_READY_FMT", "%d ready"), row.ready), role = "good" }
    elseif row.nextAt then
        row.cells.ready = { main = TimeLeft(row.nextAt, now) }
    else
        row.cells.ready = { main = MissingText(scanned, true), role = "Dim" }
    end
    if expanded then row.details = VM.BuildDetails(data, now, quantityFn) end
    return row
end
