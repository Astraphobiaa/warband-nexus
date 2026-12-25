--[[ Warband Nexus - Easy Access - VaultButton_Table.lua ]]

local ADDON_NAME, ns = ...
local M = assert(ns.VaultButton)
local WarbandNexus = ns.WarbandNexus
local S = M.state

local function VB__setfenv()
    return setmetatable({ M = M, ns = ns, WarbandNexus = WarbandNexus, S = M.state }, {
        __index = function(_, k)
            local v = M[k]
            if v ~= nil then return v end
            return _G[k]
        end,
    })
end
setfenv(1, VB__setfenv())
--[[ Shared API: M.* / S.* only across VaultButton_* chunks (see VaultButton_Core.lua). ]]
function M.ReleaseSavedInstanceRows()
    if not S.savedRows then
        S.savedRows = {}
        return
    end

    local bin = ns.UI_RecycleBin
    for i = 1, #S.savedRows do
        local row = S.savedRows[i]
        if row then
            if row.SetScript then
                pcall(row.SetScript, row, "OnClick", nil)
                pcall(row.SetScript, row, "OnEnter", nil)
                pcall(row.SetScript, row, "OnLeave", nil)
                pcall(row.SetScript, row, "OnMouseWheel", nil)
            end
            if row.Hide then pcall(row.Hide, row) end
            if row.ClearAllPoints then pcall(row.ClearAllPoints, row) end
            if row.SetParent then
                pcall(row.SetParent, row, bin or nil)
            end
        end
    end
    S.savedRows = {}
end

--- ESC close through WindowManager; inserting into UISpecialFrames taints Blizzard's table.
function M.AddEscCloseFrame(frameName)
    local frame = frameName and _G[frameName]
    local WM = ns.WindowManager
    if not frame or not WM then return end
    WM:Register(frame, WM.PRIORITY.POPUP)
    WM:InstallESCHandler(frame)
end

local HideTable, RefreshTable

local RebuildTableFrame = function()
    local wasShown = S.tableFrame and S.tableFrame:IsShown()
    -- Were env fields: a rebuild while hidden re-saved the position captured by an earlier rebuild.
    local savedPoint, _, savedRelativePoint, savedX, savedY
    if wasShown and S.tableFrame then
        savedPoint, _, savedRelativePoint, savedX, savedY = S.tableFrame:GetPoint()
    end
    if S.tableFrame then
        S.tableFrame:Hide()
        if ns.UI_UnregisterScaledFrame then ns.UI_UnregisterScaledFrame(S.tableFrame) end
        S.tableFrame = nil
        S.tableScroll = nil
        S.tableScrollHost = nil
        S.tableContent = nil
        S.title = nil
        S.headerBg = nil
        S.separator = nil
        for i = 1, #S.rows do
            VBReleaseVaultTableRow(S.rows[i])
        end
        S.rows = {}
        S.tableEmptyText = nil
    end
    if wasShown then
        if savedX and savedY then
            SaveTablePos(savedPoint, savedRelativePoint, savedX, savedY)
        end
        C_Timer.After(0, function()
            RefreshTable()
            if S.tableFrame then
                S.tableFrame:ClearAllPoints()
                local saved = GetSavedTablePos()
                if saved and saved.x and saved.y then
                    S.tableFrame:SetPoint(saved.point or "CENTER", UIParent, saved.relativePoint or "CENTER", saved.x, saved.y)
                end
            end
        end)
    end
    return wasShown
end

