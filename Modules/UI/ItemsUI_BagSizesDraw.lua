--[[
    ItemsUI > Bank > Bag Sizes sub-tab.

    One row per tracked character: every equipped bag and every bank bag / bank tab as an icon with its
    slot count, the totals, and the bag types in words. Reads char.bagLayout (BagLayoutService) only, so
    offline characters show what was recorded on their last visit.
]]
local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local B = assert(ns.ItemsUI and ns.ItemsUI._bind, "ItemsUI_BagSizesDraw: load Modules/UI/ItemsUI.lua first")
local issecretvalue = issecretvalue
local format = string.format
local type = type
local GetLayout = B.GetLayout
local SafeLower = B.SafeLower
local CompareCharNameLower = B.CompareCharNameLower
local FontManager = B.FontManager

local BagUI = {}
ns.ItemsUI.BagSizes = BagUI

local UI = {
    ROW_HEIGHT = 76,
    ROW_GAP = 6,
    PAD = 10,
    CLASS_ICON = 28,
    NAME_WIDTH = 150,
    LINE_HEIGHT = 32,
    LABEL_WIDTH = 92,
    CELL = 28,
    CELL_GAP = 5,
    GAP = 8,
}

local FALLBACK_ICON = 134400 -- question mark, same as the item rows

local function L(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" and v ~= key then return v end
    return fallback
end

--- Bag type and icon in the client's language, from static client data (works for offline characters).
local function BagItemInfo(itemID)
    if not itemID or not (C_Item and C_Item.GetItemInfoInstant) then return nil end
    -- Blizzard docs 12.1.7: itemID, itemType, itemSubType, itemEquipLoc, icon, classID, subClassID
    local ok, _, _, subType, _, icon = pcall(C_Item.GetItemInfoInstant, itemID)
    if not ok then return nil end
    if type(subType) ~= "string" or subType == "" then subType = nil end
    return subType, icon
end

local function SumSlots(list)
    local total = 0
    for i = 1, #(list or {}) do total = total + (list[i].slots or 0) end
    return total
end

--- "Bag x3, Quiver x1": equipped bag items grouped by type, in slot order.
function BagUI.DescribeTypes(list)
    local order, count = {}, {}
    for i = 1, #(list or {}) do
        local name = BagItemInfo(list[i].itemID)
        if name then
            if not count[name] then order[#order + 1] = name end
            count[name] = (count[name] or 0) + 1
        end
    end
    for i = 1, #order do order[i] = format("%s x%d", order[i], count[order[i]]) end
    return table.concat(order, ", ")
end

--- Tracked characters, roster-sorted like the storage tree.
function BagUI.CollectCharacters(addon)
    local out = {}
    local all = addon and addon.GetAllCharacters and addon:GetAllCharacters() or {}
    for i = 1, #all do
        if all[i] and all[i].isTracked ~= false then out[#out + 1] = all[i] end
    end
    local CS = ns.CharacterService
    if CS and CS.SortCharacterRosterList and addon and addon.db then
        CS:SortCharacterRosterList(out, addon.db.profile, "regular", {
            tabId = "storage",
            compareNameFn = CompareCharNameLower,
            isLoggedInFn = function(char)
                return CS:IsLoggedInCharacterRow(addon, ns.UI_GetCharKey and ns.UI_GetCharKey(char))
            end,
            getCharKeyFn = function(char)
                return ns.UI_GetCharKey and ns.UI_GetCharKey(char)
            end,
        })
    else
        table.sort(out, CompareCharNameLower)
    end
    return out
end

--- Stats line: characters with a recorded layout, bag slots, bank slots, newest scan.
function BagUI.SumLayouts(characters)
    local recorded, bagSlots, bankSlots, last = 0, 0, 0, 0
    for i = 1, #(characters or {}) do
        local layout = characters[i].bagLayout
        if type(layout) == "table" then
            recorded = recorded + 1
            bagSlots = bagSlots + SumSlots(layout.bags)
            bankSlots = bankSlots + SumSlots(layout.bank)
            last = math.max(last, layout.bagsAt or 0, layout.bankAt or 0)
        end
    end
    return recorded, bagSlots, bankSlots, last
end

function BagUI.StatsText(recorded, bagSlots, bankSlots)
    local num = ns.UI_FormatNumber or tostring
    return format(L("BAGSIZES_STATS", "%d characters, %s bag slots, %s bank slots"), recorded, num(bagSlots), num(bankSlots))
end

local function BuildLine(list, label, isBank, usesBags)
    if type(list) ~= "table" then
        return { label = label, cells = {}, missing = true,
            text = isBank and L("BAGSIZES_BANK_NOT_SCANNED", "Open the bank on this character to record it.")
                or L("BAGSIZES_BAGS_NOT_SCANNED", "Log in to this character to record its bags.") }
    end
    local text = BagUI.DescribeTypes(list)
    if isBank and not usesBags then
        text = format(L("BAGSIZES_BANK_TABS", "%d tabs"), #list)
    end
    return { label = label, total = SumSlots(list), cells = list, text = text, isBank = isBank }
end

--- Flat model for the virtual list. searchText matches character, realm or bag type.
function BagUI.BuildFlatList(characters, searchText, startY)
    local q = ""
    if not (issecretvalue and issecretvalue(searchText)) and type(searchText) == "string" then
        q = SafeLower(searchText)
    end
    local flat, y = {}, startY or 0
    for i = 1, #(characters or {}) do
        local char = characters[i]
        local layout = type(char.bagLayout) == "table" and char.bagLayout or {}
        local bags = BuildLine(layout.bags, L("ITEMS_SUBTAB_BAGS", "Bags"), false, true)
        local bank = BuildLine(layout.bank, L("ITEMS_SUBTAB_BANK", "Bank"), true, layout.bankUsesBags)
        local hit = q == ""
        if not hit then
            local hay = (char.name or "") .. "\n" .. (char.realm or "")
            if not bags.missing then hay = hay .. "\n" .. bags.text end
            if not bank.missing then hay = hay .. "\n" .. bank.text end
            hit = SafeLower(hay):find(q, 1, true) ~= nil
        end
        if hit then
            flat[#flat + 1] = {
                type = "row", char = char, bags = bags, bank = bank, rowIdx = #flat + 1,
                yOffset = y, height = UI.ROW_HEIGHT + UI.ROW_GAP, rowPaintHeight = UI.ROW_HEIGHT, xOffset = 0,
            }
            y = y + UI.ROW_HEIGHT + UI.ROW_GAP
        end
    end
    return flat, y
end

local function CellOnEnter(self)
    local entry = self._wnBagEntry
    if not entry or not ns.UI_ShowTooltip then return end
    local slotsLine = { text = format(L("BAGSIZES_SLOT_COUNT", "%d slots"), entry.slots or 0), color = { 1, 1, 1 } }
    if ns.UI_GetTooltipBodyColor then slotsLine.color = { ns.UI_GetTooltipBodyColor() } end
    if entry.itemID then
        ns.UI_ShowTooltip(self, { type = "item", itemID = entry.itemID, additionalLines = { slotsLine } })
        return
    end
    local title = entry.name
    if not title then
        if self._wnBagIsBank then
            title = (entry.slots or 0) > 0 and L("BANK_LABEL", "Bank") or L("BAGSIZES_EMPTY_SLOT", "Empty bag slot")
        else
            title = entry.id == 0 and L("BACKPACK_LABEL", "Backpack") or L("BAGSIZES_EMPTY_SLOT", "Empty bag slot")
        end
    end
    ns.UI_ShowTooltip(self, { type = "custom", icon = false, title = title, lines = { slotsLine }, anchor = "ANCHOR_RIGHT" })
end

local function CellOnLeave()
    if ns.UI_HideTooltip then ns.UI_HideTooltip() end
end

local function AcquireCell(line, index)
    local cell = line.cells[index]
    if cell then return cell end
    cell = ns.UI.Factory:CreateContainer(line.frame, UI.CELL, UI.CELL, false)
    cell:SetPoint("LEFT", line.frame, "LEFT", UI.LABEL_WIDTH + (index - 1) * (UI.CELL + UI.CELL_GAP), 0)
    cell:EnableMouse(true)
    cell.icon = cell:CreateTexture(nil, "ARTWORK")
    cell.icon:SetAllPoints()
    cell.count = FontManager:CreateFontString(cell, "small", "OVERLAY")
    cell.count:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", 0, 0)
    -- White digits on icon art in both themes: the outline is what keeps them readable.
    cell.count:SetTextColor(1, 1, 1)
    cell.count:SetShadowColor(0, 0, 0, 1)
    cell.count:SetShadowOffset(1, -1)
    cell:SetScript("OnEnter", CellOnEnter)
    cell:SetScript("OnLeave", CellOnLeave)
    line.cells[index] = cell
    return cell
end

local function PaintCell(cell, entry, isBank)
    cell._wnBagEntry, cell._wnBagIsBank = entry, isBank
    local slots = entry.slots or 0
    local icon = entry.icon
    if entry.itemID then
        local _, itemIcon = BagItemInfo(entry.itemID)
        icon = itemIcon or FALLBACK_ICON
    end
    cell.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    if icon then
        cell.icon:SetTexture(icon)
    else
        cell.icon:SetTexCoord(0, 1, 0, 1)
        ns.UI_SetIcon(cell.icon, isBank and "vault" or "bag")
    end
    cell.icon:SetAlpha(slots > 0 and 1 or 0.25)
    cell.count:SetText(slots > 0 and tostring(slots) or "")
    cell:Show()
end

local function CreateLine(row, offsetY)
    local frame = ns.UI.Factory:CreateContainer(row, 1, UI.LINE_HEIGHT, false)
    local left = UI.PAD + UI.CLASS_ICON + UI.GAP + UI.NAME_WIDTH + UI.GAP
    frame:SetPoint("TOPLEFT", row, "TOPLEFT", left, -offsetY)
    frame:SetPoint("TOPRIGHT", row, "TOPRIGHT", -UI.PAD, -offsetY)
    local line = { frame = frame, cells = {} }
    line.label = FontManager:CreateFontString(frame, "body", "OVERLAY")
    line.label:SetPoint("LEFT", frame, "LEFT", 0, 0)
    line.label:SetWidth(UI.LABEL_WIDTH - UI.GAP)
    line.label:SetJustifyH("LEFT")
    line.label:SetWordWrap(false)
    line.text = FontManager:CreateFontString(frame, "body", "OVERLAY")
    line.text:SetJustifyH("LEFT")
    line.text:SetWordWrap(false)
    return line
end

local function PaintLine(line, model)
    local n = #model.cells
    for i = 1, n do PaintCell(AcquireCell(line, i), model.cells[i], model.isBank) end
    for i = n + 1, #line.cells do line.cells[i]:Hide() end
    line.label:SetText(model.total and format("%s: %d", model.label, model.total) or model.label)
    ns.UI_SetTextColorRole(line.label, "Bright")
    local x = UI.LABEL_WIDTH + n * (UI.CELL + UI.CELL_GAP) + (n > 0 and UI.GAP or 0)
    line.text:ClearAllPoints()
    line.text:SetPoint("LEFT", line.frame, "LEFT", x, 0)
    line.text:SetPoint("RIGHT", line.frame, "RIGHT", 0, 0)
    line.text:SetText(model.text or "")
    ns.UI_SetTextColorRole(line.text, model.missing and "Dim" or "Bright")
end

-- Rows pooled on the results container: `all` owns every row ever made, so a row another draw path
-- parked elsewhere (storage teardown) is re-parented on its next use, never leaked.
local function RowPool(container)
    local p = container._wnBagSizesPool
    if not p then
        p = { all = {}, free = {} }
        container._wnBagSizesPool = p
    end
    return p
end

local function ResetRowPool(container)
    local p = RowPool(container)
    wipe(p.free)
    for i = 1, #p.all do
        local row = p.all[i]
        row:Hide()
        row:ClearAllPoints()
        row._isVirtualRow = nil
        row._wnBagLive = nil
        p.free[i] = row
    end
end

local function AcquireRow(container)
    local p = RowPool(container)
    local row = table.remove(p.free)
    if not row then
        row = ns.UI.Factory:CreateContainer(container, 1, UI.ROW_HEIGHT, false)
        -- Pool-owned: SearchResultsRenderer:PrepareContainer only hides it (no recycle-bin round trip).
        row._wnSectionPooled = true
        row.classIcon = row:CreateTexture(nil, "ARTWORK")
        row.classIcon:SetSize(UI.CLASS_ICON, UI.CLASS_ICON)
        row.classIcon:SetPoint("LEFT", row, "LEFT", UI.PAD, 0)
        row.nameText = FontManager:CreateFontString(row, "body", "OVERLAY")
        row.nameText:SetPoint("BOTTOMLEFT", row.classIcon, "RIGHT", UI.GAP, 1)
        row.nameText:SetWidth(UI.NAME_WIDTH)
        row.nameText:SetJustifyH("LEFT")
        row.nameText:SetWordWrap(false)
        row.realmText = FontManager:CreateFontString(row, "small", "OVERLAY")
        row.realmText:SetPoint("TOPLEFT", row.classIcon, "RIGHT", UI.GAP, -1)
        row.realmText:SetWidth(UI.NAME_WIDTH)
        row.realmText:SetJustifyH("LEFT")
        row.realmText:SetWordWrap(false)
        local top = (UI.ROW_HEIGHT - 2 * UI.LINE_HEIGHT) / 2
        row.bagLine = CreateLine(row, top)
        row.bankLine = CreateLine(row, top + UI.LINE_HEIGHT)
        p.all[#p.all + 1] = row
    end
    if row:GetParent() ~= container then row:SetParent(container) end
    row._wnDiscarded = nil
    row._wnBagLive = true
    row:Show()
    return row
end

local function ReleaseRow(container, row)
    row:Hide()
    row:ClearAllPoints()
    if not row._wnBagLive then return end
    row._wnBagLive = nil
    local p = RowPool(container)
    p.free[#p.free + 1] = row
end

local function PopulateRow(row, it)
    local char = it.char
    ns.UI.Factory:ApplyRowBackground(row, it.rowIdx)
    if char.classFile and ns.UI_ApplyClassIconTexture then
        row.classIcon:Show()
        ns.UI_ApplyClassIconTexture(row.classIcon, char.classFile)
    else
        row.classIcon:Hide()
    end
    local U = ns.Utilities
    local name = (U and U.GetCharacterDisplayName and U:GetCharacterDisplayName(char)) or char.name or "?"
    row.nameText:SetText((ns.UI_FormatClassColoredName and ns.UI_FormatClassColoredName(name, char.classFile)) or name)
    row.realmText:SetText((U and U.FormatRealmName and U:FormatRealmName(char.realm)) or char.realm or "")
    ns.UI_SetTextColorRole(row.realmText, "Bright")
    PaintLine(row.bagLine, it.bags)
    PaintLine(row.bankLine, it.bank)
end

--- Bank > Bag Sizes results body. Returns the content height (same contract as DrawItemsResults).
function WarbandNexus:DrawBagSizesResults(parent, yOffset, width, searchText)
    local characters = BagUI.CollectCharacters(self)
    local flat, endY = BagUI.BuildFlatList(characters, searchText, yOffset or 0)
    local mainFrame = self.UI and self.UI.mainFrame
    local VLM = ns.VirtualListModule
    if mainFrame and VLM and VLM.ClearVirtualScroll then VLM.ClearVirtualScroll(mainFrame) end
    ResetRowPool(parent)
    if B.SearchStateManager then B.SearchStateManager:UpdateResults("items", #flat) end
    if #flat == 0 then
        if #characters > 0 then return B.ShowItemsSearchEmptyState(parent, searchText, yOffset) end
        return B.ShowItemsResultsEmptyState(parent, "items_bagsizes", yOffset)
    end
    if not mainFrame or not VLM then return endY end
    local totalHeight = VLM.SetupVirtualList(mainFrame, parent, nil, flat, {
        rowSpanContainerWidth = true,
        rowPaintRightPad = 0,
        createRowFn = AcquireRow,
        populateRowFn = PopulateRow,
        releaseRowFn = function(row) ReleaseRow(parent, row) end,
    })
    return math.max(totalHeight or 0, endY) + (GetLayout().minBottomSpacing or 0)
end

-- A stored layout changed (BagLayoutService) while the sub-tab is open: refresh it in place.
local E = ns.Constants and ns.Constants.EVENTS
if WarbandNexus.RegisterMessage and E and E.CHARACTER_UPDATED then
    local listeners, pending = {}, false
    local function Refresh()
        pending = false
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return end
        if not (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "bagsizes") then return end
        WarbandNexus:RefreshItemsSubTabBodyOnly("bagsizes", "bagsizes")
    end
    WarbandNexus.RegisterMessage(listeners, E.CHARACTER_UPDATED, function(_, payload)
        if pending or not (payload and payload.dataType == "bagLayout") then return end
        pending = true
        C_Timer.After(0, Refresh)
    end)
end
