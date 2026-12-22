--[[
    Warband Nexus - Items tab (Bags / Bank: virtual list; Warband: Personal + Warband tree; Guild: guild > category tree).

    WN_FACTORY: Bank sub-tab bar uses `Factory:CreateContainer` and `CreateButton`; classic mode uses shared
    `UI_ApplySubTabButtonVisuals` (classic UIPanelButtonTemplate — no LockHighlight tint). Fallback path uses BackdropTemplate only when Factory missing.
    WN_PERF: Virtual lists where applicable (`VirtualListModule`); `DrawStorageResults` uses generation tokens +
    `C_Timer.After` chunk pumps for personal char sections, warband type headers, and leaf rows (`Stor_*` profiler slices).
]]

local ADDON_NAME, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local WarbandNexus = ns.WarbandNexus
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
ns.ItemsUI = ns.ItemsUI or {}
local E = ns.Constants.EVENTS
local FontManager = ns.FontManager  -- Centralized font management

local issecretvalue = issecretvalue

local function SafeLower(s)
    if issecretvalue and issecretvalue(s) then return "" end
    if not s or s == "" then return "" end
    return s:lower()
end

-- Unique AceEvent handler identity for ItemsUI
local ItemsUIEvents = {}

-- Storage aggregate tree (DrawStorageResults) needs StorageSectionLayout loaded first (TOC order).
local StorageSectionLayout = ns.StorageSectionLayout
if not StorageSectionLayout then
    error("StorageSectionLayout missing â€” load Modules/UI/StorageSectionLayout.lua before ItemsUI.lua in WarbandNexus.toc")
end

-- Services
local SearchStateManager = ns.SearchStateManager
local SearchResultsRenderer = ns.SearchResultsRenderer

-- Tooltip API
local ShowTooltip = ns.UI_ShowTooltip
local HideTooltip = ns.UI_HideTooltip

-- Import shared UI components (always get fresh reference)
local COLORS = ns.UI_COLORS
local GetQualityHex, CreateCard = ns.UI_GetQualityHex, ns.UI_CreateCard
local CreateCollapsibleHeader, BuildCollapsibleSectionOpts = ns.UI_CreateCollapsibleHeader, ns.UI_BuildCollapsibleSectionOpts
local GetTypeIcon, DrawEmptyState = ns.UI_GetTypeIcon, ns.UI_DrawEmptyState
local CreateEmptyStateCard, HideEmptyStateCard = ns.UI_CreateEmptyStateCard, ns.UI_HideEmptyStateCard
local AcquireItemRow, ReleaseItemRow = ns.UI_AcquireItemRow, ns.UI_ReleaseItemRow
local ReleaseAllPooledChildren, CreateThemedButton = ns.UI_ReleaseAllPooledChildren, ns.UI_CreateThemedButton
local CreateStatsBar, CreateResultsContainer = ns.UI_CreateStatsBar, ns.UI_CreateResultsContainer
local UpdateBorderColor, FormatNumber = ns.UI_UpdateBorderColor, ns.UI_FormatNumber
local NormalizeColonLabelSpacing, GetItemTypeName = ns.UI_NormalizeColonLabelSpacing, ns.UI_GetItemTypeName
local GetItemClassID, ResolveItemCategoryName = ns.UI_GetItemClassID, ns.UI_ResolveItemCategoryName
local ResolveItemCategoryIcon, ReleasePooledRowsInSubtree = ns.UI_ResolveItemCategoryIcon, ns.UI_ReleasePooledRowsInSubtree
local ChainSectionFrameBelow, AcquireStorageRow, ReleaseStorageRow = ns.UI_ChainSectionFrameBelow, ns.UI_AcquireStorageRow, ns.UI_ReleaseStorageRow

-- Import shared UI layout constants
local function GetLayout() return ns.UI_LAYOUT or {} end
local BASE_INDENT, SUBROW_EXTRA_INDENT = GetLayout().BASE_INDENT or 15, GetLayout().SUBROW_EXTRA_INDENT or 10
local SIDE_MARGIN, TOP_MARGIN, ROW_HEIGHT = GetLayout().SIDE_MARGIN or 10, GetLayout().TOP_MARGIN or 8, GetLayout().ROW_HEIGHT or 26
--- Storage tree leaf rows only (FramePoolFactory AcquireStorageRow); body-font glyphs need > ROW_HEIGHT so descenders clear the next row background.
--- Metric source: UI_LAYOUT.TABLE.ROW_H.standard (SharedWidgets_TableKit list rows); legacy keys as fallback.
local STORAGE_ROW_HEIGHT = (GetLayout().TABLE and GetLayout().TABLE.ROW_H.standard)
    or GetLayout().STORAGE_ROW_HEIGHT or GetLayout().storageRowHeight or ROW_HEIGHT
--- WN-PERF (`WN-PERF-warband-nexus`): Personal/Warband aggregate leaf tables exceed sync cap -> `C_Timer.After(0)` chunks + paint generation cancel.
local STORAGE_LEAF_ROW_CHUNK, STORAGE_LEAF_ROW_SYNC_MAX = 40, 40
--- Items > Warband embed: lower sync cap + staged type headers (personal -> warband sub-tab spike).
local STORAGE_LEAF_ROW_SYNC_MAX_EMBED, STORAGE_WARBAND_TYPE_CHUNK_EMBED, STORAGE_WARBAND_TYPE_SYNC_MAX_EMBED = 12, 2, 3
local STORAGE_WARBAND_TYPE_CHUNK, STORAGE_WARBAND_TYPE_SYNC_MAX = 4, 8
local STORAGE_CHAR_CHUNK_EMBED, STORAGE_CHAR_SYNC_MAX_EMBED = 2, 3
local STORAGE_CHAR_CHUNK, STORAGE_CHAR_SYNC_MAX = 4, 6
--- Bags / Bank / Guild virtual list rows: same stride as storage leaves (BuildItemsVirtualFlatList + VirtualListModule + AcquireItemRow).
local ITEMS_VIRTUAL_ROW_HEIGHT = STORAGE_ROW_HEIGHT
local function DataRowGap()
    return (ns.UI_DataRowGap and ns.UI_DataRowGap()) or (GetLayout().dataRowGap) or 4
end
local ITEMS_ROW_GAP = DataRowGap()
local ITEMS_ROW_STRIDE = ITEMS_VIRTUAL_ROW_HEIGHT + ITEMS_ROW_GAP
local STORAGE_ROW_GAP = DataRowGap()
local STORAGE_ROW_STRIDE = STORAGE_ROW_HEIGHT + STORAGE_ROW_GAP
local ROW_SPACING, HEADER_SPACING, SECTION_SPACING = GetLayout().ROW_SPACING or 26, GetLayout().HEADER_SPACING or 44, GetLayout().SECTION_SPACING or 8
-- ROW_COLOR_EVEN/ODD: Now handled by Factory:ApplyRowBackground()

--- Page stack: resultsContainer already sits at PAGE_STACK.BODY_TOP inside the scroll child, so the
--- top-level list / empty card adds no extra top gap (chrome -> content = BLOCK_GAP + BODY_TOP).
local function ItemsResultsTopGap(baseYOffset)
    return baseYOffset or 0
end

local ITEMS_RESULTS_EMPTY_OPTS = { fillParent = true }

local function HideAllItemsEmptyStateCards(scrollChild)
    if not scrollChild or not HideEmptyStateCard then return end
    HideEmptyStateCard(scrollChild, "items")
    HideEmptyStateCard(scrollChild, ns.UI_SEARCH_EMPTY_TAB_KEY or "search")
    HideEmptyStateCard(scrollChild, "storage")
    for _, sub in ipairs({ "inventory", "personal", "warband", "guild", "mail", "bagsizes" }) do
        HideEmptyStateCard(scrollChild, "items_" .. sub)
    end
end

local ShowItemsResultsEmptyState  -- defined below; declared here so the fallback path below is not a nil global

--- Unified search-no-results card (query-aware description).
local function ShowItemsSearchEmptyState(parent, searchText, baseYOffset)
    if ns.UI_ShowSearchEmptyStateCard then
        return ns.UI_ShowSearchEmptyStateCard(parent, searchText, baseYOffset or 0, ITEMS_RESULTS_EMPTY_OPTS)
    end
    return ShowItemsResultsEmptyState(parent, ns.UI_SEARCH_EMPTY_TAB_KEY or "search", baseYOffset)
end

--- Empty card inside resultsContainer (full width, same top gap as list headers).
function ShowItemsResultsEmptyState(parent, tabName, baseYOffset)
    if parent and parent.emptyStateContainer then
        parent.emptyStateContainer:Hide()
    end
    HideAllItemsEmptyStateCards(parent)
    local top = ItemsResultsTopGap(baseYOffset or 0)
    if ns.UI_ShowTabEmptyStateCard then
        return ns.UI_ShowTabEmptyStateCard(parent, tabName, top, ITEMS_RESULTS_EMPTY_OPTS)
    end
    local _, extent = CreateEmptyStateCard(parent, tabName, top, ITEMS_RESULTS_EMPTY_OPTS)
    return top + (extent or 200)
end

--- Items > Warband: Personal Items (per-character) + Warband Bank aggregate tree (not flat virtual list).
local function ItemsWarbandUsesStorageTree()
    if not (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "warband") then
        return false
    end
    return ns.Utilities and ns.Utilities:IsModuleEnabled("items")
end

--- Items > Guild Bank: guild name > item category > rows (same storage chrome as Warband tree).
local function ItemsGuildUsesStorageTree()
    if not (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "guild") then
        return false
    end
    return ns.Utilities and ns.Utilities:IsModuleEnabled("items")
end

local function CanViewGuildBankSubTab()
    if IsInGuild() then
        return true
    end
    return WarbandNexus and WarbandNexus.CanViewGuildBankTab and WarbandNexus:CanViewGuildBankTab()
end

local function ItemsUsesStorageTreeEmbed()
    return ItemsWarbandUsesStorageTree() or ItemsGuildUsesStorageTree()
end

local function IsStorageDrawContextActive()
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "items" then
        return false
    end
    return ItemsUsesStorageTreeEmbed()
end

local function StorageChunkedPaintStillValid(mf, paintGen)
    if not mf or mf._wnStorageLeafPaintGen ~= paintGen then
        return false
    end
    return IsStorageDrawContextActive()
end

function WarbandNexus:AbortStorageChunkedPaint()
    local mf = self.UI and self.UI.mainFrame
    if not mf then
        return
    end
    mf._wnStorageLeafPaintGen = (mf._wnStorageLeafPaintGen or 0) + 1
    mf._wnStorageLeafStage = { gen = mf._wnStorageLeafPaintGen, pending = 0 }
end

--- Consistent visual gaps between stats segments (items | slots | last scan).
local ITEMS_STATS_SEGMENT_SEP = "   |   "

-- Performance: Local function references
local format = string.format
local date = date
local wipe = table.wipe
local tinsert = table.insert
local tremove = table.remove

-- Stable Items row scripts (no per-paint closures). PopulateRow in DrawItemsResults stores the
-- painted item on the row (row._wnItemsItem); the shared handlers read it at hover / click time
-- (2026-10-22).
local ItemsRowCb = {}

function ItemsRowCb.OnEnter(self)
    local item = self._wnItemsItem
    if not ShowTooltip or not item then return end
    local brightR, brightG, brightB = 1, 1, 1
    if ns.UI_GetTextRoleRGB then brightR, brightG, brightB = ns.UI_GetTextRoleRGB("Bright") end
    local mutedR, mutedG, mutedB = 0.7, 0.7, 0.7
    if ns.UI_GetTextRoleRGB then mutedR, mutedG, mutedB = ns.UI_GetTextRoleRGB("Muted") end
    local normalR, normalG, normalB = 0.85, 0.85, 0.85
    if ns.UI_GetTextRoleRGB then normalR, normalG, normalB = ns.UI_GetTextRoleRGB("Normal") end
    local infoR, infoG, infoB = 0.4, 0.8, 1
    if ns.UI_GetSemanticInfoColor then infoR, infoG, infoB = ns.UI_GetSemanticInfoColor() end
    local greenR, greenG, greenB = 0, 1, 0
    if ns.UI_GetSemanticGreenColor then greenR, greenG, greenB = ns.UI_GetSemanticGreenColor() end
    local orangeR, orangeG, orangeB = 1, 0.65, 0.25
    if ns.UI_GetSemanticOrangeColor then orangeR, orangeG, orangeB = ns.UI_GetSemanticOrangeColor() end
    local additionalLines = {}
    if item.stackCount and item.stackCount > 1 then
        table.insert(additionalLines, {text = NormalizeColonLabelSpacing((ns.L and ns.L["STACK_LABEL"]) or "Stack:") .. FormatNumber(item.stackCount), color = {normalR, normalG, normalB}})
    end
    if item.location then
        table.insert(additionalLines, {text = NormalizeColonLabelSpacing((ns.L and ns.L["LOCATION_LABEL"]) or "Location:") .. item.location, color = {mutedR, mutedG, mutedB}})
    end
    table.insert(additionalLines, {type = "spacer"})
    if WarbandNexus.bankIsOpen then
        table.insert(additionalLines, {text = "Right-Click " .. ((ns.L and ns.L["RIGHT_CLICK_MOVE"]) or "Move to bag"), color = {greenR, greenG, greenB}})
        if item.stackCount and item.stackCount > 1 then
            table.insert(additionalLines, {text = "Shift+Right-Click " .. ((ns.L and ns.L["SHIFT_RIGHT_CLICK_SPLIT"]) or "Split stack"), color = {greenR, greenG, greenB}})
        end
        table.insert(additionalLines, {text = "Left-Click " .. ((ns.L and ns.L["LEFT_CLICK_PICKUP"]) or "Pick up"), color = {mutedR, mutedG, mutedB}})
    else
        table.insert(additionalLines, {text = ((ns.L and ns.L["ITEMS_BANK_NOT_OPEN"]) or "Bank not open"), color = {orangeR, orangeG, orangeB}})
    end
    table.insert(additionalLines, {text = "Shift+Left-Click " .. ((ns.L and ns.L["SHIFT_LEFT_CLICK_LINK"]) or "Link in chat"), color = {mutedR, mutedG, mutedB}})
    ShowTooltip(self, { type = "item", itemID = item.itemID, itemLink = item.link, additionalLines = additionalLines })
end

function ItemsRowCb.OnLeave()
    if HideTooltip then HideTooltip() end
