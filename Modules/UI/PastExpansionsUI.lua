--[[
    Warband Nexus - Legacy tab, Retail (past-expansion progress per character)

    View only: everything drawn comes from PastExpansionsViewModel, which reads SavedVariables. No game API
    is called here. The tab key is "pastExpansions"; "legacy" is WoW Forever's own Legacy System (LegacyUI.lua),
    and the two are never on the same client.

      Title card, column header     fixed above the scroll area
      Summary card                  characters per covenant, covenants not at maximum, ready to collect
      One row per character         one cell per expansion; a click opens the detail lines
]]
local _, ns = ...
local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local VM = assert(ns.PastExpansionsViewModel, "PastExpansionsUI: load Modules/PastExpansionsViewModel.lua first")
local TK = ns.UI_TableKit
local FontManager = ns.FontManager

local PastExpansionsUI = {}
ns.PastExpansionsUI = PastExpansionsUI

local TAB = "pastExpansions"
local LAYOUT = {
    PAD = 10,
    GAP = 8,
    CHEVRON = 14,
    CLASS_ICON = 28,
    NAME_W = 150,
    ROW_H = 46,
    ROW_GAP = 4,
    HEADER_GAP = 6,
    SUMMARY_H = 54,
    DETAIL_LINE_H = 20,
    DETAIL_PAD = 8,
    DETAIL_GROUP_W = 150,
    DETAIL_LABEL_W = 130,
}
LAYOUT.NAME_X = LAYOUT.PAD + LAYOUT.CHEVRON + LAYOUT.GAP + LAYOUT.CLASS_ICON + LAYOUT.GAP
LAYOUT.COLUMNS_X = LAYOUT.NAME_X + LAYOUT.NAME_W + LAYOUT.GAP

local expanded = {}                 -- [charKey] = true; open rows, for this session
local columnWidths, columnOffsets = {}, {}
local refreshPending, wakeAt = false, nil

local function L(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" and v ~= key then return v end
    return fallback
end

-- Refresh: stored data changed, or something finished while the tab is open

local function IsTabVisible()
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    return mf and mf:IsShown() and mf.currentTab == TAB
end

function PastExpansionsUI.RequestRepaint()
    if refreshPending then return end
    refreshPending = true
    C_Timer.After(0, function()
        refreshPending = false
        if IsTabVisible() then
            WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, { tab = TAB, skipCooldown = true })
        end
    end)
end

WarbandNexus.RegisterMessage(PastExpansionsUI, E.CHARACTER_UPDATED, function(_, payload)
    if payload and payload.dataType == TAB and IsTabVisible() then PastExpansionsUI.RequestRepaint() end
end)

--- Repaint once when the next mission, order or research finishes (no event exists for offline characters).
local function ScheduleWake(rows)
    local nextAt
    for i = 1, #rows do
        local at = rows[i].nextAt
        if at and (not nextAt or at < nextAt) then nextAt = at end
    end
    if not nextAt or wakeAt == nextAt then return end
    wakeAt = nextAt
    C_Timer.After(math.max(1, nextAt - GetServerTime() + 1), function()
        if wakeAt ~= nextAt then return end
        wakeAt = nil
        PastExpansionsUI.RequestRepaint()
    end)
end

-- Text

local function SetInk(fs, role)
    if role == "good" then
        fs:SetTextColor(ns.UI_GetSemanticGreenColor())
    elseif role == "warn" then
        fs:SetTextColor(ns.UI_GetSemanticGoldColor())
    else
        ns.UI_SetTextColorRole(fs, role or "Bright")
    end
end

local function CreateText(parent, font, width)
    local fs = FontManager:CreateFontString(parent, font, "OVERLAY")
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    if width then fs:SetWidth(width) end
    return fs
end

-- Detail lines

local function LineOnEnter(line)
    if not line.value:IsTruncated() then return end
    ns.UI_ShowTooltip(line, { type = "custom", icon = false, title = line.label:GetText() or "",
        lines = { { text = line.value:GetText(), color = { ns.UI_GetTooltipBodyColor() }, wrap = true } },
        anchor = "ANCHOR_TOP" })
