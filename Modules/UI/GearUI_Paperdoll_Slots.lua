--[[
    Warband Nexus - Gear paperdoll slot button factory.
    Split from GearUI_Paperdoll.lua (ops-040).
    Loaded after Modules/UI/GearUI_Paperdoll.lua (deps bound on ns.GearUI_Paperdoll._slotDeps).
]]

local _, ns = ...
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
ns.GearUI_Paperdoll = ns.GearUI_Paperdoll or {}

--- Bottom-row label metrics: the gap under the icon and the minimum label box, so a short name
--- like "Ranged" still centres on its slot instead of hugging one edge.
local BOTTOM_LABEL_GAP = 3
local SLOT_SIZE_FOR_LABEL = 64

local function D(name)
    local deps = ns.GearUI_Paperdoll._slotDeps
    assert(deps, "GearUI_Paperdoll_Slots: bind _slotDeps before load")
    local v = deps[name]
    assert(v ~= nil, "GearUI_Paperdoll_Slots: missing dep " .. tostring(name))
    return v
end



    local GearFact = D("GearFact")
    local SLOT_SIZE = D("SLOT_SIZE")
    local GFR = D("GFR")
    local FontManager = D("FontManager")
    local GearGetFrameContentInset = D("GearGetFrameContentInset")
    local EMPTY_SLOT_TEXTURE = D("EMPTY_SLOT_TEXTURE")
    local SLOT_FALLBACK_TEXTURE = D("SLOT_FALLBACK_TEXTURE")
    local COLORS = D("COLORS")
    local GearSlotRefreshUpgradeArrow = D("GearSlotRefreshUpgradeArrow")
    local GearSlotClearPaperdollOverlays = D("GearSlotClearPaperdollOverlays")
    local PlaceGearUpgradeLockTowardModel = D("PlaceGearUpgradeLockTowardModel")
    local STATUS_UPGRADE_ICON = D("STATUS_UPGRADE_ICON")
    local STATUS_ICON_INSET = D("STATUS_ICON_INSET")
    local GEAR_DEBUG_ALWAYS_SHOW_UPGRADE = D("GEAR_DEBUG_ALWAYS_SHOW_UPGRADE")
    local TRACK_TEXT_W = D("TRACK_TEXT_W")
    local TEXT_OFFSET_FROM_SLOT_CENTER = D("TEXT_OFFSET_FROM_SLOT_CENTER")
    local ShowTooltip = D("ShowTooltip")
    local HideTooltip = D("HideTooltip")
    local SLOT_BY_ID = D("SLOT_BY_ID")
    local tinsert = D("tinsert")
    local issecretvalue = D("issecretvalue")
    local format = D("format")
    local GearSlotHideLegacyIncreaseLabels = D("GearSlotHideLegacyIncreaseLabels")
    local SLOT_HALF = D("SLOT_HALF")
    local LocalizeUpgradeTrackName = D("LocalizeUpgradeTrackName")

--- Slot frame. Equipped item: 1px edge in its quality colour. Empty slot: theme fill, neutral edge and a
--- "?" glyph -- Blizzard's empty-slot silhouettes are dark-on-dark here and not on every client, so an
--- empty slot used to read as nothing at all. Blizzard-chrome mode keeps the plain cell.
function ns.GearUI_Paperdoll.ApplySlotFrame(btn, data)
    local bf = btn and btn.borderFrame
    if not bf or not bf.SetBackdrop then return end
    if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() then return end
    local hasItem = data and data.itemLink and not (issecretvalue and issecretvalue(data.itemLink)) and true or false
    local edge = (ns.UI_GetBorderThickness and ns.UI_GetBorderThickness(btn)) or 1
    if bf._wnSlotEdge ~= edge then
        bf:SetBackdrop({ edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = edge })
        bf._wnSlotEdge = edge
    end
    local q = hasItem and tonumber(data.quality) or nil
    local qc = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    if qc then
        bf:SetBackdropBorderColor(qc.r, qc.g, qc.b, 0.9)
    else
        local s = (ns.UI_GetBorderStrokeColor and ns.UI_GetBorderStrokeColor()) or { 0.35, 0.35, 0.38, 1 }
        bf:SetBackdropBorderColor(s[1], s[2], s[3], hasItem and 0.9 or 0.6)
    end
    bf:Show()

    local bg, glyph = btn._gearSlotBg, btn._gearEmptyGlyph
    if hasItem then
        if bg then bg:Hide() end
        if glyph then glyph:Hide() end
        return
    end
    if bg then
        local c = (ns.UI_GetControlChromeBackdrop and ns.UI_GetControlChromeBackdrop()) or COLORS.bgCard or { 0.12, 0.12, 0.15, 1 }
        bg:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
        bg:Show()
    end
    if not glyph then
        glyph = FontManager:CreateFontString(bf, "header", "OVERLAY")
        glyph:SetPoint("CENTER", btn, "CENTER", 0, 0)
        btn._gearEmptyGlyph = glyph
    end
    glyph:SetText("?")
    ns.UI_SetTextColorRole(glyph, "Muted")
    glyph:Show()