function M.ApplyTheme()
    if M.SyncEasyAccessThemeInk then
        M.SyncEasyAccessThemeInk()
    end
    local colors = GetThemeColors()
    local accent = colors.accent or {0.40, 0.20, 0.58}
    local accentDark = colors.accentDark or {0.28, 0.14, 0.41}
    local border = colors.border or accent

    if S.button and S.button.BorderTop then
        local VF = ns.UI.Factory
        local readyCount = CountReady()
        local r, g, b, a
        if readyCount > 0 then
            r, g, b, a = accent[1], accent[2], accent[3], 1
        else
            r, g, b, a = border[1], border[2], border[3], 0.85
        end
        if VF and VF.UpdateBorderColor then
            VF:UpdateBorderColor(S.button, {r, g, b, a})
        end
    end
    if S.badgeBg then
        S.badgeBg:SetColorTexture(accent[1], accent[2], accent[3], 1)
    end
    -- tableFrame / chrome / optionsFrame border colors auto-update via ns.BORDER_REGISTRY
    if S.separator then
        if S.separator._wnClassicRailDivider and S.separator.Hide then
            if M.VBIsClassicChrome and M.VBIsClassicChrome() then
                S.separator:Show()
            else
                S.separator:Hide()
            end
        elseif S.separator.SetColorTexture then
            S.separator:SetColorTexture(accent[1], accent[2], accent[3], 0.55)
        end
    end
    if S.headerBg and M.VBApplyEasyAccessHeader then
        M.VBApplyEasyAccessHeader(S.headerBg)
    end
    if S.optionsFrame then
        if S.optionsFrame.columnLabel then
            if ns.UI_SetInkColor then
                ns.UI_SetInkColor(S.optionsFrame.columnLabel, accent[1], accent[2], accent[3], 1)
            else
                S.optionsFrame.columnLabel:SetTextColor(accent[1], accent[2], accent[3], 1)
            end
        end
        if S.optionsFrame.opacitySlider then
            local thumb = S.optionsFrame.opacitySlider:GetThumbTexture()
            if thumb then
                thumb:SetColorTexture(accent[1], accent[2], accent[3], 1)
            end
        end
    end
    -- Saved Instances rows/headers are rebuilt with current theme colors.
    if S.savedFrame and S.savedFrame:IsShown() and RefreshSavedInstances then
        RefreshSavedInstances()
    end
end

function M.GetButtonVisibleForReadyState()
    local settings = GetSettings()
    if not settings.enabled then return false end
    if settings.hideUntilReady and CountReady() == 0 then return false end
    return true
end

function M.ApplyButtonVisibility(isMouseOver)
    if not S.button then return end
    local settings = GetSettings()
    if GetButtonVisibleForReadyState() then
        S.button:Show()
        if isMouseOver then
            S.button:SetAlpha(1)
        elseif settings.hideUntilMouseover then
            S.button:SetAlpha(0)
        else
            S.button:SetAlpha(settings.opacity or 1.0)
        end
    else
        S.button:Hide()
        HideTable()
        if S.optionsFrame then S.optionsFrame:Hide() end
    end
end

-- Table frame
HideTable = function()
    if S.tableFrame then S.tableFrame:Hide() end
    if S.optionsFrame then S.optionsFrame:Hide() end
end

local HideMenu = function() 
    if S.menuFrame then S.menuFrame:Hide() end 
    if S.menuCatcher then S.menuCatcher:Hide() end
end
local HideSavedInstances = function()
    if S.savedFrame then S.savedFrame:Hide() end
    StopSavedInstancesLiveRefresh()
end

function M.HideAllPanels()
    HideTable()
    HideMenu()
    HideSavedInstances()
end