end

local function AcquireLine(row, index)
    local line = row.lines[index]
    if line then return line end
    line = ns.UI.Factory:CreateContainer(row, 1, LAYOUT.DETAIL_LINE_H, false)
    local y = -(LAYOUT.ROW_H + (index - 1) * LAYOUT.DETAIL_LINE_H)
    line:SetPoint("TOPLEFT", row, "TOPLEFT", LAYOUT.NAME_X, y)
    line:SetPoint("TOPRIGHT", row, "TOPRIGHT", -LAYOUT.PAD, y)
    line.group = CreateText(line, "body", LAYOUT.DETAIL_GROUP_W)
    line.group:SetPoint("LEFT", line, "LEFT", 0, 0)
    line.label = CreateText(line, "body", LAYOUT.DETAIL_LABEL_W)
    line.label:SetPoint("LEFT", line.group, "RIGHT", LAYOUT.GAP, 0)
    line.value = CreateText(line, "body")
    line.value:SetPoint("LEFT", line.label, "RIGHT", LAYOUT.GAP, 0)
    line.value:SetPoint("RIGHT", line, "RIGHT", 0, 0)
    line:EnableMouse(true)
    -- Hover only: a click on a line still reaches the row.
    if line.SetMouseClickEnabled then line:SetMouseClickEnabled(false) end
    line:SetScript("OnEnter", LineOnEnter)
    line:SetScript("OnLeave", ns.UI_HideTooltip)
    row.lines[index] = line
    return line
end

local function PaintLines(row, details)
    local n = details and #details or 0
    for i = 1, n do
        local d, line = details[i], AcquireLine(row, i)
        line.group:SetText(d.group or "")
        SetInk(line.group, "Bright")
        line.label:SetText(d.label)
        SetInk(line.label, "Normal")
        line.value:SetText(d.value)
        SetInk(line.value, d.role)
        line:Show()
    end
    for i = n + 1, #row.lines do row.lines[i]:Hide() end
end

-- Character rows (pooled on the list host)

local function RowOnClick(row)
    local key = row._wnCharKey
    if not key then return end
    expanded[key] = not expanded[key] or nil
    PastExpansionsUI.RequestRepaint()
end

local function CreateRow(host)
    local row = ns.UI.Factory:CreateButton(host, 1, LAYOUT.ROW_H, true)
    row._wnSectionPooled = true
    row.lines, row.cells = {}, {}
    ns.UI.Factory:ApplyHighlight(row)
    row:SetScript("OnClick", RowOnClick)

    local mid = -LAYOUT.ROW_H / 2 -- icons and names stay on the first line when the row is open
    row.chevron = row:CreateTexture(nil, "ARTWORK")
    row.chevron:SetSize(LAYOUT.CHEVRON, LAYOUT.CHEVRON)
    row.chevron:SetPoint("LEFT", row, "TOPLEFT", LAYOUT.PAD, mid)
    row.classIcon = row:CreateTexture(nil, "ARTWORK")
    row.classIcon:SetSize(LAYOUT.CLASS_ICON, LAYOUT.CLASS_ICON)
    row.classIcon:SetPoint("LEFT", row.chevron, "RIGHT", LAYOUT.GAP, 0)
    row.nameText = CreateText(row, "body", LAYOUT.NAME_W)
    row.nameText:SetPoint("BOTTOMLEFT", row, "TOPLEFT", LAYOUT.NAME_X, mid + 1)
    row.realmText = CreateText(row, "small", LAYOUT.NAME_W)
    row.realmText:SetPoint("TOPLEFT", row, "TOPLEFT", LAYOUT.NAME_X, mid - 1)
    for i = 1, #VM.COLUMNS do
        row.cells[i] = { main = CreateText(row, "body"), sub = CreateText(row, "small") }
    end
    return row
end

