--[[
    ItemsUI > Bank > Mail sub-tab.

    Every tracked character's saved mailbox (MailSnapshotService: char.mailSnapshot.messages) as one
    nested list: character header -> one sub-header per mail (sender, subject, gold / COD, time left)
    -> one row per attachment.

    Windowing runs on VirtualListModule with virtual headers (AchievementBrowseVirtualList model):
    headers and rows live in one flat model, a collapse / expand flips a session flag and redraws the
    results body from that model. Nothing is measured from frames.
]]
local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local B = assert(ns.ItemsUI and ns.ItemsUI._bind, "ItemsUI_MailDraw: load Modules/UI/ItemsUI.lua first")
local issecretvalue = issecretvalue
local format = string.format
local type = type
local tostring = tostring
local GetLayout = B.GetLayout
local BASE_INDENT = B.BASE_INDENT
local SECTION_SPACING = B.SECTION_SPACING
local STORAGE_ROW_HEIGHT = B.STORAGE_ROW_HEIGHT
local STORAGE_ROW_STRIDE = B.STORAGE_ROW_STRIDE
local CompareCharNameLower = B.CompareCharNameLower
local SafeLower = B.SafeLower
local ItemsDimMarkup = B.ItemsDimMarkup

ns.ItemsUI = ns.ItemsUI or {}
local MailUI = {}
ns.ItemsUI.Mail = MailUI

