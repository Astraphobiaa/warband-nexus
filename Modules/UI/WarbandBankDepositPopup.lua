--[[
    Warband Nexus - Reagent & Warband Bank Deposit Popup
    Configuration window for automated and selective reagent/token deposits.
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local L = ns.L
local E = ns.Constants.EVENTS

local CreateExternalWindow = ns.UI_CreateExternalWindow
local CreateButton = ns.UI_CreateButton
local CreateThemedCheckbox = ns.UI_CreateThemedCheckbox
local COLORS = ns.UI_COLORS
local FontManager = ns.FontManager

local CATEGORY_KEYS = {
    { key = "herbs",       icon = "Interface\\Icons\\Trade_Herbalism",            locKey = "REAGENT_CAT_HERBS",       default = "Herbs" },
    { key = "mining",      icon = "Interface\\Icons\\Trade_Mining",               locKey = "REAGENT_CAT_MINING",      default = "Metal & Stone" },
    { key = "leather",     icon = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01",      locKey = "REAGENT_CAT_LEATHER",     default = "Leather & Hides" },
    { key = "cloth",       icon = "Interface\\Icons\\INV_Fabric_Silk_02",         locKey = "REAGENT_CAT_CLOTH",       default = "Cloth" },
    { key = "enchanting",  icon = "Interface\\Icons\\Trade_Engraving",            locKey = "REAGENT_CAT_ENCHANTING",  default = "Enchanting" },
    { key = "inscription", icon = "Interface\\Icons\\INV_Inscription_Tradeskill01", locKey = "REAGENT_CAT_INSCRIPTION", default = "Inscription" },
    { key = "cooking",     icon = "Interface\\Icons\\INV_Misc_Food_15",           locKey = "REAGENT_CAT_COOKING",     default = "Cooking" },
    { key = "gems",        icon = "Interface\\Icons\\INV_Misc_Gem_01",            locKey = "REAGENT_CAT_GEMS",        default = "Gems" },
    { key = "parts",       icon = "Interface\\Icons\\Trade_Engineering",          locKey = "REAGENT_CAT_PARTS",       default = "Engineering Parts" },
    { key = "elemental",   icon = "Interface\\Icons\\Spell_Fire_Volcano",         locKey = "REAGENT_CAT_ELEMENTAL",   default = "Elemental" },
    { key = "general",     icon = "Interface\\Icons\\INV_Misc_Rune_01",           locKey = "REAGENT_CAT_GENERAL",     default = "General Reagents" },
    { key = "tokens",      icon = "Interface\\Icons\\ability_pvp_gladiatormedallion", locKey = "REAGENT_CAT_TOKENS",  default = "Item Currencies (Marks)" },
    { key = "warbound",    icon = "Interface\\Icons\\INV_Chest_Plate_06",            locKey = "REAGENT_CAT_WARBOUND", default = "Warbound Gear (WuE)" },
}

--[[
    One persistent shell, built once and re-shown (same pattern as CharacterSystemsPopup's Shell).

    A non-persistent external window builds a whole new dialog (header, overlay, content) on every
    open and parks the old one in the recycle bin; frames are never freed, so each open leaked the
    whole popup. The shell keeps its widgets and each open repaints their state. A theme change
    rebuilds the shell once, because its chrome and separators were coloured at build time.
]]
-- One persistent shell per window name: ns.UI_AcquirePersistentWindow (WindowFactory.lua).
local Shell = {}
function Shell.Acquire(config) return ns.UI_AcquirePersistentWindow(config) end

local function SetToggle(cb, on)
    on = on and true or false
    cb:SetChecked(on)
    if cb.checkTexture then cb.checkTexture:SetShown(on) end
end

--- Every control from `s.settings` (open, and after the per-character switch).
local function SyncDepositControls(s)
    local settings = s.settings
    SetToggle(s.enabledCB, settings.enabled)
    SetToggle(s.autoCB, settings.autoDepositOnOpen)
    SetToggle(s.ignoreFoodCB, settings.ignoreFood ~= false)
    if settings.destination == "reagent" then
        s.reagentRadio.innerDot:Show()
        s.warbandRadio.innerDot:Hide()
    else
        s.warbandRadio.innerDot:Show()
        s.reagentRadio.innerDot:Hide()
    end
    for k, cb in pairs(s.categoryCheckboxes) do
        SetToggle(cb, settings.categories and settings.categories[k] ~= false)
    end
end

local function UpdateDepositNowButtonState(s)
    local depositNowBtn = s.depositNowBtn
    local bankOpen = (WarbandNexus and WarbandNexus.bankIsOpen)
    if bankOpen then
        depositNowBtn:Enable()
        depositNowBtn:SetAlpha(1.0)
        depositNowBtn:SetScript("OnEnter", nil)
        -- The shell outlives one open: drop the closed-bank tooltip a previous open left here.
        depositNowBtn:SetScript("OnLeave", nil)
    else
        depositNowBtn:Disable()
        depositNowBtn:SetAlpha(0.45)
        depositNowBtn:SetScript("OnEnter", function(b)
            if ns.UI_SafeSetGameTooltipOwner(b, "ANCHOR_TOP") then
                local tr, tg, tb = 1, 0.82, 0.2
                if ns.UI_GetTooltipDescColor then tr, tg, tb = ns.UI_GetTooltipDescColor() end
                GameTooltip:SetText((L and L["REAGENT_DEPOSIT_BANK_CLOSED_TIP"]) or "Open your bank or Warband bank to deposit items now.", tr, tg, tb, 1, true)
                GameTooltip:Show()
            end
        end)
        depositNowBtn:SetScript("OnLeave", ns.UI_SafeHideGameTooltip)
    end
end

--- Static widgets, built once per shell. Handlers read `s.settings`, which each open re-points.
local function BuildDepositContent(s)
    local contentFrame = s.content

    -- One side pad for every popup (UI_LAYOUT.PAGE_STACK.SIDE); body starts one pad below the header.
    local pageStack = (ns.UI_LAYOUT and ns.UI_LAYOUT.PAGE_STACK) or {}
    local PADDING = pageStack.SIDE or 12
    local contentWidth = contentFrame:GetWidth()
    local yOffset = PADDING
    -- Two equal columns across the padded body (destination radios + category grid share them).
    local colW = math.floor((contentWidth - PADDING * 2) / 2)

    -- Master Enable Checkbox
    local enabledCB = CreateThemedCheckbox(contentFrame, s.settings.enabled)
    enabledCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.enabledCB = enabledCB

    local enabledLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    enabledLabel:SetPoint("LEFT", enabledCB, "RIGHT", 8, 0)
    enabledLabel:SetText((L and L["REAGENT_DEPOSIT_ENABLE"]) or "Enable Deposit Manager")
    ns.UI_SetTextColorRole(enabledLabel, "Bright")

    yOffset = yOffset + 28

    -- Auto-deposit on Bank Open Checkbox
    local autoCB = CreateThemedCheckbox(contentFrame, s.settings.autoDepositOnOpen)
    autoCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.autoCB = autoCB

    local autoLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    autoLabel:SetPoint("LEFT", autoCB, "RIGHT", 8, 0)
    autoLabel:SetText((L and L["REAGENT_DEPOSIT_AUTO_OPEN"]) or "Auto-deposit when Bank opens")
    ns.UI_SetTextColorRole(autoLabel, "Bright")

    autoCB:SetScript("OnEnter", function(self)
        if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_TOP") then
            local tr, tg, tb = 1, 1, 1
            if ns.UI_GetTooltipBodyColor then tr, tg, tb = ns.UI_GetTooltipBodyColor() end
            GameTooltip:SetText((L and L["REAGENT_DEPOSIT_AUTO_OPEN_DESC"]) or "Automatically transfers matching items to bank every time you open the bank frame.", tr, tg, tb, 1, true)
            GameTooltip:Show()
        end
    end)
    autoCB:SetScript("OnLeave", ns.UI_SafeHideGameTooltip)

    yOffset = yOffset + 28

    -- Ignore Food & Drinks Checkbox (including Warbound hearty meals)
    local ignoreFoodCB = CreateThemedCheckbox(contentFrame, s.settings.ignoreFood ~= false)
    ignoreFoodCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.ignoreFoodCB = ignoreFoodCB

    local ignoreFoodLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    ignoreFoodLabel:SetPoint("LEFT", ignoreFoodCB, "RIGHT", 8, 0)
    ignoreFoodLabel:SetText((L and L["REAGENT_DEPOSIT_IGNORE_FOOD"]) or "Ignore Food & Drinks (including Warbound)")
    ns.UI_SetTextColorRole(ignoreFoodLabel, "Bright")

    ignoreFoodCB:SetScript("OnEnter", function(self)
        if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_TOP") then
            local tr, tg, tb = 1, 1, 1
            if ns.UI_GetTooltipBodyColor then tr, tg, tb = ns.UI_GetTooltipBodyColor() end
            GameTooltip:SetText((L and L["REAGENT_DEPOSIT_IGNORE_FOOD_DESC"]) or "Never automatically deposit food, drinks, feasts, or hearty meals into the bank, keeping your raid and dungeon consumables safe.", tr, tg, tb, 1, true)
            GameTooltip:Show()
        end
    end)
    ignoreFoodCB:SetScript("OnLeave", ns.UI_SafeHideGameTooltip)

    yOffset = yOffset + 28

    -- Per-character Checkbox (state and the name in its label are painted per open)
    local perCharCB = CreateThemedCheckbox(contentFrame, false)
    perCharCB:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.perCharCB = perCharCB

    local perCharLabel = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
    perCharLabel:SetPoint("LEFT", perCharCB, "RIGHT", 8, 0)
    ns.UI_SetTextColorRole(perCharLabel, "Bright")
    s.perCharLabel = perCharLabel

    yOffset = yOffset + 32

    -- Separator
    local sep1 = contentFrame:CreateTexture(nil, "ARTWORK")
    if ns.UI_SetRuleThickness then ns.UI_SetRuleThickness(sep1, "horizontal", 1) else sep1:SetHeight(1) end
    sep1:SetPoint("TOPLEFT", PADDING, -yOffset)
    sep1:SetPoint("TOPRIGHT", -PADDING, -yOffset)
    sep1:SetColorTexture(COLORS.border[1], COLORS.border[2], COLORS.border[3], 0.4)

    yOffset = yOffset + 12

    -- Destination Selection Header
    local destTitle = FontManager:CreateFontString(contentFrame, "subtitle", "OVERLAY")
    destTitle:SetPoint("TOPLEFT", PADDING, -yOffset)
    destTitle:SetText((L and L["REAGENT_DEPOSIT_DESTINATION"]) or "Destination")
    ns.UI_SetTextColorRole(destTitle, "Bright")

    yOffset = yOffset + 24

    local warbandRadio = ns.UI_CreateThemedRadioButton(contentFrame, s.settings.destination ~= "reagent")
    warbandRadio:SetPoint("TOPLEFT", PADDING, -yOffset)
    s.warbandRadio = warbandRadio

    local warbandBtn = CreateButton(contentFrame, colW, 20, nil, nil, true)
    warbandBtn:SetPoint("TOPLEFT", PADDING, -yOffset)
    warbandBtn.radioButton = warbandRadio

    local warbandLabel = FontManager:CreateFontString(warbandBtn, "body", "OVERLAY")
    warbandLabel:SetPoint("LEFT", warbandRadio, "RIGHT", 6, 0)
    warbandLabel:SetText((L and L["REAGENT_DEPOSIT_DEST_WARBAND"]) or "Warband Bank (Account)")
    ns.UI_SetTextColorRole(warbandLabel, "Bright")

    local reagentRadio = ns.UI_CreateThemedRadioButton(contentFrame, s.settings.destination == "reagent")
    reagentRadio:SetPoint("TOPLEFT", PADDING + colW, -yOffset)
    s.reagentRadio = reagentRadio

    local reagentBtn = CreateButton(contentFrame, colW, 20, nil, nil, true)
    reagentBtn:SetPoint("TOPLEFT", PADDING + colW, -yOffset)
    reagentBtn.radioButton = reagentRadio

    local reagentLabel = FontManager:CreateFontString(reagentBtn, "body", "OVERLAY")
    reagentLabel:SetPoint("LEFT", reagentRadio, "RIGHT", 6, 0)
    reagentLabel:SetText((L and L["REAGENT_DEPOSIT_DEST_REAGENT"]) or "Personal Reagent Bank")
    ns.UI_SetTextColorRole(reagentLabel, "Bright")

    local function ShowDestTooltip(btn, title, desc, note)
        if ns.UI_SafeSetGameTooltipOwner(btn, "ANCHOR_RIGHT") then
            local tr, tg, tb = 1, 1, 1
            if ns.UI_GetTooltipTitleColor then tr, tg, tb = ns.UI_GetTooltipTitleColor() end
            GameTooltip:SetText(title, tr, tg, tb)

            local br, bg, bb = 0.9, 0.9, 0.9
            if ns.UI_GetTooltipBodyColor then br, bg, bb = ns.UI_GetTooltipBodyColor() end
            GameTooltip:AddLine(desc, br, bg, bb, true)

            local nr, ng, nb = 1, 0.82, 0.2
            if ns.UI_GetTooltipDescColor then nr, ng, nb = ns.UI_GetTooltipDescColor() end
            GameTooltip:AddLine(note, nr, ng, nb, true)

            GameTooltip:Show()
        end
    end

    warbandBtn:SetScript("OnClick", function()
        warbandRadio.innerDot:Show()
        reagentRadio.innerDot:Hide()
        s.settings.destination = "warband"
    end)
    warbandBtn:SetScript("OnEnter", function(b)
        local title = (L and L["REAGENT_DEPOSIT_DEST_WARBAND"]) or "Warband Bank (Account)"
        local desc = (L and L["REAGENT_DEPOSIT_DEST_WARBAND_DESC"]) or "Deposits matching reagents and tokens into your Warband Bank, accessible across your entire account."
        local note = (L and L["REAGENT_DEPOSIT_DEST_WARBAND_NOTE"]) or "Note: Soulbound items cannot be deposited into the Warband Bank due to Blizzard game restrictions."
        ShowDestTooltip(b, title, desc, note)
    end)
    warbandBtn:SetScript("OnLeave", ns.UI_SafeHideGameTooltip)

    reagentBtn:SetScript("OnClick", function()
        reagentRadio.innerDot:Show()
        warbandRadio.innerDot:Hide()
        s.settings.destination = "reagent"
    end)
    reagentBtn:SetScript("OnEnter", function(b)
        local title = (L and L["REAGENT_DEPOSIT_DEST_REAGENT"]) or "Personal Reagent Bank"
        local desc = (L and L["REAGENT_DEPOSIT_DEST_REAGENT_DESC"]) or "Deposits matching reagents into this character's personal Reagent Bank tab."
        local note = (L and L["REAGENT_DEPOSIT_DEST_REAGENT_NOTE"]) or "Note: Only standard crafting reagents can be stored here. Expansion mini-game or covenant materials are not accepted."
        ShowDestTooltip(b, title, desc, note)
    end)
    reagentBtn:SetScript("OnLeave", ns.UI_SafeHideGameTooltip)

    yOffset = yOffset + 30

    -- Separator
    local sep2 = contentFrame:CreateTexture(nil, "ARTWORK")
    if ns.UI_SetRuleThickness then ns.UI_SetRuleThickness(sep2, "horizontal", 1) else sep2:SetHeight(1) end
    sep2:SetPoint("TOPLEFT", PADDING, -yOffset)
    sep2:SetPoint("TOPRIGHT", -PADDING, -yOffset)
    sep2:SetColorTexture(COLORS.border[1], COLORS.border[2], COLORS.border[3], 0.4)

    yOffset = yOffset + 12

    -- Categories Header & Select All / Clear All
    local catTitle = FontManager:CreateFontString(contentFrame, "subtitle", "OVERLAY")
    catTitle:SetPoint("TOPLEFT", PADDING, -yOffset)
    catTitle:SetText((L and L["REAGENT_DEPOSIT_CATEGORIES"]) or "Deposit Categories")
    ns.UI_SetTextColorRole(catTitle, "Bright")

    -- Bordered control chrome (CreateButton default) so both read as buttons, not loose text.
    local clearAllW, selectAllW, toolBtnH, toolBtnGap = 70, 80, 20, 6
    local selectAllBtn = CreateButton(contentFrame, selectAllW, toolBtnH)
    selectAllBtn:SetPoint("TOPRIGHT", -(PADDING + clearAllW + toolBtnGap), -yOffset + 2)
    local selectAllLabel = FontManager:CreateFontString(selectAllBtn, "small", "OVERLAY")
    selectAllLabel:SetPoint("CENTER", 0, 0)
    selectAllLabel:SetText((L and L["REAGENT_DEPOSIT_SELECT_ALL"]) or "Select All")
    ns.UI_SetTextColorRole(selectAllLabel, "Accent")

    local clearAllBtn = CreateButton(contentFrame, clearAllW, toolBtnH)
    clearAllBtn:SetPoint("TOPRIGHT", -PADDING, -yOffset + 2)
    local clearAllLabel = FontManager:CreateFontString(clearAllBtn, "small", "OVERLAY")
    clearAllLabel:SetPoint("CENTER", 0, 0)
    clearAllLabel:SetText((L and L["REAGENT_DEPOSIT_CLEAR_ALL"]) or "Clear All")
    ns.UI_SetTextColorRole(clearAllLabel, "Muted")

    yOffset = yOffset + 26

    -- Category Checkbox Grid (2 columns x 6 rows)
    local categoryCheckboxes = {}
    s.categoryCheckboxes = categoryCheckboxes
    local rowH = 26

    for i = 1, #CATEGORY_KEYS do
        local catDef = CATEGORY_KEYS[i]
        local col = ((i - 1) % 2)
        local row = math.floor((i - 1) / 2)
        local posX = PADDING + (col * colW)
        local posY = yOffset + (row * rowH)

        local isChecked = s.settings.categories[catDef.key] ~= false
        local cb = CreateThemedCheckbox(contentFrame, isChecked)
        cb:SetPoint("TOPLEFT", posX, -posY)

        local iconTex = contentFrame:CreateTexture(nil, "ARTWORK")
        iconTex:SetSize(16, 16)
        iconTex:SetPoint("LEFT", cb, "RIGHT", 6, 0)
        iconTex:SetTexture(catDef.icon)
        iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        local lbl = FontManager:CreateFontString(contentFrame, "body", "OVERLAY")
        lbl:SetPoint("LEFT", iconTex, "RIGHT", 6, 0)
        lbl:SetText((L and L[catDef.locKey]) or catDef.default)
        ns.UI_SetTextColorRole(lbl, "Bright")

        cb:SetScript("OnClick", function(self)
            local v = self:GetChecked() and true or false
            if self.checkTexture then self.checkTexture:SetShown(v) end
            s.settings.categories[catDef.key] = v
        end)

        categoryCheckboxes[catDef.key] = cb
    end

    selectAllBtn:SetScript("OnClick", function()
        for k, cb in pairs(categoryCheckboxes) do
            cb:SetChecked(true)
            if cb.checkTexture then cb.checkTexture:SetShown(true) end
            s.settings.categories[k] = true
        end
    end)

    clearAllBtn:SetScript("OnClick", function()
        for k, cb in pairs(categoryCheckboxes) do
            cb:SetChecked(false)
            if cb.checkTexture then cb.checkTexture:SetShown(false) end
            s.settings.categories[k] = false
        end
    end)

    -- Bottom Action: Deposit Now Button
    local depositNowBtn = CreateButton(contentFrame, contentWidth - (PADDING * 2), 34)
    depositNowBtn:SetPoint("BOTTOM", contentFrame, "BOTTOM", 0, pageStack.BOTTOM_PAD or 12)
    s.depositNowBtn = depositNowBtn

    local btnText = FontManager:CreateFontString(depositNowBtn, "subtitle", "OVERLAY")
    btnText:SetPoint("CENTER", 0, 0)
    ns.UI_SetTextColorRole(btnText, "Bright")
    s.depositNowText = btnText

    depositNowBtn:SetScript("OnClick", function()
        if not WarbandNexus.bankIsOpen then return end
        if WarbandNexus.TriggerReagentDeposit then
            WarbandNexus:TriggerReagentDeposit(true)
            btnText:SetText((L and L["REAGENT_DEPOSIT_SENT"]) or "Depositing...")
            C_Timer.After(1.5, function()
                if btnText and btnText.SetText then
                    btnText:SetText((L and L["REAGENT_DEPOSIT_NOW"]) or "Deposit Items Now")
                end
            end)
        end
    end)

    -- Toggle Handlers
    enabledCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked() and true or false
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        s.settings.enabled = checked
    end)

    autoCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked() and true or false
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        s.settings.autoDepositOnOpen = checked
    end)

    ignoreFoodCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked() and true or false
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        s.settings.ignoreFood = checked
    end)

    perCharCB:SetScript("OnClick", function(self)
        local checked = self:GetChecked() and true or false
        if self.checkTexture then self.checkTexture:SetShown(checked) end
        -- db.char writes live in WarbandBankDepositService (2026-10-22).
        if checked then
            s.settings = WarbandNexus:SetReagentDepositPerCharacter(true, WarbandNexus.db.profile.reagentDeposit or s.profileDefaults) or s.settings
        else
            s.settings = WarbandNexus:SetReagentDepositPerCharacter(false) or WarbandNexus.db.profile.reagentDeposit
        end
        -- Refresh UI
        SyncDepositControls(s)
    end)
end

---Shows the Reagent Deposit configuration popup
---@param anchorFrame Frame|nil Optional frame to anchor near
function WarbandNexus:ShowReagentDepositPopup(anchorFrame)
    -- No account bank and no character reagent bank on this client (WoW Forever), so both
    -- deposit destinations are dead. Stop at the entry point rather than failing deeper in.
    if self.SupportsFeature and not self:SupportsFeature("warbandBank") then return end
    local isPerChar = self.db.char.reagentDeposit and self.db.char.reagentDeposit.perCharacter or false

    local profileDefaults = {
        enabled           = true,
        autoDepositOnOpen = false,
        ignoreFood        = true,
        destination       = "warband",
        categories        = WarbandNexus:GetDefaultReagentCategories(),
    }

    if not self.db.profile.reagentDeposit then
        self.db.profile.reagentDeposit = CopyTable(profileDefaults)
    end

    local settings
    if isPerChar then
        settings = self.db.char.reagentDeposit
    else
        settings = self.db.profile.reagentDeposit
    end
    if not settings.categories then
        settings.categories = CopyTable(profileDefaults.categories)
    end
    if settings.ignoreFood == nil then
        settings.ignoreFood = true
    end

    local s, fresh = Shell.Acquire({
        name = "WarbandBankDepositPopup",
        title = (L and L["REAGENT_DEPOSIT_TITLE"]) or "Reagent Deposit Manager",
        icon = ns.UI_GetIconFile("bag"),
        width = 460,
        height = 566,
        preventDuplicates = true,
        onClose = function()
            if self.SendMessage then
                self:SendMessage(E.REAGENT_DEPOSIT_CHANGED)
            end
        end,
    })

    if not s then return end
    s.settings = settings
    s.profileDefaults = profileDefaults
    if fresh then BuildDepositContent(s) end

    -- Per-open paint: every control the last open (or a click) may have left changed.
    SyncDepositControls(s)
    SetToggle(s.perCharCB, isPerChar)
    local un = (ns.Utilities and ns.Utilities.GetLivePlayerDisplayName and ns.Utilities:GetLivePlayerDisplayName())
        or UnitName("player")
    local charName = (un and not (issecretvalue and issecretvalue(un))) and un or "?"
    s.perCharLabel:SetText(string.format((L and L["REAGENT_DEPOSIT_CHAR_ONLY"]) or "Only For This Character (%s)", charName))
    s.depositNowText:SetText((L and L["REAGENT_DEPOSIT_NOW"]) or "Deposit Items Now")
    UpdateDepositNowButtonState(s)

    s.dialog:Show()
end
