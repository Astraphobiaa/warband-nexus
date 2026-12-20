--[[
    Warband Nexus - Mail details popup (Shift+click on Characters mail icon).
    Scrollable inbox snapshot: message cards + full-width item list rows.
    Layout: WN-UI-detail-popups.mdc (content-fit width, scrollbar lane, measure-after-layout).
]]

local _, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local WarbandNexus = ns.WarbandNexus
local FontManager = ns.FontManager
local COLORS = ns.UI_COLORS
local ApplyVisuals = ns.UI_ApplyVisuals
local CreateExternalWindow = ns.UI_CreateExternalWindow
local CreateIcon = ns.UI_CreateIcon
local Factory = ns.UI.Factory
local SetTextColorRole = ns.UI_SetTextColorRole
local format = string.format
local floor = math.floor
local max = math.max

local SCROLLBAR_COL_W = (ns.UI_GetScrollbarColumnWidth and ns.UI_GetScrollbarColumnWidth()) or 26
local SCROLLBAR_LANE = (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve()) or 28

local function ScrollContentGap()
    local hints = ns.UI_GetMainScrollLayoutHints and ns.UI_GetMainScrollLayoutHints()
    return (hints and hints.scrollGap) or 2
end

-- Bottom-up width: scrollChild = CONTENT_W; popup shell adds pads + scrollbar lane.
local LAYOUT = {
    PAD = 12,
    CONTENT_W = 540,
    CARD_PAD = 14,
    CARD_GAP = 10,
    CARD_HEADER_H = 18,
    SUBTITLE_H = 24,
    SUBTITLE_SCROLL_GAP = 6,
    FOOTER_H = 38,
    FOOTER_GAP = 10,
    SCROLL_TOP_GAP = 6,
    FIELD_ROW_GAP = 4,
    ITEM_GRID_LABEL_GAP = 2,
    ITEM_ICON = 36,
    ITEM_ICON_TEX = 32,
    ROW_ICON = 18,
    ICON_GAP = 6,
    TEXT_GAP = 6,
    ITEM_ROW_GAP = 8,
    ROW_MIN_H = 20,
    ITEM_CARD_PAD = 6,
    ITEM_GRID_COLS = 2,
    ITEM_GRID_GAP = 10,
}

local POPUP_H = 620

--- WindowFactory shell side inset (classic dialog-box backdrop; 0 in modern full-bleed).
local function DialogInset()
    if ns.UI_IsClassicMode and ns.UI_IsClassicMode() then
        local bd = ns.UI_CLASSIC_DIALOG_BACKDROP and ns.UI_CLASSIC_DIALOG_BACKDROP.insets
        return (bd and bd.left) or 0
    end
    return 0
end

--- POPUP_W = CONTENT_W + PAD*2 + scrollbar lane + DIALOG_INSET*2 (resolved per open: theme can change).
local function ResolvePopupWidth()
    return LAYOUT.CONTENT_W + (LAYOUT.PAD * 2) + SCROLLBAR_LANE + (DialogInset() * 2)
end

local MAIL_ICON_FROM = ns.UI_GetIconFile and ns.UI_GetIconFile("mail")
local MAIL_ICON_SUBJECT = ns.UI_GetIconFile("scroll")
local MAIL_ICON_GOLD = ns.UI_GetIconFile("money_gold")
local MAIL_ICON_COD = "Interface\\Icons\\INV_Letter_16"
local MAIL_ICON_ITEMS = ns.UI_GetIconFile("crate")

local function L(key, fallback)
    return (ns.L and ns.L[key]) or fallback
end

local function GoldRGB()
    if ns.UI_GetSemanticGoldColor then
        return ns.UI_GetSemanticGoldColor()
    end
    if ns.UI_GetTooltipTitleColor then
        return ns.UI_GetTooltipTitleColor()
    end
    return 1, 0.82, 0
end

local function CardBackdrop()
    if COLORS and COLORS.bgCard then
        return { COLORS.bgCard[1], COLORS.bgCard[2], COLORS.bgCard[3], COLORS.bgCard[4] or 0.96 }
    end
    if ns.UI_GetNestedCardBackdrop then
        return ns.UI_GetNestedCardBackdrop()
    end
    return { 0.08, 0.08, 0.1, 0.95 }
end

local function ItemCardBorder()
    if ns.UI_GetAccentBorderRGBA then
        return ns.UI_GetAccentBorderRGBA(0.35)
    end
    if COLORS and COLORS.border then
        return { COLORS.border[1], COLORS.border[2], COLORS.border[3], 0.4 }
    end
    return { 0.25, 0.25, 0.3, 0.45 }
end

local function AcquireContainer(parent, w, h, bordered)
    if not Factory or not Factory.CreateContainer then return nil end
    return Factory:CreateContainer(parent, w, h, bordered == true)
end