local function L(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" then return v end
    return fallback
end

local function FormatMoneyMarkup(copper)
    local fmt = ns.UI_FormatMoney
    if fmt then return fmt(copper, 12) end
    if WarbandNexus and WarbandNexus.API_FormatMoney then return WarbandNexus:API_FormatMoney(copper) end
    return tostring(copper)
end

local function Dim(text)
    if ItemsDimMarkup then return ItemsDimMarkup(text) end
    return text
end

-- Session-only collapse state, keyed by header key (true = collapsed). Bank sub-tabs keep their
-- selection in session memory too (UI.lua currentItemsSubTab).
MailUI.collapsed = MailUI.collapsed or {}

--- Collapse table for a query: the browse state without one; a fresh, all-open table per new query
--- (a search opens every header it keeps, and clicks during that search still collapse).
function MailUI.CollapseTableFor(searchText)
    local q = ""
    if type(searchText) == "string" and not (issecretvalue and issecretvalue(searchText)) then
        q = SafeLower(searchText)
    end
    if q == "" then
        MailUI._searchQuery, MailUI._searchCollapsed = nil, nil
        return MailUI.collapsed
    end
    if MailUI._searchQuery ~= q or not MailUI._searchCollapsed then
        MailUI._searchQuery, MailUI._searchCollapsed = q, {}
    end
    return MailUI._searchCollapsed
end

--- Tracked characters that have at least one saved mail, roster-sorted like the storage tree.
function MailUI.CollectMailCharacters(addon)
    local out = {}
    local all = addon and addon.GetAllCharacters and addon:GetAllCharacters() or {}
    local MS = ns.MailSnapshot
    for i = 1, #all do
        local char = all[i]
        local snap = char and char.isTracked ~= false and char.mailSnapshot
        if type(snap) == "table" then
            if MS and MS.NormalizeMailSnapshot then
                MS.NormalizeMailSnapshot(snap)
            end
            if type(snap.messages) == "table" and #snap.messages > 0 then
                out[#out + 1] = char
            end
        end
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
    elseif CompareCharNameLower then
        table.sort(out, CompareCharNameLower)
    end
    return out
end

--- Totals across the given characters' saved mail: messages, attachments, gold, newest scan time.
function MailUI.SumMail(characters)
    local MS = ns.MailSnapshot
    local mails, attachments, gold, lastScan = 0, 0, 0, 0
    for i = 1, #(characters or {}) do
        local snap = characters[i].mailSnapshot
        local messages = snap and snap.messages
        if type(messages) == "table" then
            mails = mails + #messages
            for m = 1, #messages do
                local items = messages[m].items
                attachments = attachments + ((type(items) == "table") and #items or 0)
            end
            if MS and MS.SumMailSnapshotGold then
                gold = gold + (MS.SumMailSnapshotGold(messages) or 0)
            end
            if type(snap.scannedAt) == "number" and snap.scannedAt > lastScan then
                lastScan = snap.scannedAt
            end
        end
    end
    return mails, attachments, gold, lastScan
end

local function TextMatches(text, q)
    if not text or (issecretvalue and issecretvalue(text)) or type(text) ~= "string" then return false end
    return SafeLower(text):find(q, 1, true) ~= nil
end

local function CharacterHeaderLabel(char, nMail, gold)
    local printed = (ns.Utilities and ns.Utilities.GetCharacterDisplayName
        and ns.Utilities:GetCharacterDisplayName(char)) or char.name or L("UNKNOWN", "Unknown")
    local realm = (ns.Utilities and ns.Utilities.FormatRealmName and ns.Utilities:FormatRealmName(char.realm))
        or char.realm
    local name = realm and realm ~= "" and format("%s  -  %s", printed, realm) or printed
    local nameRich = (ns.UI_FormatClassColoredName and ns.UI_FormatClassColoredName(name, char.classFile)) or name
    local label = nameRich .. "  " .. Dim(format(L("ITEMS_MAIL_COUNT", "%d mail"), nMail))
    if gold and gold > 0 then
        label = label .. "   " .. FormatMoneyMarkup(gold)
    end
    return label
end

local function MailHeaderLabel(msg, scannedAt)
    local MS = ns.MailSnapshot
    local sender = (MS and MS.ResolveDisplaySender and MS.ResolveDisplaySender(msg)) or msg.sender or "?"
    local parts = { sender }
    local subject = msg.subject
    if type(subject) == "string" and subject ~= "" and not (issecretvalue and issecretvalue(subject)) then
        parts[#parts + 1] = Dim(subject)
    end
    local label = table.concat(parts, "  -  ")
    local nItems = (type(msg.items) == "table") and #msg.items or 0
    if nItems > 0 then
        label = label .. "   " .. Dim(format(L("MAIL_TOOLTIP_CONTAINS_ITEMS", "%d item(s)"), nItems))
    else
        label = label .. "   " .. Dim(L("MAIL_TOOLTIP_CONTAINS_EMPTY", "No attachments"))
    end
    if type(msg.money) == "number" and msg.money > 0 then
        label = label .. "   " .. FormatMoneyMarkup(msg.money)
    end
    if type(msg.cod) == "number" and msg.cod > 0 then
        label = label .. "   " .. format(L("MAIL_TOOLTIP_COD_SHORT", "COD %s"), FormatMoneyMarkup(msg.cod))
    end
    local at = MS and MS.ResolveMessageExpiresAt and MS.ResolveMessageExpiresAt(msg, scannedAt)
    local left = at and MS.FormatMailTimeRemaining and MS.FormatMailTimeRemaining(at)
    if left then
        label = label .. "   " .. Dim(left)
    end
    return label
end

--[[
    Flat model for the Mail sub-tab.
      characters  : list from CollectMailCharacters
      collapsed   : header key -> true when collapsed (default expanded); CollapseTableFor(searchText)
      searchText  : raw query; matches sender, subject or attachment name. A sender / subject hit keeps
                    the whole mail; an attachment hit keeps only the matching attachments.
      startY      : model y of the first entry
    Returns flat, endY, shownMails, shownAttachments.
]]
function MailUI.BuildMailFlatList(characters, collapsed, searchText, startY)
    collapsed = collapsed or {}
    local q = ""
    if type(searchText) == "string" and not (issecretvalue and issecretvalue(searchText)) then
        q = SafeLower(searchText)
    end
    local searching = q ~= ""
    local charH = (GetLayout().SECTION_COLLAPSE_HEADER_HEIGHT) or 36
    local mailH = (ns.StorageSectionLayout and ns.StorageSectionLayout.GetTypeSectionHeaderHeight
        and ns.StorageSectionLayout.GetTypeSectionHeaderHeight()) or charH
    local MS = ns.MailSnapshot

    local flat = {}
    local y = startY or 0
    local rowCounter, shownMails, shownAttachments = 0, 0, 0
    local firstChar = true

    for ci = 1, #(characters or {}) do
        local char = characters[ci]
        local snap = char.mailSnapshot
        local messages = snap and snap.messages or {}
        local charKey = (ns.UI_GetCharKey and ns.UI_GetCharKey(char)) or char._key or tostring(ci)

        -- Search pass first: which mails (and which of their attachments) this character keeps.
        local kept = {}
        for m = 1, #messages do
            local msg = messages[m]
            local items = (type(msg.items) == "table") and msg.items or {}
            if not searching then
                kept[#kept + 1] = { msg = msg, items = items, index = m }
            else
                local sender = MS and MS.ResolveDisplaySender and MS.ResolveDisplaySender(msg) or msg.sender
                if TextMatches(sender, q) or TextMatches(msg.subject, q) then
                    kept[#kept + 1] = { msg = msg, items = items, index = m }
                else
                    local hits = {}
                    for i = 1, #items do
                        if TextMatches(items[i].name, q) then hits[#hits + 1] = items[i] end
                    end
                    if #hits > 0 then
                        kept[#kept + 1] = { msg = msg, items = hits, index = m }
                    end
                end
            end
        end

        if #kept > 0 then
            if not firstChar then y = y + SECTION_SPACING end
            firstChar = false
            local charHdrKey = "mail:" .. charKey
            local charOpen = not collapsed[charHdrKey]
            local gold = MS and MS.SumMailSnapshotGold and MS.SumMailSnapshotGold(messages) or 0
            flat[#flat + 1] = {
                type = "header", kind = "character", key = charHdrKey, char = char,
                label = CharacterHeaderLabel(char, #kept, gold),
                isCollapsed = not charOpen, yOffset = y, height = charH, xOffset = 0,
            }
            y = y + charH
            shownMails = shownMails + #kept
            if charOpen then
                for k = 1, #kept do
                    local entry = kept[k]
                    y = y + SECTION_SPACING
                    -- Keyed by expiry + sender, not inbox position: a rescan that shifts the list
                    -- must not move a collapsed state onto another mail.
                    local mailHdrKey = charHdrKey .. ":" .. tostring(entry.msg.expiresAt or entry.index)
                        .. ":" .. tostring(entry.msg.sender or "")
                    local mailOpen = not collapsed[mailHdrKey]
                    flat[#flat + 1] = {
                        type = "header", kind = "mail", key = mailHdrKey, msg = entry.msg,
                        label = MailHeaderLabel(entry.msg, snap.scannedAt),
                        isCollapsed = not mailOpen, yOffset = y, height = mailH, xOffset = BASE_INDENT,
                        empty = #entry.items == 0,
                    }
                    y = y + mailH
                    shownAttachments = shownAttachments + #entry.items
                    if mailOpen and #entry.items > 0 then
                        for i = 1, #entry.items do
                            rowCounter = rowCounter + 1
                            flat[#flat + 1] = {
                                type = "row", item = entry.items[i], rowIdx = rowCounter,
                                yOffset = y, height = STORAGE_ROW_STRIDE, rowPaintHeight = STORAGE_ROW_HEIGHT,
                                xOffset = BASE_INDENT,
                            }
                            y = y + STORAGE_ROW_STRIDE
                        end
                    end
                end
            end
        end
    end

    return flat, y, shownMails, shownAttachments
end

-- Header frames, pooled per kind on the results container. `all` owns every frame ever made, so a
-- frame another draw path parked elsewhere (storage teardown) is re-parented, never leaked.
local function HeaderPool(container, kind)
    container._wnMailHeaderPools = container._wnMailHeaderPools or {}
    local p = container._wnMailHeaderPools[kind]
    if not p then
        p = { all = {}, free = {} }
        container._wnMailHeaderPools[kind] = p
    end
    return p
end

local function ResetHeaderPools(container)
    local pools = container._wnMailHeaderPools
    if not pools then return end
    for _, p in pairs(pools) do
        wipe(p.free)
        for i = 1, #p.all do
            local h = p.all[i]
            h:Hide()
            h:ClearAllPoints()
            h._vlm_isVirtualHeader = nil
            p.free[#p.free + 1] = h
        end
    end
end

--- Collapse / expand: rebuild the flat model and re-window the same virtual list (the
--- AchievementBrowseVirtualList toggle path). A full results redraw from inside the header's own
--- OnClick parked the headers in the recycle bin and the clicks stopped toggling (2026-12-07).
local function ApplyMailCollapseChange()
    local live = MailUI._live
    local container = live and live.container
    local mf = WarbandNexus and WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local VLM = ns.VirtualListModule
    local redraw = function()
        if WarbandNexus and WarbandNexus.RedrawItemsResultsOnly then WarbandNexus:RedrawItemsResultsOnly() end
    end
    if not container or not mf or not VLM or not VLM.RepaintVisible or container._wnMailLive ~= live
        or not (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "mail") then
        return redraw()
    end
    local characters = MailUI.CollectMailCharacters(WarbandNexus)
    local flat, endY, shownMails = MailUI.BuildMailFlatList(characters, MailUI._activeCollapsed or MailUI.collapsed,
        live.searchText, live.startY)
    if shownMails == 0 then return redraw() end
    container._vlm_flatList = flat
    local h = math.max(1, endY + (GetLayout().minBottomSpacing or 0))
    container:SetHeight(h)
    if B.SyncItemsTabScrollChrome and mf.scrollChild then
        B.SyncItemsTabScrollChrome(mf, mf.scrollChild, h)
    end
    VLM.RepaintVisible(container)
end

local function OnMailHeaderToggle(isExpanded, header)
    local key = header and header._wnMailSectionKey
    if not key then return end
    -- A mail without attachments has nothing to open: the chevron is hidden and a click keeps it open
    -- (it used to flip the chevron over an empty body and read as a dead toggle, 2026-12-07).
    if header._wnMailEmpty then
        header._wnCollExpanded = true
        return
    end
    local tbl = MailUI._activeCollapsed or MailUI.collapsed
    tbl[key] = (isExpanded ~= true) or nil
    ApplyMailCollapseChange()
end

local function AcquireMailHeader(container, it, listWidth)
    local pool = HeaderPool(container, it.kind)
    local header = pool.free[#pool.free]
    if header then
        pool.free[#pool.free] = nil
        if header:GetParent() ~= container then
            header:SetParent(container)
        end
        ns.UI_RebindCollapsibleHeader(header, it.label, not it.isCollapsed, OnMailHeaderToggle, 0)
    else
        local icon = ns.UI_GetIconFile and ns.UI_GetIconFile(it.kind == "character" and "character" or "mail")
        local h, _, catIcon = ns.UI_CreateCollapsibleHeader(container, it.label, it.key, not it.isCollapsed,
            OnMailHeaderToggle, icon, false, 0, nil, nil)
        if not h then return nil end
        h._wnMailCatIcon = catIcon
        -- Pool-owned: SearchResultsRenderer:PrepareContainer only hides it (no recycle-bin round trip).
        h._wnSectionPooled = true
        pool.all[#pool.all + 1] = h
        header = h
    end
    if it.kind == "character" and header._wnMailCatIcon and it.char and it.char.classFile
        and ns.UI_ApplyClassIconTexture then
        ns.UI_ApplyClassIconTexture(header._wnMailCatIcon, it.char.classFile)
    end
    -- SearchResultsRenderer:PrepareContainer parks foreign children via SectionPool.Discard; a header
    -- this pool takes back is live again.
    header._wnDiscarded = nil
    header._wnMailSectionKey = it.key
    header._wnMailEmpty = it.empty == true
    local chevron = header._wnCollExpandIcon
    if chevron then
        if it.empty then chevron:Hide() else chevron:Show() end
    end
    header._wnMailKind = it.kind
    local x = it.xOffset or 0
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", container, "TOPLEFT", x, -(it.yOffset or 0))
    header:SetWidth(math.max(1, listWidth - x))
    header:SetHeight(it.height)
    header:Show()
    return header
end

local function ReleaseMailHeader(container, header, kind)
    header:Hide()
    header:ClearAllPoints()
    local pool = HeaderPool(container, kind or "mail")
    pool.free[#pool.free + 1] = header
end

local function MailRowOnEnter(self)
    local item = self._wnMailItem
    if not item then return end
    local data = { type = "item", itemID = item.itemID, itemLink = item.link }
    if ns.UI_ShowTooltip then
        ns.UI_ShowTooltip(self, data)
    elseif ns.TooltipService then
        ns.TooltipService:Show(self, data)
    end
end

local function MailRowOnLeave()
    if ns.UI_HideTooltip then ns.UI_HideTooltip() elseif ns.TooltipService then ns.TooltipService:Hide() end
end

local function PopulateMailRow(row, item, rowIdx)
    row:SetAlpha(1)
    if row.anim then row.anim:Stop() end
    ns.UI.Factory:ApplyRowBackground(row, rowIdx)
    local count = item.count or 1
    row.qtyText:SetText(ns.UI_FormatStackCountMarkup and ns.UI_FormatStackCountMarkup(count) or tostring(count))
    local icon = item.icon
    if not icon and item.itemID and C_Item and C_Item.GetItemIconByID then
        icon = C_Item.GetItemIconByID(item.itemID)
    end
    row.icon:SetTexture(icon or 134400)
    local name = item.name
        or format(L("ITEM_FALLBACK_FORMAT", "Item %s"), tostring(item.itemID or "?"))
    local hex = ns.UI_GetQualityHex and ns.UI_GetQualityHex(item.quality) or "ffffff"
    row.nameText:SetText(format("|cff%s%s|r", hex, name))
    row.locationText:SetText((item.ilvl and item.ilvl > 0) and Dim(format("%s %d", L("MAIL_DETAILS_ILVL", "iLvl"), item.ilvl)) or "")
    row._wnMailItem = item
    row:SetScript("OnEnter", MailRowOnEnter)
    row:SetScript("OnLeave", MailRowOnLeave)
end

--- Bank > Mail results body. Returns the content height (same contract as DrawItemsResults).
function WarbandNexus:DrawMailResults(parent, yOffset, width, searchText)
    local characters = MailUI.CollectMailCharacters(self)
    local collapsed = MailUI.CollapseTableFor(searchText)
    MailUI._activeCollapsed = collapsed
    local flat, endY, shownMails = MailUI.BuildMailFlatList(characters, collapsed, searchText, yOffset or 0)

    ResetHeaderPools(parent)
    local mainFrame = self.UI and self.UI.mainFrame
    local VLM = ns.VirtualListModule
    -- Every path drops the last draw's scroll updater, or scrolling an empty card repaints old rows.
    if mainFrame and VLM and VLM.ClearVirtualScroll then VLM.ClearVirtualScroll(mainFrame) end
    if shownMails == 0 then
        local searching = type(searchText) == "string" and searchText ~= ""
            and not (issecretvalue and issecretvalue(searchText))
        if B.SearchStateManager then B.SearchStateManager:UpdateResults("items", 0) end
        if searching and #characters > 0 then
            return B.ShowItemsSearchEmptyState(parent, searchText, yOffset)
        end
        return B.ShowItemsResultsEmptyState(parent, "items_mail", yOffset)
    end
    if B.SearchStateManager then B.SearchStateManager:UpdateResults("items", shownMails) end

    if not mainFrame or not VLM then return endY end
    local live = { container = parent, searchText = searchText, startY = yOffset or 0 }
    MailUI._live = live
    parent._wnMailLive = live

    local listW = (ns.UI_ResolveListContentWidth and ns.UI_ResolveListContentWidth(parent, width, 0)) or width
    local totalHeight = VLM.SetupVirtualList(mainFrame, parent, nil, flat, {
        rowSpanContainerWidth = true,
        rowPaintRightPad = 0,
        createRowFn = function(container)
            return ns.UI_AcquireItemRow(container, width, STORAGE_ROW_HEIGHT)
        end,
        populateRowFn = function(frame, it)
            PopulateMailRow(frame, it.item, it.rowIdx)
        end,
        layoutRowFn = function(frame)
            if frame.SetHeight then frame:SetHeight(STORAGE_ROW_HEIGHT) end
            if ns.UI_LayoutItemListRow then ns.UI_LayoutItemListRow(frame) end
        end,
        releaseRowFn = function(frame)
            frame._wnMailItem = nil
            ns.UI_ReleaseItemRow(frame)
        end,
        virtualHeaders = true,
        acquireHeaderFn = function(container, it)
            return AcquireMailHeader(container, it, listW)
        end,
        releaseHeaderFn = function(frame)
            if frame:IsShown() then
                ReleaseMailHeader(parent, frame, frame._wnMailKind)
            end
        end,
    })
    return math.max(totalHeight or 0, endY) + (GetLayout().minBottomSpacing or 0)
end

-- A mailbox scan (MailSnapshotService: CHARACTER_UPDATED, dataType "mail") while Bank > Mail is open
-- refreshes the gold / stats line and the list in place; one refresh per frame.
local E = ns.Constants and ns.Constants.EVENTS
if WarbandNexus and WarbandNexus.RegisterMessage and E and E.CHARACTER_UPDATED then
    local MailTabListeners = {}
    local pending = false
    local function RefreshMailTab()
        pending = false
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not mf or not mf:IsShown() or mf.currentTab ~= "items" then return end
        if not (ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "mail") then return end
        if WarbandNexus.RefreshItemsSubTabBodyOnly then
            WarbandNexus:RefreshItemsSubTabBodyOnly("mail", "mail")
        end
    end
    WarbandNexus.RegisterMessage(MailTabListeners, E.CHARACTER_UPDATED, function(_, payload)
        if not (payload and payload.dataType == "mail") or pending then return end
        pending = true
        C_Timer.After(0, RefreshMailTab)
    end)
end
