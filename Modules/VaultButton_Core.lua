--[[ Warband Nexus - Easy Access - VaultButton_Core.lua ]]

local ADDON_NAME, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
ns.VaultButton = ns.VaultButton or {}
local M = ns.VaultButton
local WarbandNexus = ns.WarbandNexus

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
--[[ VaultButton multi-file module: bare names resolve to ns.VaultButton (M) then _G.
     Anything used from another VaultButton_*.lua file MUST be M.* or S.* — never chunk-local.
     WN_FACTORY: Loads before `Modules/UI/SharedWidgets.lua` in `WarbandNexus.toc`.
     Never read `ns.UI.Factory` at chunk load — it appears after SharedWidgets runs.
     All `ns.UI.Factory` / `VF` usages are inside button/table/menu construction paths (runtime).

     WN_* listeners: `M.HookWNMessages` uses `M._msgListeners` as AceEvent self (see VaultButton.lua).
     Intentionally raw CreateFrame highlights: vault root dialogs (BackdropTemplate + global names),
     Blizzard `CheckButton` fallback when themed checkbox is absent, event coalescing frames,
     resize grip (Blizzard size grabber textures), Saved group header as full-surface `Button`,
     lockout row inner highlights,      main floating vault `WarbandNexusVaultButton` (global name; Factory CreateButton has no name param).]]

function M.VBFactory()
    local F = ns.UI and ns.UI.Factory
    assert(F and F.CreateContainer and F.CreateButton, "VaultButton requires UI.Factory")
    return F
end

function M.VBContainer(parent, width, height, withBorder, globalName)
    local c = M.VBFactory():CreateContainer(parent, width or 1, height or 1, withBorder == true, globalName)
    assert(c, "VaultButton VBContainer failed")
    return c
end

function M.VBButton(parent, width, height, noBorder)
    local b = M.VBFactory():CreateButton(parent, width or 1, height or 1, noBorder == true)
    assert(b, "VaultButton VBButton failed")
    return b
end

-- Constants
M.BUTTON_SIZE = 60  -- Easy Access floater at 100% size; was 48 (+25%)
-- Settings > Easy Access > Button Size multiplies BUTTON_SIZE (vaultButton.scale).
M.BUTTON_SCALE_MIN = 0.5
M.BUTTON_SCALE_MAX = 1.5
M.BADGE_SIZE = 18
M.ROW_H = 28
M.HEADER_H = 24
M.CHROME_H = 40
M.FRAME_PAD = 8
M.MAX_ROWS = 20
M.ICON_TEXTURE = ns.WARBAND_ADDON_MEDIA_ICON or "Interface\\AddOns\\WarbandNexus\\Media\\icon.tga"
M.ICON_FALLBACK = ns.UI_GetIconFile("chest")
M.VOIDCORE_ID = 3418
M.MANAFLUX_ID = 3465 -- S2 Venomblight Manaflux default; resolved dynamically via GetManafluxID()
M.BOUNTY_ITEM_ID = 252415

function M.GetManafluxID()
    local active = ns.SeasonData and ns.SeasonData.GetActive and ns.SeasonData:GetActive()
    if active and active.keyCurrencies then
        for cid, entry in pairs(active.keyCurrencies) do
            if entry.category == "catalyst" then
                return cid
            end
        end
    end
    return M.MANAFLUX_ID or 3465
end

function M.GetManafluxName()
    local active = ns.SeasonData and ns.SeasonData.GetActive and ns.SeasonData:GetActive()
    if active and active.keyCurrencies then
        for cid, entry in pairs(active.keyCurrencies) do
            if entry.category == "catalyst" then
                return entry.name or "Venomblight Manaflux"
            end
        end
    end
    return "Venomblight Manaflux"
end

M.COL_NAME = 140
M.COL_ILVL = 50
M.COL_RAID = 72
M.COL_DUNGEON = 72
M.COL_WORLD = 72
M.COL_REWARD_ILVL = 106
M.COL_PROGRESS = 108
M.COL_REWARD_PROGRESS = 144
M.COL_BOUNTY = 46   -- Trovehunter's Bounty (done/not)
M.COL_VOIDCORE = 58   -- Nebulous Voidcore (current/seasonMax)
M.COL_MANAFLUX = 58   -- Season catalyst currency (current held)
M.COL_STASH = 58   -- Gilded Stashes (current/max)
M.COL_STATUS = 136   -- fit the longest status label ("Ready to Claim") without truncation

M.TRACK_ICONS = {
    raids      = "Interface\\Icons\\INV_Misc_Head_Dragon_01",
    mythicPlus = "Interface\\Icons\\Achievement_ChallengeMode_Gold",
    keystone   = 525134,
    world      = "Interface\\Icons\\INV_Misc_Map_01",
    bounty     = 1064187,
    voidcore   = 7658129,  -- CurrencyTypes.InventoryIconFileID of 3418
    manaflux   = 4622293,  -- ... of 3465; used only while the live icon is unknown
    gildedStash = "Interface\\Icons\\Inv_cape_special_treasure_c_01",
}
-- Keystone icon: registry key "keystone" (fileID 525134, same as TRACK_ICONS.keystone); no verified atlas.

M.CHECK = ns.UI_GetIconMarkup("status_ok", 12, 12, 0, 0)
M.CROSS = ns.UI_GetIconMarkup("status_fail", 12, 12, 0, 0)
M.UPARROW = ns.UI_GetIconMarkup("upgrade", 12, 12)  -- upgradeable: green art, no tint