local function ApplyRowIcon(host, iconPath, size)
    size = size or LAYOUT.ROW_ICON
    if CreateIcon and iconPath then
        local iconFrame = CreateIcon(host, iconPath, size, false, nil, true)
        if iconFrame then
            iconFrame:SetPoint("LEFT", 0, 0)
            iconFrame:Show()
            return iconFrame
        end
    end
    local tex = host:CreateTexture(nil, "ARTWORK")
    tex:SetSize(size, size)
    tex:SetPoint("LEFT", 0, 0)
    if not iconPath then
        ns.UI_SetIcon(tex, "question")
    elseif ns.UI_IsAddonMediaTexture(iconPath) then
        tex:SetTexture(iconPath)
        tex:SetTexCoord(0, 1, 0, 1)  -- our icons have no Blizzard icon border to crop
    else
        tex:SetTexture(iconPath)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
    return tex
end

local function QualityRGB(quality)
    if quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality] then
        local c = ITEM_QUALITY_COLORS[quality]
        return c.r, c.g, c.b
    end
    if ns.UI_GetTooltipBodyColor then
        return ns.UI_GetTooltipBodyColor()
    end
    return 0.85, 0.85, 0.85
end

local function SetRole(fs, role)
    if SetTextColorRole and fs then
        SetTextColorRole(fs, role)
    end
end

--[[
    Message cards are pooled on the shell's scroll child and repainted per open (see Shell below).
    Each card keeps one row per field key (From, Subject, Gold, ...) and one item cell per index:
    built on first use, re-anchored and re-filled after, hidden when this paint does not use them.
]]

--- One field row of `card` for `key`: built on first use (icon + label never change for a key),
--- shown and re-anchored after. `withValue` adds the value FontString.
local function AcquireFieldRow(card, key, iconPath, labelKey, labelFallback, rowW, withValue)
    local rows = card._wnFieldRows
    if not rows then rows = {}; card._wnFieldRows = rows end
    local f = rows[key]
    if not f then
        local row = AcquireContainer(card, rowW, LAYOUT.ROW_MIN_H, false)
        if not row then return nil end

        local iconHost = AcquireContainer(row, LAYOUT.ROW_ICON, LAYOUT.ROW_MIN_H, false)
        if iconHost then
            iconHost:SetPoint("LEFT", 0, 0)
            ApplyRowIcon(iconHost, iconPath, LAYOUT.ROW_ICON)
        end

        local textLeft = LAYOUT.ROW_ICON + LAYOUT.ICON_GAP
        local labelFs = FontManager:CreateFontString(row, "body", "OVERLAY")
        labelFs:SetPoint("TOPLEFT", row, "TOPLEFT", textLeft, 0)
        labelFs:SetJustifyH("LEFT")
        labelFs:SetWordWrap(false)
        local gr, gg, gb = GoldRGB()
        labelFs:SetTextColor(gr, gg, gb, 1)
        -- Some labels come from Blizzard globals that already end in ":" (e.g. MAIL_SUBJECT_LABEL = "Subject:"),
        -- so strip any trailing colon/space before adding exactly one -- otherwise it renders "Subject::".
        local labelText = L(labelKey, labelFallback) or labelFallback or ""
        labelText = labelText:gsub("[%s:]+$", "")
        labelFs:SetText(labelText .. ":")

        local valueFs
        if withValue then
            valueFs = FontManager:CreateFontString(row, "body", "OVERLAY")
            valueFs:SetPoint("TOPLEFT", labelFs, "TOPRIGHT", LAYOUT.TEXT_GAP, 0)
            valueFs:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
            valueFs:SetJustifyH("LEFT")
            valueFs:SetWordWrap(true)
            SetRole(valueFs, "Bright")
        end
        f = { row = row, labelFs = labelFs, valueFs = valueFs }
        rows[key] = f
    end
    f.row:SetWidth(rowW)
    f.row:ClearAllPoints()
    f.row:Show()
    return f
end

local function AddLabelOnlyRow(parent, key, y, iconPath, labelKey, labelFallback, rowW)
    local f = AcquireFieldRow(parent, key, iconPath, labelKey, labelFallback, rowW, false)
    if not f then return 0 end
    local row, labelFs = f.row, f.labelFs
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", LAYOUT.CARD_PAD, y)

    local usedH = max(LAYOUT.ROW_MIN_H, (labelFs.GetStringHeight and labelFs:GetStringHeight()) or LAYOUT.ROW_MIN_H)
    row:SetHeight(usedH)
    return usedH + LAYOUT.FIELD_ROW_GAP
end

local function AddFieldRow(parent, key, y, iconPath, labelKey, labelFallback, value, rowW, valueMaxLines)
    if not value or value == "" then return 0 end
    valueMaxLines = valueMaxLines or 2
    local f = AcquireFieldRow(parent, key, iconPath, labelKey, labelFallback, rowW, true)
    if not f then return 0 end
    local row, labelFs, valueFs = f.row, f.labelFs, f.valueFs
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", LAYOUT.CARD_PAD, y)

    valueFs:SetMaxLines(valueMaxLines)
    valueFs:SetText(value)

    local labelH = (labelFs.GetStringHeight and labelFs:GetStringHeight()) or LAYOUT.ROW_MIN_H
    local valueH = (valueFs.GetStringHeight and valueFs:GetStringHeight()) or LAYOUT.ROW_MIN_H
    local usedH = max(LAYOUT.ROW_MIN_H, labelH, valueH)
    row:SetHeight(usedH)
    return usedH + LAYOUT.FIELD_ROW_GAP