end

function ns.GearUI_Paperdoll.CreateSlotButton(parent, slotID, slotData, x, y, hasUpgradePath, statusText, textSide, isNotUpgradeable, textWidth, centerTextOnIcon, upgradeInfo, currencyAmounts, itemTooltipContext, charKey, isCurrentChar, inspectListHost)
    -- Slot is always the same size; space reserved even when the icon is hidden (empty texture)
    -- Buttons are kept per slotID on their (reused) paperdoll host; a repaint re-configures them in place.
    local slotCache = parent._wnGearSlotBtns
    if not slotCache then
        slotCache = {}
        parent._wnGearSlotBtns = slotCache
    end
    local btn = slotCache[slotID]
    local reused = btn ~= nil
    if reused then
        btn:ClearAllPoints()
        btn:Show()
    else
        btn = GearFact:CreateButton(parent, SLOT_SIZE, SLOT_SIZE, true)
        slotCache[slotID] = btn
    end
    btn:SetPoint("TOPLEFT", x, y)
    if btn.SetClipsChildren then btn:SetClipsChildren(false) end
    btn._slotID = slotID
    btn._slotDataRef = slotData
    btn._gearUpgradeInfo = upgradeInfo
    btn._gearCurrencyAmounts = currencyAmounts
    btn._gearIsCurrentChar = (isCurrentChar == true)
    btn._gearInspectSt = {
        hasEnchant = false,
        isMissingGem = false,
        isEnchantable = false,
        craftingQualityTier = nil,
        ready = false,
        socketSig = "",
        socketEntries = nil,
    }
    btn._needsDeferredInspect = false
    if slotData and not (issecretvalue and issecretvalue(slotData.itemLink)) and slotData.itemLink then
        btn._needsDeferredInspect = true
    end
    local inspectRoot = inspectListHost or parent
    if inspectRoot then
        inspectRoot._gearSlotInspectList = inspectRoot._gearSlotInspectList or {}
        tinsert(inspectRoot._gearSlotInspectList, btn)
    end

    local rimInset = GearGetFrameContentInset()
    local tex
    if reused then
        tex = btn.iconTex
        tex:SetVertexColor(1, 1, 1, 1)
        if btn._gearSlotBg then btn._gearSlotBg:Hide() end
        -- Previous item's enchant / gem / socket overlays; the deferred inspect repaints them.
        GearSlotClearPaperdollOverlays(btn)
    else
        -- Plain icon cell (no rim / dark fill — both Modern and Classic)
        local borderFrame = CreateFrame("Frame", nil, btn, "BackdropTemplate")
        borderFrame:SetAllPoints()
        if ns.GearUI_Chrome and ns.GearUI_Chrome.ApplyGearSlotPlainChrome then
            ns.GearUI_Chrome.ApplyGearSlotPlainChrome(btn, borderFrame, nil)
        else
            borderFrame:Hide()
        end
        btn.borderFrame = borderFrame

        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:Hide()
        btn._gearSlotBg = bg

        -- Item / empty slot texture
        tex = btn:CreateTexture(nil, "ARTWORK")
        tex:SetPoint("TOPLEFT", btn, "TOPLEFT", rimInset, -rimInset)
        tex:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -rimInset, rimInset)
        btn.iconTex = tex

        -- ilvl label (bottom-right overlay); FontManager applies font before Populate() SetText
        btn.ilvlLabel = FontManager:CreateFontString(btn, GFR("gearSlotIlvl"), "OVERLAY")
        if btn.ilvlLabel then
            btn.ilvlLabel:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -rimInset, rimInset)
            btn.ilvlLabel:SetJustifyH("RIGHT")
            if btn.ilvlLabel.SetDrawLayer then btn.ilvlLabel:SetDrawLayer("OVERLAY", 7) end
        end
    end

    -- Populate with item or empty slot art
    local function Populate(data)
        if data and data.itemLink then
            local icon = ns.GearUI_GetItemIconSafe(data.itemLink) or ns.GearUI_GetItemIconSafe(data.itemID)
            if (not icon or icon == 0 or icon == "") and isCurrentChar == true and btn._slotID
                and ItemLocation and ItemLocation.CreateFromEquipmentSlot and C_Item and C_Item.GetItemIcon then
                pcall(function()
                    local loc = ItemLocation:CreateFromEquipmentSlot(btn._slotID)
                    if loc and loc:IsValid() then
                        local ic = C_Item.GetItemIcon(loc)
                        if ic and ic ~= 0 and ic ~= "" then icon = ic end
                    end
                end)
            end
            if icon then
                tex:SetVertexColor(1, 1, 1, 1)
                tex:SetTexture(icon)
                tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            elseif not (issecretvalue and issecretvalue(data.itemLink)) then
                -- Item cache not warmed yet — avoid empty-slot art while link is valid.
                ns.UI_SetIcon(tex, "question")
            else
                tex:SetTexture(EMPTY_SLOT_TEXTURE[slotID] or SLOT_FALLBACK_TEXTURE)
                tex:SetTexCoord(0, 1, 0, 1)
            end

            -- ilvl label (only when slot has an item link and valid ilvl)
            if btn.ilvlLabel and data.itemLink and data.itemLevel and data.itemLevel > 0 then
                btn.ilvlLabel:SetText(tostring(math.floor(tonumber(data.itemLevel) or 0)))
                ns.UI_SetTextColorRole(btn.ilvlLabel, "Bright")
                if ns.UI_ApplyOverlayLabelShadow then
                    ns.UI_ApplyOverlayLabelShadow(btn.ilvlLabel)
                else
                    btn.ilvlLabel:SetShadowOffset(1, -1)
                    btn.ilvlLabel:SetShadowColor(0, 0, 0, 1)
                end
                btn.ilvlLabel:Show()
            elseif btn.ilvlLabel then
                btn.ilvlLabel:Hide()
            end
        else
            -- Empty slot: drawn by ApplySlotFrame (fill + edge + "?"), no Blizzard silhouette.
            tex:SetTexture(nil)
            if btn.ilvlLabel then btn.ilvlLabel:Hide() end
            GearSlotClearPaperdollOverlays(btn)
        end
        ns.GearUI_Paperdoll.ApplySlotFrame(btn, data)
    end

    Populate(slotData)

    local side = textSide or "right"
    btn._gearTextSide = side
    btn._gearTextWidth = textWidth
    local upgradeArrow = nil

    local isBottomLeft  = (side == "bottom" or side == "bottom_left")
    local isBottomRight = (side == "bottom_right")

    -- Center line: text center, icon center, and slot center on the same horizontal line (left/right/bottom)
    local upSlot = upgradeInfo and upgradeInfo[slotID]
    local isCraftedSlot = upSlot and upSlot.isCrafted
    local arrowDisplay = (upSlot and ns.GearUI_GetUpgradeArrowDisplay)
        and ns.GearUI_GetUpgradeArrowDisplay(upSlot, currencyAmounts) or nil
    if upSlot then upSlot.upgradeArrowDisplay = arrowDisplay end
    local statusUpgradeSz = STATUS_UPGRADE_ICON - 2 * STATUS_ICON_INSET
    --- Lock chip for maxed / not-upgradeable items. Also used by the in-place refresh: a slot built with an
    --- upgrade arrow that later maxes out had no lock texture to show.
    local function EnsureSlotLockIcon()
        local lockIcon = btn._gearLockIcon
        if not lockIcon then
            lockIcon = btn:CreateTexture(nil, "OVERLAY")
            btn._gearLockIcon = lockIcon
        end
        lockIcon:SetSize(statusUpgradeSz, statusUpgradeSz)
        if lockIcon.SetDrawLayer then lockIcon:SetDrawLayer("OVERLAY", 7) end
        PlaceGearUpgradeLockTowardModel(btn, btn.iconTex, side, nil, nil, nil, lockIcon)
        ns.UI_SetIcon(lockIcon, "lock", { alpha = 0.6 })  -- colored art: locked reads dimmed (alpha), never grey
        return lockIcon
    end
    --- Crafted mark on the item icon (same corner as the lock). Hidden while the upgrade / recraft chip or
    --- the lock occupies that corner: the recraft chip already carries the hammer.
    local function UpdateSlotCraftedBadge(isCrafted, hasItem)
        local chipShown = btn._gearUpgradeArrow and btn._gearUpgradeArrow:IsShown()
        local lockShown = btn._gearLockIcon and btn._gearLockIcon:IsShown()
        if isCrafted and hasItem and not chipShown and not lockShown then
            local badge = btn._gearCraftedBadge
            if not badge then
                badge = btn:CreateTexture(nil, "OVERLAY")
                btn._gearCraftedBadge = badge
            end
            if badge.SetDrawLayer then badge:SetDrawLayer("OVERLAY", 7) end
            PlaceGearUpgradeLockTowardModel(btn, btn.iconTex, side, nil, nil, nil, badge)
            ns.UI_SetIcon(badge, "crafting_order")
            badge:Show()
        elseif btn._gearCraftedBadge then
            btn._gearCraftedBadge:Hide()
        end
    end
    local wantDebugUpgrade = GEAR_DEBUG_ALWAYS_SHOW_UPGRADE == true and slotData and slotData.itemLink
        and not (issecretvalue and issecretvalue(slotData.itemLink))
    -- Always reserve an arrow texture when the slot has an item (unless lock-only), so a late upgradeInfo refresh can still show/hide in _gearApplySlotVisual.
    local hasItemNow = slotData and slotData.itemLink and not (issecretvalue and issecretvalue(slotData.itemLink))
    local lockOnly = isNotUpgradeable and hasItemNow and not wantDebugUpgrade
    local showUpgradeChip = wantDebugUpgrade
        or (hasUpgradePath and arrowDisplay == "green" and hasItemNow and not isNotUpgradeable)
    local canAffordNext = (arrowDisplay == "green")
    if not lockOnly and hasItemNow then
        -- Reused slot: the chip textures already exist (GearSlotRefreshUpgradeArrow may also have made them).
        local upgradeBd = btn._gearUpgradeArrowBgBorder
        local upgradeBg = btn._gearUpgradeArrowBg
        upgradeArrow = btn._gearUpgradeArrow
        if not (upgradeBd and upgradeBg and upgradeArrow) then
            upgradeBd = btn:CreateTexture(nil, "OVERLAY")
            btn._gearUpgradeArrowBgBorder = upgradeBd
            upgradeBd:SetTexture("Interface\\BUTTONS\\WHITE8X8")
            upgradeBd:SetVertexColor(0.1, 0.78, 0.26, 0.95)
            if upgradeBd.SetDrawLayer then upgradeBd:SetDrawLayer("OVERLAY", 5) end
            if upgradeBd.SetFrameLevel and btn.GetFrameLevel then
                upgradeBd:SetFrameLevel((btn:GetFrameLevel() or 0) + 2)
            end

            upgradeBg = btn:CreateTexture(nil, "OVERLAY")
            btn._gearUpgradeArrowBg = upgradeBg
            upgradeBg:SetTexture("Interface\\BUTTONS\\WHITE8X8")
            upgradeBg:SetVertexColor(0, 0, 0, 0.88)
            if upgradeBg.SetDrawLayer then upgradeBg:SetDrawLayer("OVERLAY", 6) end
            if upgradeBg.SetFrameLevel and btn.GetFrameLevel then
                upgradeBg:SetFrameLevel((btn:GetFrameLevel() or 0) + 3)
            end

            upgradeArrow = btn:CreateTexture(nil, "OVERLAY")
            btn._gearUpgradeArrow = upgradeArrow
            if upgradeArrow.SetFrameLevel and btn.GetFrameLevel then
                upgradeArrow:SetFrameLevel((btn:GetFrameLevel() or 0) + 4)
            end
        end
        local useCraftedAtlas = isCraftedSlot and hasUpgradePath and canAffordNext
        btn._gearUpgradeArrowCraftedAtlas = (useCraftedAtlas == true)
        if useCraftedAtlas then
            ns.UI_SetIcon(upgradeArrow, "crafting_order")  -- colored art: UI_SetIcon applies a neutral vertex
        else
            ns.UI_SetIcon(upgradeArrow, "upgrade")
        end
        if upgradeArrow.SetDrawLayer then upgradeArrow:SetDrawLayer("OVERLAY", 7) end
        PlaceGearUpgradeLockTowardModel(btn, btn.iconTex, side, upgradeBd, upgradeBg, upgradeArrow, nil)
        if not showUpgradeChip then
            upgradeArrow:Hide()
            upgradeBg:Hide()
            upgradeBd:Hide()
        elseif reused then
            upgradeArrow:Show()
            upgradeBg:Show()
            upgradeBd:Show()
        end
    elseif lockOnly then
        EnsureSlotLockIcon()
    end
    if not lockOnly and btn._gearLockIcon then
        btn._gearLockIcon:Hide()
    end
    UpdateSlotCraftedBadge(isCraftedSlot == true, hasItemNow and true or false)

    -- Tooltip: item link + simplified upgrade info (custom tooltip service)
    local slotDef = SLOT_BY_ID and SLOT_BY_ID[slotID]

    -- Enchant/gem/socket scan deferred to next frame (see GearSlotApplyDeferredEnchantGemInspect).
    btn._gearLayoutCtx = { side = side, upgradeArrow = upgradeArrow, upgradeArrowBg = btn._gearUpgradeArrowBg, upgradeArrowBgBorder = btn._gearUpgradeArrowBgBorder }

    btn:SetScript("OnEnter", function(self)
        if slotData and slotData.itemLink then
            local snap = self._slotDataRef or slotData
            local up = upgradeInfo and upgradeInfo[slotID]
            if up and snap and ns.Gear_SyncUpgradeEntryFromSlot then
                up = ns.Gear_SyncUpgradeEntryFromSlot(up, snap) or up
                if upgradeInfo then upgradeInfo[slotID] = up end
            end
            if up and ns.GearUI_GetUpgradeArrowDisplay then
                up.upgradeArrowDisplay = ns.GearUI_GetUpgradeArrowDisplay(up, currencyAmounts)
                GearSlotRefreshUpgradeArrow(self, snap or slotData, (up and up.notUpgradeable) or false)
            end
            local additionalLines = {}
            local underTitleLines

            -- Stat / enchant / gem body comes from C_TooltipInfo.GetHyperlink in TooltipService (Blizzard lines + icons).
            -- Only append Warband-specific upgrade / recraft hints below.

            if up and up.isCrafted then
                additionalLines[#additionalLines + 1] = { type = "spacer", height = 6 }
                local tierLabel = LocalizeUpgradeTrackName(up.craftedTierName or "Crafted")
                if not up.canUpgrade then
                    additionalLines[#additionalLines + 1] = {
                        text = format((ns.L and ns.L["GEAR_CRAFTED_MAX_ILVL_LINE"]) or "%s (max ilvl %d)", tierLabel, up.currentIlvl or 0),
                        color = { 0.6, 0.6, 0.6 }
                    }
                else
                    local range = ns.GearUI_GetCraftedIlvlRange(up, currencyAmounts)
                    if range then
                        local bestName = LocalizeUpgradeTrackName(range.bestCrestName or "")
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_CRAFTED_RECAST_TO_LINE"]) or "Recraft to %s (ilvl %d)", bestName, range.maxIlvl),
                            color = { 0.4, 1, 0.4 }
                        }
                    else
                        additionalLines[#additionalLines + 1] = {
                            text = (ns.L and ns.L["GEAR_CRAFTED_NO_CRESTS"]) or "No crests available for recraft",
                            color = { 0.8, 0.5, 0.2 }
                        }
                    end
                end
            elseif up and up.canUpgrade then
                additionalLines[#additionalLines + 1] = { type = "spacer", height = 6 }
                if ns.GearUI_CanAffordImmediateNextStep then
                    up.canAffordNext = ns.GearUI_CanAffordImmediateNextStep(up, currencyAmounts)
                end
                local canPayNext = up.canAffordNext == true
                local crestNeed = (ns.GearUI_GetNextStepCrestNeed and ns.GearUI_GetNextStepCrestNeed(up)) or (up.crestCost or 20)
                local cid = up.currencyID or 0
                local haveCrests = (currencyAmounts and currencyAmounts[cid]) or 0
                local goldCopper = (ns.GearUI_GetGearCurrencyGoldCopper and ns.GearUI_GetGearCurrencyGoldCopper(currencyAmounts))
                    or ((currencyAmounts and currencyAmounts[0]) or 0) * 10000
                local goldNeed = up.moneyCost or ns.Gear_GetStepGoldCopper(up.trackName)
                local nextTier = (up.currUpgrade or 0) + 1
                local TRACK_ILVLS = ns.TRACK_ILVLS
                local nextIlvl = TRACK_ILVLS and TRACK_ILVLS[up.trackName] and TRACK_ILVLS[up.trackName][nextTier]
                local ilvlStr = nextIlvl and format(" (%d)", nextIlvl) or ""
                local function GetUpgradeCrestName(upObj)
                    if not upObj then return (ns.L and ns.L["GEAR_TT_DAWNCREST_WORD"]) or "Mistcrest" end
                    local cid = upObj.currencyID
                    if (not cid or cid == 0) and upObj.trackName and ns.TRACK_NAME_TO_CURRENCY_ID then
                        cid = ns.TRACK_NAME_TO_CURRENCY_ID[upObj.trackName]
                    end
                    if cid and cid > 0 then
                        if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
                            local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, cid)
                            if ok and info and not (issecretvalue and issecretvalue(info.name)) and info.name and info.name ~= "" then
                                return info.name
                            end
                        end
                        local Constants = ns.Constants
                        if Constants and Constants.CREST_UI and Constants.CREST_UI.DISPLAY_NAMES and Constants.CREST_UI.DISPLAY_NAMES[cid] then
                            return Constants.CREST_UI.DISPLAY_NAMES[cid]
                        end
                    end
                    return (ns.L and ns.L["GEAR_TT_DAWNCREST_WORD"]) or "Mistcrest"
                end

                if canPayNext then
                    additionalLines[#additionalLines + 1] = {
                        text = format((ns.L and ns.L["GEAR_UPGRADE_AVAILABLE_FORMAT"]) or "Available upgrade to %s %d/%d%s", LocalizeUpgradeTrackName(up.trackName or ""), nextTier, up.maxUpgrade or 0, ilvlStr),
                        color = { 0.4, 1, 0.4 }
                    }
                    if crestNeed > 0 then
                        local crestWord = GetUpgradeCrestName(up)
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_TT_NEXT_STEP_CRESTS"]) or "Next step: %d %s.", crestNeed, crestWord),
                            color = { 0.6, 0.9, 0.6 }
                        }
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_SLOT_CURRENCY_HAVE_NEED"]) or "%d/%d", haveCrests, crestNeed),
                            color = { 0.55, 0.95, 0.55 }
                        }
                        if up.nextUpgradeIsDiscounted then
                            additionalLines[#additionalLines + 1] = {
                                text = (ns.L and ns.L["GEAR_TT_DISCOUNTED_UPGRADE"]) or "Discounted crest cost (high watermark)",
                                color = { 0.55, 0.82, 1 }
                            }
                        end
                    elseif ns.GearUI_IsNextStepGoldOnlyUpgrade and ns.GearUI_IsNextStepGoldOnlyUpgrade(up) then
                        additionalLines[#additionalLines + 1] = {
                            text = (ns.L and ns.L["GEAR_CRESTS_GOLD_ONLY"]) or "Crests needed: 0 (gold only — previously reached)",
                            color = { 1, 0.85, 0.4 }
                        }
                    end
                else
                    if crestNeed > 0 then
                        local crestWord = GetUpgradeCrestName(up)
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_TT_NEXT_STEP_CRESTS"]) or "Next step: %d %s.", crestNeed, crestWord),
                            color = { 0.85, 0.85, 0.85 }
                        }
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_NEED_MORE_CRESTS_FORMAT"]) or "%s %d/%d - need more crests", LocalizeUpgradeTrackName(up.trackName or ""), haveCrests, crestNeed),
                            color = { 1, 0.55, 0.25 }
                        }
                        if up.nextUpgradeIsDiscounted then
                            additionalLines[#additionalLines + 1] = {
                                text = (ns.L and ns.L["GEAR_TT_DISCOUNTED_UPGRADE"]) or "Discounted crest cost (high watermark)",
                                color = { 0.55, 0.82, 1 }
                            }
                        end
                    elseif goldNeed and goldCopper < goldNeed then
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_TT_NEXT_STEP_GOLD_ONLY"]) or "Next step: gold only (you already reached this item level on this slot)."),
                            color = { 1, 0.85, 0.4 }
                        }
                        additionalLines[#additionalLines + 1] = {
                            text = format("Gold %d / %d", math.floor(goldCopper / 10000), math.floor(goldNeed / 10000)),
                            color = { 1, 0.55, 0.25 }
                        }
                    else
                        additionalLines[#additionalLines + 1] = {
                            text = format((ns.L and ns.L["GEAR_NEED_MORE_CRESTS_FORMAT"]) or "%s %d/%d - need more crests", LocalizeUpgradeTrackName(up.trackName or ""), haveCrests, crestNeed),
                            color = { 1, 0.55, 0.25 }
                        }
                    end
                end

            end


            if #additionalLines == 0 then
                additionalLines = nil
            end

            if ShowTooltip then
                ShowTooltip(self, {
                    type = "item",
                    itemID = slotData.itemID,
                    itemLink = slotData.itemLink,
                    additionalLines = additionalLines,
                    underTitleLines = underTitleLines,
                    itemTooltipContext = itemTooltipContext,
                })
            elseif ns.TooltipService then
                ns.TooltipService:Show(self, {
                    type = "item",
                    itemID = slotData.itemID,
                    itemLink = slotData.itemLink,
                    additionalLines = additionalLines,
                    underTitleLines = underTitleLines,
                    itemTooltipContext = itemTooltipContext,
                })
            end
        else
            local title = (slotDef and slotDef.label) or "Empty"
            if ShowTooltip then
                ShowTooltip(self, {
                    type = "custom",
                    title = title,
                    lines = {
                        { text = (ns.L and ns.L["GEAR_NO_ITEM_EQUIPPED"]) or "No item equipped in this slot.", color = { 0.65, 0.65, 0.7 } },
                    },
                })
            elseif ns.TooltipService then
                ns.TooltipService:Show(self, {
                    type = "custom",
                    title = title,
                    lines = {
                        { text = (ns.L and ns.L["GEAR_NO_ITEM_EQUIPPED"]) or "No item equipped in this slot.", color = { 0.65, 0.65, 0.7 } },
                    },
                })
            end
        end
    end)
    btn:SetScript("OnLeave", function()
        if HideTooltip then
            HideTooltip()
        elseif ns.TooltipService then
            ns.TooltipService:Hide()
        end
    end)

    -- Highlight
    if not reused then
        local hi = btn:CreateTexture(nil, "HIGHLIGHT")
        hi:SetAllPoints()
        local hiA = (ns.UI_IsLightMode and ns.UI_IsLightMode()) and 0.08 or 0.12
        hi:SetColorTexture(1, 1, 1, hiA)
    end

    -- Slot name (Head, Trinket 1, Main Hand etc.) — above the Veteran/Champion text
    local slotDef = SLOT_BY_ID and SLOT_BY_ID[slotID]
    local slotName = (slotDef and slotDef.label) and slotDef.label or ""
    -- Labels: API slot 11 = first finger, 12 = second (matches default Character frame top-to-bottom).
    if slotID == 11 then slotName = (ns.L and ns.L["GEAR_SLOT_RING1"]) or "Ring 1"
    elseif slotID == 12 then slotName = (ns.L and ns.L["GEAR_SLOT_RING2"]) or "Ring 2"
    elseif slotID == 13 then slotName = (ns.L and ns.L["GEAR_SLOT_TRINKET1"]) or "Trinket 1"
    elseif slotID == 14 then slotName = (ns.L and ns.L["GEAR_SLOT_TRINKET2"]) or "Trinket 2"
    end
    local slotNameLabel = btn._gearSlotNameLabel
    if slotNameLabel then
        -- Width/anchors depend on whether a track line sits under the name this paint.
        slotNameLabel:ClearAllPoints()
        slotNameLabel:SetWidth(0)
    elseif slotName ~= "" then
        slotNameLabel = FontManager:CreateFontString(parent, GFR("gearSlotName"), "OVERLAY")
        btn._gearSlotNameLabel = slotNameLabel
        local slotHex = (ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Bright")) or HEX.bright
        slotNameLabel:SetText(slotHex .. slotName .. "|r")
        slotNameLabel:SetNonSpaceWrap(false)
        if slotNameLabel.SetWordWrap then slotNameLabel:SetWordWrap(false) end
    end

    local trackText = (statusText and statusText ~= "") and statusText or nil
    local trackLabel = nil
    local w = textWidth or TRACK_TEXT_W
    local currentTextOffset = TEXT_OFFSET_FROM_SLOT_CENTER

    if trackText and side ~= "top" then
        trackLabel = btn._gearTrackLabel
        if not trackLabel then
            trackLabel = FontManager:CreateFontString(parent, GFR("gearTrackLabel"), "OVERLAY")
            btn._gearTrackLabel = trackLabel
        end
        trackLabel:SetText(trackText)
        trackLabel:SetNonSpaceWrap(false)
        if trackLabel.SetWordWrap then trackLabel:SetWordWrap(false) end
        trackLabel:SetWidth(w)

        if side == "left" or side == "right" or isBottomLeft or isBottomRight then
            local textCenterX
            if side == "left" or isBottomLeft then
                textCenterX = -currentTextOffset
            else
                textCenterX = currentTextOffset
            end
            local blockCenterOffset = 8
            trackLabel:ClearAllPoints()
            trackLabel:SetWidth(textWidth or TRACK_TEXT_W)
            trackLabel:SetPoint("CENTER", btn, "CENTER", textCenterX, -blockCenterOffset)

            if side == "left" or isBottomLeft then
                trackLabel:SetJustifyH("RIGHT")
            elseif side == "right" or isBottomRight then
                trackLabel:SetJustifyH("LEFT")
            else
                trackLabel:SetJustifyH("CENTER")
            end

            if slotNameLabel then
                slotNameLabel:ClearAllPoints()
                slotNameLabel:SetPoint("BOTTOM", trackLabel, "TOP", 0, 2)
                if side == "left" or isBottomLeft then
                    slotNameLabel:SetPoint("RIGHT", trackLabel, "RIGHT", 0, 0)
                    slotNameLabel:SetJustifyH("RIGHT")
                elseif side == "right" or isBottomRight then
                    slotNameLabel:SetPoint("LEFT", trackLabel, "LEFT", 0, 0)
                    slotNameLabel:SetJustifyH("LEFT")
                else
                    slotNameLabel:SetPoint("CENTER", trackLabel, "CENTER", 0, 0)
                    slotNameLabel:SetJustifyH("CENTER")
                end
            end
        end
    elseif slotNameLabel then
        if side == "left" then
            slotNameLabel:SetPoint("CENTER", btn, "CENTER", -currentTextOffset, 0)
            slotNameLabel:SetWidth(TRACK_TEXT_W)
            slotNameLabel:SetJustifyH("RIGHT")
        elseif side == "right" then
            slotNameLabel:SetPoint("CENTER", btn, "CENTER", currentTextOffset, 0)
            slotNameLabel:SetWidth(TRACK_TEXT_W)
            slotNameLabel:SetJustifyH("LEFT")
        else
            -- Bottom row: the label sits UNDER its slot, centred. Beside-the-slot placement only
            -- reads with two slots facing away from each other; WoW Forever adds a third (ranged)
            -- and an empty one then leaves its label floating next to nothing.
            slotNameLabel:SetPoint("TOP", btn, "BOTTOM", 0, -BOTTOM_LABEL_GAP)
            slotNameLabel:SetWidth(math.max(SLOT_SIZE_FOR_LABEL, textWidth or 0))
            slotNameLabel:SetJustifyH("CENTER")
        end
    end

    function btn._gearApplySlotVisual(self, slotData, canUpgrade, trackStatusText, notUpgradeable)
        local prev = self._slotDataRef
        local prevLink = prev and prev.itemLink
        local newLink = slotData and slotData.itemLink
        local function linkEmpty(l)
            return not l or (issecretvalue and issecretvalue(l)) or l == ""
        end
        local linkUnchanged = linkEmpty(newLink) == linkEmpty(prevLink)
            and (linkEmpty(newLink) or newLink == prevLink)

        self._slotDataRef = slotData
        self._needsDeferredInspect = false
        if slotData and not (issecretvalue and issecretvalue(slotData.itemLink)) and slotData.itemLink then
            local st = self._gearInspectSt
            if not linkUnchanged or not st or not st.ready then
                self._needsDeferredInspect = true
            end
        end
        if not linkUnchanged then
            if self._gearInspectSt then
                self._gearInspectSt.ready = false
                self._gearInspectSt.socketSig = ""
                self._gearInspectSt.socketEntries = nil
            end
            GearSlotClearPaperdollOverlays(self)
        end
        Populate(slotData)
        if self._gearTrackLabel then
            local t = (type(trackStatusText) == "string" and trackStatusText ~= "") and trackStatusText or ""
            if t == "" then
                self._gearTrackLabel:Hide()
            else
                self._gearTrackLabel:SetText(t)
                self._gearTrackLabel:Show()
            end
        end
        GearSlotRefreshUpgradeArrow(self, slotData, notUpgradeable, canUpgrade)
        GearSlotHideLegacyIncreaseLabels(self)
        if notUpgradeable and slotData and slotData.itemLink then
            EnsureSlotLockIcon():Show()
        elseif self._gearLockIcon then
            self._gearLockIcon:Hide()
        end
        local upNow = self._gearUpgradeInfo and self._gearUpgradeInfo[slotID]
        UpdateSlotCraftedBadge(upNow and upNow.isCrafted == true,
            slotData and slotData.itemLink and not (issecretvalue and issecretvalue(slotData.itemLink)) and true or false)
        self._gearLastCanAffordNext = canUpgrade == true
    end

    local upInit = upgradeInfo and upgradeInfo[slotID]
    local initArrow = (upInit and ns.GearUI_GetUpgradeArrowDisplay)
        and ns.GearUI_GetUpgradeArrowDisplay(upInit, currencyAmounts) or nil
    if upInit then upInit.upgradeArrowDisplay = initArrow end
    local canAffordInit = initArrow == "green"
    local trackTextInit = (statusText and statusText ~= "") and statusText or nil
    btn:_gearApplySlotVisual(slotData, canAffordInit, trackTextInit, isNotUpgradeable)

    return btn
end
assert(ns.GearUI_Paperdoll.CreateSlotButton, "GearUI_Paperdoll_Slots: CreateSlotButton export missing")