function M.BuildTableFrame()
    if S.tableFrame then return end
    local tableW = GetTableWidth()
    local ApplyVisuals = ns.UI_ApplyVisuals
    local COLORS = ns.UI_COLORS or {}
    local accent = COLORS.accent or {0.40, 0.20, 0.58}
    local accentDark = COLORS.accentDark or {0.28, 0.14, 0.41}
    local VF = ns.UI.Factory

    local f = M.VBContainer(UIParent, 1, 1, false, "WarbandNexusVaultTable")
    AddEscCloseFrame("WarbandNexusVaultTable")
    -- Follow profile.uiScale like the Easy Access menu (VaultButton.lua) and WindowFactory shells.
    if ns.UI_RegisterScaledFrame then ns.UI_RegisterScaledFrame(f) end
    f:SetClampedToScreen(true)
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel(200)
    f:SetMovable(true)
    f:EnableMouse(true)
    M.VBApplyEasyAccessShell(f)
    f:Hide()

    local lay = M.VBGetEasyAccessBodyLayout()
    local inset = lay.inset

    -- ===== CHROME HEADER (matches main window) =====
    local chrome = VF:CreateContainer(f, 32, 32, false)
    local chromeBandH = VBAnchorChromeBandTop(chrome, f)
    chrome:EnableMouse(true)
    chrome:RegisterForDrag("LeftButton")
    chrome:SetScript("OnDragStart", function() f:StartMoving() end)
    chrome:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        local point, _, relativePoint, x, y = f:GetPoint()
        SaveTablePos(point, relativePoint, x, y)
    end)
    M.VBApplyEasyAccessHeader(chrome)
    S.headerBg = chrome  -- repurposed for theme refresh

    local titleIcon = chrome:CreateTexture(nil, "ARTWORK")
    titleIcon:SetSize(24, 24)
    titleIcon:SetPoint("LEFT", 15, 0)
    titleIcon:SetTexture((ns.UI_AddonLogoFile and ns.UI_AddonLogoFile(24, titleIcon)) or ICON_TEXTURE)
    if not titleIcon:GetTexture() then titleIcon:SetTexture(ICON_FALLBACK) end

    local FontManager = ns.FontManager
    local title  -- was missing: wrote a shared env field (2026-10-22)
    if FontManager and FontManager.CreateFontString and FontManager.GetFontRole then
        title = FontManager:CreateFontString(chrome, FontManager:GetFontRole("windowChromeTitle"), "OVERLAY")
    else
        title = VBFontString(chrome, "body")
    end
    title:SetPoint("LEFT", titleIcon, "RIGHT", 8, 0)
    title:SetText(EAL("VAULT_BUTTON_MENU_TRACKER", "Vault Tracker"))
    ns.UI_SetTextColorRole(title, "Bright")
    S.title = title

    -- Close button (atlas style, matches main window)
    local closeBtnBg = (ns.UI_GetCloseButtonBackdrop and ns.UI_GetCloseButtonBackdrop()) or { 0.15, 0.15, 0.15, 0.9 }
    local closeBtn = M.VBCreateEasyAccessCloseButton(chrome, HideTable)
    if not closeBtn then
        closeBtn = VF:CreateButton(chrome, 28, 28, true)
        closeBtn:SetPoint("RIGHT", -8, 0)
        if ApplyVisuals then
            ApplyVisuals(closeBtn, closeBtnBg, {accent[1], accent[2], accent[3], 0.8})
        end
        local closeIcon = closeBtn:CreateTexture(nil, "ARTWORK")
        closeIcon:SetSize(16, 16)
        closeIcon:SetPoint("CENTER")
        ns.UI_SetIcon(closeIcon, "close", { alpha = 0.75 })
        closeBtn:SetScript("OnClick", HideTable)
        closeBtn:SetScript("OnEnter", function()
            closeIcon:SetVertexColor(1, 1, 1, 1)
            if ApplyVisuals then ApplyVisuals(closeBtn, {0.3, 0.1, 0.1, 0.9}, {1, 0.1, 0.1, 1}) end
        end)
        closeBtn:SetScript("OnLeave", function()
            closeIcon:SetVertexColor(1, 1, 1, 0.75)
            if ApplyVisuals then ApplyVisuals(closeBtn, closeBtnBg, {accent[1], accent[2], accent[3], 0.8}) end
        end)
    end

    -- Settings (gear) button — opens options frame
    local settingsBtn = VF:CreateButton(chrome, 28, 28, true)
    settingsBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    settingsBtn:SetNormalTexture(ns.UI_GetIconFile("settings"))
    ns.UI_SetIcon(settingsBtn:GetNormalTexture(), "settings")
    settingsBtn:SetHighlightTexture("Interface\\BUTTONS\\UI-Common-MouseHilight")
    -- VaultButton_TrackerUI (ToggleOptionsFrame) is retail-only (not in WarbandNexus_Forever.toc).
    settingsBtn:SetScript("OnClick", function() if ToggleOptionsFrame then ToggleOptionsFrame(f, "RIGHT") end end)

    -- Column header row (full width between shell insets)
    local headerY = -(chromeBandH + lay.rowBelowChrome)
    local hRow = VF:CreateContainer(f, 1, HEADER_H, false)
    M.VBAnchorFullWidthRowBelowChrome(hRow, f, chromeBandH, lay.rowBelowChrome)
    local hdr = ns.UI_GetControlChromeBackdrop and ns.UI_GetControlChromeBackdrop()
        or COLORS.surfaceHeaderChrome or COLORS.bgLight or COLORS.bg
    local br = COLORS.border or accent
    M.VBApplyEasyAccessListHeader(hRow, hdr, { br[1], br[2], br[3], 0.6 })

    -- Header cells
    function M.HCell(text, x, w, isIcon, iconTex, tooltipTitle, tooltipText, tooltipKind, tooltipID)
        if isIcon and iconTex then
            local icon = hRow:CreateTexture(nil, "ARTWORK")
            icon:SetSize(16, 16)
            icon:SetPoint("CENTER", hRow, "LEFT", x + w/2, 0)
            icon:SetTexture(iconTex)
            icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            if tooltipTitle then
                local hover = VF:CreateContainer(hRow, w, HEADER_H, false)
                hover:SetPoint("TOPLEFT", hRow, "TOPLEFT", x, 0)
                hover:EnableMouse(true)
                hover:SetScript("OnEnter", function(self)
                    if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_RIGHT") then
                        GameTooltip:ClearLines()
                        if tooltipKind == "item" and tooltipID then
                            if GameTooltip.SetItemByID then
                                GameTooltip:SetItemByID(tooltipID)
                            else
                                GameTooltip:SetHyperlink("item:" .. tooltipID)
                            end
                        elseif tooltipKind == "currency" and tooltipID and GameTooltip.SetCurrencyByID then
                            GameTooltip:SetCurrencyByID(tooltipID)
                        else
                            if ns.UI_GameTooltipAddRoleLine then
                                ns.UI_GameTooltipAddRoleLine(GameTooltip, tooltipTitle, "Bright")
                            else
                                GameTooltip:AddLine(tooltipTitle, 1, 1, 1)
                            end
                            if tooltipText then
                                GameTooltip:AddLine(tooltipText, 0.75, 0.75, 0.75, true)
                            end
                        end
                        GameTooltip:Show()
                    end
                end)
                hover:SetScript("OnLeave", function() ns.UI_SafeHideGameTooltip() end)
            end
        else
            local fs = VBFontString(hRow, "small")
            fs:SetPoint("TOPLEFT", hRow, "TOPLEFT", x, 0)
            fs:SetSize(w, HEADER_H)
            fs:SetJustifyH("CENTER")
            fs:SetJustifyV("MIDDLE")
            ns.UI_SetTextColorRole(fs, "Bright")
            fs:SetText(text)
        end
    end

    local hx = 0
    HCell(EAL("VAULT_SUMMARY_COL_NAME", "Character"), hx, COL_NAME, false)              ; hx = hx + COL_NAME
    HCell(EAL("ILVL_SHORT", "iLvl"), hx, COL_ILVL, false)              ; hx = hx + COL_ILVL
    for _, cat in ipairs(GetEnabledCategoryDefs()) do
        HCell(nil,      hx, cat.width,    true,  cat.icon, cat.label) ; hx = hx + cat.width
    end
    local columns = GetSettings().columns or {}
    if columns.bounty ~= false then
        HCell(nil,      hx, COL_BOUNTY,  true,  TRACK_ICONS.bounty, "Trovehunter's Bounty", nil, "item", BOUNTY_ITEM_ID) ; hx = hx + COL_BOUNTY
    end
    if columns.gildedStash == true then
        HCell(nil,      hx, COL_STASH,   true,  TRACK_ICONS.gildedStash, EAL("EA_TOOLTIP_STASH_LABEL", "Gilded Stashes"),
            EAL("EA_TOOLTIP_STASH_HEADER_DESC", "T11 Bountiful Delve Gilded Stash claims this week.")) ; hx = hx + COL_STASH
    end
    if columns.voidcore ~= false then
        HCell(nil,      hx, COL_VOIDCORE,true,  TRACK_ICONS.voidcore, "Nebulous Voidcore", nil, "currency", VOIDCORE_ID) ; hx = hx + COL_VOIDCORE
    end
    if columns.manaflux == true then
        local mfId = (M.GetManafluxID and M.GetManafluxID()) or MANAFLUX_ID or 3465
        local mfName = (M.GetManafluxName and M.GetManafluxName()) or "Venomblight Manaflux"
        HCell(nil,      hx, COL_MANAFLUX,true,  GetCurrencyIcon(mfId, TRACK_ICONS.manaflux), mfName, nil, "currency", mfId) ; hx = hx + COL_MANAFLUX
    end
    HCell(EAL("PVE_HEADER_STATUS_SHORT", "Status"), hx, COL_STATUS, false)

    local dividerXs = BuildVaultTableColumnDividerXs(GetEnabledCategoryDefs(), columns)
    if ns.UI_SyncGridColumnDividers and #dividerXs > 0 then
        ns.UI_SyncGridColumnDividers(hRow, dividerXs, HEADER_H)
    end

    -- Separator
    local sep = M.VBCreateEasyAccessSeparator(f, inset, inset, headerY - HEADER_H)
    S.separator = sep

    -- Scroll — bar column inside dialog chrome (matches Saved Instances / Plans Tracker).
    local scrollHost, scroll, content = M.VBCreateEasyAccessScrollBody(f, {
        topY = headerY - HEADER_H - lay.scrollTopGap,
        padLeft = inset,
        padRight = inset,
        bottom = lay.bottomPad,
        viewportW = tableW - inset * 2,
    })

    f:EnableMouseWheel(true)
    if scroll and content then
        f:SetScript("OnMouseWheel", function(self, delta)
            local cur = scroll:GetVerticalScroll() or 0
            local maxY = math.max(0, (content:GetHeight() or 0) - (scroll:GetHeight() or 0))
            scroll:SetVerticalScroll(math.min(maxY, math.max(0, cur - delta * ROW_H * 2)))
        end)
    end

    S.tableFrame       = f
    S.tableScrollHost  = scrollHost
    S.tableScroll      = scroll
    S.tableContent     = content
    ApplyTheme()