end

local function FormatItemMeta(item)
    local parts = {}
    if item.ilvl and item.ilvl > 0 then
        parts[#parts + 1] = format("%s %d", L("MAIL_DETAILS_ILVL", "iLvl"), item.ilvl)
    end
    if item.count and item.count > 1 then
        parts[#parts + 1] = format("x%d", item.count)
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "   ")
end

--- One tooltip payload per item id/link (icon vs name hover must not diverge).
local function ResolveMailItemTooltipData(item)
    if ns.MailSnapshot and ns.MailSnapshot.NormalizeMailItem then
        item = ns.MailSnapshot.NormalizeMailItem(item)
    end
    if not item then return nil end

    local link = item.link
    local itemID = item.itemID
    if issecretvalue and issecretvalue(link) then
        link = nil
    end

    -- Item link = C_Item.GetItemInfo's 2nd return (no C_Item.GetItemLinkByID in 12.1.5).
    if not link and itemID and C_Item and C_Item.GetItemInfo then
        local ok, _, resolved = pcall(C_Item.GetItemInfo, itemID)
        if ok and type(resolved) == "string" and not (issecretvalue and issecretvalue(resolved)) then
            if resolved ~= "" then
                link = resolved
            end
        end
    end

    if not itemID and link and type(link) == "string" and not (issecretvalue and issecretvalue(link)) then
        local idStr = link:match("item:(%d+)")
        if idStr then
            itemID = tonumber(idStr)
        end
    end

    if not link and not itemID then
        return nil
    end

    return { type = "item", itemID = itemID, itemLink = link, fallbackName = item.name, stableWidth = 350, anchor = "ANCHOR_RIGHT" }
end

local function PrefetchMailSnapshotItems(messages)
    local TooltipService = ns.TooltipService
    if not TooltipService or not TooltipService.PrefetchItemID then return end
    if not messages then return end
    for mi = 1, #messages do
        local items = messages[mi] and messages[mi].items
        if items then
            for ii = 1, #items do
                local it = items[ii]
                if it and it.itemID then
                    TooltipService:PrefetchItemID(it.itemID)
                end
            end
        end
    end
end

local function ItemCellOnEnter(hit)
    local cell = hit._wnCell
    local TooltipService = ns.TooltipService
    if TooltipService and cell and cell._wnTooltipData then
        TooltipService:Show(cell._wnTooltipAnchor, cell._wnTooltipData)
    end
end

local function ItemCellOnLeave()
    if ns.TooltipService then
        ns.TooltipService:Hide()
    end
end

--- Item cell `index` of `parent` (a card's item list): the frames are built on first use and
--- kept; everything that depends on the item is set by PaintItemRow below.
local function AcquireItemCell(parent, index, cellW)
    local cells = parent._wnItemCells
    if not cells then cells = {}; parent._wnItemCells = cells end
    local row = cells[index]
    if row then
        row:ClearAllPoints()
        row:Show()
        return row
    end
    local pad = LAYOUT.ITEM_CARD_PAD
    local iconSz = LAYOUT.ITEM_ICON

    row = AcquireContainer(parent, cellW, iconSz + pad * 2, false)
    if not row then return nil end

    local iconHost = AcquireContainer(row, iconSz, iconSz, false)
    if iconHost then
        iconHost:SetPoint("TOPLEFT", pad, -pad)
        iconHost:EnableMouse(false)
        if ApplyVisuals and ns.UI_GetIconWellBackdrop and ns.UI_GetIconWellBorder then
            ApplyVisuals(iconHost, ns.UI_GetIconWellBackdrop(), ns.UI_GetIconWellBorder())
        end
    end
    row._wnIconHost = iconHost

    local nameFs = FontManager:CreateFontString(row, "body", "OVERLAY")
    nameFs:SetPoint("TOPLEFT", iconHost, "TOPRIGHT", LAYOUT.TEXT_GAP, -1)
    nameFs:SetJustifyH("LEFT")
    nameFs:SetWordWrap(false)
    nameFs:SetMaxLines(1)
    row._wnNameFs = nameFs

    if ApplyVisuals then
        ApplyVisuals(row, CardBackdrop(), ItemCardBorder())
    elseif ns.UI_ApplyBorderlessSurface then
        ns.UI_ApplyBorderlessSurface(row, CardBackdrop(), { surfaceTier = "card" })
    end

    cells[index] = row
    return row
end

local function PaintItemRow(parent, item, y, x, cellW, index)
    local pad = LAYOUT.ITEM_CARD_PAD
    local iconSz = LAYOUT.ITEM_ICON
    local iconTexSz = LAYOUT.ITEM_ICON_TEX

    local row = AcquireItemCell(parent, index, cellW)
    if not row then return LAYOUT.ITEM_ROW_GAP end
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", x or 0, y)
    row._wnTooltipData = ResolveMailItemTooltipData(item)

    local iconHost = row._wnIconHost
    if iconHost then
        local iconPath = item.icon or ns.UI_GetIconFile("question")
        local iconFrame, iconTex = row._wnIconFrame, row._wnIconTex
        if type(iconPath) == "string" and iconPath ~= "" then
            if CreateIcon then
                if iconFrame then
                    if ns.UI_RetextureIcon then ns.UI_RetextureIcon(iconFrame, iconPath, false) end
                else
                    iconFrame = CreateIcon(iconHost, iconPath, iconTexSz, false, nil, true)
                    if iconFrame then iconFrame:SetPoint("CENTER") end
                    row._wnIconFrame = iconFrame
                end
                if iconFrame then iconFrame:Show() end
            else
                if not iconTex then
                    iconTex = iconHost:CreateTexture(nil, "ARTWORK")
                    iconTex:SetSize(iconTexSz, iconTexSz)
                    iconTex:SetPoint("CENTER")
                    row._wnIconTex = iconTex
                end
                iconTex:SetTexture(iconPath)
                if ns.UI_IsAddonMediaTexture(iconPath) then
                    iconTex:SetTexCoord(0, 1, 0, 1)  -- our icons have no Blizzard icon border to crop
                else
                    iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                end
                iconTex:Show()
            end
        else
            -- No usable path: the previous item's art must not stay in the well.
            if iconFrame then iconFrame:Hide() end
            if iconTex then iconTex:Hide() end
        end
    end

    local maxTextW = cellW - (pad * 2) - iconSz - LAYOUT.TEXT_GAP
    local name = item.name or L("UNKNOWN", "Unknown")
    local nr, ng, nb = QualityRGB(item.quality)
    local nameFs = row._wnNameFs
    nameFs:SetWidth(max(40, maxTextW))
    nameFs:SetTextColor(nr, ng, nb, 1)
    nameFs:SetText(name)

    local metaText = FormatItemMeta(item)
    local metaFs = row._wnMetaFs
    if metaText then
        if not metaFs then
            metaFs = FontManager:CreateFontString(row, "small", "OVERLAY")
            metaFs:SetPoint("TOPLEFT", nameFs, "BOTTOMLEFT", 0, -2)
            metaFs:SetJustifyH("LEFT")
            metaFs:SetWordWrap(false)
            metaFs:SetMaxLines(1)
            SetRole(metaFs, "Muted")
            row._wnMetaFs = metaFs
        end
        metaFs:SetWidth(max(40, maxTextW))
        metaFs:SetText(metaText)
        metaFs:Show()
    elseif metaFs then
        metaFs:Hide()
    end

    local nameH = (nameFs.GetStringHeight and nameFs:GetStringHeight()) or 14
    local metaH = metaText and metaFs.GetStringHeight and metaFs:GetStringHeight() or 0
    local textH = nameH + (metaH > 0 and (metaH + 2) or 0)
    local contentH = max(iconSz + pad * 2, textH + pad * 2)

    row:SetSize(cellW, contentH)

    -- Hover target over the whole cell; the tooltip anchors on the icon (built on first need).
    local tooltipData = row._wnTooltipData
    local hit = row._wnHit
    if tooltipData then
        local tooltipAnchor = row._wnTooltipAnchor
        if not tooltipAnchor then
            tooltipAnchor = AcquireContainer(row, iconSz, iconSz, false)
            if tooltipAnchor then
                tooltipAnchor:SetPoint("TOPLEFT", row, "TOPLEFT", pad, -pad)
                tooltipAnchor:EnableMouse(false)
                row._wnTooltipAnchor = tooltipAnchor
            end
        end
        if tooltipAnchor and not hit then
            hit = AcquireContainer(row, cellW, contentH, false)
            if hit then
                hit:ClearAllPoints()
                hit:SetAllPoints(row)
                hit:SetFrameLevel((row:GetFrameLevel() or 0) + 20)
                hit:EnableMouse(true)
                hit._wnCell = row
                hit:SetScript("OnEnter", ItemCellOnEnter)
                hit:SetScript("OnLeave", ItemCellOnLeave)
                row._wnHit = hit
            end
        end
        if hit then hit:Show() end
    elseif hit then
        hit:Hide()
    end

    return contentH + LAYOUT.ITEM_ROW_GAP
end

local function PaintItemGrid(listHost, items, innerW)
    local cols = LAYOUT.ITEM_GRID_COLS
    local gap = LAYOUT.ITEM_GRID_GAP
    local cellW = floor((innerW - (gap * (cols - 1))) / cols)
    local listY = 0
    local listH = 0
    local count = #items
    local idx = 1
    local used = 0
    while idx <= count do
        local rowH = 0
        for col = 0, cols - 1 do
            local itemIndex = idx + col
            if itemIndex > count then
                break
            end
            local item = items[itemIndex]
            if ns.MailSnapshot and ns.MailSnapshot.NormalizeMailItem then
                item = ns.MailSnapshot.NormalizeMailItem(item)
            end
            local x = col * (cellW + gap)
            used = used + 1
            local cellH = PaintItemRow(listHost, item, listY, x, cellW, used)
            if cellH > rowH then
                rowH = cellH
            end
        end
        if rowH < 1 then
            rowH = LAYOUT.ITEM_ROW_GAP
        end
        listY = listY - rowH
        listH = listH + rowH
        idx = idx + cols
    end
    -- Cells a longer list painted last time.
    local cells = listHost._wnItemCells
    if cells then
        for i = used + 1, #cells do cells[i]:Hide() end
    end
    return max(1, listH)
end

local function ResolveMessageSender(msg)
    if ns.MailSnapshot and ns.MailSnapshot.ResolveDisplaySender then
        return ns.MailSnapshot.ResolveDisplaySender(msg)
    end
    return msg.sender or L("MAIL_TOOLTIP_UNKNOWN_SENDER", "Unknown")
end

-- Every field row key BuildMessageCard uses (AcquireMessageCard hides them before a paint).
local CARD_FIELD_KEYS = { "from", "subject", "gold", "cod", "items" }

--- Message card `index` on the scroll child: built on first use, re-shown after. Field rows,
--- the item list and the time label are hidden here and shown again by the paint that uses them.
local function AcquireMessageCard(scrollChild, index, cardW)
    local cards = scrollChild._wnCards
    if not cards then cards = {}; scrollChild._wnCards = cards end
    local card = cards[index]
    if not card then
        card = AcquireContainer(scrollChild, cardW, 1, false)
        if not card then return nil end
        if ns.UI_ApplyBorderlessSurface then
            ns.UI_ApplyBorderlessSurface(card, CardBackdrop(), { surfaceTier = "card" })
        elseif ApplyVisuals then
            ApplyVisuals(card, CardBackdrop(), { 0, 0, 0, 0 })
            if ns.UI_HideFrameBorderQuartet then
                ns.UI_HideFrameBorderQuartet(card)
            end
        end
        local indexFs = FontManager:CreateFontString(card, "body", "OVERLAY")
        indexFs:SetPoint("TOPLEFT", card, "TOPLEFT", LAYOUT.CARD_PAD, -LAYOUT.CARD_PAD)
        indexFs:SetJustifyH("LEFT")
        SetRole(indexFs, "Bright")
        card._wnIndexFs = indexFs
        cards[index] = card
    end
    card:SetWidth(cardW)
    card:ClearAllPoints()
    card:Show()
    local rows = card._wnFieldRows
    if rows then
        for i = 1, #CARD_FIELD_KEYS do
            local f = rows[CARD_FIELD_KEYS[i]]
            if f then f.row:Hide() end
        end
    end
    if card._wnTimeFs then card._wnTimeFs:Hide() end
    if card._wnListHost then card._wnListHost:Hide() end
    return card
end

local function BuildMessageCard(scrollChild, msg, mailIndex, cardW, yTop, scannedAt)
    local card = AcquireMessageCard(scrollChild, mailIndex, cardW)
    if not card then return LAYOUT.CARD_GAP end
    card:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, yTop)

    local innerW = cardW - (LAYOUT.CARD_PAD * 2)
    local y = -LAYOUT.CARD_PAD

    local MailSnapshot = ns.MailSnapshot
    local indexText = (MailSnapshot and MailSnapshot.FormatMailIndexLabel and MailSnapshot.FormatMailIndexLabel(mailIndex))
        or format("Mail #%d", mailIndex or 1)
    card._wnIndexFs:SetText(indexText)

    local expiresAt = MailSnapshot and MailSnapshot.ResolveMessageExpiresAt
        and MailSnapshot.ResolveMessageExpiresAt(msg, scannedAt)
    local timeText = MailSnapshot and MailSnapshot.FormatMailTimeRemaining
        and expiresAt and MailSnapshot.FormatMailTimeRemaining(expiresAt)
    if timeText then
        local timeFs = card._wnTimeFs
        if not timeFs then
            timeFs = FontManager:CreateFontString(card, "body", "OVERLAY")
            timeFs:SetPoint("TOPRIGHT", card, "TOPRIGHT", -LAYOUT.CARD_PAD, y)
            timeFs:SetJustifyH("RIGHT")
            card._wnTimeFs = timeFs
        end
        -- Role first on every paint: it resets the reminder tint a previous mail left here.
        SetRole(timeFs, "Bright")
        -- Same reminder tint as the Characters-tab envelope: green > 1 week, orange within
        -- the last week, red inside the last day.
        if ns.UI_GetMailReminderColor and MailSnapshot and MailSnapshot.GetMailReminderLevel then
            local r, g, b = ns.UI_GetMailReminderColor(MailSnapshot.GetMailReminderLevel(expiresAt - time()))
            if r then timeFs:SetTextColor(r, g, b) end
        end
        timeFs:SetText(timeText)
        timeFs:Show()
    end

    y = y - LAYOUT.CARD_HEADER_H

    local sender = ResolveMessageSender(msg)
    y = y - AddFieldRow(card, "from", y, MAIL_ICON_FROM, "MAIL_TOOLTIP_FROM_LABEL", "From", sender, innerW, 2)

    if msg.subject and msg.subject ~= "" then
        y = y - AddFieldRow(card, "subject", y, MAIL_ICON_SUBJECT, "MAIL_TOOLTIP_SUBJECT_LABEL", "Subject", msg.subject, innerW, 3)
    end

    local fmtMoney = ns.UI_FormatMoney
    if msg.money and msg.money > 0 and fmtMoney then
        y = y - AddFieldRow(card, "gold", y, MAIL_ICON_GOLD, "MAIL_TOOLTIP_GOLD_LABEL", "Gold",
            fmtMoney(msg.money, 12, true), innerW, 1)
    end
    if msg.cod and msg.cod > 0 and fmtMoney then
        y = y - AddFieldRow(card, "cod", y, MAIL_ICON_COD, "MAIL_TOOLTIP_CURRENCY_LABEL", "Currency",
            fmtMoney(msg.cod, 12, true), innerW, 1)
    end

    local items = msg.items
    if items and #items > 0 then
        y = y - AddLabelOnlyRow(card, "items", y, MAIL_ICON_ITEMS, "MAIL_TOOLTIP_ITEMS", "Items", innerW)
        y = y - LAYOUT.ITEM_GRID_LABEL_GAP

        local listHost = card._wnListHost
        if not listHost then
            listHost = AcquireContainer(card, innerW, 1, false)
            card._wnListHost = listHost
        end
        if listHost then
            listHost:SetWidth(innerW)
            listHost:ClearAllPoints()
            listHost:SetPoint("TOPLEFT", card, "TOPLEFT", LAYOUT.CARD_PAD, y)
            listHost:Show()
            local listH = PaintItemGrid(listHost, items, innerW)
            listHost:SetHeight(listH)
            y = y - listH
        end
    end

    y = y - LAYOUT.CARD_PAD
    local cardH = -y
    card:SetHeight(cardH)
    return cardH + LAYOUT.CARD_GAP
end

local function ResolveScrollChildWidth(contentFrame)
    -- Match the scroll viewport exactly (content frame minus pads and scrollbar lane); a
    -- CONTENT_W floor would overhang the viewport when the window is clamped to a small screen.
    local cfW = contentFrame and contentFrame:GetWidth()
    if cfW and cfW > 0 then
        return max(1, floor(cfW - (LAYOUT.PAD * 2) - SCROLLBAR_LANE + 0.5))
    end
    return LAYOUT.CONTENT_W
end

--[[
    One persistent shell, built once and re-shown (same pattern as CharacterSystemsPopup's Shell).

    A non-persistent external window builds a whole new dialog (header, overlay, content) on every
    open and parks the old one in the recycle bin; frames are never freed, so every open -- and every
    mail update while it was open -- leaked the whole popup with all its cards. The shell keeps its
    subtitle, footer, scroll frame and card pool; each open repaints them. A theme change rebuilds
    the shell once, because its chrome, cards and item wells were coloured at build time.
]]
-- One persistent shell per window name: ns.UI_AcquirePersistentWindow (WindowFactory.lua).
local Shell = {}
function Shell.Acquire(config) return ns.UI_AcquirePersistentWindow(config) end

--- Subtitle, scroll frame + bar column and the scroll child: built once per shell.
--- The footer and the right subtitle are made on first need (BuildMailContent's caller).
local function BuildMailContent(s)
    local contentFrame = s.content

    local subtitleLeft = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    subtitleLeft:SetHeight(LAYOUT.SUBTITLE_H)
    subtitleLeft:SetJustifyH("LEFT")
    subtitleLeft:SetJustifyV("MIDDLE")
    s.subtitleLeft = subtitleLeft

    local scrollBarColumn = Factory.CreateBareScrollBarColumn and Factory:CreateBareScrollBarColumn(contentFrame, SCROLLBAR_COL_W)
        or Factory:CreateScrollBarColumn(contentFrame, SCROLLBAR_COL_W, 0, 0)
    local scroll = Factory:CreateScrollFrame(contentFrame, "UIPanelScrollFrameTemplate", true)
    if not scroll or not scrollBarColumn then return false end
    s.scroll, s.scrollBarColumn = scroll, scrollBarColumn

    if scroll.SetClipsChildren then
        scroll:SetClipsChildren(true)
    end
    if ns.UI_EnableStandardScrollWheel then
        ns.UI_EnableStandardScrollWheel(scroll)
    end

    local cardW = ResolveScrollChildWidth(contentFrame)
    local scrollChild = AcquireContainer(scroll, cardW, 1, false)
    if not scrollChild then return false end
    scrollChild:SetWidth(cardW)
    scrollChild:SetHeight(1)
    scroll:SetScrollChild(scrollChild)
    if scrollChild.EnableMouseWheel then
        scrollChild:EnableMouseWheel(true)
    end
    s.scrollChild, s.cardW = scrollChild, cardW
    s.built = true
    return true
end

function WarbandNexus:ShowMailDetailsPopup(char)
    if not char then return end
    if not Factory or not Factory.CreateContainer or not Factory.CreateScrollFrame then return end

    local MailSnapshot = ns.MailSnapshot
    if not MailSnapshot or not MailSnapshot.CharHasPendingMail(char) then return end

    -- Close (not Hide): runs the shell's close path (overlay, WindowManager); the shell is reused below.
    local existing = _G["WarbandNexus_MailDetailsPopup"]
    if existing and existing.Close then
        existing.Close()
    elseif existing and existing.Hide then
        existing:Hide()
    end

    local snap = char.mailSnapshot
    if snap and MailSnapshot.NormalizeMailSnapshot then
        MailSnapshot.NormalizeMailSnapshot(snap)
    end
    local messages = snap and snap.messages
    if not messages or #messages == 0 then return end

    PrefetchMailSnapshotItems(messages)

    local printedName = (ns.Utilities and ns.Utilities.GetCharacterDisplayName
        and ns.Utilities:GetCharacterDisplayName(char)) or char.name
    local nameRich = (ns.UI_FormatClassColoredName and ns.UI_FormatClassColoredName(printedName, char.classFile))
        or (char.name or L("UNKNOWN", "Unknown"))
    local totalGold = (MailSnapshot.SumMailSnapshotGold and MailSnapshot.SumMailSnapshotGold(messages)) or 0
    local fmtMoney = ns.UI_FormatMoney
    local totalGoldText
    if fmtMoney then
        totalGoldText = format(L("MAIL_DETAILS_TOTAL_GOLD", "Total: %s"), fmtMoney(totalGold, 12, true))
    end

    local s, fresh = Shell.Acquire({
        name = "MailDetailsPopup",
        title = L("MAIL_DETAILS_TITLE", "Mail Details"),
        icon = ns.UI_GetIconFile("mail"),
        width = ResolvePopupWidth(),
        height = POPUP_H,
        preventDuplicates = false,
    })
    if not s then return end
    if fresh then BuildMailContent(s) end
    if not s.built then return end
    local dialog, contentFrame = s.dialog, s.content

    -- Subtitle: the right half (total gold) exists only when there is a total to show; without it
    -- the left half spans the row. Re-anchored every paint: the last open may have had the other one.
    local subtitleLeft = s.subtitleLeft
    subtitleLeft:ClearAllPoints()
    subtitleLeft:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", LAYOUT.PAD, -LAYOUT.SCROLL_TOP_GAP)
    subtitleLeft:SetText(nameRich)

    local subtitleRight = s.subtitleRight
    if totalGoldText then
        if not subtitleRight then
            subtitleRight = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
            subtitleRight:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", -(LAYOUT.PAD + SCROLLBAR_LANE), -LAYOUT.SCROLL_TOP_GAP)
            subtitleRight:SetPoint("TOPLEFT", subtitleLeft, "TOPRIGHT", LAYOUT.TEXT_GAP, 0)
            subtitleRight:SetHeight(LAYOUT.SUBTITLE_H)
            subtitleRight:SetJustifyH("RIGHT")
            subtitleRight:SetJustifyV("MIDDLE")
            s.subtitleRight = subtitleRight
        end
        local gr, gg, gb = GoldRGB()
        subtitleRight:SetTextColor(gr, gg, gb, 1)
        subtitleRight:SetText(totalGoldText)
        subtitleRight:Show()
    else
        if subtitleRight then subtitleRight:Hide() end
        subtitleLeft:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", -(LAYOUT.PAD + SCROLLBAR_LANE), -LAYOUT.SCROLL_TOP_GAP)
    end

    local scrollTop = LAYOUT.SUBTITLE_H + LAYOUT.SCROLL_TOP_GAP + LAYOUT.SUBTITLE_SCROLL_GAP
    local scrollGap = ScrollContentGap()

    local footerReserved = 0
    local footerFs = s.footerFs
    local footerParts = {}
    if snap.count and snap.count > #messages then
        footerParts[#footerParts + 1] = format(
            L("MAIL_TOOLTIP_MORE", "... and %d more message(s)."),
            snap.count - #messages)
    end
    if snap.scannedAt and snap.scannedAt > 0 then
        footerParts[#footerParts + 1] = L("MAIL_TOOLTIP_SCANNED", "Snapshot from the last time this character was played.")
    end
    if #footerParts > 0 then
        footerReserved = LAYOUT.FOOTER_H + LAYOUT.FOOTER_GAP
        if not footerFs then
            footerFs = FontManager:CreateFontString(contentFrame, "small", "OVERLAY")
            footerFs:SetPoint("BOTTOMLEFT", contentFrame, "BOTTOMLEFT", LAYOUT.PAD, LAYOUT.FOOTER_GAP)
            footerFs:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", -(LAYOUT.PAD + SCROLLBAR_LANE), LAYOUT.FOOTER_GAP)
            footerFs:SetHeight(LAYOUT.FOOTER_H)
            footerFs:SetJustifyH("CENTER")
            footerFs:SetJustifyV("MIDDLE")
            SetRole(footerFs, "Dim")
            footerFs:SetWordWrap(true)
            footerFs:SetMaxLines(3)
            s.footerFs = footerFs
        end
        footerFs:SetText(table.concat(footerParts, "\n"))
        footerFs:Show()
    elseif footerFs then
        footerFs:Hide()
    end

    local scrollBottom = footerReserved > 0 and footerReserved or LAYOUT.PAD

    -- The bottom inset follows the footer, so the viewport is re-anchored and re-wired every paint.
    local scroll, scrollBarColumn = s.scroll, s.scrollBarColumn
    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", LAYOUT.PAD, -scrollTop)
    scroll:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", -(LAYOUT.PAD + SCROLLBAR_LANE), scrollBottom)
    -- Dynamic lane: the column keeps its space only while the messages overflow. Without this
    -- the dialog leaves an empty strip down its right edge whenever they fit.
    if Factory.WireScrollLaneWithInsets then
        Factory:WireScrollLaneWithInsets(scroll, contentFrame, scrollBarColumn, {
            left = LAYOUT.PAD, top = scrollTop, right = LAYOUT.PAD,
            bottom = scrollBottom, gap = scrollGap,
        })
    elseif fresh and Factory.EnsureScrollBarColumnSync then
        Factory:EnsureScrollBarColumnSync(scroll, scrollBarColumn, { width = SCROLLBAR_COL_W, gap = scrollGap })
    elseif fresh and Factory.SyncScrollBarColumnToViewport then
        Factory:SyncScrollBarColumnToViewport(scroll, scrollBarColumn, { width = SCROLLBAR_COL_W, gap = scrollGap })
    elseif fresh and scroll.ScrollBar and Factory.PositionScrollBarInContainer then
        Factory:PositionScrollBarInContainer(scroll.ScrollBar, scrollBarColumn, 0)
    end

    -- Fixed viewport border framing the scroll area (and its scrollbar lane). Parented to
    -- contentFrame -- NOT the scroll child -- so it stays put while the messages scroll inside it.
    if ApplyVisuals then
        local vpBorder = contentFrame._wnMailViewportBorder
        if not vpBorder then
            vpBorder = CreateFrame("Frame", nil, contentFrame)
            contentFrame._wnMailViewportBorder = vpBorder
        end
        vpBorder:ClearAllPoints()
        vpBorder:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", LAYOUT.PAD - 3, -(scrollTop - 3))
        vpBorder:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", -(LAYOUT.PAD - 3), scrollBottom - 3)
        vpBorder:SetFrameLevel((scroll:GetFrameLevel() or 0) + 6)
        if vpBorder.EnableMouse then vpBorder:EnableMouse(false) end
        ApplyVisuals(vpBorder, { 0, 0, 0, 0 }, ItemCardBorder())
        vpBorder:Show()
    end

    local cardW = s.cardW
    local scrollChild = s.scrollChild
    scroll:SetVerticalScroll(0)

    local y = 0
    local scannedAt = snap and snap.scannedAt
    for mi = 1, #messages do
        local cardH = BuildMessageCard(scrollChild, messages[mi], mi, cardW, y, scannedAt)
        y = y - cardH
    end
    -- Cards a longer inbox painted last time.
    local cards = scrollChild._wnCards
    if cards then
        for i = #messages + 1, #cards do cards[i]:Hide() end
    end
    scrollChild:SetHeight(max(1, -y))

    if Factory.UpdateScrollBarVisibility then
        Factory:UpdateScrollBarVisibility(scroll)
    end

    dialog._wnMailChar = char
    dialog:Show()
end

ns.UI_ShowMailDetailsPopup = function(char)
    if WarbandNexus and WarbandNexus.ShowMailDetailsPopup then
        WarbandNexus:ShowMailDetailsPopup(char)
    end
end

local MailPopupMsgListeners = {}
local E = ns.Constants and ns.Constants.EVENTS
if WarbandNexus and WarbandNexus.RegisterMessage and E and E.CHARACTER_UPDATED then
    WarbandNexus.RegisterMessage(MailPopupMsgListeners, E.CHARACTER_UPDATED, function(_, payload)
        if not payload or payload.dataType ~= "mail" then return end
        local dialog = _G["WarbandNexus_MailDetailsPopup"]
        if not dialog or not dialog.IsShown or not dialog:IsShown() then return end
        local activeChar = dialog._wnMailChar
        if not activeChar then return end

        local MailSnapshot = ns.MailSnapshot
        if not MailSnapshot or not MailSnapshot.CharHasPendingMail(activeChar) then
            if dialog.Close then dialog.Close() else dialog:Hide() end
            return
        end

        if WarbandNexus.ShowMailDetailsPopup then
            WarbandNexus:ShowMailDetailsPopup(activeChar)
        end
    end)
end