end

function ItemsRowCb.OnMouseUp(self, button)
    local item = self._wnItemsItem
    if item and button == "LeftButton" and IsShiftKeyDown() then
        local lk = item.itemLink or item.link
        if not (issecretvalue and issecretvalue(lk)) and lk then
            ChatEdit_InsertLink(lk)
        end
    end
end

-- Bank sub-tabs: same sizing and behavior as CollectionsUI CreateSubTabBar (icon + hover + _active).
-- Sizes come from UI_LAYOUT.SUB_TAB / PAGE_STACK.SUB_TAB_HEIGHT; only the gold reserve is Items-specific.
local ITEMS_BANK_SUBTAB_BTN_HEIGHT = (GetLayout().PAGE_STACK or {}).SUB_TAB_HEIGHT or (GetLayout().SUB_TAB or {}).BTN_HEIGHT or 40
local ITEMS_BANK_SUBTAB_BTN_SPACING = (GetLayout().SUB_TAB or {}).BTN_SPACING or 8
local ITEMS_BANK_SUBTAB_ICON_SIZE = (GetLayout().SUB_TAB or {}).ICON_SIZE or 28
local ITEMS_BANK_SUBTAB_ICON_LEFT = (GetLayout().SUB_TAB or {}).ICON_LEFT or 10
local ITEMS_BANK_SUBTAB_ICON_TEXT_GAP = (GetLayout().SUB_TAB or {}).ICON_TEXT_GAP or 8
local ITEMS_BANK_SUBTAB_TEXT_RIGHT = (GetLayout().SUB_TAB or {}).TEXT_RIGHT or 10
local ITEMS_BANK_SUBTAB_DEFAULT_WIDTH = (GetLayout().SUB_TAB or {}).DEFAULT_WIDTH or 150
local ITEMS_BANK_SUBTAB_GOLD_RESERVE = 136 -- width kept free on the right of the bar for the gold readout
local ITEMS_STATS_BAR_HEIGHT = 24 -- stats line chrome block (create + RepositionItemsFixedHeader share it)

local function ItemsBankSubTabIconApply(tex, tabInfo)
    if not tex or not tabInfo then return end
    tex:SetTexture(nil)
    local sz = ITEMS_BANK_SUBTAB_ICON_SIZE - 2
    if tabInfo.iconKey and ns.UI_SetIcon and ns.UI_SetIcon(tex, tabInfo.iconKey) then
        -- addon registry icon; the bar is cached with the header, so keep it on the theme tint
        if ns.UI_TrackRegistryIconTint then ns.UI_TrackRegistryIconTint(tex, tabInfo.iconKey) end
        tex:SetSize(sz, sz)
        return
    end
    if tabInfo.iconAtlas then
        local ok = pcall(function()
            tex:SetAtlas(tabInfo.iconAtlas, false)
        end)
        if ok then
            tex:SetSize(sz, sz)
            return
        end
    end
    if tabInfo.icon or tabInfo.iconFallback then
        tex:SetTexture(tabInfo.icon or tabInfo.iconFallback)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    else
        ns.UI_SetIcon(tex, "question")
    end
    tex:SetSize(sz, sz)
end

local function ItemsDimMarkup(text)
    return (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Dim") or HEX.dim) .. text .. "|r"
end

local ApplyItemsSubTabButtonVisuals = ns.UI_ApplySubTabButtonVisuals

local function CreateItemsBankSubTabBar(headerParent, yOffset, currentKey, accentColor, sideMargin)
    sideMargin = sideMargin or (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin()) or SIDE_MARGIN
    local tabDefs = {
        { key = "inventory", label = (ns.L and ns.L["ITEMS_SUBTAB_BAGS"]) or "Bags", iconKey = "bag" },
        { key = "personal", label = (ns.L and ns.L["ITEMS_SUBTAB_BANK"]) or "Bank", iconKey = "vault" },
        { key = "warband", label = (ns.L and ns.L["ITEMS_SUBTAB_WARBAND"]) or "Warband", iconKey = "warband" },
        { key = "guild", label = (ns.L and ns.L["ITEMS_GUILD_BANK"]) or "Guild Bank", iconKey = "guild" },
        { key = "mail", label = (ns.L and ns.L["ITEMS_SUBTAB_MAIL"]) or "Mail", iconKey = "mail" },
        { key = "bagsizes", label = (ns.L and ns.L["ITEMS_SUBTAB_BAGSIZES"]) or "Bag Sizes", iconKey = "crate" },
    }

    -- No account (warband) bank on this client (WoW Forever). The sub-tab stays: it is also the
    -- every-character storage tree (Personal Items -> each character's bags + bank), the only place
    -- alts' and offline characters' items show. It is labelled for that, and the tree drops its
    -- Warband Bank section (ItemsUI_StorageDraw).
    local addon = ns.WarbandNexus
    if addon and addon.SupportsFeature and not addon:SupportsFeature("warbandBank") then
        for k = 1, #tabDefs do
            if tabDefs[k].key == "warband" then
                tabDefs[k].label = (ns.L and ns.L["ITEMS_SUBTAB_ALL_CHARACTERS"]) or "All Characters"
                tabDefs[k].iconKey = "character"
            end
        end
    end

    local Factory = ns.UI and ns.UI.Factory

    local bar = Factory and Factory:CreateContainer(headerParent, 400, ITEMS_BANK_SUBTAB_BTN_HEIGHT, false)
    if not bar then
        bar = CreateFrame("Frame", nil, headerParent)
        bar:SetHeight(ITEMS_BANK_SUBTAB_BTN_HEIGHT)
    end
    bar:SetPoint("TOPLEFT", sideMargin, -yOffset)
    bar:SetPoint("TOPRIGHT", -sideMargin, -yOffset)

    local btnArea = Factory and Factory:CreateContainer(bar, 200, ITEMS_BANK_SUBTAB_BTN_HEIGHT, false)
    if not btnArea then
        btnArea = CreateFrame("Frame", nil, bar)
    end
    btnArea:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
    btnArea:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -ITEMS_BANK_SUBTAB_GOLD_RESERVE, 0)

    local btnWidths, compactWidths = {}, {}
    for i = 1, #tabDefs do
        local tabInfo = tabDefs[i]
        local tempFs = FontManager:CreateFontString(bar, "body", "OVERLAY")
        tempFs:SetText(tabInfo.label)
        local textW = tempFs:GetStringWidth() or 0
        tempFs:Hide()
        local needed = ITEMS_BANK_SUBTAB_ICON_LEFT + ITEMS_BANK_SUBTAB_ICON_SIZE + ITEMS_BANK_SUBTAB_ICON_TEXT_GAP + textW + ITEMS_BANK_SUBTAB_TEXT_RIGHT
        btnWidths[i] = math.max(needed, ITEMS_BANK_SUBTAB_DEFAULT_WIDTH)
        compactWidths[i] = needed
    end

    local buttons = {}
    local xPos = 0
    local acc = accentColor or COLORS.accent

    for i = 1, #tabDefs do
        local tabInfo = tabDefs[i]
        local btnWidth = btnWidths[i]
        local btn
        if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() then
            btn = CreateFrame("Button", nil, btnArea, "UIPanelButtonTemplate")
            btn:SetSize(btnWidth, ITEMS_BANK_SUBTAB_BTN_HEIGHT)
            btn._wnBlizzardButton = true
        else
            btn = Factory and Factory.CreateButton and Factory:CreateButton(btnArea, btnWidth, ITEMS_BANK_SUBTAB_BTN_HEIGHT, false)
        end
        if not btn then
            btn = CreateFrame("Button", nil, btnArea, "BackdropTemplate")
            btn:SetSize(btnWidth, ITEMS_BANK_SUBTAB_BTN_HEIGHT)
        end
        btn:SetPoint("TOPLEFT", btnArea, "TOPLEFT", xPos, 0)
        btn._tabKey = tabInfo.key

        if btn._wnBlizzardButton then
            if ns.UI_NormalizeBlizzardButtonChrome then
                ns.UI_NormalizeBlizzardButtonChrome(btn)
            end
        elseif Factory and Factory.ApplyHighlight then
            Factory:ApplyHighlight(btn)
        end

        local activeBarTex = btn:CreateTexture(nil, "OVERLAY")
        activeBarTex:SetHeight(3)
        activeBarTex:SetPoint("BOTTOMLEFT", 8, 4)
        activeBarTex:SetPoint("BOTTOMRIGHT", -8, 4)
        activeBarTex:SetColorTexture(acc[1], acc[2], acc[3], 1)
        activeBarTex:SetAlpha(0)
        btn.activeBar = activeBarTex
        if btn._wnBlizzardButton then
            activeBarTex:Hide()
        end

        local btnIcon = btn:CreateTexture(nil, "ARTWORK")
        ItemsBankSubTabIconApply(btnIcon, tabInfo)
        btnIcon:SetPoint("LEFT", ITEMS_BANK_SUBTAB_ICON_LEFT, 0)

        local btnText = FontManager:CreateFontString(btn, "body", "OVERLAY")
        btnText:SetPoint("LEFT", btnIcon, "RIGHT", ITEMS_BANK_SUBTAB_ICON_TEXT_GAP, 0)
        btnText:SetPoint("RIGHT", btn, "RIGHT", -ITEMS_BANK_SUBTAB_TEXT_RIGHT, 0)
        btnText:SetText(tabInfo.label)
        btnText:SetJustifyH("LEFT")
        btnText:SetWordWrap(false)
        ns.UI_SetTextColorRole(btnText, "Muted")
        btn._text = btnText

        btn:SetScript("OnClick", function()
            local fromSub = ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()
            if fromSub == tabInfo.key then return end
            if tabInfo.key == "guild" and not CanViewGuildBankSubTab() then
                WarbandNexus:Print(HEX.orange .. ((ns.L and ns.L["GUILD_BANK_REQUIRED"]) or "You must be in a guild to access Guild Bank.") .. "|r")
                return
            end
            ns.UI_SetItemsSubTab(tabInfo.key)
            if ns.UI_ClearRegisteredSearchBox then
                ns.UI_ClearRegisteredSearchBox("items", false)
            elseif ns.SearchStateManager and ns.SearchStateManager.ClearSearch then
                ns.SearchStateManager:ClearSearch("items")
            end
            -- The stored sub-tab (after any remap), so highlight, gold, stats and body agree.
            local toSub = (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()) or tabInfo.key
            if not (WarbandNexus.RefreshItemsSubTabBodyOnly and WarbandNexus:RefreshItemsSubTabBodyOnly(fromSub, toSub)) then
                WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, { tab = "items", skipCooldown = true })
            end
        end)

        if not btn._wnBlizzardButton then
            if UpdateBorderColor then
                btn:SetScript("OnEnter", function(self)
                    if self._active then return end
                    UpdateBorderColor(self, {acc[1] * 1.2, acc[2] * 1.2, acc[3] * 1.2, 0.9})
                end)
                btn:SetScript("OnLeave", function(self)
                    if self._active then return end
                    UpdateBorderColor(self, {acc[1], acc[2], acc[3], 0.6})
                end)
            else
                btn:SetScript("OnEnter", function(self)
                    if self._active then return end
                    if self.SetBackdropColor and ns.UI_GetControlChromeHoverBackdrop then
                        local hover = ns.UI_GetControlChromeHoverBackdrop()
                        self:SetBackdropColor(hover[1], hover[2], hover[3], hover[4] or 0.95)
                    end
                end)
                btn:SetScript("OnLeave", function(self)
                    if self._active then return end
                    if self.SetBackdropColor and ns.UI_GetNavTabInactiveBackdrop then
                        local idle = ns.UI_GetNavTabInactiveBackdrop()
                        self:SetBackdropColor(idle[1], idle[2], idle[3], idle[4] or 1)
                    end
                end)
            end
        end

        buttons[tabInfo.key] = btn
        xPos = xPos + btnWidth + ITEMS_BANK_SUBTAB_BTN_SPACING

        if tabInfo.key == "guild" and not CanViewGuildBankSubTab() then
            btn:Disable()
            btn:SetAlpha(0.5)
        end
    end

    bar.buttons = buttons

    -- Six sub-tabs at the default width do not fit a narrow window (the last ones ran under the gold
    -- readout and past the edge): drop to label width when the bar is too short.
    bar:SetScript("OnSizeChanged", function(_, w)
        local widths = (xPos + ITEMS_BANK_SUBTAB_GOLD_RESERVE > (w or 0)) and compactWidths or btnWidths
        local x = 0
        for i = 1, #tabDefs do
            local b = buttons[tabDefs[i].key]
            b:SetWidth(widths[i])
            b:SetPoint("TOPLEFT", btnArea, "TOPLEFT", x, 0)
            x = x + widths[i] + ITEMS_BANK_SUBTAB_BTN_SPACING
        end
    end)

    function bar:SetActiveTab(key)
        local acc2 = accentColor or COLORS.accent
        for k, btn in pairs(buttons) do
            if k == key then
                btn._active = true
                if btn.activeBar then
                    if btn._wnBlizzardButton then
                        btn.activeBar:Hide()
                    else
                        btn.activeBar:SetAlpha(1)
                    end
                end
                ApplyItemsSubTabButtonVisuals(btn, true, acc2)
            else
                btn._active = false
                if btn.activeBar then
                    if btn._wnBlizzardButton then
                        btn.activeBar:Hide()
                    else
                        btn.activeBar:SetAlpha(0)
                    end
                end
                ApplyItemsSubTabButtonVisuals(btn, false, acc2)
            end
        end
    end

    bar:SetActiveTab(currentKey)

    function bar:RefreshGuildLock()
        local gbtn = buttons.guild
        if not gbtn then return end
        if CanViewGuildBankSubTab() then
            gbtn:Enable()
            gbtn:SetAlpha(1)
        else
            gbtn:Disable()
            gbtn:SetAlpha(0.5)
        end
    end

    return bar
end

-- Module-level state (shared with main UI.lua via namespace)
-- State is accessed via ns.UI_GetItemsSubTab(), SearchStateManager, etc.