-- Easy Access tooltip / menu copy (shared across VaultButton_* chunks via M)
M.EA_MONEY_ICON = 14
M.EA_LABEL_COLOR = { 0.94, 0.94, 0.96 }
M.EA_VALUE_COLOR = { 0.94, 0.94, 0.96 }
M.EA_SECTION_COLOR = { 1, 1, 1 }
M.EA_FOOTER_COLOR = { 0.88, 0.88, 0.90 }

--- Refresh Easy Access tooltip/menu ink from live theme roles (light: charcoal, not white).
function M.SyncEasyAccessThemeInk()
    local function roleRGB(role, dr, dg, db)
        if ns.UI_GetTextRoleRGB then
            return ns.UI_GetTextRoleRGB(role)
        end
        return dr, dg, db
    end
    local br, bg, bb = roleRGB("Bright", 0.12, 0.12, 0.14)
    local nr, ng, nb = roleRGB("Normal", 0.24, 0.24, 0.28)
    local mr, mg, mb = roleRGB("Muted", 0.38, 0.38, 0.42)
    M.EA_LABEL_COLOR[1], M.EA_LABEL_COLOR[2], M.EA_LABEL_COLOR[3] = br, bg, bb
    M.EA_VALUE_COLOR[1], M.EA_VALUE_COLOR[2], M.EA_VALUE_COLOR[3] = nr, ng, nb
    M.EA_SECTION_COLOR[1], M.EA_SECTION_COLOR[2], M.EA_SECTION_COLOR[3] = br, bg, bb
    M.EA_FOOTER_COLOR[1], M.EA_FOOTER_COLOR[2], M.EA_FOOTER_COLOR[3] = mr, mg, mb
end
M.EA_STATUS_ICON = ns.UI_GetIconFile("status_ok")  -- addon Media file (registry key status_ok)
M.EA_CAT_TIP = {
    raids = { key = "EA_TOOLTIP_CAT_RAID", fallback = "Raid", icon = M.TRACK_ICONS.raids },
    mythicPlus = { key = "EA_TOOLTIP_CAT_DUNGEON", fallback = "Dungeon", icon = M.TRACK_ICONS.mythicPlus },
    world = { key = "EA_TOOLTIP_CAT_WORLD", fallback = "World", icon = M.TRACK_ICONS.world },
}

--- VaultTracker font helper: routes through FontManager when available, falls back
--- to GameFontNormal[Small] otherwise. Call sites use one of: "body" | "small" | "title" | "subtitle" | "header".
function M.VBFontString(parent, role, drawLayer)
    local FM = ns.FontManager
    role = role or "body"
    if FM and FM.CreateFontString then
        return FM:CreateFontString(parent, role, drawLayer or "OVERLAY")
    end
    local fs = parent:CreateFontString(nil, drawLayer or "OVERLAY")
    if fs and ns.UI_HookFontStringInk then
        ns.UI_HookFontStringInk(fs)
    end
    return fs
end

--- Matches `MAIN_SHELL` in Modules/UI/SharedWidgets.lua (`ns.UI_LAYOUT` is nil until that file loads; safe at runtime when frames build).
--- Classic: dialog backdrop tile insets (`UI_GetMainShellFrameInsets`).
function M.VBGetFrameContentInset()
    if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() and ns.UI_GetMainShellFrameInsets then
        local left = ns.UI_GetMainShellFrameInsets()
        if left and left > 0 then
            return left
        end
    end
    -- Floating easy-access windows (Vault Table, Saved Instances, To-Do tracker) draw their OWN border
    -- chrome and have no separate viewport border like the main shell, so their content needs a positive
    -- inset. MAIN_SHELL.FRAME_CONTENT_INSET is 0 for the main window (its viewport border handles the gap);
    -- inheriting that here made list rows / headers sit flush under this window's border. Clamp positive.
    local ms = ns.UI_LAYOUT and ns.UI_LAYOUT.MAIN_SHELL or {}
    return math.max(6, ms.FRAME_CONTENT_INSET or 0)
end

function M.VBIsClassicChrome()
    return ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome()
end

function M.VBApplyEasyAccessShell(frame)
    if not frame then return end
    if ns.UI_ApplyFloatingWindowShellChrome then
        ns.UI_ApplyFloatingWindowShellChrome(frame)
    elseif ns.UI_ApplyStandardCardElevatedChrome then
        ns.UI_ApplyStandardCardElevatedChrome(frame)
    end
end

function M.VBApplyEasyAccessHeader(header)
    if not header then return end
    if ns.UI_ApplyFloatingWindowHeaderChrome then
        ns.UI_ApplyFloatingWindowHeaderChrome(header)
    end
end

--- Column header / filter strip inside easy-access dialogs (classic: thin list header, not nested dialog box).
function M.VBApplyEasyAccessListHeader(row, modernBg, modernBorder)
    if not row then return false end
    if M.VBIsClassicChrome() then
        if ns.UI_ApplyClassicListHeaderChrome then
            ns.UI_ApplyClassicListHeaderChrome(row)
        elseif ns.UI_ApplyClassicTransparentInterior then
            ns.UI_ApplyClassicTransparentInterior(row)
        end
        return true
    end
    local ApplyVisuals = ns.UI_ApplyVisuals
    if ApplyVisuals and modernBg then
        ApplyVisuals(row, modernBg, modernBorder or modernBg)
    end
    return false
end

--- Scroll child width for easy-access list | scrollbar column layouts.
---@param width number scroll viewport width, or scroll-host width when fromHost is true
---@param fromHost boolean|nil when true, width is the host frame (subtract sb lane once)
function M.VBGetEasyAccessScrollChildWidth(width, fromHost)
    local w = width or 0
    if w <= 0 then return 320 end
    if fromHost then
        local sbLane = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve()) or 28
        return math.max(120, w - sbLane)
    end
    return math.max(120, w)