end

--- Clamp scroll child height and hide the bar when all rows fit (avoids 1–2px overflow on first open).
function M.VBSyncVaultTableScrollBar(list, content, contentH)
    if not S.tableScroll or not content then return end
    local vf = ns.UI.Factory
    if not vf or not vf.UpdateScrollBarVisibility then return end
    local scrollH = S.tableScroll:GetHeight() or 0
    if list and #list > 0 and #list <= MAX_ROWS and scrollH > 1 then
        content:SetHeight(math.min(contentH, scrollH))
    else
        content:SetHeight(contentH)
    end
    vf:UpdateScrollBarVisibility(S.tableScroll)
end

-- Sub-cells per raid/dungeon/world column; mirrors VAULT_TRACKER_SLOTS_PER_COL in VaultButton_Data.lua.
local VAULT_COL_SUBCELLS = 3

--- Pooled row cell: FontString created once per row/key, re-anchored on every refresh.
function M.VBEnsureVaultRowCell(row, key, justifyH)
    local fs = row[key]
    if not fs then
        fs = VBFontString(row, "body")
        fs:SetJustifyH(justifyH or "CENTER")
        fs:SetJustifyV("MIDDLE")
        row[key] = fs
    end
    return fs
end

function M.VBPlaceVaultRowCell(fs, row, x, w)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", row, "TOPLEFT", x, 0)
    fs:SetSize(w, ROW_H)
    fs:Show()
