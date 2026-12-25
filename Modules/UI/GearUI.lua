--[[
    Warband Nexus - Gear Management Tab
    Paperdoll with Midnight Dawncrests and upgrade analysis.

    Layout:
    ┌────────────────────────────────────────────────────────────────────────────┐
    │ [Header: Title / subtitle (left)                    Character ▼ (right)]    │
    ├──────────────────────────────┬─────────────────────────────────────────────┤
    │ Paperdoll (slots + model)    │ Gear upgrade recommendations (scroll table) │
    └──────────────────────────────┴─────────────────────────────────────────────┘
]]

local _, ns = ...
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local WarbandNexus, FontManager = ns.WarbandNexus, ns.FontManager

--- Tek merkez: Modules/FontManager.lua → FONT_ROLE
local function GFR(roleKey)
    return FontManager:GetFontRole(roleKey)
end

-- Services / helpers
local COLORS              = ns.UI_COLORS
local CreateCard          = ns.UI_CreateCard
local ApplyVisuals        = ns.UI_ApplyVisuals
local GetQualityHex       = ns.UI_GetQualityHex
local CreateThemedButton  = ns.UI_CreateThemedButton
local FormatGold          = ns.UI_FormatGold
local FormatNumber        = ns.UI_FormatNumber
local CreateHeaderIcon    = ns.UI_CreateHeaderIcon
local ShowTooltip         = ns.UI_ShowTooltip
local HideTooltip         = ns.UI_HideTooltip
local ApplyProfessionCraftingQualityAtlasToTexture = ns.UI_ApplyProfessionCraftingQualityAtlasToTexture
local GetEnchantmentCraftingQualityTierFromItemLink = ns.UI_GetEnchantmentCraftingQualityTierFromItemLink

-- Slot definitions from GearService
local GEAR_SLOTS         = ns.GEAR_SLOTS
local SLOT_BY_ID         = ns.SLOT_BY_ID
local EQUIP_LOC_TO_SLOTS = ns.EQUIP_LOC_TO_SLOTS

local format = string.format
local tinsert = table.insert
local wipe = wipe
local debugprofilestop = debugprofilestop

--[[ WN_FACTORY: `WarbandNexus.toc` loads SharedWidgets.lua before GearUI.lua; `ns.UI.Factory` is mandatory at runtime.
     Remaining raw `CreateFrame` (BackdropTemplate / UIPanel / wow widget types — not plain layout shells):
     • EnsureGearContentVeil — HIGH-strata opaque loading blocker + spinner over scrollChild.
     • CreateSlotButton `borderFrame` — dynamic quality-colored slot rim (`SetBackdropBorderColor`).
     • paperChrome, storagePanel — paper-band / recommendation card tinted shells.
     • `_gearPaperdollCenterPlaceholder` — deferred layout chrome on card when doll paints next frame.
     • `CreateFrame(widgetType, …)` — DressUpModel / PlayerModel (dynamic subtype).
     • Character selector trigger, Hide-filter opener, dropdown `menu`, hide-threshold popup `row` — custom combobox/popup chrome.
     • Fullscreen dismiss layers on UIParent — transparent hit targets (see also `GearFact:CreateButton` where used).]]
local GearFact = ns.UI.Factory

--- Minimum time the gear-tab loading veil stays visible (defer/yield can finish in one frame).
local GEAR_CONTENT_VEIL_MIN_DISPLAY_SEC = 0.5
--- Minimum time "Scanning storage…" stays up before swapping to rows/empty (avoids sub-500ms flicker).
local GEAR_STORAGE_SCANNING_MIN_DISPLAY_SEC = 0.5
--- Yielded storage scan timing (must be above TryStartPendingGearStorageScan — Lua locals are not hoisted).
local GEAR_STORAGE_SCAN_START_DELAY_SEC = 0.035
local GEAR_STORAGE_APPLY_UI_DELAY_SEC = 0.02
ns.GEAR_STORAGE_SCAN_START_DELAY_SEC = GEAR_STORAGE_SCAN_START_DELAY_SEC

--- Locale helper (defined before first use; GetLocalizedText is declared later in this file).
local function GearTabL(key, fallback)
    local v = ns.L and ns.L[key]
    if type(v) == "string" and v ~= "" and v ~= key then
        return v
    end
    return fallback
end

--- Paperdoll / portrait textures: aligns with `MAIN_SHELL.FRAME_CONTENT_INSET`.
local function GearGetFrameContentInset()
    local ms = ns.UI_LAYOUT and ns.UI_LAYOUT.MAIN_SHELL or {}
    return ms.FRAME_CONTENT_INSET or 2
end

--- Visible height of the results scroll viewport (scrollChild is often 1px tall during PopulateContent teardown).
---@return number
local function GearResultsViewportHeight(mf)
    local scroll = mf and mf.scroll
    if not scroll then return 480 end
    local h = scroll:GetHeight() or 0
    if h < 2 and mf.fixedHeader and scroll then
        local fhBot = mf.fixedHeader:GetBottom()
        local sb = scroll:GetBottom()
        if fhBot and sb and fhBot > sb then
            h = fhBot - sb
        end
    end
    return math.max(h, 400)
end

--- Loading veil inside the tab results container (scrollChild) only — not over header or chrome.
local function EnsureGearContentVeil(scrollChild, mf, gen)
    if not scrollChild or not mf then return end
    if mf._gearVeilMinDismissTimer and mf._gearVeilMinDismissTimer.Cancel then
        mf._gearVeilMinDismissTimer:Cancel()
    end
    mf._gearVeilMinDismissTimer = nil
    local host = scrollChild._gearLoadingHost
    if not host or host:GetParent() ~= scrollChild then
        if host and host.Hide then host:Hide() end
        host = CreateFrame("Frame", nil, scrollChild, "BackdropTemplate")
        host._wnKeepOnTabSwitch = true
        local veilBg = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("viewport"))
            or COLORS.surfaceViewport or COLORS.bg or { 0.05, 0.05, 0.07, 0.94 }
        if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() then
            if ns.UI_ApplyBlizzardPanelBackdrop then
                ns.UI_ApplyBlizzardPanelBackdrop(host, { veilBg[1], veilBg[2], veilBg[3], (veilBg[4] or 1) * 0.94 })
            end
        else
            host:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
            host:SetBackdropColor(veilBg[1], veilBg[2], veilBg[3], (veilBg[4] or 1) * 0.94)
        end
        host:SetFrameStrata("HIGH")
        host:SetFrameLevel(500)
        host:EnableMouse(true)
        local spinner = host:CreateTexture(nil, "OVERLAY")
        spinner:SetSize(48, 48)
        spinner:SetPoint("CENTER", 0, 18)
        ns.UI_SetIcon(spinner, "spinner")
        host._wnSpinner = spinner
        if FontManager then
            local titleFs = FontManager:CreateFontString(host, GFR("loadingCardTitle"), "OVERLAY")
            titleFs:SetPoint("TOP", spinner, "BOTTOM", 0, -10)
            titleFs:SetText(HEX.info .. GearTabL("GEAR_TAB_LOADING", "Loading gear...") .. "|r")
            local hintFs = FontManager:CreateFontString(host, GFR("loadingCardHint"), "OVERLAY")
            hintFs:SetPoint("TOP", titleFs, "BOTTOM", 0, -4)
            ns.UI_SetTextColorRole(hintFs, "Dim")
            hintFs:SetText(GearTabL("PLEASE_WAIT", "Please wait..."))
        end
        scrollChild._gearLoadingHost = host
    end
    local w = scrollChild:GetWidth() or 0
    if w < 2 and mf.scroll then
        w = mf.scroll:GetWidth() or 800
    end
    local h = GearResultsViewportHeight(mf)
    host:SetSize(math.max(w, 320), h)
    host:ClearAllPoints()
    host:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, 0)
    host._veilGen = gen
    host._gearVeilShownAt = GetTime()
    host:Show()
    mf._gearContentVeil = host
    scrollChild:SetHeight(math.max(scrollChild:GetHeight() or 0, h))
    local spin = host._wnSpinner
    if spin and spin.SetRotation then
        host._wnSpinRot = host._wnSpinRot or 0
        host:SetScript("OnUpdate", function(self, elapsed)
            self._wnSpinRot = (self._wnSpinRot or 0) + (elapsed * 270)
            if spin.SetRotation then spin:SetRotation(math.rad(self._wnSpinRot)) end
        end)
    end
end

local function DismissGearContentVeil(mf, gen)
    local veil = mf and mf._gearContentVeil
    if not veil or veil._veilGen ~= gen then return end
    if mf._gearVeilMinDismissTimer and mf._gearVeilMinDismissTimer.Cancel then
        mf._gearVeilMinDismissTimer:Cancel()
    end
    mf._gearVeilMinDismissTimer = nil
    veil:SetScript("OnUpdate", nil)
    veil:Hide()
end

local function TryDismissGearContentVeil(mf, gen)
    if not mf or gen ~= (ns._gearTabDrawGen or 0) then return end
    if ns._gearStorageDeferAwaiting or ns._gearStorageYieldCo then return end
    if (mf._gearDeferChainActive == true) then return end
    local veil = mf._gearContentVeil
    if not veil or veil._veilGen ~= gen then return end
    local shownAt = veil._gearVeilShownAt
    local now = GetTime()
    if shownAt and (now - shownAt) < GEAR_CONTENT_VEIL_MIN_DISPLAY_SEC then
        if mf._gearVeilMinDismissTimer and mf._gearVeilMinDismissTimer.Cancel then
            mf._gearVeilMinDismissTimer:Cancel()
        end
        local delay = GEAR_CONTENT_VEIL_MIN_DISPLAY_SEC - (now - shownAt)
        mf._gearVeilMinDismissTimer = C_Timer.NewTimer(delay, function()
            mf._gearVeilMinDismissTimer = nil
            TryDismissGearContentVeil(mf, gen)
        end)
        return
    end
    if mf._gearVeilMinDismissTimer and mf._gearVeilMinDismissTimer.Cancel then
        mf._gearVeilMinDismissTimer:Cancel()
    end
    mf._gearVeilMinDismissTimer = nil
    DismissGearContentVeil(mf, gen)
end

local GetSelectedCharKey  -- defined below; declared here so the resolver reads the upvalue, not a nil global

--- Live selection can be nil for a frame (GUID migration, dropdown refresh). Defer must not treat that as
--- "selection != pending" or applyStorageScanUI would skip with nil ~= capCanon and strand "Scanning…".
---@return string|nil
local function ResolveGearTabSelectionKeyForStorageScan(mf, pendingCapCanon)
    local sel = GetSelectedCharKey and GetSelectedCharKey() or nil
    if sel then
        return sel
    end
    local U = ns.Utilities
    local function toCanon(k)
        if not k then return nil end
        if U and U.GetCanonicalCharacterKey then
            return U:GetCanonicalCharacterKey(k) or k
        end
        return k
    end
    local capC = toCanon(pendingCapCanon)
    if mf and mf._gearPopulateCanonKey then
        local pC = toCanon(mf._gearPopulateCanonKey)
        if not capC or pC == capC then
            return mf._gearPopulateCanonKey
        end
    end
    if pendingCapCanon then
        return pendingCapCanon
    end
    return nil
end

--- Start yielded storage scan after paperdoll defer chain (never same frame as DressUpModel / row paint).
local function TryStartPendingGearStorageScan(mf, paintGen)
    if not WarbandNexus:IsGearStorageRecommendationsEnabled() then
        WarbandNexus:GearStoragePanelDebug("TryStart skip (stash rec disabled)")
        ns._gearStorageDeferAwaiting = false
        ns._gearStorageDeferAwaitCanon = nil
        if mf then
            mf._gearPendingStorageScan = nil
        end
        return
    end
    if not mf then
        WarbandNexus:GearStoragePanelDebug("TryStart abort (mainFrame nil)")
        return
    end
    local pending = mf._gearPendingStorageScan
    if not pending or pending.paintGen ~= paintGen then
        if paintGen ~= (ns._gearTabDrawGen or 0) then
            return
        end
        -- Duplicate C_Timer(0): first TryStart cleared `pending` while a scan is still scheduled
        if ns._gearStorageYieldCo then
            WarbandNexus:GearStoragePanelDebug("TryStart wait (yield scan already running)")
            return
        end
        -- Same paint gen, defer still expected, but pending was consumed by another tick — re-queue once.
        if ns._gearStorageDeferAwaiting and mf._gearPopulateCanonKey
            and ns._gearStorageDeferAwaitCanon == mf._gearPopulateCanonKey then
            mf._gearPendingStorageScan = {
                canon = ns._gearStorageDeferAwaitCanon,
                paintGen = paintGen,
            }
            return TryStartPendingGearStorageScan(mf, paintGen)
        end
        WarbandNexus:GearStoragePanelDebug("TryStart abort (no pending, no yield, defer/populate mismatch — possible orphan defer)")
        return
    end
    local capCanon = pending.canon
    mf._gearPendingStorageScan = nil
    WarbandNexus:GearStorageTrace("TryStart pending storage scan canon=" .. tostring(capCanon) .. " paintGen=" .. tostring(paintGen))

    if paintGen ~= (ns._gearTabDrawGen or 0) then
        WarbandNexus:GearStoragePanelDebug("TryStart cancel (stale paintGen vs _gearTabDrawGen); clearing defer")
        ns._gearStorageDeferAwaiting = false
        ns._gearStorageDeferAwaitCanon = nil
        TryDismissGearContentVeil(mf, paintGen)
        return
    end
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then
        WarbandNexus:GearStoragePanelDebug("TryStart cancel (not on gear tab); clearing defer")
        ns._gearStorageDeferAwaiting = false
        ns._gearStorageDeferAwaitCanon = nil
        TryDismissGearContentVeil(mf, paintGen)
        return
    end

    local Usel = ns.Utilities
    local function gearStorageCanonKey(k)
        if not k then return nil end
        return (Usel and Usel.GetCanonicalCharacterKey) and Usel:GetCanonicalCharacterKey(k) or k
    end
    local capCanonCmp = gearStorageCanonKey(capCanon)
    local selKey = ResolveGearTabSelectionKeyForStorageScan(mf, capCanon)
    local selCanon = gearStorageCanonKey(selKey)
    -- Pending canon can lag selection by a frame (dropdown → refresh). Dropping defer here used to orphan
    -- the in-scroll "Scanning storage…" line; re-queue for the current selection instead.
    if capCanonCmp and selCanon and selCanon ~= capCanonCmp then
        WarbandNexus:GearStorageTrace("TryStart requeue (selection != pending cap) cap=" .. tostring(capCanonCmp) .. " sel=" .. tostring(selCanon))
        if selCanon then
            mf._gearPendingStorageScan = {
                canon = selCanon,
                paintGen = paintGen,
            }
            ns._gearStorageDeferAwaiting = true
            ns._gearStorageDeferAwaitCanon = selCanon
            C_Timer.After(0, function()
                if paintGen ~= (ns._gearTabDrawGen or 0) then return end
                TryStartPendingGearStorageScan(mf, paintGen)
            end)
        else
            ns._gearStorageDeferAwaiting = false
            ns._gearStorageDeferAwaitCanon = nil
            TryDismissGearContentVeil(mf, paintGen)
        end
        return
    end

    local P2 = ns.Profiler
    local function applyStorageScanUI()
        if paintGen ~= (ns._gearTabDrawGen or 0) then return end
        if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
        selKey = ResolveGearTabSelectionKeyForStorageScan(mf, capCanon)
        selCanon = gearStorageCanonKey(selKey)
        if capCanonCmp and selCanon and selCanon ~= capCanonCmp then
            -- Scan finished for a character we are no longer viewing; do not touch defer (new paint owns it).
            WarbandNexus:GearStorageTrace("apply skip (selection changed) cap=" .. tostring(capCanonCmp) .. " sel=" .. tostring(selCanon))
            return
        end

        ns._gearStorageDeferAwaiting = false
        ns._gearStorageDeferAwaitCanon = nil

        local ok
        ns._gearStorageAllowEquipSigInvBypass = true
        if P2 and P2.enabled and P2.Wrap and P2.SliceLabel and WarbandNexus.RedrawGearStorageRecommendationsOnly then
            ok = P2:Wrap(P2:SliceLabel(P2.CAT.UI, "Gear_StorageRec_refresh"), WarbandNexus.RedrawGearStorageRecommendationsOnly, WarbandNexus, capCanon, paintGen, true)
        elseif WarbandNexus.RedrawGearStorageRecommendationsOnly then
            ok = WarbandNexus:RedrawGearStorageRecommendationsOnly(capCanon, paintGen, true)
        end
        ns._gearStorageAllowEquipSigInvBypass = false
        -- Storage scan finished after paperdoll defer; allow veil dismiss even if slot-inspect chain left the flag set.
        if mf then
            mf._gearDeferChainActive = false
        end
        TryDismissGearContentVeil(mf, paintGen)
        WarbandNexus:GearStorageTrace("apply RedrawStorageRec ok=" .. tostring(ok) .. " canon=" .. tostring(capCanon))
        WarbandNexus:GearStoragePanelDebug(("applyStorageScanUI Redraw ok=%s canon=%s"):format(tostring(ok), tostring(capCanon)))
        if ok then return end
        -- Never fall back to full PopulateContent (~20–70ms); retry narrow redraw once host is ready.
        WarbandNexus:GearStoragePanelDebug("applyStorageScanUI narrow redraw failed — scheduling retry (no PopulateContent)")
        C_Timer.After(0.05, function()
            if paintGen ~= (ns._gearTabDrawGen or 0) then return end
            if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
            ns._gearStorageAllowEquipSigInvBypass = true
            local okRetry = WarbandNexus.RedrawGearStorageRecommendationsOnly
                and WarbandNexus:RedrawGearStorageRecommendationsOnly(capCanon, paintGen, true)
            ns._gearStorageAllowEquipSigInvBypass = false
            WarbandNexus:GearStoragePanelDebug(("applyStorageScanUI retry ok=%s"):format(tostring(okRetry == true)))
        end)
    end

    local function scheduleApplyStorageScanUI()
        C_Timer.After(GEAR_STORAGE_APPLY_UI_DELAY_SEC, applyStorageScanUI)
    end

    local function beginYieldedStorageFind()
        WarbandNexus:GearStorageTrace("beginYielded canon=" .. tostring(capCanon) .. " paintGen=" .. tostring(paintGen))
        WarbandNexus:GearStoragePanelDebug(("TryStart beginYielded canon=%s paintGen=%s"):format(tostring(capCanon), tostring(paintGen)))
        if WarbandNexus.RunFindGearStorageUpgradesYielded then
            WarbandNexus:RunFindGearStorageUpgradesYielded(capCanon, paintGen, function()
                if WarbandNexus.OnGearStorageYieldedScanComplete then
                    WarbandNexus:OnGearStorageYieldedScanComplete(capCanon, paintGen, scheduleApplyStorageScanUI)
                else
                    scheduleApplyStorageScanUI()
                end
            end)
        elseif WarbandNexus.FindGearStorageUpgrades then
            WarbandNexus:FindGearStorageUpgrades(capCanon)
            if WarbandNexus.OnGearStorageYieldedScanComplete then
                WarbandNexus:OnGearStorageYieldedScanComplete(capCanon, paintGen, scheduleApplyStorageScanUI)
            else
                scheduleApplyStorageScanUI()
            end
        else
            applyStorageScanUI()
        end
    end

    local P = ns.Profiler
    if P and P.enabled and P.Wrap and P.SliceLabel then
        P:Wrap(P:SliceLabel(P.CAT.UI, "Gear_FindStorageUpgrades_deferred"), beginYieldedStorageFind)
    else
        beginYieldedStorageFind()
    end
end

-- Single GetChildren() vararg pack for storage rec scroll (avoid fresh {} in RedrawGearStorageRecommendationsOnly).
local _gearRecChildScratch = {}
local function PackGearRecChildren(recContent, ...)
    wipe(_gearRecChildScratch)
    local n = select("#", ...)
    for i = 1, n do
        _gearRecChildScratch[i] = select(i, ...)
    end
    return n
end

local AcquireStorageRow = ns.UI_AcquireStorageRow
local ReleasePooledRowsInSubtree = ns.UI_ReleasePooledRowsInSubtree

-- GetGearPopulateSignature: reuse string-building tables (see _gearPopulateSigDepth for reentrancy).
local _gearSigParts = {}
local _gearSigCurBlob = {}
local _gearSigUpPieces = {}
local _gearPopulateSigDepth = 0

local WEAPON_ENCHANT_EQUIP_LOCS = {
    INVTYPE_WEAPON = true,
    INVTYPE_WEAPONMAINHAND = true,
    INVTYPE_WEAPONOFFHAND = true,
    INVTYPE_2HWEAPON = true,
}

---Midnight primary-enchant expectation by slot + equip location.
---@return boolean
local function IsPrimaryEnchantExpected(slotID, slotData)
    local enchantableSlots = ns.Constants and ns.Constants.GEAR_ENCHANTABLE_SLOTS
    if not (enchantableSlots and enchantableSlots[slotID]) then
        return false
    end
    if slotID == 16 or slotID == 17 then
        local equipLoc = slotData and slotData.equipLoc or ""
        return WEAPON_ENCHANT_EQUIP_LOCS[equipLoc] == true
    end
    return true
end