---@return string markup
local function FormatItemsBankStatsLine(colorHex, itemCount, usedSlots, totalSlots, lastScan)
    local itemsLabel = (ns.L and ns.L["ITEMS_STATS_ITEMS"]) or "%s items"
    local slotsLabel = (ns.L and ns.L["ITEMS_STATS_SLOTS"]) or "%s / %s slots"
    local lastLabel = (ns.L and ns.L["ITEMS_STATS_LAST"]) or "Last: %s"
    local neverText = (ns.L and ns.L["NEVER"]) or "Never"
    local lastStr = (lastScan or 0) > 0 and date("%H:%M", lastScan) or neverText
    if type(itemCount) == "string" then -- Bag Sizes: ready-made summary instead of an item count
        itemsLabel = "%s"
    else
        itemCount = FormatNumber(itemCount or 0)
    end
    -- No known capacity (WoW Forever All Characters: no account bank, and other characters' bag
    -- sizes are not stored): "used / used" read as permanently full, so the slot segment goes.
    if totalSlots == nil then
        return format("|cff%s%s|r%s|cff%s%s|r",
            colorHex, format(itemsLabel, itemCount),
            ITEMS_STATS_SEGMENT_SEP,
            colorHex, format(lastLabel, lastStr))
    end
    return format(
        "|cff%s%s|r%s|cff%s%s|r%s|cff%s%s|r",
        colorHex,
        format(itemsLabel, itemCount),
        ITEMS_STATS_SEGMENT_SEP,
        colorHex,
        format(slotsLabel, FormatNumber(usedSlots or 0), FormatNumber(totalSlots or 0)),
        ITEMS_STATS_SEGMENT_SEP,
        colorHex,
        format(lastLabel, lastStr)
    )
end

--- Sum cached bags+bank across tracked roster (matches Warband tab Personal Items tree).
local function SumTrackedPersonalStorageFromCache(addon, allowLazyBackfill)
    if addon.SumTrackedPersonalStorageSlotTally then
        return addon:SumTrackedPersonalStorageSlotTally(allowLazyBackfill)
    end
    local itemCount, usedSlots, lastScan = 0, 0, 0
    local allCharacters = addon.GetAllCharacters and addon:GetAllCharacters() or {}
    for i = 1, #allCharacters do
        local char = allCharacters[i]
        if char and char.isTracked ~= false and char._key then
            local itemsData = addon.GetItemsData and addon:GetItemsData(char._key)
            if itemsData then
                local bags = itemsData.bags
                if bags then
                    for bi = 1, #bags do
                        local item = bags[bi]
                        usedSlots = usedSlots + 1
                        itemCount = itemCount + (item.stackCount or 1)
                    end
                end
                local bank = itemsData.bank
                if bank then
                    for bi = 1, #bank do
                        local item = bank[bi]
                        usedSlots = usedSlots + 1
                        itemCount = itemCount + (item.stackCount or 1)
                    end
                end
                lastScan = math.max(lastScan, itemsData.bagsLastUpdate or 0, itemsData.bankLastUpdate or 0)
            end
        end
    end
    return itemCount, usedSlots, lastScan
end