end

function M.VBHideVaultRowCell(row, key)
    if row[key] then row[key]:Hide() end
end

--- Pooled equivalent of ns.UI_BindVaultColumnCells: the three sub-cells of column `idx` are created
--- once per row and re-bound (geometry + data) on refresh, so shift repaint only walks live cells.
function M.VBBindPooledVaultColumnCells(row, idx, baseX, colWidth, bindData)
    EnsureVaultShiftWatcher()
    row._vbCatCells = row._vbCatCells or {}
    local group = row._vbCatCells[idx]
    if not group then
        local fses, geom = {}, {}
        for i = 1, VAULT_COL_SUBCELLS do
            local fs = VBFontString(row, "body")
            fs:SetJustifyH("CENTER")
            fs:SetJustifyV("MIDDLE")
            if fs.SetWordWrap then fs:SetWordWrap(false) end
            if fs.SetMaxLines then fs:SetMaxLines(1) end
            fses[i] = fs
            geom[i] = { x = 0, w = 0 }
        end
        group = { fses = fses, row = row, slotGeom = geom }
        row._vbCatCells[idx] = group
    end
    local slotW = math.floor(colWidth / VAULT_COL_SUBCELLS)
    local extra = colWidth - (slotW * VAULT_COL_SUBCELLS)
    local offset = baseX
    for i = 1, VAULT_COL_SUBCELLS do
        local w = slotW + ((i == VAULT_COL_SUBCELLS) and extra or 0)
        local g = group.slotGeom[i]
        g.x = offset
        g.w = w
        group.fses[i]:Show()
        offset = offset + w
    end
    group.data = bindData
    group.baseX = baseX
    group.colWidth = colWidth
    S.vaultColumnCellBindings[group.fses[1]] = group
    M.PaintVaultTrackerColumnCells(group, { shiftHeld = IsShiftKeyDown and IsShiftKeyDown() })
end

--- Hide + unbind vault column groups `firstIdx..n` of a pooled row (column count shrank / row unused).
function M.VBHideVaultColumnCellsFrom(row, firstIdx)
    local groups = row and row._vbCatCells
    if not groups then return end
    for idx = firstIdx, #groups do
        local fses = groups[idx].fses
        S.vaultColumnCellBindings[fses[1]] = nil
        for i = 1, #fses do fses[i]:Hide() end
    end
end

function M.VBReleaseVaultTableRow(row)
    if not row then return end
    VBHideVaultColumnCellsFrom(row, 1)
    row._vbEntry = nil
    row:Hide()
end

function M.VBVaultRowOnEnter(self)
    local e = self._vbEntry
    if not e then return end
    EnsureVaultShiftWatcher()
    S.eaTooltipHover.anchor = self
    S.eaTooltipHover.charKey = e.charKey
    S.eaTooltipHover.entry = e
    RefreshEasyAccessHoverTooltip()
end