end

--- Scroll host + factory bar column (Saved Instances / Vault Tracker; bar stays inside dialog chrome).
---@return Frame|nil scrollHost, ScrollFrame|nil scroll, Frame|nil content, Frame|nil barColumn
function M.VBCreateEasyAccessScrollBody(parent, opts)
    opts = opts or {}
    local VF = ns.UI and ns.UI.Factory
    if not VF or not VF.CreateScrollFrame then return nil, nil, nil, nil end

    local padL = opts.padLeft or opts.pad or 0
    local padR = opts.padRight or opts.pad or 0
    local padB = opts.bottom or opts.pad or 0
    local topY = opts.topY or opts.top or 0
    local sbW = (ns.UI_GetScrollbarColumnWidth and ns.UI_GetScrollbarColumnWidth()) or 26
    local sbLane = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve()) or 28

    local scrollHost = VF:CreateContainer(parent, 1, 1, false)
    if not scrollHost then return nil, nil, nil, nil end
    scrollHost:ClearAllPoints()
    scrollHost:SetPoint("TOPLEFT", parent, "TOPLEFT", padL, topY)
    scrollHost:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -padR, padB)

    local barColumn = VF.CreateBareScrollBarColumn and VF:CreateBareScrollBarColumn(scrollHost, sbW)
        or VF:CreateScrollBarColumn(scrollHost, sbW, 0, 0)

    local scroll = VF:CreateScrollFrame(scrollHost, "UIPanelScrollFrameTemplate", true)
    scroll:SetPoint("TOPLEFT", scrollHost, "TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", scrollHost, "BOTTOMRIGHT", -sbLane, 0)
    if scroll.SetClipsChildren then scroll:SetClipsChildren(true) end

    local scrollGap = math.max(0, sbLane - sbW)
    local barSyncOpts = { width = sbW, gap = scrollGap }

    if not scroll._vbEaWidthHook then
        scroll._vbEaWidthHook = true
        local prevOnSize = scroll:GetScript("OnSizeChanged")
        scroll:SetScript("OnSizeChanged", function(frame, w, h)
            if prevOnSize then prevOnSize(frame, w, h) end
            local child = frame:GetScrollChild()
            if child and w and w > 0 then
                child:SetWidth(M.VBGetEasyAccessScrollChildWidth(w, false))
            end
        end)
    end

    -- Dynamic lane first: the bar column only keeps its space while the content overflows, and
    -- the OnSizeChanged hook above already re-widths the child when the viewport grows. Every
    -- caller of this helper (the Plans tracker body and the Easy Access panel) gets it. A caller
    -- that wants the lane held open regardless passes keepScrollLane, which the Factory honours.
    if VF.WireScrollLaneWithInsets and barColumn then
        VF:WireScrollLaneWithInsets(scroll, scrollHost, barColumn,
            { left = 0, top = 0, right = 0, bottom = 0, gap = scrollGap })
    elseif VF.EnsureScrollBarColumnSync and barColumn then
        VF:EnsureScrollBarColumnSync(scroll, barColumn, barSyncOpts)
    elseif VF.SyncScrollBarColumnToViewport and barColumn then
        VF:SyncScrollBarColumnToViewport(scroll, barColumn, barSyncOpts)
    elseif VF.WireScrollBarColumnLayout and barColumn then
        VF:WireScrollBarColumnLayout(scroll, scrollHost, barColumn, { menuEdge = 0, scrollGap = 0 })
        if scroll.ScrollBar and VF.PositionScrollBarInContainer then
            VF:PositionScrollBarInContainer(scroll.ScrollBar, barColumn, 0)
        end
    end

    if opts.keepScrollLane then
        scroll._wnKeepScrollLane = true
    end

    local hostW = opts.viewportW
    if not hostW or hostW <= 0 then
        hostW = scrollHost:GetWidth() or 320
    end
    local scrollInnerW = M.VBGetEasyAccessScrollChildWidth(hostW, true)
    local content = VF:CreateContainer(scroll, math.max(120, scrollInnerW), 1, false)
    scroll:SetScrollChild(content)

    if ns.UI_EnableStandardScrollWheel then
        ns.UI_EnableStandardScrollWheel(scroll)
    end
    if ns.UI_WireScrollChildMouseWheel then
        ns.UI_WireScrollChildMouseWheel(scroll, content)
    end

    if scroll._wnKeepScrollLane and VF.UpdateScrollBarVisibility then
        VF:UpdateScrollBarVisibility(scroll)
    end

    return scrollHost, scroll, content, barColumn
end

--- Horizontal rule below chrome/header row (classic gold dialog strip vs modern accent hairline).
function M.VBCreateEasyAccessSeparator(parent, leftPad, rightPad, y)
    if M.VBIsClassicChrome() and ns.UI_CreateClassicHorizontalRailDivider then
        local sep = ns.UI_CreateClassicHorizontalRailDivider(parent)
        sep:SetHeight(8)
        sep:ClearAllPoints()
        sep:SetPoint("TOPLEFT", parent, "TOPLEFT", leftPad or 0, y or 0)
        sep:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -(rightPad or 0), y or 0)
        return sep
    end
    local accent = (ns.UI_COLORS and ns.UI_COLORS.accent) or { 0.40, 0.20, 0.58 }
    local sep = parent:CreateTexture(nil, "BORDER")
    if ns.UI_SetRuleThickness then ns.UI_SetRuleThickness(sep, "horizontal", 1) else sep:SetHeight(1) end
    sep:SetPoint("TOPLEFT", parent, "TOPLEFT", leftPad or 0, y or 0)
    sep:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -(rightPad or 0), y or 0)
    sep:SetColorTexture(accent[1], accent[2], accent[3], 0.55)
    return sep
