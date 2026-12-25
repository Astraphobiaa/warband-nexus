--[[
    Warband Nexus - Legacy tab, Retail (past-expansion progress per character)

    View only: everything drawn comes from PastExpansionsViewModel, which reads SavedVariables. No game API
    is called here. The tab key is "pastExpansions"; "legacy" is WoW Forever's own Legacy System (LegacyUI.lua),
    and the two are never on the same client.

      Title card                    counts, sort and section filter
      Column header                 icon over label, one column per expansion
      Summary card                  characters per covenant; only once a covenant is recorded
      Sections                      Favorites, custom sections, Characters; the same row strip as PvP and PvE
      Rows                          progress and the expansion's currency; a click opens the detail lines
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
    ROW_H = 46,
    HEADER_H = 48,
    HEADER_ICON = 22,
    COL_GAP = 4,
    COL_MIN = 112,
    SUMMARY_H = 54,
    SECTION_GAP = 4,
    DETAIL_LINE_H = 20,
    DETAIL_PAD = 8,
    DETAIL_GROUP_W = 150,
    DETAIL_LABEL_W = 130,
}
-- Expand arrow in front of the identity strip, as on PvE rows.
local CHEVRON_LEFT = ns.UI_LAYOUT.SECTION_HEADER_COLLAPSE_CHEVRON_LEFT or 12
local CHEVRON_SIZE = ns.UI_LAYOUT.SECTION_COLLAPSE_CHEVRON_SIZE or 26
local CHEVRON_PREFIX = CHEVRON_LEFT + CHEVRON_SIZE + 4
local SECTION_H = ns.UI_LAYOUT.SECTION_COLLAPSE_HEADER_HEIGHT or 36

local expanded = {}                 -- [charKey] = true; open rows, for this session
local columnWidths, columnOffsets, dividerXs = {}, {}, {}
local refreshPending, wakeAt = false, nil

local L = VM.L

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
WarbandNexus.RegisterMessage(PastExpansionsUI, E.CURRENCY_UPDATED, function(_, currencyID)
    if VM.ShowsCurrency(currencyID) and IsTabVisible() then PastExpansionsUI.RequestRepaint() end
end)
WarbandNexus.RegisterMessage(PastExpansionsUI, E.CURRENCY_CACHE_READY, PastExpansionsUI.RequestRepaint)

--- Repaint once when the next mission, order or research finishes (no event exists for offline characters).
local function ScheduleWake(rows)
    local nextAt = math.huge
    for i = 1, #rows do nextAt = math.min(nextAt, rows[i].nextAt or math.huge) end
    if nextAt == math.huge or wakeAt == nextAt then return end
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
    line:SetPoint("TOPLEFT", row, "TOPLEFT", CHEVRON_PREFIX, y)
    line:SetPoint("TOPRIGHT", row, "TOPRIGHT", -LAYOUT.PAD, y)
    line.group = CreateText(line, "body", LAYOUT.DETAIL_GROUP_W)
    line.group:SetPoint("LEFT", line, "LEFT", 0, 0)
    line.label = CreateText(line, "body", LAYOUT.DETAIL_LABEL_W)
    line.label:SetPoint("LEFT", line.group, "RIGHT", LAYOUT.GAP, 0)
    line.value = CreateText(line, "body")
    line.value:SetPoint("LEFT", line.label, "RIGHT", LAYOUT.GAP, 0)
    line.value:SetPoint("RIGHT", line, "RIGHT", 0, 0)
    line:EnableMouse(true)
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

local function HeadOnClick(head)
    local key = head:GetParent()._wnCharKey
    if not key then return end
    expanded[key] = not expanded[key] or nil
    PastExpansionsUI.RequestRepaint()
end

--- A row is the shared character strip (head) with the detail lines under it.
local function CreateRow(host)
    local row = ns.UI.Factory:CreateContainer(host, 1, LAYOUT.ROW_H, false)
    row._wnSectionPooled = true
    row.lines, row.cells = {}, {}
    local head = ns.UI.Factory:CreateButton(row, 1, LAYOUT.ROW_H, true)
    head:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    head:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
    ns.UI.Factory:ApplyHighlight(head)
    head:SetScript("OnClick", HeadOnClick)
    head.chevron = ns.UI_CreateCollapseExpandControl(head, false, { enableMouse = false, size = CHEVRON_SIZE })
    head.chevron:SetPoint("LEFT", head, "LEFT", CHEVRON_LEFT, 0)
    row.head = head
    for i = 1, #VM.COLUMNS do
        row.cells[i] = { top = CreateText(head, "body"), bottom = CreateText(head, "body") }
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

local function CurrencyText(currency)
    local amount = (ns.UI_FormatNumber or tostring)(currency.quantity)
    if not currency.icon then return amount end
    return ("|T%d:14:14:0:0:64:64:5:59:5:59|t %s"):format(currency.icon, amount)
end

local function PlaceCellText(fs, head, i, y, text, role)
    fs:SetShown(text ~= nil)
    if not text then return end
    fs:ClearAllPoints()
    fs:SetPoint("CENTER", head, "LEFT", columnOffsets[i] + columnWidths[i] / 2, y)
    fs:SetWidth(columnWidths[i] - LAYOUT.COL_GAP)
    fs:SetJustifyH("CENTER")
    fs:SetText(text)
    SetInk(fs, role)
end

--- Progress over currency; a cell with only one of them centers it.
local function PaintCell(row, i, cell)
    local slot = row.cells[i]
    local currency = cell.currency and CurrencyText(cell.currency)
    local currencyRole = cell.currency and cell.currency.quantity == 0 and "Dim" or "Normal"
    if cell.main and currency then
        PlaceCellText(slot.top, row.head, i, 9, cell.main, cell.role)
        PlaceCellText(slot.bottom, row.head, i, -9, currency, currencyRole)
    else
        PlaceCellText(slot.top, row.head, i, 0, cell.main or currency, cell.main and cell.role or currencyRole)
        PlaceCellText(slot.bottom)
    end
end

local function PopulateRow(row, item)
    local model, head = item.model, row.head
    row._wnCharKey = model.key
    head:SetHeight(LAYOUT.ROW_H)
    ns.UI.Factory:ApplyRowBackground(row, item.rowIdx)
    ns.PvEUI_ApplyCharacterListRowChrome(WarbandNexus, head, model.char, {
        rowIndex = item.rowIdx, charKey = model.key, isFavorite = model.isFavorite, isCurrentChar = model.isCurrent,
        nameWidth = item.nameWidth, chevronPrefixPx = CHEVRON_PREFIX,
    })
    ns.UI_CollapseExpandSetState(head.chevron, model.expanded)
    ns.UI_SyncGridColumnDividers(head, dividerXs, LAYOUT.ROW_H)
    for i = 1, #VM.COLUMNS do PaintCell(row, i, model.cells[VM.COLUMNS[i]]) end
    PaintLines(row, model.details)
end

function PastExpansionsUI.RowHeight(model)
    if not model.details then return LAYOUT.ROW_H end
    return LAYOUT.ROW_H + #model.details * LAYOUT.DETAIL_LINE_H + LAYOUT.DETAIL_PAD
end

-- Sections. Open / closed is kept in the profile; custom sections share it with every other tab.

local SECTION_UI_KEYS = { favorites = "pastExpFavoritesExpanded", regular = "pastExpCharactersExpanded" }

local function SectionStore(section)
    local profile = WarbandNexus.db.profile
    local field = section.groupId and "characterGroupExpanded" or "ui"
    profile[field] = profile[field] or {}
    return profile[field], section.groupId or SECTION_UI_KEYS[section.id]
end

local function IsSectionOpen(section)
    local store, key = SectionStore(section)
    return store[key] ~= false
end

local function CreateSectionHeader(host, item)
    local section, SP = item.section, ns.UI_SectionPool
    local CS, profile = ns.CharacterService, WarbandNexus.db.profile
    local gold = section.id == "favorites"
        or (section.groupId and CS:IsProfileCustomSectionHighlighted(profile, section.groupId))
    local label = section.name
        or (section.id == "favorites" and L("HEADER_FAVORITES", "Favorites")) or L("YOUR_CHARACTERS", "Your Characters")
    local poolKey = "pastexp:hdr:" .. section.id
    local header, chevron, icon, text = ns.UI_CreateCollapsibleHeader(host, label, poolKey, item.open, function(open)
        local store, key = SectionStore(section)
        store[key] = open
        PastExpansionsUI.RequestRepaint()
    end, ns.UI_GetIconFile(gold and "favorite_on" or "character"), true, nil, nil, SP.HeaderOpts(host, poolKey, {
        sectionPreset = gold and "gold" or (section.groupId and "accent") or nil,
        useFullParentWidth = true, sectionStackWidth = item.width,
    }))
    SP.Remember(host, poolKey, header)
    if icon then icon:SetSize(24, 24) end
    if section.groupId then
        ns.UI_DecorateCustomHeader(header, {
            groupId = section.groupId, memberCount = #section.rows, addon = WarbandNexus, profile = profile,
            expandIcon = chevron, iconFrame = icon, headerText = text, includeAddButton = false,
            refreshTab = TAB, allowSectionHighlightToggle = false,
        })
    else
        local count = header._wnPastExpCount
        if not count then
            count = FontManager:CreateFontString(header, FontManager:GetFontRole("sectionHeaderCount"), "OVERLAY")
            count:SetPoint("RIGHT", header, "RIGHT", -14, 0)
            header._wnPastExpCount = count
        end
        count:SetText((ns.UI_FormatNumber or tostring)(#section.rows))
        ns.UI_SetTextColorRole(count, "Muted")
    end
    return header
end

local function BuildFlatList(sections, width, nameWidth)
    local flat, y, rowIdx = {}, 0, 0
    for s = 1, #sections do
        local section = sections[s]
        local open = IsSectionOpen(section)
        if s > 1 then y = y + LAYOUT.SECTION_GAP end
        flat[#flat + 1] = { type = "header", key = section.id, section = section, open = open, width = width,
            yOffset = y, height = SECTION_H }
        y = y + SECTION_H
        for i = 1, open and #section.rows or 0 do
            local h = PastExpansionsUI.RowHeight(section.rows[i])
            rowIdx = rowIdx + 1
            flat[#flat + 1] = { type = "row", model = section.rows[i], rowIdx = rowIdx, nameWidth = nameWidth,
                yOffset = y, height = h, rowPaintHeight = h, xOffset = 0 }
            y = y + h
        end
    end
    return flat, y
end

-- Title card: kept across paints (PopulateContent parks it), rebuilt when the theme or the profile changes

local function CreateTitleCard(parent, profile)
    local reserve = ns.UI_ComputeTitleToolbarReserve({ ns.UI_GetTitleCardToolbarMetrics().filterW })
    local card, _, textBox = ns.UI_CreateStandardTabTitleCard(parent, {
        tabKey = TAB,
        titleText = "|cff" .. ns.UI_GetAccentHexColor() .. L("TAB_LEGACY", "Legacy") .. "|r",
        subtitleText = "",
        textRightInset = reserve,
    })
    local filter = ns.UI_CreateCharacterTabAdvancedFilterButton(card, {
        sortOptions = ns.UI_BuildCharacterSortOptions(),
        dbSortTable = profile.pastExpansionsSort,
        sortTabId = TAB,
        dbSectionFilter = profile.pastExpansionsSectionFilter,
        getCustomSections = function() return WarbandNexus.db.profile.characterCustomGroups or {} end,
        onRefresh = PastExpansionsUI.RequestRepaint,
        onDeleteSection = function(groupId, groupName)
            WarbandNexus:ConfirmDeleteCustomCharacterHeader(groupId, groupName)
        end,
    })
    if filter then ns.UI_AnchorTitleToolbarControlRight(card, filter) end
    return { card = card, textBox = textBox, sort = profile.pastExpansionsSort, filter = profile.pastExpansionsSectionFilter }
end

local function PaintTitleCard(mf, subtitle)
    local profile = WarbandNexus.db.profile
    profile.pastExpansionsSort = profile.pastExpansionsSort or { key = "default" }
    profile.pastExpansionsSectionFilter = profile.pastExpansionsSectionFilter or { sectionKey = "all" }
    local sig = table.concat({ tostring(ns.UI_IsLightMode and ns.UI_IsLightMode()),
        tostring(ns.UI_IsClassicMode and ns.UI_IsClassicMode()), ns.UI_GetAccentHexColor() }, "|")
    local chrome = ns.UI_BeginTabChromeLayout(mf)
    local cache = mf._pastExpansionsTitle
    if not cache or cache.sig ~= sig or cache.sort ~= profile.pastExpansionsSort
        or cache.filter ~= profile.pastExpansionsSectionFilter then
        cache = CreateTitleCard(chrome.headerParent, profile)
        cache.sig = sig
        cache.card._wnReadoptable = true
        mf._pastExpansionsTitle = cache
    end
    cache.card:SetParent(chrome.headerParent)
    cache.card:Show()
    local box = cache.textBox
    if box and box._wnSubtitleFs then
        box._wnSubtitleFs:SetText(subtitle)
        ns.UI_LayoutTitleCardTextStack(box, box._wnTitleFs, box._wnSubtitleFs)
    end
    ns.UI_CommitTabFixedHeader(mf, ns.UI_PageStack_Place(chrome, cache.card, nil, "FLUSH"))
end

-- Column header, in the scroll body so that it scrolls sideways with the rows

local function Columns()
    local cols = {}
    for i = 1, #VM.COLUMNS do
        local key = VM.COLUMNS[i]
        local label = VM.ColumnLabel(key)
        cols[i] = { key = key, label = label, tooltip = label, icon = VM.ColumnIcon(key) or "clock", iconSlot = true,
            min = LAYOUT.COL_MIN, width = LAYOUT.COL_MIN, align = "CENTER", flex = 1 }
    end
    return cols
end

local function PaintColumnHeader(mf, parent, side, y, contentW, cols)
    local strip = mf._pastExpansionsStrip
    if not strip then
        strip = TK.CreateHeaderStrip(parent, { mode = "compact", height = LAYOUT.HEADER_H,
            iconSize = LAYOUT.HEADER_ICON, dividers = true, bottomRule = true })
        strip._wnReadoptable = true
        mf._pastExpansionsStrip = strip
    end
    strip:SetParent(parent)
    strip:ClearAllPoints()
    strip:SetPoint("TOPLEFT", parent, "TOPLEFT", side, -y)
    strip:SetSize(contentW, LAYOUT.HEADER_H)
    strip:SetColumns(cols, columnWidths, columnOffsets)
    strip:RefreshTheme()
    strip:Show()
    return y + LAYOUT.HEADER_H + LAYOUT.SECTION_GAP
end

local function PaintSummary(mf, parent, summary, y, side, contentW)
    if not next(summary.perCovenant) then return y end
    local cache = mf._pastExpansionsTitle -- shares the title card's rebuild on a theme change
    local card = cache.summary
    if not card then
        card = ns.UI_CreateCard(parent, LAYOUT.SUMMARY_H)
        card._wnReadoptable = true
        card.top, card.bottom = CreateText(card, "body"), CreateText(card, "body")
        card.top:SetPoint("BOTTOMLEFT", card, "LEFT", LAYOUT.PAD, 2)
        card.top:SetPoint("RIGHT", card, "RIGHT", -LAYOUT.PAD, 0)
        card.bottom:SetPoint("TOPLEFT", card, "LEFT", LAYOUT.PAD, -2)
        card.bottom:SetPoint("RIGHT", card, "RIGHT", -LAYOUT.PAD, 0)
        cache.summary = card
    end
    card:SetParent(parent)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", side, -y)
    card:SetWidth(contentW)
    local first, second = VM.SummaryText(summary)
    card.top:SetText(first)
    SetInk(card.top, "Bright")
    card.bottom:SetText(second)
    SetInk(card.bottom, summary.ready > 0 and "good" or "Normal")
    card:Show()
    return y + LAYOUT.SUMMARY_H + LAYOUT.GAP
end

local function AcquireHost(mf, parent, y, side, contentW)
    local host = mf._pastExpansionsHost
    if not host then
        host = ns.UI.Factory:CreateContainer(parent, 1, 1, false)
        host._wnFreeRows = {}
        host._wnReadoptable = true
        mf._pastExpansionsHost = host
    end
    host:SetParent(parent)
    host:ClearAllPoints()
    host:SetPoint("TOPLEFT", parent, "TOPLEFT", side, -y)
    host:SetWidth(contentW)
    host:Show()
    return host
end

--- Widest name + realm on the tab, so that every row's columns start at the same x.
local function NameColumnWidth(rows)
    local U, widest = ns.Utilities, 0
    for i = 1, #rows do
        local char = rows[i].char
        widest = math.max(widest, ns.UI_MeasureCharacterIdentityWidth(U:GetCharacterDisplayName(char) or char.name,
            U:FormatRealmName(char.realm)))
    end
    return ns.PvE_ResolveNameColumnWidth(widest)
end

function WarbandNexus:DrawPastExpansionsTab(parent)
    local mf = self.UI.mainFrame
    local metrics = ns.UI_GetMainTabLayoutMetrics(mf)
    local side = metrics.sideMargin
    local model = VM.Build(function(key) return expanded[key] == true end)
    PaintTitleCard(mf, VM.SubtitleText(model.summary))

    local y = ns.UI_LAYOUT.PAGE_STACK.FLUSH
    if #model.rows == 0 then
        y = ns.UI_GetTabScrollContentStartY()
        local _, h = ns.UI_CreateEmptyStateCard(parent, TAB, y, { sideInset = side })
        return y + (h or 120)
    end
    ns.UI_HideEmptyStateCard(parent, TAB)

    local nameWidth = NameColumnWidth(model.rows)
    local startX = ns.PvE_ComputeInlineColumnsStartPx(nameWidth, CHEVRON_PREFIX)
    local cols = Columns()
    -- Below this width the tab scrolls sideways instead of squeezing the columns.
    local minW = startX + #cols * (LAYOUT.COL_MIN + LAYOUT.COL_GAP) + LAYOUT.PAD
    local contentW = math.max(metrics.bodyWidth, minW)
    mf._pastExpansionsMinScrollWidth = minW + side * 2
    parent:SetWidth(contentW + side * 2)
    TK.ResolveWidths(cols, contentW - LAYOUT.PAD, columnWidths, columnOffsets, startX, LAYOUT.COL_GAP)
    TK.BuildDividerXs(columnWidths, columnOffsets, #cols, dividerXs)

    y = PaintColumnHeader(mf, parent, side, y, contentW, cols)
    y = PaintSummary(mf, parent, model.summary, y, side, contentW)
    local host = AcquireHost(mf, parent, y, side, contentW)
    ns.UI_SectionPool.BeginPass(host)
    local flat, listH = BuildFlatList(model.sections, contentW, nameWidth)
    host:SetHeight(math.max(1, listH))
    ns.VirtualListModule.SetupVirtualList(mf, host, nil, flat, {
        rowSpanContainerWidth = true,
        rowPaintRightPad = 0,
        createHeaderFn = CreateSectionHeader,
        createRowFn = AcquireRow,
        populateRowFn = PopulateRow,
        releaseRowFn = function(row) ReleaseRow(host, row) end,
    })
    ScheduleWake(model.rows)
    return y + listH + LAYOUT.PAD
end