--- Metrics for the fixed-header stats bar (Warband tree = personal + warband bank totals).
local function ResolveItemsSubTabStatsMetrics(addon, currentItemsSubTab)
    -- Bank > Mail: saved attachments across every character; mailboxes have no slot capacity.
    if currentItemsSubTab == "mail" then
        local Mail = ns.ItemsUI and ns.ItemsUI.Mail
        local attachments, lastScan = 0, 0
        if Mail then
            local _, n, _, last = Mail.SumMail(Mail.CollectMailCharacters(addon))
            attachments, lastScan = n, last
        end
        return attachments, attachments, nil, lastScan,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("inventory")) or "88ccff"
    end
    if currentItemsSubTab == "bagsizes" then
        local BS = ns.ItemsUI.BagSizes
        local recorded, bagSlots, bankSlots, last = BS.SumLayouts(BS.CollectCharacters(addon))
        return BS.StatsText(recorded, bagSlots, bankSlots), 0, nil, last,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("inventory")) or "88ccff"
    end
    if currentItemsSubTab == "warband" and ItemsWarbandUsesStorageTree() then
        local wbSlots, wbStacks, wbLast = 0, 0, 0
        -- No account bank (WoW Forever): All Characters counts the characters' items only.
        local hasWarbandBank = not (addon.SupportsFeature and not addon:SupportsFeature("warbandBank"))
        if hasWarbandBank and addon.GetWarbandBankOccupiedSlotTally then
            wbSlots, wbStacks, wbLast = addon:GetWarbandBankOccupiedSlotTally(false)
        end
        local pItems, pUsed, pLast = SumTrackedPersonalStorageFromCache(addon, false)
        local wbTotalSlots = 0
        local WARBAND_BAGS = ns.WARBAND_BAGS or { 13, 14, 15, 16, 17 }
        for wi = 1, hasWarbandBank and #WARBAND_BAGS or 0 do
            wbTotalSlots = wbTotalSlots + (C_Container.GetContainerNumSlots(WARBAND_BAGS[wi]) or 0)
        end
        if wbTotalSlots == 0 and wbSlots > 0 then
            wbTotalSlots = wbSlots
        end
        local usedSlots = wbSlots + pUsed
        local totalSlots = wbTotalSlots + pUsed
        if totalSlots < usedSlots then
            totalSlots = usedSlots
        end
        if not hasWarbandBank then totalSlots = nil end
        return (wbStacks or wbSlots) + pItems,
            usedSlots,
            totalSlots,
            math.max(wbLast, pLast),
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("warband")) or "a335ee"
    end

    local bankStats = addon:GetBankStatistics()
    if currentItemsSubTab == "warband" then
        local items = addon:GetWarbandBankItems() or {}
        local wb = bankStats.warband or {}
        return #items, wb.usedSlots or 0, wb.totalSlots or 0, wb.lastScan or 0,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("warband")) or "a335ee"
    elseif currentItemsSubTab == "guild" then
        if IsInGuild() then
            local items = addon:GetGuildBankItems() or {}
            local gb = bankStats.guild or {}
            if #items > 0 or (gb.lastScan or 0) > 0 or (gb.usedSlots or 0) > 0 then
                return #items, gb.usedSlots or 0, gb.totalSlots or 0, gb.lastScan or 0,
                    (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("guild")) or "00ff00"
            end
        end
        local agg = addon.GetGuildBankCacheAggregateStats and addon:GetGuildBankCacheAggregateStats()
        if agg and (agg.lastScan > 0 or agg.usedSlots > 0 or agg.itemCount > 0) then
            return agg.itemCount, agg.usedSlots, agg.totalSlots, agg.lastScan,
                (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("guild")) or "00ff00"
        end
        local items = addon:GetGuildBankItems() or {}
        local gb = bankStats.guild or {}
        return #items, gb.usedSlots or 0, gb.totalSlots or 0, gb.lastScan or 0,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("guild")) or "00ff00"
    elseif currentItemsSubTab == "inventory" then
        local items = addon:GetInventoryItems() or {}
        local bagsData = addon.db.char.bags or { usedSlots = 0, totalSlots = 0, lastScan = 0 }
        return #items, bagsData.usedSlots or 0, bagsData.totalSlots or 0, bagsData.lastScan or 0,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("inventory")) or "88ccff"
    elseif currentItemsSubTab == "personal" then
        local charKey = nil
        if addon.ResolveItemStorageReadKey then
            charKey = addon:ResolveItemStorageReadKey()
        elseif ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey then
            charKey = ns.CharacterService:ResolveSubsidiaryCharacterKey(addon, nil)
        end
        if addon.RequestPersonalBankScanIfNeeded then
            addon:RequestPersonalBankScanIfNeeded(true)
        elseif addon.EnsurePersonalBankScannedForDisplay then
            addon:EnsurePersonalBankScannedForDisplay()
        end
        local items = addon:GetBankItems() or {}
        local bankSlots, bankStacks, bankLast = 0, 0, 0
        if charKey and addon.GetItemStorageOccupiedSlotTally then
            bankSlots, bankStacks, bankLast = addon:GetItemStorageOccupiedSlotTally(charKey, "bank", true)
        end
        local itemCount = 0
        if #items > 0 then
            for ii = 1, #items do
                itemCount = itemCount + (items[ii].stackCount or 1)
            end
        elseif bankStacks and bankStacks > 0 then
            itemCount = bankStacks
        end
        local usedSlots = (#items > 0) and #items or (bankSlots or 0)
        local BANK_BAGS = ns.PERSONAL_BANK_BAGS or { -1, 6, 7, 8, 9, 10, 11 }
        local totalSlots = 0
        for bi = 1, #BANK_BAGS do
            totalSlots = totalSlots + (C_Container.GetContainerNumSlots(BANK_BAGS[bi]) or 0)
        end
        if totalSlots == 0 and usedSlots > 0 then
            totalSlots = usedSlots
        end
        if totalSlots < usedSlots then
            totalSlots = usedSlots
        end
        local lastScan = bankLast or 0
        if items and addon.GetItemsData and charKey then
            local idata = addon:GetItemsData(charKey)
            if idata and (idata.bankLastUpdate or 0) > lastScan then
                lastScan = idata.bankLastUpdate
            end
        end
        return itemCount, usedSlots, totalSlots, lastScan,
            (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("personal")) or "88ff88"
    end
    return 0, 0, 0, 0, (ns.UI_GetItemsContextStatHex and ns.UI_GetItemsContextStatHex("inventory")) or "ffffff"
end

-- EVENT LISTENERS (Real-time Updates)

local function RegisterItemsEvents(parent)
    if parent.itemsUpdateHandler then
        return  -- Already registered
    end
    parent.itemsUpdateHandler = true
    
    -- Debug print helper
    local DebugPrint = ns.DebugPrint
    local IsDebugModeEnabled = ns.IsDebugModeEnabled

    -- Check if Items tab is actually the active tab (parent:IsVisible() is not enough
    -- because the scroll child is shared across all tabs and always visible)
    local function IsItemsTabActive()
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        return mf and mf:IsShown() and mf.currentTab == "items"
    end

    -- Sync redraw on item metadata resolve (no timer-deferred DrawItemList for now).
    local function FlushItemsMetadataRedraw()
        if not IsItemsTabActive() or not parent then return end
        if WarbandNexus.RedrawItemsResultsOnly then
            WarbandNexus:RedrawItemsResultsOnly()
        end
    end
    
    -- WN_ITEMS_UPDATED: REMOVED â€” UI.lua's SchedulePopulateContent already handles
    -- items tab refresh via PopulateContent â†’ DrawItemList. Having both caused double rebuild.
    
    -- Async item metadata resolution (items that were "Loading..." now have real names)
    -- Keep: UI.lua does NOT handle WN_ITEM_METADATA_READY.
    WarbandNexus.RegisterMessage(ItemsUIEvents, E.ITEM_METADATA_READY, function(_, achievementID)
        -- An achievement reward item resolved (CollectionService_Achievements payload): not an Items batch (2026-10-22).
        if achievementID ~= nil then return end
        if not IsItemsTabActive() then return end
        -- Warband aggregate tree: storage embed listener handles metadata (in-place or RedrawStorageResultsOnly).
        if ItemsUsesStorageTreeEmbed() then
            return
        end
        -- Virtual list (Bags / Bank / Guild): item rows reference live cache objects â€” repaint visible rows only.
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        local rc = mf and mf.scrollChild and mf.scrollChild.resultsContainer
        if rc and rc._virtualUpdater then
            rc._virtualUpdater()
            return
        end
        if IsDebugModeEnabled and IsDebugModeEnabled() then
            DebugPrint(HEX.green .. "[ItemsUI]|r WN_ITEM_METADATA_READY received, refreshing names")
        end
        FlushItemsMetadataRedraw()
    end)
    
    if ns.IsDebugVerboseEnabled and ns.IsDebugVerboseEnabled() then
        DebugPrint(HEX.accent .. "[ItemsUI]|r Event listeners registered: WN_ITEM_METADATA_READY")
    end
end

-- STORAGE / WARBAND AGGREGATE TREE (merged from StorageUI.lua)
-- Saved data: unchanged (db.profile.storage*, db.global.*). Warband aggregate UI uses Items module toggle.
-- Requires StorageSectionLayout.lua to load BEFORE this file (see WarbandNexus.toc).

local function CompareCharNameLower(a, b)
    return SafeLower(a.name) < SafeLower(b.name)
end

local ItemsStorageEmbedEvents = {}

-- Reused buffers: avoid `{frame:GetChildren()}` allocations on every Storage full redraw (large trees).
local _wnStorTopScratch = {}
local _wnStorChildScratch = {}
local _wnStorReflowScratch = {}

-- One GetChildren() call per pack (the old loop re-called it per index: O(n) C calls each).
local function PackVarargsInto(dest, ...)
    local n = select("#", ...)
    for i = 1, n do
        dest[i] = (select(i, ...))
    end
    return n
end

local function PackChildrenInto(dest, frame)
    wipe(dest)
    return PackVarargsInto(dest, frame:GetChildren())
end

--- Vertical extent (px): container top to lowest shown child bottom. Matches ReflowStorageStackParentBody
--- (same global GetTop/GetBottom space); avoids mixing container top with a single tail frame when siblings exist.
local function MeasureStorageResultsContentExtent(container)
    if not container then return nil end
    local pTop = container:GetTop()
    if not pTop then return nil end
    local lowest = pTop
    local nc = PackChildrenInto(_wnStorChildScratch, container)
    for i = 1, nc do
        local c = _wnStorChildScratch[i]
        if c and c:IsShown() and not c._isVirtualRow and c ~= container.emptyStateContainer
            and not c._wnExcludedFromStorageExtent then
            local cb = c:GetBottom()
            if cb and cb < lowest then
                lowest = cb
            end
        end
    end
    local extent = pTop - lowest
    if extent < 1 then
        extent = math.max(0.1, container:GetHeight() or 0.1)
    end
    return extent
end

--- Items results width: scrollChild often reports 0 before layout; sync scrollChild from scroll viewport first.
local MIN_ITEMS_RESULTS_WIDTH = 280

local function ResolveItemsTabScrollContentWidth(scrollChild)
    if not scrollChild then return MIN_ITEMS_RESULTS_WIDTH end
    if ns.UI_EnsureMainScrollLayout then
        ns.UI_EnsureMainScrollLayout()
    end
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if ns.UI_ResolveResultsContainerPaintWidth then
        local rc = scrollChild.resultsContainer
        local w = ns.UI_ResolveResultsContainerPaintWidth(mf, rc)
        if w and w >= 1 then
            return math.max(MIN_ITEMS_RESULTS_WIDTH, w)
        end
    end
    if mf and ns.UI_ResolveMainTabBodyWidth then
        local w = ns.UI_ResolveMainTabBodyWidth(mf, scrollChild)
        if w and w >= 1 then
            return math.max(MIN_ITEMS_RESULTS_WIDTH, w)
        end
    end
    return MIN_ITEMS_RESULTS_WIDTH
end

--- Match RedrawItemsResultsOnly: keep scrollChild height and scrollbars aligned after Warband-only redraws.
local function SyncItemsTabScrollChrome(mf, scrollChild, contentHeight)
    if not mf or not scrollChild then return end
    if ns.UI_SyncMainTabScrollChrome then
        ns.UI_SyncMainTabScrollChrome(mf, scrollChild, 8 + (contentHeight or 0))
        return
    end
    local CONTENT_BOTTOM_PADDING = 8
    local tabBodyHeight = 8 + (contentHeight or 0)
    if mf.scroll then
        scrollChild:SetHeight(math.max(tabBodyHeight + CONTENT_BOTTOM_PADDING, mf.scroll:GetHeight() or 0))
    end
    if ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
        ns.UI.Factory:UpdateScrollBarVisibility(mf.scroll)
    end
    if ns.UI.Factory and ns.UI.Factory.UpdateHorizontalScrollBarVisibility then
        ns.UI.Factory:UpdateHorizontalScrollBarVisibility(mf.scroll)
    end
    local sc = mf.scroll
    if sc and sc.GetVerticalScrollRange and sc.GetVerticalScroll and sc.SetVerticalScroll then
        local maxV = sc:GetVerticalScrollRange() or 0
        local cur = sc:GetVerticalScroll() or 0
        if cur > maxV then
            sc:SetVerticalScroll(maxV)
        end
    end
end

--- Warband aggregate: banner while DrawStorageResults runs (heavy sync tree build).
local function EnsureWarbandDrawIndicator(container)
    if not container then return nil end
    local fs = container._wnWarbandDrawingText
    if not fs then
        fs = FontManager:CreateFontString(container, "body", "OVERLAY")
        fs:SetPoint("CENTER", container, "CENTER", 0, -48)
        fs:SetWidth(math.max(220, (container.GetWidth and container:GetWidth() or 400) - 48))
        fs:SetJustifyH("CENTER")
        fs:SetWordWrap(true)
        container._wnWarbandDrawingText = fs
    end
    if fs.SetWidth and container.GetWidth then
        local cw = container:GetWidth()
        if cw and cw > 48 then
            fs:SetWidth(cw - 48)
        end
    end
    local line1 = (ns.L and ns.L["ITEMS_LOADING"]) or "Loading..."
    local line2 = (ns.L and ns.L["ITEMS_WARBAND_UPDATING"]) or "Building Warband list..."
    local mutedHex = (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Muted")) or HEX.muted
    fs:SetText(mutedHex .. line1 .. "\n" .. line2 .. "|r")
    return fs
end

--- ItemsCacheService patches cached item tables in place; refresh row text/icons without full tree teardown.
local function TryRefreshStorageRowsMetadataInPlace(resultsContainer)
    if not resultsContainer then return false end
    local refs = resultsContainer._wnStorageRowRefs
    local fn = resultsContainer._wnStorageApplyRowVisual
    if not refs or #refs == 0 or type(fn) ~= "function" then
        return false
    end
    for i = 1, #refs do
        local row = refs[i]
        if row and row:IsShown() then
            local item = row._wnStorageItemRef
            if item then
                local rw = row:GetWidth()
                if rw and rw >= 1 then
                    local idx = row._wnStorageRowIdx or i
                    local loc = row._wnStorageLocText or ""
                    fn(row, item, idx, rw, loc)
                end
            end
        end
    end
    return true
end

--- Used by DrawStorageResults and partial leaf reflow (Bank > Warband aggregate tree).
local function ReflowStorageStackParentBody(stackParent, outerWrap, outerHeaderH)
    if not stackParent then return end
    local pTop = stackParent:GetTop()
    if not pTop then return end
    local lowest = pTop
    local nc = PackChildrenInto(_wnStorReflowScratch, stackParent)
    for i = 1, nc do
        local c = _wnStorReflowScratch[i]
        if c and c:IsShown() then
            local cb = c:GetBottom()
            if cb and cb < lowest then
                lowest = cb
            end
        end
    end
    local extent = pTop - lowest
    if extent < 1 then
        extent = math.max(0.1, stackParent:GetHeight() or 0.1)
    end
    stackParent:SetHeight(math.max(0.1, extent))
    if outerWrap and outerHeaderH then
        outerWrap:SetHeight(outerHeaderH + stackParent:GetHeight())
    end
end

local function RegisterStorageEvents(parent)
    if parent.storageUpdateHandler then
        return  -- Already registered
    end
    parent.storageUpdateHandler = true
    
    -- WN_ITEM_METADATA_READY: debounced tree redraw when in-place row refresh cannot run (see below).
    -- WN_ITEMS_UPDATED is handled by UI.lua PopulateContent only.
    local function IsItemsStorageTreeViewActive()
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not (mf and mf:IsShown() and mf.currentTab == "items") then return false end
        return ItemsUsesStorageTreeEmbed()
    end
    
    local function RunItemsStorageTreeEmbedRedraw()
        if not IsItemsStorageTreeViewActive() or not parent then return end
        local resultsContainer = parent.resultsContainer
        if resultsContainer and resultsContainer:GetParent() == parent and WarbandNexus.DrawStorageResults then
            local searchText = ""
            if SearchStateManager and SearchStateManager.GetQuery then
                searchText = SearchStateManager:GetQuery("items") or ""
            end
            local contentWidth = ResolveItemsTabScrollContentWidth(parent)
            local contentHeight = WarbandNexus:DrawStorageResults(resultsContainer, 0, contentWidth, searchText)
            resultsContainer:SetHeight(math.max(contentHeight or 1, 1))
            if ns.UI_AnnexResultsToScrollBottom then
                ns.UI_AnnexResultsToScrollBottom(resultsContainer, parent, SIDE_MARGIN, 8)
            end
            local mf2 = WarbandNexus.UI and WarbandNexus.UI.mainFrame
            if mf2 then
                SyncItemsTabScrollChrome(mf2, parent, contentHeight)
            end
        else
            WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, { tab = "items", skipCooldown = true, instantPopulate = true })
        end
    end
    
    -- WN_ITEM_METADATA_READY: prefer in-place row text refresh (TryRefreshStorageRowsMetadataInPlace).
    -- Full tree redraw (refs missing, e.g. before first draw completes) is a trailing debounce: a cold-cache
    -- warm-up sends many batches, and a leading-edge limit rebuilt the tree (restarting its chunk pump)
    -- every 0.12s while dropping the last batch.
    local METADATA_REFRESH_DEBOUNCE = 0.35
    local metadataRedrawTimer = nil

    WarbandNexus.RegisterMessage(ItemsStorageEmbedEvents, E.ITEM_METADATA_READY, function(_, achievementID)
        if achievementID ~= nil then return end  -- achievement reward item, not an Items batch (2026-10-22)
        if not IsItemsStorageTreeViewActive() then return end
        local rc = parent.resultsContainer
        if rc and TryRefreshStorageRowsMetadataInPlace(rc) then
            return
        end
        if metadataRedrawTimer then
            metadataRedrawTimer:Cancel()
        end
        metadataRedrawTimer = C_Timer.NewTimer(METADATA_REFRESH_DEBOUNCE, function()
            metadataRedrawTimer = nil
            if not IsItemsStorageTreeViewActive() then return end
            RunItemsStorageTreeEmbedRedraw()
        end)
    end)
end


--- Redraw Storage scroll content only (results container). Skips PopulateContent, scrollChild purge,
--- and UI_MAIN_REFRESH_REQUESTED debounce â€” use after section toggles for perf.
function WarbandNexus:RedrawStorageResultsOnly()
    local mf = self.UI and self.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return end
    if not ItemsUsesStorageTreeEmbed() then return end
    local scrollChild = mf.scrollChild
    if not scrollChild then return end
    local rc = scrollChild.resultsContainer
    if not rc or rc:GetParent() ~= scrollChild then return end
    local width = ResolveItemsTabScrollContentWidth(scrollChild)
    local q = ""
    if SearchStateManager and SearchStateManager.GetQuery then
        q = SearchStateManager:GetQuery("items") or ""
    end
    local contentHeight = self:DrawStorageResults(rc, 0, width, q)
    rc:SetHeight(math.max(contentHeight or 1, 1))
    local annexSide = (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin()) or SIDE_MARGIN
    if ns.UI_AnnexResultsToScrollBottom then
        ns.UI_AnnexResultsToScrollBottom(rc, scrollChild, annexSide, 8)
    end
    SyncItemsTabScrollChrome(mf, scrollChild, contentHeight)
end

--- After leaf type section height changes (no full DrawStorageResults), resize results container from layout tail.
function WarbandNexus:SyncStorageResultsLayoutFromTail(resultsContainer)
    if not resultsContainer then return end
    local mf = self.UI and self.UI.mainFrame
    if mf and mf.currentTab ~= "items" then return end
    local pad = GetLayout().minBottomSpacing or 0
    local extent = MeasureStorageResultsContentExtent(resultsContainer)
    if extent then
        resultsContainer:SetHeight(math.max(1, extent + pad))
    else
        local tail = resultsContainer._wnStorageLayoutTail
        if tail and resultsContainer.GetTop and tail.GetBottom then
            local pTop = resultsContainer:GetTop()
            local bot = tail:GetBottom()
            if pTop and bot then
                local measured = pTop - bot + pad
                resultsContainer:SetHeight(math.max(1, measured))
            end
        end
    end
    if mf and mf.scroll and ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
        ns.UI.Factory:UpdateScrollBarVisibility(mf.scroll)
    end
    local sc = mf and mf.scroll
    if sc and sc.GetVerticalScrollRange and sc.GetVerticalScroll and sc.SetVerticalScroll then
        local maxV = sc:GetVerticalScrollRange() or 0
        local cur = sc:GetVerticalScroll() or 0
        if cur > maxV then
            sc:SetVerticalScroll(maxV)
        end
    end
    if mf and mf._virtualScrollUpdate then
        mf._virtualScrollUpdate()
    end
    if resultsContainer and ns.UI_AnnexResultsToScrollBottom then
        local sc = resultsContainer:GetParent()
        if sc then
            ns.UI_AnnexResultsToScrollBottom(resultsContainer, sc, SIDE_MARGIN, 8)
        end
    end
end

-- 2026-10-22: search matching runs over every stored item (3-8k) on each redraw, and ITEM_METADATA_READY
-- repeats it with the same text. Lowered names are kept for the session; a hyperlink is lowered only when
-- the name misses, and its hit is kept until the search text changes. Same results as lowering both each time.
local itemSearchMemo = { names = {}, nameCount = 0, linkHits = {}, linkQuery = nil }

function itemSearchMemo.LowerName(s)
    if not s then return "" end
    if issecretvalue and issecretvalue(s) then return "" end
    local low = itemSearchMemo.names[s]
    if low then return low end
    low = s:lower()
    if itemSearchMemo.nameCount >= 20000 then  -- bound session memory; refills on the next search
        wipe(itemSearchMemo.names)
        itemSearchMemo.nameCount = 0
    end
    itemSearchMemo.names[s] = low
    itemSearchMemo.nameCount = itemSearchMemo.nameCount + 1
    return low
end

--- Partial update for Bank > Warband type leaf (avoid full DrawStorageResults on expand/collapse).
--- Also the single item search matcher for the Storage tree and the Items flat list.
function WarbandNexus:_StorageLeafItemMatchesSearch(item, storageSearchText)
    if issecretvalue and issecretvalue(storageSearchText) then
        return true
    end
    if not storageSearchText or storageSearchText == "" then
        return true
    end
    local hit = itemSearchMemo.LowerName(item.name):find(storageSearchText, 1, true)
    if hit then return hit end
    local linkStr = item.itemLink or item.link
    if not linkStr or (issecretvalue and issecretvalue(linkStr)) then return nil end
    local memo = itemSearchMemo
    if memo.linkQuery ~= storageSearchText then
        wipe(memo.linkHits)
        memo.linkQuery = storageSearchText
    end
    local linkHit = memo.linkHits[linkStr]
    if linkHit == nil then
        linkHit = linkStr:lower():find(storageSearchText, 1, true) or false
        memo.linkHits[linkStr] = linkHit
    end
    return linkHit or nil
end

function WarbandNexus:_CollectPersonalTypeItems(charKey, typeName)
    local out = {}
    local itemsData = self:GetItemsData(charKey)
    if not itemsData then
        return out
    end
    local function pushBagList(bagList)
        if not bagList then
            return
        end
        for bi = 1, #bagList do
            local item = bagList[bi]
            if item and item.itemID then
                if ResolveItemCategoryName then
                    if ResolveItemCategoryName(item) == typeName then
                        out[#out + 1] = item
                    end
                else
                    local cid = item.classID
                    if not cid then
                        cid = GetItemClassID(item.itemID)
                        item.classID = cid
                    end
                    if GetItemTypeName(cid) == typeName then
                        out[#out + 1] = item
                    end
                end
            end
        end
    end
    pushBagList(itemsData.bags)
    pushBagList(itemsData.bank)
    return out
end

function WarbandNexus:_CollectWarbandTypeItems(typeName)
    local out = {}
    local warbandData = self:GetWarbandBankData()
    if not warbandData or not warbandData.items then
        return out
    end
    for ii = 1, #warbandData.items do
        local item = warbandData.items[ii]
        if item and item.itemID then
            if ResolveItemCategoryName then
                if ResolveItemCategoryName(item) == typeName then
                    out[#out + 1] = item
                end
            else
                local cid = item.classID
                if not cid then
                    cid = GetItemClassID(item.itemID)
                    item.classID = cid
                end
                if GetItemTypeName(cid) == typeName then
                    out[#out + 1] = item
                end
            end
        end
    end
    return out
end

function WarbandNexus:_CollectGuildTypeItems(guildName, typeName)
    local out = {}
    if not guildName or (issecretvalue and issecretvalue(guildName)) then
        return out
    end
    local guildData = self.db.global.guildBank and self.db.global.guildBank[guildName]
    if not guildData then
        return out
    end
    for tabIndex, tabData in pairs(guildData.tabs or {}) do
        for slotID, item in pairs(tabData.items or {}) do
            if item and item.itemID then
                if ResolveItemCategoryName then
                    if ResolveItemCategoryName(item) == typeName then
                        item.tabIndex = tabIndex
                        item.slotID = slotID
                        item.tabName = tabData.name
                        item.guildName = guildName
                        item.source = "guild"
                        out[#out + 1] = item
                    end
                else
                    local cid = item.classID
                    if not cid then
                        cid = GetItemClassID(item.itemID)
                        item.classID = cid
                    end
                    if GetItemTypeName(cid) == typeName then
                        item.tabIndex = tabIndex
                        item.slotID = slotID
                        item.tabName = tabData.name
                        item.guildName = guildName
                        item.source = "guild"
                        out[#out + 1] = item
                    end
                end
            end
        end
    end
    return out
end

--- Remove pooled storage row pointers for one leaf's rowsContainer (partial expand/collapse).
--- Must run before ReleasePooledRowsInSubtree so row:GetParent() still matches.
local function PruneStorageRowRefsForRowsContainer(refs, rowsContainer)
    if not refs or not rowsContainer then
        return
    end
    for i = #refs, 1, -1 do
        local row = refs[i]
        if row and row:GetParent() == rowsContainer then
            tremove(refs, i)
        end
    end
end

function WarbandNexus:_RenderStorageLeafRowsQuick(rowsContainer, rowWidth, typeItemsForRows, locTextForItem, storageSearchText, populateRow, resultsContainer)
    if not rowsContainer then
        return 0
    end
    rowsContainer._wnVirtualContentHeight = nil
    local searchActive = storageSearchText
        and not (issecretvalue and issecretvalue(storageSearchText))
        and storageSearchText ~= ""
    local stride = STORAGE_ROW_STRIDE
    local y = 0
    local rowIdx = 0
    local pop = type(populateRow) == "function" and populateRow
    for ti = 1, #typeItemsForRows do
        local item = typeItemsForRows[ti]
        if not searchActive or self:_StorageLeafItemMatchesSearch(item, storageSearchText) then
            rowIdx = rowIdx + 1
            local row = AcquireStorageRow(rowsContainer, rowWidth, STORAGE_ROW_HEIGHT)
            if row then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", rowsContainer, "TOPLEFT", 0, -y)
                row:Show()
                local loc = ""
                if locTextForItem then
                    loc = locTextForItem(item) or ""
                end
                if pop then
                    pcall(pop, row, item, rowIdx, rowWidth, loc)
                end
                row._wnStorageItemRef = item
                row._wnStorageRowIdx = rowIdx
                row._wnStorageLocText = loc
                if resultsContainer and resultsContainer._wnStorageRowRefs then
                    tinsert(resultsContainer._wnStorageRowRefs, row)
                end
                y = y + stride
            end
        end
    end
    if y <= 0 then
        rowsContainer:SetHeight(0.1)
        return 0
    end
    rowsContainer._wnVirtualContentHeight = y
    rowsContainer:SetHeight(math.max(0.1, y))
    return y
end

function WarbandNexus:_ApplyStorageTypeLeafTogglePartial(wrap)
    local mfInv = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local rcInv = mfInv and mfInv.scrollChild and mfInv.scrollChild.resultsContainer
    if not wrap or not wrap._wnStorageLeafMeta then
        self:RedrawStorageResultsOnly()
        return
    end
    local meta = wrap._wnStorageLeafMeta
    local rows = wrap._wnRowsContainer
    if not rows then
        self:RedrawStorageResultsOnly()
        return
    end
    local exp = self:GetStorageTreeExpandState().categories[meta.storageKey] == true
    local TYPE_H = meta.typeHeaderH or StorageSectionLayout.GetTypeSectionHeaderHeight()
    local q = ""
    if SearchStateManager and SearchStateManager.GetQuery and meta.searchQueryTabKey then
        q = SearchStateManager:GetQuery(meta.searchQueryTabKey) or ""
    end
    if rcInv and rcInv._wnStorageRowRefs then
        PruneStorageRowRefsForRowsContainer(rcInv._wnStorageRowRefs, rows)
    end
    if exp then
        local items
        if meta.kind == "personal_type" then
            items = self:_CollectPersonalTypeItems(meta.charKey, meta.typeName)
        elseif meta.kind == "guild_type" then
            items = self:_CollectGuildTypeItems(meta.guildName, meta.typeName)
        else
            items = self:_CollectWarbandTypeItems(meta.typeName)
        end
        if not meta.locTextForItem or type(meta.locTextForItem) ~= "function" then
            self:RedrawStorageResultsOnly()
            return
        end
        if not ns.ItemsUI._storageNameCache then
            ns.ItemsUI._storageNameCache = {}
        end
        local h = self:_RenderStorageLeafRowsQuick(rows, meta.rowWidth, items, meta.locTextForItem, q, meta.populateRow, rcInv)
        rows._wnSectionFullH = h
        rows:Show()
        rows:SetHeight(math.max(0.1, h))
        wrap:SetHeight(TYPE_H + math.max(0.1, h))
    else
        if ReleasePooledRowsInSubtree then
            ReleasePooledRowsInSubtree(rows)
        end
        rows:Hide()
        rows:SetHeight(0.1)
        rows._wnSectionFullH = 0
        wrap:SetHeight(TYPE_H + 0.1)
    end
    if rcInv then
        WarbandNexus:SyncStorageResultsLayoutFromTail(rcInv)
    end
end

-- STORAGE RESULTS RENDERING (Separated for search refresh)

local function StorageTreeHasExpandedCategory(expanded)
    if not expanded or not expanded.categories then
        return false
    end
    for _, v in pairs(expanded.categories) do
        if v == true then
            return true
        end
    end
    return false
end

--- Embed Warband tree: lazy decompress only when a section the user opened needs item rows.
local function StorageScanAllowLazyBackfill(embedItemsWarband, expanded, expandAllActive)
    if not embedItemsWarband then
        return true
    end
    if expandAllActive then
        return true
    end
    if expanded.personal or expanded.warband then
        return true
    end
    return StorageTreeHasExpandedCategory(expanded)
end

--- Avoid empty-state wipe while the user has an expanded Personal / Warband / character / type node open.
local function StorageEmbedHasVisibleExpandedSections(expandAllActive, expanded)
    if expandAllActive then
        return true
    end
    if expanded.personal or expanded.warband then
        return true
    end
    return StorageTreeHasExpandedCategory(expanded)
end

local function StorageTreeHasExpandedPrefixCategory(expanded, prefix)
    if not expanded or not expanded.categories or not prefix or prefix == "" then
        return false
    end
    for k, v in pairs(expanded.categories) do
        if v == true and type(k) == "string" and string.sub(k, 1, #prefix) == prefix then
            return true
        end
    end
    return false
end

local function StoragePersonalSectionVisible(personalTotalMatches, embedItemsWarband, expandAllActive, expanded)
    if personalTotalMatches > 0 then
        return true
    end
    if not embedItemsWarband then
        return false
    end
    if expandAllActive or expanded.personal then
        return true
    end
    return StorageTreeHasExpandedPrefixCategory(expanded, "personal_")
end

local function StorageWarbandSectionVisible(warbandTotalMatches, embedItemsWarband, expandAllActive, expanded)
    if warbandTotalMatches > 0 then
        return true
    end
    if not embedItemsWarband then
        return false
    end
    if expandAllActive or expanded.warband then
        return true
    end
    return StorageTreeHasExpandedPrefixCategory(expanded, "warband_")
end

local function StorageGuildSectionVisible(guildTotalMatches, embedItemsGuild, expandAllActive, expanded)
    if guildTotalMatches > 0 then
        return true
    end
    if not embedItemsGuild then
        return false
    end
    if expandAllActive then
        return true
    end
    return StorageTreeHasExpandedPrefixCategory(expanded, "guild_")
end

-- Storage draw: Modules/UI/ItemsUI_StorageDraw.lua

function WarbandNexus:DrawItemList(parent)
    -- Register event listeners (only once)
    RegisterItemsEvents(parent)
    RegisterStorageEvents(parent)
    -- Set again only once the results body is painted (loading / disabled paths return early).
    parent._wnItemsResultsPainted = nil
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local chrome = ns.UI_BeginTabChromeLayout and ns.UI_BeginTabChromeLayout(mf)
    local fixedHeader = mf and mf.fixedHeader
    local headerParent = (chrome and chrome.headerParent) or fixedHeader or parent
    local headerYOffset = (chrome and chrome.yOffset) or 0
    local contentSide = (chrome and chrome.side) or (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin()) or SIDE_MARGIN
    -- Page stack: every chrome block goes through UI_PageStack_Place (create + reposition share it).
    chrome = chrome or { headerParent = headerParent, yOffset = headerYOffset, side = contentSide }
    local width = ResolveItemsTabScrollContentWidth(parent)
    
    -- Hide empty state container (will be shown again if needed)
    if parent.emptyStateContainer then
        parent.emptyStateContainer:Hide()
    end
    HideAllItemsEmptyStateCards(parent)
    
    -- PERFORMANCE: Release pooled frames for partial redraw calls.
    -- PopulateContent already does this once per full-tab render.
    if not parent._preparedByPopulate then
        ReleaseAllPooledChildren(parent)
    end

    local scrollTopY = (ns.UI_GetTabScrollContentStartY and ns.UI_GetTabScrollContentStartY()) or 8
    local itemsModuleEnabled = ns.Utilities:IsModuleEnabled("items")
    local itemsLoading = ns.ItemsLoadingState and ns.ItemsLoadingState.isLoading
    local hdrCache = mf and mf._itemsFixedHeaderCache
    local headerDone = false
    local currentItemsSubTab = ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() or "inventory"
    local itemsSearchText = SearchStateManager:GetQuery("items")

    if hdrCache and hdrCache.titleCard and itemsModuleEnabled and not itemsLoading then
        local repositionHdr = ns.ItemsUI.RepositionItemsFixedHeader
        headerYOffset = repositionHdr and repositionHdr(mf, hdrCache, headerParent, chrome, headerYOffset, contentSide, self) or headerYOffset
        parent._itemsSubTabBar = hdrCache.subTabBar
        parent._itemsGoldDisplay = hdrCache.goldDisplay
        parent._itemsStatsText = hdrCache.statsText
        if ns.UI_CommitTabFixedHeader then
            ns.UI_CommitTabFixedHeader(mf, headerYOffset)
        elseif fixedHeader then
            fixedHeader:SetHeight(headerYOffset)
        end
        headerDone = true
    end

    if not headerDone then
    local r, g, b = COLORS.accent[1], COLORS.accent[2], COLORS.accent[3]
    local hexColor = format("%02x%02x%02x", r * 255, g * 255, b * 255)
    local accentColor = COLORS.accent
    local tm = ns.UI_GetTitleCardToolbarMetrics and ns.UI_GetTitleCardToolbarMetrics() or {}
    local itemsToolbarReserve = (ns.UI_ComputeTitleToolbarReserve and ns.UI_ComputeTitleToolbarReserve({
        tm.actionW or 100,
        tm.actionW or 100,
    })) or 230
    local titleCard = select(1, ns.UI_CreateStandardTabTitleCard(headerParent, {
        tabKey = "items",
        titleText = "|cff" .. hexColor .. ((ns.L and ns.L["ITEMS_HEADER"]) or "Bank Items") .. "|r",
        subtitleText = ns.L_GameType("ITEMS_SUBTITLE", "Browse your Warband Bank and Personal Items (Bank + Inventory)"),
        textRightInset = itemsToolbarReserve,
    }))
    headerYOffset = ns.UI_PageStack_Place(chrome, titleCard)
    
    -- Gold Target and Money Logs move gold to / from the account bank; Forever has none.
    local hasWarbandBank = not (self.SupportsFeature and not self:SupportsFeature("warbandBank"))
    local goldMgrBtn = hasWarbandBank and ns.UI_CreateTitleToolbarTextButton(titleCard, {
        preset = "action",
        autoWidth = true,
        text = (ns.L and ns.L["GOLD_MANAGER_BTN"]) or "Gold Target",
        onClick = function()
            if self.ShowGoldManagementPopup then
                self:ShowGoldManagementPopup()
            end
        end,
    })
    if goldMgrBtn then
        ns.UI_AnchorTitleToolbarControlRight(titleCard, goldMgrBtn)
    end

    local moneyLogsBtn = hasWarbandBank and ns.UI_CreateTitleToolbarTextButton(titleCard, {
        preset = "action",
        autoWidth = true,
        text = (ns.L and ns.L["MONEY_LOGS_BTN"]) or "Money Logs",
        onClick = function()
            if self.ShowCharacterBankMoneyLogPopup then
                self:ShowCharacterBankMoneyLogPopup()
            end
        end,
    })
    if moneyLogsBtn and goldMgrBtn then
        ns.UI_ChainTitleToolbarControl(titleCard, moneyLogsBtn, goldMgrBtn)
    end

    local depositMgrBtn
    -- Both deposit destinations are account-bank era: Enum.BankType.Account and the character
    -- reagent bank. Neither exists on WoW Forever, so the button would open a popup that can
    -- only fail -- it is not created there at all.
    if not (self.SupportsFeature and not self:SupportsFeature("warbandBank")) then
        depositMgrBtn = ns.UI_CreateTitleToolbarTextButton(titleCard, {
            preset = "action",
            autoWidth = true,
            text = (ns.L and ns.L["REAGENT_DEPOSIT_BTN"]) or "Reagents",
            onClick = function()
                if self.ShowReagentDepositPopup then
                    self:ShowReagentDepositPopup()
                end
            end,
        })
    end
    if depositMgrBtn then
        local rightAnchor = moneyLogsBtn or goldMgrBtn
        if rightAnchor then
            ns.UI_ChainTitleToolbarControl(titleCard, depositMgrBtn, rightAnchor)
        else
            ns.UI_AnchorTitleToolbarControlRight(titleCard, depositMgrBtn)
        end
    end

    if ns.UI_HideTitleCardExpandCollapseControls then
        ns.UI_HideTitleCardExpandCollapseControls(parent)
    end

    titleCard:Show()

    -- Check if module is disabled - show beautiful disabled state card
    if not ns.Utilities:IsModuleEnabled("items") then
        if ns.UI_HideTitleCardExpandCollapseControls then
            ns.UI_HideTitleCardExpandCollapseControls(parent)
        end
        if parent._wnResultsAnnexSheet then parent._wnResultsAnnexSheet:Hide() end
        if ns.UI_CommitTabFixedHeader then ns.UI_CommitTabFixedHeader(mf, headerYOffset) elseif fixedHeader then fixedHeader:SetHeight(headerYOffset) end
        local CreateDisabledCard = ns.UI_CreateDisabledModuleCard
        local cardHeight = CreateDisabledCard(parent, scrollTopY, (ns.L and ns.L["ITEMS_DISABLED_TITLE"]) or "Warband Bank Items")
        return scrollTopY + cardHeight
    end
    
    if ns.ItemsLoadingState and ns.ItemsLoadingState.isLoading then
        if parent._wnResultsAnnexSheet then parent._wnResultsAnnexSheet:Hide() end
        if ns.UI_CommitTabFixedHeader then ns.UI_CommitTabFixedHeader(mf, headerYOffset) elseif fixedHeader then fixedHeader:SetHeight(headerYOffset) end
        local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
        if UI_CreateLoadingStateCard then
            local newYOffset = UI_CreateLoadingStateCard(parent, scrollTopY, ns.ItemsLoadingState, (ns.L and ns.L["ITEMS_LOADING"]) or "Loading Inventory Data")
            return newYOffset
        end
    end
    
    -- Get state from namespace (managed by main UI.lua)
    currentItemsSubTab = ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() or currentItemsSubTab
    itemsSearchText = SearchStateManager:GetQuery("items") or itemsSearchText
    local expandedGroups = ns.UI_GetExpandedGroups()
    
    local accentColor = COLORS.accent
    local itemsBankSubTabBar = CreateItemsBankSubTabBar(headerParent, headerYOffset, currentItemsSubTab, accentColor, contentSide)
    headerYOffset = ns.UI_PageStack_Place(chrome, itemsBankSubTabBar, ITEMS_BANK_SUBTAB_BTN_HEIGHT)

    local goldDisplay = FontManager:CreateFontString(itemsBankSubTabBar, "body", "OVERLAY")
    goldDisplay:SetPoint("RIGHT", itemsBankSubTabBar, "RIGHT", -10, 0)
    local FormatMoney = ns.UI_FormatMoney

    local hasWarbandBank = not (WarbandNexus.SupportsFeature and not WarbandNexus:SupportsFeature("warbandBank"))
    if currentItemsSubTab == "personal" or (currentItemsSubTab == "warband" and not hasWarbandBank) then
        goldDisplay:Hide()
    else
        goldDisplay:Show()
    end

    if currentItemsSubTab == "warband" and hasWarbandBank then
        -- Warband Bank gold (account-wide)
        local warbandGold = ns.Utilities:GetWarbandBankMoney() or 0
        if FormatMoney then
            goldDisplay:SetText(FormatMoney(warbandGold, 14))
        else
            goldDisplay:SetText(WarbandNexus:API_FormatMoney(warbandGold))
        end
    elseif currentItemsSubTab == "guild" then
        -- Guild Bank gold (ONLY use cached value from scan - no live API fallback)
        local guildGold = nil
        if IsInGuild() then
            local guildName = GetGuildInfo("player")
            if issecretvalue and issecretvalue(guildName) then guildName = nil end
            if guildName and WarbandNexus.db.global.guildBank and WarbandNexus.db.global.guildBank[guildName] then
                guildGold = WarbandNexus.db.global.guildBank[guildName].cachedGold
            end
        elseif WarbandNexus.GetGuildBankCacheAggregateStats then
            local agg = WarbandNexus:GetGuildBankCacheAggregateStats()
            guildGold = agg and agg.cachedGold
        end
        if guildGold then
            if FormatMoney then
                goldDisplay:SetText(FormatMoney(guildGold, 14))
            else
                goldDisplay:SetText(WarbandNexus:API_FormatMoney(guildGold))
            end
        elseif CanViewGuildBankSubTab() then
            goldDisplay:SetText(ItemsDimMarkup(((ns.L and ns.L["NO_SCAN"]) or "Not scanned")))
        else
            goldDisplay:SetText(ItemsDimMarkup(((ns.L and ns.L["NOT_IN_GUILD"]) or "Not in guild")))
        end
    elseif currentItemsSubTab == "mail" then
        local Mail = ns.ItemsUI and ns.ItemsUI.Mail
        local mailGold = 0
        if Mail then
            local _, _, gold = Mail.SumMail(Mail.CollectMailCharacters(WarbandNexus))
            mailGold = gold
        end
        if FormatMoney then
            goldDisplay:SetText(FormatMoney(mailGold, 14))
        else
            goldDisplay:SetText(WarbandNexus:API_FormatMoney(mailGold))
        end
    elseif currentItemsSubTab == "inventory" then
        -- Character inventory gold (current character only)
        local charGold = ns.Utilities:GetLiveCharacterMoneyCopper(0)
        if FormatMoney then
            goldDisplay:SetText(FormatMoney(charGold, 14))
        else
            goldDisplay:SetText(WarbandNexus:API_FormatMoney(charGold))
        end
    elseif goldDisplay:IsShown() then
        goldDisplay:SetText("")
    end

    local CreateSearchBox = ns.UI_CreateSearchBox
    local itemsSearchText = SearchStateManager:GetQuery("items")
    
    local searchBox = CreateSearchBox(headerParent, width, (ns.L and ns.L["ITEMS_SEARCH"]) or "Search items...", function(text)
        SearchStateManager:SetSearchQuery("items", text)
        local resultsContainer = parent.resultsContainer
        if resultsContainer then
            SearchResultsRenderer:PrepareContainer(resultsContainer)
            local sub = ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() or "personal"
            local contentHeight
            if ItemsUsesStorageTreeEmbed() then
                local rw = ResolveItemsTabScrollContentWidth(parent)
                contentHeight = WarbandNexus:DrawStorageResults(resultsContainer, 0, rw, text)
            else
                contentHeight = WarbandNexus:DrawItemsResults(resultsContainer, 0, width, sub, text)
            end
            resultsContainer:SetHeight(math.max(contentHeight or 1, 1))
            if ns.UI_AnnexResultsToScrollBottom and parent then
                ns.UI_AnnexResultsToScrollBottom(resultsContainer, parent, contentSide, 8)
            end
        end
    end, nil, itemsSearchText, "items")
    
    headerYOffset = ns.UI_PageStack_Place(chrome, searchBox, (GetLayout().PAGE_STACK or {}).SEARCH_HEIGHT or 32)
    
    local statsBar, statsText = CreateStatsBar(headerParent, ITEMS_STATS_BAR_HEIGHT)
    headerYOffset = ns.UI_PageStack_Place(chrome, statsBar, ITEMS_STATS_BAR_HEIGHT)
    statsText:ClearAllPoints()
    statsText:SetPoint("LEFT", contentSide, 0)
    local itemCount, usedSlots, totalSlots, lastScan, colorHex =
        ResolveItemsSubTabStatsMetrics(self, currentItemsSubTab)
    statsText:SetText(FormatItemsBankStatsLine(colorHex, itemCount, usedSlots, totalSlots, lastScan))

    parent._itemsSubTabBar = itemsBankSubTabBar
    parent._itemsGoldDisplay = goldDisplay
    parent._itemsStatsText = statsText

    if mf and itemsModuleEnabled and not itemsLoading then
        mf._itemsFixedHeaderCache = {
            titleCard = titleCard,
            goldMgrBtn = goldMgrBtn,
            moneyLogsBtn = moneyLogsBtn,
            subTabBar = itemsBankSubTabBar,
            goldDisplay = goldDisplay,
            searchBox = searchBox,
            statsBar = statsBar,
            statsText = statsText,
        }
    end

    -- Set fixedHeader height so scroll area starts below all header elements
    if ns.UI_CommitTabFixedHeader then
        ns.UI_CommitTabFixedHeader(mf, headerYOffset)
    elseif fixedHeader then
        fixedHeader:SetHeight(headerYOffset)
    end
    end

    local acquireResults = ns.ItemsUI.AcquireItemsResultsContainer
    local resultsContainer = acquireResults and acquireResults(parent, scrollTopY, contentSide)
        or error("ItemsUI_StorageDraw.lua must load after ItemsUI.lua (AcquireItemsResultsContainer missing)")

    local contentHeight
    if ItemsUsesStorageTreeEmbed() then
        if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
            SearchResultsRenderer:PrepareContainer(resultsContainer)
        end
        contentHeight = self:DrawStorageResults(resultsContainer, 0, width, itemsSearchText)
    else
        contentHeight = self:DrawItemsResults(resultsContainer, 0, width, currentItemsSubTab, itemsSearchText)
    end
    resultsContainer:SetHeight(math.max(contentHeight or 1, 1))
    parent._wnItemsResultsPainted = true

    return scrollTopY + (contentHeight or 0)
end

--- Flat-list paint cache: tab pool revisits skip regroup/sort when sub-tab, search, items, and expand state are unchanged.
local function ItemsExpandGroupsSig(subTab, expandedGroups, expandAll)
    if expandAll then return "all" end
    if not expandedGroups then return "" end
    local prefix = (subTab or "") .. "_"
    local parts = {}
    for k, v in pairs(expandedGroups) do
        if v and type(k) == "string" and k:sub(1, #prefix) == prefix then
            parts[#parts + 1] = k
        end
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

--- Redraw Items scroll results only (virtual list + group headers). Skips PopulateContent /
--- scrollChild purge â€” same contract as RedrawStorageResultsOnly for expand/collapse perf.
function WarbandNexus:RedrawItemsResultsOnly()
    local mf = self.UI and self.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return end
    local scrollChild = mf.scrollChild
    if not scrollChild then return end
    local rc = scrollChild.resultsContainer
    if not rc or rc:GetParent() ~= scrollChild then return end
    HideAllItemsEmptyStateCards(rc)
    if ns.UI_EnsureMainScrollLayout then
        ns.UI_EnsureMainScrollLayout()
    end
    local width = ResolveItemsTabScrollContentWidth(scrollChild)
    if rc.SetWidth and width and width >= 1 then
        rc:SetWidth(math.max(1, width))
    end
    local q = ""
    if SearchStateManager and SearchStateManager.GetQuery then
        q = SearchStateManager:GetQuery("items") or ""
    end
    local subTab = (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()) or "personal"

    if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
        SearchResultsRenderer:PrepareContainer(rc)
    end

    local contentHeight
    if ItemsUsesStorageTreeEmbed() then
        contentHeight = self:DrawStorageResults(rc, 0, width, q)
    else
        contentHeight = self:DrawItemsResults(rc, 0, width, subTab, q)
    end
    rc:SetHeight(math.max(contentHeight or 1, 1))
    local annexSide = (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin()) or SIDE_MARGIN
    if ns.UI_AnnexResultsToScrollBottom then
        ns.UI_AnnexResultsToScrollBottom(rc, scrollChild, annexSide, 8)
    end

    SyncItemsTabScrollChrome(mf, scrollChild, contentHeight)
end

--- Bag / item data changed on a flat-list sub-tab (Bags, Bank): refresh the gold / stats line and the
--- results list in place; the title card, sub-tab bar and search box do not depend on bag contents.
--- Returns false when a full PopulateContent is needed: other tab, Storage-tree sub-tabs (Warband,
--- Guild), loading / disabled / untracked state, or the results body was not painted by DrawItemList
--- (2026-10-22: every ITEMS_UPDATED / BAGS_UPDATED re-ran PopulateContent for the whole tab).
function WarbandNexus:TryRefreshItemsResultsForBagUpdate()
    local mf = self.UI and self.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return false end
    local subTab = ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()
    if subTab ~= "inventory" and subTab ~= "personal" then return false end
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("items")) then return false end
    if ns.ItemsLoadingState and ns.ItemsLoadingState.isLoading then return false end
    if ns.CharacterService and not ns.CharacterService:IsCharacterTracked(self) then return false end
    local sc = mf.scrollChild
    local rc = sc and sc.resultsContainer
    if not rc or rc:GetParent() ~= sc or not sc._wnItemsResultsPainted or not sc._itemsStatsText then
        return false
    end
    if subTab == "inventory" and sc._itemsGoldDisplay then
        local charGold = ns.Utilities:GetLiveCharacterMoneyCopper(0)
        local FormatMoney = ns.UI_FormatMoney
        if FormatMoney then
            sc._itemsGoldDisplay:SetText(FormatMoney(charGold, 14))
        else
            sc._itemsGoldDisplay:SetText(self:API_FormatMoney(charGold))
        end
    end
    local itemCount, usedSlots, totalSlots, lastScan, colorHex = ResolveItemsSubTabStatsMetrics(self, subTab)
    sc._itemsStatsText:SetText(FormatItemsBankStatsLine(colorHex, itemCount, usedSlots, totalSlots, lastScan))
    self:RedrawItemsResultsOnly()
    return true
end

--- Build grouped flat list for Items virtual scroll. Returns flatList, endYOffset, itemCount, itemsSearchActive;
--- flatList is nil when there are no items (caller renders empty state).
function WarbandNexus:BuildItemsVirtualFlatList(width, currentItemsSubTab, itemsSearchText, startYOffset)
    local itemsSearchActive = itemsSearchText
        and not (issecretvalue and issecretvalue(itemsSearchText))
        and itemsSearchText ~= ""

    local expandedGroups = ns.UI_GetExpandedGroups()

    local items = {}
    if currentItemsSubTab == "warband" then
        items = self:GetWarbandBankItems() or {}
    elseif currentItemsSubTab == "guild" then
        items = self:GetGuildBankItems() or {}
    elseif currentItemsSubTab == "inventory" then
        items = self:GetInventoryItems() or {}
    elseif currentItemsSubTab == "personal" then
        items = self:GetBankItems() or {}
    end

    if itemsSearchActive then
        local filtered = {}
        for i = 1, #items do
            local item = items[i]
            if self:_StorageLeafItemMatchesSearch(item, itemsSearchText) then
                table.insert(filtered, item)
            end
        end
        items = filtered
    end

    if #items == 0 then
        local mfClear = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if mfClear then mfClear._itemsFlatListPaintCache = nil end
        return nil, startYOffset, 0, itemsSearchActive
    end

    -- Cache key includes the item contents, not just their count: a swap / stack change / name load
    -- with the same count served the previous flat list (old item tables, stale rows). Checked before
    -- the sort so a hit skips it too (2026-10-22).
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local expandSig = ItemsExpandGroupsSig(currentItemsSubTab, expandedGroups, self.itemsExpandAllActive == true)
    local contentParts = {}
    for i = 1, #items do
        local it = items[i]
        local base = (i - 1) * 6
        contentParts[base + 1] = it.itemID or 0
        contentParts[base + 2] = it.stackCount or 1
        contentParts[base + 3] = it.actualBagID or it.bagID or it.tabIndex or ""
        contentParts[base + 4] = it.slotIndex or it.slot or it.slotID or ""
        contentParts[base + 5] = it.pending and 1 or 0
        contentParts[base + 6] = it.name and 1 or 0
    end
    local sig = (currentItemsSubTab or "") .. "\0" .. (itemsSearchText or "") .. "\0"
        .. #items .. "\0" .. expandSig .. "\0" .. table.concat(contentParts, ",")
    if mf and mf._itemsFlatListPaintCache and mf._itemsFlatListPaintCache.sig == sig then
        local cached = mf._itemsFlatListPaintCache
        SearchStateManager:UpdateResults("items", cached.itemCount or #items)
        return cached.flatList, cached.endYOffset, cached.itemCount, cached.searchActive
    end

    do
        local n = #items
        if n > 1 then
            local order = {}
            local keys = {}
            for i = 1, n do
                order[i] = i
                local it = items[i]
                local nm = it.name
                if not nm and it.link and type(it.link) == "string" and not (issecretvalue and issecretvalue(it.link)) then
                    nm = it.link:match("%[(.-)%]")
                end
                keys[i] = SafeLower(nm)
                if keys[i] == "" and it.itemID then
                    keys[i] = "id:" .. tostring(it.itemID)
                end
            end
            table.sort(order, function(ia, ib)
                local ka, kb = keys[ia], keys[ib]
                if ka ~= kb then return ka < kb end
                return ia < ib
            end)
            local sorted = {}
            for i = 1, n do
                sorted[i] = items[order[i]]
            end
            items = sorted
        end
    end


    SearchStateManager:UpdateResults("items", #items)

    local groups = {}
    local groupOrder = {}
    local hasSearchFilter = itemsSearchActive
    -- Keep first group visually separated from stats bar (parity with Warband storage tree top gap).
    local yOffset = ItemsResultsTopGap(startYOffset)

    for i = 1, #items do
        local item = items[i]
        local typeName = (ResolveItemCategoryName and ResolveItemCategoryName(item))
            or ((ns.L and ns.L["GROUP_MISC"]) or "Miscellaneous")
        if not groups[typeName] then
            local groupKey = currentItemsSubTab .. "_" .. typeName
            if hasSearchFilter then
                expandedGroups[groupKey] = true
            end
            groups[typeName] = { name = typeName, items = {}, groupKey = groupKey }
            table.insert(groupOrder, typeName)
        end
        table.insert(groups[typeName].items, item)
    end

    table.sort(groupOrder)

    local HEADER_HEIGHT = GetLayout().SECTION_COLLAPSE_HEADER_HEIGHT or 36
    local flatList = {}
    local rowIdx = 0

    for typeIndex = 1, #groupOrder do
        local typeName = groupOrder[typeIndex]
        local group = groups[typeName]
        local isExpanded = (self.itemsExpandAllActive == true) or (expandedGroups[group.groupKey] == true)

        local typeIcon = nil
        if group.items[1] then
            if ResolveItemCategoryIcon then
                typeIcon = ResolveItemCategoryIcon(group.items[1], group.items[1].classID)
            elseif group.items[1].classID then
                typeIcon = GetTypeIcon(group.items[1].classID)
            end
        end

        flatList[#flatList + 1] = {
            type = "header",
            yOffset = yOffset,
            height = HEADER_HEIGHT,
            data = {
                typeName = typeName,
                group = group,
                isExpanded = isExpanded,
                typeIcon = typeIcon,
            },
        }
        yOffset = yOffset + HEADER_HEIGHT

        if isExpanded then
            local localY = 0
            for itemIndex = 1, #group.items do
                local item = group.items[itemIndex]
                rowIdx = rowIdx + 1
                -- Stable identity for virtual row reuse (collapsible sections / Refresh without repopulating textures & text).
                local rowReuseSig = (group.groupKey or "")
                    .. "\001"
                    .. tostring(item.itemID or 0)
                    .. "\001"
                    .. tostring(item.tabIndex or "")
                    .. "\001"
                    .. tostring(item.actualBagID or item.bagID or "")
                    .. "\001"
                    .. tostring(item.slotIndex or item.slot or item.slotID or "")
                    .. "\001"
                    .. tostring(item.stackCount or 1)
                    .. "\001"
                    .. (item.pending and "p" or "r")
                flatList[#flatList + 1] = {
                    type = "row",
                    yOffset = yOffset,
                    height = ITEMS_ROW_STRIDE,
                    rowPaintHeight = ITEMS_VIRTUAL_ROW_HEIGHT,
                    data = item,
                    rowIdx = rowIdx,
                    groupKey = group.groupKey,
                    localY = localY,
                    rowReuseSig = rowReuseSig,
                }
                localY = localY + ITEMS_ROW_STRIDE
                yOffset = yOffset + ITEMS_ROW_STRIDE
            end
        end

        yOffset = yOffset + SECTION_SPACING
    end

    if mf then
        mf._itemsFlatListPaintCache = {
            sig = sig,
            flatList = flatList,
            endYOffset = yOffset,
            itemCount = #items,
            searchActive = itemsSearchActive,
        }
    end

    return flatList, yOffset, #items, itemsSearchActive
end

--- Group header toggle: swap flat list only (same header keys) â€” avoids full DrawItemsResults / ClearVirtualScroll.
function WarbandNexus:ApplyItemsVirtualFlatListOnly()
    local mf = self.UI and self.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return end
    local scrollChild = mf.scrollChild
    if not scrollChild then return end
    local rc = scrollChild.resultsContainer
    if not rc or rc:GetParent() ~= scrollChild then return end
    local width = ResolveItemsTabScrollContentWidth(scrollChild)
    local q = ""
    if SearchStateManager and SearchStateManager.GetQuery then
        q = SearchStateManager:GetQuery("items") or ""
    end
    local subTab = (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()) or "personal"

    if ItemsUsesStorageTreeEmbed() then
        self:RedrawItemsResultsOnly()
        return
    end

    local flatList = self:BuildItemsVirtualFlatList(width, subTab, q, 0)
    if not flatList then
        self:RedrawItemsResultsOnly()
        return
    end

    local VLM = ns.VirtualListModule
    if not VLM or not VLM.RefreshVirtualListFlatList then
        self:RedrawItemsResultsOnly()
        return
    end

    local contentHeight, forceFull = VLM.RefreshVirtualListFlatList(mf, rc, flatList)
    if forceFull then
        self:RedrawItemsResultsOnly()
        return
    end

    rc:SetHeight(math.max(contentHeight or 1, 1))

    -- Canonical path, same call the partial-redraw sibling above makes: the viewport floor, the
    -- bar columns and both visibility passes live in UI_SyncMainTabScrollChrome, not here.
    local CONTENT_BOTTOM_PADDING = 8
    local tabBodyHeight = 8 + (contentHeight or 0)
    if ns.UI_SyncMainTabScrollChrome then
        ns.UI_SyncMainTabScrollChrome(mf, scrollChild, tabBodyHeight)
    else
        scrollChild:SetHeight(math.max(tabBodyHeight + CONTENT_BOTTOM_PADDING, mf.scroll:GetHeight()))
        if ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
            ns.UI.Factory:UpdateScrollBarVisibility(mf.scroll)
        end
        if ns.UI.Factory and ns.UI.Factory.UpdateHorizontalScrollBarVisibility then
            ns.UI.Factory:UpdateHorizontalScrollBarVisibility(mf.scroll)
        end
    end

    local sc = mf.scroll
    if sc and sc.GetVerticalScrollRange and sc.GetVerticalScroll and sc.SetVerticalScroll then
        local maxV = sc:GetVerticalScrollRange() or 0
        local cur = sc:GetVerticalScroll() or 0
        if cur > maxV then
            sc:SetVerticalScroll(maxV)
        end
    end
end

-- ITEMS RESULTS RENDERING (Separated for search refresh)

local ApplyItemRowInteriorLayout  -- defined below; declared here so layoutRowFn captures the upvalue

function WarbandNexus:DrawItemsResults(parent, yOffset, width, currentItemsSubTab, itemsSearchText)
    if currentItemsSubTab == "mail" then
        if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
            SearchResultsRenderer:PrepareContainer(parent)
        end
        HideAllItemsEmptyStateCards(parent)
        return self:DrawMailResults(parent, yOffset, width, itemsSearchText)
    end
    if currentItemsSubTab == "bagsizes" then
        SearchResultsRenderer:PrepareContainer(parent)
        HideAllItemsEmptyStateCards(parent)
        return self:DrawBagSizesResults(parent, yOffset, width, itemsSearchText)
    end
    if (currentItemsSubTab == "warband" and ItemsWarbandUsesStorageTree())
        or (currentItemsSubTab == "guild" and ItemsGuildUsesStorageTree()) then
        if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
            SearchResultsRenderer:PrepareContainer(parent)
        end
        HideAllItemsEmptyStateCards(parent)
        return self:DrawStorageResults(parent, yOffset, width, itemsSearchText)
    end

    if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
        SearchResultsRenderer:PrepareContainer(parent)
    end
    HideAllItemsEmptyStateCards(parent)
    if currentItemsSubTab == "personal" and self.RequestPersonalBankScanIfNeeded then
        self:RequestPersonalBankScanIfNeeded(true)
    elseif currentItemsSubTab == "personal" and self.EnsurePersonalBankScannedForDisplay then
        self:EnsurePersonalBankScannedForDisplay()
    end
    local flatList, contentEndY, _itemCount, itemsSearchActive = self:BuildItemsVirtualFlatList(width, currentItemsSubTab, itemsSearchText, yOffset)

    if not flatList then
        local height
        if itemsSearchActive then
            height = ShowItemsSearchEmptyState(parent, itemsSearchText, yOffset)
        else
            height = ShowItemsResultsEmptyState(parent, "items_" .. currentItemsSubTab, yOffset)
        end
        SearchStateManager:UpdateResults("items", 0)
        return height
    end

    yOffset = contentEndY

    local mainFrame = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local VLM = ns.VirtualListModule
    local scrollChild = parent.GetParent and parent:GetParent()
    local skipVlmClear = scrollChild and scrollChild._preparedByPopulate
    if mainFrame and VLM and VLM.ClearVirtualScroll and not skipVlmClear then
        VLM.ClearVirtualScroll(mainFrame)
    end

    if mainFrame and VLM and #flatList > 0 then

        local expandedGroups = ns.UI_GetExpandedGroups()
        -- Per-draw cache: virtual PopulateRow revisits shared itemIDs on scroll repaint (mirrors DrawStorageResults).
        local itemsDrawItemInfoNameByItemID = {}

        local function PopulateRow(row, item, idx, rowNum)
            row:SetAlpha(1)
            if row.anim then row.anim:Stop() end
            row.idx = rowNum
            ns.UI.Factory:ApplyRowBackground(row, rowNum)

            row.qtyText:SetText(ns.UI_FormatStackCountMarkup and ns.UI_FormatStackCountMarkup(item.stackCount or 1)
            or format(HEX.gold .. "%s|r", FormatNumber(item.stackCount or 1)))
            row.icon:SetTexture(ns.Utilities and ns.Utilities.ResolveItemRowIcon and ns.Utilities:ResolveItemRowIcon(item) or (item.iconFileID or 134400))

            local baseName = item.name
            if not baseName and not (issecretvalue and issecretvalue(item.link)) and item.link then
                baseName = item.link:match("%[(.-)%]")
            end
            if not baseName and item.pending then
                baseName = (ns.L and ns.L["ITEM_LOADING_NAME"]) or "Loading..."
            end
            if not baseName and item.itemID then
                local iid = item.itemID
                local cachedName = itemsDrawItemInfoNameByItemID[iid]
                if cachedName == nil then
                    cachedName = C_Item.GetItemInfo(iid) or false
                    itemsDrawItemInfoNameByItemID[iid] = cachedName
                end
                if cachedName and cachedName ~= false then
                    baseName = cachedName
                end
            end
            baseName = baseName or format((ns.L and ns.L["ITEM_FALLBACK_FORMAT"]) or "Item %s", tostring(item.itemID or "?"))

            local displayName = WarbandNexus:GetItemDisplayName(item.itemID, baseName, item.classID)
            if item.pending then
                row.nameText:SetText(ItemsDimMarkup(displayName))
            else
                row.nameText:SetText(format("|cff%s%s|r", GetQualityHex(item.quality), displayName))
            end

            local locText = ""
            if currentItemsSubTab == "warband" then
                locText = item.tabIndex and format((ns.L and ns.L["TAB_FORMAT"]) or "Tab %d", item.tabIndex) or ""
            elseif currentItemsSubTab == "guild" then
                locText = item.tabName or (item.tabIndex and format((ns.L and ns.L["TAB_FORMAT"]) or "Tab %d", item.tabIndex)) or ""
            elseif currentItemsSubTab == "inventory" or currentItemsSubTab == "personal" then
                if item.actualBagID then
                    if item.actualBagID == -1 then
                        locText = (ns.L and ns.L["CHARACTER_BANK"]) or "Bank"
                    else
                        locText = format((ns.L and ns.L["BAG_FORMAT"]) or "Bag %d", item.actualBagID)
                    end
                end
            end
            row.locationText:SetText(locText)
            ns.UI_SetTextColorRole(row.locationText, "Bright")
            row.locationText:SetWordWrap(false)
            row.locationText:SetNonSpaceWrap(false)

            -- Stable shared scripts read the painted item from the row (2026-10-22: were 3 closures per paint).
            row._wnItemsItem = item
            row:SetScript("OnEnter", ItemsRowCb.OnEnter)
            row:SetScript("OnLeave", ItemsRowCb.OnLeave)
            row:SetScript("OnMouseUp", ItemsRowCb.OnMouseUp)
        end

        local HEADER_STRIP_H = GetLayout().SECTION_COLLAPSE_HEADER_HEIGHT or 36
        local Factory = ns.UI.Factory
        -- Group wraps / headers / row shells are pooled per results container (SectionPool, "itm:"
        -- keys per sub-tab) and re-bound by group key: every bag update rebuilt them and parked the
        -- old ones in the recycle bin forever (2026-10-22).
        local SP = ns.UI_SectionPool
        SP.BeginPass(parent)
        local poolPrefix = "itm:" .. tostring(currentItemsSubTab) .. ":"

        local totalHeight = VLM.SetupVirtualList(mainFrame, parent, nil, flatList, {
            chainCollapsibleHeaders = true,
            chainAnimatedSections = true,
            incrementalRowReuse = true,
            rowSpanContainerWidth = true,
            rowPaintRightPad = 0,
            populateRowFn = function(frame, entry, _idx)
                PopulateRow(frame, entry.data, entry.rowIdx, entry.rowIdx)
            end,
            layoutRowFn = function(frame, entry, _idx)
                ApplyItemRowInteriorLayout(frame)
            end,
            createHeaderFn = function(container, entry)
                local d = entry.data
                local gKey = d.group.groupKey
                local nItems = #d.group.items
                local rowsBodyH = math.max(0.1, nItems * ITEMS_ROW_STRIDE)

                local listW = ns.UI_ResolveListContentWidth and ns.UI_ResolveListContentWidth(container, width, 0) or width
                local groupWrap = SP.Acquire(container, poolPrefix .. "wrap:" .. tostring(gKey), container, math.max(1, listW), HEADER_STRIP_H + 0.1)
                if groupWrap.SetClipsChildren then
                    groupWrap:SetClipsChildren(true)
                end

                local groupShell
                local headerStripH = HEADER_STRIP_H
                local headerVisualOpts = BuildCollapsibleSectionOpts({
                        wrapFrame = groupWrap,
                        bodyGetter = function() return groupShell end,
                        headerHeight = headerStripH,
                        hideOnCollapse = true,
                        showOnExpand = true,
                        -- Collapse: refresh flatList before height tween so VirtualListModule culling matches
                        -- layout while rows shift (expand already calls onToggle before tween).
                        applyToggleBeforeCollapseAnimate = true,
                        persistFn = function(exp)
                            if type(exp) == "boolean" then
                                expandedGroups[gKey] = exp
                            end
                        end,
                        onComplete = function(exp)
                            if groupShell and not exp then
                                groupWrap:SetHeight(headerStripH + 0.1)
                            end
                            local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
                            if mf and mf.scroll and Factory and Factory.UpdateScrollBarVisibility then
                                Factory:UpdateScrollBarVisibility(mf.scroll)
                            end
                            local sc = mf and mf.scroll
                            if sc and sc.GetVerticalScrollRange and sc.GetVerticalScroll and sc.SetVerticalScroll then
                                local maxV = sc:GetVerticalScrollRange() or 0
                                local cur = sc:GetVerticalScroll() or 0
                                if cur > maxV then
                                    sc:SetVerticalScroll(maxV)
                                end
                            end
                        end,
                    })
                headerVisualOpts.useFullParentWidth = true
                headerVisualOpts.sectionStackWidth = listW
                headerVisualOpts.sectionPreset = "accent"
                local headerBtn = CreateCollapsibleHeader(
                    groupWrap,
                    format("%s (%s)", d.typeName, FormatNumber(nItems)),
                    gKey,
                    d.isExpanded,
                    function(_isExpanded)
                        WarbandNexus:ApplyItemsVirtualFlatListOnly()
                    end,
                    d.typeIcon,
                    false,
                    nil,
                    nil,
                    SP.HeaderOpts(container, poolPrefix .. "hdr:" .. tostring(gKey), headerVisualOpts)
                )
                SP.Remember(container, poolPrefix .. "hdr:" .. tostring(gKey), headerBtn)
                if ns.UI_AnchorSectionHeaderInWrap then
                    ns.UI_AnchorSectionHeaderInWrap(headerBtn, groupWrap, listW)
                else
                    headerBtn:ClearAllPoints()
                    headerBtn:SetPoint("TOPLEFT", groupWrap, "TOPLEFT", 0, 0)
                    headerBtn:SetWidth(math.max(1, listW))
                end

                groupShell = SP.Acquire(container, poolPrefix .. "shell:" .. tostring(gKey), groupWrap, math.max(1, listW), 0.1)
                groupShell:ClearAllPoints()
                groupShell:SetPoint("TOPLEFT", headerBtn, "BOTTOMLEFT", 0, 0)
                groupShell:SetPoint("TOPRIGHT", headerBtn, "BOTTOMRIGHT", 0, 0)
                groupShell._wnSectionFullH = rowsBodyH
                if d.isExpanded then
                    groupShell:Show()
                    groupShell:SetHeight(rowsBodyH)
                else
                    groupShell:Hide()
                    groupShell:SetHeight(0.1)
                end
                groupWrap:SetHeight(headerStripH + math.max(0.1, groupShell:GetHeight() or 0.1))

                container._vlm_groupShellByKey[gKey] = groupShell

                return groupWrap
            end,
            createRowFn = function(container, entry)
                return AcquireItemRow(container, width, ITEMS_VIRTUAL_ROW_HEIGHT)
            end,
            releaseRowFn = function(frame)
                ReleaseItemRow(frame)
            end,
        })

        return math.max(totalHeight, yOffset) + GetLayout().minBottomSpacing
    end

    return yOffset + GetLayout().minBottomSpacing
end -- DrawItemsResults

function ApplyItemRowInteriorLayout(row)
    if not row then return end
    if row.SetHeight then
        row:SetHeight(ITEMS_VIRTUAL_ROW_HEIGHT)
    end
    if row.bg and row.bg.SetAllPoints then
        row.bg:SetAllPoints()
    end
    -- Column model lives with the pooled chassis (FramePoolFactory ITEM_ROW_COLS).
    if ns.UI_LayoutItemListRow then
        ns.UI_LayoutItemListRow(row)
    end
end

local function RelayoutItemsGroupWrapWidths(resultsContainer, listW)
    if not resultsContainer or not listW or listW < 1 then return end
    listW = math.max(1, listW)
    local headers = resultsContainer._vlm_chainHeaders
    if headers then
        for i = 1, #headers do
            local wrap = headers[i]
            if wrap and wrap.SetWidth then
                wrap:SetWidth(listW)
            end
        end
    end
    local shells = resultsContainer._vlm_groupShellByKey
    if shells then
        for _, shell in pairs(shells) do
            if shell and shell.SetWidth then
                shell:SetWidth(listW)
            end
        end
    end
end

local function RelayoutItemsResultsViewport(scrollChild, contentWidth, mf)
    if not mf or mf.currentTab ~= "items" or not scrollChild then
        return false
    end
    local rc = scrollChild.resultsContainer
    if not rc then
        return false
    end
    local side = (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin()) or SIDE_MARGIN
    if ns.UI_GetMainTabLayoutMetrics then
        local m = ns.UI_GetMainTabLayoutMetrics(mf)
        if m and m.sideMargin then
            side = m.sideMargin
        end
    end
    if contentWidth and contentWidth > 0 then
        rc:SetWidth(math.max(1, contentWidth - side * 2))
    end
    if ns.UI_RefreshFixedHeaderChrome then
        ns.UI_RefreshFixedHeaderChrome(mf)
    end
    if ItemsUsesStorageTreeEmbed() then
        if WarbandNexus.RedrawStorageResultsOnly then
            WarbandNexus:RedrawStorageResultsOnly()
        end
        return true
    end
    local VLM = ns.VirtualListModule
    local fl = rc._vlm_flatList
    if not fl or not VLM then
        return false
    end
    local listW = (ns.UI_ResolveListContentWidth and ns.UI_ResolveListContentWidth(rc, ResolveItemsTabScrollContentWidth(scrollChild), 0))
        or rc:GetWidth()
        or contentWidth
    RelayoutItemsGroupWrapWidths(rc, listW)
    local totalH, forceFull = VLM.RefreshVirtualListFlatList(mf, rc, fl)
    if forceFull then
        if WarbandNexus.RedrawItemsResultsOnly then
            WarbandNexus:RedrawItemsResultsOnly()
        end
        return true
    end
    if totalH and rc.SetHeight then
        rc:SetHeight(math.max(1, totalH))
    end
    if ns.UI_RelayoutResultsContainer then
        ns.UI_RelayoutResultsContainer(rc, scrollChild, side, 8)
    end
    rc._vlm_remeasureTopOffset = true
    if rc._virtualUpdater then
        rc._virtualUpdater()
    end
    if mf.scroll and ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
        ns.UI.Factory:UpdateScrollBarVisibility(mf.scroll)
    end
    return true
end

local function ItemsTabViewportRelayout(scrollChild, contentWidth, mf)
    if not mf or mf.currentTab ~= "items" or not scrollChild then
        return false
    end
    -- Corner-drag + commit debounce: freeze virtual list until resize_commit (Characters tab parity).
    if ns.UI_IsMainFrameResizeSession and ns.UI_IsMainFrameResizeSession(mf) then
        return true
    end
    return RelayoutItemsResultsViewport(scrollChild, contentWidth, mf)
end

local function ItemsTabResizeCommitRedraw(scrollChild, contentWidth, mf)
    if not mf or mf.currentTab ~= "items" then
        return false
    end
    if ns.UI_RefreshFixedHeaderChrome then
        ns.UI_RefreshFixedHeaderChrome(mf)
    end
    if ns.UI_EnsureMainScrollLayout then
        ns.UI_EnsureMainScrollLayout()
    end
    -- Single full results redraw after corner-drag (virtual list + section headers).
    if WarbandNexus.RedrawItemsResultsOnly then
        WarbandNexus:RedrawItemsResultsOnly()
    end
    return true
end

-- ItemsUI_StorageDraw.lua reads this table (TOC: ItemsUI.lua before ItemsUI_StorageDraw.lua).
ns.ItemsUI._bind = {
    GetLayout = GetLayout,
    SIDE_MARGIN = SIDE_MARGIN,
    BASE_INDENT = BASE_INDENT,
    SECTION_SPACING = SECTION_SPACING,
    ITEMS_BANK_SUBTAB_BTN_HEIGHT = ITEMS_BANK_SUBTAB_BTN_HEIGHT,
    ITEMS_STATS_BAR_HEIGHT = ITEMS_STATS_BAR_HEIGHT,
    STORAGE_ROW_HEIGHT = STORAGE_ROW_HEIGHT,
    STORAGE_ROW_STRIDE = STORAGE_ROW_STRIDE,
    STORAGE_LEAF_ROW_CHUNK = STORAGE_LEAF_ROW_CHUNK,
    STORAGE_LEAF_ROW_SYNC_MAX = STORAGE_LEAF_ROW_SYNC_MAX,
    STORAGE_LEAF_ROW_SYNC_MAX_EMBED = STORAGE_LEAF_ROW_SYNC_MAX_EMBED,
    STORAGE_WARBAND_TYPE_CHUNK_EMBED = STORAGE_WARBAND_TYPE_CHUNK_EMBED,
    STORAGE_WARBAND_TYPE_SYNC_MAX_EMBED = STORAGE_WARBAND_TYPE_SYNC_MAX_EMBED,
    STORAGE_WARBAND_TYPE_CHUNK = STORAGE_WARBAND_TYPE_CHUNK,
    STORAGE_WARBAND_TYPE_SYNC_MAX = STORAGE_WARBAND_TYPE_SYNC_MAX,
    STORAGE_CHAR_CHUNK_EMBED = STORAGE_CHAR_CHUNK_EMBED,
    STORAGE_CHAR_SYNC_MAX_EMBED = STORAGE_CHAR_SYNC_MAX_EMBED,
    STORAGE_CHAR_CHUNK = STORAGE_CHAR_CHUNK,
    STORAGE_CHAR_SYNC_MAX = STORAGE_CHAR_SYNC_MAX,
    ItemsDimMarkup = ItemsDimMarkup,
    FormatItemsBankStatsLine = FormatItemsBankStatsLine,
    ResolveItemsSubTabStatsMetrics = ResolveItemsSubTabStatsMetrics,
    CanViewGuildBankSubTab = CanViewGuildBankSubTab,
    ItemsUsesStorageTreeEmbed = ItemsUsesStorageTreeEmbed,
    ItemsWarbandUsesStorageTree = ItemsWarbandUsesStorageTree,
    ItemsGuildUsesStorageTree = ItemsGuildUsesStorageTree,
    ItemsResultsTopGap = ItemsResultsTopGap,
    PackChildrenInto = PackChildrenInto,
    _wnStorTopScratch = _wnStorTopScratch,
    EnsureWarbandDrawIndicator = EnsureWarbandDrawIndicator,
    ReflowStorageStackParentBody = ReflowStorageStackParentBody,
    MeasureStorageResultsContentExtent = MeasureStorageResultsContentExtent,
    SyncItemsTabScrollChrome = SyncItemsTabScrollChrome,
    StorageChunkedPaintStillValid = StorageChunkedPaintStillValid,
    CompareCharNameLower = CompareCharNameLower,
    ShowItemsSearchEmptyState = ShowItemsSearchEmptyState,
    ShowItemsResultsEmptyState = ShowItemsResultsEmptyState,
    SafeLower = SafeLower,
    SearchStateManager = SearchStateManager,
    StorageSectionLayout = StorageSectionLayout,
    BuildCollapsibleSectionOpts = BuildCollapsibleSectionOpts,
    CreateCollapsibleHeader = CreateCollapsibleHeader,
    ChainSectionFrameBelow = ChainSectionFrameBelow,
    GetTypeIcon = GetTypeIcon,
    AcquireStorageRow = AcquireStorageRow,
    ReleaseStorageRow = ReleaseStorageRow,
    ReleasePooledRowsInSubtree = ReleasePooledRowsInSubtree,
    CreateResultsContainer = CreateResultsContainer,
    ResolveItemCategoryName = ResolveItemCategoryName,
    GetItemClassID = GetItemClassID,
    GetItemTypeName = GetItemTypeName,
    FontManager = FontManager,
    StorageScanAllowLazyBackfill = StorageScanAllowLazyBackfill,
    StorageTreeHasExpandedPrefixCategory = StorageTreeHasExpandedPrefixCategory,
    StorageEmbedHasVisibleExpandedSections = StorageEmbedHasVisibleExpandedSections,
    StoragePersonalSectionVisible = StoragePersonalSectionVisible,
    StorageWarbandSectionVisible = StorageWarbandSectionVisible,
    StorageGuildSectionVisible = StorageGuildSectionVisible,
}

if ns.UI_LayoutCoordinator then
    local LC = ns.UI_LayoutCoordinator
    LC:RegisterTabAdapter("items", {
        OnViewportWidthChanged = ItemsTabViewportRelayout,
        OnViewportLayoutCommit = ItemsTabResizeCommitRedraw,
    })
end