end

--- Classic UIPanelCloseButton on chrome band; modern callers keep custom close buttons.
function M.VBCreateEasyAccessCloseButton(chrome, onClick)
    if not chrome or not M.VBIsClassicChrome() then return nil end
    local close = CreateFrame("Button", nil, chrome, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", chrome, "TOPRIGHT", -2, -2)
    if onClick then
        close:SetScript("OnClick", onClick)
    end
    return close
end

--- Aligns draggable chrome band height with main window header (`HEADER_BAR_HEIGHT`; fallback preserves legacy CHROME_H).
function M.VBGetChromeBandHeight()
    local ms = ns.UI_LAYOUT and ns.UI_LAYOUT.MAIN_SHELL or {}
    return ms.HEADER_BAR_HEIGHT or CHROME_H
end

--- Draggable chrome band inside backdrop inner edge (`FRAME_CONTENT_INSET`).
---@return number bandHeight for stacking header rows below the band.
function M.VBAnchorChromeBandTop(chrome, parentFrame)
    local inset = VBGetFrameContentInset()
    local h = VBGetChromeBandHeight()
    chrome:SetHeight(h)
    chrome:SetPoint("TOPLEFT", parentFrame, "TOPLEFT", inset, -inset)
    chrome:SetPoint("TOPRIGHT", parentFrame, "TOPRIGHT", -inset, -inset)
    return h
end

--- Full-width row below chrome (`FRAME_CONTENT_INSET` horizontally); adds `belowYOffset` beyond chrome band height.
function M.VBAnchorFullWidthRowBelowChrome(row, rootFrame, chromeBandHeight, belowYOffset)
    local inset = VBGetFrameContentInset()
    local y = -(chromeBandHeight + (belowYOffset or 0))
    row:SetPoint("TOPLEFT", rootFrame, "TOPLEFT", inset, y)
    row:SetPoint("TOPRIGHT", rootFrame, "TOPRIGHT", -inset, y)
end

--- Shared body rhythm for Vault Tracker, Saved Instances, and Plans Tracker (Easy Access family).
M.EASY_ACCESS_ROW_BELOW_CHROME = 6
M.EASY_ACCESS_SCROLL_TOP_GAP = 2
M.EASY_ACCESS_ROW_INNER_PAD = 8

--- Right-click Easy Access shortcut menu (VaultButton.lua BuildMenu).
M.EA_MENU_LAYOUT_VERSION = 3
M.EA_MENU_WIDTH = 232
M.EA_MENU_HEADER_H = 26
M.EA_MENU_ROW_H = 30
M.EA_MENU_ROW_GAP = 4
M.EA_MENU_SECTION_GAP = 6
M.EA_MENU_ICON_SIZE = 20
M.EA_MENU_ICON_LABEL_GAP = 6
M.EA_MENU_SUMMARY_TITLE_H = 16
M.EA_MENU_SUMMARY_TITLE_TOP = 8
M.EA_MENU_SUMMARY_LINE_H = 14
M.EA_MENU_SUMMARY_MAX_LINES = 8
M.EA_MENU_SUMMARY_HEIGHT_SCALE = 1.10

function M.VBGetEasyAccessMenuLayout()
    local inset = VBGetFrameContentInset()
    local innerPad = M.EASY_ACCESS_ROW_INNER_PAD or 8
    return {
        version = M.EA_MENU_LAYOUT_VERSION,
        width = M.EA_MENU_WIDTH,
        inset = inset,
        innerPad = innerPad,
        contentPadH = inset + innerPad,
        headerH = M.EA_MENU_HEADER_H,
        rowH = M.EA_MENU_ROW_H,
        rowGap = M.EA_MENU_ROW_GAP,
        sectionGap = M.EA_MENU_SECTION_GAP,
        bottomPad = inset,
        summaryInnerPad = innerPad,
        summaryTitleTop = M.EA_MENU_SUMMARY_TITLE_TOP,
        summaryTitleH = M.EA_MENU_SUMMARY_TITLE_H,
        summaryLineH = M.EA_MENU_SUMMARY_LINE_H,
        iconSize = M.EA_MENU_ICON_SIZE,
        iconLabelGap = M.EA_MENU_ICON_LABEL_GAP,
    }
end

function M.VBComputeEasyAccessMenuHeight(lay, itemCount, summaryH)
    if not lay then return 120 end
    itemCount = itemCount or 0
    summaryH = summaryH or 0
    local sectionGaps = lay.sectionGap
    if summaryH > 0 then
        sectionGaps = lay.sectionGap * 2
    end
    local listH = 0
    if itemCount > 0 then
        listH = (itemCount * lay.rowH) + math.max(0, itemCount - 1) * lay.rowGap
    end
    return lay.inset + lay.headerH + sectionGaps + summaryH + listH + lay.bottomPad
end

function M.VBGetEasyAccessMenuSummaryHeight(lineCount)
    if not lineCount or lineCount <= 1 then
        return 0
    end
    local lay = M.VBGetEasyAccessMenuLayout()
    local bodyLines = math.max(0, lineCount - 1)
    local base = lay.summaryTitleTop + lay.summaryTitleH + lay.sectionGap
        + (bodyLines * lay.summaryLineH) + lay.summaryInnerPad
    local scale = M.EA_MENU_SUMMARY_HEIGHT_SCALE or 1
    if scale <= 1 then
        return base
    end
    return math.ceil(base * scale)
end

function M.VBGetEasyAccessBodyLayout()
    local inset = VBGetFrameContentInset()
    return {
        inset = inset,
        rowBelowChrome = M.EASY_ACCESS_ROW_BELOW_CHROME,
        scrollTopGap = M.EASY_ACCESS_SCROLL_TOP_GAP,
        rowInnerPad = M.EASY_ACCESS_ROW_INNER_PAD,
        bottomPad = inset,
        sbLane = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve()) or 28,
    }