--- English track names from Blizzard tooltip/API → locale (e.g. zhCN PVE_CREST_*).
local function LocalizeUpgradeTrackName(name)
    if issecretvalue and issecretvalue(name) then return "" end
    if not name or name == "" then return name end
    local L = ns.L
    if not L then return name end
    local trimmed = name:match("^%s*(.-)%s*$") or name
    local key = ({
        Adventurer = "PVE_CREST_ADV",
        Veteran = "PVE_CREST_VET",
        Champion = "PVE_CREST_CHAMP",
        Hero = "PVE_CREST_HERO",
        Myth = "PVE_CREST_MYTH",
        Explorer = "PVE_CREST_EXPLORER",
        Crafted = "GEAR_TRACK_CRAFTED_FALLBACK",
    })[trimmed]
    if key and L[key] then return L[key] end
    return name
end

local function GetLocalizedText(key, fallback)
    local L = ns.L
    local value = L and L[key]
    if type(value) == "string" and value ~= "" and value ~= key then
        return value
    end
    return fallback
end

local function GetUpgradeTrackHex(englishName)
    if ns.UI_GetUpgradeTrackTierHex then
        return ns.UI_GetUpgradeTrackTierHex(englishName)
    end
    return nil
end

local function FormatFloat2(value)
    if not value then return nil end
    local n = tonumber(value)
    if not n then return nil end
    return format("%.2f", n)
end

-- CONSTANTS / LAYOUT  (addon theme: ns.UI_LAYOUT when available)

local function GetLayout() return ns.UI_LAYOUT or {} end
local UI_LAYOUT      = ns.UI_LAYOUT or {}
local SIDE_MARGIN    = UI_LAYOUT.SIDE_MARGIN or 16
local TOP_MARGIN     = UI_LAYOUT.TOP_MARGIN or 12
local HEADER_H       = UI_LAYOUT.HEADER_HEIGHT or 32
-- Character strip + dropdown: match header controls elsewhere (SharedWidgets sort dropdown = 32px row, 26px menu entries).
local GEAR_CHAR_SELECTOR_WIDTH = 292
local GEAR_CHAR_SELECTOR_HEIGHT = (ns.UI_CONSTANTS and ns.UI_CONSTANTS.BUTTON_HEIGHT) or HEADER_H or 32
local GEAR_CHAR_DROPDOWN_ENTRY_H = (ns.UI_LAYOUT and ns.UI_LAYOUT.DROPDOWN_MENU_ROW_HEIGHT) or (ns.UI_LAYOUT and ns.UI_LAYOUT.ROW_HEIGHT) or 26
-- Paper doll: paperdoll (left) | recommendations (right); stats/currencies panels removed
-- [[WN_GEAR_PAPERDOLL_MOVED]]
-- Paperdoll chunk lives in GearUI_Paperdoll.lua (Lua 200-local limit)
local GEAR_STORAGE_RECOMMENDATIONS_ENABLED = true
local GEAR_STORAGE_REC_TABLE_HDR = 30

---@return boolean
function WarbandNexus:IsGearStorageRecommendationsEnabled()
    return GEAR_STORAGE_RECOMMENDATIONS_ENABLED == true
end

local function GetGearTabMinCardInnerW()
    if ns.GearUI_GetGearTabMinCardInnerW then
        return ns.GearUI_GetGearTabMinCardInnerW(WarbandNexus:IsGearStorageRecommendationsEnabled())
    end
    if ns.GearUI_GetGearTabMinCardInnerW_Paperdoll then
        return ns.GearUI_GetGearTabMinCardInnerW_Paperdoll()
    end
    return 1100
end

local CARD_PAD_GEAR = (ns.GEAR_LAYOUT and ns.GEAR_LAYOUT.CARD_PAD) or 12
if ns.GearUI_RefreshMinScrollWidthCache then
    ns.GearUI_RefreshMinScrollWidthCache()
else
    ns.MIN_GEAR_CARD_W = 2 * (SIDE_MARGIN or 16) + 2 * CARD_PAD_GEAR + GetGearTabMinCardInnerW()
end

local GEAR_PAPERDOLL_REFRESH_SLOT_IDS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17 }
-- [[/WN_GEAR_PAPERDOLL_MOVED]]

-- SESSION STATE  (selected character; persists within session)

local selectedCharKey = nil  -- nil = auto-select current player

function GetSelectedCharKey()
    if selectedCharKey then return selectedCharKey end
    local U = ns.Utilities
    if not U then return nil end
    local store = (ns.CharacterService and WarbandNexus and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(WarbandNexus))
        or (U.GetCharacterStorageKey and U:GetCharacterStorageKey(WarbandNexus))
    if store and U.GetCanonicalCharacterKey then
        return U:GetCanonicalCharacterKey(store) or store
    end
    return store
end

local function GetLowLevelHideThreshold(profile)
    if ns.UI_GetLowLevelHideThreshold then
        return ns.UI_GetLowLevelHideThreshold(profile)
    end
    if not profile then return 0 end
    local threshold = tonumber(profile.hideLowLevelThreshold) or 0
    if threshold >= 90 then return 90 end
    if threshold >= 80 then return 80 end
    if profile.hideLowLevelCharacters == true then
        return 80
    end
    return 0
end

--- Off -> lower step -> cap -> off, both steps derived from the client's level cap.
local function GetLowLevelHideCycleNext(current)
    local lower, upper = ns.UI_GetLowLevelHideSteps()
    if current == 0 then return lower end
    if current == lower then return upper end
    return 0
end

local function GetLowLevelHideLabel(threshold)
    if ns.UI_GetLowLevelHideLabel then
        return ns.UI_GetLowLevelHideLabel(threshold)
    end
    -- Label follows the step, whatever the client's cap makes it.
    if threshold and threshold > 0 then
        return string.format(GetLocalizedText("HIDE_FILTER_LEVEL_N", "Level %d"), threshold)
    end
    return GetLocalizedText("HIDE_FILTER_STATE_OFF", "Off")
end

local function ApplyLowLevelHideThreshold(threshold)
    if ns.UI_ApplyLowLevelHideThreshold then
        ns.UI_ApplyLowLevelHideThreshold(WarbandNexus, threshold)
        return
    end
    local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    if not profile then return end
    local nextThreshold = tonumber(threshold) or 0
    if nextThreshold ~= 80 and nextThreshold ~= 90 then
        nextThreshold = 0
    end
    profile.hideLowLevelThreshold = nextThreshold
    profile.hideLowLevelCharacters = (nextThreshold >= 80)
    local events = ns.Constants and ns.Constants.EVENTS
    if WarbandNexus and WarbandNexus.SendMessage and events and events.CHARACTER_TRACKING_CHANGED then
        WarbandNexus:SendMessage(events.CHARACTER_TRACKING_CHANGED, {
            source = "HideFilter",
            threshold = nextThreshold,
        })
    end
end

-- Gear event refresh is centralized in UI.lua SchedulePopulateContent
-- (WN_GEAR_UPDATED, WN_ITEMS_UPDATED, WN_CHARACTER_UPDATED, WN_CURRENCY_UPDATED).

-- HELPERS