local function AcquireRow(host)
    local row = table.remove(host._wnFreeRows) or CreateRow(host)
    row._wnLive = true
    row:Show()
    return row
end

local function ReleaseRow(host, row)
    row:Hide()
    row:ClearAllPoints()
    if not row._wnLive then return end
    row._wnLive = nil
    host._wnFreeRows[#host._wnFreeRows + 1] = row
end

local function PaintCell(row, i, cell)
    local slot, x, w = row.cells[i], columnOffsets[i], columnWidths[i]
    local mid = -LAYOUT.ROW_H / 2
    slot.main:ClearAllPoints()
    slot.main:SetWidth(w)
    slot.main:SetText(cell.main)
    SetInk(slot.main, cell.role)
    if cell.sub then
        slot.main:SetPoint("BOTTOMLEFT", row, "TOPLEFT", x, mid + 1)
        slot.sub:ClearAllPoints()
        slot.sub:SetPoint("TOPLEFT", row, "TOPLEFT", x, mid - 1)
        slot.sub:SetWidth(w)
        slot.sub:SetText(cell.sub)
        SetInk(slot.sub, "Normal")
        slot.sub:Show()
    else
        slot.main:SetPoint("LEFT", row, "TOPLEFT", x, mid)
        slot.sub:Hide()
    end
end

local function PopulateRow(row, item)
    local model = item.model
    local char = model.char
    row._wnCharKey = model.key
    ns.UI.Factory:ApplyRowBackground(row, item.rowIdx)
    ns.UI_SetIcon(row.chevron, model.expanded and "chevron_up" or "chevron_down")
    row.classIcon:SetShown(char.classFile ~= nil)
    if char.classFile then ns.UI_ApplyClassIconTexture(row.classIcon, char.classFile) end
    local U = ns.Utilities
    local name = (U and U.GetCharacterDisplayName and U:GetCharacterDisplayName(char)) or char.name or "?"
    row.nameText:SetText(ns.UI_FormatClassColoredName(name, char.classFile))
    row.realmText:SetText((U and U.FormatRealmName and U:FormatRealmName(char.realm)) or char.realm or "")
    ns.UI_SetTextColorRole(row.realmText, "Normal")
    for i = 1, #VM.COLUMNS do PaintCell(row, i, model.cells[VM.COLUMNS[i]]) end
    PaintLines(row, model.details)
end

function PastExpansionsUI.RowHeight(model)
    if not model.details then return LAYOUT.ROW_H end
    return LAYOUT.ROW_H + #model.details * LAYOUT.DETAIL_LINE_H + LAYOUT.DETAIL_PAD
end

local function BuildFlatList(rows)
    local flat, y = {}, 0
    for i = 1, #rows do
        local h = PastExpansionsUI.RowHeight(rows[i])
        flat[i] = { type = "row", model = rows[i], rowIdx = i, yOffset = y, height = h + LAYOUT.ROW_GAP,
            rowPaintHeight = h, xOffset = 0 }
        y = y + h + LAYOUT.ROW_GAP
    end
    return flat, y
end

-- Fixed header: title card and column names. Both are kept across paints (PopulateContent parks them).

local function Columns()
    local cols = {}
    for i = 1, #VM.COLUMNS do
        local key = VM.COLUMNS[i]
        cols[i] = { key = key, label = VM.ColumnLabel(key), min = 70, width = 70, align = "LEFT",
            flex = key == "ready" and 1 or 2 }
    end
    return cols
end

local function PaintHeader(mf, side, contentW)
    local chrome = ns.UI_BeginTabChromeLayout(mf)
    local parent = chrome.headerParent
    local cache = mf._pastExpansionsHeader
    if not cache then
        cache = {
            card = ns.UI_CreateStandardTabTitleCard(parent, {
                tabKey = TAB,
                titleText = L("TAB_LEGACY", "Legacy"),
                subtitleText = L("PASTEXP_SUBTITLE", "Past expansion progress of every character"),
                showUnderline = false,
            }),
            strip = TK.CreateHeaderStrip(parent, { mode = "text" }),
        }
        mf._pastExpansionsHeader = cache
    end
    cache.card:SetParent(parent)
    cache.card:Show()
    local y = ns.UI_PageStack_Place(chrome, cache.card)

    local cols = Columns()
    TK.ResolveWidths(cols, contentW - LAYOUT.PAD, columnWidths, columnOffsets, LAYOUT.COLUMNS_X, LAYOUT.GAP)
    local strip = cache.strip
    strip:SetParent(parent)
    strip:ClearAllPoints()
    strip:SetPoint("TOPLEFT", parent, "TOPLEFT", side, -y)
    strip:SetWidth(contentW)
    strip:SetColumns(cols, columnWidths, columnOffsets)
    strip:RefreshTheme()
    strip:Show()
    ns.UI_CommitTabFixedHeader(mf, y + strip:GetStripHeight() + LAYOUT.HEADER_GAP)
end

local function PaintSummary(parent, summary, y, side)
    local card = ns.UI_CreateCard(parent, LAYOUT.SUMMARY_H)
    card:SetPoint("TOPLEFT", side, -y)
    card:SetPoint("TOPRIGHT", -side, -y)
    local first, second = VM.SummaryText(summary)
    local top = CreateText(card, "body")
    top:SetPoint("BOTTOMLEFT", card, "LEFT", LAYOUT.PAD, 2)
    top:SetPoint("RIGHT", card, "RIGHT", -LAYOUT.PAD, 0)
    top:SetText(first)
    SetInk(top, "Bright")
    local bottom = CreateText(card, "body")
    bottom:SetPoint("TOPLEFT", card, "LEFT", LAYOUT.PAD, -2)
    bottom:SetPoint("RIGHT", card, "RIGHT", -LAYOUT.PAD, 0)
    bottom:SetText(second)
    SetInk(bottom, summary.ready > 0 and "good" or "Normal")
    card:Show()
    return y + LAYOUT.SUMMARY_H + LAYOUT.GAP
end

local function AcquireHost(mf, parent, y, side, contentW)
    local host = mf._pastExpansionsHost
    if not host then
        host = ns.UI.Factory:CreateContainer(parent, 1, 1, false)
        host._wnFreeRows = {}
        mf._pastExpansionsHost = host
    end
    host:SetParent(parent)
    host:ClearAllPoints()
    host:SetPoint("TOPLEFT", parent, "TOPLEFT", side, -y)
    host:SetWidth(contentW)
    host:Show()
    return host
end

function WarbandNexus:DrawPastExpansionsTab(parent)
    local mf = self.UI.mainFrame
    local metrics = ns.UI_GetMainTabLayoutMetrics(mf)
    local side = metrics.sideMargin
    -- The scroll child already excludes the scrollbar gutter; metrics.contentWidth does not.
    local contentW = math.max(1, (parent:GetWidth() or 600) - side * 2)
    PaintHeader(mf, side, contentW)

    local y = ns.UI_GetTabScrollContentStartY()
    local model = VM.Build(function(key) return expanded[key] == true end)
    if #model.rows == 0 then
        local _, h = ns.UI_CreateEmptyStateCard(parent, TAB, y, { sideInset = side })
        return y + (h or 120)
    end
    ns.UI_HideEmptyStateCard(parent, TAB)

    y = PaintSummary(parent, model.summary, y, side)
    local host = AcquireHost(mf, parent, y, side, contentW)
    local flat, listH = BuildFlatList(model.rows)
    host:SetHeight(listH)
    ns.VirtualListModule.SetupVirtualList(mf, host, nil, flat, {
        rowSpanContainerWidth = true,
        rowPaintRightPad = 0,
        createRowFn = AcquireRow,
        populateRowFn = PopulateRow,
        releaseRowFn = function(row) ReleaseRow(host, row) end,
    })
    ScheduleWake(model.rows)
    return y + listH
end