end

--- Saved Instances body insets — mirror Vault Tracker table (shell inset + scroll bar column inside host).
M.SAVED_INSTANCES_LAYOUT_VERSION = 5
function M.VBGetSavedInstancesLayout()
    local body = M.VBGetEasyAccessBodyLayout()
    return {
        pad = body.inset,
        filterBelowChrome = body.rowBelowChrome,
        contentTopGap = FRAME_PAD,
        contentBottomPad = body.bottomPad,
        rowInnerPad = body.rowInnerPad,
        scrollTopGap = body.scrollTopGap,
        sbLane = body.sbLane,
        layoutVersion = SAVED_INSTANCES_LAYOUT_VERSION,
    }
end

M.DASH = "|cff888888-|r"

-- Maps Easy Access column key -> PvE typeName used by upgrade-detection logic
M.CAT_TO_TYPE = { raids = "Raid", mythicPlus = "M+", world = "World" }

function M.IsSlotAtMax(activity, typeName)
    if not activity or not activity.level then return false end
    local level = activity.level
    if typeName == "Raid" then
        return level == 16
    elseif typeName == "M+" then
        return level >= 10
    elseif typeName == "World" then
        return level >= 8
    end
    return false
end

function M.SlotShowsUpgrade(act, typeName)
    if not act then return false end
    local ni = tonumber(act.nextLevelIlvl) or 0
    if ni > 0 then return true end
    local th = tonumber(act.threshold) or 0
    local prog = tonumber(act.progress) or 0
    if th <= 0 or prog < th then return false end
    if IsSlotAtMax(act, typeName) then return false end
    return true
end

function M.GetCurrencyIcon(currencyID, fallback)
    if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
        local info = C_CurrencyInfo.GetCurrencyInfo(currencyID)
        if info and info.iconFileID then
            return info.iconFileID
        end
    end
    return fallback
end

-- DB helpers
function M.GetThemeColors()
    return ns.UI_COLORS or {
        accent = {0.40, 0.20, 0.58},
        accentDark = {0.28, 0.14, 0.41},
        border = {0.20, 0.20, 0.25},
        bg = {0.04, 0.04, 0.05, 0.98},
        bgCard = {0.04, 0.04, 0.05, 0.98},
        textDim = {0.55, 0.55, 0.55, 1},
    }
end

function M.GetShellBackdrop()
    if ns.UI_GetExternalShellBackdrop then
        return ns.UI_GetExternalShellBackdrop()
    end
    local c = M.GetThemeColors()
    return c.bg or { 0.042, 0.042, 0.055, 0.98 }
end

-- Launcher registry (Easy Access menu, Settings left-click, minimap shortcut menu)

---@type table<string, boolean>
local LAUNCHER_LEFT_CLICK_LOOKUP

--- Ordered assignable left-click action ids (`plans` = Plans Tracker mini window; `plans_tab` = main To-Do tab).
M.LAUNCHER_LEFT_CLICK_ORDER = {
    "chars",
    "items",
    "gear",
    "currency",
    "reputations",
    "pve",
    "professions",
    "collections",
    "plans_tab",
    "stats",
    "vault",
    "saved",
    "plans",
    "settings",
}

--- Easy Access right-click menu only (classic shortcuts; not every main-window tab).
M.LAUNCHER_MENU_ORDER = {
    "chars",
    "pve",
    "vault",
    "saved",
    "plans",
    "settings",
}

---@class WnLauncherActionDef
---@field kind "main_tab"|"vault"|"saved_instances"|"plans_tracker"|"settings"
---@field tabKey string|nil main window tab for kind == main_tab
---@field labelKey string locale for menu row
---@field labelFallback string
---@field settingsLabelKey string|nil Settings > Easy Access left-click checkbox
---@field settingsDescKey string|nil
---@field iconTab string|nil main tab key, resolved to a registry icon via `UI_GetTabRegistryIconKey`
---@field iconAtlas string|nil
---@field iconKey string|nil ns.UI_ICONS key (addon Media icon); `icon` carries its file
---@field icon string|nil texture path fallback
---@field menuLeftClick boolean|nil false = row cannot be assigned as left-click target (Settings row)