function M.VBVaultRowOnLeave()
    S.eaTooltipHover.anchor = nil
    S.eaTooltipHover.charKey = nil
    S.eaTooltipHover.entry = nil
    WNTooltipHide()
end

-- Click row to open WN PvE tab
function M.VBVaultRowOnMouseDown(self, btn)
    if btn == "LeftButton" then
        HideTable()
        OpenWNPveTab()
    end
end

--- Pooled vault table row: container + static textures + scripts are created once per index.
function M.VBAcquireVaultTableRow(content, i, rowW)
    local row = S.rows[i]
    if not row then
        row = ns.UI.Factory:CreateContainer(content, rowW, ROW_H, false)
        row:EnableMouse(true)
        -- Hover highlight
        row._vbHl = row:CreateTexture(nil, "HIGHLIGHT")
        row._vbHl:SetAllPoints()
        -- Left stripe
        row._vbStripe = row:CreateTexture(nil, "BORDER")
        row._vbStripe:SetWidth(3)
        row._vbStripe:SetPoint("TOPLEFT",    row, "TOPLEFT",    0, 0)
        row._vbStripe:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        -- Row separator (shown for i > 1)
        row._vbSep = row:CreateTexture(nil, "BORDER")
        if ns.UI_SetRuleThickness then ns.UI_SetRuleThickness(row._vbSep, "horizontal", 1) else row._vbSep:SetHeight(1) end
        row._vbSep:SetPoint("TOPLEFT",  row, "TOPLEFT",  3, 0)
        row._vbSep:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
        row:SetScript("OnEnter", VBVaultRowOnEnter)
        row:SetScript("OnLeave", VBVaultRowOnLeave)
        row:SetScript("OnMouseDown", VBVaultRowOnMouseDown)
        S.rows[i] = row
    end
    row:SetWidth(rowW)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(i-1)*ROW_H)
    row:Show()
    return row
end