--- Get tracked characters honoring user prefs:
---   * `db.profile.hideLowLevelThreshold` filters out chars below a level step derived from the cap.
---   * `db.profile.characterOrder` (favorites + regular arrays) drives manual order;
---     unranked chars fall back to lastSeen DESC. Mirrors PvE/Characters tab order.
local function GetTrackedCharacters()
    local chars = {}
    local db = WarbandNexus.db and WarbandNexus.db.global
    if not db or not db.characters then return chars end
    local profile = WarbandNexus.db and WarbandNexus.db.profile or {}
    local minLevel = GetLowLevelHideThreshold(profile)
    for charKey, data in pairs(db.characters) do
        local lvl = tonumber(data.level) or 0
        if data.isTracked and (minLevel == 0 or lvl >= minLevel) then
            chars[#chars + 1] = { key = charKey, data = data }
        end
    end

    -- Manual order index from db.profile.characterOrder.{favorites, regular, group_*}.
    local rankOf, nextRank = {}, 1
    local order = profile.characterOrder
    local function orderCanon(k)
        if not k then return nil end
        local U = ns.Utilities
        return (U and U.GetCanonicalCharacterKey) and U:GetCanonicalCharacterKey(k) or k
    end
    if order then
        for orderKey, list in pairs(order) do
            if type(list) == "table" then
                for i = 1, #list do
                    local k = orderCanon(list[i])
                    if k and rankOf[k] == nil then
                        rankOf[k] = nextRank
                        nextRank = nextRank + 1
                    end
                end
            end
        end
    end

    -- Resolve each rank once; the comparator runs O(n log n) times.
    for i = 1, #chars do
        local c = chars[i]
        c.rank = rankOf[orderCanon(c.key)]
    end
    table.sort(chars, function(a, b)
        local ra = a.rank
        local rb = b.rank
        if ra and rb then return ra < rb end
        if ra and not rb then return true end
        if rb and not ra then return false end
        return (a.data.lastSeen or 0) > (b.data.lastSeen or 0)
    end)
    return chars
end

local function HasAnyTrackedCharacters()
    local db = WarbandNexus.db and WarbandNexus.db.global
    if not db or not db.characters then return false end
    for _, data in pairs(db.characters) do
        if data and data.isTracked then return true end
    end
    return false
end

--- Format item level with quality color (real data only; empty slot = empty string).
local function ColoredIlvl(ilvl, quality)
    if not ilvl or ilvl == 0 then return "" end
    local hex = GetQualityHex and GetQualityHex(quality or 0) or "ffffff"
    return format("|cff%s%d|r", hex, ilvl)
end

---@return number|string|nil texture (fileID or path)
local function GetItemIconSafe(linkOrId)
    if not linkOrId then return nil end
    local ok, result = pcall(function()
        if C_Item and C_Item.GetItemIconByID then
            local icon = C_Item.GetItemIconByID(linkOrId)
            if icon and icon ~= 0 and icon ~= "" then return icon end
        end
        local itemId = type(linkOrId) == "number" and linkOrId or nil
        if not itemId and type(linkOrId) == "string" then
            if issecretvalue and issecretvalue(linkOrId) then
                itemId = nil
            else
                itemId = tonumber(linkOrId:match("item:(%d+)"))
            end
        end
        if type(linkOrId) == "string" and C_Item and C_Item.GetItemInfo and not (issecretvalue and issecretvalue(linkOrId)) then
            -- Instant path can miss icons for freshly equipped / bonus-heavy links; GetItemInfo resolves texture.
            local _, _, _, _, _, _, _, _, _, tex = C_Item.GetItemInfo(linkOrId)
            if tex and tex ~= 0 and tex ~= "" then return tex end
        end
        if not itemId then return nil end
        -- GetItemInfoInstant returns: itemID, itemType, itemSubType, itemEquipLoc, icon, classID, subclassID
        local _, _, _, _, icon = C_Item.GetItemInfoInstant(itemId)
        if icon and icon ~= 0 and icon ~= "" then return icon end
        if C_Item and C_Item.GetItemInfo then
            local _, _, _, _, _, _, _, _, _, tex2 = C_Item.GetItemInfo(itemId)
            if tex2 and tex2 ~= 0 and tex2 ~= "" then return tex2 end
        end
        return nil
    end)
    return (ok and result) or nil
end

-- UPGRADE AFFORDABILITY (currency map + tier simulation)

--- Full copper for gold entry (Gear currencies list stores gold/silver/copper on id 0).
---@return number copper
local function GetGearCurrencyGoldCopper(currencyAmounts)
    if not currencyAmounts then return 0 end
    if currencyAmounts._goldCopper then return currencyAmounts._goldCopper end
    return (currencyAmounts[0] or 0) * 10000
end

--- Build currencyID -> amount map from GetGearUpgradeCurrenciesFromDB rows.
---@return table currencyAmounts
local function BuildGearCurrencyAmounts(currencies)
    local currencyAmounts = {}
    for i = 1, #(currencies or {}) do
        local cur = currencies[i]
        if cur and cur.currencyID ~= nil then
            local id = (type(cur.currencyID) == "number") and cur.currencyID or tonumber(cur.currencyID)
            local amt = (type(cur.amount) == "number") and cur.amount or tonumber(cur.amount)
            if id then
                if id == 0 and cur.isGold then
                    local copper = (amt or 0) * 10000 + (cur.silver or 0) * 100 + (cur.copper or 0)
                    currencyAmounts[0] = math.floor(copper / 10000)
                    currencyAmounts._goldCopper = copper
                else
                    currencyAmounts[id] = (amt and amt >= 0) and amt or 0
                end
            end
        end
    end
    return currencyAmounts
end

--- Affordability must use the crest pool for up.trackName (Hero/Myth), not a mismatched API currencyID.
local function EnsureUpgradeRowCurrencyMatchesTrack(upInfo)
    if not upInfo or upInfo.isCrafted then return end
    local track = upInfo.trackName
    local map = ns.TRACK_NAME_TO_CURRENCY_ID
    if not track or not map then return end
    local expected = map[track]
    if not expected or expected == 0 then return end
    if upInfo.currencyID == expected then return end
    upInfo.currencyID = expected
    upInfo.upgradeArrowDisplay = nil
end

--- Crest cost for the very next tier step from API-persisted slot data (0 = vendor gold-only for this step).
--- Do not infer gold-only from TRACK_ILVLS watermark — that disagrees with C_ItemUpgrade costs (Midnight).
---@return number
local function GetNextStepCrestNeed(upInfo)
    EnsureUpgradeRowCurrencyMatchesTrack(upInfo)
    if not upInfo or not upInfo.canUpgrade or upInfo.isCrafted then return 0 end
    local currTier = upInfo.currUpgrade or 0
    local maxTier = upInfo.maxUpgrade or 0
    if currTier >= maxTier then return 0 end
    local c = tonumber(upInfo.crestCost)
    if c ~= nil and c >= 0 then return c end
    return ns.UPGRADE_CREST_PER_LEVEL or 20
end

--- Gold-only when API reports zero crest cost for the immediate next step.
---@return boolean
local function IsNextStepGoldOnlyUpgrade(upInfo)
    return GetNextStepCrestNeed(upInfo) <= 0
end

-- CRAFTED ITEM RECRAFT RANGE

--- Calculate achievable ilvl range for a crafted item based on player's crest inventory.
--- Crafted items can be recrafted with crests to jump to higher ilvl tiers.
--- Each tier has its own crest type and cost, and fits only recipes of its quality: Hero / Myth crests go
--- into Epic spark recipes, Adventurer / Veteran into Rare ones (row.recipeQuality, GearService_ItemSeason).
--- Also returns the next unaffordable tier info so UI can show what's needed.
---@return table|nil { minIlvl, maxIlvl, bestCrestName, bestCrestCost, nextTierName, nextTierCost, nextTierHave, nextTierMaxIlvl } or nil if no crests
local function GetCraftedIlvlRange(upInfo, currencyAmounts)
    if not upInfo or not upInfo.isCrafted or upInfo.craftedNoRecraft then return nil end
    local currentIlvl = upInfo.currentIlvl or 0
    local tiers = ns.CRAFTED_CREST_TIERS
    if not tiers or not currencyAmounts then return nil end

    local bestMaxIlvl = currentIlvl
    local bestCrestName = nil
    local bestCrestCost = 0
    local nextTierName, nextTierCost, nextTierHave, nextTierMaxIlvl = nil, nil, nil, nil

    for i = 1, #tiers do
        local tier = tiers[i]
        local have = currencyAmounts[tier.crestID] or 0
        local fits = tier.quality == upInfo.recipeQuality and tier.maxIlvl > currentIlvl
        if fits and have >= tier.cost then
            bestMaxIlvl = tier.maxIlvl
            bestCrestName = tier.name
            bestCrestCost = tier.cost
            break
        elseif fits and not nextTierName then
            nextTierName = tier.name
            nextTierCost = tier.cost
            nextTierHave = have
            nextTierMaxIlvl = tier.maxIlvl
        end
    end

    if bestMaxIlvl <= currentIlvl then return nil end

    return {
        minIlvl = currentIlvl,
        maxIlvl = bestMaxIlvl,
        bestCrestName = bestCrestName,
        bestCrestCost = bestCrestCost,
        nextTierName = nextTierName,
        nextTierCost = nextTierCost,
        nextTierHave = nextTierHave,
        nextTierMaxIlvl = nextTierMaxIlvl,
    }
end

--- Calculation math (upgrade affordability):
--- - Each tier costs 20 crests + gold. Watermark: max ilvl previously reached in that slot; tiers up to that ilvl are "gold only".
--- - Loop: currTier+1 .. maxTier. Each step: if ilvl <= watermark deduct gold only; otherwise deduct 20 crests + gold.
--- - haveCrests / 20 is NOT the max number of crest upgrades; we deduct tier-by-tier (3/6→4/6 one crest, 4/6→5/6 one crest).
--- - Result: totalAffordable = how many tiers can be climbed, goldOnlyCount = how many of those need no crests.
---
--- Calculate affordable upgrades tier-by-tier, accounting for watermark (gold-only) levels.
---@return number totalAffordable how many upgrades the player can afford
---@return number goldOnlyCount how many of those are gold-only (below watermark)
local function CalculateAffordableUpgrades(upInfo, currencyAmounts)
    EnsureUpgradeRowCurrencyMatchesTrack(upInfo)
    if not upInfo or not upInfo.canUpgrade then return 0, 0 end

    local currTier = upInfo.currUpgrade or 0
    local maxTier = upInfo.maxUpgrade or 0
    if currTier >= maxTier then return 0, 0 end

    local trackName = upInfo.trackName
    local TRACK_ILVLS = ns.TRACK_ILVLS
    local tiers = TRACK_ILVLS and TRACK_ILVLS[trackName]
    if not tiers then return 0, 0 end

    local goldPerUpgrade = upInfo.moneyCost or ns.Gear_GetStepGoldCopper(trackName)
    local crestPerUpgrade = upInfo.crestCost or (ns.UPGRADE_CREST_PER_LEVEL or 20)
    local currencyID = upInfo.currencyID or 0

    local haveGoldCopper = GetGearCurrencyGoldCopper(currencyAmounts)
    local haveCrests = (currencyAmounts and currencyAmounts[currencyID]) or 0

    local totalAffordable = 0
    local goldOnlyCount = 0
    local watermark = tonumber(upInfo.watermarkIlvl) or 0

    for nextTier = currTier + 1, maxTier do
        local stepGold = goldPerUpgrade
        local stepCrest = crestPerUpgrade
        if nextTier == currTier + 1 then
            if upInfo.moneyCost and upInfo.moneyCost > 0 then
                stepGold = upInfo.moneyCost
            end
            if upInfo.crestCost ~= nil then
                stepCrest = upInfo.crestCost
            end
        elseif watermark > 0 and tiers[nextTier] and tiers[nextTier] <= watermark then
            -- High-watermark rule (see math comment above): steps at or below the
            -- slot's previously-reached ilvl cost gold only. The loop charged crests
            -- for every step, undercounting affordable upgrades after a catch-up.
            stepCrest = 0
        end

        if haveGoldCopper < stepGold then break end

        if stepCrest > 0 then
            if haveCrests < stepCrest then break end
            haveCrests = haveCrests - stepCrest
        else
            goldOnlyCount = goldOnlyCount + 1
        end

        haveGoldCopper = haveGoldCopper - stepGold
        totalAffordable = totalAffordable + 1
    end

    return totalAffordable, goldOnlyCount
end

--- Check if the player can afford at least one upgrade for this slot.
---@return boolean
local function CanAffordNextUpgrade(upInfo, currencyAmounts)
    if not upInfo or not upInfo.canUpgrade then return false end
    if upInfo.isCrafted then
        local range = GetCraftedIlvlRange(upInfo, currencyAmounts)
        return range and range.maxIlvl > (upInfo.currentIlvl or 0)
    end
    local count = CalculateAffordableUpgrades(upInfo, currencyAmounts)
    return count > 0
end

--- Afford exactly one upgrade step (curr+1), not multi-step simulation.
---@return boolean
local function CanAffordImmediateNextStep(upInfo, currencyAmounts)
    EnsureUpgradeRowCurrencyMatchesTrack(upInfo)
    if not upInfo or not upInfo.canUpgrade then return false end
    if upInfo.isCrafted then
        return CanAffordNextUpgrade(upInfo, currencyAmounts)
    end
    local currTier = upInfo.currUpgrade or 0
    local maxTier = upInfo.maxUpgrade or 0
    if currTier >= maxTier then return false end
    local goldNeed = upInfo.moneyCost or ns.Gear_GetStepGoldCopper(upInfo.trackName)
    if not goldNeed then return false end
    if GetGearCurrencyGoldCopper(currencyAmounts) < goldNeed then return false end
    local crestNeed = GetNextStepCrestNeed(upInfo)
    if crestNeed <= 0 then
        return true
    end
    local cid = upInfo.currencyID or 0
    local haveCrests = (currencyAmounts and currencyAmounts[cid]) or 0
    return haveCrests >= crestNeed
end

--- True when this slot has a remaining upgrade track (recraft / tier steps), regardless of affordability.
local function GearUpgradeInfoHasPath(upInfo)
    return upInfo and upInfo.canUpgrade == true and not upInfo.notUpgradeable
end

--- Paperdoll upgrade chip: green = next step needs crests and is affordable; yellow = crest step but short; hide gold-only catch-up.
---@return string|nil "green" | "yellow" | nil
local function GetUpgradeArrowDisplay(upInfo, currencyAmounts)
    EnsureUpgradeRowCurrencyMatchesTrack(upInfo)
    if not GearUpgradeInfoHasPath(upInfo) then return nil end
    if upInfo.isCrafted then
        return CanAffordNextUpgrade(upInfo, currencyAmounts) and "green" or nil
    end
    if IsNextStepGoldOnlyUpgrade(upInfo) then
        return CanAffordImmediateNextStep(upInfo, currencyAmounts) and "green" or nil
    end
    if CanAffordImmediateNextStep(upInfo, currencyAmounts) then
        return "green"
    end
    return "yellow"
end

--- Attach affordableUpgrades / canAffordNext on each slot row (paperdoll + refresh).
local function EnrichUpgradeInfoWithAffordability(upgradeInfo, currencyAmounts)
    if not upgradeInfo then return end
    currencyAmounts = currencyAmounts or {}
    for _, up in pairs(upgradeInfo) do
        if up and up.canUpgrade and not up.notUpgradeable then
            if up.isCrafted then
                local range = GetCraftedIlvlRange(up, currencyAmounts)
                up.canAffordNext = range and range.maxIlvl > (up.currentIlvl or 0)
                up.affordableUpgrades = up.canAffordNext and 1 or 0
                up.goldOnlyUpgrades = 0
                up.nextStepNeedsCrest = up.canAffordNext == true
                up.upgradeArrowDisplay = GetUpgradeArrowDisplay(up, currencyAmounts)
            else
                EnsureUpgradeRowCurrencyMatchesTrack(up)
                local aff, goldOnly = CalculateAffordableUpgrades(up, currencyAmounts)
                up.affordableUpgrades = aff
                up.goldOnlyUpgrades = goldOnly
                up.canAffordNext = CanAffordImmediateNextStep(up, currencyAmounts)
                up.nextStepNeedsCrest = GetNextStepCrestNeed(up) > 0
                up.upgradeArrowDisplay = GetUpgradeArrowDisplay(up, currencyAmounts)
                local tiers = ns.TRACK_ILVLS and ns.TRACK_ILVLS[up.trackName]
                local curT = up.currUpgrade or 0
                if aff and aff > 0 and tiers then
                    local targetTier = curT + aff
                    if tiers[targetTier] then
                        up.affordableTargetIlvl = tiers[targetTier]
                    end
                end
            end
        elseif up then
            up.affordableUpgrades = 0
            up.goldOnlyUpgrades = 0
            up.canAffordNext = false
            up.nextStepNeedsCrest = false
            up.upgradeArrowDisplay = nil
        end
    end
end

--- Get the class color hex for a classFile string (e.g. "SHAMAN").
local function GetClassHex(classFile)
    if not classFile then return "ffffff" end
    local classColors = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if classColors then
        return format("%02x%02x%02x",
            math.floor(classColors.r * 255),
            math.floor(classColors.g * 255),
            math.floor(classColors.b * 255))
    end
    -- Fallback from Constants
    local Constants = ns.Constants
    if Constants and Constants.CLASS_COLORS and Constants.CLASS_COLORS[classFile] then
        local s = Constants.CLASS_COLORS[classFile]
        return s:gsub("|cff", "")
    end
    return "ffffff"
end

--- Color character name in storage source line; warband stays plain.
local function ColoredStorageSourceName(classFile, name)
    if issecretvalue and issecretvalue(name) then return "" end
    if not name or name == "" then return name end
    return "|cff" .. GetClassHex(classFile) .. name .. "|r"
end

local function FormatStorageSourceDisplay(source, sourceClassFile, viewerClassFile)
    if not source then return "" end
    if issecretvalue and issecretvalue(source) then return "" end
    if source == "Warband Bank" then
        return source
    end
    if source == "Guild Bank" or (type(source) == "string" and source:find("^Guild Bank", 1, true)) then
        return source
    end
    if source == "Your Bag" or source == "Your Bank" then
        return ColoredStorageSourceName(viewerClassFile, source)
    end
    local paren = source:find(" %(")
    if paren and paren > 1 then
        local namePart = source:sub(1, paren - 1)
        local rest = source:sub(paren)
        return ColoredStorageSourceName(sourceClassFile, namePart) .. rest
    end
    return ColoredStorageSourceName(sourceClassFile, source)
end

--- Tooltip spec: prefer saved specID; else first spec for class (offline / stale DB still get correct primary stat).
local function GetGearTabTooltipSpecID(charData)
    if not charData then return nil end
    local sid = tonumber(charData.specID)
    if sid and sid > 0 then return sid end
    local cid = tonumber(charData.classID)
    if not cid or cid < 1 then
        local cf = charData.classFile
        if type(cf) == "string" and cf ~= "" then
            local uc = strupper or string.upper
            local map = ns.Constants and ns.Constants.CLASS_FILE_TO_CLASS_ID
            cid = map and map[uc(cf)]
        end
    end
    if cid and cid > 0 and GetSpecializationInfoForClassID then
        local specID = select(1, GetSpecializationInfoForClassID(cid, 1))
        specID = tonumber(specID)
        if specID and specID > 0 then return specID end
    end
    return nil
end

--- { level, specID } for TooltipService when showing Gear tab items for this character.
local function BuildGearTabItemTooltipContext(charData)
    if not charData then return nil end
    local lvl = tonumber(charData.level)
    if not lvl or lvl < 1 then return nil end
    local specID = GetGearTabTooltipSpecID(charData)
    if not specID or specID < 1 then return nil end
    return { level = lvl, specID = specID }
end

--- FontStrings parented to `recContent` are not returned by `GetChildren()`; clear the single status line we own.
local function ClearGearRecStatusOverlay(recContent)
    if not recContent then return end
    local fs = recContent._gearStorageStatusFont
    if fs then
        recContent._gearStorageStatusFont = nil
        if fs.Hide then fs:Hide() end
    end
end

--- The one scanning / empty status line of a recommendations content frame (reused across paints).
function ns.GearUI_AcquireGearRecStatusFont(recContent)
    local fs = recContent._wnGearStatusFs
    if not fs then
        fs = FontManager:CreateFontString(recContent, GFR("gearStorageEmpty"), "OVERLAY")
        fs:SetAllPoints()
        fs:SetJustifyH("CENTER")
        fs:SetJustifyV("MIDDLE")
        recContent._wnGearStatusFs = fs
    end
    recContent._gearStorageStatusFont = fs
    fs:Show()
    return fs
end

--- Release pooled storage rows under the gear recommendations scroll child, then recycle non-pooled leftovers (empty states, legacy frames).
local function ClearGearRecScrollContent(recContent)
    if not recContent then return end
    ClearGearRecStatusOverlay(recContent)
    if ReleasePooledRowsInSubtree then
        ReleasePooledRowsInSubtree(recContent)
    end
    local bin = ns.UI_RecycleBin
    local nKids = PackGearRecChildren(recContent, recContent:GetChildren())
    for i = 1, nKids do
        local ch = _gearRecChildScratch[i]
        if ch then
            if ch.isPooled and ch.rowType == "storage" and ch._wnInFramePool then
                -- Idle pooled row: still parented here; do not move to recycle bin.
            elseif ch == recContent._wnGearRecColHdr then
                -- Column header is kept on its content and re-laid out by PaintGearStorageRecColumnHeader.
                ch:Hide()
            else
                ch:Hide()
                if bin then ch:SetParent(bin) else ch:SetParent(nil) end
            end
        end
    end
end

ns.GearUI_ClearGearRecScrollContent = ClearGearRecScrollContent

--- Column layout: Slot | Gear (icon+name) | Recommend (ilvl delta) | Location (widest; long bank labels).
local function GetGearStorageRecColumnLayout(contentW)
    local pad = 8
    local gap = 6
    local inner = math.max(40, contentW - pad * 2)
    local minSlot, minRec, minLoc, minGear = 72, 80, 92, 84
    local slotW = math.min(120, math.max(minSlot, math.floor(inner * 0.20 + 0.5)))
    local recommendW = math.min(148, math.max(minRec, math.floor(inner * 0.18 + 0.5)))
    local locationW = math.min(220, math.max(minLoc, math.floor(inner * 0.28 + 0.5)))
    local gearW = inner - slotW - recommendW - locationW - 3 * gap
    if gearW < minGear then
        local deficit = minGear - gearW
        gearW = minGear
        recommendW = math.max(minRec, recommendW - math.floor(deficit * 0.35))
        locationW = math.max(minLoc, locationW - math.ceil(deficit * 0.65))
        gearW = math.max(minGear, inner - slotW - recommendW - locationW - 3 * gap)
    end
    local rw, lw = recommendW, locationW
    local gw = gearW
    local iconSz = math.min(26, math.max(20, math.floor(24 * 0.92)))
    local xSlot = pad
    local xGear = xSlot + slotW + gap
    local xRecommend = xGear + gw + gap
    local xLocation = xRecommend + rw + gap
    local iconPad, nameGap = 2, 4
    return {
        pad = pad,
        gap = gap,
        iconSz = iconSz,
        iconPad = iconPad,
        nameGap = nameGap,
        slotW = slotW,
        gearW = gw,
        recommendW = rw,
        locationW = lw,
        xSlot = xSlot,
        xGear = xGear,
        xRecommend = xRecommend,
        xLocation = xLocation,
    }
end

--- Vertically center a FontString inside a storage recommendation row/column band.
local function AnchorGearStorageRecColText(fs, host, leftX, width, justify)
    if not fs or not host then return end
    fs:ClearAllPoints()
    fs:SetPoint("LEFT", host, "LEFT", leftX, 0)
    fs:SetWidth(width)
    fs:SetPoint("TOP", host, "TOP", 0, 0)
    fs:SetPoint("BOTTOM", host, "BOTTOM", 0, 0)
    fs:SetJustifyH(justify or "LEFT")
end

--- Anchor icon + name + summary + source for one recommendation row.
local function ApplyGearStorageRecRowAnchors(line, lay)
    if not line or not lay then return end
    local colInset = 2
    if line.slotText then
        AnchorGearStorageRecColText(line.slotText, line, lay.xSlot + colInset, math.max(8, lay.slotW - colInset * 2), "LEFT")
    end
    local iconPad = lay.iconPad or 2
    local nameGap = lay.nameGap or 4
    if line.icon then
        line.icon:SetSize(lay.iconSz, lay.iconSz)
        line.icon:ClearAllPoints()
        line.icon:SetPoint("LEFT", line, "LEFT", lay.xGear + iconPad, 0)
    end
    if line.itemNameText then
        local textLeft = lay.xGear + iconPad + lay.iconSz + nameGap
        local textW = math.max(20, lay.gearW - iconPad - lay.iconSz - nameGap - colInset)
        line.itemNameText:ClearAllPoints()
        line.itemNameText:SetPoint("LEFT", line, "LEFT", textLeft, 0)
        line.itemNameText:SetWidth(textW)
        line.itemNameText:SetPoint("TOP", line, "TOP", 0, 0)
        line.itemNameText:SetPoint("BOTTOM", line, "BOTTOM", 0, 0)
        line.itemNameText:SetJustifyH("LEFT")
        if textW < 72 and line.itemNameText.SetWordWrap then
            line.itemNameText:SetWordWrap(true)
            if line.itemNameText.SetMaxLines then line.itemNameText:SetMaxLines(2) end
        elseif line.itemNameText.SetWordWrap then
            line.itemNameText:SetWordWrap(false)
        end
    end
    if line.upgradeSummaryText then
        AnchorGearStorageRecColText(line.upgradeSummaryText, line, lay.xRecommend + colInset, math.max(8, lay.recommendW - colInset * 2), "LEFT")
    end
    if line.sourceText then
        AnchorGearStorageRecColText(line.sourceText, line, lay.xLocation + colInset, math.max(8, lay.locationW - colInset * 2), "LEFT")
    end
end

--- Recommendation row width = the rec scroll viewport: it is anchored storagePad from the panel's left
--- and storageLane (scrollbar lane) from its right, so the pad comes off once. Subtracting it twice left
--- a storagePad-wide strip on the right of every row.
function ns.GearUI_ResolveStorageRecContentWidth(storageW, storagePad, storageLane)
    return math.max(120, (storageW or 0) - (storagePad or 0) - (storageLane or 0))
end

--[[
    Lane the storage / recommendations panel reserves on its right.

    This panel knows before it paints whether the rows overflow -- row count times row height
    against the viewport -- so the lane is decided outright instead of being discovered after the
    fact and flipped. The header strip, the viewport and the row widths all read this one value, so
    a panel with three recommendations uses its full width and shows no empty strip.
]]
---@param storageBarW number scrollbar column width
---@param rowsOverflow boolean
---@return number
--- Stable gutter: always reserved (header already reserves it), so row count never changes widths.
function ns.GearUI_ResolveStorageRecLane(storageBarW)
    return (ns.UI_GetVerticalScrollbarLaneReserve and ns.UI_GetVerticalScrollbarLaneReserve())
        or ((storageBarW or 0) + 2)
end

--- Live resize: reflow recommendation table columns without rebuilding rows.
local function RelayoutGearStorageRecColumns(recContent, contentW)
    if not recContent or not contentW or contentW < 40 then return end
    recContent:SetWidth(contentW)
    local lay = GetGearStorageRecColumnLayout(contentW)
    local lines = { recContent:GetChildren() }
    for i = 1, #lines do
        local line = lines[i]
        if line and line.slotText then
            local innerH = line:GetHeight() or 32
            line:SetSize(contentW, innerH)
            ApplyGearStorageRecRowAnchors(line, lay)
        end
    end
end

ns.GearUI_RelayoutStorageRecColumns = RelayoutGearStorageRecColumns

local function GetGearStorageItemDisplayName(itemLink, itemID)
    local nm
    if itemLink and (not (issecretvalue and issecretvalue(itemLink))) and C_Item and C_Item.GetItemInfo then
        local ok, n = pcall(function()
            return (C_Item.GetItemInfo(itemLink))
        end)
        if ok and type(n) == "string" and not (issecretvalue and issecretvalue(n)) and n ~= "" then
            nm = n
        end
    end
    if not nm and itemID and C_Item and C_Item.GetItemInfo then
        local ok, n = pcall(function()
            return (C_Item.GetItemInfo(itemID))
        end)
        if ok and type(n) == "string" and not (issecretvalue and issecretvalue(n)) and n ~= "" then
            nm = n
        end
    end
    return nm
end

--- Plain item name for colored display (API name can include |c sequences in some builds).
local function StripItemNameColorCodes(text)
    return ns.Utilities:StripFormattingCodes(text)
end

--- Resolve quality for storage recommendation row.
--- Midnight: prefer C_Item.GetItemQualityByID; optional GetItemQuality(itemLink) per https://warcraft.wiki.gg/wiki/API_C_Item.GetItemQuality (pcall if signature differs).
local function GetStorageRecRowItemQuality(rowData)
    if not rowData then return 1 end
    local q = tonumber(rowData.quality)
    if q and q >= 0 and q <= 8 then return q end
    local link = rowData.itemLink
    if link and type(link) == "string" and not (issecretvalue and issecretvalue(link)) and link ~= "" then
        if C_Item and C_Item.GetItemQuality then
            local ok, qq = pcall(C_Item.GetItemQuality, link)
            if ok and type(qq) == "number" and qq >= 0 then return qq end
        end
    end
    local id = tonumber(rowData.itemID)
    if id and C_Item and C_Item.GetItemQualityByID then
        local ok2, qq2 = pcall(C_Item.GetItemQualityByID, id)
        if ok2 and type(qq2) == "number" and qq2 >= 0 then return qq2 end
    end
    return 1
end

--- Column header for the gear-tab storage recommendations table.
local function PaintGearStorageRecColumnHeader(parent, contentW)
    if not parent or not FontManager then return end
    local lay = GetGearStorageRecColumnLayout(contentW)
    local hdrH = GEAR_STORAGE_REC_TABLE_HDR
    local colInset = 2
    -- One header per content frame (the gear card reuses its content across paints).
    local kept = parent._wnGearRecColHdr
    if kept then
        kept:SetSize(contentW, hdrH)
        kept:ClearAllPoints()
        kept:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
        local cols = kept._wnCols
        local xs = { lay.xSlot, lay.xGear, lay.xRecommend, lay.xLocation }
        local ws = { lay.slotW, lay.gearW, lay.recommendW, lay.locationW }
        for ci = 1, #cols do
            AnchorGearStorageRecColText(cols[ci], kept, xs[ci] + colInset, math.max(8, ws[ci] - colInset * 2), "LEFT")
        end
        kept:Show()
        return
    end
    local hdr = GearFact:CreateContainer(parent, contentW, hdrH, false)
    parent._wnGearRecColHdr = hdr
    hdr._wnCols = {}
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    local accent = (ns.UI_COLORS and ns.UI_COLORS.accent) or { 0.5, 0.4, 0.7 }
    local hdrChrome = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("headerChrome"))
        or COLORS.surfaceHeaderChrome or COLORS.bgLight or { 0.09, 0.09, 0.11, 0.97 }
    local hdrBg = hdr:CreateTexture(nil, "BACKGROUND")
    hdrBg:SetAllPoints()
    hdrBg:SetColorTexture(hdrChrome[1], hdrChrome[2], hdrChrome[3], hdrChrome[4] or 0.92)
    local hdrFactory = ns.UI and ns.UI.Factory
    if not (ns.UI_IsClassicMode and ns.UI_IsClassicMode()) then
        local rule = hdrFactory and hdrFactory.CreateThemeDivider and hdrFactory:CreateThemeDivider(hdr, {
            orientation = "horizontal",
            variant = "section",
            thickness = 1,
        })
        if rule then
            rule:SetPoint("BOTTOMLEFT", hdr, "BOTTOMLEFT", lay.pad, 0)
            rule:SetPoint("BOTTOMRIGHT", hdr, "BOTTOMRIGHT", -lay.pad, 0)
        end
    end
    local function colFs(text, leftX, width, justify)
        local fs = FontManager:CreateFontString(hdr, GFR("gearStorageHdr"), "OVERLAY")
        hdr._wnCols[#hdr._wnCols + 1] = fs
        AnchorGearStorageRecColText(fs, hdr, leftX + colInset, math.max(8, width - colInset * 2), justify or "LEFT")
        fs:SetWordWrap(false)
        fs:SetText(text)
        ns.UI_SetTextColorRole(fs, "Muted")
        return fs
    end
    colFs(GetLocalizedText("GEAR_STORAGE_TABLE_HDR_SLOT", "Slot"), lay.xSlot, lay.slotW, "LEFT")
    colFs(GetLocalizedText("GEAR_STORAGE_TABLE_HDR_GEAR", "Gear"), lay.xGear, lay.gearW, "LEFT")
    colFs(GetLocalizedText("GEAR_STORAGE_TABLE_HDR_RECOMMEND", "Recommend"), lay.xRecommend, lay.recommendW, "LEFT")
    colFs(GetLocalizedText("GEAR_STORAGE_TABLE_HDR_LOCATION", "Location"), lay.xLocation, lay.locationW, "LEFT")
end

--- Paint one storage-upgrade row (slot | gear | recommend | location).
local function PaintGearStorageRecommendationRow(line, index, rowH, contentW, rowData, itemTooltipContext, viewerClassFile)
    if not line then return end
    local parent = line:GetParent()
    if not parent then return end
    local lay = GetGearStorageRecColumnLayout(contentW)
    local innerH = math.max(1, rowH - 2)
    -- Stack every data row below the in-content column header (not only row 1), or row 2+ overlaps row 1.
    local yOff = -(index - 1) * rowH
    if parent._gearRecHasHeader then
        yOff = yOff - GEAR_STORAGE_REC_TABLE_HDR
    end
    line:SetSize(contentW, innerH)
    line:ClearAllPoints()
    line:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, yOff)
    line:EnableMouse(true)
    if ns.UI.Factory and ns.UI.Factory.ApplyRowBackground then
        ns.UI.Factory:ApplyRowBackground(line, index)
    end
    -- Factory even/odd colors are identical in UI_SPACING; use visible zebra on this panel.
    if line.bg then
        local tier = (index % 2 == 0) and "rowEven" or "rowOdd"
        local rowC = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor(tier))
            or COLORS.surfaceRowEven or { 0.10, 0.12, 0.16, 0.96 }
        line.bg:SetColorTexture(rowC[1], rowC[2], rowC[3], rowC[4] or 0.96)
    end
    if line.qtyText then line.qtyText:Hide() end
    if line.nameText then line.nameText:Hide() end
    if line.locationText then line.locationText:Hide() end
    if line.arrowTex then line.arrowTex:Hide() end
    if line.currIlvlText then line.currIlvlText:Hide() end
    if line.targetIlvlText then line.targetIlvlText:Hide() end
    if line.deltaText then line.deltaText:Hide() end

    local slotText = line.slotText
    if not slotText and FontManager then
        slotText = FontManager:CreateFontString(line, GFR("gearStorageRow"), "OVERLAY")
        line.slotText = slotText
    end
    if slotText then
        slotText:Show()
        slotText:SetWordWrap(false)
        slotText:SetText(rowData.slotName or "Slot")
        ns.UI_SetTextColorRole(slotText, "Bright")
    end

    local cur = math.floor(tonumber(rowData.currentIlvl) or 0)
    local tgt = math.floor(tonumber(rowData.targetIlvl) or 0)
    local delta = tgt - cur
    local upgradeSummary = line.upgradeSummaryText
    if not upgradeSummary and FontManager then
        upgradeSummary = FontManager:CreateFontString(line, GFR("gearStorageRow"), "OVERLAY")
        line.upgradeSummaryText = upgradeSummary
    end
    if upgradeSummary then
        upgradeSummary:Show()
        upgradeSummary:SetWordWrap(false)
        local mutedHex = (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Muted")) or HEX.muted
        local greenHex = (ns.UI_GetSemanticGreenHex and ns.UI_GetSemanticGreenHex()) or HEX.green
        local greenBrightHex = (ns.UI_GetSemanticGreenBrightHex and ns.UI_GetSemanticGreenBrightHex()) or HEX.green
        local parts = {}
        parts[1] = mutedHex
        parts[2] = tostring(cur)
        parts[3] = "|r " .. greenHex .. ">|r " .. greenBrightHex
        parts[4] = tostring(tgt)
        parts[5] = "|r"
        if delta > 0 then
            parts[6] = string.format(" %s(+%d)|r", greenHex, delta)
        end
        upgradeSummary:SetText(table.concat(parts))
    end

    local itemIcon = line.icon
    if not itemIcon then
        itemIcon = line:CreateTexture(nil, "ARTWORK")
        line.icon = itemIcon
    end
    itemIcon:Show()
    local icon = rowData.itemLink and GetItemIconSafe(rowData.itemLink) or GetItemIconSafe(rowData.itemID)
    itemIcon:SetTexture(icon or 134400)
    itemIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local itemNameFs = line.itemNameText
    if not itemNameFs and FontManager then
        itemNameFs = FontManager:CreateFontString(line, GFR("gearStorageRow"), "OVERLAY")
        line.itemNameText = itemNameFs
    end
    if itemNameFs then
        itemNameFs:Show()
        local dispRaw = GetGearStorageItemDisplayName(rowData.itemLink, rowData.itemID)
        if not dispRaw or dispRaw == "" then
            dispRaw = "#" .. tostring(rowData.itemID or 0)
        end
        local dispPlain = StripItemNameColorCodes(dispRaw)
        local iq = GetStorageRecRowItemQuality(rowData)
        local qhex = GetQualityHex and GetQualityHex(iq) or "ffffff"
        itemNameFs:SetText(format("|cff%s%s|r", qhex, dispPlain))
        ns.UI_SetTextColorRole(itemNameFs, "Bright")
    end

    local sourceText = line.sourceText
    if not sourceText and FontManager then
        sourceText = FontManager:CreateFontString(line, GFR("gearStorageSource"), "OVERLAY")
        line.sourceText = sourceText
    end
    if sourceText then
        sourceText:SetWordWrap(true)
        if sourceText.SetMaxLines then sourceText:SetMaxLines(2) end
        local srcDisplay = FormatStorageSourceDisplay(rowData.source or "", rowData.sourceClassFile, viewerClassFile)
        sourceText:SetText(srcDisplay ~= "" and srcDisplay or (rowData.source or ""))
        ns.UI_SetTextColorRole(sourceText, "Muted")
    end

    ApplyGearStorageRecRowAnchors(line, lay)

    line:SetScript("OnEnter", function(self)
        if ShowTooltip then
            ShowTooltip(self, {
                type = "item",
                itemID = rowData.itemID,
                itemLink = rowData.itemLink,
                itemTooltipContext = itemTooltipContext,
            })
        end
    end)
    line:SetScript("OnLeave", function()
        if HideTooltip then HideTooltip() end
    end)
end

local GEAR_STORAGE_ROWS_PER_FRAME = 4

---Paint storage recommendation rows across multiple frames (never bulk N rows on one spike).
local function PaintGearStorageRowsBatched(recContent, recScroll, rows, contentW, rowH, charData, drawGen, onComplete)
    if not recContent or not rows or #rows == 0 then
        if onComplete then onComplete() end
        return
    end
    if not AcquireStorageRow then
        if onComplete then onComplete() end
        return
    end
    -- Superseded paint: the gear card reuses its content, so a stale pass must not clear the live one.
    if drawGen and drawGen ~= (ns._gearTabDrawGen or 0) then return end
    ClearGearRecScrollContent(recContent)
    recContent._gearRecHasHeader = true
    PaintGearStorageRecColumnHeader(recContent, contentW)
    local itemTooltipContext = BuildGearTabItemTooltipContext(charData)
    local viewerClass = charData and charData.classFile
    local idx = 1
    local function paintChunk()
        if drawGen and drawGen ~= (ns._gearTabDrawGen or 0) then return end
        if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
        local last = math.min(idx + GEAR_STORAGE_ROWS_PER_FRAME - 1, #rows)
        for i = idx, last do
            local r = rows[i]
            local line = AcquireStorageRow(recContent, contentW, math.max(1, rowH - 2))
            if line then
                PaintGearStorageRecommendationRow(line, i, rowH, contentW, r, itemTooltipContext, viewerClass)
            end
        end
        idx = last + 1
        if idx <= #rows then
            C_Timer.After(0.012, paintChunk)
        else
            if recScroll and ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
                ns.UI.Factory:UpdateScrollBarVisibility(recScroll)
            end
            if recScroll and recScroll.SetVerticalScroll then
                recScroll:SetVerticalScroll(0)
            end
            WarbandNexus:GearStoragePanelDebug(("PaintGearStorageRowsBatched DONE rows=%d (batched paint)"):format(#rows))
            if onComplete then onComplete() end
        end
    end
    paintChunk()
end

local function ShowGearStorageScanningInRecContent(recContent)
    if not recContent then return end
    local mfG = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if mfG then
        if mfG._gearStorageScanningMinPaintTimer and mfG._gearStorageScanningMinPaintTimer.Cancel then
            mfG._gearStorageScanningMinPaintTimer:Cancel()
        end
        mfG._gearStorageScanningMinPaintTimer = nil
    end
    ClearGearRecScrollContent(recContent)
    if not FontManager then return end
    recContent._gearRecForceNextPaint = true
    local scanFs = ns.GearUI_AcquireGearRecStatusFont(recContent)
    scanFs:SetText(GearTabL("GEAR_STORAGE_SCANNING", "Scanning storage for upgrades..."))
    ns.UI_SetTextColorRole(scanFs, "Muted")
    if mfG then
        mfG._gearStorageScanningShownAt = GetTime()
    end
end

---Yielded storage scan for UI redraw paths (never block the main thread with FindGearStorageUpgrades).
function WarbandNexus:ScheduleGearStorageFindingsResolve(canonKey, drawGen, onDone)
    if not WarbandNexus:IsGearStorageRecommendationsEnabled() then
        if onDone then onDone() end
        return
    end
    if not canonKey then
        if onDone then onDone() end
        return
    end
    -- Same canon already scanning: chain this completion only. Do NOT nil `_gearStorageYieldCo` here —
    -- killing the active coroutine orphans TryStartPendingGearStorageScan's `onDone` (defer/veil never clear).
    if ns._gearStorageYieldCo and ns._gearStorageYieldFindCanon == canonKey then
        WarbandNexus:GearStorageTrace("ScheduleResolve queue (yield in flight) canon=" .. tostring(canonKey))
        WarbandNexus:GearStoragePanelDebug(("ScheduleResolve QUEUED onDone (yield in flight) canon=%s"):format(tostring(canonKey)))
        if type(onDone) == "function" then
            local q = ns._gearStorageResolveQueuedDones
            if not q then
                q = {}
                ns._gearStorageResolveQueuedDones = q
            end
            tinsert(q, onDone)
        end
        return
    end
    WarbandNexus:GearStorageTrace("ScheduleResolve begin canon=" .. tostring(canonKey) .. " drawGen=" .. tostring(drawGen))
    WarbandNexus:GearStoragePanelDebug(("ScheduleResolve BEGIN canon=%s drawGen=%s yieldInFlight=%s")
        :format(tostring(canonKey), tostring(drawGen), tostring(ns._gearStorageYieldCo ~= nil)))
    local function beginScan()
        if self.RunFindGearStorageUpgradesYielded then
            self:RunFindGearStorageUpgradesYielded(canonKey, drawGen, function()
                local function drainQueued()
                    local queuedList = ns._gearStorageResolveQueuedDones
                    ns._gearStorageResolveQueuedDones = nil
                    if onDone then onDone() end
                    if queuedList then
                        for qi = 1, #queuedList do
                            local fn = queuedList[qi]
                            if type(fn) == "function" then
                                fn()
                            end
                        end
                    end
                end
                if self.OnGearStorageYieldedScanComplete then
                    self:OnGearStorageYieldedScanComplete(canonKey, drawGen, drainQueued)
                else
                    drainQueued()
                end
            end)
        elseif self.FindGearStorageUpgrades then
            self:FindGearStorageUpgrades(canonKey)
            if onDone then onDone() end
        elseif onDone then
            onDone()
        end
    end
    local P = ns.Profiler
    if P and P.enabled and P.Wrap and P.SliceLabel then
        P:Wrap(P:SliceLabel(P.CAT.SVC, "Gear_ScheduleStorageResolve"), beginScan)
    else
        beginScan()
    end
end

-- Enchant quality glyph: same anchor band as missing-enchant/gem alert (arrow ±9), profession atlases from SharedWidgets.
local GEAR_ENCHANT_QUALITY_SZ = 18

--- True if item hyperlink encodes a non-zero enchant id in the standard payload field.

local function BuildStorageRecommendationRows(findings, gearData)
    local rows = {}
    if not findings then return rows end
    local equippedSlots = gearData and gearData.slots or {}
    local seenItemLink = {}

    -- Paired slots (rings 11/12, trinkets 13/14, weapons 16/17) share one candidate pool, so taking
    -- candidates[1] per slot made both slots pick the same bag item and the second row was dropped
    -- outright -- two empty trinket slots showed a single recommendation. Give each slot the best
    -- candidate no other slot has claimed, walking slots in a fixed order (pairs() left the winner
    -- of a pair up to hash order). Keep this in step with DrawPaperDollCard's full-rebuild copy.
    local slotIDs = {}
    for slotID in pairs(findings) do slotIDs[#slotIDs + 1] = slotID end
    table.sort(slotIDs)

    for si = 1, #slotIDs do
        local slotID = slotIDs[si]
        local candidates = findings[slotID]
        local currentDisplay = (equippedSlots[slotID] and equippedSlots[slotID].itemLevel) or 0
        local best, linkKey, target, scanBase
        for ci = 1, (candidates and #candidates or 0) do
            local cand = candidates[ci]
            local key = cand.itemLink or ("id:" .. tostring(cand.itemID or 0))
            if not seenItemLink[key] then
                local t = cand.itemLevel or 0
                -- Do not re-filter with live `currentDisplay` only: it can be newer than the scan snapshot
                -- (equip/scan race), which drops every row while findings still lists valid scan-time upgrades.
                local base = tonumber(cand.equippedIlvlAtFind) or currentDisplay
                if t > base then
                    best, linkKey, target, scanBase = cand, key, t, base
                    break
                end
            end
        end
        if best then
            seenItemLink[linkKey] = true
            local slotDef = SLOT_BY_ID and SLOT_BY_ID[slotID]
            rows[#rows + 1] = {
                slotID = slotID,
                slotName = (slotDef and slotDef.label) or GetLocalizedText("GEAR_SLOT_FALLBACK_FORMAT", "Slot %d"):format(tonumber(slotID) or 0),
                currentIlvl = currentDisplay,
                targetIlvl = target,
                itemLink = best.itemLink,
                itemID = best.itemID,
                source = best.source or "",
                sourceType = best.sourceType or "",
                sourceClassFile = best.sourceClassFile,
                delta = target - scanBase,
                requiredLevel = best.requiredLevel,
            }
        end
    end

    table.sort(rows, function(a, b)
        if a.delta ~= b.delta then
            return a.delta > b.delta
        end
        return a.slotID < b.slotID
    end)
    return rows
end

--- After deferred storage scan: repaint only the recommendations scroll (same-frame gen + canon guards).
---@return boolean ok true when the scroll was repainted (caller skips full PopulateContent).
function WarbandNexus:RedrawGearStorageRecommendationsOnly(expectedCanonKey, expectedDrawGen, trustEquipSigWhenInvMiss)
    WarbandNexus:GearStoragePanelDebug(("Redraw ENTER want=%s gen=%s trustInvBypassPath=%s"):format(
        tostring(expectedCanonKey), tostring(expectedDrawGen), tostring(trustEquipSigWhenInvMiss == true)))
    if not WarbandNexus:IsGearStorageRecommendationsEnabled() then
        WarbandNexus:GearStoragePanelDebug("Redraw EXIT false (stash rec disabled)")
        return false
    end
    if not FontManager then
        FontManager = ns.FontManager
        if not FontManager then
            WarbandNexus:GearStoragePanelDebug("Redraw EXIT false (no FontManager)")
            return false
        end
    end
    local mf = self.UI and self.UI.mainFrame
    if not mf then
        WarbandNexus:GearStoragePanelDebug("Redraw EXIT false (no mainFrame)")
        return false
    end
    if expectedDrawGen ~= (ns._gearTabDrawGen or 0) then
        WarbandNexus:GearStoragePanelDebug(("Redraw EXIT false (stale drawGen exp=%s cur=%s)"):format(
            tostring(expectedDrawGen), tostring(ns._gearTabDrawGen or 0)))
        return false
    end

    local host = mf._gearStorageRecHost
    if not host or host.drawGen ~= expectedDrawGen then
        WarbandNexus:GearStoragePanelDebug(("Redraw EXIT false (no _gearStorageRecHost or host.drawGen mismatch hostGen=%s expGen=%s)"):format(
            tostring(host and host.drawGen), tostring(expectedDrawGen)))
        return false
    end
    local hostCanon = host.canonKey
    local wantCanon = expectedCanonKey
    local U = ns.Utilities
    if U and U.GetCanonicalCharacterKey then
        hostCanon = U:GetCanonicalCharacterKey(hostCanon) or hostCanon
        wantCanon = U:GetCanonicalCharacterKey(wantCanon) or wantCanon
    end
    if hostCanon ~= wantCanon then
        WarbandNexus:GearStoragePanelDebug(("Redraw EXIT false (canon mismatch host=%s want=%s)"):format(tostring(hostCanon), tostring(wantCanon)))
        return false
    end

    local recContent = host.recContent
    local recScroll = host.recScroll
    local storagePanel = host.storagePanel
    if not recContent or not recScroll or not storagePanel then
        WarbandNexus:GearStoragePanelDebug("Redraw EXIT false (missing recContent/recScroll/storagePanel)")
        return false
    end
    if not recContent.GetParent or not recContent:GetParent() then
        WarbandNexus:GearStoragePanelDebug("Redraw EXIT false (recContent has no parent)")
        return false
    end

    -- Yielded storage scan still pumping: keep the loading line; do not return false (avoids applyStorageScanUI Populate storm).
    if ns._gearStorageYieldCo and ns._gearStorageYieldFindCanon == expectedCanonKey then
        WarbandNexus:GearStoragePanelDebug("Redraw -> scanning UI (yield in flight for this canon)")
        ShowGearStorageScanningInRecContent(recContent)
        return true
    end

    local Pst = ns.Profiler
    local stOn = Pst and Pst.enabled and Pst.StartSlice and Pst.StopSlice
    local function stStart(nm)
        if stOn then Pst:StartSlice(Pst.CAT.UI, nm) end
    end
    local function stStop(nm)
        if stOn then Pst:StopSlice(Pst.CAT.UI, nm) end
    end

    stStart("Gear_StorageRec_resolve")
    local findings, cachedHit
    if self.GetGearStorageFindingsIfCached then
        findings, cachedHit = self:GetGearStorageFindingsIfCached(expectedCanonKey)
    end
    if not cachedHit and trustEquipSigWhenInvMiss and self.GetGearStorageFindingsIfEquipSigMatch then
        findings, cachedHit = self:GetGearStorageFindingsIfEquipSigMatch(expectedCanonKey)
    end
    if not cachedHit and self.TryCoalesceGearStorageFullFind then
        local coalesced = self:TryCoalesceGearStorageFullFind(expectedCanonKey)
        if coalesced then
            findings = coalesced
            cachedHit = true
        end
    end
    if not cachedHit then
        -- Post-yield redraw: use findings committed by the scan that just finished.
        if ns._gearStorageAllowEquipSigInvBypass then
            if self.GetGearStorageFindingsCommitted then
                findings, cachedHit = self:GetGearStorageFindingsCommitted(expectedCanonKey)
            end
            if not cachedHit and self.GetGearStorageFindingsIfEquipSigMatch then
                findings, cachedHit = self:GetGearStorageFindingsIfEquipSigMatch(expectedCanonKey)
            end
        end
        if not cachedHit then
        -- Scan still running or queued: never block the frame with a second full FindGearStorageUpgrades.
        if ns._gearStorageDeferAwaiting or ns._gearStorageYieldCo then
            stStop("Gear_StorageRec_resolve")
            WarbandNexus:GearStoragePanelDebug(("Redraw -> scanning UI (deferAwait=%s yieldCo=%s kickMayRun=%s)"):format(
                tostring(ns._gearStorageDeferAwaiting == true),
                tostring(ns._gearStorageYieldCo ~= nil),
                tostring(ns._gearStorageDeferAwaiting and not ns._gearStorageYieldCo
                    and ns._gearStorageDeferAwaitCanon == wantCanon)))
            -- Defer is set but no coroutine is pumping (TryStart missed / populate-key race): kick once per draw gen.
            if ns._gearStorageDeferAwaiting and not ns._gearStorageYieldCo
                and ns._gearStorageDeferAwaitCanon == wantCanon and mf
                and mf._gearStorageScanKickGen ~= expectedDrawGen then
                mf._gearStorageScanKickGen = expectedDrawGen
                mf._gearPendingStorageScan = mf._gearPendingStorageScan or {
                    canon = wantCanon,
                    paintGen = expectedDrawGen,
                }
                C_Timer.After(0, function()
                    mf._gearStorageScanKickGen = nil
                    if expectedDrawGen ~= (ns._gearTabDrawGen or 0) then return end
                    TryStartPendingGearStorageScan(mf, expectedDrawGen)
                end)
            end
            ShowGearStorageScanningInRecContent(recContent)
            return true
        end
        -- Never run a full cross-character Find on the UI thread (~25-30ms per call). Schedule yielded scan.
        stStop("Gear_StorageRec_resolve")
        WarbandNexus:GearStoragePanelDebug("Redraw -> schedule ScheduleGearStorageFindingsResolve (no cache yet, not defer-waiting)")
        ShowGearStorageScanningInRecContent(recContent)
        ns._gearStorageRecFindPending = ns._gearStorageRecFindPending or {}
        if not ns._gearStorageRecFindPending[expectedCanonKey] then
            ns._gearStorageRecFindPending[expectedCanonKey] = true
            self:ScheduleGearStorageFindingsResolve(expectedCanonKey, expectedDrawGen, function()
                ns._gearStorageRecFindPending[expectedCanonKey] = nil
                C_Timer.After(0, function()
                    if expectedDrawGen ~= (ns._gearTabDrawGen or 0) then return end
                    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
                    ns._gearStorageAllowEquipSigInvBypass = true
                    WarbandNexus:RedrawGearStorageRecommendationsOnly(expectedCanonKey, expectedDrawGen, true)
                    ns._gearStorageAllowEquipSigInvBypass = false
                    TryDismissGearContentVeil(mf, expectedDrawGen)
                end)
            end)
        else
            WarbandNexus:GearStoragePanelDebug(("Redraw -> ScheduleResolve already pending canon=%s"):format(tostring(expectedCanonKey)))
        end
        return true
        end
    end
    findings = findings or {}
    stStop("Gear_StorageRec_resolve")
    do
        local fs, fc = 0, 0
        for _, list in pairs(findings) do
            fs = fs + 1
            if type(list) == "table" then
                fc = fc + #list
            end
        end
        WarbandNexus:GearStoragePanelDebug(("Redraw RESOLVED strictCached=%s findingsSlots=%d candidates=%d equipSigBypass=%s"):format(
            tostring(cachedHit == true), fs, fc, tostring(ns._gearStorageAllowEquipSigInvBypass == true)))
    end

    stStart("Gear_StorageRec_rows")
    local gearData = (self.GetEquippedGear and self:GetEquippedGear(expectedCanonKey)) or {}
    local rows = BuildStorageRecommendationRows(findings, gearData)
    stStop("Gear_StorageRec_rows")
    WarbandNexus:GearStoragePanelDebug(("Redraw rowsBuilt=%d (BuildStorageRecommendationRows)"):format(#rows))

    local db = self.db and self.db.global
    local rawSel = selectedCharKey or GetSelectedCharKey()
    local charData = db and (db.characters[expectedCanonKey] or (rawSel and db.characters[rawSel]))

    local storagePad = host.storagePad
    local storageHeaderH = host.storageHeaderH
    local storageBarW = host.storageBarW
    local storageW = host.storageW
    if storagePanel and storagePanel.GetWidth then
        local measuredW = storagePanel:GetWidth()
        if measuredW and measuredW > 0 then
            storageW = measuredW
            host.storageW = measuredW
        end
    end
    local rowH = host.rowH
    local sbCol = host.sbCol

    local storagePanelH = (storagePanel.GetHeight and storagePanel:GetHeight()) or 0
    local viewportH = math.max(storagePanelH - storageHeaderH - storagePad - 10, 1)
    local hdrExtra = (#rows > 0) and GEAR_STORAGE_REC_TABLE_HDR or 0
    local rowsOverflow = (#rows * rowH + hdrExtra) > viewportH
    local storageLane = ns.GearUI_ResolveStorageRecLane(storageBarW, rowsOverflow)

    local contentW = ns.GearUI_ResolveStorageRecContentWidth(storageW, storagePad, storageLane)

    local paintTok = (self.GetGearStorageFindingsDedupeToken and self:GetGearStorageFindingsDedupeToken()) or "0"
    paintTok = paintTok .. ":" .. tostring(#rows) .. ":" .. (rowsOverflow and "1" or "0") .. ":" .. tostring(math.floor(contentW + 0.5))
    -- Never short-circuit when #rows==0: otherwise we can skip repainting after "Scanning…" while the
    -- paint token matches the last empty-state paint, leaving the recommendations panel stuck.
    if recContent._gearRecForceNextPaint then
        host._lastGearRecPaintTok = nil
        recContent._gearRecForceNextPaint = nil
    end
    if host._lastGearRecPaintTok == paintTok and #rows > 0 then
        WarbandNexus:GearStoragePanelDebug("Redraw EXIT true (dedupe: same paintTok, rows>0)")
        return true
    end

    local scanShownAt = mf._gearStorageScanningShownAt
    if scanShownAt then
        local elapsed = GetTime() - scanShownAt
        if elapsed < GEAR_STORAGE_SCANNING_MIN_DISPLAY_SEC then
            if mf._gearStorageScanningMinPaintTimer and mf._gearStorageScanningMinPaintTimer.Cancel then
                mf._gearStorageScanningMinPaintTimer:Cancel()
            end
            local wantK, wantG, wantT = expectedCanonKey, expectedDrawGen, trustEquipSigWhenInvMiss
            local delay = GEAR_STORAGE_SCANNING_MIN_DISPLAY_SEC - elapsed
            mf._gearStorageScanningMinPaintTimer = C_Timer.NewTimer(delay, function()
                mf._gearStorageScanningMinPaintTimer = nil
                if wantG ~= (ns._gearTabDrawGen or 0) then return end
                if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
                WarbandNexus:RedrawGearStorageRecommendationsOnly(wantK, wantG, wantT)
            end)
            WarbandNexus:GearStoragePanelDebug(("Redraw defer final paint %.3fs (min scanning display)"):format(delay))
            return true
        end
    end
    mf._gearStorageScanningShownAt = nil

    stStart("Gear_StorageRec_paint")
    recScroll:ClearAllPoints()
    recScroll:SetPoint("TOPLEFT", storagePanel, "TOPLEFT", storagePad, -storageHeaderH)
    recScroll:SetPoint("BOTTOMRIGHT", storagePanel, "BOTTOMRIGHT", -storageLane, storagePad)
    recScroll._wnKeepScrollLane = rowsOverflow or nil
    if sbCol then
        if rowsOverflow then sbCol:Show() else sbCol:Hide() end
    end
    if sbCol and recScroll and ns.UI and ns.UI.Factory and ns.UI.Factory.EnsureScrollBarColumnSync then
        ns.UI.Factory:EnsureScrollBarColumnSync(recScroll, sbCol, { width = storageBarW, gap = 2 })
    elseif sbCol and recScroll.ScrollBar and ns.UI and ns.UI.Factory and ns.UI.Factory.PositionScrollBarInContainer then
        recScroll.ScrollBar._wnOwningScrollFrame = recScroll
        ns.UI.Factory:PositionScrollBarInContainer(recScroll.ScrollBar, sbCol, 0)
    end

    ClearGearRecScrollContent(recContent)

    recContent:SetWidth(contentW)
    local headerExtra = 0
    if #rows > 0 then
        recContent._gearRecHasHeader = true
        PaintGearStorageRecColumnHeader(recContent, contentW)
        headerExtra = GEAR_STORAGE_REC_TABLE_HDR
    else
        recContent._gearRecHasHeader = nil
    end
    recContent:SetHeight(math.max(#rows * rowH + headerExtra, viewportH))

    if #rows == 0 then
        local empty = ns.GearUI_AcquireGearRecStatusFont(recContent)
        empty:SetText(GetLocalizedText("GEAR_STORAGE_EMPTY", "No transferable stash upgrade beats your equipped items for these slots."))
        ns.UI_SetTextColorRole(empty, "Dim")
        WarbandNexus:GearStoragePanelDebug("Redraw painted EMPTY list (0 upgrade rows after filter)")
    elseif AcquireStorageRow then
        stStop("Gear_StorageRec_paint")
        local function onRowsPainted()
            host._lastGearRecPaintTok = paintTok
            TryDismissGearContentVeil(mf, expectedDrawGen)
            stStart("Gear_StorageRec_sig")
            local mfSig = self.UI and self.UI.mainFrame
            if mfSig and self.GetGearPopulateSignatureFromDrawCaches then
                local curForSig = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(expectedCanonKey)) or {}
                local upForSig = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(expectedCanonKey)) or {}
                mfSig._gearPopulateContentSig = self:GetGearPopulateSignatureFromDrawCaches(gearData, curForSig, upForSig)
            elseif mfSig and self.GetGearPopulateSignature then
                mfSig._gearPopulateContentSig = self:GetGearPopulateSignature()
            end
            stStop("Gear_StorageRec_sig")
        end
        if #rows > 16 then
            PaintGearStorageRowsBatched(recContent, recScroll, rows, contentW, rowH, charData, expectedDrawGen, onRowsPainted)
        else
            local itemTooltipContext = BuildGearTabItemTooltipContext(charData)
            local viewerClass = charData and charData.classFile
            for i = 1, #rows do
                local r = rows[i]
                local line = AcquireStorageRow(recContent, contentW, math.max(1, rowH - 2))
                if line then
                    PaintGearStorageRecommendationRow(line, i, rowH, contentW, r, itemTooltipContext, viewerClass)
                end
            end
            if recScroll and ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
                ns.UI.Factory:UpdateScrollBarVisibility(recScroll)
            end
            onRowsPainted()
        end
        WarbandNexus:GearStoragePanelDebug(("Redraw painted ROWS sync path count=%d"):format(#rows))
        return true
    end

    if recScroll and ns.UI.Factory and ns.UI.Factory.UpdateScrollBarVisibility then
        ns.UI.Factory:UpdateScrollBarVisibility(recScroll)
    end
    if recScroll and recScroll.SetVerticalScroll then
        recScroll:SetVerticalScroll(0)
    end

    host._lastGearRecPaintTok = paintTok
    stStop("Gear_StorageRec_paint")

    stStart("Gear_StorageRec_sig")
    local mfSig = self.UI and self.UI.mainFrame
    if mfSig and self.GetGearPopulateSignatureFromDrawCaches then
        local curForSig = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(expectedCanonKey)) or {}
        local upForSig = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(expectedCanonKey)) or {}
        mfSig._gearPopulateContentSig = self:GetGearPopulateSignatureFromDrawCaches(gearData, curForSig, upForSig)
    elseif mfSig and self.GetGearPopulateSignature then
        mfSig._gearPopulateContentSig = self:GetGearPopulateSignature()
    end
    stStop("Gear_StorageRec_sig")
    WarbandNexus:GearStoragePanelDebug(("Redraw DONE ok=true rows=%d emptyState=%s"):format(#rows, tostring(#rows == 0)))
    return true
end

--- Minimal slot snapshot from live inventory (equip events before DB read catches up).
---@return table|nil

--- Post-DrawGearTab quiet coalesces populate storms; equip-sig / item-metadata narrow paths bypass (audit P2).
---@return boolean
local function IsGearTabPopulateQuiet()
    if ns._gearStorageAllowEquipSigInvBypass then return false end
    local untilT = ns._gearTabPopulateQuietUntil
    return untilT ~= nil and GetTime() < untilT
end

function WarbandNexus:IsGearTabPopulateQuiet()
    return IsGearTabPopulateQuiet()
end

--- Paperdoll slot refresh during first-paint quiet / yielded storage scan causes socket/enchant flicker.
---@param bypassQuiet boolean|nil When true, allow slot refresh during populate quiet (not yield/defer chain).
---@return boolean
local function ShouldDeferGearPaperdollSlotRefresh(bypassQuiet)
    if ns._gearStorageYieldCo then return true end
    if not bypassQuiet and IsGearTabPopulateQuiet() then return true end
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if mf and mf._gearDeferChainActive then return true end
    return false
end

--- Refresh upgrade arrows + track labels after currency/gold changes (no full Gear PopulateContent).
---@return boolean handled
--- Stats + currencies card: debounced in-place repaint after equip / upgrade / currency / rating changes.
--- Deferred so the services' own listeners for the same message (currency cache invalidation, gear scan)
--- run first; a row-count change falls back to a full Gear paint.
local GEAR_SIDE_CARD_REFRESH_DELAY = 0.15
local gearSideCardTimer = nil
function WarbandNexus:ScheduleGearSideCardRefresh()
    local mf = self.UI and self.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "gear" then return end
    if gearSideCardTimer then gearSideCardTimer:Cancel() end
    gearSideCardTimer = C_Timer.NewTimer(GEAR_SIDE_CARD_REFRESH_DELAY, function()
        gearSideCardTimer = nil
        if not mf:IsShown() or mf.currentTab ~= "gear" then return end
        if ns.GearUI_RefreshGearSideCard and ns.GearUI_RefreshGearSideCard(mf) then return end
        self:SendMessage(ns.Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, { tab = "gear", skipCooldown = true })
    end)
end

function WarbandNexus:TryRefreshGearUpgradeEconomy()
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return false end
    self:ScheduleGearSideCardRefresh()
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return false end
    local card = mf._gearPaperdollCard
    if not card or not card._gearSlotInspectList or #card._gearSlotInspectList == 0 then return false end
    local canon = mf._gearPopulateCanonKey
    if not canon then return false end
    if self.InvalidatePersistedUpgradeInfoCacheForChar then
        self:InvalidatePersistedUpgradeInfoCacheForChar(canon)
    end
    local gearData = (self.GetEquippedGear and self:GetEquippedGear(canon)) or nil
    if gearData and self.OverlayLiveEquippedIlvlOnGearData then
        self:OverlayLiveEquippedIlvlOnGearData(gearData)
    end
    return self:TryRefreshGearEquipSlotsOnly({ charKey = canon, refreshAllSlots = true, forcePaperdoll = true }) == true
end

--- In-place paperdoll slot refresh after equip/unequip (no full tab teardown).
---@return boolean ok
---@return boolean|nil needFollowUp When true, PLAYER_EQUIPMENT_CHANGED path should retry next tick (live link lag viewing current character).
function WarbandNexus:TryRefreshGearEquipSlotsOnly(payload)
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return false end
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return false end
    -- Storage scan / staged paperdoll defer must not block equip-slot visuals: icons read DB + live inventory only.

    local card = mf._gearPaperdollCard
    if not card or not card._gearSlotInspectList or #card._gearSlotInspectList == 0 then return false end
    if not card.GetParent or not card:GetParent() then return false end
    if not (payload and payload.forcePaperdoll) then
        local bypassQuiet = payload and payload.bypassPopulateQuiet
        if not bypassQuiet and ns._gearStorageAllowEquipSigInvBypass then
            bypassQuiet = true
        end
        if ShouldDeferGearPaperdollSlotRefresh(bypassQuiet) then
            return false
        end
    end

    local canon = mf._gearPopulateCanonKey
    if not canon then return false end
    local rawSel = selectedCharKey or GetSelectedCharKey()
    local selCanon = (ns.Utilities and ns.Utilities.GetCanonicalCharacterKey) and ns.Utilities:GetCanonicalCharacterKey(rawSel) or rawSel
    if selCanon ~= canon then return false end

    local currentKey = (self.GetCurrentGearStorageKey and self:GetCurrentGearStorageKey())
        or (ns.Utilities and ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(WarbandNexus))
    local currentCanon = currentKey and ((ns.Utilities and ns.Utilities.GetCanonicalCharacterKey) and ns.Utilities:GetCanonicalCharacterKey(currentKey) or currentKey) or nil
    if currentCanon and canon ~= currentCanon then
        return false
    end
    local isViewingCurrent = currentCanon and canon == currentCanon

    local refreshSet = {}
    if payload and payload.refreshAllSlots then
        local gearSlots = ns.GEAR_SLOTS
        if gearSlots then
            for si = 1, #gearSlots do
                refreshSet[gearSlots[si].id] = true
            end
        end
    else
        local slotFilter = payload and payload.slotIDs
        if not slotFilter or #slotFilter == 0 then
            return false
        end
        for i = 1, #slotFilter do
            local sid = tonumber(slotFilter[i])
            if sid then refreshSet[sid] = true end
        end
    end
    for sid in pairs(refreshSet) do
        local partner = ns.GEAR_PAPERDOLL.GEAR_REFRESH_PAIR_SLOTS[sid]
        if partner then refreshSet[partner] = true end
    end
    if not next(refreshSet) then return false end

    local gearData = (self.GetEquippedGear and self:GetEquippedGear(canon)) or nil
    local slots = gearData and gearData.slots
    if not slots then
        if not isViewingCurrent then return false end
        slots = {}
    elseif not next(slots) and not isViewingCurrent then
        return false
    end

    if isViewingCurrent and gearData and self.OverlayLiveEquippedIlvlOnGearData then
        self:OverlayLiveEquippedIlvlOnGearData(gearData)
    end
    if isViewingCurrent and self.InvalidatePersistedUpgradeInfoCacheForChar then
        self:InvalidatePersistedUpgradeInfoCacheForChar(canon)
    end

    local upgradeInfo = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(canon)) or {}
    local currencies = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(canon)) or {}
    local currencyAmounts = BuildGearCurrencyAmounts(currencies)
    EnrichUpgradeInfoWithAffordability(upgradeInfo, currencyAmounts)

    local slotList = card._gearSlotInspectList
    local refreshed = {}
    local needFollowUp = false
    local sawRefreshTarget = false
    for si = 1, #slotList do
        local sb = slotList[si]
        local slotID = sb and sb._slotID
        if sb and slotID and refreshSet[slotID] and sb._gearApplySlotVisual then
            sawRefreshTarget = true
            sb._gearUpgradeInfo = upgradeInfo
            sb._gearCurrencyAmounts = currencyAmounts
            -- Prefer live inventory when viewing the logged-in character so ring/weapon swaps
            -- never paint stale/empty DB rows before ScanEquippedGear's debounced write lands.
            local liveSnap
            if isViewingCurrent then
                liveSnap = ns.GearUI_BuildLiveEquippedSlotSnapshot(slotID)
            end
            local slotData
            if isViewingCurrent then
                -- Same merge as the full paint: a live-only snapshot has no upgrade tier, and Sync then
                -- re-guessed it from ilvl (Hero 6/6 == Myth 2/6) and flashed an upgrade arrow until the
                -- next full paint hid it again.
                local persistedSlot = slots and slots[slotID]
                slotData = (liveSnap and ns.GearUI_MergeLiveEquippedSlot
                    and ns.GearUI_MergeLiveEquippedSlot(persistedSlot, liveSnap)) or liveSnap or persistedSlot
            else
                slotData = slots and slots[slotID]
            end
            local quality = (slotData and slotData.quality) or 0
            local up = upgradeInfo[slotID]
            if up and slotData and ns.Gear_SyncUpgradeEntryFromSlot then
                up = ns.Gear_SyncUpgradeEntryFromSlot(up, slotData) or up
                upgradeInfo[slotID] = up
            end
            local arrowDisplay = up and GetUpgradeArrowDisplay and GetUpgradeArrowDisplay(up, currencyAmounts)
            if up then up.upgradeArrowDisplay = arrowDisplay end
            local showUpgradeArrow = arrowDisplay == "green"
            local canAffordGreen = showUpgradeArrow
            local notUpgradeable = false
            if slotData and slotData.notUpgradeable then
                notUpgradeable = true
            elseif up and up.notUpgradeable then
                notUpgradeable = true
            end
            local trackText = ns.GearUI_GetSlotTrackText(upgradeInfo, slotID, quality, currencyAmounts, slotData)
            local bypassDiff = isViewingCurrent and not liveSnap
                and (ns.GearUI_GearSlotHasInspectableItemLink(slotData) or ns.GearUI_GearSlotHasInspectableItemLink(sb._slotDataRef))
            if bypassDiff then
                needFollowUp = true
            end
            if not bypassDiff and ns.GearUI_GearSlotPaperdollVisualEquals(sb, slotData, showUpgradeArrow, trackText, notUpgradeable) then
                -- No-op: visuals already match (avoids texture churn + deferred inspect storms).
            else
                sb:_gearApplySlotVisual(slotData, canAffordGreen, trackText, notUpgradeable)
                refreshed[#refreshed + 1] = sb
            end
        end
    end
    if #refreshed == 0 then
        if not sawRefreshTarget then
            return false
        end
        return true, needFollowUp
    end

    C_Timer.After(0, function()
        if not mf or mf.currentTab ~= "gear" then return end
        if not card or not card.GetParent or not card:GetParent() then return end
        for ri = 1, #refreshed do
            local sb = refreshed[ri]
            if sb and sb._needsDeferredInspect then
                ns.GearUI_GearSlotApplyDeferredEnchantGemInspect(sb)
            end
        end
    end)

    local db = self.db and self.db.global
    local charData = db and db.characters[canon]
    local avgIlvl = charData and charData.itemLevel or 0
    local ilvlFrame = ns._gearIlvlFrame
    if ilvlFrame and ilvlFrame._label and avgIlvl and avgIlvl > 0 then
        ilvlFrame._label:SetText((FormatFloat2(avgIlvl) or tostring(avgIlvl)) .. " " .. GetLocalizedText("ILVL_SHORT_LABEL", "iLvl"))
        ilvlFrame:Show()
    end

    gearData = (self.GetEquippedGear and self:GetEquippedGear(canon)) or gearData
    if self.GetGearPopulateSignatureFromDrawCaches then
        mf._gearPopulateContentSig = self:GetGearPopulateSignatureFromDrawCaches(gearData, currencies, upgradeInfo)
    elseif self.GetGearPopulateSignature then
        mf._gearPopulateContentSig = self:GetGearPopulateSignature()
    end
    return true, needFollowUp
end

--- After equip-only updates: repaint Recommended from cached bag findings + fresh equipped gear (no full storage scan).
---@return boolean ok
function WarbandNexus:TryRedrawGearStorageRecAfterEquipChange(expectedCanonKey, expectedDrawGen)
    if not WarbandNexus:IsGearStorageRecommendationsEnabled() then return false end
    if not expectedCanonKey or not expectedDrawGen then return false end
    if self.IsGearStorageScanInFlightForCanon and self:IsGearStorageScanInFlightForCanon(expectedCanonKey) then
        if self.NotifyGearStorageEquipChanged then
            self:NotifyGearStorageEquipChanged(expectedCanonKey)
        end
        local mf = self.UI and self.UI.mainFrame
        local host = mf and mf._gearStorageRecHost
        if host and host.recContent and host.drawGen == expectedDrawGen then
            ShowGearStorageScanningInRecContent(host.recContent)
        end
        return true
    end
    if ns._gearStorageDeferAwaiting then return false end
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return false end
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return false end
    if not mf._gearStorageRecHost or mf._gearStorageRecHost.drawGen ~= expectedDrawGen then return false end
    if not self.RedrawGearStorageRecommendationsOnly then return false end
    return self:RedrawGearStorageRecommendationsOnly(expectedCanonKey, expectedDrawGen, false) == true
end

--- Live paperdoll repaint from equipment events before debounced ScanEquippedGear / WN_GEAR_UPDATED.
--- Inventory APIs can lag PLAYER_EQUIPMENT_CHANGED by a frame; we coalesce paired slots and retry.
function WarbandNexus:TryRefreshGearEquipSlotsImmediate(changedSlotID)
    if not changedSlotID or type(changedSlotID) ~= "number" then return end
    local sid = math.floor(changedSlotID)
    if sid < 1 or sid > 17 then return end
    local slotIDs = { sid }
    local partner = ns.GEAR_PAPERDOLL.GEAR_REFRESH_PAIR_SLOTS[sid]
    if partner then
        slotIDs[#slotIDs + 1] = partner
    end
    local pl = { slotIDs = slotIDs, forcePaperdoll = true }
    local function run()
        if WarbandNexus.TryRefreshGearEquipSlotsOnly then
            return WarbandNexus:TryRefreshGearEquipSlotsOnly(pl)
        end
        return false
    end
    local ok1, follow1 = run()
    if C_Timer and C_Timer.After then
        if (not ok1) or follow1 then
            C_Timer.After(0, function()
                run()
            end)
        end
    end
end

--- One-shot refresh of all gear-tab paperdoll slot icons (after item cache resolves).
function WarbandNexus:TryRefreshAllGearEquipSlotIcons()
    if self.TryRefreshGearEquipSlotsOnly then
        self:TryRefreshGearEquipSlotsOnly({
            slotIDs = GEAR_PAPERDOLL_REFRESH_SLOT_IDS,
            bypassPopulateQuiet = true,
        })
    end
end

--- Item-level-only refresh (no PopulateContent): paperdoll ilvl badge + populate signature.
---@return boolean ok true when the gear tab was showing that character and the badge was refreshed
function WarbandNexus:TryRefreshGearTabItemLevelOnly(charKeyFromMsg)
    if not charKeyFromMsg or charKeyFromMsg == "" then return false end
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return false end
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return false end
    local U = ns.Utilities
    local viewCanon = mf._gearPopulateCanonKey
    if not viewCanon then return false end
    local msgCanon = (U and U.GetCanonicalCharacterKey) and U:GetCanonicalCharacterKey(charKeyFromMsg) or charKeyFromMsg
    local gCanon = (U and U.GetCanonicalCharacterKey) and U:GetCanonicalCharacterKey(viewCanon) or viewCanon
    if not msgCanon or not gCanon or msgCanon ~= gCanon then return false end

    local db = self.db and self.db.global
    local charData = db and db.characters and db.characters[gCanon]
    local avgIlvl = charData and charData.itemLevel or 0
    local ilvlFrame = ns._gearIlvlFrame
    if ilvlFrame and ilvlFrame._label and avgIlvl and avgIlvl > 0 then
        ilvlFrame._label:SetText((FormatFloat2(avgIlvl) or tostring(avgIlvl)) .. " " .. GetLocalizedText("ILVL_SHORT_LABEL", "iLvl"))
        ilvlFrame:Show()
    end

    local gearData = (self.GetEquippedGear and self:GetEquippedGear(gCanon)) or nil
    local currencies = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(gCanon)) or {}
    local upgradeInfo = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(gCanon)) or {}
    if self.GetGearPopulateSignatureFromDrawCaches then
        mf._gearPopulateContentSig = self:GetGearPopulateSignatureFromDrawCaches(gearData, currencies, upgradeInfo)
    elseif self.GetGearPopulateSignature then
        mf._gearPopulateContentSig = self:GetGearPopulateSignature()
    end
    return true
end

--- Prefer narrow storage-row repaint (no full PopulateContent) when item cache warms on Gear.
---@return boolean ok
function WarbandNexus:TryGearStorageRedrawOnly()
    if not WarbandNexus:IsGearStorageRecommendationsEnabled() then return false end
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return false end
    if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return false end
    if ns._gearStorageDeferAwaiting or ns._gearStorageYieldCo or mf._gearDeferChainActive then
        return false
    end
    local rawSel = selectedCharKey or GetSelectedCharKey()
    if not rawSel then return false end
    local canon = (ns.Utilities and ns.Utilities.GetCanonicalCharacterKey) and ns.Utilities:GetCanonicalCharacterKey(rawSel) or rawSel
    local gen = ns._gearTabDrawGen or 0
    if not self.RedrawGearStorageRecommendationsOnly then return false end
    return self:RedrawGearStorageRecommendationsOnly(canon, gen, true) == true
end

-- CHARACTER SELECTOR  (dropdown button)

-- Singleton dropdown frames (reused to avoid frame buildup)
local gearCharDropdownMenu = nil
local gearCharDropdownBg   = nil
local gearCharSelectorBtn  = nil
local gearHideFilterBtn    = nil
local gearCharDropdownEntryPool = {}
local gearAccentChrome = {}

local function ApplyGearControlChromeIdle(btn)
    if not btn then return end
    if btn._wnBlizzardButton then return end
    if ns.UI_CanApplyCustomChrome and not ns.UI_CanApplyCustomChrome(btn) then return end
    if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() then
        if btn.SetBackdrop then
            pcall(btn.SetBackdrop, btn, nil)
        end
        return
    end
    local bg = (ns.UI_GetControlChromeBackdrop and ns.UI_GetControlChromeBackdrop())
        or COLORS.bgCard or COLORS.bgLight or COLORS.bg
    -- Same stroke as title-toolbar buttons (accent @ 0.6) so selector and Hide match.
    local border = COLORS.accent or { 0.5, 0.5, 0.5 }
    local borderA = 0.6
    if ApplyVisuals then
        ApplyVisuals(btn, bg, { border[1], border[2], border[3], borderA })
    elseif btn.SetBackdropColor then
        btn:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
        if btn.SetBackdropBorderColor then
            btn:SetBackdropBorderColor(border[1], border[2], border[3], borderA)
        end
    end
end

local function WireGearControlChromeHover(btn)
    if not btn then return end
    if btn._wnBlizzardButton then return end
    btn:SetScript("OnEnter", function(self)
        if ns.UI_CanApplyCustomChrome and not ns.UI_CanApplyCustomChrome(self) then return end
        local hover = (ns.UI_GetControlChromeHoverBackdrop and ns.UI_GetControlChromeHoverBackdrop())
            or COLORS.surfaceRowEven or COLORS.bgLight or COLORS.bg
        local border = COLORS.accent or { 0.5, 0.5, 0.5 }
        if ApplyVisuals then
            ApplyVisuals(self, hover, { border[1], border[2], border[3], 0.85 })
        elseif self.SetBackdropBorderColor then
            self:SetBackdropBorderColor(border[1], border[2], border[3], 0.85)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        ApplyGearControlChromeIdle(self)
    end)
end

local function RegisterGearAccentChrome(btn)
    if btn then
        gearAccentChrome[#gearAccentChrome + 1] = btn
    end
end

local function ApplyGearDropdownMenuChrome(menu)
    if not menu then return end
    if ns.UI_CanApplyCustomChrome and not ns.UI_CanApplyCustomChrome(menu) then return end
    if ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome() then
        if ns.UI_ApplyBlizzardPanelBackdrop then
            local panelBg = (ns.UI_CLASSIC_SURFACE_VARIANT and ns.UI_CLASSIC_SURFACE_VARIANT.bgCard)
                or { 0, 0, 0, 0.85 }
            ns.UI_ApplyBlizzardPanelBackdrop(menu, panelBg)
        end
        return
    end
    local shell = (ns.UI_GetDropdownMenuBackdrop and ns.UI_GetDropdownMenuBackdrop())
        or (ns.UI_GetExternalShellBackdrop and ns.UI_GetExternalShellBackdrop())
        or COLORS.bg or COLORS.bgCard
    local border = (ns.UI_GetBorderStrokeColor and ns.UI_GetBorderStrokeColor())
        or COLORS.border or COLORS.borderLight or { 0.35, 0.35, 0.38, 1 }
    local borderA = (ns.UI_IsLightMode and ns.UI_IsLightMode()) and 0.45 or 0.55
    if ApplyVisuals then
        ApplyVisuals(menu, shell, { border[1], border[2], border[3], borderA })
    elseif menu.SetBackdropColor then
        menu:SetBackdropColor(shell[1], shell[2], shell[3], shell[4] or 0.98)
        if menu.SetBackdropBorderColor then
            menu:SetBackdropBorderColor(border[1], border[2], border[3], borderA)
        end
    end
end

local function RefreshGearHideFilterMenuRows()
    local btn = gearHideFilterBtn
    local menu = btn and btn._menu
    if not menu or not menu:IsShown() then return end
    local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    local cur = GetLowLevelHideThreshold(profile)
    local children = { menu:GetChildren() }
    for i = 1, #children do
        local row = children[i]
        if row and row.SetBackdropColor and row._wnHideThreshold then
            local bgColor = (ns.UI_GetDropdownRowBackdrop and ns.UI_GetDropdownRowBackdrop(row._wnHideThreshold == cur))
                or COLORS.surfaceRowOdd or COLORS.bgLight or COLORS.bg
            row:SetBackdropColor(bgColor[1], bgColor[2], bgColor[3], bgColor[4] or 1)
        end
    end
end

local function GearDimMarkup(text)
    return (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Dim") or HEX.dim) .. text .. "|r"
end

local GEAR_CHAR_SEP = GearDimMarkup(" | ")

--- Max pixel width of colored character names (for aligned name column).
local function MeasureGearCharNameColumnWidth(chars, measureFs)
    local maxW = 0
    for i = 1, #chars do
        local c = chars[i].data
        local hex = GetClassHex(c.classFile)
        -- Printed name: Forever names are two words ("Elementalist Vhorzen").
        local nm = ns.CharDisplayName(c, chars[i].key or "") or ""
        measureFs:SetText("|cff" .. hex .. nm .. "|r")
        maxW = math.max(maxW, measureFs:GetStringWidth())
    end
    return maxW
end

--- Max pixel width of the realm column text (Forever shows a short "PvE"/"PvP" tag).
local function MeasureGearCharRealmColumnWidth(chars, measureFs)
    local U = ns.Utilities
    local maxW = 0
    for i = 1, #chars do
        local r = chars[i].data and chars[i].data.realm
        if type(r) == "string" and r ~= "" then
            measureFs:SetText((U and U.FormatRealmName and U:FormatRealmName(r)) or r)
            maxW = math.max(maxW, measureFs:GetStringWidth())
        end
    end
    return maxW
end

--- Name column width: wide enough for the longest name; the realm keeps only what it needs
--- (up to a readable minimum), so a short realm tag never truncates the name.
local function ComputeGearCharNameColW(chars, measureFs, textBudget)
    if textBudget < 56 then
        return math.max(36, math.floor(textBudget * 0.38))
    end
    local raw = MeasureGearCharNameColumnWidth(chars, measureFs) + 6
    local realmNeed = math.min(102, MeasureGearCharRealmColumnWidth(chars, measureFs) + 6)
    local sepReserve = 22
    local cap = math.max(52, textBudget - realmNeed - sepReserve)
    return math.min(math.max(raw, 48), cap)
end

--- Two fontstrings: fixed-width name column, then separator, then realm (remaining width).
local function LayoutGearCharNameRealmColumns(parent, nameColW, leftPad, arrowReserve)
    local nm = parent._nameLabel
    local sp = parent._sepLabel
    local rm = parent._realmLabel
    if not nm or not sp or not rm then return end
    nm:ClearAllPoints()
    sp:ClearAllPoints()
    rm:ClearAllPoints()
    nm:SetWidth(nameColW)
    nm:SetJustifyH("LEFT")
    nm:SetWordWrap(false)
    nm:SetPoint("LEFT", parent, "LEFT", leftPad, 0)
    nm:SetPoint("TOP", parent, "TOP", 0, 0)
    nm:SetPoint("BOTTOM", parent, "BOTTOM", 0, 0)
    sp:SetText(GEAR_CHAR_SEP)
    sp:SetWidth(20)
    sp:SetJustifyH("CENTER")
    sp:SetPoint("LEFT", nm, "RIGHT", 0, 0)
    sp:SetPoint("TOP", parent, "TOP", 0, 0)
    sp:SetPoint("BOTTOM", parent, "BOTTOM", 0, 0)
    rm:SetJustifyH("LEFT")
    rm:SetWordWrap(false)
    rm:SetPoint("LEFT", sp, "RIGHT", 2, 0)
    rm:SetPoint("RIGHT", parent, "RIGHT", -arrowReserve, 0)
    rm:SetPoint("TOP", parent, "TOP", 0, 0)
    rm:SetPoint("BOTTOM", parent, "BOTTOM", 0, 0)
end

local function EnsureGearSelectorColumnLabels(btn)
    if btn._nameLabel then return end
    if btn._label then
        btn._label:Hide()
        btn._label = nil
    end
    btn._nameLabel = FontManager:CreateFontString(btn, GFR("gearCharSelector"), "OVERLAY")
    btn._sepLabel = FontManager:CreateFontString(btn, GFR("gearCharSelector"), "OVERLAY")
    btn._realmLabel = FontManager:CreateFontString(btn, GFR("gearCharSelector"), "OVERLAY")
    btn._measureFs = FontManager:CreateFontString(btn, GFR("gearCharSelector"), "ARTWORK")
    btn._measureFs:SetAlpha(0)
    btn._measureFs:SetPoint("TOPLEFT", btn, "TOPLEFT", -4000, 0)
end

local function EnsureGearEntryColumnLabels(entryBtn)
    if entryBtn._nameLabel then return end
    if entryBtn._label then
        entryBtn._label:Hide()
        entryBtn._label = nil
    end
    entryBtn._nameLabel = FontManager:CreateFontString(entryBtn, GFR("gearCharSelector"), "OVERLAY")
    entryBtn._sepLabel = FontManager:CreateFontString(entryBtn, GFR("gearCharSelector"), "OVERLAY")
    entryBtn._realmLabel = FontManager:CreateFontString(entryBtn, GFR("gearCharSelector"), "OVERLAY")
end

--- Close Gear character picker and Hide-filter flyout when main addon frame hides (menus parent to UIParent).
---@return boolean closed
function ns.HideGearToolbarDropdowns()
    local closed = false
    if gearCharDropdownMenu and gearCharDropdownMenu:IsShown() then
        gearCharDropdownMenu:Hide()
        closed = true
    end
    if gearCharDropdownBg and gearCharDropdownBg:IsShown() then
        gearCharDropdownBg:Hide()
        closed = true
    end
    if gearHideFilterBtn then
        if gearHideFilterBtn._menu and gearHideFilterBtn._menu:IsShown() then
            gearHideFilterBtn._menu:Hide()
            closed = true
        end
        if gearHideFilterBtn._catcher and gearHideFilterBtn._catcher:IsShown() then
            gearHideFilterBtn._catcher:Hide()
            closed = true
        end
    end
    return closed
end

function ns.HideGearCharacterDropdown()
    ns.HideGearToolbarDropdowns()
end

local function CreateCharacterSelector(parent, currentCharKey, yOffset)
    local chars  = GetTrackedCharacters()
    if #chars == 0 then return nil, yOffset end

    local COLORS = ns.UI_COLORS
    local accent = COLORS.accent
    local SCROLL_COL_EST = (ns.UI_GetScrollbarColumnWidth and ns.UI_GetScrollbarColumnWidth()) or 26
    local MENU_EDGE_EST = 4

    local btn = gearCharSelectorBtn
    if not btn then
        local useBlizzardBtn = ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome()
        if useBlizzardBtn then
            btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            btn._wnBlizzardButton = true
        else
            btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
            btn:SetBackdrop({
                bgFile   = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8",
                edgeSize = (ns.UI_GetBorderThickness and ns.UI_GetBorderThickness(btn)) or 1,
                insets   = { left = 0, right = 0, top = 0, bottom = 0 },
            })
        end
        btn:SetHeight(GEAR_CHAR_SELECTOR_HEIGHT)

        EnsureGearSelectorColumnLabels(btn)

        if not useBlizzardBtn then
            local arrow = btn:CreateTexture(nil, "ARTWORK")
            arrow:SetSize(12, 12)
            arrow:SetPoint("RIGHT", -5, 0)
            ns.UI_SetIcon(arrow, "arrow_right")
        end

        local hi = btn:CreateTexture(nil, "HIGHLIGHT")
        hi:SetAllPoints()
        local hiA = (ns.UI_IsLightMode and ns.UI_IsLightMode()) and 0.06 or 0.08
        hi:SetColorTexture(1, 1, 1, hiA)

        btn.isPersistentRowElement = true
        RegisterGearAccentChrome(btn)
        gearCharSelectorBtn = btn
    end

    EnsureGearSelectorColumnLabels(btn)

    btn:SetParent(parent)
    btn:ClearAllPoints()
    btn:SetHeight(GEAR_CHAR_SELECTOR_HEIGHT)
    btn:SetWidth(GEAR_CHAR_SELECTOR_WIDTH)
    ApplyGearControlChromeIdle(btn)

    local function SetLabelToChar(charKey)
        local db    = WarbandNexus.db and WarbandNexus.db.global
        local cData = db and db.characters and db.characters[charKey]
        local nm = btn._nameLabel
        local rm = btn._realmLabel
        if not nm then return end
        if cData and (cData.name and cData.name ~= "") then
            local hex   = GetClassHex(cData.classFile)
            local namePart = "|cff" .. hex .. (ns.CharDisplayName(cData, cData.name) or "") .. "|r"
            nm:SetText(namePart)
            ns.UI_SetTextColorRole(nm, "Bright")
            local realm = cData.realm and cData.realm ~= "" and cData.realm or nil
            if realm and rm then
                local realmShown = (ns.Utilities and ns.Utilities.FormatRealmName and ns.Utilities:FormatRealmName(realm)) or realm
                rm:SetText(realmShown)
                ns.UI_SetTextColorRole(rm, "Muted")
            elseif rm then
                rm:SetText("")
            end
        elseif charKey and charKey ~= "" then
            nm:SetText(charKey)
            ns.UI_SetTextColorRole(nm, "Bright")
            if rm then rm:SetText("") end
        else
            nm:SetText("")
            if rm then rm:SetText("") end
        end
    end

    -- Shared text budget: selector row and list rows use the same inner width as the scroll child
    -- (outer width minus left/right menu edges, scrollbar column, gap, and entry horizontal padding).
    local function RefreshSelectorColumns(charList)
        local list = charList or GetTrackedCharacters()
        if #list == 0 or not btn._measureFs then return end
        local btnW = math.max(1, btn:GetWidth())
        local scrollFrameW = btnW - 2 * MENU_EDGE_EST - SCROLL_COL_EST - 2
        local entryHPad = 12
        local rowTextBudget = math.max(56, scrollFrameW - entryHPad)
        local selectorLeftPad = 8
        local selectorArrowReserve = 22
        local selectorTextBudget = math.max(56, btnW - selectorLeftPad - selectorArrowReserve)
        local textBudget = math.max(56, math.min(rowTextBudget, selectorTextBudget))
        local nameColW = ComputeGearCharNameColW(list, btn._measureFs, textBudget)
        LayoutGearCharNameRealmColumns(btn, nameColW, selectorLeftPad, selectorArrowReserve)
        for i = 1, #gearCharDropdownEntryPool do
            local eb = gearCharDropdownEntryPool[i]
            if eb and eb._nameLabel then
                LayoutGearCharNameRealmColumns(eb, nameColW, 6, 6)
            end
        end
    end

    RefreshSelectorColumns(chars)
    SetLabelToChar(currentCharKey)

    -- Dropdown: reuse singleton menu and bg to avoid frame buildup
    btn:SetScript("OnClick", function(self)
        local fullList = GetTrackedCharacters()
        if #fullList == 0 then return end

        local menu = gearCharDropdownMenu
        local bg   = gearCharDropdownBg

        if not menu then
            menu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
            menu:SetFrameStrata("FULLSCREEN_DIALOG")
            menu:SetFrameLevel(500)
            menu:SetWidth(GEAR_CHAR_SELECTOR_WIDTH)
            ApplyGearDropdownMenuChrome(menu)
            gearCharDropdownMenu = menu
        end
        if not bg then
            bg = GearFact:CreateButton(UIParent, 64, 64, true)
            bg:SetAllPoints()
            bg:SetFrameStrata("FULLSCREEN_DIALOG")
            bg:SetFrameLevel(499)
            bg:SetScript("OnClick", function()
                menu:Hide()
                bg:Hide()
            end)
            gearCharDropdownBg = bg
        end

        local ENTRY_H = GEAR_CHAR_DROPDOWN_ENTRY_H
        menu:ClearAllPoints()
        local btnW = math.max(1, math.floor(self:GetWidth() + 0.5))
        menu:SetWidth(btnW)
        menu:SetPoint("TOPRIGHT", btn, "BOTTOMRIGHT", 0, -2)
        ApplyGearDropdownMenuChrome(menu)

        -- Search header: only when the roster exceeds the visible row cap.
        local maxVisible = (GearFact.GetDropdownLayout and GearFact:GetDropdownLayout().maxVisibleRows) or 6
        local searchH = 0
        if #fullList > maxVisible and ns.UI_CreateSearchBox then
            if not menu._charSearchBox then
                local sb, clearFn = ns.UI_CreateSearchBox(menu, btnW - 16,
                    (ns.L and ns.L["SEARCH_PLACEHOLDER"]) or "Search...",
                    function(txt)
                        if menu._charFilterApply then menu._charFilterApply(txt) end
                    end, 0.15)
                sb:ClearAllPoints()
                sb:SetPoint("TOPLEFT", menu, "TOPLEFT", 8, -6)
                sb:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -8, -6)
                menu._charSearchBox = sb
                menu._charSearchClear = clearFn
            end
            menu._charSearchBox:Show()
            searchH = (menu._charSearchBox:GetHeight() or 26) + 12
        elseif menu._charSearchBox then
            menu._charSearchBox:Hide()
        end

        -- List host under the search header; the shared dropdown scroll layout
        -- sizes this host, and the menu adds the search header on top.
        local listHost = menu._charListHost
        if not listHost then
            listHost = CreateFrame("Frame", nil, menu)
            menu._charListHost = listHost
            -- ESC close (EnsureDropdownEscClose) hides the host, not the menu shell.
            listHost:SetScript("OnHide", function()
                if menu:IsShown() then menu:Hide() end
                if gearCharDropdownBg then gearCharDropdownBg:Hide() end
            end)
        end
        listHost:ClearAllPoints()
        listHost:SetPoint("TOPLEFT", menu, "TOPLEFT", 0, -searchH)
        listHost:SetPoint("TOPRIGHT", menu, "TOPRIGHT", 0, -searchH)
        listHost:Show()

        local selKey = selectedCharKey or GetSelectedCharKey()

        local PopulateDropdownRows -- (list) defined below; fills pooled entries
        local function ApplyLayoutAndPopulate(list)
            local scroll, scrollChild, _, hostH = GearFact:ApplyDropdownScrollLayout(listHost, #list, ENTRY_H)
            menu:SetHeight((hostH or listHost:GetHeight() or 0) + searchH)
            menu._charScroll = scroll
            menu._charScrollChild = scrollChild
            menu._charCurrentList = list
            PopulateDropdownRows(list)
            if #list > 0 then
                RefreshSelectorColumns(list)
            end
            if menu._charNoMatchFs then
                menu._charNoMatchFs:SetShown(#list == 0)
            elseif #list == 0 and FontManager and FontManager.CreateFontString then
                local fs = FontManager:CreateFontString(listHost, "body", "OVERLAY")
                fs:SetPoint("CENTER", listHost, "CENTER", 0, 0)
                fs:SetText((ns.L and ns.L["NO_RESULTS"]) or "No results")
                ns.UI_SetTextColorRole(fs, "Muted")
                menu._charNoMatchFs = fs
            end
        end

        menu._charFilterApply = function(txt)
            if not menu:IsShown() then return end
            txt = tostring(txt or ""):lower()
            local list
            if txt == "" then
                list = fullList
            else
                list = {}
                for fi = 1, #fullList do
                    local d = fullList[fi].data or {}
                    local blob = ((ns.CharDisplayName(d, d.name) or "") .. " " .. (d.realm or "")):lower()
                    if blob:find(txt, 1, true) then
                        list[#list + 1] = fullList[fi]
                    end
                end
            end
            ApplyLayoutAndPopulate(list)
        end

        function PopulateDropdownRows(list)
        local scrollChild = menu._charScrollChild

        -- Hide excess pooled entries, reuse or create as needed
        for pi = #list + 1, #gearCharDropdownEntryPool do
            local poolBtn = gearCharDropdownEntryPool[pi]
            if poolBtn then poolBtn:Hide() end
        end

        local entryParent = scrollChild or menu
        local entryY = -4
        for i = 1, #list do
            local charEntry = list[i]
            local entryBtn = gearCharDropdownEntryPool[i]
            if not entryBtn then
                entryBtn = GearFact:CreateButton(entryParent, math.max(120, btnW - 12), ENTRY_H, true)
                EnsureGearEntryColumnLabels(entryBtn)
                local entryHi = entryBtn:CreateTexture(nil, "HIGHLIGHT")
                entryHi:SetAllPoints()
                local entryHiA = (ns.UI_IsLightMode and ns.UI_IsLightMode()) and 0.08 or 0.1
                entryHi:SetColorTexture(1, 1, 1, entryHiA)
                gearCharDropdownEntryPool[i] = entryBtn
            end
            EnsureGearEntryColumnLabels(entryBtn)
            entryBtn:SetHeight(ENTRY_H)

            entryBtn:EnableMouseWheel(true)
            entryBtn:SetScript("OnMouseWheel", function(entry, delta)
                if ns.UI_ForwardMouseWheelToScrollAncestor then
                    ns.UI_ForwardMouseWheelToScrollAncestor(entry, delta)
                end
            end)

            entryBtn:SetParent(entryParent)
            entryBtn:ClearAllPoints()
            entryBtn:SetPoint("TOPLEFT",  6, entryY)
            entryBtn:SetPoint("TOPRIGHT", -6, entryY)

            if entryBtn.SetClippingChildren then
                entryBtn:SetClippingChildren(true)
            end
            local cKey   = charEntry.key
            local cData  = charEntry.data
            local hex    = GetClassHex(cData.classFile)
            local namePart = "|cff" .. hex .. ns.CharDisplayName(cData, cKey) .. "|r"
            local r = cData.realm and cData.realm ~= "" and cData.realm or ""
            entryBtn._nameLabel:SetText(namePart)
            ns.UI_SetTextColorRole(entryBtn._nameLabel, "Bright")
            if r ~= "" then
                local rShown = (ns.Utilities and ns.Utilities.FormatRealmName and ns.Utilities:FormatRealmName(r)) or r
                entryBtn._realmLabel:SetText(rShown)
            else
                entryBtn._realmLabel:SetText("")
            end

            if cKey == selKey then
                entryBtn._realmLabel:SetTextColor(accent[1] + 0.2, accent[2] + 0.2, accent[3] + 0.2)
            else
                ns.UI_SetTextColorRole(entryBtn._realmLabel, "Muted")
            end

            entryBtn:SetScript("OnClick", function()
                selectedCharKey = cKey
                SetLabelToChar(cKey)
                menu:Hide()
                bg:Hide()
                local mfInst = WarbandNexus.UI and WarbandNexus.UI.mainFrame
                if mfInst then
                    mfInst._gearCharUpdSuppressUntil = GetTime() + 0.45
                end
                if WarbandNexus and WarbandNexus.SendMessage then
                    WarbandNexus:SendMessage(ns.Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, {
                        tab = "gear",
                        skipCooldown = true,
                        instantPopulate = true,
                    })
                end
            end)

            entryBtn:Show()
            entryY = entryY - ENTRY_H
        end
        end -- PopulateDropdownRows

        local function RelayoutColumnsAfterSize()
            if not menu or not menu:IsShown() then return end
            ApplyLayoutAndPopulate(menu._charCurrentList or fullList)
            SetLabelToChar(selKey)
        end

        -- Fresh open always starts unfiltered.
        if menu._charSearchClear then menu._charSearchClear(false) end
        bg:Show()
        menu:Show()
        ApplyLayoutAndPopulate(fullList)
        C_Timer.After(0, RelayoutColumnsAfterSize)
    end)

    WireGearControlChromeHover(btn)

    btn._refreshGearCharColumns = function()
        local cl = GetTrackedCharacters()
        if #cl == 0 then return end
        RefreshSelectorColumns(cl)
        SetLabelToChar(selectedCharKey or GetSelectedCharKey())
    end

    return btn, yOffset
end

local function CreateGearHeaderHideButton(parent)
    local btn = gearHideFilterBtn
    if not btn then
        btn = ns.UI_CreateTitleToolbarHideLevelButton(parent, {
            onBeforeOpen = function()
                if ns.HideGearCharacterDropdown then
                    ns.HideGearCharacterDropdown()
                end
            end,
        })
        gearHideFilterBtn = btn
    else
        btn:SetParent(parent)
        btn:ClearAllPoints()
        btn:Show()
    end
    return btn
end

-- POPULATE DEDUPE SIGNATURE (same-tab redundant PopulateContent)

--- Stable fingerprint of everything DrawGearTab reads from DB/cache for the current selection.
--- Used by Modules/UI.lua to skip teardown+full redraw when WN_* debounce fires with no real delta.
local function ComputeGearPopulateSignatureCore(self, parts, curBlob, upPieces, cachedGearData, cachedCurrencies, cachedUpgradeInfo)
    local mf = self.UI and self.UI.mainFrame
    if not mf or mf.currentTab ~= "gear" then return nil end
    local charKey = selectedCharKey or GetSelectedCharKey()
    if not charKey then return nil end
    local canon = (ns.Utilities and ns.Utilities.GetCanonicalCharacterKey) and ns.Utilities:GetCanonicalCharacterKey(charKey) or charKey
    local invE = tonumber(ns._gearStorageInvGen) or 0
    local w = 0
    if mf.scrollChild and mf.scrollChild.GetWidth then
        w = math.floor(tonumber(mf.scrollChild:GetWidth()) or 0)
    end
    local hideTh = 0
    if self.db and self.db.profile then
        hideTh = tonumber(GetLowLevelHideThreshold(self.db.profile)) or 0
    end
    local gearData
    if cachedGearData ~= nil then
        gearData = cachedGearData
    else
        gearData = (self.GetEquippedGear and self:GetEquippedGear(canon)) or nil
    end
    local slots = gearData and gearData.slots
    for sid = 1, 19 do
        local s = slots and slots[sid]
        if s then
            parts[#parts + 1] = tostring(sid) .. ":" .. tostring(tonumber(s.itemID) or 0) .. ":"
                .. tostring(math.floor(tonumber(s.itemLevel) or 0)) .. ":" .. tostring(tonumber(s.quality) or 0)
        end
    end
    local currencies
    if cachedCurrencies ~= nil then
        currencies = cachedCurrencies
    else
        currencies = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(canon)) or {}
    end
    for i = 1, #currencies do
        local c = currencies[i]
        if c and c.currencyID ~= nil then
            local id = (type(c.currencyID) == "number") and c.currencyID or tonumber(c.currencyID)
            local amt = (type(c.amount) == "number") and c.amount or tonumber(c.amount)
            -- The panel also prints the earned amount, which moves on its own (weekly reset).
            local cd = id and id > 0 and self.GetCurrencyData and self:GetCurrencyData(id, canon)
            curBlob[#curBlob + 1] = tostring(id or 0) .. ":" .. tostring(amt or 0) .. ":" .. tostring(cd and cd.totalEarned or "")
        end
    end
    local up
    if cachedUpgradeInfo ~= nil then
        up = cachedUpgradeInfo
    else
        up = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(canon)) or {}
    end
    for slotID = 1, 19 do
        local u = up[slotID]
        if u and type(u) == "table" then
            upPieces[#upPieces + 1] = tostring(slotID) .. ":" .. tostring(tonumber(u.currUpgrade) or 0) .. ":"
                .. tostring(tonumber(u.maxUpgrade) or 0) .. ":" .. tostring(u.trackName or "")
        end
    end
    local storageTok = "0"
    if WarbandNexus:IsGearStorageRecommendationsEnabled()
        and self.GetGearStorageFindingsDedupeToken then
        storageTok = self:GetGearStorageFindingsDedupeToken() or "0"
    end
    return canon .. "\1" .. tostring(invE) .. "\1" .. tostring(w) .. "\1" .. tostring(hideTh) .. "\1"
        .. table.concat(parts, ";") .. "\1" .. table.concat(curBlob, ";") .. "\1" .. table.concat(upPieces, ";")
        .. "\1" .. tostring(storageTok)
end

function WarbandNexus:GetGearPopulateSignature()
    _gearPopulateSigDepth = _gearPopulateSigDepth + 1
    local out
    if _gearPopulateSigDepth > 1 then
        out = ComputeGearPopulateSignatureCore(self, {}, {}, {}, nil, nil, nil)
    else
        wipe(_gearSigParts)
        wipe(_gearSigCurBlob)
        wipe(_gearSigUpPieces)
        out = ComputeGearPopulateSignatureCore(self, _gearSigParts, _gearSigCurBlob, _gearSigUpPieces, nil, nil, nil)
    end
    _gearPopulateSigDepth = _gearPopulateSigDepth - 1
    return out
end

--- Same string as GetGearPopulateSignature() but reuses tables already read in DrawGearTab / storage redraw (avoids a second GetEquippedGear and duplicate currency/upgrade DB reads when those tables are passed).
---@return string|nil
function WarbandNexus:GetGearPopulateSignatureFromDrawCaches(gearData, currencies, upgradeInfo)
    _gearPopulateSigDepth = _gearPopulateSigDepth + 1
    local out
    if _gearPopulateSigDepth > 1 then
        out = ComputeGearPopulateSignatureCore(self, {}, {}, {}, gearData, currencies, upgradeInfo)
    else
        wipe(_gearSigParts)
        wipe(_gearSigCurBlob)
        wipe(_gearSigUpPieces)
        out = ComputeGearPopulateSignatureCore(self, _gearSigParts, _gearSigCurBlob, _gearSigUpPieces, gearData, currencies, upgradeInfo)
    end
    _gearPopulateSigDepth = _gearPopulateSigDepth - 1
    return out
end

-- MAIN DRAW FUNCTION

local _gearOpenTraceCtx = nil

--- Phase-by-phase GearOpen lines: debug verbose or /wn profiler verbose.
local function IsGearOpenPerfVerbose()
    local P = ns.Profiler
    if P and P.IsTraceVerbose and P:IsTraceVerbose() then return true end
    return false
end

--- Block-level GearOpen timings (DrawPaperDollCard, etc.) — verbose only.
local function IsGearOpenBlockTimingEnabled()
    return IsGearOpenPerfVerbose()
end

local function AppendGearOpenTrace(msg)
    local P = ns.Profiler
    if P and P.AppendTraceVerbose then
        P:AppendTraceVerbose(msg)
    end
end

local function BeginGearOpenTrace(gen, canon)
    if not (ns.IsDebugModeEnabled and ns.IsDebugModeEnabled()) then return end
    _gearOpenTraceCtx = {
        gen = gen,
        canon = canon,
        t0 = debugprofilestop(),
        last = nil,
        split = false,
    }
    if IsGearOpenPerfVerbose() then
        AppendGearOpenTrace(string.format(
            "[GearOpen] begin gen=%s canon=%s",
            tostring(gen),
            tostring(canon)))
    end
end

local function GearOpenTracePhase(phase, splitFlag)
    local ctx = _gearOpenTraceCtx
    if not ctx or not IsGearOpenPerfVerbose() then return end
    if splitFlag ~= nil then
        ctx.split = (splitFlag == true)
    end
    local now = debugprofilestop()
    local last = ctx.last or ctx.t0
    AppendGearOpenTrace(string.format(
        "[GearOpen] gen=%s | %s +%.2fms (body.cum %.2fms) split=%s",
        tostring(ctx.gen),
        phase,
        now - last,
        now - ctx.t0,
        tostring(ctx.split)))
    ctx.last = now
end

local function GearOpenTraceBlock(label, ms)
    local ctx = _gearOpenTraceCtx
    if not ctx or not IsGearOpenPerfVerbose() then return end
    AppendGearOpenTrace(string.format(
        "[GearOpen] gen=%s %s %.2fms",
        tostring(ctx.gen),
        label,
        ms))
end

local function FinishGearOpenTrace(kind, forceSplit)
    local ctx = _gearOpenTraceCtx
    if not ctx then return end
    local total = debugprofilestop() - ctx.t0
    local split = (forceSplit == true or ctx.split)
    local P = ns.Profiler
    if P and P.EmitGearOpenSummary then
        P:EmitGearOpenSummary(ctx.gen, kind or "open", total, split)
    elseif IsGearOpenPerfVerbose() then
        local splitTag = split and " split" or ""
        AppendGearOpenTrace(string.format(
            "[GearOpen] gen=%s TOTAL %s wall %.2fms%s",
            tostring(ctx.gen),
            kind or "DrawGearTab",
            total,
            splitTag))
    end
    _gearOpenTraceCtx = nil
end

--- Bump paint generation when leaving Gear (AbortTabOperations); cancels split/defer timers.
local function AbortGearTabPaintWork()
    ns._gearTabDrawGen = (ns._gearTabDrawGen or 0) + 1
    _gearOpenTraceCtx = nil
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if mf then
        mf._gearDeferChainActive = false
        mf._gearPendingStorageScan = nil
        mf._gearStorageTryStartScheduledFor = nil
        mf._gearSplitPaperDollScheduledFor = nil
        mf._gearDeferScrollScheduledFor = nil
        if mf._gearStorageScanningMinPaintTimer and mf._gearStorageScanningMinPaintTimer.Cancel then
            mf._gearStorageScanningMinPaintTimer:Cancel()
        end
        mf._gearStorageScanningMinPaintTimer = nil
        mf._gearStorageScanningShownAt = nil
        if mf._gearVeilMinDismissTimer and mf._gearVeilMinDismissTimer.Cancel then
            mf._gearVeilMinDismissTimer:Cancel()
        end
        mf._gearVeilMinDismissTimer = nil
    end
    ns._gearStorageDeferAwaiting = false
    ns._gearStorageDeferAwaitCanon = nil
    if ns._gearStorageYieldCo then
        ns._gearStorageYieldCo = nil
        ns._gearStorageYieldFindCanon = nil
    end
end

function WarbandNexus:AbortGearTabWork()
    AbortGearTabPaintWork()
end

function ns.GearUI_IsPaintGenerationCurrent(gen)
    return gen ~= nil and gen == (ns._gearTabDrawGen or 0)
end

function WarbandNexus:DrawGearTab(parent)
    if parent and ns.UI_ParkScrollChildSharedHosts then
        ns.UI_ParkScrollChildSharedHosts(parent, "gear")
    end

    -- Lazy-load FontManager if needed
    if not FontManager then
        FontManager = ns.FontManager
        if not FontManager then return 0 end
    end

    -- Re-bind shared helpers (may not have been loaded at file parse time)
    if not COLORS then COLORS = ns.UI_COLORS end
    if not CreateCard then CreateCard = ns.UI_CreateCard end
    if not ApplyVisuals then ApplyVisuals = ns.UI_ApplyVisuals end
    if not GetQualityHex then GetQualityHex = ns.UI_GetQualityHex end
    if not FormatGold then FormatGold = ns.UI_FormatGold end
    if not FormatNumber then FormatNumber = ns.UI_FormatNumber end
    if not GEAR_SLOTS then GEAR_SLOTS = ns.GEAR_SLOTS end
    if not SLOT_BY_ID then SLOT_BY_ID = ns.SLOT_BY_ID end

    if not COLORS or not CreateCard or not FontManager then return 0 end

    local mfGearFrame = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local chrome = ns.UI_BeginTabChromeLayout and ns.UI_BeginTabChromeLayout(mfGearFrame)
    local fixedHeader = mfGearFrame and mfGearFrame.fixedHeader
    local headerParent = (chrome and chrome.headerParent) or fixedHeader or parent
    local headerYOffset = (chrome and chrome.yOffset) or TOP_MARGIN
    local accent     = COLORS.accent

    -- ── Character selection ───────────────────────────────────────────────────
    local charKey = GetSelectedCharKey()

    -- Auto-validate: selected char might no longer be tracked
    if selectedCharKey then
        local db = self.db and self.db.global
        if not (db and db.characters and db.characters[selectedCharKey] and db.characters[selectedCharKey].isTracked) then
            selectedCharKey = nil
            charKey = GetSelectedCharKey()
        end
    end

    -- Standard: use canonical key (normalized) for all DB/service calls so currency, gear, gold match.
    local canonicalKey = (ns.Utilities and ns.Utilities.GetCanonicalCharacterKey) and ns.Utilities:GetCanonicalCharacterKey(charKey) or charKey

    local allChars = GetTrackedCharacters()
    local noVisibleChars = (#allChars == 0)

    -- Invalidate in-flight storage deferrals when this tab redraws (char change, tab switch, PopulateContent).
    ns._gearTabDrawGen = (ns._gearTabDrawGen or 0) + 1
    local gearPaintGen = ns._gearTabDrawGen
    -- Coalesce WN_CHARACTER_UPDATED / GEAR_UPDATED / item-info storms during first paint + storage scan.
    local quietSec = 1.35
    if WarbandNexus.IsGearStorageRecommendationsEnabled and WarbandNexus:IsGearStorageRecommendationsEnabled() then
        quietSec = 2.1
    end
    ns._gearTabPopulateQuietUntil = GetTime() + quietSec
    local mfGear = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if mfGear then
        mfGear._gearPendingStorageScan = nil
        mfGear._gearStorageTryStartScheduledFor = nil
        if mfGear._gearStorageScanningMinPaintTimer and mfGear._gearStorageScanningMinPaintTimer.Cancel then
            mfGear._gearStorageScanningMinPaintTimer:Cancel()
        end
        mfGear._gearStorageScanningMinPaintTimer = nil
        mfGear._gearStorageScanningShownAt = nil
    end
    ns._gearStorageDeferAwaiting = false
    ns._gearStorageDeferAwaitCanon = nil
    local deferScrollPaint = mfGear and mfGear._wnGearPaintShowVeil
    if deferScrollPaint then
        mfGear._wnGearPaintShowVeil = nil
        EnsureGearContentVeil(parent, mfGear, gearPaintGen)
        mfGear._gearDeferChainActive = true
    end
    if mfGear then
        mfGear._gearPopulateCanonKey = canonicalKey
        local prevView = mfGear._wnGearTraceLastCanon
        mfGear._wnGearTraceLastCanon = canonicalKey
        if prevView and prevView ~= canonicalKey then
            local P = ns.Profiler
            if P and P.AppendTraceVerbose then
                P:AppendTraceVerbose(string.format(
                    "[GearChar] roster view %s -> %s | drawGen=%s",
                    tostring(prevView),
                    tostring(canonicalKey),
                    tostring(gearPaintGen)))
            end
        end
    end

    local gearOpenLog = IsGearOpenBlockTimingEnabled()
    BeginGearOpenTrace(gearPaintGen, canonicalKey)

    local Pgear = ns.Profiler
    local profSlicesOn = Pgear and Pgear.enabled and Pgear.StartSlice and Pgear.StopSlice
    local function pGearSliceStart(n)
        if profSlicesOn then Pgear:StartSlice(Pgear.CAT.UI, n) end
    end
    local function pGearSliceStop(n)
        if profSlicesOn then Pgear:StopSlice(Pgear.CAT.UI, n) end
    end

    -- ── Header Card (in fixedHeader - non-scrolling) — Characters-tab layout + room for char selector ─────
    pGearSliceStart("Gear_headerCard")
    local r, g, b = accent[1], accent[2], accent[3]
    local hexAcc  = format("%02x%02x%02x", math.floor(r * 255), math.floor(g * 255), math.floor(b * 255))
    local titleTextContent = "|cff" .. hexAcc .. ((ns.L and ns.L["GEAR_TAB_TITLE"]) or "Gear Management") .. "|r"
    local subtitleTextContent = (ns.L and ns.L["GEAR_TAB_DESC"]) or "Paperdoll and stash upgrade recommendations side by side"
    local tm = ns.UI_GetTitleCardToolbarMetrics and ns.UI_GetTitleCardToolbarMetrics() or {}
    local gearHeaderRightReserve = (ns.UI_ComputeTitleToolbarReserve and ns.UI_ComputeTitleToolbarReserve({
        GEAR_CHAR_SELECTOR_WIDTH,
        tm.hideW or 84,
    })) or (GEAR_CHAR_SELECTOR_WIDTH + (tm.hideW or 84) + (tm.gap or 8))

    -- Title card is built once per session and re-placed on every paint (Collections/Plans pattern);
    -- teardown parks it in the recycle bin, so building one per paint leaked a card per populate.
    -- Chrome baked in at creation (theme, Classic, accent): a change builds the card once more.
    local titleSig = format("%s|%s|%s", tostring((ns.UI_IsLightMode and ns.UI_IsLightMode()) == true),
        tostring((ns.UI_IsClassicMode and ns.UI_IsClassicMode()) == true), hexAcc)
    local titleCache = ns._gearTitleCardCache
    if titleCache and titleCache.sig ~= titleSig then
        titleCache = nil
    end
    local headerCard
    if titleCache and titleCache.titleCard then
        headerCard = titleCache.titleCard
        if headerCard:GetParent() ~= headerParent then
            headerCard:SetParent(headerParent)
        end
        if titleCache.subtitleFs then titleCache.subtitleFs:SetText(subtitleTextContent) end
        if ns.UI_ReanchorStandardTabTitleLayout then
            ns.UI_ReanchorStandardTabTitleLayout(titleCache.headerIcon, headerCard, titleCache.textContainer,
                nil, gearHeaderRightReserve)
        end
    else
        local hdrIcon, hdrText, _, hdrSubtitle
        headerCard, hdrIcon, hdrText, _, hdrSubtitle = ns.UI_CreateStandardTabTitleCard(headerParent, {
            tabKey = "gear",
            titleText = titleTextContent,
            subtitleText = subtitleTextContent,
            textRightInset = gearHeaderRightReserve,
        })
        ns._gearTitleCardCache = {
            titleCard = headerCard,
            headerIcon = hdrIcon,
            textContainer = hdrText,
            subtitleFs = hdrSubtitle,
            sig = titleSig,
        }
    end
    if chrome and ns.UI_AnchorTabTitleCard then
        ns.UI_AnchorTabTitleCard(headerCard, chrome)
    else
        headerCard:SetPoint("TOPLEFT",  SIDE_MARGIN, -headerYOffset)
        headerCard:SetPoint("TOPRIGHT", -SIDE_MARGIN, -headerYOffset)
    end

    local gearCharSel = CreateCharacterSelector(headerCard, charKey, 0)
    local hideBtn = CreateGearHeaderHideButton(headerCard)
    local titleEdgeInset = tm.edgeInset or 0
    local hdrGap = tm.gap or 8
    if gearCharSel and ns.UI_AnchorTitleCardToolbarControl then
        ns.UI_AnchorTitleCardToolbarControl(gearCharSel, headerCard, headerCard, "RIGHT", -titleEdgeInset)
    elseif gearCharSel then
        gearCharSel:SetPoint("RIGHT", headerCard, "RIGHT", -titleEdgeInset, 0)
    end
    if hideBtn and gearCharSel then
        if ns.UI_AnchorTitleCardToolbarControl then
            ns.UI_AnchorTitleCardToolbarControl(hideBtn, headerCard, gearCharSel, "LEFT", -hdrGap)
        else
            hideBtn:SetPoint("RIGHT", gearCharSel, "LEFT", -hdrGap, 0)
        end
    elseif hideBtn then
        if ns.UI_AnchorTitleCardToolbarControl then
            ns.UI_AnchorTitleCardToolbarControl(hideBtn, headerCard, headerCard, "RIGHT", -titleEdgeInset)
        else
            hideBtn:SetPoint("RIGHT", headerCard, "RIGHT", -titleEdgeInset, 0)
        end
    end
    headerCard:Show()
    if gearCharSel and gearCharSel._refreshGearCharColumns then
        C_Timer.After(0, function()
            if gearCharSel.GetParent and gearCharSel:GetParent() then
                gearCharSel._refreshGearCharColumns()
            end
        end)
    end

    if chrome and ns.UI_PageStack_Place then
        headerYOffset = ns.UI_PageStack_Place(chrome, headerCard)
        if ns.UI_CommitTabFixedHeader then ns.UI_CommitTabFixedHeader(mfGearFrame, headerYOffset) end
    elseif ns.UI_AdvanceTabChromeYOffset then
        headerYOffset = ns.UI_AdvanceTabChromeYOffset(headerYOffset, headerCard:GetHeight())
        if ns.UI_CommitTabFixedHeader then ns.UI_CommitTabFixedHeader(mfGearFrame, headerYOffset) end
    else
        headerYOffset = headerYOffset + (GetLayout().afterHeader or 72)
        if fixedHeader then fixedHeader:SetHeight(headerYOffset) end
    end

    pGearSliceStop("Gear_headerCard")

    if noVisibleChars then
        if mfGearFrame then
            mfGearFrame._gearPopulateContentSig = nil
            mfGearFrame._gearStorageRecHost = nil
        end
        local profile = self.db and self.db.profile
        local hideTh = GetLowLevelHideThreshold(profile)
        local gearEmptyKey = (hideTh > 0 and HasAnyTrackedCharacters()) and "gear_filter" or "gear"
        local emptyH
        -- PAGE_STACK: empty card sits on the scroll child itself -> BODY_TOP with symmetric SIDE inset.
        local emptyTop = (ns.UI_GetTabScrollContentStartY and ns.UI_GetTabScrollContentStartY()) or 8
        if ns.UI_ShowTabEmptyStateCard then
            emptyH = ns.UI_ShowTabEmptyStateCard(parent, gearEmptyKey, emptyTop, {
                fillParent = false,
                sideInset = SIDE_MARGIN,
            })
        else
            emptyH = emptyTop + 200
        end
        return math.max(tonumber(emptyH) or 200, GearResultsViewportHeight(mfGearFrame))
    end

    --- Scroll-body paint (data + paperdoll). When splitPaperDollToNextTick, DB reads run now, card draw next tick.
    local function paintGearScrollBody(splitPaperDollToNextTick)
    if ns.UI_ParkScrollChildSharedHosts then
        ns.UI_ParkScrollChildSharedHosts(parent, "gear")
    end
    local yOffset = -((ns.UI_GetTabScrollContentStartY and ns.UI_GetTabScrollContentStartY()) or 8)  -- PAGE_STACK.BODY_TOP
    GearOpenTracePhase("enter scroll paint", splitPaperDollToNextTick)
    if mfGear and not splitPaperDollToNextTick then
        mfGear._gearDeferChainActive = false
    end

    -- ── Data retrieval (all by canonical key) ──────────────────────────────────
    pGearSliceStart("Gear_dataSync")
    local db        = self.db and self.db.global
    local charData  = (self.ResolveGearRosterRow and select(1, self:ResolveGearRosterRow(charKey)))
        or (db and (db.characters[canonicalKey] or db.characters[charKey]))
    local gearData, isViewingLoggedIn
    if self.PrepareGearTabViewData then
        gearData, isViewingLoggedIn = self:PrepareGearTabViewData(charKey, canonicalKey)
    else
        gearData = (self.GetEquippedGear and self:GetEquippedGear(canonicalKey)) or nil
        isViewingLoggedIn = (self.IsGearTabCharacterLoggedInPlayer and self:IsGearTabCharacterLoggedInPlayer(canonicalKey)) == true
    end

    GearOpenTracePhase("after_getEquipped+scanIfNeeded", splitPaperDollToNextTick)

    pGearSliceStart("Gear_data_upgradeInfo")
    local upgradeInfo = (self.GetPersistedUpgradeInfo and self:GetPersistedUpgradeInfo(canonicalKey)) or {}
    pGearSliceStop("Gear_data_upgradeInfo")

    GearOpenTracePhase("after_upgradeInfo", splitPaperDollToNextTick)

    -- Fetch currencies once; reuse for both affordability map and display panel
    pGearSliceStart("Gear_data_currencies")
    local currencies = (self.GetGearUpgradeCurrenciesFromDB and self:GetGearUpgradeCurrenciesFromDB(canonicalKey)) or {}
    local currencyAmounts = BuildGearCurrencyAmounts(currencies)
    EnrichUpgradeInfoWithAffordability(upgradeInfo, currencyAmounts)
    pGearSliceStop("Gear_data_currencies")

    GearOpenTracePhase("after_currencies", splitPaperDollToNextTick)

    -- Storage scan (optional): skipped when recommendations panel is disabled.
    pGearSliceStart("Gear_data_storageGate")
    local storageFindings = {}
    local storageScanPending = false
    if WarbandNexus:IsGearStorageRecommendationsEnabled() then
        local cachedHit = false
        if self.GetGearStorageFindingsIfCached then
            local findingsCached, hit = self:GetGearStorageFindingsIfCached(canonicalKey)
            if hit == true then
                cachedHit = true
                storageFindings = findingsCached or {}
            end
        end
        if not cachedHit then
            storageScanPending = true
            ns._gearStorageDeferAwaiting = true
            ns._gearStorageDeferAwaitCanon = canonicalKey
            if mfGear then
                mfGear._gearPendingStorageScan = {
                    canon = canonicalKey,
                    paintGen = gearPaintGen,
                }
            end
        elseif mfGear then
            mfGear._gearPendingStorageScan = nil
        end
    else
        ns._gearStorageDeferAwaiting = false
        ns._gearStorageDeferAwaitCanon = nil
        if mfGear then
            mfGear._gearPendingStorageScan = nil
            mfGear._gearDeferChainActive = false
        end
        if ns._gearStorageYieldCo then
            ns._gearStorageYieldCo = nil
            ns._gearStorageYieldFindCanon = nil
        end
    end

    pGearSliceStop("Gear_data_storageGate")
    if ns.WN_GEAR_STORAGE_PANEL_DEBUG and WarbandNexus:IsGearStorageRecommendationsEnabled() then
        local fs, fc = 0, 0
        for _, list in pairs(storageFindings) do
            fs = fs + 1
            if type(list) == "table" then
                fc = fc + #list
            end
        end
        local strictHit = false
        if self.GetGearStorageFindingsIfCached then
            local _, hit = self:GetGearStorageFindingsIfCached(canonicalKey)
            strictHit = (hit == true)
        end
        WarbandNexus:GearStoragePanelDebug(("DrawGear STASH GATE canon=%s strictCacheHit=%s scanPending=%s initialSlots=%d initialCandidates=%d paintGen=%s"):format(
            tostring(canonicalKey), tostring(strictHit), tostring(storageScanPending), fs, fc, tostring(gearPaintGen)))
    end
    pGearSliceStop("Gear_dataSync")

    GearOpenTracePhase("after_dataSync+storageGate", splitPaperDollToNextTick)

    local function finishPaperDollAndSig()
        if not ns.GearUI_IsPaintGenerationCurrent(gearPaintGen) then return nil end
        if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return nil end
        local tBlock = gearOpenLog and debugprofilestop() or nil
        pGearSliceStart("Gear_paperDollDraw")
        local tCard = gearOpenLog and debugprofilestop() or nil
        yOffset = ns.GearUI_DrawPaperDollCard(
            parent, yOffset, charData, gearData, upgradeInfo, canonicalKey, currencyAmounts,
            isViewingLoggedIn == true, currencies, storageFindings, storageScanPending
        )
        if gearOpenLog and tCard then
            GearOpenTraceBlock("DrawPaperDollCard", debugprofilestop() - tCard)
        end
        pGearSliceStop("Gear_paperDollDraw")
        local outH = math.abs(yOffset) + ((ns.UI_GetTabScrollContentBottomPad and ns.UI_GetTabScrollContentBottomPad()) or 12)
        local mfOut = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        pGearSliceStart("Gear_populateSig")
        local tSig = gearOpenLog and debugprofilestop() or nil
        if mfOut and WarbandNexus.GetGearPopulateSignatureFromDrawCaches then
            mfOut._gearPopulateContentSig = WarbandNexus:GetGearPopulateSignatureFromDrawCaches(gearData, currencies, upgradeInfo)
        elseif mfOut and WarbandNexus.GetGearPopulateSignature then
            mfOut._gearPopulateContentSig = WarbandNexus:GetGearPopulateSignature()
        end
        if gearOpenLog and tSig then
            GearOpenTraceBlock("populateSig", debugprofilestop() - tSig)
        end
        pGearSliceStop("Gear_populateSig")
        if mfOut and ns.GearUI_RelayoutGearTabViewportFill then
            ns.GearUI_RelayoutGearTabViewportFill(mfOut)
            if ns.GearUI_UpdateScrollWidthHint then
                ns.GearUI_UpdateScrollWidthHint(mfOut)
            end
            local fillCard = mfOut._gearPaperdollCard
            local lay = fillCard and fillCard._wnGearViewportLayout
            if fillCard and lay and lay.scrollYOffset and fillCard.GetHeight then
                outH = math.max(outH, math.abs(lay.scrollYOffset) + fillCard:GetHeight() + 12)
            end
        end
        if gearOpenLog and tBlock then
            GearOpenTraceBlock("finishPaperDollAndSig", debugprofilestop() - tBlock)
        end
        return outH
    end

    if splitPaperDollToNextTick and mfGear then
        if mfGear._gearSplitPaperDollScheduledFor == gearPaintGen then
            return GearResultsViewportHeight(mfGear)
        end
        mfGear._gearSplitPaperDollScheduledFor = gearPaintGen
        mfGear._gearDeferChainActive = true
        C_Timer.After(0, function()
            mfGear._gearSplitPaperDollScheduledFor = nil
            if not ns.GearUI_IsPaintGenerationCurrent(gearPaintGen) then
                mfGear._gearDeferChainActive = false
                TryDismissGearContentVeil(mfGear, gearPaintGen)
                return
            end
            if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then
                mfGear._gearDeferChainActive = false
                TryDismissGearContentVeil(mfGear, gearPaintGen)
                return
            end
            local outH = finishPaperDollAndSig()
            local sc = mfGear.scrollChild
            if sc and outH then
                if ns.UI_SyncMainTabScrollChrome then
                    ns.UI_SyncMainTabScrollChrome(mfGear, sc, outH)
                else
                    local pad = 8
                    local viewportH = GearResultsViewportHeight(mfGear)
                    sc:SetHeight(math.max(outH + pad, viewportH))
                end
            end
            FinishGearOpenTrace("splitPaperDoll", true)
        end)
        return GearResultsViewportHeight(mfGear)
    end

    local outSync = finishPaperDollAndSig()
    FinishGearOpenTrace("DrawGearTab", false)
    return outSync
  end

    local splitPaperDollNext = mfGear and mfGear._wnGearSplitPaperDollNext
    if mfGear then
        mfGear._wnGearSplitPaperDollNext = nil
    end

    if deferScrollPaint and mfGear then
        if mfGear._gearDeferScrollScheduledFor == gearPaintGen then
            return math.max(GearResultsViewportHeight(mfGear), 480)
        end
        mfGear._gearDeferScrollScheduledFor = gearPaintGen
        C_Timer.After(0, function()
            mfGear._gearDeferScrollScheduledFor = nil
            if not ns.GearUI_IsPaintGenerationCurrent(gearPaintGen) then
                mfGear._gearDeferChainActive = false
                TryDismissGearContentVeil(mfGear, gearPaintGen)
                return
            end
            if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then
                mfGear._gearDeferChainActive = false
                TryDismissGearContentVeil(mfGear, gearPaintGen)
                return
            end
            paintGearScrollBody(true)
        end)
        local scroll = mfGear.scroll
        local viewportH = scroll and scroll:GetHeight() or 0
        if viewportH < 2 and mfGear.fixedHeader and scroll then
            local fhBot = mfGear.fixedHeader:GetBottom()
            local sb = scroll:GetBottom()
            if fhBot and sb and fhBot > sb then
                viewportH = fhBot - sb
            end
        end
        if IsGearOpenPerfVerbose() and _gearOpenTraceCtx then
            GearOpenTraceBlock("deferScrollPaint first return", debugprofilestop() - _gearOpenTraceCtx.t0)
        end
        return math.max(viewportH, 480)
    end

    if splitPaperDollNext and mfGear then
        pGearSliceStart("Gear_tabSwitch_dataOnly")
        local outH = paintGearScrollBody(true)
        pGearSliceStop("Gear_tabSwitch_dataOnly")
        return math.max(outH or 0, GearResultsViewportHeight(mfGear))
    end

    return paintGearScrollBody(false)
end

-- Runtime hooks for GearUI_Paperdoll.lua (loads before this file)
ns.GearUI_TryStartPendingGearStorageScan = TryStartPendingGearStorageScan
ns.GearUI_TryDismissGearContentVeil = TryDismissGearContentVeil
ns.GearUI_AbortTabPaintWork = AbortGearTabPaintWork
ns.GearUI_PaintGearStorageRowsBatched = PaintGearStorageRowsBatched
ns.GearUI_STORAGE_REC_TABLE_HDR = GEAR_STORAGE_REC_TABLE_HDR
ns.GearUI_GetCraftedIlvlRange = GetCraftedIlvlRange
ns.GearUI_BuildGearCurrencyAmounts = BuildGearCurrencyAmounts
ns.GearUI_EnrichUpgradeInfoWithAffordability = EnrichUpgradeInfoWithAffordability
ns.GearUI_EnsureUpgradeRowCurrencyMatchesTrack = EnsureUpgradeRowCurrencyMatchesTrack
ns.GearUI_GetNextStepCrestNeed = GetNextStepCrestNeed
ns.GearUI_IsNextStepGoldOnlyUpgrade = IsNextStepGoldOnlyUpgrade
ns.GearUI_GetGearCurrencyGoldCopper = GetGearCurrencyGoldCopper
ns.GearUI_CanAffordNextUpgrade = CanAffordNextUpgrade
ns.GearUI_CanAffordImmediateNextStep = CanAffordImmediateNextStep
ns.GearUI_GetUpgradeArrowDisplay = GetUpgradeArrowDisplay
ns.GearUI_IsPrimaryEnchantExpected = IsPrimaryEnchantExpected
ns.GearUI_GetItemIconSafe = GetItemIconSafe
ns.GearUI_BuildGearTabItemTooltipContext = BuildGearTabItemTooltipContext

local function RefreshGearThemeChrome()
    for i = 1, #gearAccentChrome do
        ApplyGearControlChromeIdle(gearAccentChrome[i])
    end
    if gearCharDropdownMenu then
        ApplyGearDropdownMenuChrome(gearCharDropdownMenu)
    end
    if gearHideFilterBtn and gearHideFilterBtn._menu then
        ApplyGearDropdownMenuChrome(gearHideFilterBtn._menu)
        RefreshGearHideFilterMenuRows()
    end
    local mf = WarbandNexus and WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if mf and mf._gearContentVeil and mf._gearContentVeil.SetBackdropColor then
        local veilBg = (ns.UI_ResolveSurfaceTierColor and ns.UI_ResolveSurfaceTierColor("viewport"))
            or COLORS.surfaceViewport or COLORS.bg or { 0.05, 0.05, 0.07, 0.94 }
        mf._gearContentVeil:SetBackdropColor(veilBg[1], veilBg[2], veilBg[3], (veilBg[4] or 1) * 0.94)
    end
    if ns.GearUI_Chrome and ns.GearUI_Chrome.RefreshTheme then
        ns.GearUI_Chrome.RefreshTheme()
    end
    if ns.GearUI_Paperdoll and ns.GearUI_Paperdoll.RefreshTheme then
        ns.GearUI_Paperdoll.RefreshTheme()
    end
end

ns.GearUI = ns.GearUI or {}
ns.GearUI.RefreshTheme = RefreshGearThemeChrome

do
    if ns.UI_RefreshColors and not ns._wnGearUIThemeHooked then
        ns._wnGearUIThemeHooked = true
        local prevRefresh = ns.UI_RefreshColors
        ns.UI_RefreshColors = function(...)
            prevRefresh(...)
            RefreshGearThemeChrome()
        end
    end
end

local GearUIVeilListeners = ns._gearUIVeilMsgListeners or {}
ns._gearUIVeilMsgListeners = GearUIVeilListeners

do
    if WarbandNexus and WarbandNexus.AbortTabOperations and not ns._wnGearAbortTabHooked then
        ns._wnGearAbortTabHooked = true
        local prevAbortTabOperations = WarbandNexus.AbortTabOperations
        function WarbandNexus:AbortTabOperations(tabKey)
            if tabKey == "gear" then
                AbortGearTabPaintWork()
            end
            return prevAbortTabOperations(self, tabKey)
        end
    end
end

local GearEvents = ns.Constants and ns.Constants.EVENTS
if WarbandNexus and WarbandNexus.RegisterMessage and GearEvents then
    if GearEvents.GEAR_TAB_VEIL_DISMISS then
        WarbandNexus.RegisterMessage(GearUIVeilListeners, GearEvents.GEAR_TAB_VEIL_DISMISS, function(_, payload)
            local snapGen = payload and payload.snapGen
            local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
            if mf and payload and payload.clearDeferChain then
                mf._gearDeferChainActive = false
            end
            if mf and snapGen then
                TryDismissGearContentVeil(mf, snapGen)
            end
        end)
    end
    if GearEvents.GEAR_STORAGE_REDRAW_REQUESTED then
        WarbandNexus.RegisterMessage(GearUIVeilListeners, GearEvents.GEAR_STORAGE_REDRAW_REQUESTED, function(_, payload)
            local canon = payload and payload.canonKey
            if not canon or canon == "" then
                local mfCanon = WarbandNexus.UI and WarbandNexus.UI.mainFrame
                canon = mfCanon and mfCanon._gearPopulateCanonKey
            end
            local gen = payload and payload.paintGen
            local trust = payload and payload.trustEquipSig == true
            if not canon or not WarbandNexus.RedrawGearStorageRecommendationsOnly then return end
            if gen ~= (ns._gearTabDrawGen or 0) then return end
            if not WarbandNexus.IsStillOnTab or not WarbandNexus:IsStillOnTab("gear") then return end
            ns._gearStorageAllowEquipSigInvBypass = true
            WarbandNexus:RedrawGearStorageRecommendationsOnly(canon, gen, trust)
            ns._gearStorageAllowEquipSigInvBypass = false
        end)
    end
end