M.LAUNCHER_ACTION_DEFS = {
    chars = {
        kind = "main_tab", tabKey = "chars",
        labelKey = "TAB_CHARACTERS", labelFallback = "Characters",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_CHARS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_CHARS_DESC",
        iconTab = "characters",
    },
    items = {
        kind = "main_tab", tabKey = "items",
        labelKey = "TAB_ITEMS", labelFallback = "Bank",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_ITEMS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_ITEMS_DESC",
        iconTab = "items",
    },
    gear = {
        kind = "main_tab", tabKey = "gear",
        labelKey = "TAB_GEAR", labelFallback = "Gear",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_GEAR", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_GEAR_DESC",
        iconTab = "gear",
    },
    currency = {
        kind = "main_tab", tabKey = "currency",
        labelKey = "TAB_CURRENCIES", labelFallback = "Currencies",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_CURRENCY", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_CURRENCY_DESC",
        iconTab = "currency",
    },
    reputations = {
        kind = "main_tab", tabKey = "reputations",
        labelKey = "TAB_REPUTATIONS", labelFallback = "Reputations",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_REPUTATIONS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_REPUTATIONS_DESC",
        iconTab = "reputations",
    },
    pve = {
        kind = "main_tab", tabKey = "pve",
        labelKey = "TAB_PVE", labelFallback = "PvE",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_PVE", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_PVE_DESC",
        iconTab = "pve",
    },
    professions = {
        kind = "main_tab", tabKey = "professions",
        labelKey = "TAB_PROFESSIONS", labelFallback = "Professions",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_PROFESSIONS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_PROFESSIONS_DESC",
        iconTab = "professions",
    },
    collections = {
        kind = "main_tab", tabKey = "collections",
        labelKey = "TAB_COLLECTIONS", labelFallback = "Collections",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_COLLECTIONS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_COLLECTIONS_DESC",
        iconTab = "collections",
    },
    plans_tab = {
        kind = "main_tab", tabKey = "plans",
        labelKey = "TAB_PLANS", labelFallback = "To-Do",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_PLANS_TAB", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_PLANS_TAB_DESC",
        iconTab = "plans",
    },
    stats = {
        kind = "main_tab", tabKey = "stats",
        labelKey = "TAB_STATISTICS", labelFallback = "Statistics",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_STATS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_STATS_DESC",
        iconTab = "stats",
    },
    vault = {
        kind = "vault",
        feature = "vault",
        labelKey = "VAULT_BUTTON_MENU_TRACKER", labelFallback = "Vault Tracker",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_VAULT", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_VAULT_DESC",
        iconKey = "great_vault",
    },
    saved = {
        kind = "saved_instances",
        labelKey = "VAULT_BUTTON_MENU_SAVED", labelFallback = "Saved Instances",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_SAVED", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_SAVED_DESC",
        icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01",
    },
    plans = {
        kind = "plans_tracker",
        labelKey = "VAULT_BUTTON_MENU_PLANS", labelFallback = "Plans / Todo",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_PLANS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_PLANS_DESC",
        iconTab = "plans",
    },
    settings = {
        kind = "settings",
        labelKey = "VAULT_BUTTON_MENU_SETTINGS", labelFallback = "Settings",
        settingsLabelKey = "CONFIG_VAULT_LEFT_CLICK_SETTINGS", settingsDescKey = "CONFIG_VAULT_LEFT_CLICK_SETTINGS_DESC",
        iconKey = "settings",
        icon = ns.UI_GetIconFile("settings"),
        menuLeftClick = false,
    },
}

function M.GetLauncherActionLabel(actionId)
    local def = M.LAUNCHER_ACTION_DEFS[actionId]
    if not def then return actionId or "?" end
    return EAL(def.labelKey, def.labelFallback)
end

function M.GetLauncherLeftClickLookup()
    if LAUNCHER_LEFT_CLICK_LOOKUP then return LAUNCHER_LEFT_CLICK_LOOKUP end
    local t = {}
    for i = 1, #LAUNCHER_LEFT_CLICK_ORDER do
        t[LAUNCHER_LEFT_CLICK_ORDER[i]] = true
    end
    LAUNCHER_LEFT_CLICK_LOOKUP = t
    return t
end

--- Main tabs that only exist where a capability is on (mirrors UI_MainShell TAB_CAPABILITY).
local LAUNCHER_TAB_FEATURE = { pve = "pveTab", professions = "professionsTab", legacy = "legacy", pastExpansions = "pastExpansions" }

--- False when the action leads to a system this client does not have (Forever: Vault Tracker,
--- the PvE tab). Menu rows, left-click choices and Settings checkboxes all skip those.
function M.IsLauncherActionAvailable(actionId)
    local def = M.LAUNCHER_ACTION_DEFS[actionId]
    if not def then return false end
    local feature = def.feature or (def.kind == "main_tab" and LAUNCHER_TAB_FEATURE[def.tabKey]) or nil
    if feature and WarbandNexus.SupportsFeature and not WarbandNexus:SupportsFeature(feature) then
        return false
    end
    return true
end

function M.IsAllowedLeftClickAction(actionId)
    if not actionId or actionId == "" then return false end
    return M.GetLauncherLeftClickLookup()[actionId] == true and M.IsLauncherActionAvailable(actionId)
end

function M.NormalizeLeftClickAction(actionId)
    if M.IsAllowedLeftClickAction(actionId) then return actionId end
    return M.IsLauncherActionAvailable("pve") and "pve" or "chars"
end

function M.GetMinimapSettings()
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.profile then
        return { leftClickAction = "toggle" }
    end
    local profile = WarbandNexus.db.profile
    profile.minimap = profile.minimap or {}
    local settings = profile.minimap
    if settings.leftClickAction == nil then
        settings.leftClickAction = "toggle"
    end
    if settings.leftClickAction ~= "toggle" and not M.IsAllowedLeftClickAction(settings.leftClickAction) then
        settings.leftClickAction = "toggle"
    end
    return settings
end

function M.NormalizeMinimapLeftClickAction(actionId)
    if actionId == "toggle" then return "toggle" end
    if M.IsAllowedLeftClickAction(actionId) then return actionId end
    return "toggle"
end