RefreshTable = function()
    BuildTableFrame()
    local VF = ns.UI.Factory
    local tableW = GetTableWidth()
    local content = S.tableContent
    local list    = GetVaultCharList()
    local rows    = S.rows

    for i = #list + 1, #rows do
        VBReleaseVaultTableRow(rows[i])
    end

    if #list == 0 then
        local emptyLay = M.VBGetEasyAccessBodyLayout()
        S.tableFrame:SetSize(tableW, VBGetChromeBandHeight() + emptyLay.rowBelowChrome + HEADER_H + emptyLay.scrollTopGap + 80 + emptyLay.bottomPad)
        local inset = emptyLay.inset
        local scrollInnerW = M.VBGetEasyAccessScrollChildWidth(tableW - inset * 2, true)
        content:SetSize(scrollInnerW, 40)
        local msg = S.tableEmptyText
        if not msg then
            msg = VBFontString(content, "body")
            msg:SetPoint("CENTER", content, "CENTER")
            S.tableEmptyText = msg
        end
        ns.UI_SetTextColorRole(msg, "Dim")
        msg:SetText(EAL("EA_TOOLTIP_NO_WARBAND_VAULT", "No tracked vault activity this week."))
        msg:Show()
        S.tableFrame:Show()
        VBSyncVaultTableScrollBar(list, content, 40)
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function()
                if S.tableFrame and S.tableFrame:IsShown() then
                    VBSyncVaultTableScrollBar(list, content, 40)
                end
            end)
        end
        return
    end
    if S.tableEmptyText then S.tableEmptyText:Hide() end

    local catDefs = GetEnabledCategoryDefs()
    local settings = GetSettings()
    local columns = settings.columns or {}
    local vaultColumnDividerXs = BuildVaultTableColumnDividerXs(catDefs, columns)
    local colors = GetThemeColors()
    local accent = colors.accent or {0.40, 0.20, 0.58}
    local borderC = colors.border or accent
    local goldHex = (ns.UI_GetSemanticGoldHex and ns.UI_GetSemanticGoldHex()) or "|cffd4af37"
    local mutedHex = (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Muted")) or "|cffaaaaaa"
    local readyLabel = (ns.L and ns.L["VAULT_TRACKER_STATUS_READY_CLAIM"]) or "Ready to Claim"
    local pendingLabel = (ns.L and ns.L["VAULT_TRACKER_STATUS_PENDING"]) or "Pending..."
    local slotsReadyLabel = (ns.L and ns.L["VAULT_TRACKER_STATUS_SLOTS_READY"]) or "Slots Ready"
    local rowW = M.VBGetEasyAccessScrollChildWidth(tableW - VBGetFrameContentInset() * 2, true)

    for i = 1, #list do
        local e = list[i]
        local row = VBAcquireVaultTableRow(content, i, rowW)
        row._vbEntry = e

        if VF and VF.ApplyRowBackground then
            VF:ApplyRowBackground(row, i)
        else
            if not row.bg then
                row.bg = row:CreateTexture(nil, "BACKGROUND")
                row.bg:SetAllPoints()
            end
            local stripe = (i % 2 == 0) and (COLORS.surfaceRowEven or { 0.08, 0.08, 0.11, 0.95 })
                or (COLORS.surfaceRowOdd or { 0.05, 0.05, 0.08, 0.95 })
            row.bg:SetColorTexture(stripe[1], stripe[2], stripe[3], stripe[4] or 0.95)
        end
        if VF and VF.ApplyOnlineCharacterHighlight then
            VF:ApplyOnlineCharacterHighlight(row, e.isCurrent)
        end

        row._vbHl:SetColorTexture(accent[1], accent[2], accent[3], 0.25)
        if e.isReady then
            row._vbStripe:SetColorTexture(0.2, 0.9, 0.3, 1)
        else
            row._vbStripe:SetColorTexture(accent[1], accent[2], accent[3], 1)
        end
        if i > 1 then
            row._vbSep:SetColorTexture(borderC[1], borderC[2], borderC[3], 0.5)
            row._vbSep:Show()
        else
            row._vbSep:Hide()
        end

        -- Name
        local x = 0
        local nameFS = VBEnsureVaultRowCell(row, "_vbName", "LEFT")
        VBPlaceVaultRowCell(nameFS, row, x + 6, COL_NAME - 6)
        nameFS:SetText(FormatCharacterName(e))
        x = x + COL_NAME

        -- iLvl
        local ilvlFS = VBEnsureVaultRowCell(row, "_vbIlvl")
        VBPlaceVaultRowCell(ilvlFS, row, x, COL_ILVL)
        ilvlFS:SetText(e.itemLevel > 0
            and (goldHex .. string.format("%d", math.floor(e.itemLevel)) .. "|r")
            or  DASH)
        x = x + COL_ILVL

        -- Vault columns
        for c = 1, #catDefs do
            local cat = catDefs[c]
            local slots = GetSlotData(e.charKey, cat.key)
            VBBindPooledVaultColumnCells(row, c, x, cat.width, {
                slots = slots,
                category = cat.key,
                showRewardProgress = settings.showRewardProgress,
                showRewardItemLevel = settings.showRewardItemLevel,
                vaultLootClaimable = e.isReady == true,
            })
            x = x + cat.width
        end
        VBHideVaultColumnCellsFrom(row, #catDefs + 1)

        local b = e.bounty
        if columns.bounty ~= false then
            local bountyFS = VBEnsureVaultRowCell(row, "_vbBounty")
            VBPlaceVaultRowCell(bountyFS, row, x, COL_BOUNTY)
            bountyFS:SetText(b == nil and DASH or (b and CHECK or CROSS))
            x = x + COL_BOUNTY
        else
            VBHideVaultRowCell(row, "_vbBounty")
        end

        if columns.gildedStash == true then
            local stashFS = VBEnsureVaultRowCell(row, "_vbStash")
            VBPlaceVaultRowCell(stashFS, row, x, COL_STASH)
            if stashFS.SetWordWrap then stashFS:SetWordWrap(false) end
            local stash = e.gildedStash
            if not stash then
                stashFS:SetText(DASH)
            elseif stash.unknown then
                stashFS:SetText(mutedHex .. "?/|r" .. goldHex .. (stash.max or 4) .. "|r")
            else
                local color = (stash.current or 0) >= (stash.max or 4) and "|cff44ff44" or "|cffd4af37"
                stashFS:SetText(color .. (stash.current or 0) .. "|r" .. mutedHex .. "/|r" .. goldHex .. (stash.max or 4) .. "|r")
            end
            x = x + COL_STASH
        else
            VBHideVaultRowCell(row, "_vbStash")
        end

        -- Nebulous Voidcore (current / seasonMax)
        local vc = e.voidcore
        if columns.voidcore ~= false then
            local voidcoreFS = VBEnsureVaultRowCell(row, "_vbVoidcore")
            VBPlaceVaultRowCell(voidcoreFS, row, x, COL_VOIDCORE)
            if not vc then
                voidcoreFS:SetText(DASH)
            else
                local sm = vc.seasonMax or 0
                if sm > 0 then
                    local capColor = vc.isCapped and "|cffdd3333" or goldHex
                    voidcoreFS:SetText(capColor .. vc.progress .. "|r" .. mutedHex .. "/|r" .. goldHex .. sm .. "|r")
                else
                    voidcoreFS:SetText(goldHex .. vc.quantity .. "|r")
                end
            end
            x = x + COL_VOIDCORE
        else
            VBHideVaultRowCell(row, "_vbVoidcore")
        end

        -- Catalyst currency; "~6" is computed from an old reading
        if columns.manaflux == true then
            local manafluxFS = VBEnsureVaultRowCell(row, "_vbManaflux")
            VBPlaceVaultRowCell(manafluxFS, row, x, COL_MANAFLUX)
            local mf = e.manaflux
            manafluxFS:SetText(mf and (goldHex .. (mf.isApprox and ns.CurrencyRowState.ApproxText(mf) or mf.quantity) .. "|r") or DASH)
            x = x + COL_MANAFLUX
        else
            VBHideVaultRowCell(row, "_vbManaflux")
        end

        -- Status
        local statusFS = VBEnsureVaultRowCell(row, "_vbStatus")
        VBPlaceVaultRowCell(statusFS, row, x, COL_STATUS)
        if e.isReady then
            statusFS:SetText("|cff44ff44" .. readyLabel .. "|r")
        elseif (e.slots or 0) > 0 then
            statusFS:SetText("|cff66ddff" .. slotsReadyLabel .. "|r")
        else
            statusFS:SetText("|cffffd700" .. pendingLabel .. "|r")
        end

        if ns.UI_SyncGridColumnDividers then
            ns.UI_SyncGridColumnDividers(row, vaultColumnDividerXs, ROW_H)
        end
    end

    local visRows  = math.min(#list, MAX_ROWS)
    local contentH = #list * ROW_H
    local viewH    = visRows * ROW_H
    local bodyLay = M.VBGetEasyAccessBodyLayout()
    local totalH = VBGetChromeBandHeight() + bodyLay.rowBelowChrome + HEADER_H + bodyLay.scrollTopGap + viewH + bodyLay.bottomPad

    S.tableFrame:SetSize(tableW, totalH)
    S.tableScroll:SetVerticalScroll(0)
    -- `inset` was an undeclared global here (nil): the local lives only in the empty-list branch above.
    content:SetWidth(M.VBGetEasyAccessScrollChildWidth(tableW - bodyLay.inset * 2, true))
    VBSyncVaultTableScrollBar(list, content, contentH)
    if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            if S.tableFrame and S.tableFrame:IsShown() then
                VBSyncVaultTableScrollBar(list, content, contentH)
            end
        end)
    end
    S.tableFrame:Show()
end

function M.ToggleTable()
    if S.tableFrame and S.tableFrame:IsShown() then
        HideTable()
    else
        HideSavedInstances()
        -- Re-render the badge from the current snapshot BEFORE the table draws. Opening the
        -- tracker used to refresh only the table, so a badge rendered before the last data
        -- change kept showing the old number next to a freshly-correct table. The table is not
        -- shown yet at this point, so UpdateBadge does not redraw it a second time.
        UpdateBadge()
        RefreshTable()
        if S.tableFrame and S.button then
            S.tableFrame:ClearAllPoints()
            local saved = GetSavedTablePos()
            if saved and saved.x and saved.y then
                S.tableFrame:SetPoint(saved.point or "CENTER", UIParent, saved.relativePoint or "CENTER", saved.x, saved.y)
            else
                local bY = S.button:GetTop() or 0
                if bY > GetScreenHeight() / 2 then
                    S.tableFrame:SetPoint("BOTTOMLEFT", S.button, "TOPLEFT", 0, 4)
                else
                    S.tableFrame:SetPoint("TOPLEFT", S.button, "BOTTOMLEFT", 0, -4)
                end
            end
        end
    end
end

function M.ShowQuickView(anchor)
    HideAllPanels()
    -- Same reason as ToggleTable: keep the badge and the list on one snapshot.
    UpdateBadge()
    RefreshTable()
    if S.tableFrame and (anchor or S.button) then
        anchor = anchor or S.button
        S.tableFrame:ClearAllPoints()
        local saved = GetSavedTablePos()
        if saved and saved.x and saved.y then
            S.tableFrame:SetPoint(saved.point or "CENTER", UIParent, saved.relativePoint or "CENTER", saved.x, saved.y)
        else
            S.tableFrame:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
        end
    end
end

M.HideTable = HideTable
M.HideMenu = HideMenu
M.HideSavedInstances = HideSavedInstances
M.RefreshTable = RefreshTable
M.RebuildTableFrame = RebuildTableFrame