M.EA_DISPLAY_DEFAULTS = {
    tooltipVault = true,
    tooltipGold = true,
    tooltipTodo = true,
    tooltipBounty = true,
    tooltipVoidcore = true,
    tooltipGildedStash = false,
    tooltipManaflux = false,
    tooltipKeystone = true,
    tooltipMythicScore = true,
    menuVault = true,
    menuKeystone = true,
    menuMythicScore = false,
}

function M.EnsureDisplaySettings(settings)
    settings.display = settings.display or {}
    for key, defaultVal in pairs(EA_DISPLAY_DEFAULTS) do
        if settings.display[key] == nil then
            settings.display[key] = defaultVal
        end
    end
end
ns.EnsureVaultButtonDisplaySettings = M.EnsureDisplaySettings

function M.GetSettings()
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.profile then
        local settings = {
            enabled = true,
            hideUntilMouseover = false,
            hideUntilReady = false,
            showRewardItemLevel = false,
            showRewardProgress = false,
            showManaflux = false,
            showSummaryOnMouseover = false,
            leftClickAction = "pve",
            includeBountyOnly = false,
            opacity = 1.0,
            scale = 1.0,
            position = { point = "CENTER", relativePoint = "CENTER", x = 600, y = 0 },
            display = {},
        }
        EnsureDisplaySettings(settings)
        return settings
    end

    local profile = WarbandNexus.db.profile
    profile.vaultButton = profile.vaultButton or {}
    local settings = profile.vaultButton
    if settings.enabled == nil then settings.enabled = true end
    if settings.hideUntilMouseover == nil then settings.hideUntilMouseover = false end
    if settings.hideUntilReady == nil then settings.hideUntilReady = false end
    if settings.showRealmName == nil then settings.showRealmName = false end
    if settings.showRewardItemLevel == nil then settings.showRewardItemLevel = false end
    if settings.showRewardProgress == nil then settings.showRewardProgress = false end
    if settings.showManaflux == nil then settings.showManaflux = false end
    if settings.showSummaryOnMouseover == nil then settings.showSummaryOnMouseover = false end
    if settings.leftClickAction == nil and settings.leftClickQuickView == true then settings.leftClickAction = "vault" end
    settings.leftClickAction = M.NormalizeLeftClickAction(settings.leftClickAction)
    if settings.includeBountyOnly == nil then settings.includeBountyOnly = false end
    settings.columns = settings.columns or {}
    if settings.columns.raids == nil then settings.columns.raids = true end
    if settings.columns.mythicPlus == nil then settings.columns.mythicPlus = true end
    if settings.columns.world == nil then settings.columns.world = true end
    if settings.columns.bounty == nil then settings.columns.bounty = true end
    if settings.columns.voidcore == nil then settings.columns.voidcore = true end
    if settings.columns.manaflux == nil then settings.columns.manaflux = settings.showManaflux == true end
    if settings.columns.gildedStash == nil then settings.columns.gildedStash = false end
    settings.showManaflux = settings.columns.manaflux == true
    settings.opacity = tonumber(settings.opacity) or 1.0
    if settings.opacity < 0.2 then settings.opacity = 0.2 end
    if settings.opacity > 1.0 then settings.opacity = 1.0 end
    settings.scale = tonumber(settings.scale) or 1.0
    if settings.scale < M.BUTTON_SCALE_MIN then settings.scale = M.BUTTON_SCALE_MIN end
    if settings.scale > M.BUTTON_SCALE_MAX then settings.scale = M.BUTTON_SCALE_MAX end
    EnsureDisplaySettings(settings)

    if not settings.position then
        local legacy = profile.vaultButtonPos
        settings.position = {
            point = "CENTER",
            relativePoint = "CENTER",
            x = legacy and legacy.x or 600,
            y = legacy and legacy.y or 0,
        }
    end

    return settings
end

--- Easy Access floater edge in pixels: BUTTON_SIZE times the Button Size setting.
--- SetSize rather than SetScale, so the saved GetPoint offsets keep meaning the same spot.
function M.GetButtonPixelSize()
    local scale = tonumber(M.GetSettings().scale) or 1.0
    if scale < M.BUTTON_SCALE_MIN then scale = M.BUTTON_SCALE_MIN end
    if scale > M.BUTTON_SCALE_MAX then scale = M.BUTTON_SCALE_MAX end
    return math.floor(M.BUTTON_SIZE * scale + 0.5)
end

local EA_DISPLAY_FEATURE = {
    tooltipVault = "vault", menuVault = "vault",
    tooltipKeystone = "mythicPlus", tooltipMythicScore = "mythicPlus",
    menuKeystone = "mythicPlus", menuMythicScore = "mythicPlus",
    tooltipBounty = "seasonalPvEColumns", tooltipVoidcore = "seasonalPvEColumns",
    tooltipGildedStash = "seasonalPvEColumns", tooltipManaflux = "seasonalPvEColumns",
}

--- False when the display row belongs to a system this client lacks (Settings hides its checkbox).
function M.IsEasyAccessDisplayAvailable(key)
    local feature = EA_DISPLAY_FEATURE[key]
    return not (feature and WarbandNexus.SupportsFeature and not WarbandNexus:SupportsFeature(feature))
end

function M.ShowEasyAccessDisplay(key)
    if not M.IsEasyAccessDisplayAvailable(key) then
        return false
    end
    local display = GetSettings().display
    if not display or display[key] == nil then
        return EA_DISPLAY_DEFAULTS[key] ~= false
    end
    return display[key] == true
end

--- Locale helper for Easy Access tooltips (must be above all EAL callers in this file).
function M.EAL(key, fallback, ...)
    local fmt = (ns.L and ns.L[key]) or fallback
    if select("#", ...) > 0 then
        return string.format(fmt, ...)
    end
    return fmt
end

function M.GetEnabledCategoryDefs()
    local settings = GetSettings()
    local columns = settings.columns or {}
    local width = settings.showRewardProgress and settings.showRewardItemLevel and COL_REWARD_PROGRESS
        or (settings.showRewardProgress and COL_PROGRESS)
        or (settings.showRewardItemLevel and COL_REWARD_ILVL or nil)
        or ns.ResolveVaultTrackerColumnWidth(settings.showRewardProgress, settings.showRewardItemLevel)
    local defs = {}
    if columns.raids ~= false then
        local raidLabel = EAL("EA_TOOLTIP_CAT_RAID", "Raid")
        table.insert(defs, { key="raids", width=width or COL_RAID, label=raidLabel, icon=TRACK_ICONS.raids, tooltip=raidLabel })
    end
    if columns.mythicPlus ~= false then
        local dungeonLabel = EAL("EA_TOOLTIP_CAT_DUNGEON", "Dungeon")
        table.insert(defs, { key="mythicPlus", width=width or COL_DUNGEON, label=dungeonLabel, icon=TRACK_ICONS.mythicPlus, tooltip=dungeonLabel })
    end
    if columns.world ~= false then
        local worldLabel = EAL("EA_TOOLTIP_CAT_WORLD", "World")
        table.insert(defs, { key="world", width=width or COL_WORLD, label=worldLabel, icon=TRACK_ICONS.world, tooltip=worldLabel })
    end
    return defs
end

--- Column boundary X positions for Vault Tracker grid separators (matches header/row layout).
function M.BuildVaultTableColumnDividerXs(catDefs, columns)
    local xs = {}
    local x = COL_NAME
    xs[#xs + 1] = x
    x = x + COL_ILVL
    for ci = 1, #catDefs do
        xs[#xs + 1] = x
        x = x + catDefs[ci].width
    end
    if columns.bounty ~= false then
        xs[#xs + 1] = x
        x = x + COL_BOUNTY
    end
    if columns.gildedStash == true then
        xs[#xs + 1] = x
        x = x + COL_STASH
    end
    if columns.voidcore ~= false then
        xs[#xs + 1] = x
        x = x + COL_VOIDCORE
    end
    if columns.manaflux == true then
        xs[#xs + 1] = x
        x = x + COL_MANAFLUX
    end
    return xs
end

function M.GetTableWidth()
    local settings = GetSettings()
    local columns = settings.columns or {}
    local categoryWidth = 0
    for _, cat in ipairs(GetEnabledCategoryDefs()) do
        categoryWidth = categoryWidth + cat.width
    end
    local optionalWidth = 0
    if columns.bounty ~= false then optionalWidth = optionalWidth + COL_BOUNTY end
    if columns.voidcore ~= false then optionalWidth = optionalWidth + COL_VOIDCORE end
    if columns.manaflux == true then optionalWidth = optionalWidth + COL_MANAFLUX end
    if columns.gildedStash == true then optionalWidth = optionalWidth + COL_STASH end
    local inset = VBGetFrameContentInset()
    -- The scroll body reserves a vertical-scrollbar lane on the right (scroll is anchored
    -- scrollHost - sbLane), so the row area is sbLane narrower than the host. Without adding it here
    -- the window was exactly one lane too narrow and the last column (Status) was clipped.
    local sbLane = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve()) or 28
    return inset * 2 + sbLane + COL_NAME + COL_ILVL + categoryWidth + optionalWidth + COL_STATUS
end

function M.GetPveCache()
    return WarbandNexus and WarbandNexus.db and WarbandNexus.db.global
        and WarbandNexus.db.global.pveCache or nil
end

function M.GetCharacters()
    return WarbandNexus and WarbandNexus.db and WarbandNexus.db.global
        and WarbandNexus.db.global.characters or nil
end

function M.GetSavedPos()
    return GetSettings().position
end

function M.SavePos(point, relativePoint, x, y)
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.profile then return end
    local settings = GetSettings()
    settings.position = {
        point = point or "CENTER",
        relativePoint = relativePoint or "CENTER",
        x = x or 0,
        y = y or 0,
    }
end

function M.GetSavedTablePos()
    return GetSettings().tablePosition
end

function M.SaveTablePos(point, relativePoint, x, y)
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.profile then return end
    local settings = GetSettings()
    settings.tablePosition = {
        point = point or "CENTER",
        relativePoint = relativePoint or "CENTER",
        x = x or 0,
        y = y or 0,
    }
end

M.state = M.state or {
    button=nil, icon=nil, badge=nil, badgeBg=nil, border=nil,
    tableFrame=nil, title=nil, headerBg=nil, separator=nil,
    optionsFrame=nil, optionsWidgets={}, rows={},
    menuFrame=nil, savedFrame=nil, savedRows={}, savedExpanded={}, savedInstanceCollapsed={},
    savedGroupCollapsed={},
    eaTooltipHover=nil,
    vaultShiftWatcher=nil,
    vaultSlotProgressBindings=nil,
    vaultColumnBindings=nil,
    vaultColumnCellBindings=nil,
}

do
    local st = M.state
    if not st.eaTooltipHover then
        st.eaTooltipHover = { anchor = nil, charKey = nil, entry = nil }
    end
    local weakKeys = { __mode = "k" }
    if not st.vaultSlotProgressBindings then
        st.vaultSlotProgressBindings = setmetatable({}, weakKeys)
        st.vaultColumnBindings = setmetatable({}, weakKeys)
        st.vaultColumnCellBindings = setmetatable({}, weakKeys)
    end
end

